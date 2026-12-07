extends SceneTree
## 生成世界事件定义资源（`res://resources/events/*.tres`）。
##
## **事件表在 events.json 里**，不在这个脚本里：
## `res://resources/events/events.json` 是单一事实源，
## `tools/check_world_events.py` 读同一份文件做一致性校验——
## 事件表不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：事件条件是一串嵌套的 Dictionary，
## 手写时引号、类型后缀（`1260.0` / `&"id"`）错一个地方，
## Godot 只会报一句「资源找不到」，排查起来很费劲。
## 所以事件资源由这个脚本生成再入库，直接改 .tres 会被下次重跑覆盖回去。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_world_events.gd
## ~~~
##
## 失败时**退出码非 0**：生成器报错了还返回 0，
## 「跑过了」和「生成成功」就长得一模一样，那道闸门等于没写。

const EVENT_DIR := "res://resources/events"
const EVENT_TABLE_PATH := "res://resources/events/events.json"

## 归一化后的 ext_resource id。
##
## Godot 每次保存都会给 ext_resource 分配一个随机 id（`1_2rbk4` 这种），
## 于是「重跑一次生成器」会凭空产生一整片 git 噪音——
## 看 diff 的人分不清哪一行是**真的改了**。
## 这里把 id 换成固定值，重跑就是逐字节稳定的：
## diff 里出现的每一行，都是设计真的变了（docs/forest-pipeline-spec.md §2 的「逐字节稳定」）。
const STABLE_EXT_ID := "1_event"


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
		push_error("读不到事件表：%s" % EVENT_TABLE_PATH)
		return false

	var dir_error := DirAccess.make_dir_recursive_absolute(EVENT_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [EVENT_DIR, dir_error])
		return false

	var expected: Array[String] = []
	for event_def in table:
		if typeof(event_def) != TYPE_DICTIONARY:
			push_error("事件表里有不是对象的条目")
			return false
		var event_id := String(event_def.get("event_id", ""))
		if event_id == "":
			push_error("事件表里有条目缺 event_id")
			return false
		expected.append(event_id)
		if not _build_event(event_def, event_id):
			return false

	_remove_stale(expected)
	return true


## 写一个事件的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_event(event_def: Dictionary, event_id: String) -> bool:
	var definition := WorldEventDefinition.new()
	definition.event_id = StringName(event_id)
	definition.display_name = String(event_def.get("display_name", ""))
	definition.linger_minutes = float(event_def.get("linger_minutes", 0.0))
	definition.cooldown_minutes = float(event_def.get("cooldown_minutes", 60.0))
	definition.one_shot = bool(event_def.get("one_shot", false))

	var conditions: Array[Dictionary] = []
	for condition in event_def.get("conditions", []):
		if typeof(condition) != TYPE_DICTIONARY:
			push_error("事件 %s 的条件里有不是对象的条目" % event_id)
			return false
		conditions.append(condition)
	definition.conditions = conditions

	var path := "%s/%s.tres" % [EVENT_DIR, event_id]
	var error := ResourceSaver.save(definition, path)
	if error != OK:
		push_error("写事件资源失败：%s（错误 %d）" % [path, error])
		return false
	_normalize_ext_id(path)
	print("已写入 %s（%d 条条件）" % [path, conditions.size()])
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


## 事件表（events.json）。返回 [] 表示读不到或格式不对。
func _load_table() -> Array:
	if not FileAccess.file_exists(EVENT_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(EVENT_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("事件表不是合法的 JSON 对象：%s" % EVENT_TABLE_PATH)
		return []
	var events: Variant = (parsed as Dictionary).get("events", [])
	if typeof(events) != TYPE_ARRAY:
		push_error("事件表里没有 events 数组：%s" % EVENT_TABLE_PATH)
		return []
	return events


## 删掉表里已经没有的 .tres。
##
## 留着它 = 运行时照样会加载那个事件，而事件表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(EVENT_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [EVENT_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期事件资源：%s" % file_name)
		else:
			push_error("删除过期事件资源失败：%s（错误 %d）" % [file_name, error])
