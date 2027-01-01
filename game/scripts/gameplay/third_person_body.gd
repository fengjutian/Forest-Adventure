class_name ThirdPersonBody
extends Node3D
## 第三人称角色：拆件网格 + 程序化步态。
##
## 没有骨骼动画。灰盒阶段的四肢是刚性盒体，绕肩 / 髋关节摆动就足够读出「在走」：
## 速度决定摆幅和频率，蹲下整体压缩，离地时收腿。
##
## 真正的手脚 IK、转身过渡和上台阶动画要等正式角色资产——用代码硬凑只会更假。

const SHOULDER_HEIGHT := 1.38
const SHOULDER_X := 0.20
const HIP_HEIGHT := 0.95
const HIP_X := 0.085
## 蹲下时整体沿 Y 压缩的比例（与第一人称身体的压缩口径一致）。
const CROUCH_SCALE := 0.72
## 每米/秒对应的步频（弧度）。
const STRIDE_RATE := 1.8
## 迈步时髋部最大摆幅（弧度）。
const HIP_SWING := 0.55
## 手臂摆幅相对髋部的比例：手臂比腿省力，摆得少。
const ARM_RATIO := 0.7

## 四种材质：粗糙度不同，高光才分得开。
##
## 只有一张材质时，布料 / 皮革 / 皮肤全靠颜色区分，高光同一个值，像整块塑料。
## 金属是第四种：皮革和布料再怎么做都反不出硬高光，身上得有一处真正反光的东西。
const CLOTH_ROUGHNESS := 0.95
const LEATHER_ROUGHNESS := 0.55
const SKIN_ROUGHNESS := 0.72
const METAL_ROUGHNESS := 0.35

## --- 分色：别让角色缩成一坨棕块 ---
##
## 顶点色负责固有色，这里再乘一层**色温与明度偏移**，把四类材质分开：
## 布料压暗偏冷、皮革提暖、皮肤最暖、金属是冷钢。
##
## **为什么需要它**：森林背景是绿的、地上的道具是棕的，角色再穿一身棕，
## 从背后看就只剩一个剪影——脸、手、装备全糊在一起。
## 偏移只做 10~25%：再大就不是「同一个人的衣服」了。
const CLOTH_TINT := Color(0.74, 0.79, 0.86)
const LEATHER_TINT := Color(1.0, 0.92, 0.79)
const SKIN_TINT := Color(1.0, 0.96, 0.90)
const METAL_TINT := Color(0.90, 0.95, 1.0)

## 角色专用视觉层：轮廓光只照这一层，不会污染世界。
const CHARACTER_LAYER := 2
## 轮廓光的基准参数（松木林）与雾林参数。
const RIM_COLOR := Color(0.58, 0.72, 1.0)
const RIM_ENERGY := 0.8
## 雾林里主光进不来，轮廓光要更冷更强，角色才认得出来。
const FOG_RIM_COLOR := Color(0.48, 0.66, 1.0)
const FOG_RIM_ENERGY := 1.35
## 程序化细节贴图（tools/gen_character_textures.py 生成）。
const TEXTURE_DIR := "res://assets/generated/character"

var _surface_materials: Dictionary = {}
var _bow_material: StandardMaterial3D
var _torso: MeshInstance3D
var _head: MeshInstance3D
var _shoulder_l: Node3D
var _shoulder_r: Node3D
var _hip_l: Node3D
var _hip_r: Node3D
var _held_bow: MeshInstance3D
var _cloak: MeshInstance3D
var _quiver: MeshInstance3D
var _shadow: MeshInstance3D
## 轮廓光：雾林里会变冷变强（见 _update_rim_light）。
var _rim_light: OmniLight3D

var _phase: float = 0.0
var _time: float = 0.0
var _speed: float = 0.0
var _crouching: bool = false
var _grounded: bool = true
## 转身速度（度/秒，带符号）：用来让躯干比腿慢半拍，读起来像「转身」而不是整体旋钮。
var _turn: float = 0.0
## 蓄力/瞄准时把持弓手抬起来，别让弓一直垂在身侧。
var _bow_raised: bool = false


