class_name RegionThreatSpawner
extends Node3D
## 区域威胁刷怪器：按区的威胁倍率在玩家所在区额外刷敌人。
##
## **基础世界里敌人的摆放是作者手工的**（营地三只狼、涌泉一只守护者）。
## 这个节点只管区表里写了威胁倍率的区——目前是雾林（1.8 倍）。
## 倍率 1.0 的区一个都不多刷：松木林的敌人构成是设计好的，不该被程序改掉。
##
## 规则：
## - 只在**玩家当前所在、且已经开放**的区刷。门槛没开的区里没有敌人——
##   雾林在装置修好之前是"进不去的地方"，不是"有怪的地方"。
## - 刷在离玩家 40～70 m 的地方：太近会被当场扑倒，太远走半天也遇不上。
## - 数量 = round(BASE_COUNT × (威胁倍率 − 1))，至少一只。
## - 离玩家太远的会被回收：雾林有 1 km 见方，不回收的话敌人会越积越多。
##
## **刷出来的敌人不入档**：它们的稳定 ID 是会话内计数派生的
## （`fog_forest_enemy_07`），跨会话根本不可复现：记进存档只会让读档回来时
## 「碰巧同号」的那只野狼替它挨刀，而真正死掉的那只照样复活。
## 作者摆的敌人才入档——那些的稳定 ID 是场景里写死的。
##
## **过度狩猎**：玩家在这一区杀掉的「林子里的狼」越多，
## 这一区常驻的狼就越多（`docs/archery-and-realism.md` §4 P2-1）。
## 数量读的是**世界事实**（`GameState.hunt_kills`），不是任务状态。
## 只算**本节点刷出来**的那些：作者摆的（营地的三只、据点窝里的三只）
## 不是「林子里的狼」——端掉一个据点是有目的的清理，
## 那不该让这一区的狼变多。

## 基准只数。倍率 1.0 时额外数量为 0，倍率 1.8 时为 round(3 × 0.8) = 2。
const BASE_COUNT := 3
## 刷怪距离下限（米）。
const MIN_SPAWN_DISTANCE := 40.0
## 刷怪距离上限（米）。
const MAX_SPAWN_DISTANCE := 70.0
## 超过这个距离的敌人被回收（米）。
const DESPAWN_DISTANCE := 180.0
## 多久检查一次（秒）。
const CHECK_INTERVAL := 2.0
## 刷出来的敌人。
const ENEMY_SCENE := "res://scenes/enemies/wolf.tscn"

## 刷出来的敌人挂在这个分组里，回收时只动自己刷的。
const SPAWNED_GROUP := &"region_spawned_enemy"

## 过度狩猎的门槛：这一区被玩家杀掉的狼超过这么多只之后，
## 这一区常驻的狼才会变多。
##
## **为什么不是 1**：一次遭遇战打死两三只是常事，不该算「过度」。
## 四只往上，玩家才真的是在拿这一区的狼出气。
const HUNT_THRESHOLD := 4
## 超过门槛之后，每多这么多只多刷一只。
const HUNT_STEP := 2
## 最多多刷几只。
##
## 无限箭 + 无限体力本来就够玩家无脑刷了，反馈得看得见，
## 但不该把这一区变成绞肉机。
const HUNT_MAX_EXTRA := 2
## 记在敌人身上的元数据：它是从哪一区刷出来的。
##
## **用出生区而不是死亡地点**：狼会追着玩家跑出区外，
## 死在哪儿不等于它算哪片林子的账。
const HUNT_REGION_META := &"hunt_region"

var _timer: float = CHECK_INTERVAL
## 每只刷出来的敌人的编号。用来派生不重名的稳定 ID。
var _serial: int = 0


func _ready() -> void:
	add_to_group(&"region_threat_spawner")
	GameLog.info("区域威胁刷怪器就绪")


func _process(delta: float) -> void:
	_timer -= delta
	if _timer > 0.0:
		return
	_timer = CHECK_INTERVAL
	_tick()


## 某个区的威胁倍率对应额外刷几只。
##
## 倍率 1.0（松木林）返回 0：**基础世界的敌人是手工摆的，不该被程序动。**
static func extra_count(threat_multiplier: float) -> int:
	if threat_multiplier <= 1.0:
		return 0
	return maxi(1, int(round(BASE_COUNT * (threat_multiplier - 1.0))))


## 这一区**眼下**该多刷几只。
##
## 与 `extra_count` 的区别：那个只看倍率，这个还看**这一区安不安全**、
## 以及**玩家在这片林子里杀了多少**。
##
## 清掉敌人据点之后，这一区不再多刷怪（docs/open-world-design.md §8：
## 清理敌人据点之后世界要有变化）。据点自己回答两件事：
## 清没清（`is_cleared`）、属于哪一区（`region_id`）——
## 刷怪器不认识「狼窝」这种具体的东西，只认识「据点」。
##
## **过度狩猎的那部分与据点清没清无关**：据点是「冲突」，
## 玩家在林子里滥杀是另一笔账——林子记的是后者。
func effective_extra(region: RegionDefinition) -> int:
	if region == null:
		return 0
	# 倍率 1.0 的区一个都不多刷：松木林的敌人构成是设计好的，
	# 不该被程序改掉——过度狩猎也不例外。
	if region.threat_multiplier <= 1.0:
		return 0
	var extra := extra_count(region.threat_multiplier)
	if extra > 0 and _region_is_safer(region.id):
		extra = 0
	return extra + hunt_extra(region.id)


