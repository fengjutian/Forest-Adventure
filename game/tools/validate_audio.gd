extends SceneTree
## 音频资源一致性校验（`res://resources/audio/zones/` 与 `res://assets/generated/audio/`）。
##
## **它抓的是什么**：
## 1. 分区表（zones.json）与生成的 .tres 对不上——有人手改过 .tres，或者换了素材没重跑生成器；
## 2. 某一层声明了音源但素材不在（最常见的静默失效）；
## 3. 响度补偿没跟着素材走（`volume_db` 不等于「听感目标 − 素材自身响度」）；
## 4. 素材不是循环的（环境声每 8 秒硬切一次，玩家听得见）；
## 5. 清单里有素材但没有任何分区用它（白做了一份功，或者忘了接线）。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/validate_audio.gd
## godot --headless --path game --script res://tools/validate_audio.gd -- --verbose
## ~~~

const ZONE_DIR := "res://resources/audio/zones"
const ZONE_TABLE_PATH := "res://resources/audio/zones/zones.json"
const SFX_DIR := "res://resources/audio/sfx"
const SFX_TABLE_PATH := "res://resources/audio/sfx/sfx.json"
const MANIFEST_PATH := "res://assets/generated/audio/manifest.json"

## 响度补偿的容差。生成时用 snappedf(…, 0.1) 取整到 0.1 dB，
## 所以实际值与「目标 − 素材响度」最多差 0.05 dB。
const LOUDNESS_EPSILON := 0.051

var _problems: Array[String] = []
var _verbose: bool = false


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	_verbose = _has_flag("--verbose")
	_run()
	quit(1 if not _problems.is_empty() else 0)


func _run() -> void:
	var table := _load_json(ZONE_TABLE_PATH)
	var manifest := _load_json(MANIFEST_PATH)
	if table.is_empty():
		_fail("读不到分区表：%s" % ZONE_TABLE_PATH)
		return
	if manifest.is_empty():
		_fail("读不到音频清单：%s" % MANIFEST_PATH)
		return

	var loudness := _loudness_of(manifest)
	var source_files := _source_files_of(manifest)
	var used_layers := {}
	_check_zones(table, loudness, source_files, used_layers)
	_check_no_orphan_sources(manifest, used_layers)
	_check_no_stale_zone_files(table)

	# 交互音效（一次性音）：另一张表、另一套资源。
	var sfx_table := _load_json(SFX_TABLE_PATH)
	if sfx_table.is_empty():
		_fail("读不到音效表：%s" % SFX_TABLE_PATH)
		return
	_check_sfx(sfx_table, manifest)

	if _problems.is_empty():
		print("音频资源校验通过（%d 个分区）" % _zone_count(table))
		return
	for problem in _problems:
		print("[error] %s" % problem)


# ---------------------------------------------------------------- 分区与层


func _check_zones(
	table: Dictionary,
	loudness: Dictionary,
	source_files: Dictionary,
	used_layers: Dictionary
) -> void:
	var zones: Variant = table.get("zones", [])
	if typeof(zones) != TYPE_ARRAY:
		_fail("分区表里没有 zones 数组")
		return
	var global_zone_id: String = str(table.get("global_zone_id", "global"))
	for zone_def in (zones as Array):
		if typeof(zone_def) != TYPE_DICTIONARY:
			_fail("分区表里有不是对象的分区")
			continue
		var zone_id: String = str((zone_def as Dictionary).get("zone_id", ""))
		if zone_id == "":
			_fail("分区表里有分区缺 zone_id")
			continue
		var path := "%s/%s.tres" % [ZONE_DIR, zone_id]
		var zone := load(path) as AudioZone
		if zone == null:
			_fail("分区 %s 的资源加载失败或类型不对（%s）" % [zone_id, path])
			continue
		_check_zone(zone_def, zone_id, zone, global_zone_id, loudness, source_files, used_layers)