## 管线角色资产（tools/forest_generator/blender/character.py 生成）。
## 存在就用骨骼动画；不存在或加载失败时退回程序化拆件。
const SKELETAL_PATH := "res://assets/generated/character/ranger.glb"

## 脚踝骨骼原点到靴底的垂直距离（Blender 里脚骨 head=0.16，靴底≈0.012）。
const SOLE_DROP := 0.148

## 动画标定：tools/gen_character.py 会把 Blender 量出的「动画设计速度」写进 manifest。
## 运行时拿它当分母算 playback 速率，脚才不会一边播动画一边在地上滑。
const ANIM_SPEEDS_PATH := "res://assets/generated/character/ranger.manifest.json"
## manifest 缺失时的兜底（与当前 GLB 一致，改动画后应更新）
const FALLBACK_ANIM_SPEEDS := {
	"walk": 0.961,
	"run": 2.272,
	"sprint": 2.772,
	"crouch_walk": 1.097,
}

var _anim_speeds: Dictionary = FALLBACK_ANIM_SPEEDS.duplicate()
## manifest 缓存：动画标定与材质槽顺序都在里面。
var _manifest: Dictionary = {}
## 当前脚骨被倾斜到的角度（度）：0 表示平地，测试用
var _foot_tilt_degrees: float = 0.0

var _skeletal: Node3D
var _anim: AnimationPlayer
var _skeleton: Skeleton3D
var _char_mesh: MeshInstance3D
var _world: ChunkedWorld
var _clip: StringName = &""
var _skeletal_ready: bool = false


func _ready() -> void:
	_surface_materials = {
		# 布料的投影比例压到 0.7：织纹一格约 3 cm，屏幕上好几个像素。
		# 比例再高织纹就落到亚像素，mipmap 救不回来——斗篷会变成一层棋盘格。
		&"cloth": _make_surface_material(CLOTH_ROUGHNESS, 0.12, "char_cloth.png", 0.7, CLOTH_TINT),
		&"leather": _make_surface_material(LEATHER_ROUGHNESS, 0.45, "char_leather.png", 1.6, LEATHER_TINT),
		&"skin": _make_surface_material(SKIN_ROUGHNESS, 0.3, "char_skin.png", 3.0, SKIN_TINT),
		&"metal": _make_surface_material(METAL_ROUGHNESS, 0.7, "char_metal.png", 2.4, METAL_TINT),
	}
	_bow_material = _make_surface_material(0.6, 0.4, "char_leather.png", 2.2)

	_build_contact_shadow()
	_build_rim_light()

	if _build_skeletal():
		_skeletal_ready = true
		return

	_build_procedural()


## 程序化兜底：没有管线角色资产时用的拆件网格。
func _build_procedural() -> void:
	_torso = _mesh(PropKit.make_player_torso(), "Torso")
	add_child(_torso)
	_head = _mesh(PropKit.make_player_head(), "HeadMesh")
	add_child(_head)

	_shoulder_l = _pivot("ShoulderL", Vector3(-SHOULDER_X, SHOULDER_HEIGHT, 0.0))
	_shoulder_r = _pivot("ShoulderR", Vector3(SHOULDER_X, SHOULDER_HEIGHT, 0.0))
	_shoulder_l.add_child(_mesh(PropKit.make_player_arm(), "ArmL"))
	_shoulder_r.add_child(_mesh(PropKit.make_player_arm(), "ArmR"))

	_hip_l = _pivot("HipL", Vector3(-HIP_X, HIP_HEIGHT, 0.0))
	_hip_r = _pivot("HipR", Vector3(HIP_X, HIP_HEIGHT, 0.0))
	_hip_l.add_child(_mesh(PropKit.make_player_leg(), "LegL"))
	_hip_r.add_child(_mesh(PropKit.make_player_leg(), "LegR"))

	# 手里的弓：第三人称能看见角色拿着什么，瞄准切第一人称后由视图模型接管
	_held_bow = _mesh(PropKit.make_bow(), "HeldBow")
	_held_bow.material_override = _bow_material
	_held_bow.position = Vector3(0.0, -0.60, 0.03)
	# 弓在网格里是竖着的（沿 Y 展开）；只做一点侧倾与前倾，别让它横躺在身侧
	_held_bow.rotation_degrees = Vector3(-8.0, -18.0, 0.0)
	_shoulder_l.add_child(_held_bow)

	# 剪影配件：斗篷与箭袋。单独成件才能各自轻微摆动。
	_cloak = _mesh(PropKit.make_player_cloak(), "Cloak")
	add_child(_cloak)
	_quiver = _mesh(PropKit.make_player_quiver(), "Quiver")
	add_child(_quiver)


