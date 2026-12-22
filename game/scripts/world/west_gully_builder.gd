class_name WestGullyBuilder
extends Node3D
## 西坡的碎石沟的摆件：沟两壁的乱石、沟口的倒木、绞盘架、旧树桩。
##
## **摆件的位置从路线表推出来**（中线、走向、关口），不抄坐标：
## 路线挪了摆件跟着挪；抄的那份迟早跟表里对不上，
## 而且对不上时没人会发现（同 `RegionSites` 的「不抄坐标」）。
##
## **倒木是能挪开的**：旗标置上之后它被拖到沟边上，碰撞也一并关掉——
## 挪走了还挡路，就是「看起来通了其实没通」。
##
## ## 摆件的性质
##
## 这一沟不是盖出来的，是**冲出来的**：没有直线、没有木结构（除了那台绞盘），
## 石头是滚下来堆在两壁的，沟底的碎石是水冲来的。
## 玩家看见的是一条**被掏空的乱石沟**，不是一条修出来的路。

signal props_built()

## 沟壁乱石的间距（米）。
const WALL_SPACING := 6.5
## 沟底碎石的间距（米）。
const SCREE_SPACING := 8.5
## 旧树桩的间距（米）。
const STUMP_SPACING := 17.0
## 倒木被拖开时挪多远（米）。往沟壁上挪。
const DRAG_OFFSET := 3.2
## 随机抖动的种子。固定值 = 每次生成同一堆石头。
const JITTER_SEED := 40213

var _field: TerrainField = null
var _route: RouteDefinition = null
var _jam: Node3D = null
## 倒木堆里的每一件：{node: Node3D, lift: float}。lift 是它离地的高度。
var _jam_props: Array[Dictionary] = []
var _open := false


## 摆件。高度逐件查高度场，贴在地上。
func build(field: TerrainField, route: RouteDefinition) -> void:
	_field = field
	_route = route
	if field == null or route == null:
		GameLog.error("西坡的碎石沟缺地形或缺路线，摆件没摆出来")
		return

	_place_ravine_walls()
	_place_floor_scree()
	_place_log_jam()
	_place_winch_frame()
	_place_stumps()

	props_built.emit()
	GameLog.info("西坡的碎石沟布置完成", {"route": route.id, "jam": _jam != null})


## 把倒木拖开：挪到沟壁上，碰撞一并关掉。
##
## **挪走之后必须重新贴地**：沟壁是斜的，
## 照原样搬过去的话木头会悬在半空或者陷进土里。
func open_the_way() -> void:
	if _open or _jam == null:
		return
	_open = true
	var normal := _route.gate_normal()
	for entry in _jam_props:
		var prop: Node3D = entry["node"]
		if not is_instance_valid(prop):
			continue
		var position := prop.global_position
		var moved := position + Vector3(normal.x * DRAG_OFFSET, 0.0, normal.y * DRAG_OFFSET)
		moved.y = _ground(moved.x, moved.z) + float(entry["lift"])
		prop.global_position = moved
		_disable_collision(prop)
	GameLog.info("沟口的倒木被拖开了", {"route": _route.id})


## 倒木现在是不是已经拖开。
func is_open() -> bool:
	return _open


## 倒木堆的世界坐标。测试用。
func jam_position() -> Vector3:
	return _jam.global_position if _jam != null else Vector3.ZERO


# ------------------------------------------------------------------ 摆件

## 沟两壁的乱石。石头一路从坡上滚下来，堆在沟的两边。
func _place_ravine_walls() -> void:
	var total := _route.length()
	if total <= 0.001:
		return
	var steps := maxi(int(total / WALL_SPACING), 1)
	var rng := RandomNumberGenerator.new()
	rng.seed = JITTER_SEED
	var index := 0
	for step in range(steps + 1):
		var point := _route.point_at(float(step) / float(steps))
		var tangent := _route.point_at(minf(float(step) / float(steps) + 0.05, 1.0)) - point
		if tangent.length_squared() > 0.0001:
			tangent = tangent.normalized()
		else:
			tangent = _route.gate_tangent()
		var side := Vector2(-tangent.y, tangent.x)
		for sign_value: float in [1.0, -1.0]:
			var offset := _route.carve_width + rng.randf_range(0.4, 1.3)
			var spot := point + side * offset * sign_value
			var rock := _add_prop("WallRock%d" % index,
				PropKit.make_rock(7100 + index * 7 + int(absf(spot.x))),
				spot, rng.randf_range(0.0, 360.0),
				Vector3(1.5, 1.2, 1.5), &"stone")
			rock.scale = Vector3.ONE * rng.randf_range(1.1, 2.1)
			index += 1


