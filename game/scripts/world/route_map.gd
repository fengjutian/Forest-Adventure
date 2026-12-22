class_name RouteMap
extends RefCounted
## 路线表：世界坐标 → 路线。
##
## 路线表在 `res://resources/routes/routes.json`（单一事实源），
## 由 `res://tools/build_routes.gd` 生成成 `res://resources/routes/*.tres`，
## 这里只负责读与查。
##
## **为什么路线单独一张表**：区表（`regions.json`）描述「这一区长什么样、
## 走进去是什么规则」，路线表描述「这一区有哪些具体入口」——
## 与地点表（`sites.json`）是同一个分工。
##
## **加载是懒的**：谁第一次用谁触发。生成器与校验器在 `--script` 模式下跑，
## 那时资源系统还没准备好，不能在类初始化时就去读资源。

const ROUTE_DIR := "res://resources/routes/"

static var _routes: Array[RouteDefinition] = []
static var _loaded := false


## 读一次路线资源。读过了就直接返回。
static func ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true

	var dir := DirAccess.open(ROUTE_DIR)
	if dir == null:
		push_warning("路线资源目录读不到：%s" % ROUTE_DIR)
		return

	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var route := load(ROUTE_DIR.path_join(file_name)) as RouteDefinition
		if route == null:
			push_warning("路线资源类型不对：%s" % file_name)
			continue
		if route.id == &"":
			push_warning("路线资源缺 id：%s" % file_name)
			continue
		_routes.append(route)


## 全部路线。测试用。
static func all() -> Array[RouteDefinition]:
	ensure_loaded()
	return _routes


## 按 id 找路线。找不到返回 null。
static func by_id(route_id: StringName) -> RouteDefinition:
	ensure_loaded()
	for route in _routes:
		if route.id == route_id:
			return route
	return null


## 路线通向哪一区。找不到返回 null。
static func owner_of(route: RouteDefinition) -> RegionDefinition:
	if route == null:
		return null
	return RegionMap.by_id(route.region_id)


## 这个坐标在哪条路线的走廊里。找不到返回 null。
##
## **离中线最近的那条算**：走廊可以叠着走（岭隘口的路与灯链的路会交叉），
## 玩家站在交叉口上时，按「最近的那条」判。
static func route_at(x: float, z: float) -> RouteDefinition:
	ensure_loaded()
	var best: RouteDefinition = null
	var best_distance := INF
	for route in _routes:
		var distance := route.distance_to(x, z)
		if distance > route.width * 0.5:
			continue
		if distance < best_distance:
			best_distance = distance
			best = route
	return best


## 通到某个区的路线。
static func routes_of(region_id: StringName) -> Array[RouteDefinition]:
	ensure_loaded()
	var result: Array[RouteDefinition] = []
	for route in _routes:
		if route.region_id == region_id:
			result.append(route)
	return result
