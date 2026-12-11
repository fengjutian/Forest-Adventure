class_name WolfDenBuilder
extends Node3D
## 雾里的狼窝的摆件：岩檐、洞口、骨头、被踩实的地面、一截死木。
##
## 与营地 / 守林站 / 灯龛同一套做法：物件按局部坐标摆，高度逐件查高度场。
##
## **它是「自然形成的」，不是盖出来的**：没有直线、没有木结构（除了那只补给箱）——
## 石头是滚到一堆的，骨头是吃剩下的，地面是被爪子踩实的。
## 玩家从雾里看见的是**一个比周围更暗的洞**，不是一座建筑。

signal props_built()

var _height_provider: Variant = null
## 站点中心的世界坐标（XZ）。
var _origin: Vector2 = Vector2.ZERO
## 洞口朝南（+Z），狼窝对着雾林深处。
var _stone: StandardMaterial3D = null
var _bone: StandardMaterial3D = null


func build(height_provider: Variant, origin: Vector2) -> void:
	_height_provider = height_provider
	_origin = origin

	_stone = StandardMaterial3D.new()
	_stone.albedo_color = Color(0.34, 0.33, 0.31)
	_stone.roughness = 0.96
	_stone.metallic = 0.0

	_bone = StandardMaterial3D.new()
	_bone.albedo_color = Color(0.82, 0.80, 0.72)
	_bone.roughness = 0.85
	_bone.metallic = 0.0

	_place_floor()
	_place_mouth()
	_place_overhang()
	_place_boulders()
	_place_bones()
	_place_deadwood()

	props_built.emit()
	GameLog.info("狼窝布置完成", {"origin": origin})


# ------------------------------------------------------------------ 地面与洞

## 被踩实的地面：一圈颜色更深、没有草的土。程序化的草会绕开它
## （狼窝登记了清林区，清林区同时挡草，见 ChunkedWorld.register_clearance）。
func _place_floor() -> void:
	var floor_mesh: CylinderMesh = CylinderMesh.new()
	floor_mesh.top_radius = 4.6
	floor_mesh.bottom_radius = 4.9
	floor_mesh.height = 0.06
	floor_mesh.radial_segments = 16
	floor_mesh.rings = 1

	var dirt := StandardMaterial3D.new()
	dirt.albedo_color = Color(0.22, 0.19, 0.15)
	dirt.roughness = 1.0

	var instance := MeshInstance3D.new()
	instance.name = "TrampledGround"
	instance.mesh = floor_mesh
	instance.material_override = dirt
	instance.position = Vector3(0.0, 0.02, 0.0)
	add_child(instance)


## 洞口：岩檐下的一团黑。**进不去**——它是狼窝的口，不是一条通道。
##
## **一堵暗色平面 + 一圈石头**，而不是一个黑盒子或黑球：
## 盒子从侧面看是一块立着的黑板，球从凸坡上伸出来是一个黑石头——
## 它们在白天的日光下都不像「洞」。暗平面贴在坡上，边缘由石头压住，
## 露出来的部分才是一个边界模糊的开口。
func _place_mouth() -> void:
	var mouth := MeshInstance3D.new()
	mouth.name = "Mouth"
	var quad := QuadMesh.new()
	quad.size = Vector2(2.2, 1.9)
	mouth.mesh = quad
	var dark := StandardMaterial3D.new()
	dark.albedo_color = Color(0.02, 0.02, 0.02)
	dark.roughness = 1.0
	dark.cull_mode = BaseMaterial3D.CULL_DISABLED
	mouth.material_override = dark

	var mouth_spot := Vector2(0.0, -3.15)
	var world := _origin + mouth_spot
	var base_y := _ground(_origin.x, _origin.y)
	mouth.position = Vector3(0.0, _ground(world.x, world.y) - base_y + 1.0, mouth_spot.y)
	add_child(mouth)

	# 洞口是实的：玩家不能走进黑里。碰撞体比平面厚一点，藏在石头后面。
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	# 命中面的材质：石缝是石头（箭打上去弹开）。
	body.set_meta("arrow_surface", &"stone")
	var shape := BoxShape3D.new()
	shape.size = Vector3(3.0, 2.2, 0.8)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position = mouth.position + Vector3(0.0, 0.0, -0.3)
	body.add_child(collision)
	add_child(body)


## 岩檐：洞口上方压着一块横出去的石头，把光挡住。
##
## 用一块**大石头**（`make_rock`）而不是方板：方板在日光下是一条悬空的梁，
## 石头压在洞口上才像「这一块是从上面塌下来的」。
func _place_overhang() -> void:
	var rock := _add_prop("Overhang", PropKit.make_rock(7310), Vector2(0.0, -3.0), 24.0,
		Vector3(2.6, 1.0, 2.0), &"stone")
	rock.scale = Vector3(2.6, 1.0, 2.0)
	# 抬到洞口上方：局部坐标 +2.05（父节点已经贴过地）。
	rock.global_position += Vector3(0.0, 1.78, 0.0)


