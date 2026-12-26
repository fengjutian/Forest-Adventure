class_name LanternStake
extends Node3D
## 灯链尽头的油桩（[docs/world-regions.md](../../docs/world-regions.md) §10.11）。
##
## 雾林那串灯（`fog_lanterns`）从岭隘口一路排到北界的灯龛，
## 共二十二盏——但它们**只在夜里亮**，因为守林人不在了，没人续油。
##
## **这一根桩是整条灯链的油壶**：桩上挂着一只空油罐，
## 守林人留下的那罐灯油倒进去，灯链就不再等人来点。
## 倒完之后，世界旗标 `fog_lamps_lit` 置上——
## **旗标是世界事实**：油倒进去了，灯就亮着，
## 跟那条任务有没有被领走无关。
##
## **贴地**：这一带是缓坡，桩子照 y=0 摆会一头陷进土里、一头悬空。
## 高度只能在这儿算（表里没有它）。
##
## **清林区**：桩子是人立起来的东西，树不该从它身上长出来。
## 半径只盖住桩子与它脚边那圈土——不是把这一片林子剃光。

## 桩子所在的位置（世界 XZ）。**它跟着灯链的起点**，
## 不是跟着某处「看起来差不多的地方」。
@export var stake_position: Vector2 = Vector2(-5.0, -403.0)

## 桩周围「别长植被」的半径（米）。
##
## 3.5 m 盖住桩身与脚边那圈土。给大了会把灯链旁边的路也清掉——
## 那一段本来就有清林区，两个圈叠在一起反而看不出是哪儿清的。
@export var clearance_radius: float = 3.5

## 世界旗标：油倒进去之后，灯链常亮。
const LAMP_FLAG := &"fog_lamps_lit"


func _ready() -> void:
	add_to_group(&"lantern_stake")

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("灯桩必须挂在 ChunkedWorld 下")
		return
	var field: TerrainField = world.field

	# **先登记清林区，再摆件**：初始区块在世界（父节点）的 `_ready` 里才建，
	# 子节点先 `_ready`，所以这里登记来得及。晚一步，一棵树就会从桩子中间长出来，
	# 而没有任何报错会响。
	world.register_clearance(stake_position, clearance_radius)

	# 贴地：桩子是竖着的，差半米就看得出来。
	var ground := field.height_at(stake_position.x, stake_position.y)
	global_position = Vector3(stake_position.x, ground, stake_position.y)

	GameLog.info("灯桩就绪", {"position": global_position})


## 灯链是不是已经续上油了。
func is_filled() -> bool:
	return GameState.get_flag(LAMP_FLAG, false)
