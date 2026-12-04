class_name ImpactEffect
extends Node3D
## 命中特效：箭打中东西时那一下的碎屑 / 尘土 / 火花 / 水花 / 血雾。
##
## **为什么需要它**：箭命中现在只有音效和箭的姿态。
## 声音能听出「打中了木头」，但**眼睛得看到木屑才信**——
## 命中反馈要分级，就得同时听得见和看得见。
##
## **按材质分**（docs/archery-and-realism.md §4 P1-1）：
##
## | 材质 | 效果 | 方向 |
## |---|---|---|
## | 泥土 | 尘土 | 往上飘 |
## | 木头 | 木屑 | 沿命中法线飞 |
## | 石头 | 石屑 | 沿命中法线飞 |
## | 金属 | 火花 | **朝来箭的方向飞回去** |
## | 水 | 水花 | 往上溅 |
## | 敌人 | 血雾 | 沿命中法线飞 |
##
## **挂世界空间，不挂箭**：命中敌人的箭会跟着敌人跑，
## 挂在箭上的效果会被带着走——半秒后尘土还在狼身上飘。
##
## **一次性**：放完就删。留着的话，一场战斗下来会攒几百个粒子节点。
##
## **粒子数量跟画质档位走**（`QualityPreset.impact_particle_scale`）：
## 不接档位的话，低档和高档的命中效果一样重，
## 「低档省资源」就只是半句真话。

## 场上所有命中效果所在的分组。
const GROUP := &"impact_effect"

## 效果比粒子寿命多活这么久就该删了。留一点余量，
## 让最后一颗粒子播完再收摊。
const FREE_MARGIN := 0.35

## 粒子的发射方向。
enum Direction {
	## 往上飘：尘土、水花——从下往上扬起来的东西。
	UP,
	## 沿命中法线飞：碎片——从表面上崩出去。
	NORMAL,
	## 朝来箭的方向飞回去：火花——打过来的东西把火星弹回来。
	BACK,
}

## 当前效果对应的表面材质。
var surface: StringName = &""
## 实际生成的粒子数（已经乘过画质比例）。
var particle_amount: int = 0
## 粒子的发射方向（世界方向）。
var emission_direction: Vector3 = Vector3.UP

var _particles: CPUParticles3D = null


## 生成一个命中效果。
##
## `world_position` 是命中点；`surface_normal` 是命中面的外法线；
## `incoming` 是箭飞过来的方向（金属火花要朝反方向飞回去）。
## `parent` 是挂载点——**传世界空间的节点**，别传箭。
static func spawn(surface: StringName, world_position: Vector3, surface_normal: Vector3,
		incoming: Vector3, parent: Node) -> ImpactEffect:
	var effect := ImpactEffect.new()
	effect.surface = surface
	var config := _config(surface)
	effect.particle_amount = maxi(1, roundi(float(config["amount"]) * current_scale()))
	effect.emission_direction = _direction_for(int(config["direction"]), surface_normal, incoming)
	effect._build(config)

	# 位置与朝向**自己换算**，不写 global_position / global_transform：
	# 父节点不一定是 Node3D（冒烟测试的场景根就是个普通 Node），
	# 而且效果节点的朝向必须是单位矩阵——
	# 粒子的 direction 是节点的**局部**方向，父节点转了它就跟着转。
	#
	# **先摆好位置再入树**：入树那一刻 `_ready` 就会让粒子开始放，
	# 位置没摆好就放的话，第一批粒子会在世界原点炸开。
	var parent_basis := Basis.IDENTITY
	var parent_origin := Vector3.ZERO
	if parent is Node3D:
		var parent_xform := (parent as Node3D).global_transform
		parent_basis = parent_xform.basis
		parent_origin = parent_xform.origin
	effect.basis = parent_basis.inverse()
	effect.position = parent_basis.inverse() * (world_position - parent_origin)

	if parent != null:
		parent.add_child(effect)
	return effect


## 场上还有几个命中效果。
static func count_active(tree: SceneTree) -> int:
	if tree == null:
		return 0
	return tree.get_nodes_in_group(GROUP).size()


## 当前画质档位给的粒子规模比例。
##
## 档位读不到（自动加载还没就绪）时按满档算——
## 宁可多放几粒，也别让第一次命中的反馈凭空消失。
static func current_scale() -> float:
	var preset := QualityManager.current_preset()
	if preset == null:
		return 1.0
	return clampf(preset.impact_particle_scale, 0.0, 1.0)


