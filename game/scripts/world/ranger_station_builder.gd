class_name RangerStationBuilder
extends Node3D
## 废弃守林站的人工地标（docs/game-design.md §5.1「废弃守林站」）。
##
## 与营地 / 猎人营地同一套做法：物件按局部坐标摆，高度逐件查高度场，
## 这样即使站点选在缓坡上，桌椅和木屋也不会一半悬空。
##
## 这些是人造物，不参与程序化重新生成。

signal props_built()

var _height_provider: Variant = null
## 站点中心的世界坐标（XZ）。
var _origin: Vector2 = Vector2.ZERO


func build(height_provider: Variant, origin: Vector2) -> void:
	_height_provider = height_provider
	_origin = origin

	_place_foundation()
	_place_cabin()
	_place_lantern()
	_place_radio_table()
	_place_reflector_crate()
	_place_barrel()
	_place_woodpile()
	_place_herb_bush()
	_place_signpost()

	props_built.emit()
	GameLog.info("守林站布置完成", {"origin": origin})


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
		# 命中面的材质（docs/archery-and-realism.md §4 P0-2）：站点的东西都是木头。
		body.set_meta("arrow_surface", &"wood")
		var shape := BoxShape3D.new()
		shape.size = solid_size
		var collision := CollisionShape3D.new()
		collision.shape = shape
		body.add_child(collision)
		root.add_child(body)

	var world := _origin + local_position
	# 局部 Y 写 0，再直接给**全局**高度：父节点（站点）本身已经贴过地，
	# 把世界高度当局部坐标写进去会再叠一次父节点的高度，物件整个浮在半空。
	root.position = Vector3(local_position.x, 0.0, local_position.y)
	root.global_position = Vector3(world.x, _ground(world.x, world.y), world.y)
	return root


func _ground(x: float, z: float) -> float:
	if _height_provider == null:
		return 0.0
	return float(_height_provider.height_at(x, z))


## 地基：站点选在缓坡上，木屋 6 m 宽、坡向落差约半米。
## 垫一层下沉的石台，下坡一侧才不会悬空。
func _place_foundation() -> void:
	var foundation := MeshInstance3D.new()
	foundation.name = "Foundation"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(7.2, 1.4, 6.2)
	foundation.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.33, 0.31, 0.28)
	material.roughness = 0.95
	foundation.material_override = material
	foundation.position = Vector3(0.0, -0.65, 0.0)
	add_child(foundation)


func _place_cabin() -> void:
	var cabin := _add_prop("Cabin", PropKit.make_prop(&"cabin"), Vector2.ZERO, 20.0,
		Vector3(6.0, 3.4, 5.0))

	# 窗玻璃：自发光，远处看是「屋里还有灯」
	var windows := MeshInstance3D.new()
	windows.name = "Windows"
	windows.mesh = PropKit.make_prop(&"cabin_windows")
	windows.material_override = PropKit.glow_material(Color(1.0, 0.66, 0.32), 1.6)
	cabin.add_child(windows)

	# 屋里一盏冷光：守林站已经废弃，不该是营火那种暖色
	var interior := OmniLight3D.new()
	interior.name = "Interior"
	interior.light_color = Color(0.62, 0.78, 0.95)
	interior.light_energy = 0.6
	interior.omni_range = 5.0
	interior.position = Vector3(0.0, 2.0, 0.6)
	cabin.add_child(interior)


func _place_lantern() -> void:
	var post := _add_prop("LanternPost", PropKit.make_prop(&"lantern_post"),
		Vector2(3.6, 3.6), -18.0, Vector3(0.3, 2.4, 0.3))
	var glass := MeshInstance3D.new()
	glass.name = "LanternGlass"
	glass.mesh = PropKit.make_prop(&"lantern_glass")
	glass.material_override = PropKit.glow_material(Color(1.0, 0.72, 0.4), 2.0)
	post.add_child(glass)


## 无线电摆在木箱上当桌子。无线电本体是可交互节点，见场景里的 Interactables/Radio。
func _place_radio_table() -> void:
	_add_prop("RadioCrate", PropKit.make_prop(&"crate"), Vector2(2.6, 1.4), 8.0,
		Vector3(1.2, 0.9, 1.0))


## 反射板：守林员从岭上的基座上拆下来，带回了站里。
##
## 板子放在工作箱上——它是这一章的钥匙：
## 岭上基座的卡座是空的，把这块板子装回去，装置才会重新对北面的雾。
func _place_reflector_crate() -> void:
	var crate := _add_prop("ReflectorCrate", PropKit.make_prop(&"crate"),
		Vector2(-4.2, -1.0), 24.0, Vector3(1.2, 0.9, 1.0))
	PickupInteractable.attach_to(crate, &"station_reflector", &"reflector_plate", 1,
		"取下反射板", Vector3(1.0, 1.1, 0.9))


func _place_barrel() -> void:
	_add_prop("Barrel", PropKit.make_prop(&"barrel"), Vector2(-3.4, 2.4), 24.0,
		Vector3(0.7, 0.9, 0.7))


func _place_woodpile() -> void:
	var pile := _add_prop("Woodpile", PropKit.make_prop(&"woodpile"), Vector2(-3.8, -1.8), -12.0,
		Vector3(1.6, 0.9, 0.7))
	# 守林站也有木材：跑一趟远路能多凑几份绳索
	PickupInteractable.attach_to(pile, &"station_woodpile", &"wood", 3,
		"拆下几块干木", Vector3(1.5, 1.1, 0.9))


## 站点旁的灌木丛：草药的采集点。
##
## 守林员把站点的药草种在木屋边上，长得比野生的还密。
func _place_herb_bush() -> void:
	var bush := _add_prop("HerbBush", PropKit.make_shrub(Color(0.24, 0.34, 0.18)),
		Vector2(3.2, -2.6), 16.0, Vector3(1.1, 0.9, 1.1))
	PickupInteractable.attach_to(bush, &"station_herb_bush", &"herb", 3,
		"采一把草药", Vector3(1.2, 1.1, 1.2))


func _place_signpost() -> void:
	_add_prop("Signpost", PropKit.make_prop(&"signpost"), Vector2(1.6, 6.2), 8.0,
		Vector3(0.22, 1.9, 0.22))
