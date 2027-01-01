class_name SkyRidge
extends Node3D
## 远景天际线：雾墙之外的一圈低模山脊剪影。
##
## **为什么要有它**：世界的可见距离被距离雾封死（`fog_depth_end` 晴天 420 m），
## 雾之外什么都没有，地平线是一堵平的白墙，画面没有纵深层次。
## 这一圈山脊就是那堵墙后面本该有的东西：它比雾略深、轮廓不规则，
## 玩家一眼能看出「远处有山」，而不是「世界被吃掉了」。
##
## **为什么半径是 450 m**：相机的远裁剪面是 500 m（player.tscn 里两台相机都是），
## 再远就整个被裁掉；而雾墙在 420 m。450 m 正好骑在雾墙上——
## 山脚被雾吃掉一点，山脊露在雾外，形成「隔着雾看远山」的效果。
##
## **为什么 y 也跟着玩家**：远景要像天空盒一样挂在天上。
## 只跟 x/z 的话，玩家爬上三十多米高的山坡时，剪影相对地面会沉下去，
## 在屏幕上看起来就是山「长高」了。跟着 y，剪影在屏幕上的位置永远不变。
##
## **为什么不用 StandardMaterial3D**：标准材质会被环境雾整圈糊成雾色，
## 剪影就没了；自定义着色器自己算雾的混合比例，才能做出
## 「山脚更实、山顶更淡」这种隔着雾看远山的层次。
##
## **实测（Godot 4.6，Forward+）**：环境距离雾**会**作用到自定义
## `ShaderMaterial`——把 `fog_light_color` 改成红色，山脊整圈变红。
## 山脊在 450 m，雾墙在 420 m，雾量是 100%，不处理的话整圈山脊等于
## 一圈雾色，剪影彻底消失（实测见 `game/tests/probe_ridge.tscn`）。
## 所以材质开了 `fog_disabled`：**不跟环境雾掺和**，浓淡只由
## `haze_amount` / `top_lighten` 决定，雾墙的颜色变化由 `set_tone` 传进来。

## 环半径（米）。见文件头：卡在远裁剪面 500 m 与雾墙 420 m 之间。
const RADIUS := 450.0

## 环的分段数。96 段 = 192 个三角形，够圆也够便宜。
const SEGMENTS := 96

## 山脊顶的高度区间（米，相对本节点原点）。
const MIN_HEIGHT := 30.0
const MAX_HEIGHT := 110.0

## 环的底沿落在原点的哪个高度（米）。
##
## **必须压到地平线以下很深**：玩家能从雾墙与地面的接缝处看穿出去，
## 山脚只要贴近地面就会露出「雾从山脚和地面之间穿过去」的一条缝。
const BASE_DEPTH := -80.0

## 山脊形状的固定种子。
##
## **必须是确定性的**：天际线是玩家辨方向的参照物之一，
## 每次进游戏都换一座山，参照就没了；随机数也不能用，
## 它会逐帧变，剪影会抖。
const RIDGE_SEED := 41527

## 采样噪声用的环半径（噪声空间单位）。
##
## 在噪声空间里绕圈取样，首尾天然接得上，接缝处不需要特殊处理。
## 大山与高频起伏用不同的环半径，二者的特征尺寸自然拉开。
const MACRO_LOOP_RADIUS := 2.0
const DETAIL_LOOP_RADIUS := 10.0

## 低通滤波的遍数。每遍把每个采样点往邻居拉一点，
## 尖刺状的白噪声轮廓会变成连续的山势。
const SMOOTHING_PASSES := 3