## 加载管线角色：骨骼动画 + 三套材质 + 挂在左手骨骼上的弓。
## 返回是否成功接管。
func _build_skeletal() -> bool:
	if not ResourceLoader.exists(SKELETAL_PATH):
		return false
	var packed := load(SKELETAL_PATH) as PackedScene
	if packed == null:
		GameLog.warn("角色 GLB 加载失败，退回程序化角色", {"path": SKELETAL_PATH})
		return false

	_skeletal = packed.instantiate() as Node3D
	if _skeletal == null:
		return false
	add_child(_skeletal)

	_anim = _find_child_of_type(_skeletal, "AnimationPlayer") as AnimationPlayer
	_skeleton = _find_child_of_type(_skeletal, "Skeleton3D") as Skeleton3D
	_char_mesh = _find_child_of_type(_skeletal, "MeshInstance3D") as MeshInstance3D

	if _char_mesh != null and _char_mesh.mesh != null:
		_apply_surface_materials(_char_mesh)
		_char_mesh.layers = 1 | CHARACTER_LAYER

	if _anim != null:
		for clip in ["idle", "walk", "run", "sprint", "crouch_walk", "crouch", "aim"]:
			var animation := _anim.get_animation(clip)
			if animation != null:
				animation.loop_mode = Animation.LOOP_LINEAR
		_play(&"idle", 0.0)

	_load_animation_speeds()
	_attach_held_bow()
	GameLog.info("使用管线角色资产", {
		"path": SKELETAL_PATH,
		"bones": _skeleton.get_bone_count() if _skeleton != null else 0,
	})
	return true


## 给角色的每个 surface 换上对应的运行时材质。
##
## **按材质名换，不按下标换**。Blender 里 join 出来的材质槽顺序取决于
## 「哪个部件先出现」，部件表一改顺序就变；按下标换，皮革和皮肤会互换
## （脸上的材质变成皮革的粗糙度，身上的皮件变成皮肤的粗糙度）。
## 名字取自 GLB 里的材质名（char_cloth / char_leather / …），
## manifest 里另存了一份，作为导入器丢掉名字时的兜底。
func _apply_surface_materials(mesh_instance: MeshInstance3D) -> void:
	var mesh := mesh_instance.mesh
	var fallback := _manifest_materials()
	var unmatched: Array[String] = []
	for index in mesh.get_surface_count():
		var kind := _surface_kind(mesh, index, fallback)
		if kind.is_empty():
			unmatched.append(str(index))
			continue
		var material: Material = _surface_materials.get(kind, null)
		if material != null:
			mesh_instance.set_surface_override_material(index, material)
	if not unmatched.is_empty():
		GameLog.warn("角色有 surface 认不出材质", {
			"surfaces": unmatched,
			"known": _surface_materials.keys(),
		})


## 一个 surface 该用哪种材质：先看 GLB 里的材质名，再退回 manifest 记的槽位顺序。
func _surface_kind(mesh: Mesh, index: int, fallback: Array) -> String:
	var material := mesh.surface_get_material(index)
	if material != null:
		var kind := _material_kind(material.resource_name)
		if not kind.is_empty():
			return kind
	if index < fallback.size():
		return _material_kind(String(fallback[index]))
	return ""


