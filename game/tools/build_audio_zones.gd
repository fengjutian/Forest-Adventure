extends SceneTree
## 生成音频分区资源（`res://resources/audio/zones/*.tres`）。
##
## **分区表在 zones.json 里**，不在这个脚本里：
## `res://resources/audio/zones/zones.json` 是单一事实源，
## `tools/check_audio_assets.py` 读同一份文件做一致性校验——
## 混音表不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：typed array 的写法很挑（`Array[ExtResource("...")]`），
## 写错了 Godot 只会报一句「资源找不到」，排查起来很费劲。
## 所以分区资源由这个脚本生成再入库。
##
## 调混音：改 zones.json 重跑本脚本。直接改 .tres 会被下次重跑覆盖回去。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_audio_zones.gd
## ~~~

const MANIFEST_PATH := "res://assets/generated/audio/manifest.json"
const ZONE_DIR := "res://resources/audio/zones"
const ZONE_TABLE_PATH := "res://resources/audio/zones/zones.json"


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	_build()
	quit(0)


func _build() -> void:
	var sources := _load_sources()
	if sources.is_empty():
		push_error("读不到音频 manifest：%s" % MANIFEST_PATH)
		return

	var table := _load_zone_table()
	if table.is_empty():
		push_error("读不到分区表：%s" % ZONE_TABLE_PATH)
		return

	var dir_error := DirAccess.make_dir_recursive_absolute(ZONE_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [ZONE_DIR, dir_error])
		return

	var expected: Array[String] = []
	for zone_def in table:
		var zone_id := _zone_id_of(zone_def)
		if zone_id == &"":
			continue
		expected.append(String(zone_id))
		if not _build_zone(zone_def, zone_id, sources):
			return

	_remove_stale(expected)


## 写一个分区的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_zone(zone_def: Dictionary, zone_id: StringName, sources: Dictionary) -> bool:
	var zone := AudioZone.new()
	zone.zone_id = zone_id
	zone.global_gain_db = float(zone_def.get("global_gain_db", 0.0))

	var layers: Array[AudioLayer] = []
	var layer_defs: Array = zone_def.get("layers", [])
	for layer_def in layer_defs:
		if typeof(layer_def) != TYPE_DICTIONARY:
			push_error("分区 %s 里有不是对象的层定义" % zone_id)
			return false
		var layer := _make_layer(layer_def, zone_id, sources)
		if layer == null:
			return false
		layers.append(layer)
	zone.layers = layers

	var path := "%s/%s.tres" % [ZONE_DIR, String(zone_id)]
	var error := ResourceSaver.save(zone, path)
	if error != OK:
		push_error("写分区资源失败：%s（错误 %d）" % [path, error])
		return false
	print("已写入 %s（%d 层）" % [path, layers.size()])
	return true


func _make_layer(
	layer_def: Dictionary, zone_id: StringName, sources: Dictionary
) -> AudioLayer:
	var layer_id: StringName = layer_def.get("id", &"")
	if layer_id == &"":
		push_error("分区 %s 里有层缺 id" % zone_id)
		return null
	if not sources.has(layer_id):
		push_error("层 %s 在音频 manifest 里找不到对应素材" % layer_id)
		return null
	var source: Dictionary = sources[layer_id]

	var layer := AudioLayer.new()
	layer.layer_id = layer_id
	# 全局分区的层属于「任何时候都在」；其余分区的层跟着分区走。
	layer.zone_id = &"" if zone_id == &"global" else zone_id
	layer.condition = layer_def.get("condition", &"")
	layer.spatial = bool(layer_def.get("spatial", false))
	layer.position_from_group = layer_def.get("position_from_group", &"")
	layer.max_distance = float(layer_def.get("max_distance", 45.0))
	layer.unit_size = float(layer_def.get("unit_size", 12.0))

	var artistic_db := float(layer_def.get("artistic_db", -18.0))
	var source_rms_db := float(source.get("rms_db", 0.0))
	layer.volume_db = snappedf(artistic_db - source_rms_db, 0.1)

	# **音源的路径来自 manifest**：换素材库的音轨时，
	# 改的是 manifest 里的 file 字段，这里不用动。
	var stream_path := "res://assets/%s" % String(source.get("file", ""))
	if not ResourceLoader.exists(stream_path):
		push_error("层 %s 的素材不存在：%s" % [layer_id, stream_path])
		return null
	layer.stream = load(stream_path) as AudioStream
	if layer.stream == null:
		push_error("层 %s 的素材加载失败：%s" % [layer_id, stream_path])
		return null
	return layer


## 分区表（zones.json）。返回 [] 表示读不到或格式不对。
func _load_zone_table() -> Array:
	if not FileAccess.file_exists(ZONE_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(ZONE_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("分区表不是合法的 JSON 对象：%s" % ZONE_TABLE_PATH)
		return []
	var zones: Variant = (parsed as Dictionary).get("zones", [])
	if typeof(zones) != TYPE_ARRAY:
		push_error("分区表里没有 zones 数组：%s" % ZONE_TABLE_PATH)
		return []
	return zones


## 从 manifest 读各层的素材信息（响度 dB RMS + 文件路径）。
## 返回 layer_id → {rms_db, file}。
func _load_sources() -> Dictionary:
	var sources: Dictionary = {}
	if not FileAccess.file_exists(MANIFEST_PATH):
		return sources
	var text := FileAccess.get_file_as_string(MANIFEST_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return sources
	var entries: Variant = (parsed as Dictionary).get("layers", [])
	if typeof(entries) != TYPE_ARRAY:
		return sources
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var record: Dictionary = (entry as Dictionary)
		sources[record.get("id", &"")] = {
			"rms_db": float(record.get("rms_db", 0.0)),
			"file": String(record.get("file", "")),
		}
	return sources


func _zone_id_of(zone_def: Dictionary) -> StringName:
	if typeof(zone_def) != TYPE_DICTIONARY:
		return &""
	return zone_def.get("zone_id", &"")


## 删掉表里已经没有的 .tres。
## 留着它 = 运行时照样会加载那个分区，而分区表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(ZONE_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [ZONE_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期分区资源：%s" % file_name)
		else:
			push_error("删除过期分区资源失败：%s（错误 %d）" % [file_name, error])
