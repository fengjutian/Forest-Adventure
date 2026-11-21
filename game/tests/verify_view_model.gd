extends Node
## 回归检查：视图模型搬进子视口后，世界是不是真的没被它影响。
##
## 弓现在活在**子视口自己的 World3D** 里（为了零件之间能互相投影，
## 同时绝不往游戏世界里投影）。这条性质很容易在后续改动里被破坏，
## 所以留一个能跑出证据的检查：
##
##   _ver_bow.png     弓在
##   _ver_nobow.png   合成面片藏起来 → 纯世界
##   _ver_nobow2.png  还是纯世界，隔几帧再拍 → 世界的逐帧噪声基线
##
## 配合 build/verify_view.py 判读：
## 扣掉噪声后，弓的影响范围必须**只有弓自己**，地上不能出现弓形黑影。
##
## 用法：godot --path game res://tests/verify_view_model.tscn

const OUT_DIR := "res://../build/screenshots"


func _ready() -> void:
	var main := get_node_or_null("Main")
	if main == null:
		get_tree().quit(1)
		return
	for i in 4:
		await get_tree().process_frame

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
	await _settle(14)
	Input.action_press("fire")
	var bow := main.get_node_or_null("Player/Bow") as Bow
	for i in 300:
		await get_tree().process_frame
		if bow != null and bow.get_charge() >= 0.999:
			break
	await _settle(2)

	# 冻结玩家与敌人：相机呼吸位移和狼的巡逻都会让像素对比失效
	for node in get_tree().get_nodes_in_group(&"player"):
		node.process_mode = Node.PROCESS_MODE_DISABLED
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as Node
		if enemy != null:
			enemy.process_mode = Node.PROCESS_MODE_DISABLED
	await _settle(6)

	# 把 HUD 和狼藏掉再拍。
	#
	# 这两个东西每拍一张就变一次，会把「弓对世界的影响」这个信号淹掉：
	#   - HUD 的 FPS 数字每帧都跳，位置/速度文本在玩家冻结后也还在刷新；
	#   - 狼的冻结姿态取决于它跑到哪儿，同样不可复现。
	# 之前测出弓区以外有 2000 多个强残差，逐个定位后发现全是这两样，
	# 地面上一个都没有。藏掉之后，剩下的差异才真的只可能来自弓。
	# 注意：HUD 是 CanvasLayer，不是 CanvasItem。
	# 之前写的是 `as CanvasItem`，转换永远得到 null，HUD 其实一次都没被藏起来，
	# 剩下的 2000 多个强残差全是左上角那坨一直在跳的 FPS/位置文本。
	var hud := main.get_node_or_null("UI") as CanvasLayer
	if hud != null:
		hud.visible = false
	for node in get_tree().get_nodes_in_group(&"enemy"):
		if node is Node3D:
			(node as Node3D).visible = false
	await _settle(4)

	var quad := main.get_node_or_null("Player/Head/Camera3D/BowViewQuad") as MeshInstance3D
	await _shot(OUT_DIR + "/_ver_bow.png")
	if quad != null:
		quad.visible = false
		await _settle(4)
		await _shot(OUT_DIR + "/_ver_nobow.png")
		await _settle(4)
		await _shot(OUT_DIR + "/_ver_nobow2.png")
		quad.visible = true

	print("VERIFY_DONE")
	get_tree().quit(0)


func _place(player: Player) -> void:
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var wolf := node as EnemyBase
		if wolf == null:
			continue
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
	var absolute := ProjectSettings.globalize_path(file_name)
	image.save_png(absolute)
	print("SHOT:%s" % absolute)
