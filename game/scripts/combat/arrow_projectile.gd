class_name ArrowProjectile
extends Node3D
## 箭矢：带弹道的投射物（docs/combat-and-progression.md §5）。
##
## 自己积分位置并做射线检测，不用刚体：
## 箭速可达 40 m/s 以上，物理帧之间会穿过去，手动射线更可靠，
## 也方便精确取命中点来判断弱点。
##
## 箭矢无限供应（docs/archery-and-realism.md §2），
## 所以箭不消耗、不回收——但**它留在世界里**：
## 射偏的箭插在树干上，玩家能看见自己偏了多少；
## 一路走一路射，森林里插着你射过的箭。
## 这是"我来过"最直接的证据，比任何数值系统都更能造出真实感。

signal hit(target: Node, damage: float, is_weakpoint: bool)
signal missed()

@export var damage: float = 32.0
## 初速区间，取决于蓄力。
@export var min_speed: float = 16.0
@export var max_speed: float = 42.0
## 重力加速度。
@export var gravity: float = 9.8
## 存活时间（秒）。飞行中超过这么久就消失。
@export var lifetime: float = 25.0
## 命中后停留多久再消失。小于 0 表示永久留下。
@export var stuck_duration: float = -1.0
## 命中后的余震幅度（弧度）。箭杆插进去时其实还在抖。
@export var wobble_strength: float = 0.06
## 余震衰减速度（弧度/秒）。
@export var wobble_decay: float = 7.0

## 插在地上的箭所在的分组。
const STUCK_GROUP := &"stuck_arrow"
## 箭的碰撞掩码：世界层 + 敌人层 + 树（相机遮挡层）。
##
## **写在这里而不是散在调用处**：冒烟测试要挑一条「箭真的走得通」的弹道，
## 用的是同一套判定（见 `test_smoke.gd` 的 `_shot_hits_wolf`）。
## 掩码各写一份的话，改了箭这边而测试那边没改，
## 测试挑的路就可能挡着树——箭照样飞出去，测试照样绿。
const COLLISION_MASK := 1 | 8 | 16
## 场上同时存在的箭矢上限。超出的最早那支会消失——
## 森林里插满几千支箭既不真实也会拖垮场景。
const MAX_STUCK_ARROWS := 40

# --- 命中面材质（docs/archery-and-realism.md §4 P0-2）------------------------
#
# **同一支箭插在不同东西上，表现应该不一样**：
# 插进土里是斜的，钉在树干上是垂直的，砸在石头上会弹开，掉进水里会沉。
# 不区分材质的话，箭插在哪都一样——玩家就看不出自己射得好不好。
#
# 材质由碰撞体上的 `arrow_surface` 元数据决定；
# 没标的（地形）按泥土算。
#
# **名字本身是共享的**（`SurfaceType`）：箭、脚步、粒子认的是同一组名字。

## 泥土 / 草地：沿入射方向斜插进去。
const SURFACE_SOIL := SurfaceType.SOIL
## 树干 / 木质：垂直于表面钉入。
const SURFACE_WOOD := SurfaceType.WOOD
## 石头：硬目标，箭弹开掉落。
const SURFACE_STONE := SurfaceType.STONE
## 金属：发电机、灯柱、无线电这类硬目标，箭弹开掉落。
const SURFACE_METAL := SurfaceType.METAL
## 水面：箭沉进去，不留下。
const SURFACE_WATER := SurfaceType.WATER
## 敌人：留在命中点，随敌人移动。
const SURFACE_ENEMY := SurfaceType.ENEMY

## 发射序号。用来判断哪支箭更早插下。
static var _spawn_serial: int = 0

var velocity: Vector3 = Vector3.ZERO

