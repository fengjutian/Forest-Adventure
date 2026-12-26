class_name FogLanterns
extends Node3D
## 雾里的灯（世界事件 `fog_lanterns` 的表现节点）。
##
## 雾林里入夜之后，北去的路旁会亮起一串小灯——从岭隘口一路排到
## 北界的灯龛。**它是一条路标**：雾林常年把能见度压到 70 m
## （`regions.json` 的 `visibility_cap`），夜里尤其看不见远处，
## 这一串灯就是「往北走」这件事在世界里的说法
## （docs/open-world-design.md §8：环境引导优先于 UI 箭头）。
##
## **白天它只是一排石头与短桩**：它们常驻（昼夜都在），发光只在事件里亮。
## 这是有意的——一条会自己亮起来的路，比一条 UI 上画出来的箭头更像这片林子的事。
##
## **它是雾林自己的事件**：条件读的是「玩家在雾林这一区」（`region` 条件），
## 不是「玩家踩进了某个地点触发器」。雾林是一片林子，不是一个点。
##
## 表现由世界事件管理器驱动：事件开始时点亮，结束时淡出。
## 淡出而不是硬切，是为了不打断正在跟着它走的玩家。

## 事件 ID。这个节点只响应这个事件。
@export var event_id: StringName = &"fog_lanterns"

## 世界旗标：守林人的灯油倒进灯桩之后，灯链常亮。
##
## **它不是「事件」**：事件是夜里那一阵，事件过去了灯就灭；
## 这一杆是**世界事实**——油倒进去了，灯就亮着，
## 跟那条任务有没有被领走无关（docs/world-regions.md §10.11）。
const LAMP_FLAG := &"fog_lamps_lit"

## 灯链的折线（世界 XZ）。从岭隘口往北，最后一段收在北界的灯龛前。
##
## **不是直线**：路要贴着地形走。折线由作者给几个拐点，
## 中间按弧长均匀取样——所以灯与灯之间的间距是均匀的，
## 不会因为拐点密就挤成一堆。
@export var waypoints: Array[Vector2] = [
	Vector2(-6.0, -404.0),
	Vector2(-22.0, -436.0),
	Vector2(-60.0, -468.0),
	Vector2(-104.0, -490.0),
	Vector2(-140.0, -492.0),
]

## 灯的数量。22 盏铺在约 170 m 上，间距约 7.8 m——
## 雾里同时能看见五六盏，够读出方向。
@export var light_count: int = 22
## 横向抖动（米）。完全一条直线上排过去太像人工。
@export var jitter: float = 1.1
## 点亮后的自发光强度。
@export var glow_energy: float = 3.6
## 淡入淡出的速度（强度/秒）。
@export var fade_speed: float = 1.2
## 灯离地高度（米）。
##
## **不能摆在地面上**：草与缓坡会把一盏贴地的灯吞掉一半，
## 雾里就只剩下一个偶尔露头的小点。架在 1 m 上，
## 它才是一条能被跟着走的路——也让夜里那些灯在坡下的低处还看得见。
@export var light_height: float = 1.0
## 沿灯链清出来的路宽（每盏灯清这么半径的一片）。
##
## 雾林密得林子里的视线只有十几米，灯与灯之间的树会把这串灯切成碎段——
## 玩家看得见一盏，看不见「一串」。清一条窄路，灯与灯之间才连得起来；
## 也不会把整片林子剃光（那是另一回事）。
##
## **必须大于灯间距的一半**（这里灯距约 7.8 m，所以取 4.6）：
## 比一半小的话，相邻两盏灯的清林区之间会留下一条缝隙，
## 缝里照样长树——「清了」和「连起来」是两件事。
const TRAIL_CLEAR_RADIUS := 4.6

var _glow_material: StandardMaterial3D
var _glow_instance: MultiMeshInstance3D
var _positions: Array[Vector3] = []
var _energy: float = 0.0
var _target_energy: float = 0.0
## 夜里那条事件是不是正开着。
var _event_active: bool = false


func _ready() -> void:
	add_to_group(&"world_event_effect")
	_build()
	_set_energy(0.0)
	if _glow_instance != null:
		_glow_instance.visible = false


func _process(delta: float) -> void:
	# **旗标每帧看一眼**：油是玩家在游戏里按下去的，
	# 旗标随时会变，而事件管理器不会因为它变了再来通知一次。
	_refresh_target()
	if is_equal_approx(_energy, _target_energy):
		return
	_energy = move_toward(_energy, _target_energy, fade_speed * delta)
	_set_energy(_energy)
	if _glow_instance != null:
		_glow_instance.visible = _energy > 0.001