## 这一区因为「杀得太多」而多出来的狼。
##
## 读的是**世界事实**（`GameState.hunt_kills`）：玩家杀了多少就是多少，
## 与那条任务有没有被领走无关。
static func hunt_extra(region_id: StringName) -> int:
	var kills := int(GameState.hunt_kills.get(region_id, 0))
	if kills < HUNT_THRESHOLD:
		return 0
	var steps := (kills - HUNT_THRESHOLD) / HUNT_STEP
	return mini(1 + steps, HUNT_MAX_EXTRA)


## 这一区里有没有已经被清掉的敌人据点。
func _region_is_safer(region_id: StringName) -> bool:
	for node in get_tree().get_nodes_in_group(WolfDen.OUTPOST_GROUP):
		if not node.has_method("is_cleared") or not node.has_method("region_id"):
			continue
		if not bool(node.call("is_cleared")):
			continue
		if StringName(node.call("region_id")) == region_id:
			return true
	return false


func _tick() -> void:
	var player := get_tree().get_first_node_in_group(&"player") as Player
	if player == null:
		return
	_despawn_far(player.global_position)

	var region := RegionMap.region_at_z(player.global_position.z)
	if region == null or region.threat_multiplier <= 1.0:
		return
	# 门槛没开的区里没有敌人：那里现在还进不去。
	if region.is_gated() and not RegionGate.is_open(region):
		return

	var wanted := effective_extra(region)
	var alive := _count_spawned()
	if alive >= wanted:
		return
	for _i in range(wanted - alive):
		_spawn(region, player.global_position)


## 当前还活着的、由本节点刷出来的敌人。
func _count_spawned() -> int:
	var count := 0
	for node in get_tree().get_nodes_in_group(SPAWNED_GROUP):
		var enemy := node as EnemyBase
		if enemy != null and enemy.is_alive():
			count += 1
	return count


## 当前还活着的、由本节点刷出来的狼。测试用它等狼出现。
func spawned_count() -> int:
	return _count_spawned()


## 给玩家一行提示。HUD 不在场景树里的固定位置，按分组找。
func _notice(text: String) -> void:
	var hud := get_tree().get_first_node_in_group(&"hud") as HUD
	if hud != null:
		hud.show_notice(text, 5.0)


## 把离得太远的回收掉。雾林很大，不回收的话敌人会越积越多。
func _despawn_far(player_position: Vector3) -> void:
	for node in get_tree().get_nodes_in_group(SPAWNED_GROUP):
		var enemy := node as EnemyBase
		if enemy == null:
			continue
		if enemy.global_position.distance_to(player_position) <= DESPAWN_DISTANCE:
			continue
		enemy.queue_free()


## 在玩家周围的环上刷一只。
func _spawn(region: RegionDefinition, player_position: Vector3) -> void:
	var scene := load(ENEMY_SCENE) as PackedScene
	if scene == null:
		GameLog.warn("刷怪场景加载失败", {"scene": ENEMY_SCENE})
		return
	var enemy := scene.instantiate() as EnemyBase
	if enemy == null:
		return

	_serial += 1
	enemy.stable_id = StringName("%s_enemy_%02d" % [region.id, _serial])
	# **刷出来的狼不进存档**。它们的稳定 ID 是会话内计数派生的
	# （`fog_forest_enemy_07`），跨会话根本不可复现：记进存档只会让读档回来时
	# 「碰巧同号」的那只野狼替它挨刀，而真正死掉的那只照样复活。
	# 作者摆的敌人才入档——那些的稳定 ID 是场景里写死的。
	enemy.persistent = false

	# 环上取一个点：角度随机，距离在 40～70 m 之间。
	var angle := randf() * TAU
	var distance := randf_range(MIN_SPAWN_DISTANCE, MAX_SPAWN_DISTANCE)
	var target := player_position + Vector3(cos(angle) * distance, 0.0, sin(angle) * distance)

	var terrain := get_tree().get_first_node_in_group(&"terrain") as Node3D
	if terrain != null and terrain.has_method("height_at"):
		target.y = float(terrain.call("height_at", target.x, target.z))

	# 先摆好位置再入树：敌人入树时会读自己的位置。
	enemy.position = target - global_position
	add_child(enemy)
	# 入树之后再进分组：分组要在树里才生效。
	enemy.add_to_group(SPAWNED_GROUP)
	# 记下它是从哪一区刷出来的：狼会追着玩家跑出区外，
	# 死在哪儿不等于它算哪片林子的账。
	enemy.set_meta(HUNT_REGION_META, region.id)
	# 只连自己刷的狼：作者摆的那些不算「林子里的狼」。
	enemy.died.connect(_on_spawned_enemy_died)
	GameLog.info("区域威胁刷怪", {"region": region.id, "enemy": enemy.stable_id})


## 刷出来的狼被打死了：这一区的账上加一笔。
##
## **账记在世界状态里**（`GameState.hunt_kills`），所以它进存档：
## 读档回来，这片林子照样记得你杀过多少。
func _on_spawned_enemy_died(enemy: EnemyBase) -> void:
	var region_id := StringName(enemy.get_meta(HUNT_REGION_META, &""))
	if region_id == &"":
		return
	var kills := int(GameState.hunt_kills.get(region_id, 0)) + 1
	GameState.hunt_kills[region_id] = kills
	# 第一次越过门槛时给玩家一句话：森林有反应，
	# 但不能只靠「狼变多了」让玩家自己猜。
	if kills == HUNT_THRESHOLD:
		_notice("林子里的动静不对——狼比往常多")
	GameLog.info("猎杀记账", {"region": region_id, "kills": kills})
