extends Node
## 弓的第一人称表现预览：单独出「垂弓」和「举弓蓄力」两张图。
##
## 用法：godot --path game res://tests/capture_bow.tscn
##
## 迭代弓的构图时用这个，比跑整套战斗截图快得多：
## 弓的位置、比例、配色、箭的可见性，全在这两张图上一眼能看不出来。
## 注意：必须使用带图形后端的 Godot（不能 --headless），否则拿到的是空帧。
##
## 关于「两次跑出来的图能不能逐像素一样」：
## **不能**，而且这是有意保留的——
##   - 弓有呼吸摆动（_bob_time 随时间累积），冻结的瞬间相位随机器帧率而变，
##     弓会整体差 1~3 px；
##   - 世界的 SSAO 采样带随机性，树冠轮廓每帧都会跳；
##   - 狼在冻结前走了多远取决于帧率，冻结时的姿态随之不同。
## 要比「两套配置谁更好」，请在**同一次运行里**拍两张对照图，
## 那样弓的相位是同一个，差分结果才有意义。

const OUT_DIR := "res://../build/screenshots"


func _ready() -> void:
	var main := get_node_or_null("Main")
	if main == null:
		push_error("找不到 Main 场景")
		get_tree().quit(1)
		return

	for i in 4:
		await get_tree().process_frame

	# 冻结昼夜循环。
	#
	# 不冻结的话，捕捉期间太阳会一直在走：
	# 树影跟着挪，截图根本没法复现，两次拍出来的画面没法对比
	# （实测：同一轮里相隔几帧的两张图，树的阴影区域就已经差了几千像素）。
	# 弓的构图/配色评审需要「同一张图拍两次要一模一样」。
	var time_of_day := main.get_node_or_null("WorldManager/TimeOfDay")
	if time_of_day != null:
		time_of_day.set("time_locked", true)
		time_of_day.set("locked_minutes", 480.0)

	# 按键提示会盖住画面右侧，预览时先收起
	var hud := main.get_node_or_null("UI") as HUD
	if hud != null:
		hud.close_controls_hint()

	var player: Player = main.get("player")
	player.set_view_mode(Player.ViewMode.FIRST_PERSON)
	var camera: Camera3D = main.get_node_or_null("Player/Head/Camera3D")
	if player == null or camera == null:
		push_error("找不到玩家或相机")
		get_tree().quit(1)
		return
	camera.current = true

	_place(player)

	# 1) 垂弓：没举弓时的日常姿势
	await _settle(20)
	var frozen := _freeze_scene()
	await _settle(4)
	await _shot(OUT_DIR + "/bow_hip.png")
	_thaw(frozen)

	# 2) 举弓蓄力：拉满弦的样子
	player.capture_mouse()
	Input.action_press("aim")
	await _settle(14)
	Input.action_press("fire")
	# 必须等到弦真的拉满再拍：
	# 蓄满要 1.1 s，按固定帧数等的话，拍到的力度跟着机器帧率变——
	# 之前在 60 fps 下只拍到 40% 的弦，箭尾的位置差好几厘米，
	# 照着那张图调构图会一直对不准。
	var bow := main.get_node_or_null("Player/Bow") as Bow
	for i in 300:
		await get_tree().process_frame
		if bow != null and bow.get_charge() >= 0.999:
			break
	# 蓄满之后还要再等一会儿：弓弦的位移是**平滑插值**过去的，
	# 蓄满 ≠ 弦已经到位。差 1% 的弦距就是手和箭尾挪几毫米，
	# 同一段代码连拍两次会差出一万多个像素，没法做像素级比对。
	await _settle(45)
	frozen = _freeze_scene()
	await _settle(4)
	await _shot(OUT_DIR + "/bow_aim.png")
	_thaw(frozen)

	# 3) 松手之后的弓：弓弦正在阻尼摆动（§P2-2）
	#
	# 顺序很重要：
	#   - 必须先让弓自己处理松手（弦的抖动是弓的状态），
	#     再冻结场景——冻结会把玩家连同弓一起停掉，
	#     松手根本不会被处理，拍到的还是蓄满的样子；
	#   - 必须趁早拍：弦的摆动只有半秒左右，
	#     等久了就抖完了，什么都看不出来。
	#
	# 用**时间**等，不用帧数等：弦的抖动是按秒算的
	# （6.2 Hz 的正弦 + 指数衰减），按帧等的话
	# 拍到的抖动幅度会跟着机器帧率变，两次拍出来不是一回事。
	Input.action_release("fire")
	await get_tree().create_timer(0.12).timeout
	frozen = _freeze_scene()
	await _settle(1)
	await _shot(OUT_DIR + "/bow_release.png")
	_thaw(frozen)

	# 4) 再过一会儿：手已经松开、撤回到弓把下方，弦还在小幅摆动
	await get_tree().create_timer(0.30).timeout
	frozen = _freeze_scene()
	await _settle(1)
	await _shot(OUT_DIR + "/bow_release_settled.png")
	_thaw(frozen)

	Input.action_release("aim")
	player.release_mouse()

	get_tree().quit(0)