## 世界事件接口。
func apply_world_event(_event_id: StringName, active: bool) -> void:
	_event_active = active
	_refresh_target()
	GameLog.info("雾里的灯切换", {"active": active, "filled": is_filled()})


## 灯该亮到什么程度。
##
## **两个条件取或**：夜里那条事件把它点亮，或者守林人留下的油倒进去了。
## 后者不是「事件」——它是**世界事实**（旗标 `fog_lamps_lit`）：
## 油倒进去了，灯就亮着，跟那条任务有没有被领走无关。
func _refresh_target() -> void:
	var wanted := 0.0
	if _event_active or GameState.get_flag(LAMP_FLAG, false):
		wanted = glow_energy
	_target_energy = wanted


## 灯链是不是已经续过油了。测试用它验「倒进油之后灯就常亮」。
func is_filled() -> bool:
	return GameState.get_flag(LAMP_FLAG, false)


# ------------------------------------------------------------------ 测试接口

## 当前发光强度。
func glow_level() -> float:
	return _energy


## 目标发光强度。事件结束后会立刻掉到 0，实际亮度再慢慢淡下去。
func target_glow() -> float:
	return _target_energy


## 灯是否亮着。
func is_lit() -> bool:
	return _energy > 0.001


## 每盏灯的世界坐标。测试用它验「灯在雾林里、贴在地形上、末盏在灯龛前」。
func light_positions() -> Array[Vector3]:
	return _positions.duplicate()


## 路的起点（世界 XZ）。测试用。
func path_start() -> Vector2:
	return waypoints[0] if not waypoints.is_empty() else Vector2.ZERO


## 路的终点（世界 XZ）。**它应当收在灯龛前**：灯链的尽头就是那处地方。
func path_end() -> Vector2:
	return waypoints[waypoints.size() - 1] if not waypoints.is_empty() else Vector2.ZERO


# ------------------------------------------------------------------ 构建

func _build() -> void:
	var world := get_tree().get_first_node_in_group(&"terrain") as ChunkedWorld
	if world == null:
		GameLog.error("FogLanterns 找不到分块世界")
		return
	var field: TerrainField = world.field
	if field == null:
		GameLog.error("FogLanterns 找不到地形高度场")
		return
	if waypoints.size() < 2:
		GameLog.error("FogLanterns 的灯链至少要有两个拐点")
		return

	_positions = _sample_light_positions(field)
	if _positions.is_empty():
		return

	# **沿着灯链清一条窄路**（在世界建初始区块之前登记，见
	# `ChunkedWorld.register_clearance`）。灯是「守林员点着的一条路」，
	# 树从灯与灯之间长出来，这条路就没法跟了。
	for point in _positions:
		world.register_clearance(Vector2(point.x, point.z), TRAIL_CLEAR_RADIUS)

	# --- 石头：昼夜都在 ---
	#
	# 它比发光重要：白天走过这条路的人看见一排石头，
	# 夜里那些石头自己亮起来。**灯不是凭空出现的**。
	var stone_mesh := SphereMesh.new()
	stone_mesh.radius = 0.34
	stone_mesh.height = 0.26
	stone_mesh.radial_segments = 6
	stone_mesh.rings = 3

	var stones := MultiMesh.new()
	stones.transform_format = MultiMesh.TRANSFORM_3D
	stones.mesh = stone_mesh
	stones.instance_count = _positions.size()
	for i in _positions.size():
		var origin := _positions[i]
		var basis := Basis.from_euler(Vector3(0.0, _angle_for(i), 0.0)).scaled(Vector3(1.0, 0.75, 1.0))
		stones.set_instance_transform(i, Transform3D(basis, origin + Vector3(0.0, 0.10, 0.0)))

	var stone_instance := MultiMeshInstance3D.new()
	stone_instance.name = "Markers"
	stone_instance.multimesh = stones
	stone_instance.material_override = PropKit.painted_material()
	stone_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(stone_instance)

	# --- 矮桩：灯架在它上面，昼夜都看得见 ---
	#
	# 一根比草丛高的细桩。它让「夜里的灯」与「白天的石头」是同一个东西：
	# 白天你看见一排石头和短桩，夜里那些桩顶亮起来。
	var stake_mesh := CylinderMesh.new()
	stake_mesh.top_radius = 0.035
	stake_mesh.bottom_radius = 0.05
	stake_mesh.height = light_height
	stake_mesh.radial_segments = 5
	stake_mesh.rings = 1

	var stakes := MultiMesh.new()
	stakes.transform_format = MultiMesh.TRANSFORM_3D
	stakes.mesh = stake_mesh
	stakes.instance_count = _positions.size()
	for i in _positions.size():
		var origin := _positions[i]
		var basis := Basis.from_euler(Vector3(0.0, _angle_for(i), 0.0))
		stakes.set_instance_transform(i, Transform3D(
			basis, origin + Vector3(0.0, light_height * 0.5, 0.0)
		))

	var stake_instance := MultiMeshInstance3D.new()
	stake_instance.name = "Stakes"
	stake_instance.multimesh = stakes
	stake_instance.material_override = PropKit.painted_material()
	stake_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(stake_instance)

	# --- 火：只在事件里亮 ---
	#
	# 暖色自发光小球，摆在桩顶上——像是桩头点着一小簇火。
	# 不用真光源：这一段有一百七十多米，几十盏 PointLight 会把阴影管线拖垮，
	# 而雾里的「一点亮」用自发光就够读出来了。
	var glow_mesh := SphereMesh.new()
	glow_mesh.radius = 0.13
	glow_mesh.height = 0.30
	glow_mesh.radial_segments = 6
	glow_mesh.rings = 3

	_glow_material = StandardMaterial3D.new()
	_glow_material.albedo_color = Color(1.0, 0.66, 0.32)
	_glow_material.roughness = 0.35
	_glow_material.emission_enabled = true
	_glow_material.emission = Color(1.0, 0.66, 0.32)
	_glow_material.emission_energy_multiplier = 0.0

	var glow := MultiMesh.new()
	glow.transform_format = MultiMesh.TRANSFORM_3D
	glow.mesh = glow_mesh
	glow.instance_count = _positions.size()
	for i in _positions.size():
		var origin := _positions[i]
		var scale := 0.9 + 0.2 * float((i * 37) % 7) / 6.0
		var basis := Basis.from_euler(Vector3(0.0, _angle_for(i), 0.0)).scaled(Vector3.ONE * scale)
		glow.set_instance_transform(i, Transform3D(
			basis, origin + Vector3(0.0, light_height + 0.14, 0.0)
		))

	_glow_instance = MultiMeshInstance3D.new()
	_glow_instance.name = "Lights"
	_glow_instance.multimesh = glow
	_glow_instance.material_override = _glow_material
	_glow_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_glow_instance)

	GameLog.info("雾里的灯就绪", {"lights": _positions.size()})