func _check_zone(
	zone_def: Dictionary,
	zone_id: String,
	zone: AudioZone,
	global_zone_id: String,
	loudness: Dictionary,
	source_files: Dictionary,
	used_layers: Dictionary
) -> void:
	if zone.zone_id != StringName(zone_id):
		_fail("分区 %s 的 zone_id 不对（资源里是 %s）" % [zone_id, zone.zone_id])
	var expected_gain := float(zone_def.get("global_gain_db", 0.0))
	if not is_equal_approx(zone.global_gain_db, expected_gain):
		_fail("分区 %s 的 global_gain_db 不对：资源 %.2f，表里 %.2f"
			% [zone_id, zone.global_gain_db, expected_gain])

	var expected_layers: Array = zone_def.get("layers", [])
	if zone.layers.size() != expected_layers.size():
		_fail("分区 %s 的层数不对：资源 %d，表里 %d"
			% [zone_id, zone.layers.size(), expected_layers.size()])
		return

	for index in range(mini(zone.layers.size(), expected_layers.size())):
		var layer_def: Dictionary = expected_layers[index]
		var layer: AudioLayer = zone.layers[index]
		_check_layer(layer_def, layer, zone_id, global_zone_id, loudness, source_files, used_layers)


func _check_layer(
	layer_def: Dictionary,
	layer: AudioLayer,
	zone_id: String,
	global_zone_id: String,
	loudness: Dictionary,
	source_files: Dictionary,
	used_layers: Dictionary
) -> void:
	var layer_id: String = str(layer_def.get("id", ""))
	if layer_id == "":
		_fail("分区 %s 里有层缺 id" % zone_id)
		return
	if layer.layer_id != StringName(layer_id):
		_fail("层 %s 的 layer_id 不对（资源里是 %s）" % [layer_id, layer.layer_id])

	# 全局分区的层属于「任何时候都在」，其余分区的层跟着分区走。
	var expected_zone_id := "" if zone_id == global_zone_id else zone_id
	if String(layer.zone_id) != expected_zone_id:
		_fail("层 %s 的 zone_id 不对：资源 '%s'，应为 '%s'"
			% [layer_id, layer.zone_id, expected_zone_id])

	used_layers[layer_id] = true

	if layer.stream == null:
		_fail("层 %s 没有音源（声明了但素材不在）" % layer_id)
		return
	_check_stream(layer_id, layer.stream)

	# 素材路径必须与清单一致。换素材库时改的是 manifest 的 file 字段，
	# 资源这边要跟着重跑生成器——没重跑的话这里就会对不上。
	if source_files.has(layer_id):
		var expected_path := "res://assets/%s" % String(source_files[layer_id])
		if layer.stream.resource_path != expected_path:
			_fail("层 %s 指向的素材与清单不一致：资源是 %s，清单是 %s"
				% [layer_id, layer.stream.resource_path, expected_path])
	else:
		_fail("层 %s 在音频清单里找不到对应素材" % layer_id)

	# 响度补偿：volume_db 必须等于「听感目标 − 素材自身响度」。
	if not loudness.has(layer_id):
		return
	var artistic_db := float(layer_def.get("artistic_db", -18.0))
	var expected_db := snappedf(artistic_db - float(loudness[layer_id]), 0.1)
	if absf(layer.volume_db - expected_db) > LOUDNESS_EPSILON:
		_fail("层 %s 的响度补偿没跟上素材：资源 %.2f，应为 %.2f（目标 %.1f − 素材 %.2f）"
			% [layer_id, layer.volume_db, expected_db, artistic_db, float(loudness[layer_id])])

	# 其余字段
	var expected_condition := str(layer_def.get("condition", ""))
	if String(layer.condition) != expected_condition:
		_fail("层 %s 的 condition 不对：资源 '%s'，应为 '%s'"
			% [layer_id, layer.condition, expected_condition])
	if layer.spatial != bool(layer_def.get("spatial", false)):
		_fail("层 %s 的 spatial 不对" % layer_id)
	var expected_group := str(layer_def.get("position_from_group", ""))
	if String(layer.position_from_group) != expected_group:
		_fail("层 %s 的 position_from_group 不对：资源 '%s'，应为 '%s'"
			% [layer_id, layer.position_from_group, expected_group])
	var expected_max := float(layer_def.get("max_distance", 45.0))
	if not is_equal_approx(layer.max_distance, expected_max):
		_fail("层 %s 的 max_distance 不对：资源 %.2f，应为 %.2f"
			% [layer_id, layer.max_distance, expected_max])
	var expected_unit := float(layer_def.get("unit_size", 12.0))
	if not is_equal_approx(layer.unit_size, expected_unit):
		_fail("层 %s 的 unit_size 不对：资源 %.2f，应为 %.2f"
			% [layer_id, layer.unit_size, expected_unit])


