class_name RidgeSignal
extends Node3D
## 山脊信号装置：垂直切片之后的**第一章**（雾林的入口）。
##
## 裁决 D2 把垂直切片收在守林站，山脊信号装置划归完整版（docs/game-design.md §11）。
## 这一章就是补上那一段：守林站里找到的反射板 → 岭上装回基座 → 装置响 → 雾林开。
##
## 选点 (-30, -380)：主山脊（z = -340）的北肩，比岭脊低一截但仍在高处。
## 装置站正对着北面的隘口——站在这儿能看见往北的路，也能看见路被堵着。
##
## 交互物（信号装置本体）由场景摆位，高度在这里统一贴地：
## 站点本身贴在中心高度上，但岭肩起伏不小，逐件查高度场才不会悬空。

@onready var props: RidgeSignalBuilder = $AuthoredProps

var _field: TerrainField = null


func _ready() -> void:
	add_to_group(&"ridge_signal")

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("RidgeSignal 必须挂在 ChunkedWorld 下")
		return
	_field = world.field

	var center := global_position
	global_position = Vector3(center.x, _field.height_at(center.x, center.z), center.z)

	props.build(_field, Vector2(global_position.x, global_position.z))
	_ground_interactables()
	GameLog.info("山脊信号装置就绪", {"position": global_position})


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
