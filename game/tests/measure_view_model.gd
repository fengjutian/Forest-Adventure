extends Node
## 量测：视图模型各部件在**屏幕像素**上的位置。
##
## 调弓的构图时，「两只手叠没叠」「箭尖在不在准星上」这类问题
## 靠肉眼看截图会看错——低多边形叠在一起之后，
## 眼睛分不清「手压在手」和「小臂压在手」，
## 也看不出箭尖差的那二三十像素。
##
## 这里把关键点直接投影到屏幕坐标上打出来：
##   握弓手 / 拉弦手 / 上下弓梢 / 箭尾 / 箭尖，
##   再加上它们在弓本地坐标里的位置（看部件之间的真实间距）。
##
## 同时在几个时刻各拍一张图：
##   满弦 → 松手瞬间 → 手撤回到弓把下方。
## 弓的姿态变化因此是可复核的，而不是「看起来好像歪了」。
##
## 用法：godot --path game res://tests/measure_view_model.tscn
## （需要图形后端，不能 --headless，否则拍出来是空帧）

const OUT_DIR := "res://../build/screenshots"


func _ready() -> void:
	var main := get_node_or_null("Main")
	if main == null:
		get_tree().quit(1)
		return
	for i in 6:
		await get_tree().process_frame

	# 冻结昼夜循环：太阳一直在走的话，两次拍出来的画面没法对比。
	var time_of_day := main.get_node_or_null("WorldManager/TimeOfDay")
	if time_of_day != null:
		time_of_day.set("time_locked", true)
		time_of_day.set("locked_minutes", 480.0)

	var player: Player = main.get("player")
	player.set_view_mode(Player.ViewMode.FIRST_PERSON)
	var camera: Camera3D = main.get_node_or_null("Player/Head/Camera3D")
	if player == null or camera == null:
		get_tree().quit(1)
		return
	camera.current = true
	_place(player)
	await _settle(20)

	player.capture_mouse()
	Input.action_press("aim")
	await _settle(20)
	Input.action_press("fire")
	var bow := main.get_node_or_null("Player/Bow") as Bow
	# 等弦真的拉满再量：蓄满要 1.1 s，按帧等的话拍到的力度跟着帧率变。
	for i in 300:
		await get_tree().process_frame
		if bow != null and bow.get_charge() >= 0.999:
			break
	await _settle(45)

	_measure(bow, "aim_full_draw")
	await _shot(OUT_DIR + "/_measure_aim.png")

	Input.action_release("fire")
	# 松手后的量测按**秒**等，不用帧数等：
	# 弦的抖动是按秒算的（6.2 Hz 的衰减正弦），
	# 按帧等的话同一份代码两次跑出来的抖动幅度不一样。
	await get_tree().create_timer(0.12).timeout
	_measure(bow, "release_0.12s")
	await _shot(OUT_DIR + "/_measure_release.png")

	await get_tree().create_timer(0.30).timeout
	_measure(bow, "release_0.42s")
	await _shot(OUT_DIR + "/_measure_settled.png")

	Input.action_release("aim")
	player.release_mouse()
	print("MEASURE_DONE")
	get_tree().quit(0)


## 把关键点打到屏幕像素坐标上。
func _measure(bow: Bow, tag: String) -> void:
	var root := bow.get_view_root()
	if root == null:
		print("MEASURE %s : 没有视图模型" % tag)
		return
	var pivot := root.get_node_or_null("BowPivot") as Node3D
	var cam := root.get_parent() as Camera3D
	if pivot == null or cam == null:
		print("MEASURE %s : 视图模型结构不对" % tag)
		return

	var left_hand := pivot.get_node_or_null("LeftHand") as Node3D
	var right_hand := pivot.get_node_or_null("RightHand") as Node3D
	var limb_up := pivot.get_node_or_null("BowLimbUpper") as Node3D
	var limb_low := pivot.get_node_or_null("BowLimbLower") as Node3D
	var arrow := root.get_node_or_null("NockedArrow") as Node3D

	print("--- MEASURE %s ---" % tag)
	if left_hand != null:
		_pt(cam, "left_hand", left_hand.global_position)
	if right_hand != null:
		_pt(cam, "right_hand", right_hand.global_position)
	if limb_up != null:
		_pt(cam, "tip_upper", pivot.global_transform * _tip(limb_up, PropKit.bow_limb_tip_upper()))
	if limb_low != null:
		_pt(cam, "tip_lower", pivot.global_transform * _tip(limb_low, PropKit.bow_limb_tip_lower()))
	if arrow != null:
		_pt(cam, "arrow_nock", arrow.global_position)
		_pt(cam, "arrow_tip", arrow.global_transform * Vector3(0.0, 0.0, -Bow.ARROW_LENGTH))
		print("    arrow_visible = %s" % arrow.visible)
		# 箭尖在视图模型根坐标系里的位置：
		# bow.gd 的 _aim_offset() 解出来应该是 x = 0、y = 0（在相机视线上）。
		print("    tip_in_view_root = %s"
			% str(arrow.transform * Vector3(0.0, 0.0, -Bow.ARROW_LENGTH)))
	if left_hand != null and right_hand != null:
		var a := cam.unproject_position(left_hand.global_position)
		var b := cam.unproject_position(right_hand.global_position)
		print("    两手距离 = %.0f px" % a.distance_to(b))
	print("    raise = %.3f   charge = %.3f" % [bow.get_raise(), bow.get_charge()])


## 弓梢在弓本地坐标里的当前位置（弓臂转过受力弯曲之后）。
func _tip(limb: Node3D, rest_tip: Vector3) -> Vector3:
	return limb.position + limb.basis * (rest_tip - limb.position)


func _pt(cam: Camera3D, label: String, world: Vector3) -> void:
	var px := cam.unproject_position(world)
	print("    %-12s = (%7.1f, %7.1f)" % [label, px.x, px.y])


func _place(player: Player) -> void:
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var wolf := node as EnemyBase
		if wolf == null:
			continue
		# 用狼的**出生点**摆机位：它跑到哪儿取决于帧率，出生点是写死的。
		var anchor := wolf.global_position
		var home: Variant = wolf.get("_home")
		if home is Vector3:
			anchor = home
		var angle := deg_to_rad(38.0)
		var spot := anchor + Vector3(sin(angle), 0.0, cos(angle)) * 5.5
		player.global_position = spot
		player.velocity = Vector3.ZERO
		player.look_at(anchor + Vector3(0.0, 0.75, 0.0), Vector3.UP)
		var head := player.get_node_or_null("Head") as Node3D
		if head != null:
			head.rotation_degrees = Vector3(-5.0, 0.0, 0.0)
		return
	player.global_position = Vector3.ZERO


func _settle(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame


func _shot(file_name: String) -> void:
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null:
		return
	image.save_png(ProjectSettings.globalize_path(file_name))