## 着色器源码。写在代码里而不是单独的 .gdshader 文件：
## 这个材质只有一个使用者，跟脚本放在一起省得两边对不上。
const SHADER_SOURCE := """shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque, shadows_disabled, fog_disabled;

// 山体基色：冷蓝灰。要比雾色深，剪影才看得出来。
// **不带 source_color 标记**：颜色一律由脚本按 sRGB 转成线性再传进来，
// 免得引擎和脚本各转一次、颜色对不上。
uniform vec3 ridge_color = vec3(0.0733, 0.1065, 0.1475);
// 雾色。与环境的 fog_light_color 对齐，剪影才能和雾墙接得上。
uniform vec3 haze_color = vec3(0.2632, 0.3185, 0.3419);
// 整体往雾色里混的比例（0~1）。剪影太实会像贴纸，太虚会消失。
uniform float haze_amount : hint_range(0.0, 1.0) = 0.35;
// 越往上越往雾色靠的比例：山脚是实的，山顶化进雾里。
uniform float top_lighten : hint_range(0.0, 1.0) = 0.85;

varying float ridge_h;

void vertex() {
	// 顶点色里存的是归一化高度（底 0、顶 1）。
	ridge_h = COLOR.r;
}

void fragment() {
	vec3 body = mix(ridge_color, haze_color, ridge_h * top_lighten);
	ALBEDO = mix(body, haze_color, haze_amount);
	// **不要写 ALPHA**：写了 ALPHA 的材质会被引擎丢进透明通道，
	// 颜色链路和深度写入都跟着变（实测：同样的 ALBEDO，
	// 写 ALPHA 的一块方块直接看不见）。
	// 不透明材质本来就不需要写 ALPHA。
}
"""

## 山体基色（冷蓝灰）。对外可改，改完调用 `set_tone` 生效。
## 这里存的是**显示用的 sRGB 颜色**，送进着色器前会转成线性。
var ridge_color := Color(0.30, 0.36, 0.42)
## 雾色。应当与环境当前的 `fog_light_color` 一致。
var haze_color := Color(0.55, 0.60, 0.62)
## 整体往雾色里混的比例（0~1）。
var haze_amount := 0.35
## 越往上越往雾色靠的比例（0~1）。
var top_lighten := 0.85

var _mesh_instance: MeshInstance3D = null
var _material: ShaderMaterial = null
var _player: Node3D = null


func _ready() -> void:
	add_to_group(&"sky_ridge")
	build()


## 建网格与材质。
##
## 单独暴露出来是为了让人能**改完参数重建**，
## 而不是只能在 `_ready()` 里被动接受第一次的结果。
func build() -> void:
	var heights := _build_heights()
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()

	for i in SEGMENTS:
		var angle := TAU * float(i) / float(SEGMENTS)
		var direction := Vector3(cos(angle), 0.0, sin(angle))
		var top := direction * RADIUS + Vector3(0.0, heights[i], 0.0)
		var bottom := direction * RADIUS + Vector3(0.0, BASE_DEPTH, 0.0)
		vertices.append(bottom)
		vertices.append(top)
		# 环壁是竖直的，法线朝外即可。材质不受光，法线只是留个正确的形状数据。
		normals.append(direction)
		normals.append(direction)
		# 顶点色存归一化高度：底 0、顶 1，着色器拿它做垂直渐变。
		colors.append(Color(0.0, 0.0, 0.0, 1.0))
		colors.append(Color(1.0, 1.0, 1.0, 1.0))

	for i in SEGMENTS:
		var next := (i + 1) % SEGMENTS
		var bottom_i := i * 2
		var top_i := bottom_i + 1
		var bottom_next := next * 2
		var top_next := bottom_next + 1
		indices.append_array([bottom_i, top_i, bottom_next, top_i, top_next, bottom_next])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	_material = ShaderMaterial.new()
	var shader := Shader.new()
	shader.code = SHADER_SOURCE
	_material.shader = shader

	if _mesh_instance == null:
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "RidgeMesh"
		# 山脊不投影：它在雾墙之外，投影对画面没有意义，
		# 还会白白占掉一次阴影 pass。
		_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_mesh_instance)
	_mesh_instance.mesh = mesh
	_mesh_instance.material_override = _material

	_apply_tone()


