class_name MapPanel
extends Control
## 纸质地图（docs/game-design.md §4.2、docs/open-world-design.md §7）。
##
## 设计约束很明确：**不显示实时 GPS 位置**。地图给的是世界轮廓、已发现的地标和比例尺，
## 玩家得靠营地、溪谷、山脊这些地标自己对位置——所以这里刻意不画玩家标记。
##
## 地图数据由 HUD 组装后传进来（`set_landmarks`），本控件不读 GameState：
## 这样它也能被过场、任务界面复用。

## 世界边长（米）。切片是 1 km × 1 km（docs/technical-design.md §5.1）。
const WORLD_SIZE := 1024.0
## 纸面相对窗口的留白。
const SHEET_MARGIN := 90.0
## 比例尺长度（米）。
const SCALE_BAR_METERS := 100.0

var _landmarks: Array = []
## 可用的快速旅行落脚点。每项 {id, name, pos: Vector2（世界 XZ）}。
var _fast_travel_points: Array = []


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## 地标列表：每项 {id, name, pos: Vector2（世界 XZ）, kind}。
func set_landmarks(landmarks: Array) -> void:
	_landmarks = landmarks
	queue_redraw()


## 快速旅行落脚点。地图上按数字键选。
func set_fast_travel_points(points: Array) -> void:
	_fast_travel_points = points
	queue_redraw()


## 快速旅行落脚点的名字。测试用。
func get_fast_travel_names() -> Array[String]:
	var names: Array[String] = []
	for entry in _fast_travel_points:
		names.append(String(entry.get("name", "")))
	return names


func get_landmark_names() -> Array[String]:
	var names: Array[String] = []
	for entry in _landmarks:
		names.append(String(entry.get("name", "")))
	return names


## 地图上的全部地标条目。测试用。
##
## **为什么要给整个条目而不只给名字**：地标有三种画法
## （safe 绿点 / discovery 红点 / terrain），
## 「据点画成 safe」这件事光看名字是验不出来的。
func get_landmark_entries() -> Array:
	return _landmarks


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var sheet := _sheet_rect()

	# 全屏压暗
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.03, 0.03, 0.03, 0.78))
	# 纸面
	draw_rect(sheet, Color(0.84, 0.80, 0.68))
	draw_rect(sheet, Color(0.32, 0.27, 0.18), false, 2.0)

	# 八分之一格网：1 km 的世界里每格 128 m
	#
	# 用 1px 实心矩形而不是 draw_line：线宽 1 的 draw_line 在这个缩放/对齐下
	# 会被抗锯齿摊到两个像素上，纸色背景下几乎看不见（实测截图里完全消失）。
	for i in range(1, 8):
		var t := float(i) / 8.0
		var x := roundf(sheet.position.x + sheet.size.x * t)
		var y := roundf(sheet.position.y + sheet.size.y * t)
		var line := Color(0.55, 0.48, 0.36, 0.75)
		draw_rect(Rect2(Vector2(x, sheet.position.y), Vector2(1.0, sheet.size.y)), line)
		draw_rect(Rect2(Vector2(sheet.position.x, y), Vector2(sheet.size.x, 1.0)), line)

	# 世界边界
	draw_rect(sheet, Color(0.32, 0.27, 0.18), false, 2.0)

	# 地标
	for entry in _landmarks:
		var point := world_to_sheet(entry.get("pos", Vector2.ZERO), sheet)
		var kind := String(entry.get("kind", "terrain"))
		var color := Color(0.27, 0.2, 0.12)
		if kind == "safe":
			color = Color(0.15, 0.42, 0.22)
		elif kind == "discovery":
			color = Color(0.55, 0.25, 0.15)
		elif kind == "recorded":
			# **望远镜记下的点**：空心菱形。
			#
			# **不用方框**：方框是快速旅行落脚点的画法（方框 + 编号）。
			# 两种东西画成同一个形状，玩家会把「我在那儿看见过」
			# 读成「那儿可以传送过去」——而记下来的点根本没有这个意思。
			var mark := Color(0.22, 0.30, 0.45)
			draw_polyline(_diamond_points(point, 6.0), mark, 1.5)
			draw_string(
				font, point + Vector2(9.0, 4.0), String(entry.get("name", "")),
				HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.16, 0.22, 0.36)
			)
			continue
		draw_circle(point, 4.0, color)
		draw_string(
			font, point + Vector2(8.0, 4.0), String(entry.get("name", "")),
			HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.22, 0.17, 0.1)
		)

	# 快速旅行落脚点：编号 + 名字，按数字键选。
	#
	# 画在纸面左上角：那一块本来是空的（山脊地标在正上方），
	# 挤在地标旁边会跟地名糊在一起。
	if not _fast_travel_points.is_empty():
		var list_origin := sheet.position + Vector2(18.0, 78.0)
		draw_string(
			font, list_origin, "快速旅行　按数字键",
			HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.33, 0.27, 0.17)
		)
		for index in _fast_travel_points.size():
			var entry: Dictionary = _fast_travel_points[index]
			var row := list_origin + Vector2(0.0, 17.0 + float(index) * 16.0)
			draw_string(
				font, row, "%d. %s" % [index + 1, String(entry.get("name", ""))],
				HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.22, 0.17, 0.1)
			)

	# 落脚点在图上的位置：方框 + 编号。
	for index in _fast_travel_points.size():
		var entry: Dictionary = _fast_travel_points[index]
		var marker := world_to_sheet(entry.get("pos", Vector2.ZERO), sheet)
		draw_rect(Rect2(marker - Vector2(5.0, 5.0), Vector2(10.0, 10.0)),
			Color(0.2, 0.35, 0.5), false, 2.0)
		draw_string(
			font, marker + Vector2(7.0, 4.0), str(index + 1),
			HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.15, 0.28, 0.42)
		)

	# 北向箭头（地图上方 = 北，即世界 -Z）
	var north := sheet.position + Vector2(sheet.size.x - 46.0, 34.0)
	draw_line(north, north + Vector2(0.0, 26.0), Color(0.3, 0.22, 0.14), 2.0)
	draw_line(north, north + Vector2(-5.0, 8.0), Color(0.3, 0.22, 0.14), 2.0)
	draw_line(north, north + Vector2(5.0, 8.0), Color(0.3, 0.22, 0.14), 2.0)
	draw_string(
		font, north + Vector2(-4.0, -4.0), "N",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 13, Color(0.3, 0.22, 0.14)
	)

	# 比例尺：100 m
	var scale_px := SCALE_BAR_METERS / WORLD_SIZE * sheet.size.x
	var scale_origin := sheet.position + Vector2(18.0, sheet.size.y - 22.0)
	draw_line(scale_origin, scale_origin + Vector2(scale_px, 0.0), Color(0.25, 0.2, 0.13), 2.0)
	draw_line(scale_origin + Vector2(0.0, -4.0), scale_origin + Vector2(0.0, 4.0),
		Color(0.25, 0.2, 0.13), 2.0)
	draw_line(scale_origin + Vector2(scale_px, -4.0), scale_origin + Vector2(scale_px, 4.0),
		Color(0.25, 0.2, 0.13), 2.0)
	draw_string(
		font, scale_origin + Vector2(0.0, -8.0), "100 m",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11, Color(0.25, 0.2, 0.13)
	)

	# 标题与说明
	draw_string(
		font, sheet.position + Vector2(18.0, 30.0), "纸地图",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 17, Color(0.22, 0.17, 0.1)
	)
	draw_string(
		font, sheet.position + Vector2(18.0, 50.0),
		"不显示实时位置　·　用营地、溪谷与山脊定位",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11, Color(0.33, 0.27, 0.17)
	)
	# 图例：**记下的点与走到的点不是一回事**，图上得能分出来。
	_draw_legend(font, sheet)


