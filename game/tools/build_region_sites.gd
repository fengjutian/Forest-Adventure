extends SceneTree
## 生成生态区地点资源（`res://resources/sites/*.tres`）。
##
## **地点表在 sites.json 里**，不在这个脚本里：
## `res://resources/sites/sites.json` 是单一事实源，
## `tools/check_region_sites.py` 读同一份文件做一致性校验——
## 地点不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：字段多（坐标、半径、三组互斥的字段），
## 手写时类型后缀错一个地方，Godot 只会报一句「资源找不到」。
## 所以资源由这个脚本生成再入库，直接改 .tres 会被下次重跑覆盖回去。
##
## **为什么生成器不校验外键**：区表在另一份文件里，
## 外键闭环由文件级闸门 `tools/check_region_sites.py` 守着——
## 生成器只管把表变成资源。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_region_sites.gd
## ~~~
##
## 失败时**退出码非 0**：生成器报错了还返回 0，
## 「跑过了」和「生成成功」就长得一模一样，那道闸门等于没写。

const SITE_DIR := "res://resources/sites"
const SITE_TABLE_PATH := "res://resources/sites/sites.json"

## 归一化后的 ext_resource id。
##
## Godot 每次保存都会给 ext_resource 分配一个随机 id（`1_2rbk4` 这种），
## 于是「重跑一次生成器」会凭空产生一整片 git 噪音——
## 看 diff 的人分不清哪一行是**真的改了**。
## 这里把 id 换成固定值，重跑就是逐字节稳定的：
## diff 里出现的每一行，都是设计真的变了（docs/forest-pipeline-spec.md §2 的「逐字节稳定」）。
const STABLE_EXT_ID := "1_site"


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
		push_error("读不到地点表：%s" % SITE_TABLE_PATH)
		return false

	var dir_error := DirAccess.make_dir_recursive_absolute(SITE_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [SITE_DIR, dir_error])
		return false

	var expected: Array[String] = []
	for site_def in table:
		if typeof(site_def) != TYPE_DICTIONARY:
			push_error("地点表里有不是对象的条目")
			return false
		var site_id := String(site_def.get("id", ""))
		if site_id == "":
			push_error("地点表里有条目缺 id")
			return false
		expected.append(site_id)
		if not _build_site(site_def, site_id):
			return false

	_remove_stale(expected)
	return true


## 写一个地点的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_site(site_def: Dictionary, site_id: String) -> bool:
	var site := RegionSite.new()
	site.id = StringName(site_id)
	site.region_id = StringName(site_def.get("region_id", ""))
	site.kind = StringName(site_def.get("kind", ""))
	site.display_name = String(site_def.get("display_name", ""))
	site.x = float(site_def.get("x", 0.0))
	site.z = float(site_def.get("z", 0.0))
	site.radius = float(site_def.get("radius", 8.0))
	site.discovery_text = String(site_def.get("discovery_text", ""))
	site.item_id = StringName(site_def.get("item_id", ""))
	site.amount = int(site_def.get("amount", 1))
	site.prompt_text = String(site_def.get("prompt", "采集"))
	site.rest_prompt = String(site_def.get("rest_prompt", "歇一会儿"))

	var rewards: Array[Dictionary] = []
	for reward in site_def.get("reward_items", []):
		if typeof(reward) != TYPE_DICTIONARY:
			push_error("地点 %s 的奖励里有不是对象的条目" % site_id)
			return false
		rewards.append(reward)
	site.reward_items = rewards

	var path := "%s/%s.tres" % [SITE_DIR, site_id]
	var error := ResourceSaver.save(site, path)
	if error != OK:
		push_error("写地点资源失败：%s（错误 %d）" % [path, error])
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


## 地点表（sites.json）。返回 [] 表示读不到或格式不对。
func _load_table() -> Array:
	if not FileAccess.file_exists(SITE_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(SITE_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("地点表不是合法的 JSON 对象：%s" % SITE_TABLE_PATH)
		return []
	var sites: Variant = (parsed as Dictionary).get("sites", [])
	if typeof(sites) != TYPE_ARRAY:
		push_error("地点表里没有 sites 数组：%s" % SITE_TABLE_PATH)
		return []
	return sites


## 删掉表里已经没有的 .tres。
##
## 留着它 = 运行时照样会加载那个地点，而地点表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(SITE_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [SITE_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期地点资源：%s" % file_name)
		else:
			push_error("删除过期地点资源失败：%s（错误 %d）" % [file_name, error])
