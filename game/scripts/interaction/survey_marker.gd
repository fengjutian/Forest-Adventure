class_name SurveyMarker
extends Interactable
## 地标勘测桩：守林站谜题的第一环（docs/game-design.md §6.3）。
##
## 三根桩分别朝着山脊、溪谷、旧路。玩家逐一勘测，任务系统按
## ``object.inspected(stable_id)`` 推进；三处都测完，守林站的无线电才允许校准。
##
## 视觉与碰撞都由脚本自建：桩子用 ``signpost`` 的网格，碰撞是一个细长盒子——
## 没有碰撞的话，交互射线根本打不到它。

## 这根桩测的是哪处地标（显示在提示里）。
@export var landmark_text: String = "地标"
## 未勘测时的交互提示。
@export var prompt_text: String = "勘测地标"

var _surveyed: bool = false


func _build_visual() -> void:
	var mesh := PropKit.make_prop(&"signpost")
	if mesh != null:
		var instance := MeshInstance3D.new()
		instance.mesh = mesh
		instance.material_override = PropKit.painted_material()
		add_child(instance)

	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	# 勘测地标是木牌：箭钉进去是垂直于表面的（docs/archery-and-realism.md §4 P0-2）。
	body.set_meta("arrow_surface", &"wood")
	var shape := BoxShape3D.new()
	shape.size = Vector3(0.55, 2.0, 0.55)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position.y = 1.0
	body.add_child(collision)
	add_child(body)


func can_interact(_actor: Node) -> bool:
	return not _surveyed


func get_prompt(_actor: Node) -> String:
	if _surveyed:
		return "%s · 已勘测" % landmark_text
	return "%s · %s" % [prompt_text, landmark_text]


func interact(_actor: Node) -> void:
	if _surveyed:
		return
	_surveyed = true
	EventBus.object_inspected.emit(stable_id)
	GameState.mark_changed(stable_id, get_persistent_state())
	GameLog.info("地标已勘测", {"marker": stable_id, "landmark": landmark_text})


func is_surveyed() -> bool:
	return _surveyed


func get_persistent_state() -> Dictionary:
	return {"surveyed": _surveyed}


func apply_persistent_state(state: Dictionary) -> void:
	_surveyed = bool(state.get("surveyed", false))
