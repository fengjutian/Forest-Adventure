class_name FogCreep
extends Node
## 雾提前（世界事件 `fog_creep` 的表现节点）。
##
## 夜里的雨或雾会把林子里的雾逼出来，能见度掉下来。
## 守林员的录音里那句「雾提前了六周」说的就是这件事
## （docs/game-design.md §11 决策 D2 的背景）。
##
## **它不直接写环境**：环境的雾由 `WeatherController` 独家写
## （天气定基准、区域压上限、事件往下拉，三者取最小）。
## 本节点只给控制器一个「事件上限」，并把它渐变到 `dense_end`。
## 两边都写 `fog_depth_end` 就会互相覆盖——实测过一次：
## 区域过渡与雾提前同时发生时，能见度被拉了回去。
##
## 雾起来之后玩家靠溪水声与地标辨方向
## （docs/open-world-design.md §8：环境引导优先于 UI 箭头）。

## 事件 ID。这个节点只响应这个事件。
@export var event_id: StringName = &"fog_creep"
## 雾完全起来时的能见距离（米）。越小越看不清。
@export var dense_end: float = 55.0
## 能见距离的移动速度（米/秒）。渐变而不是硬切：硬切会让玩家眼前一黑。
@export var blend_speed: float = 45.0
## 指向主场景中的 WorldEnvironment 节点。**只读**：环境由天气控制器写。
@export var environment_path: NodePath = ^"../../WorldEnvironment"

var _active: bool = false
var _environment: Environment


func _ready() -> void:
	add_to_group(&"world_event_effect")
	_environment = _resolve_environment()


func _process(delta: float) -> void:
	var controller := _weather_controller()
	if controller == null:
		return
	if _active:
		# 往浓处拉：**从基准起步**，一段一段往下压到 dense_end。
		# 不能从 0 起步——事件上限 0 的意思是「能见度上限 0 米」，那是一片黑。
		if controller.event_target < 0.0:
			controller.set_event_target(controller.baseline_without_event())
		var next := move_toward(controller.event_target, dense_end, blend_speed * delta)
		controller.set_event_target(next)
		return
	# 往回放：先抬回基准，再撤掉事件限制（撤掉时能见度已经等于基准，看不出跳变）。
	if controller.event_target < 0.0:
		return
	var base := controller.baseline_without_event()
	var released := move_toward(controller.event_target, base, blend_speed * delta)
	if is_equal_approx(released, base):
		controller.set_event_target(-1.0)
	else:
		controller.set_event_target(released)


## 世界事件接口。管理器在事件开始与结束时调用它。
func apply_world_event(_event_id: StringName, active: bool) -> void:
	_active = active
	GameLog.info("雾提前切换", {"active": active})


## 供测试用：事件是否处于生效状态。
func is_active() -> bool:
	return _active


## 供测试用：当前能见距离（雾的远端）。
##
## 读的是**环境里的真实值**，不是控制器算出来的目标值——
## 玩家看到的是环境。
func visibility() -> float:
	if _environment == null:
		_environment = _resolve_environment()
	if _environment == null:
		return 0.0
	return _environment.fog_depth_end


func _resolve_environment() -> Environment:
	var world_environment := get_node_or_null(environment_path) as WorldEnvironment
	if world_environment == null:
		return null
	if world_environment.environment == null:
		world_environment.environment = Environment.new()
	return world_environment.environment


## 天气控制器。环境雾由它独家写。
func _weather_controller() -> WeatherController:
	return get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