var _age: float = 0.0
var _stuck: bool = false
var _stuck_timer: float = 0.0
var _serial: int = 0
## 钉住那一刻的朝向，余震围绕它摆动。
var _stuck_basis: Basis = Basis.IDENTITY
var _wobble_angle: float = 0.0
var _wobble_speed: float = 0.0
## 箭插在谁身上（命中环境时为 null）。
##
## 命中敌人后箭挂到敌人节点下，狼跑箭跟着跑；
## 狼倒下时再脱开，留在它倒下的地方。
var _host: EnemyBase = null
## 破空声起了没有。第一帧才起（`launch()` 时箭还没入树）。
var _whoosh_started: bool = false


func _ready() -> void:
	_serial = _spawn_serial
	_spawn_serial += 1

	var mesh := MeshInstance3D.new()
	mesh.name = "ArrowMesh"
	# 全场共用同一份网格与材质：每支箭重新拼网格要 1.38 ms（带渲染后端），
	# 箭留下来之后场上最多 40 支，逐支重建就是几十毫秒的主线程卡顿。
	mesh.mesh = PropKit.shared_arrow_mesh()
	mesh.material_override = PropKit.shared_painted_material()
	# 一支插在土里的箭不需要往 4 级阴影贴图里各画一遍：
	# 实测 40 支箭会多出约 235 个 draw call，大半来自阴影 pass。
	mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mesh)


## 发射。direction 为世界方向，power 为蓄力比例 0~1。
func launch(direction: Vector3, power: float) -> void:
	velocity = direction.normalized() * lerpf(min_speed, max_speed, clampf(power, 0.0, 1.0))


## 破空声的循环通道名。**每支箭一个**——同时有好几支箭在飞，
## 共用一个通道的话第二支箭会把第一支的声音顶掉。
func _whoosh_channel() -> StringName:
	return StringName("arrow_%d" % _serial)


## 起破空声，并跟着速度调音高。
##
## **第一帧才起**：`launch()` 是在箭入树之前调用的，
## 那时候播放器还没进场景树，起不来。
func _update_whoosh() -> void:
	if _whoosh_started:
		# 破空声的音高跟着速度走：箭飞得越快，声音越高。
		var speed_ratio := clampf(velocity.length() / maxf(max_speed, 0.01), 0.0, 1.5)
		Sfx.set_loop_pitch(_whoosh_channel(), lerpf(0.75, 1.35, speed_ratio / 1.5))
		Sfx.set_loop_position(_whoosh_channel(), global_position)
		return
	_whoosh_started = true
	Sfx.start_loop_at(_whoosh_channel(), &"arrow_whoosh", global_position)


## 停破空声。
func _stop_whoosh() -> void:
	if not _whoosh_started:
		return
	_whoosh_started = false
	Sfx.stop_loop(_whoosh_channel())


## 让箭身对准一个世界方向（箭尖是 -Z）。
##
## 不能直接 look_at(..., Vector3.UP)：方向和 UP 平行时（箭垂直扎进地面、
## 或者被射上天）look_at 会退化，Godot 会报错并留下一个乱转的朝向。
func face(direction: Vector3) -> void:
	var dir := direction.normalized()
	if dir.length_squared() < 0.000001:
		return
	var up := Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.999 else Vector3.RIGHT
	look_at(global_position + dir, up)


func _physics_process(delta: float) -> void:
	if _stuck:
		_stop_whoosh()
		_stuck_timer -= delta
		if stuck_duration >= 0.0 and _stuck_timer <= 0.0:
			queue_free()
			return
		_apply_wobble(delta)
		return

	_age += delta
	if _age >= lifetime:
		_stop_whoosh()
		queue_free()
		return

	_update_whoosh()

	var step := velocity * delta
	var from := global_position
	var to := from + step

	var space := get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	# 世界层 + 敌人层 + 树（相机遮挡层）。
	#
	# **树这一层以前是不打箭的**：树只在近景有碰撞体，而且挂在第 16 层
	# （相机遮挡用），箭的掩码里没有它 → 箭直接穿过树干。
	# 「射偏的箭插在树干上，玩家能看见自己偏了多少」这条设计根本没兑现。
	query.collision_mask = COLLISION_MASK
	query.collide_with_areas = false

	var result := space.intersect_ray(query)
	if not result.is_empty():
		_apply_hit(result)
		return

	global_position = to
	velocity.y -= gravity * delta

	# 让箭矢始终指向飞行方向
	if velocity.length_squared() > 0.01:
		face(velocity)


