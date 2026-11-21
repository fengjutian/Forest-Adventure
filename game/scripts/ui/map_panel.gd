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


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## 地标列表：每项 {id, name, pos: Vector2（世界 XZ）, kind}。
func set_landmarks(landmarks: Array) -> void:
	_landmarks = landmarks
	queue_redraw()


func get_landmark_names() -> Array[String]:
	var names: Array[String] = []
	for entry in _landmarks:
		names.append(String(entry.get("name", "")))
	return names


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
		draw_circle(point, 4.0, color)
		draw_string(
			font, point + Vector2(8.0, 4.0), String(entry.get("name", "")),
			HORIZONTAL_ALIGNMENT_LEFT, -1.0, 12, Color(0.22, 0.17, 0.1)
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
