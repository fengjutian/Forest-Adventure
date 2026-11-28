class_name PickupInteractable
extends Interactable
## 拾取物。交互后把物品放入背包，并发出 item.collected 领域事件。

@export var item_id: StringName = &""
@export var amount: int = 1
@export var prompt_text: String = "拾取"
## 可视外观，对应 PropKit.make_prop 的名称。
@export var prop_visual: StringName = &"crate"
## 是否自己建可视网格。
##
## 采集点常常挂在**已经有外观**的道具下面（柴堆、灌木），
## 这时再画一份网格就变成两个柴堆。关掉它，视觉归道具本体，
## 这里只负责交互与产出。
@export var build_visual: bool = true

var _collected: bool = false


func _build_visual() -> void:
	if not build_visual:
		return
	var mesh := PropKit.make_prop(prop_visual)
	if mesh == null:
		return
	var mesh_instance := MeshInstance3D.new()
	mesh_instance.mesh = mesh
	mesh_instance.material_override = PropKit.painted_material()
	add_child(mesh_instance)


func can_interact(_actor: Node) -> bool:
	return not _collected


func get_prompt(_actor: Node) -> String:
	return prompt_text


func interact(actor: Node) -> void:
	if _collected:
		return

	var inventory := resolve_inventory(actor)
	if inventory == null:
		GameLog.error("找不到背包，无法拾取", {"stable_id": stable_id, "item": item_id})
		return

	var added := inventory.add_item(item_id, amount)
	if added <= 0:
		GameLog.warn("背包已满", {"item": item_id})
		return

	_collected = true
	EventBus.item_collected.emit(item_id, added)
	GameLog.info("拾取物品", {"item": item_id, "amount": added})

	if is_consumed_on_interact():
		set_interactive_enabled(false)

	GameState.mark_changed(stable_id, get_persistent_state())


func is_consumed_on_interact() -> bool:
	return true


func get_persistent_state() -> Dictionary:
	return {"collected": _collected}


func apply_persistent_state(state: Dictionary) -> void:
	_collected = bool(state.get("collected", false))
	if _collected:
		set_interactive_enabled(false)


## 在已有的道具下面挂一个采集点。
##
## 视觉由道具本体负责，这里只放交互体与产出：
## 采集点关掉自己的可视网格，免得地上长出两个柴堆。
##
## ``box_size`` 是交互体的大小。**要够高**——
## 交互射线从相机发出（第三人称下相机在玩家身后 3 m），
## 贴地的薄片很难被指到，所以采集点的体积通常从地面一直罩到 1 m 以上。
static func attach_to(
	parent: Node3D,
	pickup_id: StringName,
	item_id: StringName,
	amount: int,
	prompt: String,
	box_size: Vector3 = Vector3(1.2, 1.2, 1.2),
) -> PickupInteractable:
	var pickup := PickupInteractable.new()
	pickup.name = "HarvestPoint"
	pickup.stable_id = pickup_id
	pickup.item_id = item_id
	pickup.amount = amount
	pickup.prompt_text = prompt
	pickup.build_visual = false

	var shape := BoxShape3D.new()
	shape.size = box_size
	var body := StaticBody3D.new()
	body.collision_layer = 4   # interactable 层
	body.collision_mask = 0
	var body_collision := CollisionShape3D.new()
	body_collision.shape = shape
	body_collision.position = Vector3(0.0, box_size.y * 0.5, 0.0)
	body.add_child(body_collision)
	pickup.add_child(body)

	parent.add_child(pickup)
	return pickup


## 在 actor 及其祖先的子节点中查找背包。
static func resolve_inventory(actor: Node) -> Inventory:
	var node: Node = actor
	while node != null:
		for child in node.get_children():
			if child is Inventory:
				return child
		node = node.get_parent()
	return null