## 命中后的余震。箭杆插进去时还在抖，几百毫秒后静止。
func _apply_wobble(delta: float) -> void:
	if _wobble_speed <= 0.001:
		# 抖动停了就没有继续跑物理帧的理由。
		# 留痕是永久的，40 支箭每帧各跑一次脚本是白烧；
		# 但若设了存活时限，还得留着 _physics_process 数倒计时。
		if stuck_duration < 0.0:
			set_physics_process(false)
		return
	_wobble_angle += _wobble_speed * delta
	_wobble_speed = maxf(0.0, _wobble_speed - wobble_decay * delta)
	var wobble := Basis.from_euler(Vector3(_wobble_angle, 0.0, 0.0))
	global_transform = Transform3D(_stuck_basis * wobble, global_position)


func _apply_hit(result: Dictionary) -> void:
	var collider: Object = result.get("collider")
	var hit_point: Vector3 = result.get("position", global_position)
	# **碰撞法线**以前没读——箭一律顺着入射方向插进去，
	# 于是钉在树干上时箭是斜的，看起来像蹭上去而不是钉进去。
	var normal: Vector3 = result.get("normal", Vector3.ZERO)

	if collider is EnemyBase:
		var enemy := collider as EnemyBase
		var is_weak := enemy.is_weak_point(hit_point)
		var kind := EnemyBase.DamageKind.WEAKPOINT if is_weak else EnemyBase.DamageKind.NORMAL
		# 效果先生成：它挂世界空间，不会被箭带走，
		# 但先生成能让命中那一瞬间的顺序一致（效果 → 伤害 → 命中事件）。
		_spawn_impact(SURFACE_ENEMY, hit_point, normal)
		enemy.apply_damage(damage, kind, hit_point)
		hit.emit(enemy, damage, is_weak)
		# 插在敌人身上：垂直于体表，箭尾露在外面。
		# 法线拿不到时退回入射方向。
		if normal.length_squared() > 0.01:
			_stick(hit_point, normal)
		else:
			_stick(hit_point, -velocity.normalized())
		_follow(enemy)
		# 事件在命中效果生效之后才发：订阅者（音频层）
		# 拿到信号时，箭的姿态已经是命中后的样子。
		EventBus.arrow_impact.emit(SURFACE_ENEMY, hit_point)
		return

	var surface := _surface_of(collider)

	# 命中效果在箭做任何事之前生成（弹开、钉住、沉掉都不影响它）。
	_spawn_impact(surface, hit_point, normal)

	match surface:
		SURFACE_STONE, SURFACE_METAL:
			# 硬目标不该插住：箭弹开，掉到别的地方去。
			_bounce(hit_point, normal)
		SURFACE_WATER:
			# 沉进水里：一支箭浮在水面上是最明显的「假」。
			_stop_whoosh()
			queue_free()
		SURFACE_WOOD:
			# 垂直于表面钉入。
			if normal.length_squared() > 0.01:
				_stick(hit_point, normal)
			else:
				_stick(hit_point, -velocity.normalized())
		_:
			# 泥土：沿入射方向斜插进去。
			_stick(hit_point, -velocity.normalized())

	EventBus.arrow_impact.emit(surface, hit_point)
	hit.emit(null, 0.0, false)
	missed.emit()


## 生成命中效果（碎屑 / 尘土 / 火花 / 水花 / 血雾）。
##
## **挂世界空间，不挂箭**：命中敌人的箭会跟着敌人跑，
## 挂在箭上的效果会被带着走——半秒后尘土还在狼身上飘。
## 挂到场景根上就不会。
func _spawn_impact(surface: StringName, hit_point: Vector3, normal: Vector3) -> void:
	var host: Node = get_tree().current_scene
	if host == null:
		host = get_parent()
	if host == null:
		return
	# 火花要朝来箭的方向飞回去，所以速度也得传过去。
	ImpactEffect.spawn(surface, hit_point, normal, velocity, host)