## 冻结玩家与所有敌人，返回被冻结的节点（用来恢复）。
##
## 相机有呼吸位移、狼在巡逻，两张图之间差几帧世界就变了，
## 截图没法互相比对。冻结之后画面里除了弓以外的东西都不会动。
func _freeze_scene() -> Array[Node]:
	var frozen: Array[Node] = []
	var player := get_tree().get_first_node_in_group(&"player")
	if player != null and player.process_mode != Node.PROCESS_MODE_DISABLED:
		player.process_mode = Node.PROCESS_MODE_DISABLED
		frozen.append(player)
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as Node
		if enemy != null and enemy.process_mode != Node.PROCESS_MODE_DISABLED:
			enemy.process_mode = Node.PROCESS_MODE_DISABLED
			frozen.append(enemy)
	return frozen


func _thaw(frozen: Array[Node]) -> void:
	for node in frozen:
		node.process_mode = Node.PROCESS_MODE_INHERIT


## 站到林狼侧前方，视线略微下压——和战斗截图同一机位，方便前后对比。
func _place(player: Player) -> void:
	var wolf := _find_wolf()
	if wolf == null:
		player.global_position = Vector3(0.0, 0.0, 0.0)
		return

	# 用狼的**出生点**而不是它此刻的位置来摆机位。
	#
	# 狼是会巡逻的，它跑到哪儿取决于跑了多久，也就是取决于机器帧率。
	# 之前按它当前位置摆机位，同一份代码连拍两次都落在不同地方
	# （实测两次运行整帧差 6 万像素），截图根本没法互相比对。
	# 出生点（EnemyBase._home）是场景里写死的，稳。
	var anchor := wolf.global_position
	var home: Variant = wolf.get("_home")
	if home is Vector3:
		anchor = home

	var angle := deg_to_rad(38.0)
	var offset := Vector3(sin(angle), 0.0, cos(angle)) * 5.5
	var spot := anchor + offset
	spot.y = _ground_at(spot)

	player.global_position = spot
	player.velocity = Vector3.ZERO

	var look := anchor + Vector3(0.0, 0.75, 0.0)
	if player.has_method("look_at"):
		player.look_at(look, Vector3.UP)
	var head := player.get_node_or_null("Head") as Node3D
	if head != null:
		head.rotation_degrees = Vector3(-5.0, 0.0, 0.0)


func _find_wolf() -> EnemyBase:
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy != null:
			return enemy
	return null


func _ground_at(point: Vector3) -> float:
	var terrain := get_tree().get_first_node_in_group(&"terrain") as Node3D
	if terrain == null or not terrain.has_method("height_at"):
		return point.y
	return float(terrain.call("height_at", point.x, point.z))


func _settle(frames: int) -> void:
	for i in frames:
		await get_tree().process_frame


func _shot(file_name: String) -> void:
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("无法取得渲染结果")
		return
	var absolute := ProjectSettings.globalize_path(file_name)
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	var err := image.save_png(absolute)
	if err != OK:
		push_error("截图写入失败：%s（错误 %d）" % [absolute, err])
		return
	print("SCREENSHOT_SAVED:%s %dx%d" % [absolute, image.get_width(), image.get_height()])
