class_name FastTravel
extends Node
## 快速旅行：把玩家送到去过的据点。
##
## **规则**：
## - 去过的地点才能传送（`FastTravelPoint.is_unlocked`）。
## - 落点高度按地形算：岭上的据点不是平地，直接落下去会穿模。
## - 传送不改变任何世界状态：旗标、任务、背包都不动。
##   它只是换了个位置。
##
## 菜单在地图上：M 打开地图，按数字键选落脚点。

## 传送成功。参数：据点 id、显示名。
signal travelled(point_id: StringName, display_name: String)

## 地形节点加入该分组后可提供地面高度（实现 height_at 的节点即可）。
const TERRAIN_GROUP := &"terrain"


func _ready() -> void:
	add_to_group(&"fast_travel")
	GameLog.info("快速旅行就绪")


## 当前可用的落脚点。**按 id 排序**，菜单顺序才不会随场景加载顺序乱跳。
func available_points() -> Array[FastTravelPoint]:
	var points: Array[FastTravelPoint] = []
	for node in get_tree().get_nodes_in_group(&"fast_travel_point"):
		var point := node as FastTravelPoint
		if point == null or not point.is_unlocked():
			continue
		points.append(point)
	points.sort_custom(func(a: FastTravelPoint, b: FastTravelPoint) -> bool:
		return String(a.fast_travel_id) < String(b.fast_travel_id))
	return points


## 传送到某个落脚点。返回 false 表示没去成（找不到玩家、找不到地形）。
func travel_to(point: FastTravelPoint) -> bool:
	if point == null:
		return false
	var player := get_tree().get_first_node_in_group(&"player") as Player
	if player == null:
		GameLog.warn("找不到玩家，快速旅行未执行")
		return false

	var target := point.destination()
	var terrain := get_tree().get_first_node_in_group(TERRAIN_GROUP) as Node3D
	if terrain != null and terrain.has_method("height_at"):
		target.y = float(terrain.call("height_at", target.x, target.z)) + 0.05

	# **走 teleport_to**：传送要把「坠落记录」一起清掉——
	# 玩家正落在山崖上时传过来，落地就会被算成摔了一跤。
	player.teleport_to(target)
	travelled.emit(point.fast_travel_id, point.display_name)
	GameLog.info("快速旅行", {"point": point.fast_travel_id, "position": target})
	return true
