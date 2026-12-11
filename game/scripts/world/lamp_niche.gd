class_name LampNiche
extends Node3D
## 北界的灯龛：雾林的隐藏地点（[docs/world-regions.md](../../docs/world-regions.md) §10.8）。
##
## 雾林北界上的一处石龛，龛里一盏长明灯。守林员录音里那句
## 「无线电里有人回话……对方只重复一句话：别把灯关掉」
## 落到世界里的就是这里：灯一直亮着，木牌上写着同一句话。
##
## **它是「隐藏地点」而不是地点表里的一处地标**：
## 地标是**导航点**——你从远处看见它、朝它走。这处正相反：
## 雾把五十米外的一切都吃掉了，你不走到跟前就不知道那儿有个龛。
## 它靠的是「雾里的灯」那条世界事件把路点亮，而不是靠一件放在远方的地标。
## 所以它像猎人营地遗址一样**由作者摆进场景**（`lamp_niche.tscn`），
## 不进地点表——地点表管的是「这一区有哪些看得见、找得到的地方」。
##
## **贴地**：表里没有它，高度就只能在这儿算。
## 站点在缓坡上，整体按中心贴一次地势，石龛逐块再各自贴一次
## （见 `LampNicheBuilder._add_slab`）。

## 地点 id。与场景里 `LocationTrigger.location_id` 是同一个名字。
@export var niche_id: StringName = &"fog_lamp_niche"
## 龛周围「别长植被」的半径（米）。
##
## 石龛是**人立起来的东西**，树不该从它屋顶中间长出来。
## 半径 7 m 盖住石龛本体（3.3 m 宽）与龛口的两块大石头、柴堆与外圈的余地。
@export var clearance_radius: float = 7.0

@onready var props: LampNicheBuilder = $AuthoredProps

var _field: TerrainField = null


func _ready() -> void:
	add_to_group(&"lamp_niche")

	var world := get_parent() as ChunkedWorld
	if world == null or world.field == null:
		GameLog.error("LampNiche 必须挂在 ChunkedWorld 下")
		return
	_field = world.field

	# 整体贴到地势上：石龛有三米宽，按中心贴地才不会一边陷进土里。
	var g := global_position
	global_position = Vector3(g.x, _field.height_at(g.x, g.z), g.z)

	# **先登记清林区，再摆件**。区块的植被是建块时筛的，
	# 而初始区块在世界（父节点）的 `_ready` 里才建——子节点先 `_ready`，
	# 所以这里登记来得及。不登记的话，一棵树会从屋顶中间长出来，
	# 而没有任何东西会变红（文档里那句「贴着地形」也照样成立）。
	world.register_clearance(Vector2(g.x, g.z), clearance_radius)

	props.build(_field, Vector2(g.x, g.z))
	GameLog.info("北界灯龛就绪", {"id": niche_id, "position": global_position})


## 灯的世界坐标。测试用它验「雾里的灯」那条灯链收在灯龛前——
## 灯链的尽头不是一串无聊的灯，而是这盏灯。
func lamp_position() -> Vector3:
	if props == null:
		return global_position
	var lantern := props.get_node_or_null("Lantern") as Node3D
	return lantern.global_position if lantern != null else global_position
