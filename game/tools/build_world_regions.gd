extends SceneTree
## 生成生态区定义资源（`res://resources/regions/*.tres`）。
##
## **区表在 regions.json 里**，不在这个脚本里：
## `res://resources/regions/regions.json` 是单一事实源，
## `tools/check_world_regions.py` 读同一份文件做一致性校验——
## 区表不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：区表里字段多（区间、比例、颜色），
## 手写时颜色分量与类型后缀错一个地方，Godot 只会报一句「资源找不到」。
## 所以区资源由这个脚本生成再入库，直接改 .tres 会被下次重跑覆盖回去。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_world_regions.gd
## ~~~
##
## 失败时**退出码非 0**：生成器报错了还返回 0，
## 「跑过了」和「生成成功」就长得一模一样，那道闸门等于没写。

const REGION_DIR := "res://resources/regions"
const REGION_TABLE_PATH := "res://resources/regions/regions.json"

## 归一化后的 ext_resource id。
##
## Godot 每次保存都会给 ext_resource 分配一个随机 id（`1_2rbk4` 这种），
## 于是「重跑一次生成器」会凭空产生一整片 git 噪音——
## 看 diff 的人分不清哪一行是**真的改了**。
## 这里把 id 换成固定值，重跑就是逐字节稳定的：
## diff 里出现的每一行，都是设计真的变了（docs/forest-pipeline-spec.md §2 的「逐字节稳定」）。
const STABLE_EXT_ID := "1_region"


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	if not _build():
		quit(1)
		return
	quit(0)


func _build() -> bool:
	var table := _load_table()
	if table.is_empty():
		push_error("读不到区表：%s" % REGION_TABLE_PATH)
		return false

	var dir_error := DirAccess.make_dir_recursive_absolute(REGION_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [REGION_DIR, dir_error])
		return false

	var expected: Array[String] = []
	for region_def in table:
		if typeof(region_def) != TYPE_DICTIONARY:
			push_error("区表里有不是对象的条目")
			return false
		var region_id := String(region_def.get("id", ""))
		if region_id == "":
			push_error("区表里有条目缺 id")
			return false
		expected.append(region_id)
		if not _build_region(region_def, region_id):
			return false

	_remove_stale(expected)
	return true


## 写一个区的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_region(region_def: Dictionary, region_id: String) -> bool:
	var definition := RegionDefinition.new()
	definition.id = StringName(region_id)
	definition.display_name = String(region_def.get("display_name", ""))
	definition.z_min = float(region_def.get("z_min", 0.0))
	definition.z_max = float(region_def.get("z_max", 0.0))
	definition.visibility_cap = float(region_def.get("visibility_cap", 0.0))
	definition.vegetation_density = float(region_def.get("vegetation_density", 0.72))
	definition.birch_ratio = float(region_def.get("birch_ratio", 0.22))
	definition.snag_ratio = float(region_def.get("snag_ratio", 0.07))
	definition.deadwood_ratio = float(region_def.get("deadwood_ratio", 0.012))
	definition.ground_tint_amount = float(region_def.get("ground_tint_amount", 0.0))
	definition.threat_multiplier = float(region_def.get("threat_multiplier", 1.0))
	definition.gate_flag = StringName(region_def.get("gate_flag", ""))
	definition.gate_message = String(region_def.get("gate_message", ""))
	# 专属音频分区。空 = 这一区没有专属声景（用全局层）。
	definition.audio_zone = StringName(region_def.get("audio_zone", ""))

	var tint: Variant = region_def.get("ground_tint", [])
	if typeof(tint) == TYPE_ARRAY and (tint as Array).size() >= 3:
		var parts := tint as Array
		definition.ground_tint = Color(
			float(parts[0]), float(parts[1]), float(parts[2])
		)

	var path := "%s/%s.tres" % [REGION_DIR, region_id]
	var error := ResourceSaver.save(definition, path)
	if error != OK:
		push_error("写区资源失败：%s（错误 %d）" % [path, error])
		return false
	_normalize_ext_id(path)
	print("已写入 %s" % path)
	return true


## 把 Godot 随机分配的 ext_resource id 换成固定值。
##
## 只改 id 与它的引用，不动别的内容：改坏了资源会加载失败。
func _normalize_ext_id(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("读不回刚写的资源：%s" % path)
		return
	var text := file.get_as_text()
	file.close()

	var id_regex := RegEx.new()
	id_regex.compile("id=\"1_[A-Za-z0-9]+\"")
	var ref_regex := RegEx.new()
	ref_regex.compile("ExtResource\\(\"1_[A-Za-z0-9]+\"\\)")

	text = id_regex.sub(text, "id=\"%s\"" % STABLE_EXT_ID, true)
	text = ref_regex.sub(text, "ExtResource(\"%s\")" % STABLE_EXT_ID, true)

	var out := FileAccess.open(path, FileAccess.WRITE)
	if out == null:
		push_error("写不回资源：%s" % path)
		return
	out.store_string(text)
	out.close()


## 区表（regions.json）。返回 [] 表示读不到或格式不对。
func _load_table() -> Array:
	if not FileAccess.file_exists(REGION_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(REGION_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("区表不是合法的 JSON 对象：%s" % REGION_TABLE_PATH)
		return []
	var regions: Variant = (parsed as Dictionary).get("regions", [])
	if typeof(regions) != TYPE_ARRAY:
		push_error("区表里没有 regions 数组：%s" % REGION_TABLE_PATH)
		return []
	return regions


## 删掉表里已经没有的 .tres。
##
## 留着它 = 运行时照样会加载那个区，而区表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(REGION_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [REGION_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期区资源：%s" % file_name)
		else:
			push_error("删除过期区资源失败：%s（错误 %d）" % [file_name, error])
