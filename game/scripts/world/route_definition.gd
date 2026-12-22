class_name RouteDefinition
extends Resource
## 一条路线：连通相邻两个区的一条走廊。
##
## **不要手写 .tres**：路线写在路线表 `res://resources/routes/routes.json`
## 里，由 `res://tools/build_routes.gd` 生成成 `res://resources/routes/*.tres`。
##
## 一条路线回答两个问题：
## 1. **怎么走**：中线 `points`（世界 XZ 折线）+ 走廊宽度 `width`；
## 2. **什么条件才能走**：`gate_flag`（世界旗标）+ `gate_message`（给玩家看的理由）。
##
## **路线与区是两层门槛**：
## 雾林整个区要等岭上的装置响（区的旗标 `fog_forest_open`）；
## 而西坡的碎石沟还要等沟口的倒木被拖开（路线自己的旗标）。
## 区开着不代表每条路都开着——这是「一条路一个条件」的意思。
##
## **坐标只有一份**：中线写在路线表里，地形（`carve_depth`）与清林宽度
## （`clear_radius`）都由这一份推出来。别处不许再抄一份坐标——
## 抄的那份迟早跟表里对不上，而且对不上时没人会发现。

## 路线 id。稳定 ID，进存档与日志用。
@export var id: StringName = &""
## 显示名。HUD 提示与地图上写的就是它。
@export var display_name: String = ""
## 通向哪一区。**外键**：指向区表里真实存在的区。
@export var region_id: StringName = &""
## 这一条路线自己的门槛（世界旗标）。空 = 只受区的门槛管。
@export var gate_flag: StringName = &""
## 路线没开时给玩家看的理由。
##
## **有旗标就必须有理由**：玩家撞上关着的路却不知道为什么，
## 那就是一堵透明墙（docs/open-world-design.md §8）。
@export var gate_message: String = ""
## 走廊中线（世界 XZ）。从相邻区那头穿过分界线进到区里。
@export var points: PackedVector2Array = PackedVector2Array()
## 走廊的宽（米）。玩家在这条走廊里，就是在「走这条路线」。
@export var width: float = 9.0
## 沿中线清出来的半径（米）。路的两侧不该长树。
@export var clear_radius: float = 4.2
## 这条路挖出来的地形深度（米）。0 = 不挖（走的是现成的隘口）。
@export var carve_depth: float = 0.0
## 挖出来的地形半宽（米）。
@export var carve_width: float = 6.0
## 所属区的 z 区间（生成器写入）。用来算路线与分界线的交点。
@export var region_z_min: float = 0.0
@export var region_z_max: float = 0.0


## 这条路线自己有没有门槛。
func is_gated() -> bool:
	return gate_flag != &""


## 点到中线的距离（米）。
func distance_to(x: float, z: float) -> float:
	var point := Vector2(x, z)
	if points.is_empty():
		return INF
	if points.size() == 1:
		return point.distance_to(points[0])
	var best := INF
	for index in range(1, points.size()):
		var from := points[index - 1]
		var to := points[index]
		var segment := to - from
		var length_squared := segment.length_squared()
		var t := 0.0
		if length_squared > 0.0001:
			t = clampf((point - from).dot(segment) / length_squared, 0.0, 1.0)
		best = minf(best, point.distance_to(from + segment * t))
	return best


## 这个点是不是在这条走廊里。
func contains_point(x: float, z: float) -> bool:
	return distance_to(x, z) <= width * 0.5


## 中线总长（米）。
func length() -> float:
	var total := 0.0
	for index in range(1, points.size()):
		total += points[index - 1].distance_to(points[index])
	return total


## 按弧长比例取中线上的点。0 = 起点，1 = 终点。
func point_at(t: float) -> Vector2:
	if points.is_empty():
		return Vector2.ZERO
	if points.size() == 1:
		return points[0]
	var total := length()
	if total <= 0.001:
		return points[0]
	var remaining := clampf(t, 0.0, 1.0) * total
	for index in range(1, points.size()):
		var from := points[index - 1]
		var to := points[index]
		var segment_length := from.distance_to(to)
		if remaining <= segment_length or index == points.size() - 1:
			return from.lerp(to, clampf(remaining / maxf(segment_length, 0.001), 0.0, 1.0))
		remaining -= segment_length
	return points[points.size() - 1]


## 关口：路线与分界线（区的边界）的交点。
##
## **摆件与判定都落在它上面**：倒木横在关口，判定也发生在关口。
## 两处各算一次的话，早晚会对不上。
func gate_point() -> Vector2:
	if points.is_empty():
		return Vector2.ZERO
	if points.size() == 1:
		return points[0]
	for index in range(1, points.size()):
		var from := points[index - 1]
		var to := points[index]
		var boundaries: Array[float] = [region_z_min, region_z_max]
		for boundary in boundaries:
			var from_side: float = from.y - boundary
			var to_side: float = to.y - boundary
			# 一头在这条分界线上、另一头在另一边 = 穿过了它。
			if from_side * to_side > 0.0:
				continue
			if is_equal_approx(from.y, to.y):
				continue
			var t := (boundary - from.y) / (to.y - from.y)
			return from.lerp(to, clampf(t, 0.0, 1.0))
	# 没穿过分界线：退回到离分界线最近的那个点。
	var best := points[0]
	var best_distance := INF
	for point in points:
		var distance := minf(absf(point.y - region_z_min), absf(point.y - region_z_max))
		if distance < best_distance:
			best_distance = distance
			best = point
	return best


## 关口处的走向（单位向量）。摆件顺着它摆。
func gate_tangent() -> Vector2:
	if points.size() < 2:
		return Vector2.UP
	var gate := gate_point()
	var best := points[0]
	var best_distance := INF
	for point in points:
		var distance := point.distance_to(gate)
		if distance < best_distance:
			best_distance = distance
			best = point
	var index := points.find(best)
	if index < points.size() - 1:
		var direction := points[index + 1] - points[index]
		if direction.length_squared() > 0.0001:
			return direction.normalized()
	if index > 0:
		var direction := points[index] - points[index - 1]
		if direction.length_squared() > 0.0001:
			return direction.normalized()
	return Vector2.UP


## 走廊的法线（垂直于中线）。摆件按它分到两侧。
func gate_normal() -> Vector2:
	var tangent := gate_tangent()
	return Vector2(-tangent.y, tangent.x)
