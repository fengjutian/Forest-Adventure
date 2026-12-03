extends SceneTree
## 生成交互音效资源（`res://resources/audio/sfx/*.tres`）。
##
## **混音表在 sfx.json 里**，不在这个脚本里：
## `res://resources/audio/sfx/sfx.json` 是单一事实源，
## `tools/check_audio_assets.py` 读同一份文件做一致性校验——
## 混音表不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：typed array 的写法很挑
## （`Array[ExtResource("...")]`），写错了 Godot 只会报一句「资源找不到」，
## 排查起来很费劲。所以资源由这个脚本生成再入库。
##
## 调混音：改 sfx.json 重跑本脚本。直接改 .tres 会被下次重跑覆盖回去。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_audio_sfx.gd
## ~~~

const MANIFEST_PATH := "res://assets/generated/audio/manifest.json"
const SFX_DIR := "res://resources/audio/sfx"
const SFX_TABLE_PATH := "res://resources/audio/sfx/sfx.json"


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

	var table := _load_sfx_table()
	if table.is_empty():
		push_error("读不到音效表：%s" % SFX_TABLE_PATH)
		return

	var dir_error := DirAccess.make_dir_recursive_absolute(SFX_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [SFX_DIR, dir_error])
		return

	var expected: Array[String] = []
	for sfx_def in table:
		var sfx_id := StringName(sfx_def.get("id", &""))
		if sfx_id == &"":
			continue
		expected.append(String(sfx_id))
		if not _build_sfx(sfx_def, sfx_id, sources):
			return

	_remove_stale(expected)


## 写一条音效的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_sfx(sfx_def: Dictionary, sfx_id: StringName, sources: Dictionary) -> bool:
	if not sources.has(sfx_id):
		push_error("音效 %s 在音频 manifest 里找不到对应素材" % sfx_id)
		return false
	var source: Dictionary = sources[sfx_id]

	var sfx := AudioSfx.new()
	sfx.sfx_id = sfx_id
	sfx.loop = bool(source.get("loop", false))
	sfx.spatial = bool(sfx_def.get("spatial", true))
	sfx.max_distance = float(sfx_def.get("max_distance", 45.0))
	sfx.pitch_variation = float(sfx_def.get("pitch_variation", 0.0))
	sfx.volume_variation = float(sfx_def.get("volume_variation", 0.0))

	# **一次性音按峰值补偿，不按 RMS**：
	# 短促音效的响度是按峰值听的。按 RMS 补偿的话，
	# 一条咔嗒声（RMS 很低）会被推到削顶——那一下就是「咔」。
	var artistic_db := float(sfx_def.get("artistic_db", -16.0))
	var peak := float(source.get("peak", 0.0))
	if peak <= 0.0:
		push_error("音效 %s 在 manifest 里的峰值是 %f" % [sfx_id, peak])
		return false
	var peak_db := 20.0 * log(max(peak, 0.0001)) / log(10.0)
	sfx.volume_db = snappedf(artistic_db - peak_db, 0.1)

	# **音源的路径来自 manifest**：换素材库的音轨时，
	# 改的是 manifest 里的 file 字段，这里不用动。
	var stream_path := "res://assets/%s" % String(source.get("file", ""))
	if not ResourceLoader.exists(stream_path):
		push_error("音效 %s 的素材不存在：%s" % [sfx_id, stream_path])
		return false
	sfx.stream = load(stream_path) as AudioStream
	if sfx.stream == null:
		push_error("音效 %s 的素材加载失败：%s" % [sfx_id, stream_path])
		return false

	var path := "%s/%s.tres" % [SFX_DIR, String(sfx_id)]
	var error := ResourceSaver.save(sfx, path)
	if error != OK:
		push_error("写音效资源失败：%s（错误 %d）" % [path, error])
		return false
	print("已写入 %s" % path)
	return true


## 音效表（sfx.json）。返回 [] 表示读不到或格式不对。
func _load_sfx_table() -> Array:
	if not FileAccess.file_exists(SFX_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(SFX_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("音效表不是合法的 JSON 对象：%s" % SFX_TABLE_PATH)
		return []
	var entries: Variant = (parsed as Dictionary).get("sfx", [])
	if typeof(entries) != TYPE_ARRAY:
		push_error("音效表里没有 sfx 数组：%s" % SFX_TABLE_PATH)
		return []
	return entries


## 从 manifest 读一次性音的素材信息（峰值 + 文件路径 + 循环标记）。
## 返回 sfx_id → {peak, file, loop}。
func _load_sources() -> Dictionary:
	var sources: Dictionary = {}
	if not FileAccess.file_exists(MANIFEST_PATH):
		return sources
	var text := FileAccess.get_file_as_string(MANIFEST_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return sources
	var entries: Variant = (parsed as Dictionary).get("oneshots", [])
	if typeof(entries) != TYPE_ARRAY:
		return sources
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var record: Dictionary = (entry as Dictionary)
		sources[record.get("id", &"")] = {
			"peak": float(record.get("peak", 0.0)),
			"file": String(record.get("file", "")),
			"loop": bool(record.get("loop", false)),
		}
	return sources


## 删掉表里已经没有的 .tres。
## 留着它 = 运行时照样会加载那个音效，而音效表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(SFX_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [SFX_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期音效资源：%s" % file_name)
		else:
			push_error("删除过期音效资源失败：%s（错误 %d）" % [file_name, error])
