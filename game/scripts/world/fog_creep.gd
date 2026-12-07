class_name FogCreep
extends Node
## 雾提前（世界事件 `fog_creep` 的表现节点）。
##
## 夜里的雨或雾会把林子里的雾逼出来，能见度掉下来。
## 守林员的录音里那句「雾提前了六周」说的就是这件事
## （docs/game-design.md §11 决策 D2 的背景）。
##
## **它只改雾的远端**（`fog_depth_end`）：天气决定基准能见度，
## 本节点在事件期间把远端往近处拉，事件结束再放回天气的基准值。
## 天气切换与事件生效因此不会互相覆盖——天气写它的基准，本节点写它的目标。
##
## 雾起来之后玩家靠溪水声与地标辨方向
## （docs/open-world-design.md §8：环境引导优先于 UI 箭头）。

## 事件 ID。这个节点只响应这个事件。
@export var event_id: StringName = &"fog_creep"
## 雾完全起来时的能见距离（米）。越小越看不清。
@export var dense_end: float = 55.0
## 能见距离的移动速度（米/秒）。渐变而不是硬切：硬切会让玩家眼前一黑。
@export var blend_speed: float = 45.0
## 指向主场景中的 WorldEnvironment 节点。
@export var environment_path: NodePath = ^"../../WorldEnvironment"

var _active: bool = false
var _environment: Environment


func _ready() -> void:
	add_to_group(&"world_event_effect")
	_environment = _resolve_environment()


func _process(delta: float) -> void:
	if _environment == null:
		_environment = _resolve_environment()
		if _environment == null:
			return
	var baseline := _weather_baseline()
	var target := dense_end if _active else baseline
	var current := _environment.fog_depth_end
	# 事件没生效时只在「比天气基准更浓」的情况下往回拉：
	# 天气自己写好的能见度不该被本节点拖着慢慢变。
	if not _active and current >= baseline - 0.5:
		return
	var next := move_toward(current, target, blend_speed * delta)
	if not is_equal_approx(next, current):
		_environment.fog_depth_end = next


## 世界事件接口。管理器在事件开始与结束时调用它。
func apply_world_event(_event_id: StringName, active: bool) -> void:
	_active = active
	GameLog.info("雾提前切换", {"active": active})


## 供测试用：事件是否处于生效状态。
func is_active() -> bool:
	return _active


## 供测试用：当前能见距离（雾的远端）。
func visibility() -> float:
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


## 天气决定的基准能见距离。取不到天气控制器时用天气表的默认值。
func _weather_baseline() -> float:
	var controller := get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
	if controller == null:
		return 380.0
	return float(WeatherController.FOG_END.get(controller.current_weather, 380.0))
