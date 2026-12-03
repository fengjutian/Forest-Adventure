class_name ClueInteractable
extends Interactable
## 可阅读的线索：守林日志、便条、告示。
##
## 交互不消耗物品、也不隐藏自己——玩家可以反复翻看。视觉是一张摊开的纸，
## 碰撞盒做得比纸略大：纸太薄，射线很难正好打中。
##
## 打开阅读界面走 ``EventBus.document_opened``，HUD 负责显示；
## 交互物不认识 UI，和背包发 item_used 是同一套分工。

@export var title: String = "线索"
@export_multiline var body: String = ""
@export var prompt_text: String = "阅读"
## 纸张尺寸（米）。日志比便条大一圈。
@export var paper_size: Vector2 = Vector2(0.34, 0.26)

var _read: bool = false


func _build_visual() -> void:
	# 纸：一块很薄的盒子，颜色接近旧纸
	var paper := MeshInstance3D.new()
	paper.name = "Paper"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(paper_size.x, 0.02, paper_size.y)
	paper.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.82, 0.78, 0.66)
	material.roughness = 0.95
	paper.material_override = material
	add_child(paper)

	# 碰撞：比纸大一圈，否则玩家得把准星对到像素级
	var body_node := StaticBody3D.new()
	body_node.collision_layer = 1
	body_node.collision_mask = 0
	# 纸片平摊在地上：按泥土算，箭斜插进去（docs/archery-and-realism.md §4 P0-2）。
	body_node.set_meta("arrow_surface", &"soil")
	var shape := BoxShape3D.new()
	shape.size = Vector3(paper_size.x + 0.12, 0.22, paper_size.y + 0.12)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position.y = 0.08
	body_node.add_child(collision)
	add_child(body_node)


func can_interact(_actor: Node) -> bool:
	return true


func get_prompt(_actor: Node) -> String:
	if _read:
		return "重读 %s" % title
	return prompt_text


func interact(_actor: Node) -> void:
	_read = true
	EventBus.object_inspected.emit(stable_id)
	EventBus.document_opened.emit(title, body)
	GameState.mark_changed(stable_id, get_persistent_state())
	GameLog.info("阅读线索", {"clue": stable_id, "title": title})


func is_read() -> bool:
	return _read


func get_persistent_state() -> Dictionary:
	return {"read": _read}


func apply_persistent_state(state: Dictionary) -> void:
	_read = bool(state.get("read", false))
