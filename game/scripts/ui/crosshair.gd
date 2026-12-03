class_name Crosshair
extends Control
## 准星。极简十字，不使用强烈描边（docs/first-scene-design.md §9.1）。
##
## 瞄准时张开一点，蓄力时随蓄力比例收拢，给出「拉满了」的视觉反馈。

@export var extent: float = 6.0
@export var thickness: float = 1.5
@export var gap: float = 4.0
@export var color: Color = Color(1.0, 1.0, 1.0, 0.75)
## 瞄准时额外的张开量。
@export var aim_spread: float = 5.0
## 蓄力时的收拢量。
@export var charge_spread: float = 3.0
## 手臂疲劳/手抖带来的额外张开量（稳定度 0 时全开）。
@export var fatigue_spread: float = 9.0

var _aiming: bool = false
var _charge: float = 0.0
## 稳不稳：1 = 完全稳，0 = 最不稳。
var _stability: float = 1.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func set_aiming(aiming: bool) -> void:
	if _aiming == aiming:
		return
	_aiming = aiming
	queue_redraw()


func set_charge(charge: float) -> void:
	var clamped := clampf(charge, 0.0, 1.0)
	if is_equal_approx(clamped, _charge):
		return
	_charge = clamped
	queue_redraw()


## 手臂疲劳 / 连射手抖 → 准星张开。
##
## **必须和箭实际的散布用同一个数值**（`Bow.get_stability()`）：
## 箭的散布角是由同一个稳定度算出来的，所以玩家看到的开合
## 真的对应着箭会偏出去的方向。
## 只画不散是骗人——玩家会以为是自己手滑。
func set_stability(stability: float) -> void:
	var clamped := clampf(stability, 0.0, 1.0)
	if is_equal_approx(clamped, _stability):
		return
	_stability = clamped
	queue_redraw()


## 当前的稳定度。供测试断言「准星与箭用的是同一个数」。
func get_stability() -> float:
	return _stability


## 准星在控件局部坐标里的中心。
##
## 控件是以屏幕中心为锚点的方块，中心就是 size 的一半。
## 暴露成方法是为了让测试能直接断言「准星画在正中」——
## 之前这里用的是 extent/2（= 3 px，线宽的一半），
## 准星实际画在控件的左上角附近，偏出屏幕中心 13 px。
func get_crosshair_center() -> Vector2:
	var c := size * 0.5
	if c.x < 1.0 or c.y < 1.0:
		c = Vector2(extent, extent)
	return c


func _draw() -> void:
	# 准星必须画在**控件的正中心**。
	#
	# 控件是以屏幕中心为锚点、上下左右各偏 16 px 的 32×32 方块，
	# 它的原点 (0,0) 在左上角，不在中心。
	# 之前拿 extent / 2（= 3 px，就是线宽的一半）当中心，
	# 准星实际落在 (944+3, 524+3) = (947, 527)，
	# 比屏幕中心 (960, 540) 偏了 13 px——
	# 箭尖明明压在正中，屏幕上的准星却偏在一角，看着像箭没对准。
	var center := get_crosshair_center()
	var current_gap := gap
	if _aiming:
		current_gap += aim_spread
	current_gap -= charge_spread * _charge
	# 疲劳与手抖：稳定度越低，张开越大。
	# 蓄力的收拢先算，再叠疲劳——满蓄力死举时张开量会盖过收拢量，
	# 准星**确实会散开**，这就是玩家能看见的代价。
	current_gap += fatigue_spread * (1.0 - _stability)
	current_gap = maxf(1.0, current_gap)

	var alpha := 0.75 + 0.25 * _charge
	var draw_color := color
	draw_color.a = alpha

	draw_line(
		Vector2(center.x - current_gap - extent, center.y),
		Vector2(center.x - current_gap, center.y), draw_color, thickness
	)
	draw_line(
		Vector2(center.x + current_gap, center.y),
		Vector2(center.x + current_gap + extent, center.y), draw_color, thickness
	)
	draw_line(
		Vector2(center.x, center.y - current_gap - extent),
		Vector2(center.x, center.y - current_gap), draw_color, thickness
	)
	draw_line(
		Vector2(center.x, center.y + current_gap),
		Vector2(center.x, center.y + current_gap + extent), draw_color, thickness
	)
