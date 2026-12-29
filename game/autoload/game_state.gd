extends Node
## 运行期世界状态：区域标记、当前场景、时间与天气。
##
## 这里保存的是跨会话需要延续的「世界事实」——例如守林站是否已被修复、
## 森林入口是否开放。属于存档 world_flags 的数据源。

## 稳定 ID → bool。用于剧情开关，避免在存档里写运行时实例 ID。
var world_flags: Dictionary = {}

## 稳定 ID → 状态字典。记录已改变对象的持久化状态（已拾取、已修复等）。
var changed_objects: Dictionary = {}

## 隐藏地点是否已发现。location_id → bool。
## 与 changed_objects 分开：「发现了地点」和「捡走了那里的东西」是两种状态。
var discovered_locations: Dictionary = {}

## 世界事件状态。event_id → {state, active_since, cooldown_until, completed}。
## 见 docs/vertical-slice-completion.md §4。
var world_events: Dictionary = {}

## 各区累计被玩家杀掉的「林子里的狼」。区 id → 次数。
##
## **它是世界事实**：玩家在雾林里杀得越多，那片林子常驻的狼就越多
## （docs/archery-and-realism.md §4 P2-1「过度狩猎的代价」）。
## 守林员的日志里写着同一件事——他打死了六只，后来又数到十五只。
##
## **它不是旗标**：旗标是「是/不是」，这里是「有多少」。
## 与任务状态无关：任务有没有被领走，跟这片林子记不记你的账没关系。
var hunt_kills: Dictionary[StringName, int] = {}

var current_scene_id: StringName = &""
var current_region_id: StringName = &""

## 世界生成种子。0 表示「用场景里的默认种子」。
var world_seed: int = 0

## 区块坐标 "x,z" → 该区块的持久化改动（docs/technical-design.md §5.2）。
## 只记录被改过的区块，不记录整张地图：1 km² 世界也只是一份稀疏字典。
var chunk_modifications: Dictionary = {}

## 一天中的分钟数，0..1440。由昼夜系统驱动。
var time_of_day_minutes: float = 8.0 * 60.0
var weather_id: StringName = &"clear"

## 最近一次歇过的据点。空 = 没歇过（倒下后回默认出生点）。
##
## **存的是据点 id，不是坐标**：坐标会变（地形、种子），
## id 是稳定 ID，存档里只该有稳定 ID。
## 主营地是 &"camp"，雾林的安全据点是它的地点 id。
var last_camp: StringName = &""


func _ready() -> void:
	GameLog.info("GameState 就绪")


func set_flag(flag_id: StringName, value: bool = true) -> void:
	world_flags[flag_id] = value
	GameLog.info("世界标记更新", {"flag": flag_id, "value": value})


func get_flag(flag_id: StringName, default_value: bool = false) -> bool:
	return bool(world_flags.get(flag_id, default_value))


func has_flag(flag_id: StringName) -> bool:
	return world_flags.has(flag_id)


func clear_flags() -> void:
	world_flags.clear()


## 记录已改变对象的持久化状态。
func mark_changed(object_id: StringName, state: Dictionary) -> void:
	if object_id == &"":
		return
	changed_objects[object_id] = state.duplicate(true)


## 某个对象是否已被改变过（例如地标勘测桩是否已勘测）。
func has_changed(object_id: StringName) -> bool:
	return changed_objects.has(object_id)


## 标记一个隐藏地点已被发现。
func mark_location_discovered(location_id: StringName) -> void:
	if location_id == &"":
		return
	discovered_locations[location_id] = true


## 隐藏地点是否已被发现。
func is_location_discovered(location_id: StringName) -> bool:
	return bool(discovered_locations.get(location_id, false))


## 记下最近歇过的据点。玩家在这里歇脚 → 倒下后从这里重生。
func set_last_camp(camp_id: StringName) -> void:
	if camp_id == &"":
		return
	if last_camp == camp_id:
		return
	last_camp = camp_id
	GameLog.info("检查点更新", {"camp": camp_id})


## 最近歇过的据点。没歇过就是空。
func get_last_camp() -> StringName:
	return last_camp


## 清除检查点，回到「没歇过脚」的状态。
##
## **为什么要有这个**：`set_last_camp` 收到空 id 会直接返回
## （空 id 不是合法的据点），于是「把检查点清回去」这条路就没了。
func clear_last_camp() -> void:
	last_camp = &""


## 读取世界事件的状态快照。没有记录时返回空字典。
func get_world_event_state(event_id: StringName) -> Dictionary:
	return world_events.get(event_id, {})