## 沟底的碎石。水冲来的，小而密。
func _place_floor_scree() -> void:
	var total := _route.length()
	if total <= 0.001:
		return
	var steps := maxi(int(total / SCREE_SPACING), 1)
	var rng := RandomNumberGenerator.new()
	rng.seed = JITTER_SEED + 91
	var index := 0
	for step in range(steps + 1):
		var point := _route.point_at(float(step) / float(steps))
		var scatter := rng.randf_range(-2.4, 2.4)
		var tangent := _route.gate_tangent()
		var side := Vector2(-tangent.y, tangent.x)
		var spot := point + side * scatter
		var rock := _add_prop("Scree%d" % index, PropKit.make_rock(7300 + index * 13),
			spot, rng.randf_range(0.0, 360.0), Vector3.ZERO, &"stone")
		rock.scale = Vector3.ONE * rng.randf_range(0.35, 0.7)
		index += 1


## 沟口的倒木：三块大石头压着两截断木，横在沟上。
##
## **它是实心的**：玩家走不过去（坡陡、石头高），
## 理由由区域的门槛给（「倒木太粗，徒手拖不动」）。
## 拖开之后它被挪到沟壁上，碰撞也一并关掉。
func _place_log_jam() -> void:
	var gate := _route.gate_point()
	var tangent := _route.gate_tangent()
	var normal := _route.gate_normal()
	# 往区里挪一点：倒木倒在沟口稍里头一点，
	# 玩家站在分界线外就能看见它，也知道路是被它堵住的。
	var center := gate + tangent * 1.8

	_jam = Node3D.new()
	_jam.name = "LogJam"
	add_child(_jam)

	var layout := [
		{"p": -3.1, "s": 2.3, "seed": 7401, "lift": 0.0},
		{"p": -0.9, "s": 2.7, "seed": 7402, "lift": 0.0},
		{"p": 1.4, "s": 2.5, "seed": 7403, "lift": 0.0},
		{"p": 3.2, "s": 1.9, "seed": 7404, "lift": 0.0},
	]
	var index := 0
	for entry in layout:
		var spot := center + normal * float(entry["p"])
		var rock := _add_prop("JamRock%d" % index, PropKit.make_rock(int(entry["seed"])),
			spot, float(index) * 37.0 - 40.0, Vector3(1.8, 1.6, 1.8), &"stone",
			_jam)
		rock.scale = Vector3.ONE * float(entry["s"])
		_jam_props.append({"node": rock, "lift": 0.0})
		index += 1

	# 两截断木：斜搭在石头之间，一截粗的（拖不动的那根），一截断的。
	var log := _add_prop("JamLog", PropKit.make_prop(&"log"),
		center + normal * 0.4, 96.0, Vector3(3.2, 0.8, 0.8), &"wood", _jam)
	_jam_props.append({"node": log, "lift": 0.55})
	var broken := _add_prop("JamLogBroken", PropKit.make_prop(&"log"),
		center + normal * 1.9 - tangent * 0.6, 78.0, Vector3(2.4, 0.6, 0.6), &"wood", _jam)
	broken.scale = Vector3(0.85, 0.85, 0.85)
	_jam_props.append({"node": broken, "lift": 0.35})


## 绞盘：两根立柱架着一个横着的木滚筒，边上有个摇柄。
##
## **架子画在绞盘交互物的位置上**：交互物是作者摆的（`west_gully.tscn`），
## 架子跟着它走；反过来各摆各的，早晚差半米——
## 玩家走到绞盘跟前，摇柄却在地上。
func _place_winch_frame() -> void:
	var winch := get_node_or_null("../Interactables/Winch") as Node3D
	if winch == null:
		GameLog.warn("西坡的碎石沟找不到绞盘，架子没摆出来")
		return
	var spot := Vector2(winch.global_position.x, winch.global_position.z)
	var ground := _ground(spot.x, spot.y)
	var tangent := _route.gate_tangent()
	var normal := Vector2(-tangent.y, tangent.x)
	var yaw := rad_to_deg(tangent.angle())

	# 两根立柱：横跨着路，间距比滚筒长一点。
	for index in range(2):
		var side := 0.85 if index == 0 else -0.85
		var post_spot := spot + normal * side
		_add_box("WinchPost%d" % index, Vector3(0.2, 1.6, 0.2),
			post_spot, yaw, ground + 0.8)

	# 滚筒：横躺着，轴向顺着路（倒木是被横向拖开的）。
	_add_cylinder("WinchDrum", 0.24, 1.5,
		spot, ground + 0.85, Vector3(0.0, deg_to_rad(yaw), PI * 0.5))

	# 摇柄：插在滚筒一头的小把手。
	var crank_spot := spot + tangent * 0.95
	_add_box("WinchCrank", Vector3(0.08, 0.08, 0.55), crank_spot,
		rad_to_deg(tangent.angle()) + 90.0, ground + 0.85)


