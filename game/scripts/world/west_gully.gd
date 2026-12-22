class_name WestGully
extends Node3D
## 西坡的碎石沟：通往雾林的**第二条路线**。
##
## 设计要求（docs/open-world-design.md §2）：「每个区至少两条连接相邻区域的路线」。
## 雾林原先只有岭隘口一条（x ≈ -30），这一条在西侧（x ≈ -211）：
## 一条切进北坡的乱石沟，从松木林一直通到雾林深处、狼窝边上。
##
## **它的门槛是「世界事实」**：沟口横着一根风倒的巨木，徒手拖不动；
## 绞盘还在，绳子早烂了——搓一根新绳（干木两根就够）套上绞盘才拖得开。
## 拖开之后旗标 `west_gully_open` 置上，这条路从此能走。
##
## **坐标只有一份**：走廊的中线写在路线表（`res://resources/routes/routes.json`）里，
## 地形（沟）与清林宽度都由它推出来。这里不抄第二份坐标——
## 抄的那份迟早跟表里对不上，而且对不上时没人会发现。
##
## **门槛叠在区的门槛之上**：岭上的装置没响，雾林整个区都进不去；
## 装置响了，这条路还要等那根木头被拖开。区开着不代表每条路都开着。

## 路线 id。摆件与判定都指着它。
const ROUTE_ID := &"west_gully"
## 拖开倒木后置上的世界旗标。
const OPEN_FLAG := &"west_gully_open"
## 绞盘的装置 id。装置修好时事件带的就是它。
const WINCH_DEVICE_ID := &"west_gully_winch"
## 分组。测试用它找这条路线。
const GROUP := &"west_gully"

@onready var props: WestGullyBuilder = $AuthoredProps
@onready var winch: DeviceInteractable = $Interactables/Winch

var _route: RouteDefinition = null
var _field: TerrainField = null


func _ready() -> void:
	add_to_group(GROUP)

	_route = RouteMap.by_id(ROUTE_ID)
	if _route == null:
		GameLog.error("西坡的碎石沟找不到路线表里的那条路线", {"route": ROUTE_ID})
		return

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("西坡的碎石沟必须挂在 ChunkedWorld 下")
		return
	_field = world.field

	# **摆件摆在关口上**：关口是路线与分界线的交点（由路线表算出来）。
	# 摆件与判定用的是同一个点，两边各算一次的话早晚会差一步。
	var gate := _route.gate_point()
	global_position = Vector3(gate.x, _field.height_at(gate.x, gate.y), gate.y)

	# 交互物要落到地形上：沟是斜的，照父节点的高度摆会悬空或者陷进土里。
	_ground_interactables()

	props.build(_field, _route)

	_connect_events()
	_sync_state()

	GameLog.info("西坡的碎石沟就绪", {
		"route": _route.id, "gate": gate, "open": is_open(),
	})


# ------------------------------------------------------------------ 状态

## 这条路现在开没开。
##
## **旗标是唯一真相**：拖开倒木这件事进存档，
## 读档回来沟口还是通的（旗标在 `GameState.world_flags` 里）。
func is_open() -> bool:
	return GameState.get_flag(OPEN_FLAG, false)


## 绞盘是不是已经用过了。
##
## **两个来源取或**：旗标进存档；绞盘自己的状态也进存档
## （`DeviceInteractable` 的 `changed_objects`）。
## 读档那一刻旗标可能还没恢复，但绞盘的状态已经恢复了——
## 只看其中一个，会出现「绞盘修好了，倒木却还横着」。
func _winch_used() -> bool:
	if winch != null and is_instance_valid(winch) and winch.is_repaired():
		return true
	return is_open()


func _sync_state() -> void:
	if _winch_used() and not props.is_open():
		props.open_the_way()


func _connect_events() -> void:
	# 绞盘用过了 → 倒木被拖开。
	#
	# **注意事件的时机**：`DeviceInteractable` 先发 `device_repaired`，
	# 再置旗标。所以这里不能只看旗标（那一刻它还没置上），
	# 要看绞盘自己的状态（那一刻它已经是修好的了）。
	EventBus.device_repaired.connect(_on_device_repaired)
	# 读档：状态跟着存档回到那一刻。
	EventBus.game_loaded.connect(_on_game_loaded)


func _on_device_repaired(device_id: StringName) -> void:
	if device_id != WINCH_DEVICE_ID:
		return
	_sync_state()
	_notice("绞盘吃上劲了——沟口那根木头被拖开了。")


func _on_game_loaded(_slot: int) -> void:
	_sync_state()


## 给玩家一行提示。HUD 按分组找。
func _notice(text: String) -> void:
	var hud := get_tree().get_first_node_in_group(&"hud") as HUD
	if hud != null:
		hud.show_notice(text, 5.0)


# ------------------------------------------------------------------ 工具

## 把交互物落到地形上。
##
## **不能照抄父节点的高度**：沟沿是斜的，
## 父节点贴在关口上，子节点偏了几米，地形高度就差得出来了——
## 悬空的绞盘与半截陷进土里的告示牌，都是「坐标抄错了」的样子。
func _ground_interactables() -> void:
	var holder := get_node_or_null("Interactables") as Node3D
	if holder == null:
		return
	for child in holder.get_children():
		var position: Vector3 = child.global_position
		child.position.y += _field.height_at(position.x, position.z) - position.y


# ------------------------------------------------------------------ 测试接口

## 这条路线。测试用。
func route() -> RouteDefinition:
	return _route


## 倒木堆的世界坐标。测试用。
func jam_position() -> Vector3:
	return props.jam_position() if props != null else Vector3.ZERO