## Blender 侧的材质名是 char_cloth 这种前缀名，运行时只认 cloth。
func _material_kind(material_name: String) -> String:
	if material_name.begins_with("char_"):
		return material_name.substr(5)
	return material_name


## manifest 里记的材质槽顺序（生成管线写进来的唯一事实源）。
func _manifest_materials() -> Array:
	var manifest := _load_manifest()
	var materials: Variant = manifest.get("materials", [])
	return materials if materials is Array else []


## 弓挂到左手骨骼上。
##
## glTF 的骨骼 rest 变换里带着 Blender → Godot 的轴转换，直接挂上去弓会横躺。
## 这里先用 rest 的逆把目标姿态抵消掉：待机时弓是竖的，挥臂时再跟着手一起摆。
func _attach_held_bow() -> void:
	if _skeleton == null:
		return
	var bone_index := _skeleton.find_bone("hand.L")
	if bone_index < 0:
		return

	var attachment := BoneAttachment3D.new()
	attachment.name = "HeldBowAttachment"
	attachment.bone_name = _skeleton.get_bone_name(bone_index)
	_skeleton.add_child(attachment)

	_held_bow = _mesh(PropKit.make_bow(), "HeldBow")
	_held_bow.material_override = _bow_material

	var rest := _skeleton.get_bone_global_rest(bone_index)
	var target := Basis.from_euler(
		Vector3(deg_to_rad(-8.0), deg_to_rad(-18.0), 0.0)
	)
	var local := rest.basis.inverse() * target
	var origin := rest.basis.inverse() * Vector3(0.0, -0.03, 0.0)
	_held_bow.transform = Transform3D(local, origin)
	attachment.add_child(_held_bow)


## 读 manifest：动画标定速度 + 材质槽顺序都在里面，只读一次。
func _load_manifest() -> Dictionary:
	if not _manifest.is_empty():
		return _manifest
	if not FileAccess.file_exists(ANIM_SPEEDS_PATH):
		return _manifest
	var data = JSON.parse_string(FileAccess.get_file_as_string(ANIM_SPEEDS_PATH))
	if data is Dictionary:
		_manifest = data
	return _manifest


## 读 manifest 里的动画标定速度；缺失或损坏时用兜底值。
func _load_animation_speeds() -> void:
	var manifest := _load_manifest()
	if not manifest.has("animation_speeds"):
		return
	var speeds: Dictionary = manifest["animation_speeds"]
	for key in speeds:
		var value := float(speeds[key])
		if value > 0.01:
			_anim_speeds[String(key)] = value


func _find_child_of_type(root: Node, class_name_text: String) -> Node:
	for child in root.get_children():
		if child.is_class(class_name_text):
			return child
		var found := _find_child_of_type(child, class_name_text)
		if found != null:
			return found
	return null


func _play(clip: StringName, blend: float = 0.2) -> void:
	if _anim == null or _clip == clip:
		return
	_clip = clip
	_anim.play(clip, blend)


## 按速度 / 蹲伏 / 举弓切动画。动画本身是 Blender 里烘好的关键帧，
## 这里只决定「放哪一段、多快」，不再用正弦硬摆。
func _update_skeletal() -> void:
	var clip := &"idle"
	if _bow_raised:
		clip = &"aim"
	elif _crouching and _speed > 0.4:
		clip = &"crouch_walk"
	elif _crouching:
		clip = &"crouch"
	elif _speed > 5.6:
		clip = &"sprint"
	elif _speed > 3.65:
		clip = &"run"
	elif _speed > 0.35:
		clip = &"walk"
	_play(clip)

	if _anim != null:
		# 播放速率 = 实际速度 / 动画设计速度：脚掌的线速度与移动速度对齐，
		# 滑步就不再取决于硬编码常数。上限 2.6 是「腿别抽筋」的观感限制。
		var target_speed := 1.0
		if clip in [&"walk", &"run", &"sprint", &"crouch_walk"]:
			var designed: float = _anim_speeds.get(String(clip), 0.0)
			if designed > 0.01:
				target_speed = clampf(_speed / designed, 0.6, 2.6)
		_anim.speed_scale = lerpf(_anim.speed_scale, target_speed, 0.2)

	if _shadow != null:
		_shadow.visible = _grounded

	_plant_feet()
	_align_feet_to_slope()


