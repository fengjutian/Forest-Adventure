class_name LampNicheBuilder
extends Node3D
## 北界灯龛的人造摆件：石龛、长明灯、以及「有人一直来添油」的痕迹。
##
## 与营地 / 守林站 / 岭上装置同一套做法：物件按局部坐标摆，
## 高度逐件查高度场——站点选在缓坡上时，石龛的底边才不会一半悬空。
##
## **为什么是石头龛而不是木屋**：雾林里已经有守林人的旧窝棚（木结构，
## 钉子还是亮的）。这处要在**材料与来历上都不同**——木头是「有人在用」，
## 石头是「很早就有人立在这儿」。灯是唯一还在动的东西。
##
## 这些是人造物，不参与程序化重新生成。

signal props_built()

var _height_provider: Variant = null
## 站点中心的世界坐标（XZ）。
var _origin: Vector2 = Vector2.ZERO
## 石头材质：石龛、台面共用一份。
var _stone: StandardMaterial3D = null


func build(height_provider: Variant, origin: Vector2) -> void:
	_height_provider = height_provider
	_origin = origin

	_stone = StandardMaterial3D.new()
	_stone.albedo_color = Color(0.36, 0.35, 0.32)
	_stone.roughness = 0.95
	_stone.metallic = 0.0

	_place_floor()
	_place_back_wall()
	_place_side_walls()
	_place_roof()
	_place_lantern()
	_place_kindling()

	props_built.emit()
	GameLog.info("北界灯龛布置完成", {"origin": origin})


# ------------------------------------------------------------------ 石龛

func _place_floor() -> void:
	_add_slab("Floor", Vector3(3.0, 0.20, 2.6), Vector2(0.0, 0.0), 0.06)


func _place_back_wall() -> void:
	_add_slab("BackWall", Vector3(3.0, 2.5, 0.40), Vector2(0.0, -1.3), 1.25)


func _place_side_walls() -> void:
	# 两道侧墙往里收一点，龛口因此比龛底宽——像个真的凹进去的洞。
	_add_slab("WestWall", Vector3(0.36, 2.3, 2.3), Vector2(-1.30, -0.15), 1.15)
	_add_slab("EastWall", Vector3(0.36, 2.3, 2.3), Vector2(1.30, -0.15), 1.15)


func _place_roof() -> void:
	# 顶板压在两道侧墙上，前檐略挑出去一点：雨打不进龛里。
	# 高度取 2.40：侧墙顶在 2.30，顶板底面 2.26——**压上去，不留缝**。
	# 留一条缝的话，从龛里往外看是一道天空，像一块浮在墙上的板。
	_add_slab("Roof", Vector3(3.3, 0.28, 2.9), Vector2(0.0, -0.25), 2.40)


## 一块石板：网格 + 碰撞（箭打得到 → 必须标命中面材质）。
##
## ``y_center`` 是这块板在站点局部里的中心高度；
## 每块板各自按自己那一点的地形贴地，坡地上不会整块倾斜。
func _add_slab(node_name: String, size: Vector3, local_position: Vector2, y_center: float) -> Node3D:
	var root := Node3D.new()
	root.name = node_name
	add_child(root)

	var mesh_instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	mesh_instance.mesh = box
	mesh_instance.material_override = _stone
	mesh_instance.position = Vector3(0.0, y_center, 0.0)
	root.add_child(mesh_instance)

	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	# 命中面的材质（docs/archery-and-realism.md §4 P0-2）：石龛是石头。
	body.set_meta("arrow_surface", &"stone")
	var shape := BoxShape3D.new()
	shape.size = size
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position = Vector3(0.0, y_center, 0.0)
	body.add_child(collision)
	root.add_child(body)

	var world := _origin + local_position
	root.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)
	return root


# ------------------------------------------------------------------ 灯