func _ready() -> void:
	add_to_group(GROUP)
	if _particles != null:
		_particles.emitting = true

	# 定时收摊：粒子播完就把整个效果删掉。
	var wait := 1.0
	if _particles != null:
		wait = _particles.lifetime + FREE_MARGIN
	var timer := Timer.new()
	timer.name = "FreeTimer"
	timer.one_shot = true
	timer.wait_time = wait
	timer.autostart = true
	timer.timeout.connect(queue_free)
	add_child(timer)


## 按配置搭出粒子节点。
func _build(config: Dictionary) -> void:
	var particles := CPUParticles3D.new()
	particles.name = "Particles"
	particles.amount = particle_amount
	particles.lifetime = float(config["lifetime"])
	particles.one_shot = true
	# 一次性爆开：命中就是「一下子」，不是持续喷。
	particles.explosiveness = 1.0
	particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	particles.emission_sphere_radius = 0.035
	particles.direction = emission_direction
	particles.spread = float(config["spread"])
	particles.initial_velocity_min = float(config["speed_min"])
	particles.initial_velocity_max = float(config["speed_max"])
	particles.gravity = config["gravity"]
	particles.damping_min = float(config["damping_min"])
	particles.damping_max = float(config["damping_max"])
	particles.angle_min = -180.0
	particles.angle_max = 180.0
	particles.angular_velocity_min = float(config["spin_min"])
	particles.angular_velocity_max = float(config["spin_max"])
	particles.scale_amount_min = float(config["scale_min"])
	particles.scale_amount_max = float(config["scale_max"])
	particles.mesh = _mesh_for(config["mesh"])
	particles.material_override = _material_for(config["color"], bool(config["soft"]), bool(config["glow"]))
	# 粒子留在世界里，不跟着发射器跑。
	particles.local_coords = false
	if bool(config["soft"]):
		# 软的东西（尘土、水花、血雾）靠缩放消散。
		#
		# **为什么不用透明度渐隐**：Godot 的顶点色只参与反照率的 rgb，
		# 不参与 alpha——想淡出就得另写一份材质（着色器），
		# 为一秒钟的消散不值得。缩放同样是「越走越小然后没了」。
		particles.scale_amount_curve = _puff_curve()
	add_child(particles)
	_particles = particles


## 按材质取配置。
##
## 没见过的材质按泥土算：尘土是最保守的效果，
## 顶多是「看起来像打在了土上」，不会凭空出现火星。
static func _config(surface: StringName) -> Dictionary:
	match surface:
		SurfaceType.WOOD:
			return {
				"mesh": &"chip",
				"color": Color(0.55, 0.40, 0.24, 1.0),
				"amount": 9,
				"lifetime": 0.8,
				"speed_min": 2.4,
				"speed_max": 4.4,
				"spread": 25.0,
				"direction": Direction.NORMAL,
				"gravity": Vector3(0.0, -7.5, 0.0),
				"damping_min": 0.2,
				"damping_max": 0.8,
				"spin_min": -7.0,
				"spin_max": 7.0,
				"scale_min": 0.6,
				"scale_max": 1.4,
				"soft": false,
				"glow": false,
			}
		SurfaceType.STONE:
			return {
				"mesh": &"chip",
				"color": Color(0.62, 0.62, 0.60, 1.0),
				"amount": 10,
				"lifetime": 0.7,
				"speed_min": 3.0,
				"speed_max": 5.4,
				"spread": 30.0,
				"direction": Direction.NORMAL,
				"gravity": Vector3(0.0, -8.5, 0.0),
				"damping_min": 0.1,
				"damping_max": 0.6,
				"spin_min": -9.0,
				"spin_max": 9.0,
				"scale_min": 0.5,
				"scale_max": 1.1,
				"soft": false,
				"glow": false,
			}
		SurfaceType.METAL:
			return {
				"mesh": &"spark",
				"color": Color(1.0, 0.72, 0.25, 1.0),
				"amount": 14,
				"lifetime": 0.5,
				"speed_min": 4.0,
				"speed_max": 8.0,
				"spread": 55.0,
				"direction": Direction.BACK,
				"gravity": Vector3(0.0, -6.0, 0.0),
				"damping_min": 0.4,
				"damping_max": 1.4,
				"spin_min": 0.0,
				"spin_max": 0.0,
				"scale_min": 0.6,
				"scale_max": 1.3,
				"soft": false,
				"glow": true,
			}
		SurfaceType.WATER:
			return {
				"mesh": &"drop",
				"color": Color(0.70, 0.88, 0.95, 0.62),
				"amount": 12,
				"lifetime": 0.65,
				"speed_min": 1.8,
				"speed_max": 3.6,
				"spread": 32.0,
				"direction": Direction.UP,
				"gravity": Vector3(0.0, -8.0, 0.0),
				"damping_min": 0.1,
				"damping_max": 0.5,
				"spin_min": 0.0,
				"spin_max": 0.0,
				"scale_min": 0.6,
				"scale_max": 1.3,
				"soft": true,
				"glow": false,
			}
		SurfaceType.ENEMY:
			return {
				"mesh": &"puff",
				"color": Color(0.36, 0.05, 0.06, 0.75),
				"amount": 9,
				"lifetime": 0.55,
				"speed_min": 1.6,
				"speed_max": 3.2,
				"spread": 40.0,
				"direction": Direction.NORMAL,
				"gravity": Vector3(0.0, -4.0, 0.0),
				"damping_min": 1.4,
				"damping_max": 2.6,
				"spin_min": -2.0,
				"spin_max": 2.0,
				"scale_min": 0.6,
				"scale_max": 1.4,
				"soft": true,
				"glow": false,
			}
		_:
			# 泥土（也是没见过的材质的兜底）：尘土往上飘。
			return {
				"mesh": &"puff",
				"color": Color(0.58, 0.47, 0.33, 0.5),
				"amount": 10,
				"lifetime": 1.0,
				"speed_min": 0.7,
				"speed_max": 1.7,
				"spread": 35.0,
				"direction": Direction.UP,
				"gravity": Vector3(0.0, 0.35, 0.0),
				"damping_min": 1.0,
				"damping_max": 2.2,
				"spin_min": -1.5,
				"spin_max": 1.5,
				"scale_min": 0.5,
				"scale_max": 1.4,
				"soft": true,
				"glow": false,
			}


