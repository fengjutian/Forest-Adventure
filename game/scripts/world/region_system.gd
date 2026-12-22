class_name RegionSystem
extends Node
## 生态区系统：玩家在哪一区，这一区就把世界的哪条规则打开。
##
## 它做三件事：
##
## 1. **按玩家位置查出当前区**，进区/出区时发 `region_changed`，
##    并在 HUD 上给一行一闪而过的提示（区域名）。
## 2. **把该区的能见度上限交给天气控制器**——基准能见度的所有者是它
##    （`WeatherController.effective_baseline`）：
##    天气写基准，区域压上限，「雾提前」事件往下拉。三者各写各的会互相覆盖。
## 3. **门槛**：旗标没开的区挡住玩家，并告诉他为什么进不去
##    （docs/open-world-design.md §8：临时边界必须有世界内反馈，不要透明墙）。
##
## 门槛用的是**世界旗标**而不是任务状态：山脊上的装置修好了就是修好了，
## 跟那条任务有没有被领走无关。

## 区域变了。参数：区 id、显示名。
signal region_changed(region_id: StringName, display_name: String)

## 玩家被门槛挡住。参数：区 id、给玩家看的理由。
signal region_blocked(region_id: StringName, message: String)

## 能见度上限的过渡速度（米/秒）。硬切会让玩家眼前一黑。
##
## 420 m（晴天的基准）↔ 70 m（雾林的上限）之间要走 350 m，
## 90 m/s 意味着走进雾林大约四秒里雾一点点浓起来。
@export var blend_speed: float = 90.0
## 挡住玩家时提示的重复间隔（秒）。不让提示刷屏。
@export var block_notice_interval: float = 2.0
## 提示停留时长（秒）。
@export var notice_seconds: float = 4.0
## 离关口多远之内才提示「这条路为什么走不通」（米）。
@export var route_notice_radius: float = 12.0

var _player: Player
var _weather: WeatherController
var _hud: HUD
var _current: RegionDefinition
## 已经报过第一个区了吗。
##
## **启动时所在的区不提示**：玩家一睁眼就看到「松木林」三个字是噪声，不是引导。
## 区域名要在**跨区**的时候才有用——那是「你到了新地方」的信号。
var _announced: bool = false
## 当前推给天气的能见度上限（米）。0 = 没有上限。
var _limit: float = 0.0
var _limit_target: float = 0.0
var _last_block_notice: float = -999.0
## 路线门槛提示的最后一次时间。跟区块的提示分开算：
## 两条提示的节奏不一样，混在一起会互相吞掉。
var _last_route_notice: float = -999.0


func _ready() -> void:
	add_to_group(&"region_system")


func _process(delta: float) -> void:
	if _player == null:
		_player = get_tree().get_first_node_in_group(&"player") as Player
		if _player == null:
			return
	if _weather == null:
		_weather = get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
		if _weather == null:
			return

	var region := RegionMap.region_at_z(_player.global_position.z)
	if region != null and region != _current:
		_enter_region(region)
	_check_route_gate()
	_update_limit(delta)


## 进入一个区。门槛没开就把玩家挡回去。
func _enter_region(region: RegionDefinition) -> void:
	if region.is_gated() and not RegionGate.is_open(region):
		_block(region)
		return
	_current = region
	_limit_target = region.visibility_cap
	region_changed.emit(region.id, region.display_name)
	# **转发到全局总线**：别处想知道「玩家现在在哪一区」听这一条，
	# 不要各自去查坐标。音频层靠它切换生态区专属的声景。
	EventBus.region_changed.emit(region.id, region.display_name)
	if _announced:
		_notice(region.display_name, false)
	else:
		_announced = true
	GameLog.info("进入生态区", {"region": region.id, "visibility_cap": region.visibility_cap})


## 把玩家挡在区外，并说明为什么。
func _block(region: RegionDefinition) -> void:
	# 推回边界的内侧。只改 z：高度交给物理（地形在边界附近是山脊）。
	_player.global_position.z = region.z_max + 1.0
	_player.velocity.z = 0.0
	var now := Time.get_ticks_msec() / 1000.0
	if now - _last_block_notice >= block_notice_interval:
		_last_block_notice = now
		_notice(region.gate_message)
		region_blocked.emit(region.id, region.gate_message)
		GameLog.info("生态区未开放", {"region": region.id})


