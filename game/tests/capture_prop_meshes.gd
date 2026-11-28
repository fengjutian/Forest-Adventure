extends SceneTree
## 导出 PropKit 程序化道具的真实网格数据，作为管线侧的**保真度基准**。
##
## 用法：
##
## ~~~
## godot --headless --path game --script res://tests/capture_prop_meshes.gd
## ~~~
##
## 产出 `game/tests/fixtures/prop_reference.json`：
## - `primitives`：五种 Godot 图元（box / cylinder / cone / sphere / prism）的顶点与索引；
## - `props`：16 个道具键各自合并后的网格数据（顶点、索引、包围盒、三角面数）。
##
## **为什么要有这个文件**：M3-3 的道具部分要求管线产物与 `PropKit`
## 的程序化网格**几何一致**——营地的木屋是手工调过的，
## 管线一接管就走形等于把画面改坏。
## 「一致」不能靠肉眼，要靠数据：Python 侧（`tests/test_prop_parity.py`）
## 拿管线导出的 GLB 与这份基准逐顶点比。
##
## 这个文件是**基准**，不是夹具：它记录的是「现在的画面长什么样」。

const OUTPUT_PATH := "res://tests/fixtures/prop_reference.json"

## §4.1 的 16 个道具键（`make_prop` 的注册表）。
const PROP_KEYS: Array[String] = [
	"crate", "radio", "campfire_stones", "campfire_logs", "generator", "signpost",
	"woodpile", "tent", "lantern_post", "barrel", "grass_tuft", "cabin",
	"cabin_windows", "supply_shed", "target", "lantern_glass",
]

## 图元基准：Blender 侧的建模器要复刻这五种图元的顶点布局。
## 参数取道具里实际用到的那些。
const PRIMITIVE_CASES: Dictionary = {
	"box": {"size": Vector3(1.0, 2.0, 3.0)},
	"cylinder_10": {"radius": 0.34, "height": 0.88, "segments": 10},
	"cylinder_6": {"radius": 0.07, "height": 1.5, "segments": 6},
	"cone_6": {"radius": 0.26, "height": 0.2, "segments": 6},
	"sphere_6": {"radius": 0.22, "segments": 6},
	"sphere_8": {"radius": 0.5, "segments": 8},
	"prism": {"size": Vector3(2.4, 1.55, 2.2)},
}


func _initialize() -> void:
	var document := {
		"generator": "PropKit.make_prop() 的网格快照",
		"primitives": {},
		"props": {},
	}

	for case_name in PRIMITIVE_CASES:
		var prim := _make_primitive(case_name, PRIMITIVE_CASES[case_name])
		if prim == null:
			push_error("图元 '%s' 造不出来" % case_name)
			quit(1)
			return
		(document["primitives"] as Dictionary)[case_name] = _mesh_data(prim)

	for key in PROP_KEYS:
		var mesh := PropKit.make_prop(StringName(key))
		if mesh == null:
			push_error("道具键 '%s' 取不到网格" % key)
			quit(1)
			return
		(document["props"] as Dictionary)[key] = _mesh_data(mesh)

	var text := JSON.stringify(document, "  ", false)
	var file := FileAccess.open(OUTPUT_PATH, FileAccess.WRITE)
	if file == null:
		push_error("写不出 %s" % OUTPUT_PATH)
		quit(2)
		return
	file.store_string(text + "\n")
	file.close()
	print("已写出 %s（%d 个图元 / %d 个道具）" % [
		OUTPUT_PATH, PRIMITIVE_CASES.size(), PROP_KEYS.size(),
	])
	quit(0)


## 把一张网格拆成顶点、索引、包围盒与三角面数。
static func _mesh_data(mesh: Mesh) -> Dictionary:
	var arrays := mesh.surface_get_arrays(0)
	var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
	var indices: Variant = arrays[Mesh.ARRAY_INDEX]
	var normals: Variant = arrays[Mesh.ARRAY_NORMAL]

	var vertex_list: Array = []
	if vertices is PackedVector3Array:
		for v in vertices as PackedVector3Array:
			vertex_list.append([
				snappedf(v.x, 0.000001), snappedf(v.y, 0.000001), snappedf(v.z, 0.000001),
			])

	var index_list: Array = []
	if indices is PackedInt32Array:
		index_list = Array(indices as PackedInt32Array)

	# 法线只取前几条：够判断「平滑」还是「平面」了
	var normal_list: Array = []
	if normals is PackedVector3Array:
		var all_normals := normals as PackedVector3Array
		for i in mini(8, all_normals.size()):
			var n := all_normals[i]
			normal_list.append([
				snappedf(n.x, 0.000001), snappedf(n.y, 0.000001), snappedf(n.z, 0.000001),
			])

	var aabb := mesh.get_aabb()
	return {
		"verts": vertex_list,
		"indices": index_list,
		"normals_head": normal_list,
		"has_normals": normals is PackedVector3Array and (normals as PackedVector3Array).size() > 0,
		"triangles": vertex_list.size() / 3 if index_list.is_empty() else index_list.size() / 3,
		"aabb_min": [
			snappedf(aabb.position.x, 0.000001),
			snappedf(aabb.position.y, 0.000001),
			snappedf(aabb.position.z, 0.000001),
		],
		"aabb_max": [
			snappedf(aabb.position.x + aabb.size.x, 0.000001),
			snappedf(aabb.position.y + aabb.size.y, 0.000001),
			snappedf(aabb.position.z + aabb.size.z, 0.000001),
		],
	}


## 造一个 Godot 图元（参数见 PRIMITIVE_CASES）。
static func _make_primitive(case_name: String, case: Dictionary) -> Mesh:
	var prim := PrimitiveMesh.new()
	match case_name:
		"box":
			var box := BoxMesh.new()
			box.size = case["size"]
			prim = box
		"prism":
			var prism := PrismMesh.new()
			prism.size = case["size"]
			prim = prism
		_:
			if String(case_name).begins_with("cylinder"):
				var cyl := CylinderMesh.new()
				cyl.top_radius = case["radius"]
				cyl.bottom_radius = case["radius"]
				cyl.height = case["height"]
				cyl.radial_segments = case["segments"]
				cyl.rings = 1
				prim = cyl
			elif String(case_name).begins_with("cone"):
				var cone := CylinderMesh.new()
				cone.top_radius = 0.0
				cone.bottom_radius = case["radius"]
				cone.height = case["height"]
				cone.radial_segments = case["segments"]
				cone.rings = 1
				prim = cone
			elif String(case_name).begins_with("sphere"):
				var sphere := SphereMesh.new()
				sphere.radius = case["radius"]
				sphere.height = case["radius"] * 2.0
				sphere.radial_segments = case["segments"]
				sphere.rings = maxi(4, int(case["segments"]) / 2)
				prim = sphere
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, prim.get_mesh_arrays())
	return mesh