## 发射方向。
##
## **不用 `look_at`**：命中地面的法线与 UP 平行，`look_at` 在那种情况下会退化
## 并报错。这里直接给方向向量，节点的朝向保持为单位矩阵——
## 效果挂在世界空间，本来也不需要朝向。
static func _direction_for(mode: int, surface_normal: Vector3, incoming: Vector3) -> Vector3:
	match mode:
		Direction.UP:
			return Vector3.UP
		Direction.BACK:
			if incoming.length_squared() > 0.0001:
				return (-incoming).normalized()
			return Vector3.UP
		_:
			if surface_normal.length_squared() > 0.0001:
				return surface_normal.normalized()
			# 拿不到法线就退回入射方向的反向：从下往上崩出去。
			if incoming.length_squared() > 0.0001:
				return (-incoming).normalized()
			return Vector3.UP


# ------------------------------------------------------------------ 网格与材质

## 粒子网格缓存：同一种形状只建一次。
static var _meshes: Dictionary = {}


static func _mesh_for(kind: StringName) -> Mesh:
	if _meshes.has(kind):
		return _meshes[kind]
	var mesh: Mesh
	match kind:
		&"chip":
			var box := BoxMesh.new()
			box.size = Vector3(0.03, 0.03, 0.03)
			mesh = box
		&"spark":
			mesh = _sphere_mesh(0.014, 4, 2)
		&"drop":
			mesh = _sphere_mesh(0.03, 5, 3)
		_:
			mesh = _sphere_mesh(0.05, 6, 3)
	_meshes[kind] = mesh
	return mesh


static func _sphere_mesh(radius: float, segments: int, rings: int) -> SphereMesh:
	var sphere := SphereMesh.new()
	sphere.radius = radius
	sphere.height = radius * 2.0
	sphere.radial_segments = segments
	sphere.rings = rings
	return sphere


## 粒子材质缓存：同样的颜色不必建第二份材质。
static var _materials: Dictionary = {}


static func _material_for(color: Color, soft: bool, glow: bool) -> StandardMaterial3D:
	var key := "%s|%s|%s" % [color.to_html(), soft, glow]
	if _materials.has(key):
		return _materials[key]
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.roughness = 0.9
	mat.metallic = 0.0
	mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.disable_receive_shadows = true
	if soft:
		# 软的东西半透明：尘土与水花要透出后面的东西才像「一缕烟」。
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	if glow:
		# 火花自己发光——它就是被撞出来的光。
		mat.emission_enabled = true
		mat.emission = color
		mat.emission_energy_multiplier = 3.0
	_materials[key] = mat
	return mat


## 软粒子的缩放曲线：先涨起来，撑一会儿，最后缩没。
static var _puff_curve_value: Curve = null


static func _puff_curve() -> Curve:
	if _puff_curve_value == null:
		var curve := Curve.new()
		curve.add_point(Vector2(0.0, 0.0))
		curve.add_point(Vector2(0.18, 1.0))
		curve.add_point(Vector2(0.78, 1.0))
		curve.add_point(Vector2(1.0, 0.0))
		_puff_curve_value = curve
	return _puff_curve_value
