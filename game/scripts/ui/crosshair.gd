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

var _aiming: bool = false
var _charge: float = 0.0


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