## 脚随坡度：把两只脚骨的世界旋转对齐到地形法线。
##
## 整体 Y 补偿只保证脚踝贴地，靴底在斜坡上仍是水平的（会插进坡里或翘起）。
## 这里对每只脚做一次「世界空间倾斜」并把结果写回骨骼覆盖：
## 先按骨架全局旋转把倾斜共轭进骨架空间，再乘到**动画给的那份**姿态上，
## 最后只覆盖旋转、保留动画给的位置。
##
## 倾斜角夹到 30°：再陡的坡也不该把脚拧成垂直的。
func _align_feet_to_slope() -> void:
	if _skeleton == null:
		return
	var world := _world_node()
	if world == null:
		return

	if not _grounded:
		for bone_name in ["foot.L", "foot.R"]:
			var index := _skeleton.find_bone(bone_name)
			if index >= 0:
				_skeleton.set_bone_global_pose_override(index, Transform3D(), 0.0, true)
		_foot_tilt_degrees = 0.0
		return

	var skeleton_basis := _skeleton.global_transform.basis
	var max_tilt := 0.0

	for bone_name in ["foot.L", "foot.R"]:
		var index := _skeleton.find_bone(bone_name)
		if index < 0:
			continue
		# **旋转与位置都必须取「不带覆盖」的姿态**。
		#
		# get_bone_global_pose() 读回来的是**已经被覆盖过**的最终姿态——
		# 也就是上一帧我们自己写进去的那个倾斜。若拿它再叠一次倾斜，
		# 倾斜就会逐帧累加：坡度 30° 时每帧多转 30°，脚在原地打转（实测一帧一圈）。
		#
		# 位置也一样：覆盖会**整个替换**骨骼姿态（含位置），若把上一帧覆盖里的
		# 位置再写回去，就是自己抄自己——脚会被钉死在初始位置，动画再怎么走都不动。
		# get_bone_global_pose_no_override() 才是动画给的那份，位置与旋转都对得上。
		var anim := _skeleton.get_bone_global_pose_no_override(index)
		var foot := _skeleton.global_transform * anim.origin
		var normal := _ground_normal(world, foot.x, foot.z)

		var angle := Vector3.UP.angle_to(normal)
		angle = minf(angle, deg_to_rad(30.0))
		max_tilt = maxf(max_tilt, rad_to_deg(angle))
		if angle < 0.005:
			_skeleton.set_bone_global_pose_override(index, Transform3D(), 0.0, true)
			continue

		# 只转「让 up 对齐 normal」的最小旋转，再共轭到骨架空间
		var axis := Vector3.UP.cross(normal)
		if axis.length() < 0.001:
			axis = Vector3.RIGHT
		var world_tilt := Basis(Quaternion(axis.normalized(), angle))
		var local_tilt := skeleton_basis.inverse() * world_tilt * skeleton_basis

		# **persistent 必须为 true**：覆盖不持久的话，动画下一帧一写这只脚骨，
		# 覆盖就被冲掉——站着时勉强看着对，一走路坡度对齐就整个失效
		# （动画驱动的脚骨每帧都被重写，不持久等于没写）。
		_skeleton.set_bone_global_pose_override(
			index, Transform3D(local_tilt * anim.basis, anim.origin), 1.0, true
		)

	_foot_tilt_degrees = max_tilt