## 命中面的材质。优先读碰撞体上的 `arrow_surface` 元数据，没标的按泥土算。
##
## **元数据怎么读是共享的**（`SurfaceType`）：箭与脚步读的是同一份事实源，
## 不然「木头」迟早在一边是 wood、另一边是 timber。
func _surface_of(collider: Object) -> StringName:
	if collider == null:
		return SURFACE_SOIL
	if collider is EnemyBase:
		return SURFACE_ENEMY
	return SurfaceType.of(collider, SURFACE_SOIL)


## 在硬表面上弹开。
##
## 箭不插住，改成沿法线反射后继续飞——
## 掉到别处（比如地上）再插住，这本身就是「打偏了」的证据。
func _bounce(point: Vector3, normal: Vector3) -> void:
	if normal.length_squared() < 0.01:
		return
	var n := normal.normalized()
	velocity = velocity.bounce(n) * 0.35
	# 沿法线推出一点，避免下一帧的射线又撞在同一张表面上。
	global_position = point + n * 0.05
	if velocity.length_squared() > 0.01:
		face(velocity)


func _stick(point: Vector3, normal: Vector3) -> void:
	_stop_whoosh()
	_stuck = true
	_stuck_timer = stuck_duration
	velocity = Vector3.ZERO
	if normal.length_squared() < 0.01:
		global_position = point
		_after_stick()
		return
	var outward := normal.normalized()
	# 箭尾在网格原点，箭身朝 -Z 伸出 0.59 m（PropKit._bow_arrow_parts）。
	# 钉住时把箭尾留在表面外 0.30 m：约一半插进去、一半露在外面，
	# 不然以原点定位会把整支箭埋进墙里，只剩一个看不见的点。
	global_position = point + outward * 0.30
	face(-outward)
	_after_stick()


## 钉住之后的收尾：记下朝向、起余震、进分组、清理超量的旧箭。
func _after_stick() -> void:
	_stuck_basis = global_transform.basis
	_wobble_speed = wobble_strength * 12.0
	_wobble_angle = 0.0
	add_to_group(STUCK_GROUP)
	_enforce_stuck_limit()


## 把箭挂到命中的敌人身上，让它随敌人移动。
##
## 只钉在世界坐标的话，狼一跑开，箭就悬在它刚才站的地方：
## 命中那一瞬间看着对，半秒后就是一支浮在半空的箭。
## 挂到敌人节点下，敌人走、转头、倒下，箭都跟着；
## 敌人倒下时再脱开（见 _on_host_died），留在尸体旁边。
func _follow(host: EnemyBase) -> void:
	if host == null or not is_inside_tree() or host == get_parent():
		return
	_host = host
	if not host.died.is_connected(_on_host_died):
		host.died.connect(_on_host_died)
	reparent(host, true)


## 背上的敌人倒下了：脱开、留在原地。
func _on_host_died(host: EnemyBase) -> void:
	if host == null or host != _host:
		return
	_host = null
	var world := host.get_parent()
	if world != null and is_inside_tree():
		reparent(world, true)


## 场上箭矢数量上限。超出时最早插下的那支消失。
func _enforce_stuck_limit() -> void:
	var arrows := get_tree().get_nodes_in_group(STUCK_GROUP)
	if arrows.size() <= MAX_STUCK_ARROWS:
		return
	var oldest: ArrowProjectile = null
	for node in arrows:
		var candidate := node as ArrowProjectile
		if candidate == null:
			continue
		if oldest == null or candidate._serial < oldest._serial:
			oldest = candidate
	if oldest != null and oldest != self:
		oldest.queue_free()


## 这支箭是否已经插在地上。
func is_stuck() -> bool:
	return _stuck


## 供测试用：场上有多少支插着的箭。
static func count_stuck(tree: SceneTree) -> int:
	return tree.get_nodes_in_group(STUCK_GROUP).size()