## 写入世界事件的状态快照。
func set_world_event_state(event_id: StringName, state: Dictionary) -> void:
	if event_id == &"":
		return
	world_events[event_id] = state.duplicate(true)


## 记录某个区块的永久改动（例如整块植被被清空、地形被挖开）。
func mark_chunk_modified(coord: Vector2i, state: Dictionary) -> void:
	chunk_modifications[chunk_key(coord)] = state.duplicate(true)


func get_chunk_modification(coord: Vector2i) -> Dictionary:
	return chunk_modifications.get(chunk_key(coord), {})


func has_chunk_modification(coord: Vector2i) -> bool:
	return chunk_modifications.has(chunk_key(coord))


func clear_chunk_modifications() -> void:
	chunk_modifications.clear()


## 撤销单个区块的改动记录（例如把这块地形恢复成生成器的原始样子）。
func clear_chunk_modification(coord: Vector2i) -> void:
	chunk_modifications.erase(chunk_key(coord))


## 设置世界种子。
##
## 区块改动记录的是「在某个种子生成的地形上做过什么」。换种子 = 换世界：
## 旧改动必须一起作废，否则 A 世界砍掉的树、清空的植被会被套到 B 世界的新地形上
## （同样的 "x,z" 键指向完全不同的地理特征）。
##
## 读档不走这里：存档里的 `seed` 与 `modifications` 是同一份快照，
## 由 `from_dict()` 原子写入，两者必然同属一个世界。
func set_world_seed(value: int) -> void:
	if value == world_seed:
		return
	var dropped := chunk_modifications.size()
	world_seed = value
	if dropped > 0:
		chunk_modifications.clear()
		GameLog.info("世界种子变更，丢弃旧世界的区块改动", {"seed": value, "dropped": dropped})


func chunk_key(coord: Vector2i) -> String:
	return "%d,%d" % [coord.x, coord.y]


func set_time_of_day(minutes: float) -> void:
	time_of_day_minutes = fposmod(minutes, 1440.0)


func get_time_string() -> String:
	var total := int(time_of_day_minutes)
	return "%02d:%02d" % [total / 60, total % 60]


func to_dict() -> Dictionary:
	return {
		"world_flags": world_flags.duplicate(true),
		"changed_objects": changed_objects.duplicate(true),
		"discovered_locations": discovered_locations.duplicate(true),
		"world_events": world_events.duplicate(true),
		"hunt_kills": hunt_kills.duplicate(true),
		"chunked_world": {
			"seed": world_seed,
			"modifications": chunk_modifications.duplicate(true),
		},
		"time_and_weather": {
			"current_scene_id": String(current_scene_id),
			"current_region_id": String(current_region_id),
			"time_of_day_minutes": time_of_day_minutes,
			"weather_id": String(weather_id),
		},
		"last_camp": String(last_camp),
	}


func from_dict(data: Dictionary) -> void:
	world_flags = (data.get("world_flags", {}) as Dictionary).duplicate(true)
	changed_objects = (data.get("changed_objects", {}) as Dictionary).duplicate(true)
	# 这两段是后加的，旧存档里没有：缺字段按空处理，不能让读档失败
	discovered_locations = (data.get("discovered_locations", {}) as Dictionary).duplicate(true)
	world_events = (data.get("world_events", {}) as Dictionary).duplicate(true)
	# 猎杀计数也是后加的：旧存档里没有这一段，按「没杀过」处理。
	# **键要转回 StringName**：JSON 把键存成字符串，
	# 直接塞回字典的话查询会落空（与 world_flags 同理）。
	var hunt_raw: Dictionary = data.get("hunt_kills", {})
	hunt_kills.clear()
	for key in hunt_raw:
		hunt_kills[StringName(key)] = int(hunt_raw[key])
	# 检查点也是后加的：旧存档里没有这一段，按「没歇过」处理。
	last_camp = StringName(data.get("last_camp", ""))

	# 缺字段的旧存档按默认值处理：种子 0 = 跟随场景，区块改动为空
	var chunked: Dictionary = data.get("chunked_world", {})
	world_seed = int(chunked.get("seed", 0))
	var modifications: Variant = chunked.get("modifications", {})
	chunk_modifications = (modifications as Dictionary).duplicate(true) if modifications is Dictionary else {}

	var time_and_weather: Dictionary = data.get("time_and_weather", {})
	current_scene_id = StringName(time_and_weather.get("current_scene_id", ""))
	current_region_id = StringName(time_and_weather.get("current_region_id", ""))
	time_of_day_minutes = float(time_and_weather.get("time_of_day_minutes", 8.0 * 60.0))
	weather_id = StringName(time_and_weather.get("weather_id", "clear"))
