extends Node
## 第三人称角色的表现抓图：待机 / 走路两帧 / 蹲下 / 守林站机位。
##
## 用法：godot --path game res://tests/capture_third_person.tscn
## 必须用带图形后端（不能 --headless）。
##
## 走路要抓**两帧**：单帧看不出腿在摆，两张相隔几帧的图才能证明步态真的在动。

const OUT_DIR := "res://../build/screenshots"
const CAPTURE_SIZE := Vector2i(1280, 720)

var _player: Player
var _world: ChunkedWorld


func _ready() -> void:
	get_window().size = CAPTURE_SIZE
	await get_tree().process_frame
	get_window().size = CAPTURE_SIZE

	for i in 30:
		await get_tree().process_frame

	_player = get_tree().get_first_node_in_group(&"player") as Player
	_world = get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if _player == null or _world == null:
		push_error("缺少玩家或分块世界")
		get_tree().quit(1)
		return

	var hud := get_tree().get_first_node_in_group(&"hud") as HUD
	if hud == null:
		hud = get_node_or_null("Main/UI") as HUD
	if hud != null:
		hud.close_controls_hint()

	_player.set_view_mode(Player.ViewMode.THIRD_PERSON)
	_player.global_position = Vector3(0.0, _world.height_at(0.0, 0.0) + 0.1, 6.0)
	_player.rotation.y = 0.0
	for i in 20:
		await get_tree().process_frame
	await _capture("tp_idle.png")

	# 材质特写：把弹簧臂临时收到 2.4 m，并转到 3/4 侧后方——
	# 正后方看不出粗糙度差异，得让阳光在皮革护腕和布斗篷上打出不同的高光。
	var spring := _player.get_node_or_null("CameraPivot/SpringArm3D") as SpringArm3D
	# 第三人称的相机枢轴是角色的**子节点**：转角色只会让相机跟着绕，
	# 永远拍不到正面。要拍正面得转枢轴（枢轴的 Y 没人管，转了不会被覆盖）。
	var pivot := _player.get_node_or_null("CameraPivot") as Node3D
	if spring != null and pivot != null:
		# 过肩偏移会把相机推离角色轴线：正面与特写要正对角色才看得清细节，
		# 所以这几张临时把偏移清零。
		var shoulder_x := spring.position.x
		spring.position.x = 0.0
		spring.spring_length = 2.4
		_player.rotation.y = deg_to_rad(38.0)
		for i in 12:
			await get_tree().process_frame
		await _capture("tp_closeup.png")

		# 正面：兜帽的开脸、鼻子、腰带扣这些细节只能从这边验收。
		_player.rotation.y = 0.0
		pivot.rotation.y = PI + deg_to_rad(30.0)
		for i in 12:
			await get_tree().process_frame
		await _capture("tp_front.png")

		# 头部特写：弹簧臂的碰撞形状会顶到角色身上，把相机挤到别处
		# （拍出来是一片树林），所以这一张临时关掉碰撞。
		var spring_mask := spring.collision_mask
		spring.collision_mask = 0
		spring.spring_length = 0.95
		for i in 12:
			await get_tree().process_frame
		await _capture("tp_head.png")
		spring.collision_mask = spring_mask

		spring.spring_length = 3.0
		spring.position.x = shoulder_x
		pivot.rotation.y = 0.0
		_player.rotation.y = 0.0
		for i in 8:
			await get_tree().process_frame

	# 走路：转到朝南的空地再走——朝北会一头撞上营火，速度归零就抓不到步态
	_player.rotation.y = PI
	Input.action_press("move_forward")
	for i in 40:
		await get_tree().process_frame
	await _capture("tp_walk_a.png")
	for i in 6:
		await get_tree().process_frame
	await _capture("tp_walk_b.png")

	# 冲刺：按住 sprint，速度到 7 m/s，抓 sprint 循环
	Input.action_press("sprint")
	for i in 30:
		await get_tree().process_frame
	await _capture("tp_sprint.png")
	Input.action_release("sprint")
	Input.action_release("move_forward")
	for i in 20:
		await get_tree().process_frame

	# 蹲下
	Input.action_press("crouch")
	for i in 25:
		await get_tree().process_frame
	await _capture("tp_crouch.png")
	Input.action_release("crouch")
	for i in 10:
		await get_tree().process_frame

	# 蓄力举弓：第三人称下弓应该抬起来，而不是永远垂在身侧
	_player.capture_mouse()
	Input.action_press("fire")
	for i in 24:
		await get_tree().process_frame
	await _capture("tp_bow_raised.png")
	Input.action_release("fire")
	for i in 12:
		await get_tree().process_frame

	# 守林站机位：这附近树密，用来确认弹簧臂不再穿树干
	_player.global_position = Vector3(40.0, _world.height_at(40.0, -222.0) + 0.1, -222.0)
	_player.rotation.y = 0.0
	for i in 60:
		await get_tree().process_frame
	await _capture("tp_station.png")

	# 斜坡上的脚部贴地：找一处横向落差明显的坡，站上去看脚有没有悬空 / 陷地
	var best := Vector3.ZERO
	var best_drop := 0.0
	for index in 80:
		var x := -160.0 + float(index) * 4.0
		for z in [40.0, 80.0, -60.0]:
			var drop := absf(_world.height_at(x + 2.0, z) - _world.height_at(x - 2.0, z))
			if drop > best_drop:
				best_drop = drop
				best = Vector3(x, 0.0, z)
	if best_drop > 0.25:
		_player.global_position = Vector3(
			best.x, _world.height_at(best.x, best.z) + 0.1, best.z
		)
		_player.rotation.y = deg_to_rad(26.0)
		_player.velocity = Vector3.ZERO
		for i in 45:
			await get_tree().process_frame
		await _capture("tp_slope.png")

	get_tree().quit(0)


func _capture(file_name: String) -> void:
	for i in 6:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("无法取得渲染结果")
		return
	var absolute := ProjectSettings.globalize_path(OUT_DIR + "/" + file_name)
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	if image.save_png(absolute) != OK:
		push_error("截图写入失败：%s" % absolute)
		return
	print("SHOT %s %dx%d" % [absolute, image.get_width(), image.get_height()])