## 路线的门槛：玩家走近一条关着的路时，给一句为什么。
##
## **区的理由优先**：区还没开的时候，挡路的是区（岭上的装置没响），
## 这时再说「倒木拖不动」是把两件事说反了。
##
## **只在关口附近才说**：走廊有一百米长，站在南头就说「倒木拖不动」太早。
func _check_route_gate() -> void:
	if _player == null:
		return
	var position := _player.global_position
	var route := RouteMap.route_at(position.x, position.z)
	if route == null or not route.is_gated():
		return
	var region := RouteMap.owner_of(route)
	if region == null or not RegionGate.is_open(region):
		return
	if RouteGate.is_open(route):
		return
	var distance := Vector2(position.x, position.z).distance_to(route.gate_point())
	if distance > route_notice_radius:
		return
	var now := Time.get_ticks_msec() / 1000.0
	if now - _last_route_notice < block_notice_interval:
		return
	_last_route_notice = now
	_notice(route.gate_message)
	GameLog.info("路线未开放", {"route": route.id, "distance": distance})


## 能见度上限的过渡。
##
## **上限值只在 (0, 天气基准] 这一段里动**：
## 0 在天气控制器里表示「没有上限」，把它当成普通数字往上爬的话，
## 中间那些小值会把能见度压到接近 0（一帧黑屏），
## 而且每写一次上限就会重写环境，把「雾提前」的效果顶回去。
##
## 所以三种情况分开走：
## - 这一区**没有**上限：什么都不做（保持 0 = 不限）。
## - 从有上限的区**走出来**：把上限抬到天气基准，再撤掉它——
##   雾在这一路上渐渐散开。
## - 走进**有**上限的区：从天气基准往下压到目标值。
##   直接从 0 起步的话，每一个中间值都远小于目标，能见度会先塌到 0 再爬起来。
func _update_limit(delta: float) -> void:
	var baseline := _weather.weather_baseline()
	var target := _limit_target

	if target <= 0.0:
		if _limit <= 0.0:
			_push_limit(0.0)
			return
		var released := move_toward(_limit, baseline, blend_speed * delta)
		_push_limit(0.0 if is_equal_approx(released, baseline) else released)
		return

	var current := _limit if _limit > 0.0 else baseline
	_push_limit(move_toward(current, target, blend_speed * delta))


func _push_limit(value: float) -> void:
	if is_equal_approx(_limit, value):
		return
	_limit = value
	_weather.set_visibility_cap(value)


## 给 HUD 一行提示。
##
## ``force`` false：区域名是低优先级信息，**不覆盖**还没过期的提示
## （比如刚传送完的那条「已到达…」比「松木林」有用）。
func _notice(text: String, force: bool = true) -> void:
	if _hud == null:
		_hud = _find_hud()
	if _hud == null:
		return
	_hud.show_notice(text, notice_seconds, force)


func _find_hud() -> HUD:
	for node in get_tree().get_nodes_in_group(&"hud"):
		var hud := node as HUD
		if hud != null:
			return hud
	return null


# ------------------------------------------------------------------ 测试接口

## 当前所在的区。查不到区返回 null。
func current_region() -> RegionDefinition:
	return _current


## 当前推给天气的能见度上限（米）。0 = 没有上限。
func visibility_limit() -> float:
	return _limit


## 当前区的门槛是否开着。查不到区按「开着」算。
func current_region_open() -> bool:
	if _current == null:
		return true
	return RegionGate.is_open(_current)


## 测试用：把提示的节流清掉。
##
## 提示两秒内不重复（免得刷屏）。测试里连续要好几次提示时，
## 节流会把后几条吞掉——那就量不到「这次提示说的是哪一条理由」。
func reset_notice_throttle() -> void:
	_last_block_notice = -999.0
	_last_route_notice = -999.0
