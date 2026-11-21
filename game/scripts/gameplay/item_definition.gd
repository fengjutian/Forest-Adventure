class_name ItemDefinition
extends Resource
## 物品定义（docs/technical-design.md §4.4）。
##
## 只读设计数据，与玩家背包中的运行时数量分离。

@export var id: StringName = &""
@export var display_name: String = ""
@export_multiline var description: String = ""
@export var icon: Texture2D
@export var max_stack: int = 1
@export var tags: Array[StringName] = []

## 使用效果。空 = 不可使用（工具、材料、线索）。
## 目前支持：``heal``（生命）、``stamina``（体力）、``battery``（手电电量）、
## ``read``（打开可读文本，见 readable_text）。
@export var use_effect: StringName = &""
## 一次使用的效果量（点数）。消耗类效果必须 > 0；``read`` 不需要。
@export var use_amount: float = 0.0
## 可读文本（线索 / 录音）。``use_effect = &"read"`` 时打开阅读界面，不消耗物品。
@export_multiline var readable_text: String = ""
