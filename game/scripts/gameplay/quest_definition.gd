class_name QuestDefinition
extends Resource
## 任务定义（docs/technical-design.md §4.4）：只读设计数据。
##
## 运行期状态保存在 QuestState 中，二者分离。

@export var id: StringName = &""
@export var title: String = ""
@export_multiline var description: String = ""
## 进入场景时是否自动开始。
@export var auto_start: bool = true
## 任务完成时一次性发放的奖励。格式：[{id: StringName, amount: int}]。
##
## 与隐藏地点的 `reward_items` 一个路子：奖励是**声明**，
## 发放由任务管理器做，背包只管存取。
@export var reward_items: Array[Dictionary] = []
## Array[QuestStage]
@export var stages: Array = []
