class_name RangerStation
extends Node3D
## 废弃守林站：垂直切片的第四个区域（docs/game-design.md §5.1）。
##
## 与营地、猎人营地一样不参与分块——它只有二十几米见方，常驻世界里。
##
## 选点 (120, -240)：实测坡度 0.022、植被密度 0.41，是松木林里少有的缓坡空地；
## 离营地约 240 m、离猎人营地遗址约 75 m，走进去要穿过一片密林。
##
## 交互物（三处勘测桩 + 无线电）由场景摆位，高度在这里统一贴地：
## 站点本身贴在中心高度上，但缓坡上各点高度不同，逐件查高度场才不会悬空。

@onready var props: RangerStationBuilder = $AuthoredProps

var _field: TerrainField = null


func _ready() -> void:
	add_to_group(&"ranger_station")

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("RangerStation 必须挂在 ChunkedWorld 下")
		return
	_field = world.field

	var center := global_position
	global_position = Vector3(center.x, _field.height_at(center.x, center.z), center.z)

	props.build(_field, Vector2(global_position.x, global_position.z))
	_ground_interactables()
	GameLog.info("守林站就绪", {"position": global_position})


## 把 Interactables 下每个节点贴到它所在位置的地面，再叠加作者写的高度偏移。
func _ground_interactables() -> void:
	var container := get_node_or_null("Interactables") as Node3D
	if container == null:
		return
	var origin := Vector2(global_position.x, global_position.z)
	for child in container.get_children():
		var node := child as Node3D
		if node == null:
			continue
		var local := Vector2(node.position.x, node.position.z)
		var ground := _field.height_at(origin.x + local.x, origin.y + local.y)
		var offset := node.position.y
		node.position = Vector3(local.x, ground - global_position.y + offset, local.y)
