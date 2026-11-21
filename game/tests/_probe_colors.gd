extends Node
## 临时探针：把视图模型的各个部件涂成纯色，用来分辨屏幕上谁是谁。
##
## 用途：判断「两只手重叠」到底是怎么重叠的。
## 纯色比肉眼看靠谱——低多边形的棕色木头、棕色手套、棕色箭杆
## 在同一张图上分不出层次，涂成红/绿/蓝之后一眼就清楚了。
##
## 用完即删，不留在仓库里。

const OUT_DIR := "res://../build/screenshots"

const COLORS := {
	"BowFrame": Color(0.9, 0.75, 0.1),
	"StringTop": Color(0.1, 0.9, 0.9),
	"StringBottom": Color(0.1, 0.6, 0.9),
	"LeftHand": Color(1.0, 0.1, 0.1),
	"RightHand": Color(0.1, 0.9, 0.1),
	"LeftArm": Color(0.55, 0.1, 0.8),
	"RightArm": Color(0.9, 0.5, 0.1),
	"NockedArrow": Color(0.15, 0.35, 1.0),
}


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

	var hud := main.get_node_or_null("UI") as HUD
	if hud != null:
		hud.visible = false

	var player: Player = main.get("player")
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
	await _settle(45)

	# 涂色
	var view := bow.get_view_root()
	for child_name in COLORS:
		var node := _find(view, child_name)
		if node == null:
			push_warning("探针：找不到节点 %s" % child_name)
			continue
		var mat := StandardMaterial3D.new()
		mat.albedo_color = COLORS[child_name]
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		(node as MeshInstance3D).material_override = mat

	for node in get_tree().get_nodes_in_group(&"player"):
		node.process_mode = Node.PROCESS_MODE_DISABLED
	for node in get_tree().get_nodes_in_group(&"enemy"):
		node.process_mode = Node.PROCESS_MODE_DISABLED
	await _settle(4)

	await _shot(OUT_DIR + "/_probe_colors.png")
	Input.action_release("fire")
	Input.action_release("aim")
	player.release_mouse()
	get_tree().quit(0)


func _find(root: Node, node_name: String) -> MeshInstance3D:
	if root == null:
		return null
	if root.name == node_name and root is MeshInstance3D:
		return root as MeshInstance3D
	for c in root.get_children():
		var found := _find(c, node_name)
		if found != null:
			return found
	return null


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
