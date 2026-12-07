class_name RidgeSignalBuilder
extends Node3D
## 山脊信号装置站点的作者摆件。
##
## 与营地 / 守林站同一套做法：物件按局部坐标摆，高度逐件查高度场，
## 这样即使站点选在岭肩上，基座和路障也不会一半悬空。
##
## 这些是人造物，不参与程序化重新生成。

signal props_built()

## 隘口路障离站点中心的距离（米）。
##
## 站点在 z = -380，雾林的门槛在 z = -400。路障摆在中间：
## 玩家先看见路被堵着（世界内反馈），再走到边界才被区域系统挡回去。
const BARRICADE_DISTANCE := 14.0

var _height_provider: Variant = null
## 站点中心的世界坐标（XZ）。
var _origin: Vector2 = Vector2.ZERO


func build(height_provider: Variant, origin: Vector2) -> void:
	_height_provider = height_provider
	_origin = origin

	_place_base()
	_place_mast()
	_place_warning_post()
	_place_debris()
	_place_barricade()

	props_built.emit()
	GameLog.info("山脊装置站点布置完成", {"origin": origin})


## 摆一个物件：局部坐标 → 世界坐标，高度逐件查高度场。
##
## 局部 Y 写 0，再直接给**全局**高度：父节点（站点）本身已经贴过地，
## 把世界高度当局部坐标写进去会再叠一次父节点的高度，物件整个浮在半空。
func _add_prop(node_name: String, mesh: Mesh, local_position: Vector2, rotation_y: float,
		solid_size: Vector3 = Vector3.ZERO, mesh_offset: Vector3 = Vector3.ZERO) -> Node3D:
	var root := Node3D.new()
	root.name = node_name
	root.rotation.y = deg_to_rad(rotation_y)
	add_child(root)

	if mesh != null:
		var instance := MeshInstance3D.new()
		instance.mesh = mesh
		instance.material_override = PropKit.painted_material()
		instance.position = mesh_offset
		root.add_child(instance)

	if solid_size != Vector3.ZERO:
		var body := StaticBody3D.new()
		body.collision_layer = 1
		body.collision_mask = 0
		# 命中面的材质（docs/archery-and-realism.md §4 P0-2）：站点的东西都是木头。
		body.set_meta("arrow_surface", &"wood")
		var shape := BoxShape3D.new()
		shape.size = solid_size
		var collision := CollisionShape3D.new()
		collision.shape = shape
		body.add_child(collision)
		root.add_child(body)

	var world := _origin + local_position
	root.position = Vector3(local_position.x, 0.0, local_position.y)
	root.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)
	return root


func _ground(x: float, z: float) -> float:
	if _height_provider == null:
		return 0.0
	return float(_height_provider.height_at(x, z))


## 混凝土基座。反射板就装在基座北面的卡座上。
##
## 底下垫土：山脊上碎石多，基座不是凭空浮在坡上的。
func _place_base() -> void:
	var base := Node3D.new()
	base.name = "Base"
	add_child(base)

	var mesh := BoxMesh.new()
	mesh.size = Vector3(2.6, 1.0, 2.6)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.42, 0.41, 0.38)
	material.roughness = 0.95
	instance.material_override = material
	instance.position = Vector3(0.0, 0.42, 0.0)
	base.add_child(instance)

	var world := _origin
	base.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)


## 立杆与空的反射板卡座。
##
## 卡座是空的——反射板在守林站里，玩家得带上来。
## 这就是这一章的全部：把一块板子带回来，装上，装置才响。
func _place_mast() -> void:
	var mast := Node3D.new()
	mast.name = "Mast"
	add_child(mast)
	var world := _origin + Vector2(0.0, 0.9)
	mast.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)

	var pole := MeshInstance3D.new()
	pole.name = "Pole"
	var pole_mesh := BoxMesh.new()
	pole_mesh.size = Vector3(0.22, 4.6, 0.22)
	pole.mesh = pole_mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.3, 0.31, 0.33)
	material.roughness = 0.7
	material.metallic = 0.4
	pole.material_override = material
	pole.position = Vector3(0.0, 2.3, 0.0)
	mast.add_child(pole)

	# 卡座：朝北的一个方框，斜着抬起来对着雾林的方向。
	var socket := MeshInstance3D.new()
	socket.name = "Socket"
	var socket_mesh := BoxMesh.new()
	socket_mesh.size = Vector3(1.3, 0.12, 1.3)
	socket.mesh = socket_mesh
	socket.material_override = PropKit.painted_material()
	socket.position = Vector3(0.0, 4.35, -0.25)
	socket.rotation_degrees = Vector3(-28.0, 0.0, 0.0)
	mast.add_child(socket)

	# 卡座的四根边框：一块板子放进去刚好卡住。
	for index in range(4):
		var edge := MeshInstance3D.new()
		edge.name = "SocketEdge%d" % index
		var edge_mesh := BoxMesh.new()
		edge_mesh.size = Vector3(1.4, 0.16, 0.12) if index < 2 else Vector3(0.12, 0.16, 1.4)
		edge.mesh = edge_mesh
		edge.material_override = PropKit.painted_material()
		var offset := Vector3(0.0, 4.42, -0.25)
		if index == 0:
			offset.z -= 0.65
		elif index == 1:
			offset.z += 0.65
		elif index == 2:
			offset.x -= 0.65
		else:
			offset.x += 0.65
		edge.position = offset
		edge.rotation_degrees = Vector3(-28.0, 0.0, 0.0)
		mast.add_child(edge)


## 警示桩。立在基座旁边，牌面朝南（来路的方向）。
func _place_warning_post() -> void:
	_add_prop("WarningPost", PropKit.make_prop(&"signpost"),
		Vector2(-3.4, 2.6), 6.0, Vector3(0.24, 2.0, 0.24))


## 基座周围的杂物：旧电池箱和一只空油桶。
##
## 这儿被人来过一阵：装置是维护过的，只是维护到一半停了。
func _place_debris() -> void:
	_add_prop("BatteryCase", PropKit.make_prop(&"crate"), Vector2(2.9, -1.4), 14.0,
		Vector3(1.2, 0.9, 1.0))
	_add_prop("OilDrum", PropKit.make_prop(&"barrel"), Vector2(-2.6, -2.2), 32.0,
		Vector3(0.7, 0.9, 0.7))


## 隘口路障：横在往北的路口上。
##
## 这是**世界内的反馈**（docs/open-world-design.md §8）：临时边界不能是一堵透明墙，
## 玩家得先看见「这条路被人封住了」，才知道后面那道边界是人为的。
func _place_barricade() -> void:
	var spot := Vector2(0.6, -BARRICADE_DISTANCE)

	_add_prop("BarricadeCrateA", PropKit.make_prop(&"crate"), spot + Vector2(-1.5, 0.0), 12.0,
		Vector3(1.2, 0.9, 1.0))
	_add_prop("BarricadeCrateB", PropKit.make_prop(&"crate"), spot + Vector2(0.6, 0.5), -8.0,
		Vector3(1.2, 0.9, 1.0))
	_add_prop("BarricadePile", PropKit.make_prop(&"woodpile"), spot + Vector2(-0.4, -0.9), 4.0,
		Vector3(1.8, 1.0, 0.8))
	_add_prop("BarricadePost", PropKit.make_prop(&"signpost"), spot + Vector2(2.6, -1.4), -14.0,
		Vector3(0.22, 1.9, 0.22))
