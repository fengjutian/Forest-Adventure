class_name WeatherController
extends Node
## 天气控制器（docs/technical-design.md §4.1）。
##
## 天气改变能见度、声音传播和部分道路可达性（docs/game-design.md §6.4）。
## 关键任务可锁定天气。

signal weather_changed(new_weather: StringName)

@export var weather_locked: bool = false
@export var current_weather: StringName = &"clear"
@export var fog_enabled: bool = true
## 指向主场景中的 WorldEnvironment 节点。
@export var environment_path: NodePath = ^"../../WorldEnvironment"

## 天气 → 能见距离（米）。距离雾的远端越近，能见度越差。
const FOG_END := {
	&"clear": 420.0,
	&"cloudy": 330.0,
	&"rain": 240.0,
	&"fog": 120.0,
}

var _environment: Environment
## 区域给的能见度上限（米）。0 = 不限。
##
## 雾林常年有雾，能见距离被压到 70 m 左右；出了林子再回到天气的基准值。
## **上限归本控制器所有**：天气写基准，区域压上限，事件往下拉——
## 三者各写各的会互相覆盖（这正是 fog_creep 之前只能「贴着天气基准」的原因）。
var visibility_cap: float = 0.0
## 世界事件给的能见度上限（米）。**−1 = 没有事件在压能见度**。
##
## 「雾提前」这类事件把它往下拉，事件结束再放回 −1。
##
## **为什么不是 0**：0 在这里表示「能见度上限是 0 米」，
## 那等于把世界变成一片黑。事件开始时是**从基准往浓处拉**的，
## 起步值就是基准（几百米），所以「没有限制」必须用一个基准之外的哨兵值表示。
var event_target: float = -1.0
## 已经写进环境的基准能见度。用来判断要不要重写。
var _applied_baseline: float = -1.0


func _ready() -> void:
	GameState.weather_id = current_weather
	_apply()


## 逐帧把基准能见度写进环境。
##
## 事件的能见度上限是**动画**的（雾提前要渐渐浓起来），
## 所以基准每帧都可能变——只在天气切换时重写的话，事件根本不会生效。
func _process(_delta: float) -> void:
	_sync_fog()


func set_weather(weather_id: StringName) -> void:
	if weather_locked:
		GameLog.info("天气已锁定，忽略变更请求", {"requested": weather_id})
		return
	if weather_id == current_weather:
		return
	current_weather = weather_id
	GameState.weather_id = weather_id
	_apply()
	weather_changed.emit(current_weather)
	EventBus.weather_changed.emit(current_weather)
	GameLog.info("天气切换", {"weather": current_weather})


## 设置能见度上限（米）。0 = 不限。
##
## 上限变了才重写环境：每帧都写会把「雾提前」事件往下拉的效果顶回去。
func set_visibility_cap(value: float) -> void:
	var capped := maxf(value, 0.0)
	if is_equal_approx(visibility_cap, capped):
		return
	visibility_cap = capped
	_apply()


## 设置世界事件给的能见度上限（米）。**−1 = 没有事件在压能见度**。
func set_event_target(value: float) -> void:
	if is_equal_approx(event_target, value):
		return
	event_target = value
	_sync_fog()


## 当前的基准能见距离（米）：天气定基准，区域压上限，事件往下拉。
##
## 三者取**最小**：谁最 restrictive 谁说了算。
## 「雾提前」事件往这个基准下面拉，事件结束再回到它。
func effective_baseline() -> float:
	var base := baseline_without_event()
	if event_target >= 0.0:
		base = minf(base, event_target)
	return base


## 不算事件时的基准能见距离（米）。
##
## 事件结束时本节点要往这里放——直接放回 −1 会让雾一下子散开。
func baseline_without_event() -> float:
	var base := weather_baseline()
	if visibility_cap > 0.0:
		base = minf(base, visibility_cap)
	return base


## 天气自己定的能见距离（米），**不含**区域与事件的上限。
##
## 区域系统放开限制时要往这里升：直接往 0 升会让雾在松开的过程中
## 反而变得更浓（0 在本控制器里表示「没有上限」）。
func weather_baseline() -> float:
	return float(FOG_END.get(current_weather, 380.0))


## 把基准能见度写进环境。
##
## **本控制器是环境雾的唯一写者**：天气定基准、区域压上限、事件往下拉，
## 三者合成后的结果由这里写进 `fog_depth_end`。
## 谁都别直接改 `fog_depth_end`——两边都写就会互相覆盖：
## 实测过一次，区域过渡与雾提前同时发生时，能见度被互相拉了回去。
func _sync_fog() -> void:
	if _environment == null:
		return
	var base := effective_baseline()
	if is_equal_approx(base, _applied_baseline):
		return
	_applied_baseline = base
	_environment.fog_depth_end = base


func _apply() -> void:
	if _environment == null:
		var world_environment := get_node_or_null(environment_path) as WorldEnvironment
		if world_environment == null:
			return
		if world_environment.environment == null:
			world_environment.environment = Environment.new()
		_environment = world_environment.environment

	if not fog_enabled:
		_environment.fog_enabled = false
		return

	_environment.fog_enabled = true
	_environment.fog_mode = Environment.FOG_MODE_DEPTH
	_environment.fog_depth_begin = 30.0
	_environment.fog_depth_curve = 1.4
	_environment.fog_light_color = Color(0.55, 0.60, 0.62)
	_environment.fog_sun_scatter = 0.15
	# 基准由 _sync_fog 写：它认得区域与事件的上限，这里只管环境的其余设置。
	_applied_baseline = -1.0
	_sync_fog()
