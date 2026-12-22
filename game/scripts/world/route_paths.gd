class_name RoutePaths
extends Node3D
## 沿每一条路线清出一条路来。
##
## **路线表是唯一事实源**（`res://resources/routes/routes.json`）：
## 中线写在表里，这里把每条路线沿线的树清掉——路的两侧不该长树，
## 不然一条路走到一半就断成一截一截的（`FogLanterns` 的灯链就是这么断的：
## 灯与灯之间长出树来，灯还亮着，玩家看不见「一串」）。
##
## **必须在区块建起来之前登记**：区块的植被是建块时按这组区域筛出来的
## （`ChunkedWorld.register_clearance`）。这个节点挂在 `ChunkedWorld` 下，
## 子节点的 `_ready` 早于父节点的，所以来得及。
##
## **清的只是路，不是林子**：清林区是沿中线的一条窄带，
## 两侧的树照旧。雾林本来就密得只剩十几米视线，
## 把整片林子剃光不是「路」，是「空地」。

## 分组。测试用它找这条路网。
const PATH_GROUP := &"route_paths"

var _routes: Array[RouteDefinition] = []


func _ready() -> void:
	add_to_group(PATH_GROUP)
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		GameLog.error("RoutePaths 找不到分块世界，路没有清出来")
		return
	_routes = RouteMap.all()
	for route in _routes:
		_clear_route(world, route)
	GameLog.info("路线走廊已清出", {"routes": _routes.size()})


## 把一条路线沿线清出来。
##
## **采样间距小于清林半径**：清林区是一个个圆，
## 间距比半径大的话，圆与圆之间会留下缝——缝里照样长树，
## 「清了」和「连得起来」是两件事。
func _clear_route(world: ChunkedWorld, route: RouteDefinition) -> void:
	if route.points.size() < 2:
		return
	var radius := route.clear_radius
	if radius <= 0.0:
		return
	var spacing := radius * 0.8
	var total := route.length()
	if total <= 0.001:
		return
	var steps := maxi(int(ceil(total / spacing)), 1)
	for index in range(steps + 1):
		var point := route.point_at(float(index) / float(steps))
		world.register_clearance(point, radius)


## 清过的路线。测试用。
func routes() -> Array[RouteDefinition]:
	return _routes.duplicate()
