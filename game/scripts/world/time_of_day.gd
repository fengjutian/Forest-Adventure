class_name TimeOfDay
extends Node3D
## 昼夜循环（docs/technical-design.md §4.1）。
##
## 以任务节奏驱动，不追求真实时间比例；关键任务可锁定时间与天气。

signal time_updated(minutes: float)

@export_group("时间")
## 一整天对应的真实秒数。M0/M1 使用较短周期以便观察。
@export var day_length_seconds: float = 600.0
@export var start_minutes: float = 8.0 * 60.0
## 锁定时间，任务需要固定光照时使用。
@export var time_locked: bool = false
@export var locked_minutes: float = 8.0 * 60.0

@export_group("光照")
## 指向主场景中的 WorldEnvironment 节点。
@export var environment_path: NodePath = ^"../../WorldEnvironment"
## 指向主场景中的太阳节点。
@export var sun_path: NodePath = ^"../../Sun"
@export var ambient_energy: float = 0.3

var _minutes: float = 8.0 * 60.0
var _environment: Environment
var _sky_material: ProceduralSkyMaterial
var sun: DirectionalLight3D
## 远景山脊：色调跟着雾色走（山比雾深才是剪影）。
var _ridge: SkyRidge
## 上次推给山脊的色调，用来判断「要不要再推一次」。
var _ridge_tone := Color(0, 0, 0, 0)


func _ready() -> void:
	_minutes = locked_minutes if time_locked else start_minutes
	sun = get_node_or_null(sun_path) as DirectionalLight3D
	_setup_environment()
	_apply()
	GameLog.info("TimeOfDay 就绪", {"minutes": _minutes, "sun": sun != null})


func _process(delta: float) -> void:
	if time_locked:
		_minutes = locked_minutes
		_apply()
		return
	if day_length_seconds <= 0.0:
		return

	_minutes = fposmod(_minutes + (1440.0 / day_length_seconds) * delta, 1440.0)
	GameState.set_time_of_day(_minutes)
	_apply()
	time_updated.emit(_minutes)


func _setup_environment() -> void:
	var world_environment := get_node_or_null(environment_path) as WorldEnvironment
	if world_environment == null:
		GameLog.warn("找不到 WorldEnvironment，昼夜光照不可用")
		return

	if world_environment.environment == null:
		world_environment.environment = Environment.new()

	_environment = world_environment.environment
	_sky_material = ProceduralSkyMaterial.new()
	var sky := Sky.new()
	sky.sky_material = _sky_material

	_environment.background_mode = Environment.BG_SKY
	_environment.sky = sky
	_environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	_environment.ambient_light_energy = ambient_energy

	# 空气透视：近处清晰、远处被雾压暗并偏蓝。
	# 用「距离雾」而不是指数雾：近景不被糊白，1 km 世界的地形边缘又能被藏住。
	_environment.fog_enabled = true
	_environment.fog_mode = Environment.FOG_MODE_DEPTH
	_environment.fog_depth_begin = 30.0
	_environment.fog_depth_end = 420.0
	_environment.fog_depth_curve = 1.4
	_environment.fog_light_color = Color(0.62, 0.7, 0.74)
	_environment.fog_light_energy = 0.9
	_environment.fog_sky_affect = 0.3
	_environment.fog_aerial_perspective = 0.45

	# 影调：ACES 压高光 + 提饱和。
	#
	# **为什么不是 Filmic**：Filmic 会把接近白色的光（正午的太阳）压成灰白，
	# 跟着褪色的还有受光面——实测受光的地面饱和度只剩 7.8%，
	# 而阴影里的地面还有 33%。**亮的地方没颜色**，正是低多边形看着廉价的主因。
	# ACES 的高光滚降更陡一点，配合下面「暖太阳 + 冷环境光」，
	# 亮部留住颜色、暗部压成冷调。
	_environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	_environment.adjustment_enabled = true
	_environment.adjustment_saturation = 1.18
	_environment.adjustment_contrast = 1.08

	# 环境光遮蔽：全场景都是顶点色材质，没有贴图也没有法线细节，
	# 物体「贴不贴地」只能靠接触阴影来交代。半径按 1～2 m 的物体尺寸取，
	# 调到 4 m 以上会开始糊掉整棵树，调小又只剩石缝里一条黑边。
	_environment.ssao_enabled = true
	_environment.ssao_radius = 2.2
	_environment.ssao_intensity = 2.0
	_environment.ssao_power = 1.5
	_environment.ssao_detail = 0.6
	_environment.ssao_light_affect = 0.2

	# 辉光：灯笼、营火、窗内的暖光是自发光材质（亮度大于 1），
	# 没有辉光它们只是「亮着」，**不发光**。
	#
	# **开不开归画质档位**（低档关、中高开），这里只定参数——
	# 强度与阈值是美术，档位只管开关。
	_environment.glow_intensity = 0.6
	_environment.glow_bloom = 0.12
	_environment.glow_hdr_threshold = 1.0
	_environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE

	# 体积雾：雾里的光柱。低多边形画面最吃这个——
	# 硬边的多边形泡在有体积的雾里，边就柔了。
	#
	# **开不开也归档位**（只给高档）：它多一遍 froxel 与一遍合成。
	_environment.volumetric_fog_density = 0.012
	_environment.volumetric_fog_albedo = Color(0.72, 0.79, 0.86)
	_environment.volumetric_fog_emission = Color(0.95, 0.88, 0.72)
	_environment.volumetric_fog_emission_energy = 0.2
	_environment.volumetric_fog_length = 48.0
	_environment.volumetric_fog_sky_affect = 0.3
	# GI 注入要再跑一遍光照探针，收益小、代价大，不开。
	_environment.volumetric_fog_gi_inject = 0.0


