class_name RegionSite
extends Resource
## 生态区里的一处地点。**不要手写 .tres**：地点表在
## `res://resources/sites/sites.json`，由 `res://tools/build_region_sites.gd` 生成，
## 这里只定义字段。
##
## **地点表与区表分开**：区表（`regions.json`）描述「这一区长什么样、
## 走进去是什么规则」，地点表描述「这一区里有哪些具体地方」。
## 雾林原先只有规则没有内容（docs/open-world-design.md §2.2：
## 地标、资源点、安全据点全是空的），这张表就是补内容的地方。
##
## **三种地点**：
## - `landmark`：能看见、能走过去的地点。进入即发现，记进存档并上图。
## - `resource`：能采集出材料的东西。摘一次就没了。
## - `camp`：能歇脚的地方。能休息、记检查点、发现后成为快速旅行落脚点。
##
## 三种各有各的必填字段（landmark 要 discovery_text，resource 要 item_id，
## camp 要 rest_prompt），缺了就报错——
## 留一半字段在那儿等于「声明了但没实现」。
##
## **「这一条属于哪类」的判定只有这一份**：is_landmark() / is_resource() /
## is_camp()。运行时与闸门读的是同一个判断，不会各说各话。

## 地点 id。稳定 ID，进存档与日志用。
@export var id: StringName = &""
## 属于哪一区。**外键**：指向区表里真实存在的区。
@export var region_id: StringName = &""
## 地点种类：`landmark`、`resource` 或 `camp`。
@export var kind: StringName = &""
## 显示名。发现提示与地图上写的就是它。
@export var display_name: String = ""

## 世界的 X 坐标（米）。地标与资源点的 X 各自随机，
## 但**都在雾林那条南北向的带子里**——雾林是 z ∈ [-512, -400] 的一条带。
@export var x: float = 0.0
## 世界的 Z 坐标（米）。**必须落在所属区的 z 区间内**，
## 否则地点会静静地待在错误的区里，谁也看不出来。
@export var z: float = 0.0
## 触发半径（米）。玩家进入这个范围就算到达。
@export var radius: float = 8.0

## 地标专用：发现时读到的一段话。
@export_multiline var discovery_text: String = ""
## 地标专用：发现时一次性发放的物品。格式：[{id: StringName, amount: int}]。
@export var reward_items: Array[Dictionary] = []

## 资源点专用：采到的东西是什么。
@export var item_id: StringName = &""
## 资源点专用：采到多少。
@export var amount: int = 1
## 资源点专用：交互时显示的提示语。
@export var prompt_text: String = "采集"

## 安全据点专用：歇脚时显示的提示语。
##
## 据点也用 discovery_text：它同样要被发现、记存档、上地图。
@export var rest_prompt: String = "歇一会儿"


## 这是不是一个地标。
func is_landmark() -> bool:
	return kind == &"landmark"


## 这是不是一个资源点。
func is_resource() -> bool:
	return kind == &"resource"


## 这是不是一个安全据点。
func is_camp() -> bool:
	return kind == &"camp"
