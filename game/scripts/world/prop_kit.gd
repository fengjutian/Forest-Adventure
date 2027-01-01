class_name PropKit
extends RefCounted
## 程序化网格与材质工具库。
##
## 灰盒阶段的视觉资产全部用基础几何体 + 顶点色拼装：
## 合并后的网格共用一张「顶点色即反照率」的材质，避免材质数量膨胀。
##
## 正式美术资产到位后，替换本文件中的构造函数即可，调用方无需改动。

# ------------------------------------------------------------------ 材质

## 顶点色即反照率的通用材质。
static func painted_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.88
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	return mat


## 全场共用的顶点色材质。
##
## 材质参数完全一致，没必要每个物件建一份：
## 共用一份能让渲染器按材质归并状态，也省掉每个物件的材质对象。
static var _shared_painted: StandardMaterial3D = null

static func shared_painted_material() -> StandardMaterial3D:
	if _shared_painted == null:
		_shared_painted = painted_material()
	return _shared_painted


## 视图模型专用材质：第一人称手里的东西单独一份。
##
## 全场共用的 painted_material() 把高光整个关掉了（SPECULAR_DISABLED），
## 那是为了让几百个道具互不反射、渲染也便宜；
## 但对手里这把弓来说，没有高光就没有「上了油的木头」和「金属镞」——
## 弓臂、箭镞、弓弦全渲染成平涂色块，读起来像贴在屏幕上的纸。
##
## 这里只把高光放回来一点点：粗糙度 0.88 → 0.74，镜面强度压到 0.35。
## 再多就变塑料，再少看不出差别。
static func view_model_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.74
	mat.metallic = 0.0
	mat.metallic_specular = 0.35
	return mat


## 视图模型共用一份材质（同 shared_painted_material 的理由）。
static var _shared_view_model: StandardMaterial3D = null

static func shared_view_model_material() -> StandardMaterial3D:
	if _shared_view_model == null:
		_shared_view_model = view_model_material()
	return _shared_view_model


## 全场共用的箭矢网格。
##
## 箭每射一支就是一个新节点；每支都重新拼一遍网格，实测在带渲染后端时
## 单支要 **1.38 ms**（无头 0.05 ms——差的是 GPU 网格资源的创建）。
## 40 支插住的箭就是 88 ms 的主线程卡顿。
## 网格一旦建好就不再变，缓存一份给所有箭用即可。
static var _shared_arrow_mesh: ArrayMesh = null

static func shared_arrow_mesh() -> ArrayMesh:
	if _shared_arrow_mesh == null:
		_shared_arrow_mesh = make_arrow()
	return _shared_arrow_mesh


## 自发光材质，用于窗内暖光、发电机指示灯、营火。
static func glow_material(color: Color, energy: float = 2.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = energy
	mat.roughness = 0.35
	return mat


## 水面材质：半透明 + 高光。
static func water_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.16, 0.34, 0.42, 0.78)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.roughness = 0.08
	mat.metallic = 0.35
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


## 随风摆动的材质：顶点色即反照率，树越高摆得越多。
##
## 每棵树用世界坐标错开相位，整片林子不会齐刷刷一起晃。
## 只给树木用；MultiMesh 的 INSTANCE_TRANSFORM 提供每棵树的个体变换。
static func swaying_material() -> ShaderMaterial:
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_back, diffuse_burley;

uniform float sway_amount : hint_range(0.0, 0.3) = 0.055;
uniform float sway_speed : hint_range(0.0, 4.0) = 1.15;
uniform float sway_height = 9.0;
uniform float sway_falloff : hint_range(1.0, 4.0) = 2.2;
// 相机到角色这条线段附近的树要淡出（真正的遮挡判定，不是「离相机近」）
uniform vec3 player_pos = vec3(0.0, 1.4, 0.0);
uniform float occlude_radius : hint_range(0.2, 2.0) = 0.6;
// 指向太阳的世界方向。世界每帧推一次进来：太阳会走，时辰会锁，
// 写死在材质里的方向只对某一种光线成立。
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
// 太阳有多强（夜里趋 0）。冷暖分离的强度跟着它走：
// 夜里只剩环境光，硬套冷暖只会把树染成一块假塑料。
uniform float sun_strength : hint_range(0.0, 1.0) = 1.0;

// 每棵树的个体色调。走实例自定义数据：自定义着色器里
// **只有 vertex 阶段读得到 INSTANCE_CUSTOM**，所以色调在这里取出来，
// fragment 再乘进反照率。
varying vec3 instance_tint;

void vertex() {
	float h = clamp(VERTEX.y / sway_height, 0.0, 1.0);
	float weight = pow(h, sway_falloff);
	// 每棵树的相位：散落时写进实例自定义数据，保证整片林子不会齐刷刷一起晃
	float phase = INSTANCE_CUSTOM.r * 6.2831853;
	if (phase == 0.0) {
		vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
		phase = world_pos.x * 0.31 + world_pos.z * 0.27;
	}
	float t = TIME * sway_speed + phase;
	VERTEX.x += sin(t) * sway_amount * weight;
	VERTEX.z += cos(t * 0.83) * sway_amount * 0.7 * weight;

	// 实例自定义数据：红通道是风摆相位，gba 是这棵树的个体色调。
	instance_tint = vec3(INSTANCE_CUSTOM.g, INSTANCE_CUSTOM.b, INSTANCE_CUSTOM.a);
}

void fragment() {
	// --- 树与地的明度分离 ---
	//
	// 引擎的光照已经给暖（太阳）与冷（天空环境光），
	// 但树冠整体仍和地面一个明度，**树浮在地面上、读不出前后层次**。
	// 这里按面法线与太阳的夹角再拉一次冷暖：受光面提亮偏黄、背光面压暗偏冷。
	// 拉的是色温差，不是亮度——亮度差由实例色调（树种）与地面的反照率负责。
	vec3 world_normal = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	float lit = smoothstep(-0.2, 0.8, dot(world_normal, sun_dir));
	vec3 warm = vec3(1.15, 1.06, 0.84);
	vec3 cool = vec3(0.76, 0.86, 1.0);
	vec3 shade = mix(cool, warm, lit);

	ALBEDO = COLOR.rgb * instance_tint * mix(vec3(1.0), shade, sun_strength);
	ROUGHNESS = 0.88;
	SPECULAR = 0.0;

	// 1) 贴脸淡出：树干本身有相机碰撞层，弹簧臂不会钻进去，
	//    这一层兜住擦着镜头边缘过去的树。
	float near_fade = smoothstep(0.6, 1.6, length(VERTEX));

	// 2) 遮挡淡出：视图空间里的 VERTEX 换算回世界坐标，判断它是否落在
	//    「相机 → 角色」这条胶囊内。落在里面的树真的挡住了角色，才淡出。
	//    只按「离相机近」判断会把角色前方 3 m 的正常景物也吃掉。
	vec3 world_pos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 seg = player_pos - CAMERA_POSITION_WORLD;
	float seg_len2 = max(dot(seg, seg), 0.0001);
	float t = clamp(dot(world_pos - CAMERA_POSITION_WORLD, seg) / seg_len2, 0.0, 1.0);
	float line_dist = distance(world_pos, CAMERA_POSITION_WORLD + seg * t);
	float occlusion = 1.0 - smoothstep(occlude_radius * 0.5, occlude_radius, line_dist);
	// 角色身后（t≈1 之后）不淡：那里不挡视线
	float behind = smoothstep(0.92, 1.0, t);

	ALPHA = clamp(min(near_fade, 1.0 - 0.92 * occlusion * (1.0 - behind)), 0.0, 1.0);
	ALPHA_SCISSOR_THRESHOLD = 0.05;
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	return mat


# ------------------------------------------------------------------ 网格工具

## 把若干 (网格, 变换, 颜色) 合并成一张带顶点色的网格。
##
## 直接搬运 surface 数组而不是用 SurfaceTool.append_from——后者的通道格式
## 必须与来源网格完全一致，基础图元之间很容易对不上。
static func merge(parts: Array) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, _merge_arrays(parts, false))
	return mesh


## 材质分层合并：按材质类别分组，每个类别一个 surface。
##
## 为什么分组：低多边形角色只有一张材质时，布料、皮革、皮肤只能靠颜色区分，
## 高光与粗糙度全是同一个值，看起来像一整块塑料。分组后每种材质有自己的
## roughness / specular，顶点色仍然负责 albedo。
##
## 返回的网格带 meta ``surface_kinds``（与 surface 下标一一对应），
## 运行时据此给每个 surface 配材质。
static func merge_surfaces(groups: Dictionary) -> ArrayMesh:
	var kinds: Array = []
	var mesh := ArrayMesh.new()

	for kind in groups:
		var parts: Array = groups[kind]
		if parts.is_empty():
			continue
		mesh.add_surface_from_arrays(
			Mesh.PRIMITIVE_TRIANGLES, _merge_arrays(parts, true)
		)
		kinds.append(StringName(kind))

	mesh.set_meta("surface_kinds", kinds)
	return mesh


## 合并成一份 surface 数组。
##
## ``bake_ao`` 为真时按顶点高度压暗：脚踝附近乘 0.72，胸口以上乘 1.0。
## 这是「假 AO」——没有贴图、没有光照烘焙，但低多边形角色不压暗的话，
## 靴子和腿会像两根发亮的塑料柱。
static func _merge_arrays(parts: Array, bake_ao: bool = false) -> Array:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()

	for part in parts:
		var source: Mesh = part[0]
		var xform: Transform3D = part[1]
		var color: Color = part[2]
		var normal_basis := xform.basis.inverse().transposed()

		for surface_index in source.get_surface_count():
			var arrays: Array = source.surface_get_arrays(surface_index)
			var source_vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var source_normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var source_uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
			var source_indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var offset := vertices.size()

			for i in source_vertices.size():
				vertices.append(xform * source_vertices[i])
				if i < source_normals.size():
					normals.append((normal_basis * source_normals[i]).normalized())
				else:
					normals.append(Vector3.UP)
				if i < source_uvs.size():
					uvs.append(source_uvs[i])
				else:
					uvs.append(Vector2.ZERO)
				colors.append(color)

			if source_indices.size() > 0:
				for index in source_indices:
					indices.append(index + offset)
			else:
				for i in source_vertices.size():
					indices.append(i + offset)

	if bake_ao:
		for i in colors.size():
			var ao := lerpf(0.72, 1.0, clampf(vertices[i].y / 1.75, 0.0, 1.0))
			colors[i] = Color(colors[i].r * ao, colors[i].g * ao, colors[i].b * ao, colors[i].a)

	var result := []
	result.resize(Mesh.ARRAY_MAX)
	result[Mesh.ARRAY_VERTEX] = vertices
	result[Mesh.ARRAY_NORMAL] = normals
	result[Mesh.ARRAY_TEX_UV] = uvs
	result[Mesh.ARRAY_COLOR] = colors
	result[Mesh.ARRAY_INDEX] = indices
	return result


static func _box(size: Vector3, xform: Transform3D, color: Color) -> Array:
	var mesh := BoxMesh.new()
	mesh.size = size
	return [mesh, xform, color]


static func _cylinder(radius: float, height: float, xform: Transform3D, color: Color, segments: int = 10) -> Array:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = segments
	mesh.rings = 1
	return [mesh, xform, color]


static func _cone(radius: float, height: float, xform: Transform3D, color: Color, segments: int = 9) -> Array:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.0
	mesh.bottom_radius = radius
	mesh.height = height
	mesh.radial_segments = segments
	mesh.rings = 1
	return [mesh, xform, color]


static func _sphere(radius: float, xform: Transform3D, color: Color, segments: int = 8) -> Array:
	var mesh := SphereMesh.new()
	mesh.radius = radius
	mesh.height = radius * 2.0
	mesh.radial_segments = segments
	mesh.rings = int(max(4, segments / 2))
	return [mesh, xform, color]


static func _prism(size: Vector3, xform: Transform3D, color: Color) -> Array:
	var mesh := PrismMesh.new()
	mesh.size = size
	return [mesh, xform, color]


static func _xform(pos: Vector3, rot_deg: Vector3 = Vector3.ZERO, scale: Vector3 = Vector3.ONE) -> Transform3D:
	var basis := Basis.from_euler(Vector3(
		deg_to_rad(rot_deg.x), deg_to_rad(rot_deg.y), deg_to_rad(rot_deg.z)
	))
	return Transform3D(basis.scaled(scale), pos)


# ------------------------------------------------------------------ 植被

