extends SceneTree
## 世界事件资源一致性校验（`res://resources/events/`）。
##
## **它抓的是什么**：
## 1. 事件表（events.json）与生成的 .tres 对不上——有人手改过 .tres，
##    或者改了表却忘了重跑生成器；
## 2. 资源加载不出来或类型不对（生成器写坏了）；
## 3. 目录里有表外的残留资源——留着它 = 运行时照样会加载，
##    而事件表里已经没人知道它的存在。
##
## **与 `tools/check_world_events.py` 的分工**：
## 那道闸门在文件层面比对（不需要引擎）；
## 这一道在引擎里真的把资源加载起来读字段，能抓到「文件看着对、加载不出来」。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/validate_world_events.gd
## ~~~

const EVENT_DIR := "res://resources/events"
const EVENT_TABLE_PATH := "res://resources/events/events.json"

## 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
## 留一点余量是为了不因浮点表示差异误报。
const EPSILON := 0.0001

var _problems: Array[String] = []


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	_run()
	quit(1 if not _problems.is_empty() else 0)


func _run() -> void:
	var table := _load_json(EVENT_TABLE_PATH)
	if table.is_empty():
		_fail("读不到事件表：%s" % EVENT_TABLE_PATH)
		return

	var events: Variant = table.get("events", [])
	if typeof(events) != TYPE_ARRAY or (events as Array).is_empty():
		_fail("事件表里没有事件")
		return

	for event_def in (events as Array):
		if typeof(event_def) != TYPE_DICTIONARY:
			_fail("事件表里有不是对象的条目")
			return
		_check_event(event_def as Dictionary)

	_check_no_stale_files(events as Array)

	if _problems.is_empty():
		print("世界事件资源校验通过（%d 个事件）" % (events as Array).size())
		return
	for problem in _problems:
		print("[error] %s" % problem)


func _check_event(event_def: Dictionary) -> void:
	var event_id := String(event_def.get("event_id", ""))
	if event_id == "":
		_fail("事件表里有条目缺 event_id")
		return

	var path := "%s/%s.tres" % [EVENT_DIR, event_id]
	if not ResourceLoader.exists(path):
		_fail("事件 %s 缺少资源：%s（跑一次生成器）" % [event_id, path])
		return

	var definition := load(path) as WorldEventDefinition
	if definition == null:
		_fail("事件 %s 的资源加载失败或类型不对：%s" % [event_id, path])
		return

	if definition.event_id != StringName(event_id):
		_fail("事件 %s：资源里的 event_id 是 %s" % [event_id, definition.event_id])

	if definition.display_name != String(event_def.get("display_name", "")):
		_fail(
			"事件 %s：display_name 是「%s」，与表的「%s」不一致" % [
				event_id, definition.display_name, event_def.get("display_name", "")
			]
		)

	if absf(definition.linger_minutes - float(event_def.get("linger_minutes", 0.0))) > EPSILON:
		_fail(
			"事件 %s：linger_minutes 是 %s，与表的 %s 不一致" % [
				event_id, definition.linger_minutes, event_def.get("linger_minutes", 0.0)
			]
		)

	if absf(definition.cooldown_minutes - float(event_def.get("cooldown_minutes", 0.0))) > EPSILON:
		_fail(
			"事件 %s：cooldown_minutes 是 %s，与表的 %s 不一致" % [
				event_id, definition.cooldown_minutes, event_def.get("cooldown_minutes", 0.0)
			]
		)

	if definition.one_shot != bool(event_def.get("one_shot", false)):
		_fail(
			"事件 %s：one_shot 是 %s，与表的 %s 不一致" % [
				event_id, definition.one_shot, event_def.get("one_shot", false)
			]
		)

	_check_conditions(event_id, event_def.get("conditions", []), definition.conditions)


func _check_conditions(event_id: String, expected: Variant, actual: Array[Dictionary]) -> void:
	if typeof(expected) != TYPE_ARRAY:
		_fail("事件 %s：表里的 conditions 不是数组" % event_id)
		return
	var expected_list := expected as Array
	if expected_list.size() != actual.size():
		_fail(
			"事件 %s：条件条数是 %d，与表的 %d 不一致" % [
				event_id, actual.size(), expected_list.size()
			]
		)
		return

	for index in expected_list.size():
		var want: Dictionary = expected_list[index]
		var got: Dictionary = actual[index]
		if want.size() != got.size():
			_fail(
				"事件 %s 的条件[%d]：字段数是 %d，与表的 %d 不一致（表：%s / 资源：%s）" % [
					event_id, index, got.size(), want.size(), str(want), str(got)
				]
			)
			continue
		for key in want:
			if not got.has(key):
				_fail("事件 %s 的条件[%d]：资源里少了字段 %s" % [event_id, index, key])
				continue
			if not _values_equal(want[key], got[key]):
				_fail(
					"事件 %s 的条件[%d]：字段 %s 是 %s，与表的 %s 不一致" % [
						event_id, index, key, str(got[key]), str(want[key])
					]
				)


func _values_equal(want: Variant, got: Variant) -> bool:
	if typeof(want) == TYPE_FLOAT or typeof(want) == TYPE_INT:
		if typeof(got) != TYPE_FLOAT and typeof(got) != TYPE_INT:
			return false
		return absf(float(want) - float(got)) <= EPSILON
	if typeof(want) == TYPE_ARRAY and typeof(got) == TYPE_ARRAY:
		var want_list := want as Array
		var got_list := got as Array
		if want_list.size() != got_list.size():
			return false
		for index in want_list.size():
			if not _values_equal(want_list[index], got_list[index]):
				return false
		return true
	return str(want) == str(got)


func _check_no_stale_files(events: Array) -> void:
	var expected: Array[String] = []
	for event_def in events:
		if typeof(event_def) == TYPE_DICTIONARY:
			expected.append(String((event_def as Dictionary).get("event_id", "")))

	var dir := DirAccess.open(EVENT_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		_fail("多余的事件资源 %s：事件表里没有它" % file_name)


func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return parsed as Dictionary


func _fail(message: String) -> void:
	_problems.append(message)
