class_name FastTravelPoint
extends Marker3D
## 快速旅行点：玩家去过的据点，可以从地图直接传送过去。
##
## **为什么要有这个**：第一章把营地到山脊的距离拉到了 380 m，
## 而雾林那一章还要再往北走。走一趟是一回事，
## 为了拿一块板子来回两趟就是另一回事了。
##
## **解锁条件是「去过」**，不是「剧情解锁」：
## 玩家到了那个地方、看见了那里有什么，那个地方就成了一个落脚点。
## 没去过的地方不给传送——那不是快速旅行，是剧透。

## 稳定 ID。进日志与存档用。
@export var fast_travel_id: StringName = &""
## 显示名。地图菜单上写的就是它。
@export var display_name: String = ""
## 关联的地点 ID。填了的话：发现过那个地点才能用。
@export var location_id: StringName = &""
## 需要的世界旗标。填了的话：旗标置上了才能用。
@export var unlock_flag: StringName = &""


func _ready() -> void:
	add_to_group(&"fast_travel_point")


## 现在能不能用。
func is_unlocked() -> bool:
	if unlock_flag != &"" and not GameState.get_flag(unlock_flag):
		return false
	if location_id != &"" and not GameState.is_location_discovered(location_id):
		return false
	return true


## 传送落点。高度由地形决定，这里只给水平位置。
func destination() -> Vector3:
	return global_position