## 改天际线的色调。由 `TimeOfDay` 在天气/昼夜变化时调用。
##
## **参数名是约定**：`TimeOfDay` 会按这个签名调它。
func set_tone(ridge: Color, haze: Color, haze_amount: float) -> void:
	ridge_color = ridge
	haze_color = haze
	self.haze_amount = clampf(haze_amount, 0.0, 1.0)
	_apply_tone()


## 跟着玩家走。
##
## 山脊相当于天空盒式的远景：玩家走到哪，它就跟到哪，
## 距离恒为 450 m。找不到玩家（比如玩家节点比它晚出生）就先留在原点。
func _process(_delta: float) -> void:
	var player := _resolve_player()
	if player == null:
		return
	global_position = player.global_position


func _resolve_player() -> Node3D:
	if _player != null and is_instance_valid(_player):
		return _player
	if not is_inside_tree():
		return null
	_player = get_tree().get_first_node_in_group(&"player") as Node3D
	return _player


func _apply_tone() -> void:
	if _material == null:
		return
	# 着色器里的颜色是线性空间。统一在这里转一次，
	# 免得「引擎转一次、脚本再转一次」把颜色洗白。
	_material.set_shader_parameter(&"ridge_color", ridge_color.srgb_to_linear())
	_material.set_shader_parameter(&"haze_color", haze_color.srgb_to_linear())
	_material.set_shader_parameter(&"haze_amount", haze_amount)
	_material.set_shader_parameter(&"top_lighten", top_lighten)


## 算出每一段的山脊顶高度（米）。
##
## 做法是两层噪声：低频的大山定主轮廓，高频只做点缀，
## 再整体低通一遍把尖刺磨掉，最后归一化到固定的高度区间。
func _build_heights() -> PackedFloat32Array:
	var macro := _make_noise(RIDGE_SEED, 0.25)
	var detail := _make_noise(RIDGE_SEED + 977, 0.38)

	var heights := PackedFloat32Array()
	heights.resize(SEGMENTS)
	for i in SEGMENTS:
		var angle := TAU * float(i) / float(SEGMENTS)
		var loop := Vector2(cos(angle), sin(angle))
		var big := macro.get_noise_2d(loop.x * MACRO_LOOP_RADIUS, loop.y * MACRO_LOOP_RADIUS)
		var small := detail.get_noise_2d(loop.x * DETAIL_LOOP_RADIUS, loop.y * DETAIL_LOOP_RADIUS)
		heights[i] = big * 0.85 + small * 0.15

	# 低通：相邻三点加权平均，轮廓连续，不会出现白噪声式的尖刺。
	for _pass in SMOOTHING_PASSES:
		var smoothed := heights.duplicate()
		for i in SEGMENTS:
			var previous := heights[(i - 1 + SEGMENTS) % SEGMENTS]
			var following := heights[(i + 1) % SEGMENTS]
			smoothed[i] = (previous + heights[i] * 2.0 + following) * 0.25
		heights = smoothed

	return _normalize(heights, MIN_HEIGHT, MAX_HEIGHT)


func _make_noise(seed_value: int, frequency: float) -> FastNoiseLite:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 2
	noise.frequency = frequency
	return noise


## 把一组数值线性映射到 [low, high]。
##
## **为什么要归一化**：滤波之后轮廓的高低差会被磨小，
## 不重新拉满的话山脊会矮成一道矮墙，天际线就没了层次。
func _normalize(values: PackedFloat32Array, low: float, high: float) -> PackedFloat32Array:
	var minimum := INF
	var maximum := -INF
	for value in values:
		minimum = minf(minimum, value)
		maximum = maxf(maximum, value)
	var span := maximum - minimum
	var result := PackedFloat32Array()
	result.resize(values.size())
	for i in values.size():
		if span <= 0.0001:
			result[i] = (low + high) * 0.5
		else:
			result[i] = lerpf(low, high, (values[i] - minimum) / span)
	return result