## 松树：带随机形态的针叶树。
##
## 层数、每层半径/高度、层间偏移都随 seed 变化，配合多个变体网格，
## 森林里每棵树的轮廓都不一样，不会变成一排复制品。
static func make_pine_tree(trunk_color: Color, foliage_color: Color, seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 20261117

	var parts: Array = []

	# 树干：下粗上细
	var trunk_height := rng.randf_range(6.2, 7.4)
	var trunk_bottom := rng.randf_range(0.3, 0.42)
	var trunk := CylinderMesh.new()
	trunk.top_radius = trunk_bottom * 0.45
	trunk.bottom_radius = trunk_bottom
	trunk.height = trunk_height
	trunk.radial_segments = 7
	trunk.rings = 1
	parts.append([trunk, _xform(Vector3(0, trunk_height * 0.5, 0)), trunk_color])

	# 针叶冠：4~6 层，越往上越窄越小，彼此交叠
	var layers := rng.randi_range(4, 6)
	var base_y := trunk_height * 0.36
	var base_radius := rng.randf_range(1.9, 2.4)
	var layer_height := rng.randf_range(2.0, 2.5)
	# 层间距要小于层高，否则每层底盘会露出来，像叠盘子
	var step := layer_height * 0.44

	for i in layers:
		var t := float(i) / float(layers)
		var radius := lerpf(base_radius, 0.42, pow(t, 0.85))
		var height := lerpf(layer_height, 1.6, t)
		var y := base_y + float(i) * step
		# 每层轻微错位，轮廓不再是一圈圈同心圆锥；上层收拢避免尖头脱节
		var spread := 0.18 * (1.0 - t)
		var offset := Vector3(rng.randf_range(-spread, spread), 0.0, rng.randf_range(-spread, spread))
		# 树冠下部偏暗、顶部偏亮
		var tint := foliage_color.lightened(0.05 * float(i))
		parts.append(_cone(radius, height, _xform(offset + Vector3(0, y, 0)), tint, 8))

	# 收尖
	parts.append(_cone(0.34, 1.3,
		_xform(Vector3(0, base_y + float(layers) * step, 0)), foliage_color.lightened(0.16), 6))

	# 枯枝：下段伸出两根
	for i in 2:
		var angle := rng.randf_range(0.0, TAU)
		var y := rng.randf_range(trunk_height * 0.42, trunk_height * 0.66)
		var length := rng.randf_range(0.9, 1.6)
		var dir := Vector3(cos(angle), -0.3, sin(angle)).normalized()
		var rot := Vector3(rad_to_deg(dir.y), rad_to_deg(atan2(dir.z, dir.x)), 0.0)
		parts.append(_cylinder(0.05, length,
			_xform(dir * length * 0.5 + Vector3(0, y, 0), rot), trunk_color.darkened(0.12), 5))

	return merge(parts)


## 白桦：浅色树干 + 几团圆润树冠。与松林混交能拉开树种层次。
static func make_birch_tree(bark_color: Color, leaf_color: Color, seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 777

	var parts: Array = []
	var trunk_height := rng.randf_range(5.0, 6.2)

	# 树干
	parts.append(_cylinder(0.19, trunk_height, _xform(Vector3(0, trunk_height * 0.5, 0)), bark_color, 6))

	# 树皮斑纹
	for i in 3:
		var y := trunk_height * (0.22 + 0.24 * float(i))
		parts.append(_box(Vector3(0.4, 0.1, 0.4),
			_xform(Vector3(0, y, 0), Vector3(0, rng.randf_range(0.0, 180.0), 0)), bark_color.darkened(0.3)))

	# 树冠：几团压扁的球
	var crown_y := trunk_height * 0.84
	parts.append(_sphere(1.45, _xform(Vector3(0, crown_y, 0), Vector3.ZERO, Vector3(1.0, 0.8, 1.0)), leaf_color, 7))
	parts.append(_sphere(1.0, _xform(Vector3(0.78, crown_y - 0.38, 0.26), Vector3.ZERO, Vector3(1.0, 0.74, 1.0)),
		leaf_color.lightened(0.07), 7))
	parts.append(_sphere(0.9, _xform(Vector3(-0.72, crown_y - 0.22, -0.32), Vector3.ZERO, Vector3(1.0, 0.74, 1.0)),
		leaf_color.darkened(0.06), 7))
	parts.append(_sphere(0.8, _xform(Vector3(0.1, crown_y + 0.52, -0.4), Vector3.ZERO, Vector3(1.0, 0.8, 1.0)),
		leaf_color.lightened(0.03), 6))

	return merge(parts)


## 枯立木：只剩树干和光秃的枝条，森林里的死亡气息。
static func make_dead_tree(trunk_color: Color, seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 4242

	var parts: Array = []
	var trunk_height := rng.randf_range(5.4, 7.2)
	var trunk_bottom := rng.randf_range(0.26, 0.38)
	var trunk := CylinderMesh.new()
	trunk.top_radius = trunk_bottom * 0.4
	trunk.bottom_radius = trunk_bottom
	trunk.height = trunk_height
	trunk.radial_segments = 6
	trunk.rings = 1
	parts.append([trunk, _xform(Vector3(0, trunk_height * 0.5, 0)), trunk_color])

	# 向上伸的枯枝
	var branches := rng.randi_range(3, 5)
	for i in branches:
		var angle := TAU * float(i) / float(branches) + rng.randf_range(-0.5, 0.5)
		var y := trunk_height * rng.randf_range(0.5, 0.92)
		var length := rng.randf_range(1.1, 2.1)
		var dir := Vector3(cos(angle), rng.randf_range(0.35, 0.8), sin(angle)).normalized()
		var rot := Vector3(rad_to_deg(dir.y), rad_to_deg(atan2(dir.z, dir.x)), 0.0)
		parts.append(_cylinder(0.06, length,
			_xform(dir * length * 0.5 + Vector3(0, y, 0), rot), trunk_color.lightened(0.08), 5))

	return merge(parts)


## 树桩：被砍断留下的断面与根部。
static func make_stump(seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 3131

	var bark := Color(0.31, 0.23, 0.16)
	var parts: Array = []
	var radius := rng.randf_range(0.34, 0.48)
	var height := rng.randf_range(0.4, 0.68)

	parts.append(_cylinder(radius, height, _xform(Vector3(0, height * 0.5, 0)), bark, 8))
	# 浅色断面
	parts.append(_cylinder(radius * 0.92, 0.06, _xform(Vector3(0, height - 0.01, 0)), Color(0.55, 0.45, 0.32), 8))
	# 根部隆起
	for i in 3:
		var angle := TAU * float(i) / 3.0 + rng.randf_range(-0.4, 0.4)
		parts.append(_cone(radius * 0.45, radius * 0.9,
			_xform(Vector3(cos(angle) * radius * 0.8, 0.05, sin(angle) * radius * 0.8),
				Vector3(0, 0, 0)), bark.darkened(0.08), 5))

	return merge(parts)


## 一捆箭：掉落物外观。
static func make_arrow_bundle() -> ArrayMesh:
	var shaft := Color(0.45, 0.35, 0.22)
	var feather := Color(0.72, 0.68, 0.6)
	var parts: Array = []
	for i in 4:
		var offset := Vector3((float(i) - 1.5) * 0.05, 0.02, (float(i % 2) - 0.5) * 0.07)
		parts.append(_cylinder(0.011, 0.6, _xform(offset + Vector3(0, 0.02, 0), Vector3(90, 0, 0)), shaft, 5))
		parts.append(_box(Vector3(0.01, 0.1, 0.045), _xform(offset + Vector3(0, 0.06, 0.27)), feather))
	return merge(parts)


## 猎弓：握把 + 上下弓臂 + 弓弦 + 搭在弦上的箭。
##
## 地上的弓道具：一把弓 + 一根弦 + 一支箭。
##
## 弦的长度跟着弓梢走：上下弓臂不等长（上短下长），
## 所以弦心不在弓臂中点上，弦要往短的那边偏一点。
static func make_bow() -> ArrayMesh:
	var parts: Array = _bow_frame_parts()
	var tip_up := bow_limb_tip_upper()
	var tip_low := bow_limb_tip_lower()
	var string_len := tip_up.y - tip_low.y
	var string_mid := (tip_up.y + tip_low.y) * 0.5
	parts.append(_box(
		Vector3(0.009, string_len, 0.009),
		_xform(Vector3(0.0, string_mid, 0.010)),
		Color(0.8, 0.78, 0.72)
	))
	parts.append_array(_bow_arrow_parts())
	return merge(parts)


## 弓臂弧线（弓把 → 弓梢），画在弓的本地 **YZ 平面**上。
##
## 这套坐标是整个弓的基准，四样东西必须共用：
##   - 弓臂弧线在这里（YZ 平面，z 是沿射击轴的深度，y 是高度）
##   - 弓弦的两个端点也在这个平面上（见 bow.gd 的弓梢位置）
##   - 箭沿本地 -Z 射出，也就是**躺在弓臂平面里**
##
## 为什么必须是 YZ 平面而不是原来的 XY：
## 真弓的弓臂是朝目标方向弯的，所以「弓臂弧线 + 弓弦 + 箭轴」三者共面。
## 之前弓臂弧线画在 XY 平面、箭却沿 Z 射出，
## 结果箭变成一根从弓侧面横穿出来的棍子——那不是弓，是矛。
##
## 坐标含义：Vector2(z, y)
##   z = 沿射击轴的深度（负值 = 更靠近目标），y = 高度
##
## 形状是按真弓的侧影调的：弓臂从弓把出发朝**目标方向**鼓出去，
## 到顶端再往回勾一小段（反曲），弓梢正好落回弓弦那条线上。
## 反曲那一段不能勾太狠——勾太长在屏幕上就是一个突兀的钩子，
## 整把弓会读成一把折尺；0.05 m 的回勾刚好是个「反曲」的暗示。
const BOW_LIMB_SHAPE: Array[Vector2] = [
	Vector2(0.160, 0.072),
	Vector2(0.124, 0.136),
	Vector2(0.068, 0.194),
	Vector2(0.004, 0.242),
	Vector2(-0.048, 0.278),
	Vector2(0.010, 0.298),
]

## 上弓臂比下弓臂短 12%。
##
## 真弓的上下弓臂**不等长**（上短下长），对称的弓臂在屏幕上
## 就是一张「弓」形的贴图，看不出是件能拿的东西。
## 顺带把弦心从弓臂的中点挪开：拉出来的 V 形弦因此不对称，
## 那才是真弦的样子——完全对称的弦读起来像用尺子画的。
const BOW_UPPER_LIMB_SCALE := 0.88

## 弓臂的肩：弓臂绕着它转 = 弓臂被拉弯（docs/archery-and-realism.md §P2-2）。
##
## 网格外原点就放在肩的位置，旋转轴心才和几何对得上；
## 放在世界原点的话转起来整条弓臂会绕着弓把甩出去。
const BOW_SHOULDER_UPPER := Vector3(0.0, 0.068, 0.158)
const BOW_SHOULDER_LOWER := Vector3(0.0, -0.068, 0.158)


## 上弓梢在弓本地坐标里的位置。弓弦的上端接在这里。
static func bow_limb_tip_upper() -> Vector3:
	var scaled := _scale_limb_shape(BOW_LIMB_SHAPE, BOW_UPPER_LIMB_SCALE, BOW_SHOULDER_UPPER.y)
	var tip: Vector2 = scaled.back()
	return Vector3(0.0, tip.y, tip.x)


## 下弓梢在弓本地坐标里的位置。弓弦的下端接在这里。
static func bow_limb_tip_lower() -> Vector3:
	var scaled := _scale_limb_shape(_mirror_shape(BOW_LIMB_SHAPE), 1.0, BOW_SHOULDER_LOWER.y)
	var tip: Vector2 = scaled.back()
	return Vector3(0.0, tip.y, tip.x)


## 第一人称弓：弓身（弓把 + 上下弓臂），不含弓弦和箭。
##
## 合成成一张网格的旧版本还在（给地上的弓道具用）；
## 第一人称视图模型要用拆开的三件，见下面。
static func make_bow_frame() -> ArrayMesh:
	return merge(_bow_frame_parts())


## 弓把（含皮缠、箭台）。
##
## 单独成件是因为弓臂要能绕肩转：弓臂和弓把必须分开，
## 否则「弓臂受力弯曲」只能靠整把弓一起歪，
## 读起来是弓被旋转，不是弓臂被拉弯。
static func make_bow_grip() -> ArrayMesh:
	return merge(_bow_grip_parts())


## 上弓臂。网格外原点在**上肩**，转它就是上弓臂被拉弯。
static func make_bow_limb_upper() -> ArrayMesh:
	return merge(_bow_limb_parts(
		BOW_LIMB_SHAPE, BOW_UPPER_LIMB_SCALE, BOW_SHOULDER_UPPER
	))


## 下弓臂。网格外原点在**下肩**。
static func make_bow_limb_lower() -> ArrayMesh:
	return merge(_bow_limb_parts(
		_mirror_shape(BOW_LIMB_SHAPE), 1.0, BOW_SHOULDER_LOWER
	))


## 把弓臂折线绕肩的高度缩短。
##
## 只缩 y（高度），z（沿射击轴的深度）不动：
## 缩 z 会把弓梢从弦线（z = 0.010）上挪走，弓弦就接不上弓梢了。
static func _scale_limb_shape(shape: Array[Vector2], scale: float, pivot_y: float) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for p in shape:
		out.append(Vector2(p.x, pivot_y + (p.y - pivot_y) * scale))
	return out


## 下弓臂 = 上弓臂折线关于 y = 0 的镜像。
static func _mirror_shape(shape: Array[Vector2]) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for p in shape:
		out.append(Vector2(p.x, -p.y))
	return out


## 弓弦：一段沿 +Y 的细方柱，运行时按「弓梢 → 弦心」摆位。
##
## 上下两段各自摆位，拉弦时折成 V 形，静止时接成一条直线。
static func make_bow_string() -> ArrayMesh:
	# 弦要暗：视图模型自带主光 + 轮廓光，
	# 之前 0.38 的亮度在屏幕上是一条刺眼的白色电线，
	# 比弓本身还抢眼。压到 0.11 才像一根浸过油的弦。
	return make_limb_mesh(Color(0.11, 0.10, 0.075))


## 搭在弦上的箭：箭尾在原点，沿 -Z 伸出。
##
## 单独成件，箭尾始终贴在弦上，箭尖指向视线前方。
static func make_bow_nocked_arrow() -> ArrayMesh:
	return merge(_bow_arrow_parts())


## 弓身三件（弓把 + 上下弓臂）合成一张网格：给地上的弓道具用。
static func _bow_frame_parts() -> Array:
	var parts: Array = []
	parts.append_array(_bow_grip_parts())
	parts.append_array(_bow_limb_parts(
		BOW_LIMB_SHAPE, BOW_UPPER_LIMB_SCALE, BOW_SHOULDER_UPPER
	))
	parts.append_array(_bow_limb_parts(
		_mirror_shape(BOW_LIMB_SHAPE), 1.0, BOW_SHOULDER_LOWER
	))
	return parts


## 弓把（含皮缠、箭台）的几何。
static func _bow_grip_parts() -> Array:
	# 配色跟着场景走：森林是明亮的薄荷绿与雪白，
	# 深棕色的弓落在这套画面里就是一根黑棍，
	# 太浅又会被光照顶成奶白。
	#
	# 这几个值是「按实机渲染反推」出来的，不是拍脑袋：
	# 视图模型自带一盏主光 + 一盏轮廓光，再加上天空环境光，
	# 总照度比纯反射率高一大截，albedo 必须压得比肉眼想的更暗更艳，
	# 落到屏幕上才是暖木色而不是灰白塑料。
	var wood := Color(0.26, 0.125, 0.052)
	var wood_light := Color(0.35, 0.185, 0.082)
	# 握把的皮缠得比木头深很多：
	# 手套也是棕色，握把再是棕色的话手和弓就糊成一块。
	var grip := Color(0.070, 0.048, 0.034)
	# 皮条缠筋比皮面亮一档：暗底上的浅线条才看得出是缠上去的。
	var strap := Color(0.145, 0.090, 0.052)

	var parts: Array = []

	# 弓把：竖直的一根柱，外面缠一圈皮条
	# 位置在 z = 0.16（射手一侧），比弓弦那条线靠后 0.15 m
	#
	# 弓把整体压低：上沿只到 y = 0.075，
	# 箭要从弓把上方掠过（箭轴在 y = 0.095），
	# 箭杆才不会从弓把中间穿过去、在一段距离里被吞掉。
	#
	# 握把做成圆柱而不是方柱，理由是**手要能贴上去**：
	# 手模里四根手指是绕着一段圆弧长的，内表面半径 0.0225 m；
	# 握把原来是一根 52×40 mm 的方柱，角点半径 0.0304，
	# 无论怎么转，手和杆之间都差着两三毫米——
	# 屏幕上就是「手浮在弓旁边的一团棕色」，怎么调姿态都读不出握持。
	# 现在皮套半径正好取 0.0225，手指内表面与它严丝合缝。
	#
	# 圆柱用 10 边形：低多边形风格不至于太糙，
	# 而多边形与真圆的误差（±1.2 mm）落在 1~2 px，肉眼看不出来。
	parts.append(_cylinder(0.0205, 0.165, _xform(Vector3(0.0, -0.0075, 0.160)), wood, 10))
	parts.append(_cylinder(0.0225, 0.100, _xform(Vector3(0.0, -0.030, 0.160)), grip, 10))
	# 弓把上下的「肩」：弓臂从这里长出去
	#
	# 用圆柱而不是方块：用方块时它比握把粗，又朝目标方向多出 12 mm，
	# 屏幕上就是握把侧面贴着一块浅色斑，像掉上去的碎片。
	# 圆柱的直径和皮套一致，弓臂自然地从圆肩里长出来。
	parts.append(_cylinder(0.0225, 0.030, _xform(Vector3(0.0, 0.068, 0.158)), wood, 10))
	parts.append(_cylinder(0.0225, 0.030, _xform(Vector3(0.0, -0.068, 0.158)), wood, 10))

	# 皮条上的横向缠筋：弓把不能是一根光溜溜的木头。
	# 四道浅色细箍贴着皮缠绕一圈，屏幕上是几道横线，
	# 弓把立刻从「一根方木」变成「一只缠了皮子的握把」。
	# 箍是圆柱套：半径比皮套粗 2 mm，才看得出是「缠上去的一圈」。
	for i in 4:
		var strap_y := -0.066 + float(i) * 0.024
		parts.append(_cylinder(0.0245, 0.010, _xform(Vector3(0.0, strap_y, 0.160)), strap, 10))

	# 箭台：弓把上沿伸出的一小块平台，箭就搭在它上面。
	#
	# 这一块不是装饰：箭轴在 y = 0.095，箭杆底面落在 0.089，
	# 箭台的顶面放在 0.086 —— 差 3 mm 是故意的，
	# 严丝合缝地贴着会在同一张面上打架、闪出一片噪点。
	# 箭确实是「搁」在箭台上，而不是凭空浮在弓把上方 13 cm；
	# 画面上箭和弓也就此连成一体。
	parts.append(_box(Vector3(0.030, 0.014, 0.020), _xform(Vector3(0.0, 0.079, 0.150)), wood_light))

	return parts


## 一条弓臂的几何。
##
## origin 是这条弓臂的**肩**，所有顶点都相对它摆放，
## 这样弓臂节点可以直接绕这个原点旋转（= 弓臂被拉弯）。
static func _bow_limb_parts(shape: Array[Vector2], scale: float, origin: Vector3) -> Array:
	var wood := Color(0.26, 0.125, 0.052)
	var wood_light := Color(0.35, 0.185, 0.082)
	var scaled := _scale_limb_shape(shape, scale, origin.y)

	# 弓臂沿弧长逐渐变细：脸的宽（X）从 32 mm 收到 11 mm，
	# 厚度（Z）从 20 mm 收到 9 mm。
	# 等宽的弓臂在屏幕上就是一根粗板子——锥度才让它像一根弓臂。
	#
	# 起点 32 mm 是按真弓定的（短弓的弓臂根部约 30~35 mm 宽）。
	# 之前取 46 mm，加上弓臂近端离相机只有 0.8 m 的透视放大，
	# 屏幕上就是横穿半幅画面的一块木板——那不是弓臂，是一块椴木。
	var parts: Array = []
	var limb_total := 0.0
	for i in scaled.size() - 1:
		limb_total += scaled[i].distance_to(scaled[i + 1])
	var limb_acc := 0.0
	for i in scaled.size() - 1:
		var a := scaled[i]
		var b := scaled[i + 1]
		var t0 := limb_acc / limb_total
		limb_acc += a.distance_to(b)
		var t1 := limb_acc / limb_total
		var w0 := lerpf(0.032, 0.011, t0)
		var w1 := lerpf(0.032, 0.011, t1)
		var d0 := lerpf(0.020, 0.009, t0)
		var d1 := lerpf(0.020, 0.009, t1)
		parts.append_array(_bow_limb_piece(a, b, wood, w0, d0, w1, d1, origin))

	# 弓梢上的弦扣（弓梢落在 z = 0.010，正好在弓弦那条线上）
	var tip: Vector2 = scaled.back()
	parts.append(_box(
		Vector3(0.032, 0.016, 0.022),
		_xform(Vector3(0.0, tip.y - origin.y, tip.x - origin.z)),
		wood_light
	))
	return parts


## 弓臂的一段：从 a 连到 b 的方柱，靠绕 X 的旋转贴合曲线。
##
## 弓臂弧线在 YZ 平面上，所以方柱绕 **X** 转：
## 方柱的 +Y 要指向 b - a，所以角度是 atan2(dz, dy)。
##
## 一段拆成两个错开的子段：宽度 w（X 方向的脸宽）和厚度 d（Z 方向）
## 从 a 端到 b 端线性收细，子段之间留 12% 重叠——
## 台阶就藏在重叠里，屏幕上看到的是一条连续的锥形弓臂。
static func _bow_limb_piece(
	a: Vector2, b: Vector2, color: Color,
	w0: float, d0: float, w1: float, d1: float,
	origin: Vector3
) -> Array:
	var parts: Array = []
	var steps := 2
	for i in steps:
		var t0 := float(i) / float(steps)
		var t1 := float(i + 1) / float(steps)
		# 子段向两侧各多出 6%，接缝处互相咬住
		var pa := a.lerp(b, maxf(t0 - 0.06, 0.0))
		var pb := a.lerp(b, minf(t1 + 0.06, 1.0))
		var delta := pb - pa
		var length := maxf(delta.length(), 0.001)
		var angle := rad_to_deg(atan2(delta.x, delta.y))
		var mid := (pa + pb) * 0.5
		var tm := (t0 + t1) * 0.5
		parts.append(_box(
			Vector3(lerpf(w0, w1, tm), length + 0.004, lerpf(d0, d1, tm)),
			_xform(
				Vector3(0.0, mid.y - origin.y, mid.x - origin.z),
				Vector3(angle, 0.0, 0.0)
			),
			color
		))
	return parts


static func _bow_arrow_parts() -> Array:
	var shaft := Color(0.235, 0.115, 0.050)
	var head := Color(0.33, 0.35, 0.39)
	var head_dark := Color(0.225, 0.240, 0.270)
	var nock_color := Color(0.195, 0.170, 0.140)
	var crest := Color(0.130, 0.230, 0.220)
	var feather := Color(0.170, 0.072, 0.052)
	var feather_alt := Color(0.150, 0.135, 0.092)

	var parts: Array = []
	# 箭杆：箭尾在原点，沿 -Z 伸出
	#
	# 半径 0.006：之前是 0.013，
	# 投影到屏幕上是一根 20 px 粗的棕色棍子，
	# 斜着穿过整个画面时读起来就是一根棍，不是一支箭。
	parts.append(_cylinder(0.0060, 0.46, _xform(Vector3(0.0, 0.0, -0.23), Vector3(90, 0, 0)), shaft, 6))

	# 箭箍：套在箭尾上的一小截套筒（角骨质）。
	# 拉弦时手指捏的就是它，箭尾本身是个断口。
	# 没有它，箭在屏幕上就是一根齐平的棍子头。
	parts.append(_cylinder(0.0088, 0.030, _xform(Vector3(0.0, 0.0, -0.012), Vector3(90, 0, 0)), nock_color, 6))

	# 杆上的一道彩环：给箭一点身份，
	# 也让箭杆在屏幕上多一处横向节奏，不是一根从头到尾一样的棍子。
	parts.append(_cylinder(0.0072, 0.022, _xform(Vector3(0.0, 0.0, -0.200), Vector3(90, 0, 0)), crest, 6))

	# 箭头：箭镞分两截——套在杆上的镞座 + 尖出来的镞刃。
	#
	# 之前只有一个锥子，锥子的底座比杆粗一大圈，
	# 箭尖看起来是「棍子上插了个冰激凌」。拆成两截之后，
	# 镞座刚好套住杆，镞刃才从杆上长出来。
	#
	# 镞尖仍然落在 z = -0.5145（箭的总长没变），构图解算不用重做。
	parts.append(_cylinder(0.0080, 0.020, _xform(Vector3(0.0, 0.0, -0.4545), Vector3(90, 0, 0)), head_dark, 6))
	parts.append(_cone(0.0115, 0.050, _xform(Vector3(0.0, 0.0, -0.4895), Vector3(-90, 0, 0)), head, 6))

	# 尾羽：三片薄羽片，绕着箭杆轴排开
	#
	# 之前是 0.013 × 0.078 × 0.115 的平板，
	# 屏幕上读成一块竖着的白橙色卡片（像张书签），
	# 而且是绕 Y 轴转的——箭杆沿 Z，转 Y 轴等于把羽片朝侧面掀开。
	# 羽片必须绕箭杆轴（Z）转：绕 Z 转 i × 120°，羽片才是绕着杆排一圈。
	#
	# 羽片也要窄：0.016 宽的板子在屏幕上就是一块红色贴纸，
	# 贴着箭杆收成 0.012、颜色压暗，才像三根插在箭上的小羽毛。
	for i in 3:
		var a := deg_to_rad(90.0 + float(i) * 120.0)
		parts.append(_box(
			Vector3(0.0030, 0.012, 0.072),
			_xform(
				Vector3(0.010 * cos(a), 0.010 * sin(a), -0.115),
				Vector3(0.0, 0.0, rad_to_deg(a) - 90.0)
			),
			feather if i != 1 else feather_alt
		))
	return parts


## 肢体段：沿 +Y 从 0 长到 1 的方柱。
##
## 运行时用两点摆位：原点放在起点、+Y 对准终点、Y 轴缩放到两点距离，
## 手指、手臂、弓弦这类需要随姿势变形的部件都用它。
static func make_limb_mesh(color: Color) -> ArrayMesh:
	return merge([_box(Vector3(1, 1, 1), _xform(Vector3(0, 0.5, 0)), color)])


## 手臂：沿 +Y 从 0 长到 1 的八棱柱，肩端粗、腕端细。
##
## 用逐渐收细的八棱柱而不是方柱，第一人称里才像一条手臂，
## 而不是一块斜着插进画面的木板。
static func make_arm_mesh(color: Color) -> ArrayMesh:
	var mesh := CylinderMesh.new()
	mesh.top_radius = 0.36
	mesh.bottom_radius = 0.5
	mesh.height = 1.0
	mesh.radial_segments = 8
	mesh.rings = 1
	return merge([[mesh, _xform(Vector3(0, 0.5, 0)), color]])


## 第一人称手部：握拳，约 0.09 m 宽（视图模型里的真人手尺寸）。
##
## 原点是「被握住的那根杆的轴心」——杆沿网格的 X 轴穿过原点。
## 四根手指沿 X 并排，在 YZ 平面里绕着原点卷过去；
## 手背与手腕在 +Z，小臂接着往 +Z 伸出去。
##
## 这样「手和杆的关系」是几何上确定的：
## 把手按「X 对齐杆的轴向、Z 对齐小臂方向」摆好，
## 手指自然就包住了杆，不需要再单独调「手往哪儿放」。
##
## 不做手指分节——低多边形下细长的指节会变成一叠纸片，
## 比不画手指更怪。每根手指只留四段粗块，读起来是拳头就够了。
##
## 但这四段**必须逐段收细**：等大的方块沿弧排开，
## 屏幕上就是一叠横板（第一版弓手就是这么变成「一摞木条」的）。
## 收细之后才有「指根粗、指尖细」的锥度，拳头才立得住。
##
## 配色一律用「乘系数」而不是 Color.lightened()：
## lightened() 是往白色混，混完之后饱和度被冲掉，
## 深棕手套立刻变成一块灰砖——这正是第一版弓手看起来像贴图的原因。
static func make_player_hand(skin: Color) -> ArrayMesh:
	var parts: Array = []
	# 手背与掌根：贴在杆的 +Z 一侧，两段叠出厚度与收窄
	#
	# 掌背不能太大：它的 70×46 mm 大面几乎正对镜头，
	# 一整块平板贴在画面上，读起来像一张卡片。
	# 收小之后让指关节那一片成为主体，手才有「关节」的读感。
	parts.append(_box(Vector3(0.062, 0.040, 0.028), _xform(Vector3(0.0, -0.012, 0.036)), skin))
	parts.append(_box(Vector3(0.054, 0.030, 0.018), _xform(Vector3(0.0, -0.016, 0.050)), skin * 0.92))
	# 四根手指：从掌根的边缘绕到杆的另一侧
	#
	# 弧线半径 0.033 m：手指的内表面刚好贴住半径 0.0225 m 的握把。
	#
	# 指根那一圈必须凸出手背的上沿，四个指头之间也要留缝：
	# 整只手如果是一块方砖，屏幕上就是一块揉皱的纸团，
	# 完全读不出「握拳」。凸起的指节 + 分开的指缝才有手的样子。
	#
	# 逐段收细的两个数是配套的：
	#   半径 r 递减 1.5 mm、厚度 t 递减 3 mm，
	#   于是内表面 (r - t/2) 一直停在 0.0225 m——
	#   指尖是「绕得更紧」而不是「离开握杆」，
	#   手指贴着杆卷过来，弧才是一条光滑的锥形螺旋。
	for i in 4:
		# 四指沿杆轴排开，间隔 18 mm、指宽 17 mm：
		# 之前间隔 20 mm，每根手指之间留 3 mm 的缝，
		# 侧视时四道缝把手指拆成四根独立的栅栏条；
		# 现在只留 1 mm，四个指节连成「一排指关节」的样子。
		var x := -0.027 + float(i) * 0.018
		for s in 3:
			# 三段而不是四段：
			# 握杆时相机几乎与杆轴垂直，手指卷成的弧是**侧对**镜头的，
			# 四段盒子于是被投影成「四列薄板」的网格——
			# 屏幕上就是一摞错开的纸片，完全读不出手。
			# 三段（每段更长、互相重叠更多）把指背压成一条连贯的弧线。
			var a := deg_to_rad(45.0 - float(s) * 45.0)
			# 收细的两个数必须配套（半径退 0.75 mm、厚度退 1.5 mm）：
			#   内表面 (r - t/2) 恒为 0.0225 m，指尖是「绕得更紧」
			#   而不是离开握杆悬空；
			#   外表面 (r + t/2) 每段只掉 1.5 mm，指节的起伏是连贯的。
			#
			# 之前外表面每段掉 3 mm，四个盒子在指背侧各留一道台阶，
			# 指节就成了一摞错开的薄板（读起来像叠起来的纸片）。
			var r := 0.033 - float(s) * 0.00075
			var thick := 0.021 - float(s) * 0.0015
			parts.append(_box(
				Vector3(0.017 - float(s) * 0.0012, 0.040 - float(s) * 0.002, thick),
				_xform(
					Vector3(x, r * cos(a), r * sin(a)),
					Vector3(rad_to_deg(a) + 90.0, 0.0, 0.0)
				),
				skin * 1.12
			))
	# 拇指：横在手指外侧，压在杆的另一面
	#
	# 拇指必须**压过**手指组，不然它就是一块飘在旁边的碎片：
	# 指根那一块架在手指组下缘（y = 0.032，贴着指节背面），
	# 指尖那一块再往杆的方向收、往镜头这一侧挪（z = 0.034），
	# 横着盖住最边上那根手指。指尖贴着杆，才像「扣住了」。
	parts.append(_box(
		Vector3(0.026, 0.028, 0.024),
		_xform(Vector3(-0.040, 0.032, 0.016), Vector3(0.0, 0.0, 28.0)),
		skin * 0.90
	))
	parts.append(_box(
		Vector3(0.019, 0.022, 0.018),
		_xform(Vector3(-0.030, 0.026, 0.032), Vector3(0.0, 0.0, -26.0)),
		skin * 0.86
	))
	return merge(parts)


## 第一人称「拉弦手」：捏弦的姿势，不是握拳。
##
## 和握弓手共用同一副骨架（手模约定见 make_player_hand：
## X = 被握的杆的轴向，Z = 手腕朝向，+Y = 手指蜷过去的那一侧），
## 但手指的卷曲程度不一样：
##   - **食指**单独伸出去勾住弦：从掌根伸出来、绕过弦，
##     指尖几乎碰到弦心那根线；
##   - **中指 / 无名指 / 小指**收成一个松拳头，缩在掌心，
##     完全不碰弦——这一圈弧最短，才读得出「捏」而不是「抓」；
##   - **拇指**压在食指的对侧，和食指一起把弦夹住。
##
## 之前拉弦手直接复用了握弓手的网格，屏幕上就是四根一样长的
## 指头绕着一根细线，读起来像「抓住了一根铁丝」，不是捏弦。
##
## 手的局部 -X 那一侧是拇指侧（拇指在 x = -0.040），
## 所以**食指是 x = -0.027 的那根**。
static func make_player_draw_hand(skin: Color) -> ArrayMesh:
	var parts: Array = []
	# 掌背与掌根：捏弦时手掌更方一点（手指收进拳头，掌根占的比重更大）
	parts.append(_box(Vector3(0.060, 0.038, 0.026), _xform(Vector3(0.0, -0.014, 0.034)), skin))
	parts.append(_box(Vector3(0.050, 0.028, 0.016), _xform(Vector3(0.0, -0.018, 0.046)), skin * 0.92))

	# 食指：伸出去勾弦
	#
	# 三段，弧线一路往里收（半径 0.040 → 0.013）：
	# 指尖那段的半径必须收到能碰到弦（弦半径 0.0038），
	# 否则读起来还是「手指从弦旁边绕过去」，不是「勾住」。
	var index_x := -0.027
	parts.append(_box(
		Vector3(0.017, 0.036, 0.019),
		_xform(
			Vector3(index_x, 0.040 * cos(deg_to_rad(38.0)), 0.040 * sin(deg_to_rad(38.0))),
			Vector3(128.0, 0.0, 0.0)
		),
		skin * 1.12
	))
	parts.append(_box(
		Vector3(0.016, 0.034, 0.017),
		_xform(
			Vector3(index_x, 0.026 * cos(deg_to_rad(4.0)), 0.026 * sin(deg_to_rad(4.0))),
			Vector3(94.0, 0.0, 0.0)
		),
		skin * 1.12
	))
	parts.append(_box(
		Vector3(0.015, 0.032, 0.015),
		_xform(
			Vector3(index_x, 0.013 * cos(deg_to_rad(-30.0)), 0.013 * sin(deg_to_rad(-30.0))),
			Vector3(60.0, 0.0, 0.0)
		),
		skin * 1.12
	))

	# 中指 / 无名指 / 小指：收成松拳头
	#
	# 弧线半径只有 0.028 → 0.020，比握弓手（0.033 → 0.030）短得多，
	# 指尖的内表面（r - t/2 ≈ 0.010）离弦还有 6 mm，
	# 屏幕上就是三根贴着掌心的短指节，不会和食指混成一团。
	for i in 3:
		var x := -0.009 + float(i) * 0.018
		for s in 2:
			var a := deg_to_rad(66.0 - float(s) * 46.0)
			var r := 0.028 - float(s) * 0.004
			var thick := 0.019 - float(s) * 0.002
			parts.append(_box(
				Vector3(0.016 - float(s) * 0.0012, 0.034 - float(s) * 0.002, thick),
				_xform(
					Vector3(x, r * cos(a), r * sin(a)),
					Vector3(rad_to_deg(a) + 90.0, 0.0, 0.0)
				),
				skin * 1.10
			))

	# 拇指：压在食指对侧，和食指一起夹住弦
	#
	# 位置从握弓手的 (-0.040, 0.032, 0.016) 往杆的方向挪：
	# 捏弦时拇指要顶在弦上，而不是横搭在最外侧那根手指上。
	parts.append(_box(
		Vector3(0.024, 0.026, 0.022),
		_xform(Vector3(-0.038, 0.020, 0.006), Vector3(0.0, 0.0, 44.0)),
		skin * 0.90
	))
	parts.append(_box(
		Vector3(0.018, 0.020, 0.017),
		_xform(Vector3(-0.028, 0.014, 0.022), Vector3(0.0, 0.0, -18.0)),
		skin * 0.86
	))
	return merge(parts)


## 第一人称小臂：手腕在原点，沿 +Z 伸出去的一截袖子。
##
## 方向约定必须和手模一致：手模的 +Z 就是手腕朝向，
## 所以小臂也沿 +Z 伸，两者共用同一个基就能严丝合缝接上。
##
## length 决定袖子的长度。两只手要的长度不一样：
## 握弓手的手臂是向前伸直的，手在视线前方 1 m 处，
## 整条小臂只会变成一根横穿画面的柱子——所以只留一截护腕，
## 让它朝镜头背后伸，藏在手后面（手臂本来就在镜头后面）。
## 拉弦手才是该看见整条手臂的：它从画面底边斜插出去，给手一个锚点。
##
## 粗细按真人小臂给（腕口 2.4 cm、肘侧 3.0 cm）并再压一档：
## 细圆柱在低多边形下只会读成一根管子，
## 而太粗的圆柱在 1 m 处就是一根 70 px 粗的绿柱，比没有手臂更抢眼。
static func make_player_forearm(sleeve_color: Color, cuff_color: Color, length: float = 0.40) -> ArrayMesh:
	var parts: Array = []

	# 袖子：从手腕往外伸 +Z，朝肘部逐渐变粗
	#
	# 截面压扁成椭圆（局部 X 方向收窄到 0.72）：
	# 真人的小臂是侧扁的，正对镜头时是个竖长的椭圆；
	# 用正圆柱的话它就是一截塑料水管——这是「手看起来很奇怪」最显眼的一处。
	# 缩放加在 _xform 的 scale 上，作用在旋转之后的局部轴上，
	# 所以 X 收窄的是截面的宽，臂长（局部 Y → 世界 Z）不受影响。
	#
	# 半径也一并收小（肘侧 26 mm、腕侧 21 mm）：
	# 真人小臂其实有 7 cm 粗，但第一人称里它离镜头只有 0.8 m，
	# 6 cm 的袖子就是屏幕上 78 px 粗的一根柱子，横穿整个弓身，
	# 比弓和手都抢眼。视觉上宁可信 5 cm。
	parts.append(_taper(0.026, 0.021, length,
		_xform(Vector3(0.0, 0.0, length * 0.5), Vector3(90, 0, 0), Vector3(0.72, 1.0, 1.0)),
		sleeve_color))

	# 皮护腕：手腕处一圈，把手和袖子连成一件
	#
	# 护腕必须和袖子一样是扁的，否则套上去的那一圈会是个方箍，
	# 反而把「扁手臂」这件事说没了。
	# 尺寸要比袖子的手腕粗一点点：完全一样大会在同一张面上打架，
	# 屏幕上就是两块碎片叠在袖子表面。
	parts.append(_box(Vector3(0.034, 0.046, 0.028), _xform(Vector3(0.0, 0.0, 0.013)), cuff_color))
	parts.append(_box(Vector3(0.032, 0.044, 0.012), _xform(Vector3(0.0, 0.0, 0.033)), cuff_color * 0.80))
	# 袖口的第二道绑带：给手臂一个「这是布」而不是「这是管子」的读感
	parts.append(_box(Vector3(0.030, 0.042, 0.010), _xform(Vector3(0.0, 0.0, 0.082)), cuff_color * 0.62))

	return merge(parts)


## 两端半径不同的圆柱段：上端（+Y）在 top_radius，下端（-Y）在 bottom_radius。
static func _taper(top_radius: float, bottom_radius: float, height: float, xform: Transform3D, color: Color, segments: int = 8) -> Array:
	var mesh := CylinderMesh.new()
	mesh.top_radius = top_radius
	mesh.bottom_radius = bottom_radius
	mesh.height = height
	mesh.radial_segments = segments
	mesh.rings = 1
	return [mesh, xform, color]


## 玩家本体：躯干 + 腰 + 双腿 + 靴子。原点在脚下（与 Player 节点一致）。
##
## 第一人称游戏里低头看到的是自己的胸口和腿，
## 没有身体模型的话低头就是一片空洞——脚下的地面直接穿过去，
## 「我在哪」的空间感也就没了。
##
## 这里只做躯干和腿：手臂由弓的视图模型负责，
## 实体手臂在第一人称下永远看不见，加进来只会多一层穿插和阴影瑕疵。
##
## 尺寸约定：肩线落在 1.44 m，低于站立时的相机高度 1.62 m——
## 平视时身体完全在画面外，只有低头才会露出来。
##
## 刻意不画脖子：脖子就在下巴底下 6 cm 处，
## 低头时那一小块顶面会占满整个屏幕（实测是一整片肉色），
## 比没有身体更糟。肩膀做成两块略高于胸口的小方块，
## 低头看到的是「有起伏的肩膀 + 胸口」，而不是一块平板。
## 蹲下时整个身体按 Y 压缩（见 player.gd）。
static func make_player_body() -> ArrayMesh:
	var coat := Color(0.185, 0.205, 0.135)
	var coat_dark := Color(0.135, 0.15, 0.095)
	var trouser := Color(0.145, 0.145, 0.115)
	var leather := Color(0.115, 0.082, 0.055)

	var parts: Array = []

	# 胯 + 腰
	parts.append(_box(Vector3(0.32, 0.16, 0.22), _xform(Vector3(0.0, 0.97, 0.0)), coat_dark))
	parts.append(_box(Vector3(0.29, 0.12, 0.20), _xform(Vector3(0.0, 1.10, 0.0)), trouser))
	# 腰带
	parts.append(_box(Vector3(0.315, 0.05, 0.215), _xform(Vector3(0.0, 1.035, 0.0)), leather))

	# 胸：由下往上三段收窄。
	# 做成阶梯而不是一整块：低头时看到的是一个有起伏的胸口，
	# 而不是一块铺满屏幕的平板（实测一整块时画面像贴了张墙）。
	parts.append(_box(Vector3(0.36, 0.13, 0.23), _xform(Vector3(0.0, 1.195, 0.0)), coat))
	parts.append(_box(Vector3(0.32, 0.10, 0.215), _xform(Vector3(0.0, 1.31, 0.0)), coat))
	parts.append(_box(Vector3(0.26, 0.08, 0.19), _xform(Vector3(0.0, 1.40, 0.0)), coat))
	# 肩：略低于胸口正中，两侧各一块
	parts.append(_box(Vector3(0.09, 0.11, 0.18), _xform(Vector3(-0.165, 1.375, 0.0)), coat))
	parts.append(_box(Vector3(0.09, 0.11, 0.18), _xform(Vector3(0.165, 1.375, 0.0)), coat))

	# 斜挎的背带：给胸口一个非对称的细节，避免纯色方块。
	# 上沿必须低于胸口顶面，否则会变成一块悬在肩膀上方的浮板。
	parts.append(_box(Vector3(0.06, 0.35, 0.02), _xform(Vector3(-0.05, 1.205, 0.116), Vector3(0, 0, 13)), leather))

	# 双腿：大腿 + 小腿 + 靴子。
	# 小腿和脚掌比胯往前探一截：胸口比眼睛只低十几厘米，
	# 不往前探的话小腿整段被胸口挡住，低头只看得见两只悬空的靴子。
	for i in 2:
		var x := -0.085 if i == 0 else 0.085
		parts.append(_taper(0.082, 0.068, 0.42, _xform(Vector3(x, 0.68, -0.02)), trouser, 6))
		parts.append(_taper(0.068, 0.052, 0.36, _xform(Vector3(x, 0.31, -0.095)), trouser, 6))
		parts.append(_box(Vector3(0.112, 0.14, 0.235), _xform(Vector3(x, 0.07, -0.135)), leather))

	return merge(parts)


## 第三人称角色的躯干（不含腿、头、手臂）。
##
## 拆件的目的只有一个：**能动**。第一人称的 make_player_body 是一整块合并网格，
## 低头够用，但走路时腿不能摆、蹲下不能折。
static func make_player_torso() -> ArrayMesh:
	var coat := Color(0.185, 0.205, 0.135)
	var coat_dark := Color(0.135, 0.15, 0.095)
	var trouser := Color(0.145, 0.145, 0.115)
	var leather := Color(0.115, 0.082, 0.055)

	var cloth: Array = []
	var leather_parts: Array = []

	cloth.append(_box(Vector3(0.32, 0.16, 0.22), _xform(Vector3(0.0, 0.97, 0.0)), coat_dark))
	cloth.append(_box(Vector3(0.29, 0.12, 0.20), _xform(Vector3(0.0, 1.10, 0.0)), trouser))
	cloth.append(_box(Vector3(0.36, 0.13, 0.23), _xform(Vector3(0.0, 1.195, 0.0)), coat))
	cloth.append(_box(Vector3(0.32, 0.10, 0.215), _xform(Vector3(0.0, 1.31, 0.0)), coat))
	cloth.append(_box(Vector3(0.26, 0.08, 0.19), _xform(Vector3(0.0, 1.40, 0.0)), coat))
	cloth.append(_box(Vector3(0.09, 0.11, 0.18), _xform(Vector3(-0.165, 1.375, 0.0)), coat))
	cloth.append(_box(Vector3(0.09, 0.11, 0.18), _xform(Vector3(0.165, 1.375, 0.0)), coat))
	# 下摆也是布
	cloth.append(_box(Vector3(0.34, 0.10, 0.24), _xform(Vector3(0.0, 0.90, 0.01)), coat_dark))

	# 皮革：腰带、斜挎带、左肩甲、腰带口袋
	leather_parts.append(_box(Vector3(0.315, 0.05, 0.215), _xform(Vector3(0.0, 1.035, 0.0)), leather))
	leather_parts.append(_box(Vector3(0.06, 0.35, 0.02),
		_xform(Vector3(-0.05, 1.205, 0.116), Vector3(0, 0, 13)), leather))
	leather_parts.append(_box(Vector3(0.15, 0.09, 0.21), _xform(Vector3(-0.185, 1.425, 0.0)), leather))
	leather_parts.append(_box(Vector3(0.09, 0.10, 0.06), _xform(Vector3(0.125, 1.00, 0.12)), leather))

	return merge_surfaces({&"cloth": cloth, &"leather": leather_parts})


## 斗篷：三段逐渐加宽、逐段后倾的薄板，挂在背后（+Z 是身后）。
##
## 一开始写成三段等宽平板，从背后看就是一块比肩还宽的木板。
## 这里每段收窄、后倾角递增，才有「布往下垂、下摆外张」的轮廓。
## 单独成件是为了能随速度轻微后飘，也方便测试断言「剪影件在」。
static func make_player_cloak() -> ArrayMesh:
	var cloth := Color(0.155, 0.17, 0.115)
	var cloth_dark := Color(0.11, 0.125, 0.085)

	var parts: Array = []
	parts.append(_box(Vector3(0.36, 0.20, 0.035),
		_xform(Vector3(0.0, 1.32, 0.13), Vector3(-6, 0, 0)), cloth))
	parts.append(_box(Vector3(0.42, 0.32, 0.035),
		_xform(Vector3(0.0, 1.06, 0.19), Vector3(-10, 0, 0)), cloth))
	parts.append(_box(Vector3(0.48, 0.36, 0.035),
		_xform(Vector3(0.0, 0.76, 0.28), Vector3(-14, 0, 0)), cloth_dark))
	return merge_surfaces({&"cloth": parts})


## 箭袋：背后斜插的皮筒 + 三支箭（尾羽朝上）。
static func make_player_quiver() -> ArrayMesh:
	var leather := Color(0.2, 0.135, 0.08)
	var wood := Color(0.36, 0.27, 0.16)
	var feather := Color(0.68, 0.19, 0.14)

	var leather_parts: Array = []
	var cloth_parts: Array = []
	var tilt := Vector3(0.0, 0.0, 26.0)
	leather_parts.append(_taper(0.075, 0.06, 0.46, _xform(Vector3(0.17, 1.18, 0.17), tilt), leather, 8))
	for i in 3:
		var offset := Vector3(0.12 + float(i) * 0.045, 1.44, 0.185)
		leather_parts.append(_box(Vector3(0.018, 0.32, 0.018), _xform(offset, tilt), wood))
		cloth_parts.append(_box(Vector3(0.052, 0.07, 0.012),
			_xform(offset + Vector3(0.0, 0.18, 0.0), tilt), feather))
	return merge_surfaces({&"leather": leather_parts, &"cloth": cloth_parts})


## 第三人称角色的头与兜帽。原点在世界 0，因此整块网格自带 y≈1.5 的高度。
static func make_player_head() -> ArrayMesh:
	var coat_dark := Color(0.135, 0.15, 0.095)
	var skin := Color(0.58, 0.45, 0.35)

	var skin_parts: Array = []
	var cloth_parts: Array = []
	skin_parts.append(_box(Vector3(0.19, 0.21, 0.19), _xform(Vector3(0.0, 1.53, 0.01)), skin))
	skin_parts.append(_box(Vector3(0.06, 0.16, 0.05), _xform(Vector3(0.0, 1.43, 0.10)), skin))
	cloth_parts.append(_box(Vector3(0.215, 0.09, 0.215), _xform(Vector3(0.0, 1.64, -0.005)), coat_dark))
	# 兜帽后半圈 + 帽檐：从背后看有一个明确「戴着帽子」的轮廓
	cloth_parts.append(_box(Vector3(0.25, 0.21, 0.16), _xform(Vector3(0.0, 1.555, -0.07)), coat_dark))
	cloth_parts.append(_box(Vector3(0.24, 0.06, 0.07), _xform(Vector3(0.0, 1.65, 0.11)), coat_dark))
	return merge_surfaces({&"skin": skin_parts, &"cloth": cloth_parts})


## 手臂：原点在肩，整条沿 -Y 垂下，方便绕肩摆动。
static func make_player_arm() -> ArrayMesh:
	var coat := Color(0.185, 0.205, 0.135)
	var skin := Color(0.58, 0.45, 0.35)
	var leather := Color(0.115, 0.082, 0.055)

	var cloth_parts: Array = []
	var leather_parts: Array = []
	var skin_parts: Array = []
	cloth_parts.append(_box(Vector3(0.09, 0.30, 0.11), _xform(Vector3(0.0, -0.15, 0.0)), coat))
	cloth_parts.append(_box(Vector3(0.08, 0.27, 0.095), _xform(Vector3(0.0, -0.43, 0.015)), coat))
	# 护腕：前臂上一圈皮子，剪影上多一个断点
	leather_parts.append(_box(Vector3(0.095, 0.14, 0.105), _xform(Vector3(0.0, -0.36, 0.01)), leather))
	skin_parts.append(_box(Vector3(0.075, 0.09, 0.085), _xform(Vector3(0.0, -0.60, 0.02)), skin))
	return merge_surfaces({
		&"cloth": cloth_parts, &"leather": leather_parts, &"skin": skin_parts,
	})


## 腿：原点在髋，沿 -Y 到靴底（约 -0.95 m）。
static func make_player_leg() -> ArrayMesh:
	var trouser := Color(0.145, 0.145, 0.115)
	var leather := Color(0.115, 0.082, 0.055)

	var cloth_parts: Array = []
	var leather_parts: Array = []
	cloth_parts.append(_box(Vector3(0.155, 0.42, 0.19), _xform(Vector3(0.0, -0.21, 0.0)), trouser))
	cloth_parts.append(_box(Vector3(0.13, 0.36, 0.17), _xform(Vector3(0.0, -0.60, -0.02)), trouser))
	# 靴口外翻：脚踝处加一圈，腿的剪影才不会是一根直管子
	leather_parts.append(_box(Vector3(0.185, 0.08, 0.21), _xform(Vector3(0.0, -0.70, -0.03)), leather))
	leather_parts.append(_box(Vector3(0.15, 0.14, 0.235), _xform(Vector3(0.0, -0.88, -0.04)), leather))
	return merge_surfaces({&"cloth": cloth_parts, &"leather": leather_parts})


## 箭矢：细杆 + 箭头 + 尾羽。
##
## 和搭在弦上的箭共用同一份零件（_bow_arrow_parts）：
## 玩家看到的那支箭和射出去的那支必须是同一个东西，
## 两套各画各的，射击瞬间就会「换了一支箭」。
##
## 箭尾在原点、箭头朝 -Z（Godot 的「前方」），投射物可以直接用 look_at 对齐飞行方向。
static func make_arrow() -> ArrayMesh:
	return merge(_bow_arrow_parts())


## 林狼的躯干（不含四肢，便于单独摆动）。
##
## 配色刻意压深并加背部深色鞍纹：浅灰狼落在浅色地面上会糊成一团，
## 玩家分不清那是什么，也就没有威胁感。
static func make_wolf_body(fur: Color, belly: Color) -> ArrayMesh:
	var parts: Array = []
	# 躯干
	parts.append(_box(Vector3(0.42, 0.42, 1.05), _xform(Vector3(0, 0.62, 0)), fur))
	# 背部深色鞍纹
	parts.append(_box(Vector3(0.38, 0.1, 0.92), _xform(Vector3(0, 0.81, 0.02)), fur.darkened(0.3)))
	# 胸腹略浅
	parts.append(_box(Vector3(0.36, 0.18, 0.9), _xform(Vector3(0, 0.5, 0)), belly))
	# 颈与头
	parts.append(_box(Vector3(0.26, 0.26, 0.34), _xform(Vector3(0, 0.7, -0.6)), fur))
	parts.append(_box(Vector3(0.28, 0.26, 0.4), _xform(Vector3(0, 0.74, -0.86)), fur))
	# 吻部
	parts.append(_box(Vector3(0.16, 0.14, 0.26), _xform(Vector3(0, 0.68, -1.12)), fur.lightened(0.06)))
	# 耳
	parts.append(_cone(0.08, 0.16, _xform(Vector3(0.1, 0.92, -0.76)), fur.darkened(0.2), 4))
	parts.append(_cone(0.08, 0.16, _xform(Vector3(-0.1, 0.92, -0.76)), fur.darkened(0.2), 4))
	# 尾
	parts.append(_box(Vector3(0.12, 0.12, 0.45), _xform(Vector3(0, 0.66, 0.66), Vector3(-18, 0, 0)), fur.darkened(0.12)))
	# 眼睛：近黑的小方块，凑近能分辨朝向
	parts.append(_box(Vector3(0.05, 0.045, 0.03), _xform(Vector3(0.085, 0.79, -1.05)), Color(0.06, 0.05, 0.05)))
	parts.append(_box(Vector3(0.05, 0.045, 0.03), _xform(Vector3(-0.085, 0.79, -1.05)), Color(0.06, 0.05, 0.05)))
	return merge(parts)


## 狼的腿（单独一件，便于运行时摆动）。
static func make_wolf_leg(fur: Color) -> ArrayMesh:
	var parts: Array = []
	parts.append(_box(Vector3(0.11, 0.52, 0.11), _xform(Vector3(0, 0.26, 0)), fur))
	parts.append(_box(Vector3(0.13, 0.08, 0.16), _xform(Vector3(0, 0.04, -0.02)), fur.darkened(0.12)))
	return merge(parts)


## 草丛：几片细长锥形叶片，低多边形风格，用作地被层。
static func make_grass_tuft(tint: Color) -> ArrayMesh:
	var parts: Array = []
	for i in 4:
		var angle := float(i) * 79.0 + 23.0
		var tilt := 9.0 + float(i % 3) * 8.0
		var height := 0.34 + float(i % 2) * 0.16
		var offset := Vector3(cos(deg_to_rad(angle)), 0.0, sin(deg_to_rad(angle))) * 0.09
		var rot := Vector3(tilt * sin(deg_to_rad(angle)), 0.0, -tilt * cos(deg_to_rad(angle)))
		parts.append(_cone(0.075, height,
			_xform(offset + Vector3(0, height * 0.5, 0), rot),
			tint.lightened(float(i % 3) * 0.05), 4))
	return merge(parts)


## 落叶层：几片摊在地上的枯叶。
##
## **为什么要有第二种地被**：地被只有草时，地面就是一张均质的绿毯——
## 顶点色噪声只能改明暗，改不出第二种颜色。落叶的暖褐和碎石的冷灰
## 把大片绿打断，画面才不像是刷了一层绿漆。
##
## 叶子用**压扁的三角棱柱**而不是单层四边形：单层片是单面的，
## 从背面看直接消失（材质开背面剔除），而棱柱上下都有面，
## 八个三角形换来「任何角度都在」。
static func make_leaf_litter(seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var parts: Array = []
	# 三种枯叶色：干透的、半枯的、沤烂的
	var leaf_colors := [
		Color(0.33, 0.20, 0.09),
		Color(0.44, 0.28, 0.12),
		Color(0.24, 0.16, 0.08),
	]
	for i in 5:
		var size := rng.randf_range(0.15, 0.24)
		var angle := rng.randf_range(0.0, 360.0)
		var offset := Vector3(
			rng.randf_range(-0.17, 0.17), 0.004, rng.randf_range(-0.17, 0.17)
		)
		# 只绕 Y 转：斜着的叶子会翘起来，看着像浮在地上的碎片
		parts.append(_prism(
			Vector3(size, 0.008, size * 0.8),
			_xform(offset, Vector3(0.0, angle, 0.0)),
			leaf_colors[i % leaf_colors.size()]
		))
	return merge(parts)


## 碎石：几颗小石子。
##
## 碎石比落叶更冷更灰：它该出现在土路、溪边、坡脚这些地方，
## 是「这片林子本来就有碎石」的暗示，而不是随手撒的装饰。
static func make_pebbles(seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var parts: Array = []
	for i in 4:
		var size := rng.randf_range(0.07, 0.14)
		var angle := rng.randf_range(0.0, 360.0)
		var offset := Vector3(
			rng.randf_range(-0.2, 0.2), size * 0.34, rng.randf_range(-0.2, 0.2)
		)
		var rot := Vector3(
			rng.randf_range(-22.0, 22.0), angle, rng.randf_range(-22.0, 22.0)
		)
		var gray := Color(0.42, 0.41, 0.38).lerp(Color(0.52, 0.49, 0.44), rng.randf())
		parts.append(_prism(Vector3(size, size * 0.8, size * 1.25), _xform(offset, rot), gray))
	return merge(parts)


## 阔叶灌木 / 蕨丛：几团压扁的球体。
static func make_shrub(color: Color) -> ArrayMesh:
	var parts: Array = []
	parts.append(_sphere(0.55, _xform(Vector3(0, 0.32, 0), Vector3(0, 0, 0), Vector3(1, 0.62, 1)), color))
	parts.append(_sphere(0.4, _xform(Vector3(0.32, 0.24, 0.18), Vector3(0, 0, 0), Vector3(1, 0.6, 1)), color.lightened(0.08)))
	parts.append(_sphere(0.36, _xform(Vector3(-0.28, 0.22, -0.2), Vector3(0, 0, 0), Vector3(1, 0.6, 1)), color.darkened(0.05)))
	return merge(parts)


## 岩石：低面数球体加不规则缩放。
static func make_rock(seed_value: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value

	var parts: Array = []
	var lumps := rng.randi_range(2, 3)
	for i in lumps:
		var radius := rng.randf_range(0.35, 0.75)
		var offset := Vector3(
			rng.randf_range(-0.35, 0.35),
			rng.randf_range(-0.1, 0.18),
			rng.randf_range(-0.35, 0.35)
		)
		var scale := Vector3(1.0, rng.randf_range(0.55, 0.85), 1.0)
		var tint := Color(0.42, 0.41, 0.39).lerp(Color(0.5, 0.47, 0.42), rng.randf())
		parts.append(_sphere(radius, _xform(offset, Vector3(0, rng.randf_range(0, 360), 0), scale), tint, 6))
	return merge(parts)


# ------------------------------------------------------------------ 营地建筑

## 主木屋：墙板 + 人字屋顶 + 门 + 亮着暖光的窗 + 角柱 + 门廊 + 石基。
static func make_cabin() -> ArrayMesh:
	var wall := Color(0.44, 0.32, 0.22)
	var wall_dark := Color(0.34, 0.24, 0.17)
	var roof := Color(0.24, 0.20, 0.18)
	var trim := Color(0.28, 0.20, 0.14)
	var stone := Color(0.36, 0.35, 0.33)

	var parts: Array = []
	var w := 6.0
	var d := 5.0
	var h := 3.2

	# 石基与地板
	parts.append(_box(Vector3(w + 0.24, 0.26, d + 0.24), _xform(Vector3(0, 0.13, 0)), stone))
	parts.append(_box(Vector3(w, 0.18, d), _xform(Vector3(0, 0.09, 0)), wall_dark))

	# 墙体
	parts.append(_box(Vector3(w, h, 0.2), _xform(Vector3(0, h * 0.5, d * 0.5)), wall))
	parts.append(_box(Vector3(w, h, 0.2), _xform(Vector3(0, h * 0.5, -d * 0.5)), wall))
	parts.append(_box(Vector3(0.2, h, d), _xform(Vector3(w * 0.5, h * 0.5, 0)), wall))
	parts.append(_box(Vector3(0.2, h, d), _xform(Vector3(-w * 0.5, h * 0.5, 0)), wall))

	# 四角立柱
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			parts.append(_box(Vector3(0.26, h, 0.26),
				_xform(Vector3(sx * (w * 0.5 - 0.06), h * 0.5, sz * (d * 0.5 - 0.06))), trim))

	# 横向加固梁
	for level in [1.0, 2.1]:
		parts.append(_box(Vector3(w + 0.08, 0.12, 0.08),
			_xform(Vector3(0, level, d * 0.5 + 0.08)), trim))
		parts.append(_box(Vector3(w + 0.08, 0.12, 0.08),
			_xform(Vector3(0, level, -d * 0.5 - 0.08)), trim))

	# 人字屋顶（两片斜板）
	var roof_len := 3.6
	var slope := 32.0
	parts.append(_box(Vector3(w + 0.8, 0.18, roof_len),
		_xform(Vector3(0, h + 0.75, roof_len * 0.32), Vector3(-slope, 0, 0)), roof))
	parts.append(_box(Vector3(w + 0.8, 0.18, roof_len),
		_xform(Vector3(0, h + 0.75, -roof_len * 0.32), Vector3(slope, 0, 0)), roof))

	# 门（正面 +Z）
	parts.append(_box(Vector3(1.1, 2.1, 0.1), _xform(Vector3(-1.4, 1.05, d * 0.5 + 0.06)), trim))

	# 门廊：两根柱 + 一片顶棚
	parts.append(_box(Vector3(2.6, 0.12, 1.3),
		_xform(Vector3(-1.4, 2.4, d * 0.5 + 0.65), Vector3(-10, 0, 0)), roof))
	parts.append(_cylinder(0.07, 2.3, _xform(Vector3(-2.45, 1.15, d * 0.5 + 1.1)), trim, 6))
	parts.append(_cylinder(0.07, 2.3, _xform(Vector3(-0.35, 1.15, d * 0.5 + 1.1)), trim, 6))

	# 窗框与窗台
	parts.append(_box(Vector3(1.2, 0.12, 0.3), _xform(Vector3(1.4, 1.55, d * 0.5 + 0.1)), trim))
	parts.append(_box(Vector3(1.2, 0.12, 0.3), _xform(Vector3(-1.4, 1.55, -d * 0.5 - 0.1)), trim))

	# 烟囱
	parts.append(_box(Vector3(0.55, 1.5, 0.55), _xform(Vector3(w * 0.28, h + 1.4, -0.8)), roof))

	return merge(parts)


## 窗玻璃（自发光暖光），单独一张网格便于用不同材质。
static func make_cabin_windows() -> ArrayMesh:
	var glass := Color(1.0, 0.72, 0.38)
	var parts: Array = []
	# 玻璃要贴在墙体外面（墙厚 0.2，外表面在 ±2.6），否则会被墙挡住
	parts.append(_box(Vector3(1.0, 0.9, 0.06), _xform(Vector3(1.4, 1.62, 2.63)), glass))
	parts.append(_box(Vector3(1.0, 0.9, 0.06), _xform(Vector3(-1.4, 1.62, -2.63)), glass))
	return merge(parts)


## 物资棚：更小的木屋，单坡屋顶。
static func make_supply_shed() -> ArrayMesh:
	var wood := Color(0.38, 0.3, 0.22)
	var roof := Color(0.22, 0.2, 0.19)
	var parts: Array = []
	parts.append(_box(Vector3(3.0, 2.4, 2.4), _xform(Vector3(0, 1.2, 0)), wood))
	parts.append(_box(Vector3(3.4, 0.14, 2.9), _xform(Vector3(0, 2.55, 0.1), Vector3(-12, 0, 0)), roof))
	# 损坏的门锁
	parts.append(_box(Vector3(0.12, 0.34, 0.12), _xform(Vector3(0.9, 1.3, 1.24)), Color(0.5, 0.44, 0.28)))
	return merge(parts)


## 发电机：机体 + 排气管 + 散热片。
static func make_generator() -> ArrayMesh:
	var body := Color(0.32, 0.34, 0.36)
	var dark := Color(0.2, 0.21, 0.23)
	var parts: Array = []
	parts.append(_box(Vector3(1.5, 0.9, 1.0), _xform(Vector3(0, 0.45, 0)), body))
	parts.append(_cylinder(0.34, 1.0, _xform(Vector3(0.45, 0.9, 0), Vector3(0, 0, 90)), dark, 10))
	parts.append(_cylinder(0.11, 0.8, _xform(Vector3(-0.5, 1.25, -0.3)), Color(0.3, 0.3, 0.31), 8))
	# 散热片
	for i in 5:
		parts.append(_box(Vector3(0.06, 0.6, 1.02), _xform(Vector3(-0.6 + i * 0.14, 0.5, 0)), dark))
	# 底座
	parts.append(_box(Vector3(1.7, 0.12, 1.2), _xform(Vector3(0, 0.06, 0)), dark))
	return merge(parts)


## 训练靶：木桩 + 圆靶。
static func make_target() -> ArrayMesh:
	var post := Color(0.4, 0.3, 0.2)
	var ring := Color(0.55, 0.2, 0.18)
	var parts: Array = []
	parts.append(_cylinder(0.07, 1.5, _xform(Vector3(0, 0.75, 0)), post, 6))
	parts.append(_cylinder(0.42, 0.08, _xform(Vector3(0, 1.35, 0), Vector3(90, 0, 0)), ring, 12))
	parts.append(_cylinder(0.22, 0.09, _xform(Vector3(0, 1.35, 0.03), Vector3(90, 0, 0)), Color(0.82, 0.78, 0.7), 12))
	return merge(parts)


## 木柴堆：交叉码放的圆木。
static func make_woodpile() -> ArrayMesh:
	var wood := Color(0.43, 0.32, 0.21)
	var parts: Array = []
	for row in 3:
		for i in 4 - row:
			var x := (float(i) - float(3 - row) * 0.5) * 0.36
			var y := 0.17 + float(row) * 0.3
			parts.append(_cylinder(0.16, 1.2, _xform(Vector3(x, y, 0), Vector3(0, 0, 90)), wood, 8))
	return merge(parts)


## 帐篷：三棱柱帆布 + 门帘 + 脊杆 + 前方支柱。
static func make_tent() -> ArrayMesh:
	var canvas := Color(0.3, 0.33, 0.25)
	var pole := Color(0.36, 0.27, 0.19)
	var parts: Array = []
	parts.append(_prism(Vector3(2.4, 1.55, 2.2), _xform(Vector3(0, 0.78, 0), Vector3(0, 90, 0)), canvas))
	# 门帘：深色三角面，贴在入口一侧
	parts.append(_prism(Vector3(1.0, 1.2, 0.06), _xform(Vector3(0, 0.6, 1.22), Vector3(0, 90, 0)), Color(0.15, 0.15, 0.12)))
	# 脊杆
	parts.append(_cylinder(0.05, 2.3, _xform(Vector3(0, 1.53, 0), Vector3(0, 0, 90)), pole, 5))
	# 前方支柱与地布
	parts.append(_cylinder(0.05, 1.95, _xform(Vector3(0, 0.98, 1.16)), pole, 5))
	parts.append(_box(Vector3(0.9, 0.05, 1.0), _xform(Vector3(0, 0.04, 1.45)), pole.darkened(0.12)))
	# 两端的捆绳桩
	parts.append(_cylinder(0.04, 0.5, _xform(Vector3(-1.15, 0.25, 1.3)), pole.darkened(0.05), 5))
	parts.append(_cylinder(0.04, 0.5, _xform(Vector3(1.15, 0.25, 1.3)), pole.darkened(0.05), 5))
	return merge(parts)


## 灯柱：木杆 + 提灯外壳（灯罩单独用自发光材质）。
static func make_lantern_post() -> ArrayMesh:
	var wood := Color(0.34, 0.26, 0.18)
	var metal := Color(0.22, 0.2, 0.17)
	var parts: Array = []
	parts.append(_cylinder(0.07, 2.3, _xform(Vector3(0, 1.15, 0)), wood, 6))
	parts.append(_box(Vector3(0.3, 0.34, 0.3), _xform(Vector3(0.2, 2.2, 0)), metal))
	parts.append(_cone(0.26, 0.2, _xform(Vector3(0.2, 2.45, 0)), metal.lightened(0.05), 6))
	parts.append(_box(Vector3(0.34, 0.05, 0.05), _xform(Vector3(0.09, 2.4, 0)), metal))
	return merge(parts)


## 提灯灯罩（单独一张网格，用自发光材质渲染）。
static func make_lantern_glass() -> ArrayMesh:
	return merge([_box(Vector3(0.24, 0.26, 0.24), _xform(Vector3(0.2, 2.2, 0)), Color(1, 1, 1))])


## 木桶：桶身 + 两道铁箍。
static func make_barrel() -> ArrayMesh:
	var wood := Color(0.4, 0.3, 0.2)
	var band := Color(0.24, 0.23, 0.21)
	var parts: Array = []
	parts.append(_cylinder(0.34, 0.88, _xform(Vector3(0, 0.44, 0)), wood, 10))
	parts.append(_cylinder(0.36, 0.07, _xform(Vector3(0, 0.2, 0)), band, 10))
	parts.append(_cylinder(0.36, 0.07, _xform(Vector3(0, 0.68, 0)), band, 10))
	return merge(parts)


## 营火：石圈 + 交叠的柴火。
static func make_campfire_stones() -> ArrayMesh:
	var parts: Array = []
	for i in 9:
		var angle := TAU * float(i) / 9.0
		var pos := Vector3(cos(angle) * 0.78, 0.1, sin(angle) * 0.78)
		var tint := Color(0.4, 0.4, 0.38).lerp(Color(0.48, 0.46, 0.43), float(i % 3) / 3.0)
		parts.append(_sphere(0.22, _xform(pos, Vector3(0, i * 40.0, 0), Vector3(1.0, 0.75, 1.0)), tint, 6))
	return merge(parts)


static func make_campfire_logs() -> ArrayMesh:
	var wood := Color(0.32, 0.24, 0.17)
	var parts: Array = []
	parts.append(_cylinder(0.11, 1.1, _xform(Vector3(0, 0.18, 0), Vector3(0, 0, 90)), wood, 6))
	parts.append(_cylinder(0.11, 1.1, _xform(Vector3(0, 0.2, 0), Vector3(0, 70, 78)), wood, 6))
	parts.append(_cylinder(0.1, 1.0, _xform(Vector3(0.04, 0.16, -0.06), Vector3(0, 140, 96)), wood.darkened(0.1), 6))
	return merge(parts)


## 倒木：横卧在林地里的枯木。seed 变化时长度、断面与断枝位置随之变化。
static func make_fallen_log(seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 6060

	var bark := Color(0.29, 0.21, 0.15)
	var parts: Array = []
	var length := rng.randf_range(4.6, 7.2)
	var radius := rng.randf_range(0.46, 0.66)

	parts.append(_cylinder(radius, length, _xform(Vector3(0, radius, 0), Vector3(0, 0, 90)), bark, 10))
	# 断面
	parts.append(_cylinder(radius * 0.82, 0.12,
		_xform(Vector3(length * 0.5, radius, 0), Vector3(0, 0, 90)), Color(0.55, 0.46, 0.33), 10))
	# 断枝
	for i in 2:
		var offset := rng.randf_range(-length * 0.3, length * 0.3)
		parts.append(_cylinder(0.09, rng.randf_range(0.8, 1.3),
			_xform(Vector3(offset, radius + 0.3, 0.2), Vector3(rng.randf_range(40.0, 75.0), 0, 0)),
			bark.darkened(0.12), 6))
	return merge(parts)


## 路牌：立柱 + 指向木牌。
static func make_signpost() -> ArrayMesh:
	var wood := Color(0.42, 0.33, 0.23)
	var parts: Array = []
	parts.append(_cylinder(0.09, 1.9, _xform(Vector3(0, 0.95, 0)), wood, 6))
	parts.append(_box(Vector3(1.5, 0.34, 0.08), _xform(Vector3(0.55, 1.65, 0)), wood.lightened(0.1)))
	parts.append(_box(Vector3(1.1, 0.22, 0.07), _xform(Vector3(-0.4, 1.3, 0.02), Vector3(0, 0, -6)), wood.lightened(0.16)))
	return merge(parts)


## 物资箱（木条拼接），用于溪边箱子。
static func make_supply_crate() -> ArrayMesh:
	var wood := Color(0.45, 0.34, 0.22)
	var edge := Color(0.33, 0.24, 0.16)
	var parts: Array = []
	parts.append(_box(Vector3(0.78, 0.62, 0.78), _xform(Vector3(0, 0.31, 0)), wood))
	# 四条竖向加固条
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			parts.append(_box(Vector3(0.1, 0.66, 0.1), _xform(Vector3(sx * 0.36, 0.31, sz * 0.36)), edge))
	parts.append(_box(Vector3(0.84, 0.08, 0.84), _xform(Vector3(0, 0.63, 0)), edge))
	return merge(parts)


## 营地无线电：机体 + 天线 + 旋钮。
static func make_radio() -> ArrayMesh:
	var shell := Color(0.3, 0.28, 0.24)
	var metal := Color(0.5, 0.48, 0.42)
	var parts: Array = []
	parts.append(_box(Vector3(0.58, 0.38, 0.4), _xform(Vector3(0, 0.19, 0)), shell))
	parts.append(_cylinder(0.015, 0.8, _xform(Vector3(0.24, 0.74, -0.1), Vector3(0, 0, 14)), metal, 5))
	parts.append(_cylinder(0.07, 0.04, _xform(Vector3(-0.16, 0.2, 0.21), Vector3(90, 0, 0)), Color(0.6, 0.5, 0.3), 10))
	parts.append(_box(Vector3(0.3, 0.16, 0.03), _xform(Vector3(0.08, 0.24, 0.21)), Color(0.14, 0.16, 0.15)))
	return merge(parts)


## 按名称取道具网格，供可交互物脚本使用。
##
## 这是 §4.1 里 `make_prop` 接缝的**唯一真相源**：16 个道具键都在这里注册。
## 营地装配处原本直接调 `make_cabin()` 这类函数（`direct` 接缝），
## 那样运行时没有字符串键可查，管线产的 GLB 接不上——补齐注册表就是为了消掉这个缺口。
##
## **两级取网格**（和 `ChunkedWorld.mesh_for()` 同一套路）：
##
## 1. 先查 `AssetLibrary`——管线产的 GLB（M3-3 的道具部分做完后，营地里
##    看到的就是它）；
## 2. 查不到才回退到下面的程序化网格——管线没跑过时现有玩法不受影响。
##
## 两版的几何是**逐顶点一致**的（`tools/forest_generator/tests/test_prop_parity.py`
## 盯着这件事），所以切换时画面不会变。
static func make_prop(prop_name: StringName) -> Mesh:
	var generated := AssetLibrary.mesh_for(String(prop_name))
	if generated != null:
		return generated
	match prop_name:
		&"crate":
			return make_supply_crate()
		&"radio":
			return make_radio()
		&"campfire_stones":
			return make_campfire_stones()
		&"campfire_logs":
			return make_campfire_logs()
		&"generator":
			return make_generator()
		&"signpost":
			return make_signpost()
		&"woodpile":
			return make_woodpile()
		&"tent":
			return make_tent()
		&"lantern_post":
			return make_lantern_post()
		&"barrel":
			return make_barrel()
		&"grass_tuft":
			return make_grass_tuft(Color(0.26, 0.36, 0.16))
		&"cabin":
			return make_cabin()
		&"cabin_windows":
			return make_cabin_windows()
		&"supply_shed":
			return make_supply_shed()
		&"target":
			return make_target()
		&"lantern_glass":
			return make_lantern_glass()
	return null


# ------------------------------------------------------------------ 异常守护者

## 异常守护者的躯干：高瘦的人形，轮廓与林狼完全不同。
##
## 配色一律用乘系数，不用 Color.lightened()：lightened() 是往白色混，
## 混完饱和度被冲掉，深灰绿立刻变成一块灰砖。
static func make_guardian_body(body_color: Color) -> ArrayMesh:
	var parts: Array = []
	var dark := body_color * 0.85
	var limb := body_color * 0.92

	# 躯干：上窄下宽的反锥
	parts.append(_taper(0.30, 0.44, 1.45, _xform(Vector3(0.0, 1.42, 0.0)), body_color, 8))
	# 肩
	parts.append(_box(Vector3(0.94, 0.20, 0.32), _xform(Vector3(0.0, 2.04, 0.0)), limb))
	# 头：略微前倾，像在盯着什么东西
	parts.append(_box(Vector3(0.34, 0.40, 0.32),
		_xform(Vector3(0.0, 2.38, -0.04), Vector3(8, 0, 0)), body_color * 0.88))
	# 手臂：贴身下垂
	parts.append(_cylinder(0.085, 1.20, _xform(Vector3(-0.52, 1.44, 0.0)), limb, 6))
	parts.append(_cylinder(0.085, 1.20, _xform(Vector3(0.52, 1.44, 0.0)), limb, 6))
	# 腿
	parts.append(_cylinder(0.125, 1.18, _xform(Vector3(-0.19, 0.59, 0.0)), dark, 6))
	parts.append(_cylinder(0.125, 1.18, _xform(Vector3(0.19, 0.59, 0.0)), dark, 6))
	return merge(parts)


## 异常守护者背上的结晶簇。弱点就在这里，用自发光材质单独渲染。
##
## Godot 的前方是 -Z，背面是 +Z，所以结晶挂在 +Z 一侧。
## 结晶根部在 y ≈ 1.62，高于 weak_point_height，保证弱点判定落在它身上。
static func make_guardian_crystal() -> ArrayMesh:
	var parts: Array = []
	var c := Color(0.40, 0.76, 0.82)
	var c_dark := c * 0.72

	# 三根长短不一的棱柱，斜插在背上
	parts.append(_prism(Vector3(0.13, 0.52, 0.11),
		_xform(Vector3(-0.13, 1.82, 0.30), Vector3(-16, 0, 10)), c))
	parts.append(_prism(Vector3(0.15, 0.70, 0.12),
		_xform(Vector3(0.02, 1.88, 0.33), Vector3(-12, 0, -3)), c))
	parts.append(_prism(Vector3(0.10, 0.38, 0.09),
		_xform(Vector3(0.15, 1.72, 0.28), Vector3(-20, 0, 14)), c_dark))
	# 根部一圈暗色结晶座，把棱柱和躯干连起来
	parts.append(_sphere(0.19, _xform(Vector3(0.0, 1.62, 0.26)), c_dark, 6))
	return merge(parts)


# ------------------------------------------------------------------ 猎人营地遗址

## 倒塌的帐篷骨架。只剩下两根撑杆和一块塌在地上的布。
static func make_collapsed_tent() -> ArrayMesh:
	var parts: Array = []
	var pole := Color(0.32, 0.26, 0.18)
	var canvas := Color(0.26, 0.24, 0.19)

	# 两根斜撑的主杆
	parts.append(_cylinder(0.045, 1.9, _xform(Vector3(-0.5, 0.42, 0.0), Vector3(0, 0, 62)), pole, 5))
	parts.append(_cylinder(0.045, 1.9, _xform(Vector3(0.5, 0.42, 0.0), Vector3(0, 0, -58)), pole, 5))
	# 掉在地上的断杆
	parts.append(_cylinder(0.04, 1.5, _xform(Vector3(0.15, 0.05, 0.35), Vector3(90, 20, 0)), pole, 5))
	# 塌下来的布幔
	parts.append(_box(Vector3(1.25, 0.05, 0.95),
		_xform(Vector3(0.1, 0.12, 0.1), Vector3(-18, 12, 0)), canvas))
	return merge(parts)


## 翻倒的捕兽夹。爪子还张着，弹簧已经锈了。
static func make_trap() -> ArrayMesh:
	var parts: Array = []
	var iron := Color(0.26, 0.25, 0.23)
	var rust := Color(0.34, 0.22, 0.14)

	parts.append(_box(Vector3(0.42, 0.04, 0.42), _xform(Vector3(0.0, 0.02, 0.0)), rust))
	parts.append(_prism(Vector3(0.06, 0.34, 0.30),
		_xform(Vector3(-0.13, 0.16, 0.0), Vector3(0, 0, 26)), iron))
	parts.append(_prism(Vector3(0.06, 0.34, 0.30),
		_xform(Vector3(0.13, 0.16, 0.0), Vector3(0, 0, -26)), iron))
	parts.append(_cylinder(0.035, 0.22,
		_xform(Vector3(0.0, 0.10, -0.12), Vector3(90, 0, 0)), iron, 6))
	return merge(parts)


## 熄灭已久的火塘。石圈还在，中间只剩一层灰。
static func make_dead_campfire() -> ArrayMesh:
	var parts: Array = []
	var stone := Color(0.34, 0.32, 0.29)
	var ash := Color(0.24, 0.22, 0.21)
	var charred := Color(0.16, 0.13, 0.12)

	for i in 7:
		var angle := TAU * float(i) / 7.0
		parts.append(_sphere(0.14,
			_xform(Vector3(cos(angle) * 0.42, 0.06, sin(angle) * 0.42), Vector3.ZERO,
				Vector3(1.0, 0.75, 1.0)), stone, 6))
	parts.append(_sphere(0.30,
		_xform(Vector3(0.0, 0.03, 0.0), Vector3.ZERO, Vector3(1.0, 0.22, 1.0)), ash, 7))
	parts.append(_cylinder(0.045, 0.5,
		_xform(Vector3(0.05, 0.06, 0.02), Vector3(0, 24, 86)), charred, 5))
	parts.append(_cylinder(0.04, 0.42,
		_xform(Vector3(-0.06, 0.05, -0.04), Vector3(0, -40, 78)), charred, 5))
	return merge(parts)


## 丢下的背包。盖子没扣严。
static func make_backpack() -> ArrayMesh:
	var parts: Array = []
	var leather := Color(0.30, 0.21, 0.14)
	var strap := Color(0.20, 0.15, 0.10)

	parts.append(_box(Vector3(0.34, 0.42, 0.24), _xform(Vector3(0.0, 0.21, 0.0)), leather))
	parts.append(_box(Vector3(0.35, 0.10, 0.26),
		_xform(Vector3(0.0, 0.44, 0.01), Vector3(-8, 0, 0)), leather * 1.15))
	parts.append(_box(Vector3(0.05, 0.34, 0.03), _xform(Vector3(-0.09, 0.24, -0.13)), strap))
	parts.append(_box(Vector3(0.05, 0.34, 0.03), _xform(Vector3(0.09, 0.24, -0.13)), strap))
	return merge(parts)


## 插在地上的标箭。猎人用它标记走过的路。
static func make_marker_arrow() -> ArrayMesh:
	var parts: Array = []
	var shaft := Color(0.28, 0.19, 0.11)
	var feather := Color(0.52, 0.22, 0.14)

	parts.append(_cylinder(0.018, 0.72, _xform(Vector3(0.0, 0.36, 0.0)), shaft, 5))
	parts.append(_box(Vector3(0.09, 0.14, 0.02), _xform(Vector3(0.0, 0.62, 0.0)), feather))
	return merge(parts)


# ------------------------------------------------------------------ 溪流

## 溪流里的踩石。猎人铺的过河通路，涨水时会没顶。
##
## 是一块齐平的石板：底面坐在河床 -1.15，顶面在 -0.42，
## 平常水面 -0.94 时露出 0.52 m，涨水到 +0.15 时整个没顶。
static func make_stepping_stone(seed_value: int = 0) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value if seed_value != 0 else 3311

	var parts: Array = []
	var stone := Color(0.33, 0.31, 0.28)
	var wet := stone * 0.78

	parts.append(_box(Vector3(0.62, 0.72, 0.54),
		_xform(Vector3(0.0, 0.0, 0.0), Vector3(0.0, rng.randf_range(-18.0, 18.0), 0.0)), stone))
	# 泡在水里的那一截，颜色更深
	parts.append(_box(Vector3(0.58, 0.30, 0.50),
		_xform(Vector3(0.0, -0.21, 0.0)), wet))
	return merge(parts)


## 夜间发光植物：顶端结着发光花苞的一丛芽。
##
## 整个网格都是自发光材质，茎和花苞一起亮。
## 这只在夜里出现，白天事件根本不触发，所以不用区分茎与苞。
static func make_glow_sprout() -> ArrayMesh:
	var parts: Array = []
	var bud := Color(0.50, 0.84, 0.88)

	parts.append(_sphere(0.050, _xform(Vector3(0.0, 0.18, 0.0)), bud, 6))
	parts.append(_sphere(0.035, _xform(Vector3(-0.05, 0.12, 0.01)), bud * 0.85, 5))
	parts.append(_sphere(0.032, _xform(Vector3(0.05, 0.11, -0.02)), bud * 0.85, 5))
	parts.append(_cylinder(0.010, 0.16, _xform(Vector3(0.0, 0.06, 0.0)), bud * 0.45, 4))
	return merge(parts)