## 长明灯。**它是这处地方的全部意义**：
## 雾里能看见的一团暖光，以及门口那块写着「别把灯关掉」的木牌。
##
## 灯一直亮着——不管世界事件开没开。灯龛是**事实**，
## 「雾里的灯」那条事件只是把通往这里的路点亮。
func _place_lantern() -> void:
	var lantern := _add_prop("Lantern", PropKit.make_prop(&"lantern_post"),
		Vector2(0.0, -0.30), 6.0, Vector3(0.34, 2.3, 0.34))

	# 灯芯：**自己造一个小球，不用现成的 `lantern_glass`**。
	# 那块灯罩是嵌在灯头方盒里面的（两者同心、它更小），
	# 从外面看只剩一个黑方块——灯是亮的，但看不见亮。
	# 这里把灯泡挂在灯头**下沿**，从龛外就能看见那一点暖光。
	var bulb := MeshInstance3D.new()
	bulb.name = "LanternBulb"
	var bulb_mesh := SphereMesh.new()
	bulb_mesh.radius = 0.13
	bulb_mesh.height = 0.28
	bulb_mesh.radial_segments = 8
	bulb_mesh.rings = 4
	bulb.mesh = bulb_mesh
	bulb.material_override = PropKit.glow_material(Color(1.0, 0.72, 0.38), 3.2)
	bulb.position = Vector3(0.2, 2.02, 0.0)
	lantern.add_child(bulb)

	# 一盏真光源：雾里那团光的「扩散」得靠它。
	# 不抖动——长明灯该是稳的，抖的是营火。
	var light := OmniLight3D.new()
	light.name = "LanternLight"
	light.light_color = Color(1.0, 0.68, 0.34)
	light.light_energy = 2.0
	light.omni_range = 12.0
	light.omni_attenuation = 1.3
	light.shadow_enabled = false
	light.position = Vector3(0.2, 2.1, 0.0)
	lantern.add_child(light)


# ------------------------------------------------------------------ 有人来过

## 龛口边上码着的柴与一只油罐：有人一直回来添油。
## **这处地方不是遗迹，是还在用的**——摆两件日用的东西比写一句文案有用。
func _place_kindling() -> void:
	_add_prop("Kindling", PropKit.make_prop(&"woodpile"), Vector2(2.05, 0.85), 24.0,
		Vector3(1.6, 0.9, 0.8))
	_add_prop("OilCan", PropKit.make_prop(&"crate"), Vector2(-1.95, 0.55), -12.0,
		Vector3(1.0, 0.8, 0.9))
	# 屋外的两块大石头：远看是「树丛里有块白的」，走近才知道是个龛。
	_add_prop("BoulderWest", PropKit.make_prop(&"rock"), Vector2(-3.0, -0.6), 36.0,
		Vector3(1.6, 1.2, 1.6))
	_add_prop("BoulderEast", PropKit.make_prop(&"rock"), Vector2(2.9, -1.5), -22.0,
		Vector3(1.4, 1.1, 1.4))


# ------------------------------------------------------------------ 工具

func _add_prop(node_name: String, mesh: Mesh, local_position: Vector2, rotation_y: float,
		solid_size: Vector3 = Vector3.ZERO) -> Node3D:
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
		# 命中面的材质：龛口的柴与油罐是木头。
		body.set_meta("arrow_surface", &"wood")
		var shape := BoxShape3D.new()
		shape.size = solid_size
		var collision := CollisionShape3D.new()
		collision.shape = shape
		body.add_child(collision)
		root.add_child(body)

	var world := _origin + local_position
	# 局部 Y 写 0，再直接给**全局**高度：父节点本身已经贴过地，
	# 把世界高度当局部坐标写进去会再叠一次父节点的高度，物件整个浮在半空。
	root.position = Vector3(local_position.x, 0.0, local_position.y)
	root.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)
	return root


func _ground(x: float, z: float) -> float:
	if _height_provider == null:
		return 0.0
	return float(_height_provider.height_at(x, z))
