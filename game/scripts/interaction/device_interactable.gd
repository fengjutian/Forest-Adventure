class_name DeviceInteractable
extends Interactable
## 可修复设备。调查时发出 object.inspected，修复成功时发出 device.repaired。

@export var device_id: StringName = &""
## 修复所需物品。为空表示无需物品即可修复。
@export var required_item_id: StringName = &""
@export var required_amount: int = 1
@export var prompt_text: String = "调查"
## 可视外观，对应 PropKit.make_prop 的名称。
@export var prop_visual: StringName = &"radio"
## 修复前必须先完成的对象 ID（例如三处地标勘测）。
## 校验的是 GameState.changed_objects，因此和存档走同一套稳定 ID。
@export var prerequisite_ids: Array[StringName] = []
## 修复成功后发放的物品，例如守林站录下的录音。
@export var reward_item_id: StringName = &""
@export var reward_amount: int = 1
## 修复成功后置上的世界旗标。
##
## 修好岭上的信号装置 → 雾林开放（`fog_forest_open`）。
## **旗标是世界事实**，不是任务状态：装置修好了就是修好了，
## 跟那条任务有没有被领走无关（docs/game-design.md §11 D2 的伏笔就是这么铺的）。
@export var sets_world_flag: StringName = &""
## 要不要自己画外观。关掉它 = 外观由作者摆件负责。
##
## **绞盘不是一只箱子**：沟口那台绞盘有自己画的架子，
## 再让设备脚本画一个道具网格，地上就多出一堆木头。
@export var build_visual: bool = true

var _repaired: bool = false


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
	return not _repaired


func get_prompt(actor: Node) -> String:
	if _repaired:
		return "已修复"
	var missing := _missing_prerequisites()
	if not missing.is_empty():
		return "%s（还差 %d 处地标勘测）" % [prompt_text, missing.size()]
	var item_label := _missing_item_label(actor)
	if item_label != "":
		return "%s（还缺%s）" % [prompt_text, item_label]
	return prompt_text


func interact(actor: Node) -> void:
	EventBus.object_inspected.emit(stable_id)

	if _repaired:
		return

	# 前置条件：三处地标勘测记录都在 GameState 里才算数
	var missing := _missing_prerequisites()
	if not missing.is_empty():
		GameLog.info("设备缺少前置条件", {"device": device_id, "missing": missing})
		return

	if required_item_id != &"":
		var inventory := PickupInteractable.resolve_inventory(actor)
		if inventory == null or not inventory.has_item(required_item_id, required_amount):
			GameLog.info("缺少修复所需物品", {"device": device_id, "required": required_item_id})
			return
		inventory.remove_item(required_item_id, required_amount)

	_repaired = true
	EventBus.device_repaired.emit(device_id)
	GameLog.info("设备修复完成", {"device": device_id})
	_set_world_flag()
	_grant_reward(actor)
	GameState.mark_changed(stable_id, get_persistent_state())


## 修复成功后置上世界旗标。
##
## 旗标进存档（GameState.world_flags），所以读档回来雾林还是开着的。
func _set_world_flag() -> void:
	if sets_world_flag == &"":
		return
	GameState.set_flag(sets_world_flag, true)


## 缺少修复所需物品时，给玩家看得懂的名字（「还缺反射板」而不是「还缺 reflector_plate」）。
func _missing_item_label(actor: Node) -> String:
	if required_item_id == &"":
		return ""
	var inventory := PickupInteractable.resolve_inventory(actor)
	if inventory == null or inventory.has_item(required_item_id, required_amount):
		return ""
	var definition := inventory.get_definition(required_item_id)
	if definition == null:
		return String(required_item_id)
	return definition.display_name


## 修复后发放奖励物品，并补发 item.collected。
##
## 只调 inventory.add_item 是不够的：它只发节点本地的 item_added，
## 任务系统听的是 EventBus.item_collected。
func _grant_reward(actor: Node) -> void:
	if reward_item_id == &"" or reward_amount <= 0:
		return
	var inventory := PickupInteractable.resolve_inventory(actor)
	if inventory == null:
		GameLog.warn("找不到背包，设备奖励未发放", {"device": device_id, "item": reward_item_id})
		return
	var added := inventory.add_item(reward_item_id, reward_amount)
	if added <= 0:
		GameLog.warn("背包已满，设备奖励未发放", {"device": device_id, "item": reward_item_id})
		return
	EventBus.item_collected.emit(reward_item_id, added)
	GameLog.info("设备奖励已发放", {"device": device_id, "item": reward_item_id, "amount": added})


func _missing_prerequisites() -> Array[StringName]:
	var missing: Array[StringName] = []
	for object_id in prerequisite_ids:
		if object_id != &"" and not GameState.has_changed(object_id):
			missing.append(object_id)
	return missing


func is_repaired() -> bool:
	return _repaired


func get_persistent_state() -> Dictionary:
	return {"repaired": _repaired}


func apply_persistent_state(state: Dictionary) -> void:
	_repaired = bool(state.get("repaired", false))
