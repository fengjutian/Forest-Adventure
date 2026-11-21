class_name CompassBar
extends Control
## 指南针条：以玩家朝向为中心的方位带（docs/game-design.md §4.2）。
##
## 设计上「提供方向，不提供目标箭头」——这里只有方位刻度与 N/E/S/W，
## 不画任何任务目标。玩家得自己把地形和方位对起来。
##
## 控件本身始终存在，显不显示由 HUD 控制（按住 C 才显示）。

## 条带覆盖的方位范围（度）。120° 足够看清前后左右，又不至于读数太挤。
const SPAN_DEGREES := 120.0
## 每格刻度间隔（度）。
const TICK_STEP := 5
## 主刻度间隔（度）——只有主刻度画长线。
const MAJOR_STEP := 15
## 条带高度（像素），方位数字画在它下面。
const BAR_HEIGHT := 30.0
## 八个方位的显示文本。
const CARDINALS := [
	[0, "N"], [45, "NE"], [90, "E"], [135, "SE"],
	[180, "S"], [225, "SW"], [270, "W"], [315, "NW"],
]

var _bearing: float = 0.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## 设置当前方位（0 = 北，顺时针增大）。
func set_bearing(value: float) -> void:
	var normalized := fposmod(value, 360.0)
	if is_equal_approx(normalized, _bearing):
		return
	_bearing = normalized
	queue_redraw()


func get_bearing() -> float:
	return _bearing


func _draw() -> void:
	var center := size * 0.5
	var pixels_per_degree := size.x / SPAN_DEGREES
	var half_span := SPAN_DEGREES * 0.5
	var font := ThemeDB.fallback_font

	# 条带底
	draw_rect(
		Rect2(Vector2(0.0, 0.0), Vector2(size.x, BAR_HEIGHT)),
		Color(0.05, 0.06, 0.07, 0.62)
	)

	# 刻度：每 5° 一根，15° 的主刻度更长
	for step in range(-int(half_span), int(half_span) + 1, TICK_STEP):
		var absolute := int(round(_bearing)) + step
		var x := center.x + float(step) * pixels_per_degree
		var major := absolute % MAJOR_STEP == 0
		var height := 9.0 if major else 4.0
		var color := Color(1.0, 1.0, 1.0, 0.55 if major else 0.28)
		draw_line(
			Vector2(x, BAR_HEIGHT - height), Vector2(x, BAR_HEIGHT - 1.0), color, 1.0
		)

	# 方位字母：只画落在可见范围内的
	for entry in CARDINALS:
		var delta := wrapf(float(entry[0]) - _bearing, -180.0, 180.0)
		if absf(delta) > half_span:
			continue
		var x := center.x + delta * pixels_per_degree
		var north := String(entry[1]) == "N"
		var color := Color(0.96, 0.72, 0.42) if north else Color(0.88, 0.9, 0.87)
		draw_string(
			font, Vector2(x - 10.0, 13.0), String(entry[1]),
			HORIZONTAL_ALIGNMENT_CENTER, 20.0, 11, color
		)

	# 中心指针：当前朝向
	draw_line(
		Vector2(center.x, BAR_HEIGHT - 6.0), Vector2(center.x, BAR_HEIGHT),
		Color(1.0, 1.0, 1.0, 0.9), 2.0
	)

	# 方位读数
	draw_string(
		font, Vector2(0.0, BAR_HEIGHT + 15.0), "%03d°" % (int(round(_bearing)) % 360),
		HORIZONTAL_ALIGNMENT_CENTER, size.x, 12, Color(1.0, 1.0, 1.0, 0.78)
	)
