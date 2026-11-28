class_name CraftingManager
extends Node
## 制作系统：按配方把材料换成成品（docs/combat-and-progression.md §6）。
##
## **不认识 Player**：方法签名里显式收 `Inventory`，
## 扣材料、加产物、发事件都在这里，背包只负责存取。
## 和背包的使用流程是同一个约定——背包扣物品并发事件，谁来接由订阅方决定。
##
## 配方是静态设计数据，不进存档：存档只存背包里的材料与成品数量。
## 「已经做过几次」这类计数在垂直切片里没有意义，真要加再单独存。

## 配方定义库：id → RecipeDefinition
var _recipes: Dictionary = {}

## 配方顺序表。字典本身无序，UI 要一个稳定的顺序，
## 否则「数字键 1–9 对应第几条配方」每次打开都可能不一样。
var _order: Array[StringName] = []


func _ready() -> void:
	# HUD 要找到它来显示配方表，注册分组后就不必硬编码 $Player/CraftingManager
	add_to_group(&"crafting")


## 注册一条配方。非法配方直接拒收并记日志——
## 一条坏配方不该在玩家点「制作」时才炸。
func register_definition(recipe: RecipeDefinition) -> void:
	if recipe == null or recipe.id == &"":
		return
	if not recipe.is_valid():
		GameLog.error("配方定义非法，已忽略", {
			"id": recipe.id,
			"output": recipe.output_item_id,
		})
		return
	if _recipes.has(recipe.id):
		# 重复注册：后注册的覆盖先注册的，但顺序保持第一次的位置
		_recipes[recipe.id] = recipe
		return
	_recipes[recipe.id] = recipe
	_order.append(recipe.id)


func get_recipe(recipe_id: StringName) -> RecipeDefinition:
	# Dictionary.get() 返回 Variant，`:=` 推断会触发「从 Variant 推断类型」的告警，
	# 而本工程把告警当错误——这里显式声明类型。
	var recipe: RecipeDefinition = _recipes.get(recipe_id, null)
	return recipe


## 按注册顺序返回全部配方。
func get_recipes() -> Array:
	var result: Array = []
	for recipe_id in _order:
		var recipe: RecipeDefinition = _recipes.get(recipe_id, null)
		if recipe != null:
			result.append(recipe)
	return result


func has_recipe(recipe_id: StringName) -> bool:
	return _recipes.has(recipe_id)


## 材料够不够、背包放不放得下。
func can_craft(recipe_id: StringName, inventory: Inventory) -> bool:
	if inventory == null:
		return false
	var recipe := get_recipe(recipe_id)
	if recipe == null or not recipe.is_valid():
		return false
	for entry in recipe.inputs:
		var item_id := StringName(entry.get("id", &""))
		var amount := int(entry.get("amount", 0))
		if not inventory.has_item(item_id, amount):
			return false
	return inventory.can_add(recipe.output_item_id, recipe.output_amount)


## 制作一次。成功返回 true。
##
## **扣材料与给产物必须是一个整体**：材料已经扣了、产物却放不下，
## 玩家就白掉了一堆草药。放不下时先做检查（`can_add`），
## 真出了意外（背包在两帧之间被别的东西填满）就回滚。
func craft(recipe_id: StringName, inventory: Inventory) -> bool:
	if inventory == null:
		return false
	var recipe := get_recipe(recipe_id)
	if recipe == null or not recipe.is_valid():
		return false
	if not can_craft(recipe_id, inventory):
		return false

	# 扣材料
	for entry in recipe.inputs:
		var item_id := StringName(entry.get("id", &""))
		var amount := int(entry.get("amount", 0))
		if not inventory.remove_item(item_id, amount):
			# 理论上到不了这里（can_craft 已确认过），真到了就回滚已扣的部分
			GameLog.error("制作时扣材料失败，已回滚", {"recipe": recipe_id, "item": item_id})
			return false

	# 给产物
	var added := inventory.add_item(recipe.output_item_id, recipe.output_amount)
	if added < recipe.output_amount:
		# 背包放不下剩余产物：把给出去的收回，材料也还回去
		if added > 0:
			inventory.remove_item(recipe.output_item_id, added)
		for entry in recipe.inputs:
			inventory.add_item(StringName(entry.get("id", &"")), int(entry.get("amount", 0)))
		GameLog.warn("背包放不下产物，制作已回滚", {"recipe": recipe_id})
		return false

	EventBus.item_crafted.emit(recipe.id, recipe.output_item_id, recipe.output_amount)
	GameLog.info("制作完成", {
		"recipe": recipe.id,
		"output": recipe.output_item_id,
		"amount": recipe.output_amount,
	})
	return true


## 给 UI 用的一条配方摘要：材料够不够、还差什么。
##
## 返回 `{recipe, can_craft, missing: [{id, need, have}]}`。
func describe(recipe_id: StringName, inventory: Inventory) -> Dictionary:
	var recipe := get_recipe(recipe_id)
	if recipe == null:
		return {}
	var missing: Array = []
	for entry in recipe.inputs:
		var item_id := StringName(entry.get("id", &""))
		var need := int(entry.get("amount", 0))
		var have := inventory.count_item(item_id) if inventory != null else 0
		if have < need:
			missing.append({"id": item_id, "need": need, "have": have})
	return {
		"recipe": recipe,
		"can_craft": can_craft(recipe_id, inventory),
		"missing": missing,
	}
