class_name RecipeDefinition
extends Resource
## 制作配方定义（docs/combat-and-progression.md §6「掉落与制作」）。
##
## 配方是**只读设计数据**，与玩家背包里的运行时数量分离——
## 和 `ItemDefinition` 一样的分工：定义在资源里，数量在背包里。
##
## 材料表 `inputs` 的每一项是 `{id: StringName, amount: int}`。
## 用字典而不是两个平行数组，是为了让「材料 ↔ 数量」不会错位。

@export var id: StringName = &""
@export var display_name: String = ""
@export_multiline var description: String = ""

## 产物。`output_amount` 至少为 1。
@export var output_item_id: StringName = &""
@export var output_amount: int = 1

## 材料：[{id: StringName, amount: int}]
@export var inputs: Array[Dictionary] = []

## 分类（工具技能 / 消耗品 / 营火照明 / 诱饵陷阱 / 工具升级）。
## 垂直切片只用得到其中一两类，先把字段留出来。
@export var category: StringName = &""


## 材料种类数（不含产物）。
func input_count() -> int:
	return inputs.size()


## 这条配方需要某材料多少个。找不到材料返回 0。
func amount_of(item_id: StringName) -> int:
	for entry in inputs:
		if StringName(entry.get("id", &"")) == item_id:
			return int(entry.get("amount", 0))
	return 0


## 配方本身是否合法：产物有 id、材料非负且 id 非空。
##
## 这条校验放在数据侧而不是只靠调用方——
## 一条 `output_item_id` 为空的配方会让「制作」扣掉材料却什么都不给，
## 那是存档层面的 bug，不是体验问题。
func is_valid() -> bool:
	if id == &"" or display_name.is_empty():
		return false
	if output_item_id == &"" or output_amount <= 0:
		return false
	if inputs.is_empty():
		return false
	for entry in inputs:
		if StringName(entry.get("id", &"")) == &"":
			return false
		if int(entry.get("amount", 0)) <= 0:
			return false
	return true