## 洞口两侧与背后堆着的石头。大小不一，位置不齐——**自然堆出来的**。
##
## 用 `PropKit.make_rock(seed)` 逐块生成：每块石头的形状都不同，
## 而管线里的那一个 `rock` 键只有一种形状，摆六块会像复制粘贴。
## 其中两块贴着洞口放：方盒一样的黑口要是两边没有石头挡着，
## 从侧面看就是一块立着的黑板。
func _place_boulders() -> void:
	var layout := [
		{"p": Vector2(-1.75, -2.7), "rot": 41.0, "s": 1.8, "seed": 7307},
		{"p": Vector2(1.75, -2.7), "rot": -47.0, "s": 1.85, "seed": 7308},
		{"p": Vector2(-1.7, -3.5), "rot": 12.0, "s": 1.35, "seed": 7309},
		{"p": Vector2(1.7, -3.5), "rot": -19.0, "s": 1.3, "seed": 7311},
		{"p": Vector2(-2.6, -1.2), "rot": 14.0, "s": 1.55, "seed": 7301},
		{"p": Vector2(2.5, -1.4), "rot": -28.0, "s": 1.7, "seed": 7302},
		{"p": Vector2(-3.6, 0.6), "rot": 47.0, "s": 1.15, "seed": 7303},
		{"p": Vector2(3.9, 0.3), "rot": -61.0, "s": 1.05, "seed": 7304},
		{"p": Vector2(-2.3, -3.9), "rot": 8.0, "s": 1.9, "seed": 7305},
		{"p": Vector2(2.2, -4.0), "rot": -12.0, "s": 1.8, "seed": 7306},
	]
	var index := 0
	for entry in layout:
		var root := _add_prop("Boulder%d" % index,
			PropKit.make_rock(int(entry["seed"])), entry["p"], float(entry["rot"]),
			Vector3(1.5, 1.2, 1.5), &"stone")
		root.scale = Vector3.ONE * float(entry["s"])
		index += 1


## 骨头：吃剩下的。横七竖八地摊在窝口，狼牙就是从这儿捡的。
func _place_bones() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 80213
	# 骨头是相对站点中心贴地的：父节点已经贴过地，这里减掉它的高度。
	var base_y := _ground(_origin.x, _origin.y)
	for i in 9:
		var bone_mesh: CylinderMesh = CylinderMesh.new()
		var length := rng.randf_range(0.22, 0.62)
		bone_mesh.top_radius = rng.randf_range(0.025, 0.045)
		bone_mesh.bottom_radius = bone_mesh.top_radius * rng.randf_range(0.7, 1.2)
		bone_mesh.height = length
		bone_mesh.radial_segments = 5
		bone_mesh.rings = 1

		var instance := MeshInstance3D.new()
		instance.name = "Bone%d" % i
		instance.mesh = bone_mesh
		instance.material_override = _bone
		# 骨头贴着地面躺着：绕 X 轴转 90°，再随机一个偏航。
		instance.rotation = Vector3(PI * 0.5, rng.randf_range(0.0, TAU), 0.0)
		var spot := Vector2(rng.randf_range(-2.8, 2.8), rng.randf_range(0.4, 3.4))
		add_child(instance)
		var world := _origin + spot
		instance.position = Vector3(spot.x, _ground(world.x, world.y) - base_y + 0.06, spot.y)


## 一截死木与两根断桩：狼窝边上总是有这些。
func _place_deadwood() -> void:
	_add_prop("FallenLog", PropKit.make_prop(&"log"), Vector2(-3.4, 2.6), 21.0,
		Vector3(2.6, 0.6, 0.6), &"wood")
	_add_prop("SnagWest", PropKit.make_prop(&"snag"), Vector2(-5.4, -2.2), 8.0,
		Vector3(0.5, 3.0, 0.5), &"wood")
	_add_prop("SnagEast", PropKit.make_prop(&"snag"), Vector2(5.2, -2.6), -14.0,
		Vector3(0.45, 2.6, 0.45), &"wood")


# ------------------------------------------------------------------ 工具

## 摆一件道具：局部坐标 → 世界坐标，高度逐件查高度场。
func _add_prop(node_name: String, mesh: Mesh, local_position: Vector2, rotation_y: float,
		solid_size: Vector3 = Vector3.ZERO, surface: StringName = &"wood") -> Node3D:
	var root := Node3D.new()
	root.name = node_name
	root.rotation.y = deg_to_rad(rotation_y)
	add_child(root)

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

	var world := _origin + local_position
	# 局部 Y 写 0，再直接给**全局**高度：父节点本身已经贴过地。
	root.position = Vector3(local_position.x, 0.0, local_position.y)
	root.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)
	return root


func _ground(x: float, z: float) -> float:
	if _height_provider == null:
		return 0.0
	return float(_height_provider.height_at(x, z))
