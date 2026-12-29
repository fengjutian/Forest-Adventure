class_name SpawnManager
extends Node
## 出生点管理（docs/technical-design.md §4.1）。
##
## 玩家死亡或读档后回到安全据点。出生点以稳定 ID 记录。

signal player_respawned(spawn_id: StringName)

## 节点加入该分组即可成为出生点。
const SPAWN_GROUP := &"spawn_point"
## 地形节点加入该分组后可提供地面高度（实现 height_at 的节点即可）。
const TERRAIN_GROUP := &"terrain"

## 默认出生点：玩家没记录检查点时回这里。
##
## **显式写死，不靠「谁先注册谁当默认」**：注册顺序一变，默认就变了——
## 而「倒下后回哪儿」不该取决于场景加载顺序。
## 雾林的据点比它更靠北，先注册上也不该抢走这个位置。
const DEFAULT_SPAWN_ID := &"camp"

var _spawns: Dictionary = {}   # StringName -> Node3D
var _default_spawn_id: StringName = &""


func _ready() -> void:
	add_to_group(&"spawn_manager")
	_scan_spawns()
	GameLog.info("SpawnManager 就绪", {"spawns": _spawns.size()})


func _scan_spawns() -> void:
	for node in get_tree().get_nodes_in_group(SPAWN_GROUP):
		_register(node)


func _register(node: Node) -> void:
	if not (node is Node3D):
		return
	var spawn_id := StringName(node.name)
	# 有稳定 ID 的出生点用它：营地的据点 id 就是稳定 ID，
	# 玩家在哪儿歇的脚、倒下后回哪儿，用的是同一串 ID。
	var point := node as SpawnPoint
	if point != null and point.spawn_id != &"":
		spawn_id = point.spawn_id
	_spawns[spawn_id] = node
	if _default_spawn_id == &"":
		_default_spawn_id = spawn_id


func register_spawn(node: Node3D, spawn_id: StringName) -> void:
	if spawn_id == &"":
		return
	_spawns[spawn_id] = node
	if _default_spawn_id == &"":
		_default_spawn_id = spawn_id


func get_spawn(spawn_id: StringName = &"") -> Node3D:
	# 区域场景可能晚于本节点加载，这里做一次兜底扫描
	if _spawns.is_empty():
		_scan_spawns()
	if spawn_id != &"" and _spawns.has(spawn_id):
		return _spawns[spawn_id]
	# **查不到再扫一遍**：出生点有些是运行时加进来的（雾林的安全据点），
	# 第一次扫描时它们还不在树里。
	# 漏了这一步的后果很阴：找不到就静默回默认出生点，
	# 玩家在雾林里倒下会被送到三百米外的主营地，
	# 看起来像「重生坏了」，其实是据点的出生点没被登记。
	_scan_spawns()
	if spawn_id != &"" and _spawns.has(spawn_id):
		return _spawns[spawn_id]
	# 没指定就用默认出生点（主营地）。
	if _spawns.has(DEFAULT_SPAWN_ID):
		return _spawns[DEFAULT_SPAWN_ID]
	if _default_spawn_id != &"" and _spawns.has(_default_spawn_id):
		return _spawns[_default_spawn_id]
	return null


## 查找当前世界的地形，用于把玩家贴到地面。
func _find_terrain() -> Node3D:
	return get_tree().get_first_node_in_group(TERRAIN_GROUP) as Node3D


## 把玩家移动到指定出生点，并贴到地面高度。
func respawn_player(player: Player, spawn_id: StringName = &"") -> bool:
	var spawn := get_spawn(spawn_id)
	if spawn == null or player == null:
		GameLog.error("找不到出生点", {"spawn": spawn_id})
		return false

	var target := spawn.global_position
	var terrain := _find_terrain()
	if terrain != null and terrain.has_method("height_at"):
		# 出生点标记通常放在地形上，贴地后再留一点余量避免初始穿插
		target.y = float(terrain.call("height_at", target.x, target.z)) + 0.05

	# **走 teleport_to**：重生是一次传送，坠落记录得一起清掉——
	# 在山崖上摔死的人，重生后落地会被再算一次摔（当场再死一次）。
	player.teleport_to(target)
	player.set_control_enabled(true)
	player_respawned.emit(spawn_id)
	GameLog.info("玩家已重生", {"spawn": spawn_id, "position": target})
	return true
