class_name WolfDen
extends Node3D
## 雾里的狼窝：雾林的**敌人据点**（docs/open-world-design.md §5「敌人据点」）。
##
## 设计里「敌人据点」是一种会给「装备、区域安全度」的兴趣点（3～6 分钟），
## 但代码里一个都没有：狼是营地摆的三只，其余是威胁刷怪器按区倍率临时刷的。
## 这一处补上**清理据点**这条闭环：
##
## 1. 窝里摆着三只狼（作者摆的，有稳定 ID）；
## 2. 三只都倒下 → 置上世界旗标 `fog_den_cleared`，窝口的补给箱从此能开；
## 3. **雾林因此安静下来**：区域威胁刷怪器不再给这一区多刷怪
##    （据点自己在 `enemy_outpost` 组里回答「清没清」「哪一区」）；
## 4. 旗标与补给箱的状态都进存档：读档回来狼窝还是清的。
##
## **敌人的死由敌人自己入档**（`EnemyBase` 的稳定 ID，见
## `docs/vertical-slice-completion.md` §4「读档后不复活」）：
## 据点是**世界事实**，它自己记着「清过了」，读档时把窝收拾干净——
## 补给箱打开、这一区不再多刷怪。
## 旧存档里只有旗标、没有每只狼的记录（敌人状态是从这一版才入档的），
## 所以这里也会顺手把还活着的狼按同一条路径弄死：
## 不然会出现「据点说清了，窝里却站着三只狼」这种自相矛盾的局面。
##
## **发现文案是空的**（`LocationTrigger.discovery_text` 故意留空）：
## 这是战斗地点。阅读界面会在 13 m 处弹出来，而狼的视距是 24 m——
## 那意味着「一段好看的文字」正好挡在已经扑过来的狼前面。
## 所以这里只给一行提示（发现：雾里的狼窝），把话说在道具与世界里。

## 清理标记。置上之后这一区不再多刷怪。
const CLEARED_FLAG := &"fog_den_cleared"
## 据点分组。区域威胁刷怪器按这个组问「这一区安不安全」。
const OUTPOST_GROUP := &"enemy_outpost"

## 窝口的补给（清掉才拿得到）。位置相对 `$Cache`。
const CACHE_ITEMS := [
	{
		"id": &"fog_den_cache_fang", "item_id": &"wolf_fang", "amount": 1,
		"prompt": "取下那颗狼牙", "spot": Vector2(0.0, 0.0),
	},
	{
		"id": &"fog_den_cache_supply", "item_id": &"first_aid", "amount": 1,
		"prompt": "翻出补给箱里的东西", "spot": Vector2(0.85, 0.55),
	},
]

## 窝周围「别长植被」的半径（米）。狼窝是踩实的空地，草与树不该长在里面。
@export var clearance_radius: float = 9.0

@onready var props: WolfDenBuilder = $AuthoredProps

var _field: TerrainField = null
## 窝里那三只。**开战前就记下来**：清点的是「一开始有几只」，
## 不是「现在还剩几只」——否则狼一只只死掉时，剩余数会骗过「全清」。
var _pack: Array[EnemyBase] = []
var _cache: Array[PickupInteractable] = []
var _cleared: bool = false
var _cache_enabled: bool = false


func _ready() -> void:
	add_to_group(OUTPOST_GROUP)

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("WolfDen 必须挂在 ChunkedWorld 下")
		return
	_field = world.field

	var g := global_position
	global_position = Vector3(g.x, _field.height_at(g.x, g.z), g.z)

	# 先登记清林区再摆件（区块的植被在世界 `_ready` 里建，子节点先 `_ready`）。
	world.register_clearance(Vector2(g.x, g.z), clearance_radius)

	props.build(_field, Vector2(g.x, g.z))
	_build_cache()
	_collect_pack()

	# 读档回来：清过的狼窝还是清的。
	if GameState.get_flag(CLEARED_FLAG):
		_apply_cleared()
	else:
		_set_cache_enabled(false)

	# 存档是在**运行中**读的（死亡界面按 L、快捷读档）：读档那一刻窝里的狼
	# 已经由敌人自己的存档恢复过了，但据点自己的状态（补给箱开没开、
	# 这一处算不算被清）还得跟着回到存档那一刻。
	EventBus.game_loaded.connect(_on_game_loaded)

	GameLog.info("雾里的狼窝就绪", {
		"position": global_position, "wolves": _pack.size(), "cleared": _cleared,
	})


# ------------------------------------------------------------------ 清理