## 素材必须是**循环**的：环境声靠循环撑起整段体验，
## 不循环的话每 8 秒硬切一次，接缝处的「咔」会被听见。
func _check_stream(layer_id: String, stream: AudioStream) -> void:
	var wav := stream as AudioStreamWAV
	if wav == null:
		_fail("层 %s 的音源不是 AudioStreamWAV（%s）" % [layer_id, stream.get_class()])
		return
	if wav.loop_mode != AudioStreamWAV.LOOP_FORWARD:
		_fail("层 %s 的音源没有开循环（loop_mode=%d）" % [layer_id, wav.loop_mode])
		return
	var frames := int(round(wav.get_length() * wav.mix_rate))
	if wav.loop_end <= 0 or wav.loop_end > frames:
		_fail("层 %s 的循环区间不对：loop_end=%d，帧数 %d" % [layer_id, wav.loop_end, frames])
	if _verbose:
		print("  %s: %.2fs / %d Hz / %d 帧 / loop=%d..%d"
			% [layer_id, wav.get_length(), wav.mix_rate, frames, wav.loop_begin, wav.loop_end])


# ---------------------------------------------------------------- 清单与残留


## 清单里有素材但没有任何分区用它 → 要么白做了一份功，要么忘了接线。
func _check_no_orphan_sources(manifest: Dictionary, used_layers: Dictionary) -> void:
	var entries: Variant = manifest.get("layers", [])
	if typeof(entries) != TYPE_ARRAY:
		return
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var layer_id: String = str((entry as Dictionary).get("id", ""))
		if layer_id == "":
			continue
		if not used_layers.has(layer_id):
			_fail("素材 %s 在清单里，但没有任何分区用它" % layer_id)


## 分区目录里不该有表外的 .tres：留着它，运行时照样会加载那个分区。
func _check_no_stale_zone_files(table: Dictionary) -> void:
	var zones: Variant = table.get("zones", [])
	if typeof(zones) != TYPE_ARRAY:
		return
	var expected: Array[String] = []
	for zone_def in (zones as Array):
		if typeof(zone_def) != TYPE_DICTIONARY:
			continue
		expected.append(str((zone_def as Dictionary).get("zone_id", "")))
	var dir := DirAccess.open(ZONE_DIR)
	if dir == null:
		_fail("打不开分区目录：%s" % ZONE_DIR)
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if not expected.has(stem):
			_fail("分区目录里有多余的 %s（分区表里没有它）" % file_name)


# ---------------------------------------------------------------- 交互音效