## 地形法线：中心差分。e 取 0.5 m，比单点采样稳。
func _ground_normal(world: ChunkedWorld, x: float, z: float) -> Vector3:
	var e := 0.5
	var hx := world.height_at(x + e, z) - world.height_at(x - e, z)
	var hz := world.height_at(x, z + e) - world.height_at(x, z - e)
	return Vector3(-hx / (2.0 * e), 1.0, -hz / (2.0 * e)).normalized()


## 脚骨当前倾斜角（度），测试用。
func get_foot_tilt_degrees() -> float:
	return _foot_tilt_degrees


## 脚部贴地：让「最低的那只脚」正好踩在地形上。
##
## 没有脚部 IK 时，动画是原地循环的，上坡会陷进地面、下坡会悬空。
## 这里每帧读两只脚踝的世界位置，取与地形间隙的最小值，把整个角色沿 Y 补偿：
## 支撑脚（间隙最小的那只）因此贴地，摆动脚自然还在空中。
## 只是整体抬升 / 下沉，不改变腿的姿态——所以不会破坏动画，也便宜。
func _plant_feet() -> void:
	if _skeleton == null:
		return
	if not _grounded:
		# 离地时把补偿收回去，别让角色带着「贴地偏移」起跳
		_skeletal.position.y = lerpf(_skeletal.position.y, 0.0, 0.25)
		return

	var world := _world_node()
	if world == null:
		return

	var lowest := INF
	for bone_name in ["foot.L", "foot.R"]:
		var index := _skeleton.find_bone(bone_name)
		if index < 0:
			continue
		# 读「不带覆盖」的姿态：覆盖是坡度对齐用的，不该影响贴地测量。
		var pose := _skeleton.get_bone_global_pose_no_override(index)
		var foot := _skeleton.global_transform * pose.origin
		var ground := world.height_at(foot.x, foot.z)
		var clearance := foot.y - SOLE_DROP - ground
		lowest = minf(lowest, clearance)
	if lowest == INF:
		return

	var target := -clampf(lowest, -0.4, 0.4)
	_skeletal.position.y = lerpf(_skeletal.position.y, target, 0.3)


## 两只脚相对地形的最小间隙（米）。> 0 悬空，< 0 陷地；测试用。
func get_min_foot_clearance() -> float:
	if _skeleton == null:
		return 0.0
	var world := _world_node()
	if world == null:
		return 0.0
	var lowest := INF
	for bone_name in ["foot.L", "foot.R"]:
		var index := _skeleton.find_bone(bone_name)
		if index < 0:
			continue
		# 同样读「不带覆盖」的姿态：测的是动画踩没踩到地上，不是坡度覆盖后的结果。
		var pose := _skeleton.get_bone_global_pose_no_override(index)
		var foot := _skeleton.global_transform * pose.origin
		var ground := world.height_at(foot.x, foot.z)
		lowest = minf(lowest, foot.y - SOLE_DROP - ground)
	return lowest if lowest != INF else 0.0


func _world_node() -> ChunkedWorld:
	if _world == null or not is_instance_valid(_world):
		_world = get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	return _world


func get_animation_speed_scale() -> float:
	return _anim.speed_scale if _anim != null else 1.0


func is_skeletal() -> bool:
	return _skeletal_ready


func get_current_clip() -> StringName:
	return _clip


func get_animation_player() -> AnimationPlayer:
	return _anim


func get_skeleton() -> Skeleton3D:
	return _skeleton


func get_character_mesh() -> MeshInstance3D:
	return _char_mesh


## 接触阴影：脚下的一块软圆片。
##
## 低多边形角色没有可信的自阴影，不贴地就会像悬空的拼件。
## 用 unshaded + 径向 alpha 的四边形，比开真实阴影便宜得多，也不会被地形法线带歪。
func _build_contact_shadow() -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(1.15, 1.15)

	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
uniform vec4 tint : source_color = vec4(0.02, 0.02, 0.02, 0.5);

