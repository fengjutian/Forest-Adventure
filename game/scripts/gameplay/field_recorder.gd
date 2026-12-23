class_name FieldRecorder
extends Node
## 相机（docs/game-design.md §4.2 探索工具）：把远处看见的东西记到地图上。
##
## **「记录」不是「发现」**：记录只写一个世界旗标、只在纸地图上多一个点，
## 不触发地点发现、不发奖励、不解锁快速旅行、也不打开任何一道门槛。
## 走到跟前才算到过——那是地点触发器的事。
##
## **三条判据，缺一条就不给记**：
## 1. **够远**（`MIN_DISTANCE`）：站在它面前的东西不算「远处」，
##    走过去就发现了，记它没有意义；
## 2. **在准星上**（`MAX_ANGLE_DEGREES`）：准星指着谁才记谁；
## 3. **看得见**（`terrain_blocks`）：视线被山挡住的不算——
##    隔着山看见的东西不算看见。
##
## **为什么要望远镜**：没有放大，远处那东西只是一团轮廓，认不出是什么；
## 有了放大才认得出来，也才谈得上「记下来」。

## 分组。测试用它找这件工具。
const GROUP := &"field_recorder"

## 最近多远才算「远处」（米）。
const MIN_DISTANCE := 25.0
## 最远多远（米）。再远也认不出是什么了。
const MAX_DISTANCE := 320.0
## 准星中心容许的最大偏角（度）。
const MAX_ANGLE_DEGREES := 12.0
## 地形高出视线多少米就算挡住了。
##
## **留一点余量**：视线常常擦着坡面过去，
## 卡得太紧的话「明明看得见却记不下来」。
const TERRAIN_CLEARANCE := 2.0
## 沿视线采多少个点查地形。
const TERRAIN_SAMPLES := 28
## 目标脚下多长的一段不算「挡路」——目标自己就长在坡上。
const TARGET_EXEMPT_DISTANCE := 6.0

var _player: Player = null
## 望远镜。相机只在望远镜举着的时候才工作——**看得见才谈得上记**。
var _binoculars: Binoculars = null


func _ready() -> void:
	add_to_group(GROUP)
	_player = get_tree().get_first_node_in_group(&"player") as Player
	_binoculars = get_tree().get_first_node_in_group(&"binoculars") as Binoculars


## 轮询快门键。
##
## **为什么不用 `_unhandled_input`**：那条路只认真的输入事件，
## 而测试用 `Input.action_press()` 驱动时走的是动作状态那条路——
## 走两遍会重复触发（「已记录」刚弹出来又变成「已经记下了」）。
## 轮询只有一条路，测试与真人玩的是同一套。
func _process(_delta: float) -> void:
	if Input.is_action_just_pressed("record"):
		take_record()


## 记一次。返回 true = 真的记下了什么。
func take_record() -> bool:
	if _player == null:
		return false
	if _binoculars == null or not _binoculars.is_raised():
		# 没举望远镜就没在「看」，按快门没意义。
		return false

	var target := pick_target()
	if target == null:
		GameLog.info("快门按下，但取景框里没有可记的地标")
		return false
	if target.is_recorded():
		_notify("%s已经记下了" % target.landmark_name())
		return false
	if not target.record():
		return false
	_notify("已记录：%s" % target.landmark_name())
	return true


## 取景框正对着谁。
##
## **准星最近优先**：多个地标都在视野里时，取与视线夹角最小的那个，
## 而不是离得最近的——玩家瞄的是谁就是谁。
func pick_target() -> FieldRecordable:
	if _player == null:
		return null
	var camera := _player.get_active_camera()
	if camera == null:
		return null
	var origin := camera.global_position
	var forward := -camera.global_transform.basis.z

	var best: FieldRecordable = null
	var best_angle := MAX_ANGLE_DEGREES
	for node in get_tree().get_nodes_in_group(FieldRecordable.GROUP):
		var candidate := node as FieldRecordable
		if candidate == null or not candidate.recordable:
			continue
		var focus := candidate.focus_point()
		var to_target := focus - origin
		var distance := to_target.length()
		if distance < MIN_DISTANCE or distance > MAX_DISTANCE:
			continue
		var angle := rad_to_deg(forward.angle_to(to_target.normalized()))
		if angle > best_angle:
			continue
		if terrain_blocks(origin, focus):
			continue
		best_angle = angle
		best = candidate
	return best


## 视线是否被地形挡住。
##
## **查高度场，不查物理碰撞**：物理碰撞只存在于已加载的区块里，
## 而远处那段的区块往往还没建——拿物理去查，等于「没加载 = 没挡住」，
## 隔着山也能记下来。高度场哪儿都在。
##
## 目标脚下那一段不算：目标自己就长在坡上，
## 差一点点高度就把自己的山当成了遮挡。
func terrain_blocks(from: Vector3, to: Vector3) -> bool:
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null or world.field == null:
		return false
	var field := world.field
	var total := from.distance_to(to)
	if total < 1.0:
		return false
	for index in range(1, TERRAIN_SAMPLES):
		var t := float(index) / float(TERRAIN_SAMPLES)
		var point := from.lerp(to, t)
		if total * (1.0 - t) < TARGET_EXEMPT_DISTANCE:
			break
		var ground := field.height_at(point.x, point.z)
		if ground > point.y + TERRAIN_CLEARANCE:
			return true
	return false


func _notify(text: String) -> void:
	var hud := get_tree().get_first_node_in_group(&"hud") as HUD
	if hud != null:
		hud.show_notice(text, 3.0)