## 交互音效（一次性音）：音效表、生成的资源、清单三者要对得上。
##
## **一次性音按峰值补偿，不按 RMS**（docs/audio.md §5）：
## 短促音效的响度是按峰值听的，按 RMS 补偿会把咔嗒声推爆。
func _check_sfx(table: Dictionary, manifest: Dictionary) -> void:
	var entries: Variant = table.get("sfx", [])
	if typeof(entries) != TYPE_ARRAY:
		_fail("音效表里没有 sfx 数组")
		return
	var sources := _oneshot_sources(manifest)
	var expected: Array[String] = []
	for sfx_def in (entries as Array):
		if typeof(sfx_def) != TYPE_DICTIONARY:
			_fail("音效表里有不是对象的条目")
			continue
		var record: Dictionary = (sfx_def as Dictionary)
		var sfx_id: String = str(record.get("id", ""))
		if sfx_id == "":
			_fail("音效表里有条目缺 id")
			continue
		expected.append(sfx_id)
		if not sources.has(sfx_id):
			_fail("音效 %s 在音频清单里找不到对应素材" % sfx_id)
			continue
		var source: Dictionary = sources[sfx_id]
		var path := "%s/%s.tres" % [SFX_DIR, sfx_id]
		var sfx := load(path) as AudioSfx
		if sfx == null:
			_fail("音效 %s 的资源加载失败或类型不对（%s）" % [sfx_id, path])
			continue
		if sfx.sfx_id != StringName(sfx_id):
			_fail("音效 %s 的 sfx_id 不对（资源里是 %s）" % [sfx_id, sfx.sfx_id])
		if sfx.stream == null:
			_fail("音效 %s 的资源没有素材" % sfx_id)
			continue
		# 峰值补偿：volume_db = artistic_db − 20·log10(peak)
		var peak := float(source.get("peak", 0.0))
		var artistic_db := float(record.get("artistic_db", -16.0))
		if peak <= 0.0:
			_fail("音效 %s 在清单里的峰值是 %f" % [sfx_id, peak])
			continue
		var peak_db := 20.0 * log(max(peak, 0.0001)) / log(10.0)
		var expected_db := snappedf(artistic_db - peak_db, 0.1)
		if not is_equal_approx(sfx.volume_db, expected_db):
			_fail("音效 %s 的 volume_db 不对：资源 %.2f，按峰值补偿应该是 %.2f"
				% [sfx_id, sfx.volume_db, expected_db])
		# 循环标志必须与清单一致：循环音不开循环会硬切，一次性音开循环会一直重复。
		if sfx.loop != bool(source.get("loop", false)):
			_fail("音效 %s 的 loop 与清单不符（资源 %s，清单 %s）"
				% [sfx_id, sfx.loop, source.get("loop", false)])
		# 素材的路径必须与清单一致：换了素材却没重跑生成器，混音会跑偏。
		var expected_path := "res://assets/%s" % str(source.get("file", ""))
		if sfx.stream.resource_path != expected_path:
			_fail("音效 %s 指向的素材是 %s，清单里是 %s——重跑 build_audio_sfx.gd"
				% [sfx_id, sfx.stream.resource_path, expected_path])

	# 清单里的一次性音都得被音效表用上，否则是白做的一份功。
	for sfx_id in sources.keys():
		if not expected.has(String(sfx_id)):
			_fail("一次性音 %s 在清单里，但音效表里没有它" % sfx_id)

	# 音效目录里不该有表外的 .tres。
	var dir := DirAccess.open(SFX_DIR)
	if dir == null:
		_fail("打不开音效目录：%s" % SFX_DIR)
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if not expected.has(stem):
			_fail("音效目录里有多余的 %s（音效表里没有它）" % file_name)


## 清单里的一次性音 → {peak, file, loop}。
func _oneshot_sources(manifest: Dictionary) -> Dictionary:
	var sources: Dictionary = {}
	var entries: Variant = manifest.get("oneshots", [])
	if typeof(entries) != TYPE_ARRAY:
		return sources
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var record: Dictionary = (entry as Dictionary)
		sources[str(record.get("id", ""))] = {
			"peak": float(record.get("peak", 0.0)),
			"file": str(record.get("file", "")),
			"loop": bool(record.get("loop", false)),
		}
	return sources


# ---------------------------------------------------------------- 工具


func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return parsed


func _loudness_of(manifest: Dictionary) -> Dictionary:
	var loudness: Dictionary = {}
	var entries: Variant = manifest.get("layers", [])
	if typeof(entries) != TYPE_ARRAY:
		return loudness
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		loudness[str((entry as Dictionary).get("id", ""))] = float(
			(entry as Dictionary).get("rms_db", 0.0)
		)
	return loudness


## layer_id → 素材路径（相对 game/assets/）。
func _source_files_of(manifest: Dictionary) -> Dictionary:
	var files: Dictionary = {}
	var entries: Variant = manifest.get("layers", [])
	if typeof(entries) != TYPE_ARRAY:
		return files
	for entry in (entries as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		files[str((entry as Dictionary).get("id", ""))] = str(
			(entry as Dictionary).get("file", "")
		)
	return files


func _zone_count(table: Dictionary) -> int:
	var zones: Variant = table.get("zones", [])
	if typeof(zones) != TYPE_ARRAY:
		return 0
	return (zones as Array).size()


func _has_flag(flag: String) -> bool:
	for argument in OS.get_cmdline_user_args():
		if argument == flag:
			return true
	return false


func _fail(message: String) -> void:
	_problems.append(message)