## 画图例：走到的（圆点）与记下的（菱形）。
##
## **图例里的符号是画出来的，不是打字打出来的**：
## 字体里未必有「◇」这个字形，而图例画错了比没有图例更糟——
## 玩家照着图例在图上找菱形，找到的却是另一种形状。
## 顺带保证图例和实际画法一致：图例圆点就是地标的实心圆点。
func _draw_legend(font: Font, sheet: Rect2) -> void:
	var origin := sheet.position + Vector2(18.0, 64.0)
	var text_color := Color(0.33, 0.27, 0.17)
	var mark_color := Color(0.22, 0.30, 0.45)

	# 走到的：实心圆点，和地标的画法一样。
	draw_circle(origin + Vector2(4.0, -4.0), 3.5, Color(0.27, 0.2, 0.12))
	draw_string(font, origin + Vector2(13.0, 0.0), "走到过",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11, text_color)
	var walked_width := font.get_string_size(
		"走到过", HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11).x

	# 记下的：空心菱形。
	var diamond_center := origin + Vector2(13.0 + walked_width + 13.0, -4.0)
	draw_polyline(_diamond_points(diamond_center, 6.0), mark_color, 1.5)
	draw_string(font, origin + Vector2(13.0 + walked_width + 24.0, 0.0), "望远镜记下",
		HORIZONTAL_ALIGNMENT_LEFT, -1.0, 11, text_color)


## 菱形的顶点（首尾相接，闭合成一个圈）。
func _diamond_points(center: Vector2, radius: float) -> PackedVector2Array:
	return PackedVector2Array([
		center + Vector2(0.0, -radius),
		center + Vector2(radius, 0.0),
		center + Vector2(0.0, radius),
		center + Vector2(-radius, 0.0),
		center + Vector2(0.0, -radius),
	])


func _sheet_rect() -> Rect2:
	var side := minf(size.x, size.y) - SHEET_MARGIN * 2.0
	side = maxf(side, 200.0)
	return Rect2((size - Vector2(side, side)) * 0.5, Vector2(side, side))


## 世界坐标（XZ）→ 纸面坐标。
##
## 世界 -Z 是北，所以 z 越小越靠上：不翻转的话地图会南北颠倒。
func world_to_sheet(world_xz: Vector2, sheet: Rect2) -> Vector2:
	var normalized := (world_xz + Vector2(WORLD_SIZE, WORLD_SIZE) * 0.5) / WORLD_SIZE
	return sheet.position + normalized * sheet.size