## 沿折线按弧长均匀取样。灯间距因此是均匀的。
func _sample_light_positions(field: TerrainField) -> Array[Vector3]:
	var result: Array[Vector3] = []
	var total := _polyline_length()
	if total <= 0.001:
		return result

	# 抖动是**确定性**的：同一个种子 → 同一排灯。
	# 随机抖动会让「重跑一次」的截图与上次不同，排查别的问题时没法对比。
	var rng := RandomNumberGenerator.new()
	rng.seed = 61117

	for i in light_count:
		var t := (float(i) + 0.5) / float(light_count)
		var point := _point_at_distance(t * total)
		var tangent := _tangent_at_distance(t * total)
		var side := Vector2(-tangent.y, tangent.x)
		point += side * rng.randf_range(-jitter, jitter)
		var y := field.height_at(point.x, point.y)
		result.append(Vector3(point.x, y, point.y))
	return result


func _polyline_length() -> float:
	var total := 0.0
	for i in range(1, waypoints.size()):
		total += waypoints[i - 1].distance_to(waypoints[i])
	return total


func _point_at_distance(distance: float) -> Vector2:
	var remaining := distance
	for i in range(1, waypoints.size()):
		var from := waypoints[i - 1]
		var to := waypoints[i]
		var length := from.distance_to(to)
		if remaining <= length or i == waypoints.size() - 1:
			return from.lerp(to, clampf(remaining / maxf(length, 0.001), 0.0, 1.0))
		remaining -= length
	return waypoints[waypoints.size() - 1]


func _tangent_at_distance(distance: float) -> Vector2:
	var remaining := distance
	for i in range(1, waypoints.size()):
		var from := waypoints[i - 1]
		var to := waypoints[i]
		var length := from.distance_to(to)
		if remaining <= length or i == waypoints.size() - 1:
			return (to - from).normalized()
		remaining -= length
	return (waypoints[waypoints.size() - 1] - waypoints[waypoints.size() - 2]).normalized()


## 每盏灯自己的朝向。用序号推一个确定的角度，不用随机数。
func _angle_for(index: int) -> float:
	return fposmod(float(index) * 2.399963, TAU)


func _set_energy(value: float) -> void:
	if _glow_material == null:
		return
	_glow_material.emission_energy_multiplier = value