void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = tint.rgb;
	ALPHA = tint.a * smoothstep(1.0, 0.2, d);
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader

	_shadow = MeshInstance3D.new()
	_shadow.name = "ContactShadow"
	_shadow.mesh = quad
	_shadow.material_override = material
	_shadow.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
	_shadow.position.y = 0.04
	_shadow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_shadow)


## 轮廓光：一盏只照角色层的前上方冷光。
##
## 第三人称相机在角色身后，主光又是正面来的，角色边缘会糊进背景。
## 这盏灯只照角色（``light_cull_mask`` = 角色层），放在身前上方；
## 从背后看，就是轮廓上一圈冷色高光。不投影、不照环境，成本几乎为零。
func _build_rim_light() -> void:
	var rim := OmniLight3D.new()
	rim.name = "RimLight"
	rim.light_color = RIM_COLOR
	# 能量压到 0.8：这盏灯是给「从背后看」补轮廓的，正面本来就该由主光负责。
	# 之前给到 1.5，玩家把镜头绕到角色正面时，整人被这盏冷光冲成灰白。
	rim.light_energy = RIM_ENERGY
	rim.omni_range = 2.4
	rim.omni_attenuation = 1.6
	rim.shadow_enabled = false
	rim.light_cull_mask = CHARACTER_LAYER
	rim.position = Vector3(0.0, 1.9, -1.1)
	add_child(rim)
	_rim_light = rim


## 雾林里加一盏更冷更强的轮廓光。
##
## **为什么按区切换**：雾林整片是灰蓝的（能见度被压到 70 m），
## 主光进不来，角色会彻底糊进背景。这时轮廓光不只是「好看」，
## 它是角色还能不能被认出来的关键。出了雾林就回到基准，
## 松木林里角色本来就比背景亮，再加冷光会冲成灰白。
func _update_rim_light() -> void:
	if _rim_light == null:
		return
	var region := RegionMap.region_at_z(global_position.z)
	var foggy := region != null and region.visibility_cap > 0.0
	var target_energy := FOG_RIM_ENERGY if foggy else RIM_ENERGY
	var target_color := FOG_RIM_COLOR if foggy else RIM_COLOR
	# 渐变而不是瞬切：玩家跨过区界时，轮廓光应当「亮起来」，
	# 一下子跳变会像画面出了 bug。
	_rim_light.light_energy = lerpf(_rim_light.light_energy, target_energy, 0.06)
	_rim_light.light_color = _rim_light.light_color.lerp(target_color, 0.06)


## 只创建网格节点，**不挂到树上**：躯干/头挂在本节点，四肢要挂在各自的枢轴下。
##
## 每个 surface 按 meta 里的 surface_kinds 配材质：布料 / 皮革 / 皮肤各有
## 自己的 roughness，顶点色只负责 albedo，并带一层按高度压暗的假 AO。
func _mesh(mesh: Mesh, node_name: String) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	var kinds: Array = mesh.get_meta("surface_kinds", [])
	for index in kinds.size():
		var material: Material = _surface_materials.get(kinds[index], null)
		if material != null:
			instance.set_surface_override_material(index, material)
	# 视觉层 1（世界）+ 2（角色专用）：轮廓光只照第 2 层
	instance.layers = 1 | CHARACTER_LAYER
	return instance


## 顶点色当 albedo，粗糙度由材质决定。specular 也随材质走：
## 布料几乎不反光，皮革有一点点，皮肤介于两者之间。
##
## 细节贴图用 **triplanar** 采样：角色是盒体拼的，没有可用 UV，
## 三张可平铺的织纹/皮革/皮肤贴图按世界坐标投影，不需要展 UV。
func _make_surface_material(roughness: float, specular: float,
		texture_file: String = "", tiling: float = 2.0,
		tint: Color = Color(1, 1, 1)) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = roughness
	material.metallic = 0.0
	material.metallic_specular = specular
	# **色温偏移**：顶点色负责固有色，这一层负责「哪一类材质」。
	# 顶点色开成反照率后，albedo_color 是乘在它上面的——
	# 所以这里给布料压暗偏冷、给皮革提暖，角色的脸和手才从斗篷上跳出来。
	material.albedo_color = tint

	if not texture_file.is_empty():
		var path := "%s/%s" % [TEXTURE_DIR, texture_file]
		if ResourceLoader.exists(path):
			material.albedo_texture = load(path)
			material.uv1_triplanar = true
			material.uv1_scale = Vector3(tiling, tiling, tiling)
			material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
		else:
			GameLog.warn("角色贴图缺失，退回纯顶点色", {"path": path})
	return material


