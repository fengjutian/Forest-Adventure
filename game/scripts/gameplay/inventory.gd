class_name Inventory
extends Node
## 背包：有限槽位制（docs/game-design.md §6.2）。
##
## 任务关键物品不占普通槽位——由 is_quest_item 标记，存入时单独计数。

signal changed()
signal item_added(item_id: StringName, amount: int)
signal item_removed(item_id: StringName, amount: int)

## 普通槽位上限。
@export var capacity: int = 12

## 任务关键物品，独立于普通槽位。
@export var quest_item_capacity: int = 4

var _slots: Array = []          # Array[Dictionary]: {id: StringName, amount: int}
var _quest_slots: Array = []    # Array[Dictionary]: {id: StringName, amount: int}


func _ready() -> void:
	# 背包挂在玩家下面，但隐藏地点发奖励、世界事件发物品都要找它。
	# 注册分组后就不必硬编码 $Player/Inventory 这条路径。
	add_to_group(&"inventory")


## 物品定义库。灰色盒阶段允许未注册物品，按 max_stack = 1 处理。
var _definitions: Dictionary = {}


func register_definition(definition: ItemDefinition) -> void:
	if definition == null or definition.id == &"":
		return
	_definitions[definition.id] = definition


func get_definition(item_id: StringName) -> ItemDefinition:
	return _definitions.get(item_id, null)


func is_stackable(item_id: StringName) -> bool:
	var definition := get_definition(item_id)
	return definition != null and definition.max_stack > 1


## 任务关键物品不占普通槽位。
func is_quest_item(item_id: StringName) -> bool:
	var definition := get_definition(item_id)
	if definition == null:
		return false
	return definition.tags.has(&"quest_item")


## 这些物品放得下吗？与 add_item 的槽位规则**完全一致**，但不动背包。
##
## 制作系统需要它：扣完材料才发现产物放不下的话，玩家就白掉一堆草药。
func can_add(item_id: StringName, amount: int = 1) -> bool:
	if amount <= 0:
		return true

	var target_slots := _quest_slots if is_quest_item(item_id) else _slots
	var limit := quest_item_capacity if is_quest_item(item_id) else capacity

	var max_stack := 1
	var definition := get_definition(item_id)
	if definition != null:
		max_stack = maxi(1, definition.max_stack)

	var remaining := amount
	# 先填已有槽位
	for slot in target_slots:
		if slot["id"] == item_id:
			var space: int = max_stack - int(slot["amount"])
			remaining -= mini(space, remaining)
			if remaining <= 0:
				return true

	# 再占空槽位
	var free_slots := limit - target_slots.size()
	while remaining > 0 and free_slots > 0:
		remaining -= max_stack
		free_slots -= 1
	return remaining <= 0


## 返回实际放入的数量。
func add_item(item_id: StringName, amount: int = 1) -> int:
	if amount <= 0:
		return 0

	var target_slots := _quest_slots if is_quest_item(item_id) else _slots
	var limit := quest_item_capacity if is_quest_item(item_id) else capacity

	var remaining := amount
	var max_stack := 1
	var definition := get_definition(item_id)
	if definition != null:
		max_stack = maxi(1, definition.max_stack)

	# 先填充已有槽位
	for slot in target_slots:
		if slot["id"] == item_id and int(slot["amount"]) < max_stack:
			var space: int = max_stack - int(slot["amount"])
			var take: int = mini(space, remaining)
			slot["amount"] = int(slot["amount"]) + take
			remaining -= take
			if remaining <= 0:
				break

	# 再占用空槽位
	while remaining > 0 and target_slots.size() < limit:
		var take := mini(max_stack, remaining)
		target_slots.append({"id": item_id, "amount": take})
		remaining -= take

	var added := amount - remaining
	if added > 0:
		changed.emit()
		item_added.emit(item_id, added)
	return added


func remove_item(item_id: StringName, amount: int = 1) -> bool:
	if amount <= 0:
		return true
	if count_item(item_id) < amount:
		return false

	var remaining := amount
	for slots: Array in [_slots, _quest_slots]:
		for i in range(slots.size() - 1, -1, -1):
			if remaining <= 0:
				break
			var slot: Dictionary = slots[i]
			if slot["id"] != item_id:
				continue
			var take: int = mini(int(slot["amount"]), remaining)
			slot["amount"] = int(slot["amount"]) - take
			remaining -= take
			if int(slot["amount"]) <= 0:
				slots.remove_at(i)

	if remaining <= 0:
		changed.emit()
		item_removed.emit(item_id, amount - remaining)
		return true
	return false


func has_item(item_id: StringName, amount: int = 1) -> bool:
	return count_item(item_id) >= amount


func count_item(item_id: StringName) -> int:
	var total := 0
	for slots: Array in [_slots, _quest_slots]:
		for slot in slots:
			if slot["id"] == item_id:
				total += int(slot["amount"])
	return total


func is_full() -> bool:
	return _slots.size() >= capacity


## 这件物品能不能用：有定义、有可用的效果；任务物品只能用 ``read``。
func can_use(item_id: StringName) -> bool:
	var definition := get_definition(item_id)
	if definition == null:
		return false
	# 线索类：读了不消耗，所以不受「任务物品不可使用」限制
	if definition.use_effect == &"read":
		return not definition.readable_text.is_empty()
	if definition.use_effect == &"" or definition.use_amount <= 0.0:
		return false
	if is_quest_item(item_id):
		return false
	return true


## 使用一件物品。
##
## ``read`` 只打开阅读界面、不扣物品；其余效果扣一个并广播 ``item_used``。
## 背包只负责扣物品和发事件，**不认识 Player**：
## 回血、回体力、充电由订阅 ``EventBus.item_used`` 的一方去实现。
func use_item(item_id: StringName) -> bool:
	if not can_use(item_id) or not has_item(item_id):
		return false
	var definition := get_definition(item_id)
	if definition.use_effect == &"read":
		EventBus.document_opened.emit(definition.display_name, definition.readable_text)
		return true
	if not remove_item(item_id, 1):
		return false
	EventBus.item_used.emit(item_id, definition.use_effect, definition.use_amount)
	return true


func clear() -> void:
	_slots.clear()
	_quest_slots.clear()
	changed.emit()


func get_slots() -> Array:
	return _slots.duplicate(true)


func get_quest_slots() -> Array:
	return _quest_slots.duplicate(true)


# ------------------------------------------------------------------ 存档

func to_dict() -> Dictionary:
	return {
		"capacity": capacity,
		"slots": _slots.duplicate(true),
		"quest_slots": _quest_slots.duplicate(true),
	}


func from_dict(data: Dictionary) -> void:
	capacity = int(data.get("capacity", capacity))
	_slots = (data.get("slots", []) as Array).duplicate(true)
	_quest_slots = (data.get("quest_slots", []) as Array).duplicate(true)
	changed.emit()