## 一个方块道具。世界坐标 → 节点。
func _add_box(node_name: String, size: Vector3, world_xz: Vector2, rotation_y: float,
		height: float) -> MeshInstance3D:
	var mesh := BoxMesh.new()
	mesh.size = size
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = PropKit.painted_material()
	instance.rotation.y = deg_to_rad(rotation_y)
	add_child(instance)
	instance.global_position = Vector3(world_xz.x, height, world_xz.y)
	return instance


## 一个圆柱道具。世界坐标 → 节点。
func _add_cylinder(node_name: String, radius: float, height: float, world_xz: Vector2,
		base_height: float, rotation: Vector3) -> MeshInstance3D:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = 8
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = PropKit.painted_material()
	instance.rotation = rotation
	add_child(instance)
	instance.global_position = Vector3(world_xz.x, base_height, world_xz.y)
	return instance


## 旧树桩：一路上都是。**这条路以前有人走过**——
## 有人砍过树、拖过木头，只是后来没人来了。
func _place_stumps() -> void:
	var total := _route.length()
	if total <= 0.001:
		return
	var steps := maxi(int(total / STUMP_SPACING), 1)
	var rng := RandomNumberGenerator.new()
	rng.seed = JITTER_SEED + 517
	var index := 0
	for step in range(steps + 1):
		var point := _route.point_at(float(step) / float(steps))
		var tangent := _route.gate_tangent()
		var side := Vector2(-tangent.y, tangent.x)
		var sign_value := 1.0 if index % 2 == 0 else -1.0
		var spot := point + side * (_route.carve_width + rng.randf_range(0.8, 2.0)) * sign_value
		_add_prop("Stump%d" % index, PropKit.make_prop(&"stump"), spot,
			rng.randf_range(0.0, 360.0), Vector3(0.6, 0.7, 0.6), &"wood")
		index += 1


# ------------------------------------------------------------------ 工具

## 摆一件道具：世界坐标 → 节点，高度查高度场。
##
## `parent` 不给就挂在摆件节点下；给了就挂在它下面（倒木堆要能整体挪走）。
func _add_prop(node_name: String, mesh: Mesh, world_xz: Vector2, rotation_y: float,
		solid_size: Vector3 = Vector3.ZERO, surface: StringName = &"wood",
		parent: Node3D = null) -> Node3D:
	var root := Node3D.new()
	root.name = node_name
	root.rotation.y = deg_to_rad(rotation_y)
	var host := parent if parent != null else self
	host.add_child(root)

	if mesh != null:
		var instance := MeshInstance3D.new()
		instance.mesh = mesh
		instance.material_override = PropKit.painted_material()
		root.add_child(instance)

	if solid_size != Vector3.ZERO:
		var body := StaticBody3D.new()
		body.collision_layer = 1
		body.collision_mask = 0
		# 命中面的材质（docs/archery-and-realism.md §4 P0-2）。
		body.set_meta("arrow_surface", surface)
		var shape := BoxShape3D.new()
		shape.size = solid_size
		var collision := CollisionShape3D.new()
		collision.shape = shape
		body.add_child(collision)
		root.add_child(body)

	root.global_position = Vector3(world_xz.x, _ground(world_xz.x, world_xz.y), world_xz.y)
	return root


## 关掉一件道具的碰撞。拖走的倒木不该再挡路。
func _disable_collision(prop: Node) -> void:
	for child in prop.get_children():
		if child is CollisionShape3D:
			continue
		if child is CollisionObject3D:
			(child as CollisionObject3D).collision_layer = 0
		_disable_collision(child)


func _ground(x: float, z: float) -> float:
	if _field == null:
		return 0.0
	return _field.height_at(x, z)