func _pivot(node_name: String, position: Vector3) -> Node3D:
	var node := Node3D.new()
	node.name = node_name
	node.position = position
	add_child(node)
	return node


## 每帧由 Player 喂当前运动状态。
func set_locomotion(speed: float, crouching: bool, grounded: bool, turn: float = 0.0) -> void:
	_speed = speed
	_crouching = crouching
	_grounded = grounded
	_turn = turn


## 蓄力时抬弓：第三人称下左臂举起、右臂跟到弦的位置。
func set_bow_raised(raised: bool) -> void:
	_bow_raised = raised


func is_bow_raised() -> bool:
	return _bow_raised


func _process(delta: float) -> void:
	# 轮廓光跟着所在区变：两种分支（骨骼/程序化）都要用，所以放在最前面。
	_update_rim_light()

	if _skeletal_ready:
		_update_skeletal()
		return

	_time += delta
	_phase += _speed * delta * STRIDE_RATE

	var moving := clampf(_speed / 4.5, 0.0, 1.6)
	var swing := sin(_phase) * HIP_SWING * moving
	if not _grounded:
		# 离地时收腿：两腿一前一后，别让角色在空中劈叉
		swing = 0.25
		_hip_l.rotation.x = lerpf(_hip_l.rotation.x, 0.35, 0.3)
		_hip_r.rotation.x = lerpf(_hip_r.rotation.x, -0.2, 0.3)
	else:
		_hip_l.rotation.x = swing
		_hip_r.rotation.x = -swing

	# 迈步时抬脚：腿绕髋摆动是「摆」，脚离地那一下才是「迈」。
	# 幅度很小（5 cm），但能明显减少滑行感。
	var lift := maxf(0.0, sin(_phase)) * 0.05 * moving
	_hip_l.position.y = HIP_HEIGHT + lift
	_hip_r.position.y = HIP_HEIGHT + maxf(0.0, -sin(_phase)) * 0.05 * moving

	if _bow_raised:
		# 举弓：左臂抬到肩前，右臂收到弦侧；此时不走步态摆臂
		_shoulder_l.rotation.x = lerpf(_shoulder_l.rotation.x, -1.25, 0.22)
		_shoulder_r.rotation.x = lerpf(_shoulder_r.rotation.x, -1.05, 0.22)
	else:
		_shoulder_l.rotation.x = -swing * ARM_RATIO
		_shoulder_r.rotation.x = swing * ARM_RATIO

	# 转身过渡：躯干比朝向慢半拍，快速转向时会有一点拧身
	var lean := clampf(-_turn * 0.004, -0.28, 0.28)
	_torso.rotation.y = lerpf(_torso.rotation.y, lean, 0.12)

	# 站立时的呼吸：幅度很小，但能让角色不像是钉在地上的
	var breath := sin(_time * 1.7) * 0.006 * (1.0 - moving)
	_torso.position.y = breath
	_head.position.y = breath

	var target_scale := CROUCH_SCALE if _crouching else 1.0
	scale.y = lerpf(scale.y, target_scale, 0.22)

	# 速度越快，斗篷越往后贴（+Z 是身后）
	if _cloak != null:
		_cloak.position.z = lerpf(_cloak.position.z, moving * 0.05, 0.15)
	if _shadow != null:
		_shadow.visible = _grounded


func get_held_bow() -> MeshInstance3D:
	return _held_bow