## 窝里还剩几只活着的狼。
func alive_count() -> int:
	var count := 0
	for wolf in _pack:
		if is_instance_valid(wolf) and wolf.is_alive():
			count += 1
	return count


## 一开始有几只。
func pack_size() -> int:
	return _pack.size()


## 窝里的狼。测试用（要逐只打死）。
func wolves() -> Array[EnemyBase]:
	return _pack.duplicate()


func is_cleared() -> bool:
	return _cleared


## 补给箱现在能不能拿。
func cache_enabled() -> bool:
	return _cache_enabled


## 这一处据点属于哪一区。**从坐标查区表**，不另存一份——
## 据点挪了位置，它答的区也跟着变。
func region_id() -> StringName:
	var region := RegionMap.region_at_z(global_position.z)
	return region.id if region != null else &""


func _on_wolf_died(_enemy: EnemyBase) -> void:
	if _cleared:
		return
	if alive_count() > 0:
		return
	_clear()


func _clear() -> void:
	_cleared = true
	GameState.set_flag(CLEARED_FLAG, true)
	_set_cache_enabled(true)
	GameLog.info("敌人据点已清理", {
		"den": name, "region": region_id(), "flag": CLEARED_FLAG,
	})
	# 给玩家一句世界内的反馈：清理不是「任务完成」，是这一区变了。
	_notice("狼窝安静下来了——这一带不会再引来那么多狼")


## 读档回来时把「已清理」落到世界里：狼收掉、补给箱打开。
##
## **狼走敌人自己的那条路径**（`mark_dead`）：不播死亡音效、不发 `died`，
## 但会把「这只狼死了」记进存档——旧存档里只有旗标、没有每只狼的记录，
## 不顺手写上，下一次读档又得靠旗标猜。
## 读档不是「它们刚死」，是「它们早就没了」。
func _apply_cleared() -> void:
	_cleared = true
	_set_cache_enabled(true)
	for wolf in _pack:
		if is_instance_valid(wolf) and wolf.is_alive():
			wolf.mark_dead()


## 读档后把据点自己的状态拉回存档那一刻。
func _on_game_loaded(_slot: int) -> void:
	if GameState.get_flag(CLEARED_FLAG):
		_apply_cleared()
	else:
		_cleared = false
		_set_cache_enabled(false)


# ------------------------------------------------------------------ 补给与摆件

## 窝口的补给：箱子摆在那儿，清掉之前拿不到。
##
## 用 `PickupInteractable.attach_to` 建交互体（它已经会发 `item.collected`、
## 背包满了拒收、状态进存档），视觉是一次性建的箱子——
## **箱子藏在交互体下面**，这样「关掉交互」等于「整箱看不见」。
func _build_cache() -> void:
	var holder := get_node_or_null("Cache") as Node3D
	if holder == null:
		GameLog.error("WolfDen 缺 Cache 节点")
		return

	for entry in CACHE_ITEMS:
		var pickup := PickupInteractable.attach_to(
			holder,
			StringName(entry["id"]),
			StringName(entry["item_id"]),
			int(entry["amount"]),
			String(entry["prompt"]),
			Vector3(1.1, 1.2, 1.1),
		)
		var spot: Vector2 = entry["spot"]
		pickup.position = Vector3(spot.x, 0.0, spot.y)

		var crate := MeshInstance3D.new()
		crate.name = "Crate"
		crate.mesh = PropKit.make_prop(&"crate")
		crate.material_override = PropKit.painted_material()
		pickup.add_child(crate)

		_cache.append(pickup)


func _collect_pack() -> void:
	var wolves_root := get_node_or_null("Wolves")
	if wolves_root == null:
		GameLog.error("WolfDen 缺 Wolves 节点")
		return
	for child in wolves_root.get_children():
		var wolf := child as EnemyBase
		if wolf == null:
			continue
		if wolf.stable_id == &"":
			GameLog.warn("狼窝里的狼没有稳定 ID", {"node": wolf.name})
		_pack.append(wolf)
		if not wolf.died.is_connected(_on_wolf_died):
			wolf.died.connect(_on_wolf_died)


func _set_cache_enabled(enabled: bool) -> void:
	_cache_enabled = enabled
	for pickup in _cache:
		if is_instance_valid(pickup):
			pickup.set_interactive_enabled(enabled)


## 给玩家一行提示。HUD 不在场景树里的固定位置，按分组找。
func _notice(text: String) -> void:
	var hud := get_tree().get_first_node_in_group(&"hud") as HUD
	if hud != null:
		hud.show_notice(text, 5.0)