## 依据一天中的时间计算太阳高度、颜色与环境光。
func _apply() -> void:
	var day_fraction := _minutes / 1440.0
	# 06:00 东边升起，12:00 头顶，18:00 西边落下
	var sun_angle := (day_fraction * 360.0) - 90.0
	var height_factor := clampf(sin(deg_to_rad(day_fraction * 360.0 - 90.0)), 0.0, 1.0)
	var day_factor := clampf(sin(deg_to_rad(day_fraction * 360.0 - 90.0)) * 1.4 + 0.25, 0.0, 1.0)

	if sun != null:
		sun.rotation_degrees = Vector3(-sun_angle * 0.6, sun_angle, 0.0)
		sun.light_energy = lerpf(0.05, 1.15, height_factor)
		# **太阳别接近白**：接近白色的光没有颜色，绿的受光面会褪成薄荷白。
		# 暖黄的直射光 + 冷蓝的天空环境光 = 亮部暖、暗部冷，
		# 这点冷暖差就是「有光」和「被照亮了」的区别。
		sun.light_color = Color(1.0, lerpf(0.68, 0.90, height_factor), lerpf(0.42, 0.74, height_factor))

	if _sky_material != null:
		var night := Color(0.05, 0.07, 0.12)
		# 白天的天压深一点：ACES 会把天抬到接近全白，
		# 天一亮整条树线就没了剪影（实测天空明度 95.7%）。
		var day := Color(0.36, 0.5, 0.72)
		_sky_material.sky_top_color = night.lerp(day, day_factor)
		_sky_material.sky_horizon_color = Color(0.09, 0.12, 0.16).lerp(Color(0.66, 0.68, 0.62), day_factor)
		_sky_material.ground_bottom_color = Color(0.05, 0.06, 0.05)
		_sky_material.ground_horizon_color = Color(0.12, 0.15, 0.12)

	if _environment != null:
		# 环境光只做「补」，不做「主」：它来自天空（偏蓝），
		# 给得太足会把阴影里的颜色冲淡，太少则阴影直接压死。
		# 0.33 是试出来的：再低一档，阴影里的地面就只剩 34% 明度的青黑。
		_environment.ambient_light_energy = lerpf(0.12, ambient_energy * 1.1, day_factor)
		# 体积雾跟着昼夜走：夜里更浓、灯柱更明显（雾林那一章全靠这个）。
		_environment.volumetric_fog_density = lerpf(0.035, 0.012, day_factor)
		_environment.volumetric_fog_emission_energy = lerpf(0.55, 0.2, day_factor)
		# 雾色跟着昼夜走：白天偏冷白，夜里压暗
		var fog_day := Color(0.62, 0.7, 0.74)
		var fog_night := Color(0.09, 0.11, 0.15)
		_environment.fog_light_color = fog_night.lerp(fog_day, day_factor)
		_environment.fog_light_energy = lerpf(0.35, 0.9, day_factor)

	_push_ridge_tone(_environment.fog_light_color, day_factor)


## 把天际线的色调推给远景山脊。
##
## **为什么山要跟着雾走**：山脊是「隔着雾看远山」，它的底色必须取自
## 当前雾色——雾色变了（昼夜、天气、雾林）而山不变，山就会从雾里跳出来，
## 像贴在天上的剪纸贴图。
##
## 山体本身比雾色深一档：剪影要看得见，就必须比身后的雾暗。
func _push_ridge_tone(fog_color: Color, day_factor: float) -> void:
	if _ridge == null or not is_instance_valid(_ridge):
		if not is_inside_tree():
			return
		_ridge = get_tree().get_first_node_in_group(&"sky_ridge") as SkyRidge
		if _ridge == null:
			return
	var ridge_color := Color(fog_color.r * 0.5, fog_color.g * 0.54, fog_color.b * 0.62)
	# 夜里雾更重、山更淡；白天雾轻、山更实
	var haze := lerpf(0.55, 0.3, day_factor)
	var tone := Color(ridge_color.r, ridge_color.g, ridge_color.b, haze)
	if tone.is_equal_approx(_ridge_tone):
		return
	_ridge_tone = tone
	_ridge.set_tone(ridge_color, fog_color, haze)


func get_minutes() -> float:
	return _minutes


func set_minutes(value: float) -> void:
	_minutes = fposmod(value, 1440.0)
	GameState.set_time_of_day(_minutes)
	_apply()
