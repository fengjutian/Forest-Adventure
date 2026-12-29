class_name Player
extends CharacterBody3D
## 第一人称控制器（docs/technical-design.md §4.2）。
##
## 节点结构：
##   Player (CharacterBody3D)
##   ├── CollisionShape3D
##   ├── Body (MeshInstance3D)         程序化躯干 + 双腿，低头时才看得见
##   ├── Head (Node3D)
##   │   ├── Camera3D
##   │   ├── InteractionRay (RayCast3D)
##   │   ├── Flashlight (SpotLight3D)
##   │   └── AudioListener3D
##   ├── FootstepDetector (RayCast3D)
##   ├── StateMachine (Node)
##   └── InteractionSystem (Node)

## 身体模型（PropKit.make_player_body）肩线的高度。
## 站立时相机在 1.62 m，肩线 1.44 m：平视时身体完全在画面外。
const BODY_TOP_HEIGHT := 1.44

## 第三人称相机：吊在角色后上方的弹簧臂上，撞到地形会自己收短。
## 距离从 3.8 收到 3.0：1.8 m 高的角色在 75° 垂直 FOV 下占屏从 ~31% 提到 ~38%，
## 太远的话再精细的模型也看不清。
const THIRD_PERSON_DISTANCE := 3.0
const THIRD_PERSON_HEIGHT := 1.58
const THIRD_PERSON_HEIGHT_CROUCH := 1.05
## 过肩偏移：相机挂在右肩后方，角色略偏左，不是正对后脑勺。
const SHOULDER_OFFSET := 0.45

## 位置突变超过这个距离（米），就当是被传送了（见 `_check_teleport`）。
##
## **为什么是 3 m**：物理是固定 60 Hz 跑的，一帧最多移动半个身位
## （冲刺 ~7 m/s、下落 ~30 m/s，落一帧也就半米），
## 三米远不到；而传送（重生、快速旅行、读档）动辄几十米。
const TELEPORT_DISTANCE := 3.0

## 视角模式。默认第三人称——玩家看得见自己的角色（docs/game-design.md §4.1）。
enum ViewMode { FIRST_PERSON, THIRD_PERSON }

@export var tuning: PlayerTuning

@onready var state_machine: PlayerStateMachine = $StateMachine
@onready var head: Node3D = $Head
@onready var camera: Camera3D = $Head/Camera3D
@onready var camera_pivot: Node3D = $CameraPivot
@onready var spring_arm: SpringArm3D = $CameraPivot/SpringArm3D
@onready var third_camera: Camera3D = $CameraPivot/SpringArm3D/Camera3D
@onready var flashlight: SpotLight3D = $Head/Flashlight
@onready var footstep_detector: RayCast3D = $FootstepDetector
@onready var _collision_shape: CollisionShape3D = $CollisionShape3D

var health: float = 100.0
var stamina: float = 100.0
var flashlight_on: bool = false
var flashlight_battery: float = 100.0
## 已死亡：拒绝继续受伤、拒绝治疗，直到 revive()。
var is_dead: bool = false

## 当前视角模式。瞄准会自动切到第一人称，松开再切回来。
var view_mode: ViewMode = ViewMode.THIRD_PERSON
## 这次第一人称是「瞄准自动切的」还是玩家自己按 V 切的。
var _auto_first_person: bool = false
## 上一帧朝向，用来算转身速率（第三人称的拧身过渡要用）。
var _last_yaw: float = 0.0

var _capsule: CapsuleShape3D
var _crouching: bool = false
var _control_enabled: bool = true
var _mouse_captured: bool = false
var _fall_apex_y: float = 0.0
var _airborne: bool = false
## 上一帧结束时的位置。用来认「这一帧的位置不是走过来的」（见 `_check_teleport`）。
var _last_position: Vector3 = Vector3.ZERO
var _last_stamina_broadcast: float = -1.0
var _last_health_broadcast: float = -1.0
var _stamina_regen_blocked: bool = false
var _stamina_regen_timer: float = 0.0
## 视角灵敏度倍率。瞄准时由弓调低。
var look_sensitivity_scale: float = 1.0
## 望远镜是不是举着。举着的时候切第一人称、弓不能瞄准。
##
## **它和弓的瞄准互斥**：两样东西都写同一个相机的视野，
## 同时开着画面会在两个焦距之间来回跳。
var observing: bool = false
## 举着望远镜时的移速倍率（由望远镜写）。
var observation_speed_scale: float = 1.0
## 噪声计时：受击、射箭等会短暂暴露位置。
var _noise_timer: float = 0.0

## 掉出世界的兜底检测。
##
## 传送 / 重生到还没建好碰撞的区块时，玩家会一路下落（实测能到 -53 m/s），
## 而且永远落不到底——地形是单面凹网格，从下面穿过去就再也碰不到。
## 每 0.5 s 采样一次脚下高度场，掉到地面以下就把人拉回来。
## 采样频率低到几乎不要钱，但能兜住所有「瞬移到空区块」的路径。
const VOID_CHECK_INTERVAL := 0.5
const VOID_MARGIN := 3.0
var _void_check_timer: float = 0.0

## 第一人称走路的镜头运动。相机初始位置（通常是 0，但不要假设）。
var _camera_rest_position: Vector3 = Vector3.ZERO
var _bob_phase: float = 0.0
var _bob_weight: float = 0.0
var _land_dip: float = 0.0
var _was_airborne: bool = false
## 上一物理帧是否站在地上：下坡吸附只在「刚离开地面」时生效
var _was_grounded: bool = false
## 本帧是否靠吸附贴回地面（move_and_collide 之后 is_on_floor 还没刷新）
var _snapped_this_frame: bool = false
var _prev_velocity_y: float = 0.0

## 一步要走多远才响一声（米）。
##
## **不是按真人步幅（0.7 m）**：本项目的走路速度是 4.5 m/s，
## 是真人步行的三倍多——照搬真人步幅的话，脚步会变成机关枪。
## 这里按**节奏**定：4.5 m/s 每秒 2.25 步（正常步行），
## 冲刺 7 m/s 每秒 3.5 步（跑步），蹲行 2.2 m/s 每秒 1.1 步。
const FOOTSTEP_STRIDE := 2.0
## 一次移动超过这个距离就算「传送」，不响脚步。
## 传送与重生不是走路——凭空一声「咔」只会让人以为踩到了什么。
const FOOTSTEP_TELEPORT_DISTANCE := 4.0

## 走过的距离（累积到 FOOTSTEP_STRIDE 就响一步）。
var _stride_accum: float = 0.0
## 上一帧的位置，用来量这一帧实际走了多远。
var _last_stride_position: Vector3 = Vector3.ZERO
## 第一帧没有「上一帧位置」，跳过。
var _stride_ready: bool = false


func _ready() -> void:
	if tuning == null:
		tuning = PlayerTuning.new()

	health = tuning.max_health
	stamina = tuning.max_stamina
	flashlight_battery = tuning.flashlight_battery_max

	# 复制一份胶囊体，避免修改共享的导入资源
	_capsule = (_collision_shape.shape as CapsuleShape3D).duplicate()
	_collision_shape.shape = _capsule
	_apply_body_size(false)

	state_machine.state_changed.connect(_on_state_changed)
	EventBus.player_died.connect(_on_died)
	EventBus.item_used.connect(_on_item_used)

	_broadcast_health(true)
	_broadcast_stamina(true)

	# 启动时不捕获鼠标：玩家主动点击画面后才进入视角控制，
	# 否则一启动就夺走鼠标（尤其多屏时非常难受）。
	release_mouse()

	# 记录相机初始局部位置：走路起伏都叠加在它上面，不重置蹲伏改的高度。
	_camera_rest_position = camera.position
	_last_yaw = rotation.y

	_apply_view_settings()
	# 必须无条件应用一次：view_mode 的初始值就是 THIRD_PERSON，
	# 只靠 `_apply_view_settings` 里的「变了才切」会把首次应用整个跳过，
	# 结果相机仍是场景里的第一人称、弓的视图模型也还挂着。
	set_view_mode(ViewMode.THIRD_PERSON if SettingsManager.third_person else ViewMode.FIRST_PERSON)
	SettingsManager.settings_changed.connect(_apply_view_settings)


## 把设置里的视野应用到两台相机与弓。
##
## 弓的瞄准是「基础 FOV ↔ 瞄准 FOV」插值，所以必须把新基值告诉它，
## 否则改完设置一收弓又回到旧视野。
func _apply_view_settings() -> void:
	if camera != null:
		camera.fov = SettingsManager.field_of_view
	if third_camera != null:
		third_camera.fov = SettingsManager.field_of_view
	var bow := get_node_or_null("Bow") as Bow
	if bow != null:
		bow.set_base_fov(SettingsManager.field_of_view)

	var wanted := ViewMode.THIRD_PERSON if SettingsManager.third_person else ViewMode.FIRST_PERSON
	if wanted != view_mode:
		set_view_mode(wanted)


## 切换视角模式。
##
## 第三人称：相机挂在角色后上方的弹簧臂上、显示角色的头与手臂、收起第一人称视图模型。
## 第一人称：回到 Head/Camera3D，弓箭手部模型重新出现。
func set_view_mode(mode: ViewMode) -> void:
	view_mode = mode
	var third := mode == ViewMode.THIRD_PERSON

	if spring_arm != null:
		spring_arm.spring_length = THIRD_PERSON_DISTANCE
		spring_arm.position.x = SHOULDER_OFFSET
	if third_camera != null:
		third_camera.current = third
	if camera != null:
		camera.current = not third

	# 第一人称用低头可见的合并身体；第三人称用拆件角色（能摆腿摆臂）
	var fp_body := get_node_or_null("Body") as Node3D
	if fp_body != null:
		fp_body.visible = not third
	var tp_body := get_node_or_null("ThirdPersonBody") as Node3D
	if tp_body != null:
		tp_body.visible = third

	var bow := get_node_or_null("Bow") as Bow
	if bow != null:
		bow.set_view_model_enabled(not third)

	if not third and camera_pivot != null:
		# 回第一人称时把俯仰还给 Head，避免残留一个偏掉的枢轴
		camera_pivot.rotation.x = head.rotation.x
	EventBus.player_view_changed.emit(third)
	GameLog.info("视角切换", {"mode": "third" if third else "first"})


func is_third_person() -> bool:
	return view_mode == ViewMode.THIRD_PERSON


## 当前真正在渲染的相机。测试与抓图用。
func get_active_camera() -> Camera3D:
	return third_camera if is_third_person() else camera


## V 键：手动切换并写进设置（下次启动沿用）。
func toggle_view_mode() -> void:
	_auto_first_person = false
	var next := ViewMode.FIRST_PERSON if is_third_person() else ViewMode.THIRD_PERSON
	set_view_mode(next)
	SettingsManager.set_third_person(next == ViewMode.THIRD_PERSON)


## 瞄准自动切第一人称、松开切回第三人称。
##
## 弓的视图模型、手部、瞄准 FOV 全部是为第一人称调的；第三人称下不切过去，
## 弓会浮在角色身前，蓄力时还会把角色的手臂放大到屏幕上。
##
## **举望远镜也切第一人称**：窄视野配第三人称，角色会占满屏幕
## （视野越窄，画面里那一块越大）。两者互斥——都改同一个相机的视野。
func _update_view_mode_for_aim() -> void:
	if not _control_enabled or is_dead:
		return
	var aiming := Input.is_action_pressed("aim") and is_mouse_captured() and not observing
	var want_first_person := aiming or observing
	if want_first_person and is_third_person():
		_auto_first_person = true
		set_view_mode(ViewMode.FIRST_PERSON)
	elif not want_first_person and _auto_first_person and not is_third_person():
		_auto_first_person = false
		set_view_mode(ViewMode.THIRD_PERSON)


## 望远镜举起 / 放下。由望远镜节点调用。
func set_observing(value: bool) -> void:
	observing = value


## 望远镜是不是举着。弓与望远镜靠它互斥。
func is_observing() -> bool:
	return observing


## 捕获鼠标，进入第一人称视角控制。
func capture_mouse() -> void:
	_mouse_captured = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


## 释放鼠标，把光标还给玩家。
func release_mouse() -> void:
	_mouse_captured = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func is_mouse_captured() -> bool:
	return _mouse_captured


## Esc 处理：只归还鼠标，不冻结操作。
func handle_escape() -> void:
	release_mouse()


func _notification(what: int) -> void:
	# 窗口失焦时释放鼠标，避免切换到其他程序后光标仍被锁住
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT or what == NOTIFICATION_WM_WINDOW_FOCUS_OUT:
		release_mouse()


func _physics_process(delta: float) -> void:
	_check_teleport(delta)
	_check_void_fall(delta)
	_prev_velocity_y = velocity.y
	if not _control_enabled:
		velocity.x = move_toward(velocity.x, 0.0, tuning.acceleration * delta)
		velocity.z = move_toward(velocity.z, 0.0, tuning.acceleration * delta)
		move_and_slide()
		_update_landing()
		_last_position = global_position
		return

	_update_crouch()
	_update_stamina(delta)
	_update_flashlight(delta)
	_update_noise(delta)
	_update_fall()
	_apply_gravity(delta)
	_update_movement(delta)
	_try_step_up()
	move_and_slide()
	_snap_to_slope(delta)
	_was_grounded = is_on_floor() or _snapped_this_frame
	_update_landing()
	_update_footsteps()
	_update_state()
	_last_position = global_position


## 位置突变 = 被传送了。传送不是坠落，之前那次「起跳最高点」要作废。
##
## **为什么**：坠落伤害算的是「起跳到落地的高度差」，而最高点是在
## **起跳那一刻**记下的。玩家被传送之后（重生、快速旅行、读档、
## 测试里挪位置），那个最高点还留在原地——于是一落地就被算成
## 「从三十米高处摔下来」，白挨一顿摔死伤害；
## 在高处摔死的人重生后落地会被再摔一次，当场再死一遍。
##
## **判据是「与预期位置的差」**：用上一帧的速度推算玩家「应该」到哪，
## 真摔下来时位置与预期是对得上的，不会被误判成传送。
func _check_teleport(delta: float) -> void:
	var expected := _last_position + velocity * delta
	if global_position.distance_to(expected) <= TELEPORT_DISTANCE:
		return
	_airborne = false
	_fall_apex_y = global_position.y


## 高速下坡吸附。
##
## 冲刺下坡时地形下降比重力快，胶囊会离地一小段，看起来像在「蹦」。
## 只在「上一帧还在地上、正在下落、速度够快」时向下探测并贴回地面；
## 探测不到支撑（台阶 / 悬崖）就正常下落，不会把人吸下去。
func _snap_to_slope(delta: float) -> void:
	_snapped_this_frame = false
	if is_on_floor() or not _was_grounded or velocity.y > 0.0:
		return
	var speed := Vector2(velocity.x, velocity.z).length()
	if speed < 2.5:
		return

	var distance := clampf(speed * delta * 3.0, 0.2, 0.7)
	var motion := Vector3(0.0, -distance, 0.0)
	if not test_move(global_transform, motion):
		return

	if move_and_collide(motion) != null:
		velocity.y = 0.0
		_land_dip = 0.0
		# move_and_collide 不会刷新 is_on_floor；手动贴地，否则下一帧又按「空中」处理
		apply_floor_snap()
		_snapped_this_frame = true


## 低矮台阶直接迈上去。
##
## CharacterBody3D 不会自动抬脚：0.25 m 的台阶也会把人顶住，读起来像「撞墙」。
## 判定分三步，任何一步不满足就老实当墙处理：
##   1) 水平方向确实被挡住；
##   2) 抬高 0.33 m 后水平方向畅通；
##   3) 抬高的位置脚下仍有可站的地面（否则会沿着陡壁一路「爬」上去）。
func _try_step_up() -> void:
	if not is_on_floor():
		return
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	if horizontal.length() < 0.5:
		return

	var probe := horizontal.normalized() * 0.18
	var xform := global_transform
	if not test_move(xform, probe):
		return

	var step := 0.33
	var lifted_origin := xform.origin + Vector3(0.0, step, 0.0)
	var lifted := Transform3D(xform.basis, lifted_origin)
	if test_move(lifted, probe):
		return
	var at_step := Transform3D(xform.basis, lifted_origin + probe)
	if not test_move(at_step, Vector3(0.0, -(step + 0.02), 0.0)):
		return

	global_position += Vector3(0.0, step, 0.0)


## 第一人称镜头的呼吸感：只在视角层动，物理与碰撞体不受影响。
func _process(delta: float) -> void:
	_update_camera_motion(delta)
	_update_view_mode_for_aim()
	_update_third_person_locomotion()


## 把水平速度、蹲伏和是否着地喂给第三人称角色，用来摆步态。
func _update_third_person_locomotion() -> void:
	if not is_third_person():
		return
	var tp_body := get_node_or_null("ThirdPersonBody")
	if tp_body == null or not tp_body.has_method("set_locomotion"):
		return
	var horizontal := Vector2(velocity.x, velocity.z).length()
	var yaw := rotation.y
	var turn := wrapf(yaw - _last_yaw, -PI, PI) * 60.0
	_last_yaw = yaw
	tp_body.call("set_locomotion", horizontal, _crouching, is_on_floor(), turn)

	var bow := get_node_or_null("Bow") as Bow
	if bow != null:
		tp_body.call("set_bow_raised", bow.is_charging() or bow.is_aiming())


## 掉出世界的兜底。见 VOID_CHECK_INTERVAL 的说明。
func _check_void_fall(delta: float) -> void:
	_void_check_timer -= delta
	if _void_check_timer > 0.0:
		return
	_void_check_timer = VOID_CHECK_INTERVAL

	var terrain := get_tree().get_first_node_in_group(&"terrain") as Node3D
	if terrain == null or not terrain.has_method("height_at"):
		return
	var ground := float(terrain.call("height_at", global_position.x, global_position.z))
	if global_position.y >= ground - VOID_MARGIN:
		return

	global_position.y = ground + 0.3
	velocity = Vector3.ZERO
	GameLog.warn("玩家掉出世界，已拉回地面", {
		"y": global_position.y, "ground": ground,
	})


# ------------------------------------------------------------------ 第一人称运动

## 走路的镜头起伏：上下、左右、轻微侧倾，落地时补一记下沉。
##
## 只动 Camera3D 的局部变换，不动 Head——蹲伏改的是 Head 高度，
## 两者叠在一起才是「身体蹲下、头还在动」。
func _update_camera_motion(delta: float) -> void:
	if camera == null:
		return
	var speed := Vector2(velocity.x, velocity.z).length()
	var grounded := is_on_floor()
	var moving := clampf(speed / maxf(tuning.walk_speed, 0.01), 0.0, 1.6)
	var target_weight := moving if grounded and _control_enabled else 0.0
	_bob_weight = lerpf(_bob_weight, target_weight, minf(1.0, 7.0 * delta))
	_bob_phase += delta * TAU * (0.75 + speed * 0.13)

	var amplitude := tuning.head_bob_amplitude * _bob_weight
	var side := sin(_bob_phase) * amplitude * 0.55
	var up := sin(_bob_phase * 2.0) * amplitude
	var roll := deg_to_rad(tuning.head_bob_roll_degrees) * sin(_bob_phase) * _bob_weight

	_land_dip = lerpf(_land_dip, 0.0, minf(1.0, 9.0 * delta))
	camera.position = _camera_rest_position + Vector3(side, up - _land_dip, 0.0)
	camera.rotation.z = roll


## 落地检测：用落地前一帧的竖直速度决定下沉幅度。
func _update_landing() -> void:
	var grounded := is_on_floor()
	if grounded and _was_airborne:
		_land_dip = clampf(absf(_prev_velocity_y) * 0.011, 0.0, tuning.head_bob_landing_dip)
		_emit_landing()
	_was_airborne = not grounded


## 脚步：按**走过的距离**累积，跨过一个步幅就发一次。
##
## **为什么按距离而不是按时间**：按时间的话，蹲行和冲刺的步频一样，
## 听着像滑步。按距离的话，步长固定、步频跟着速度走——
## 走 4.5 m/s 是每秒 2.25 步，冲刺 7 m/s 是每秒 3.5 步，蹲行 1.1 步。
##
## **什么时候算一步由玩家决定，不由音频层决定**：这里只管发出事件，
## 「这一步该是什么声音」是音频层的事。
func _update_footsteps() -> void:
	if not _stride_ready:
		_stride_ready = true
		_last_stride_position = global_position
		return

	var moved := Vector2(
		global_position.x - _last_stride_position.x,
		global_position.z - _last_stride_position.z
	).length()
	_last_stride_position = global_position

	# 传送 / 重生：不是走路，不响脚步。
	if moved > FOOTSTEP_TELEPORT_DISTANCE:
		_stride_accum = 0.0
		return

	var grounded := is_on_floor() or _snapped_this_frame
	if not grounded:
		# 在空中没有脚步声。但**不把累积清零**：
		# 跳一下再落地，落地前走的那半步仍然算数。
		return

	_stride_accum += moved
	if _stride_accum < FOOTSTEP_STRIDE:
		return
	_stride_accum -= FOOTSTEP_STRIDE
	_emit_footstep()


## 脚下的表面材质。
##
## 读的是 `FootstepDetector` 那条向下的射线打到的碰撞体上的
## `arrow_surface` 元数据——**箭与脚步共用这一份事实源**。
func _footstep_surface() -> StringName:
	if footstep_detector == null:
		return SurfaceType.FALLBACK
	# 射线上一帧的缓存是移动之前的，必须强制刷新。
	footstep_detector.force_raycast_update()
	if not footstep_detector.is_colliding():
		return SurfaceType.FALLBACK
	return SurfaceType.of(footstep_detector.get_collider(), SurfaceType.FALLBACK)


## 发一步。
##
## **力度跟着速度走**：按冲刺速度归一，所以走路是 0.64、冲刺是 1.0、
## 蹲行是 0.31——蹲着走自然就比走着轻，不用额外的特判。
func _emit_footstep() -> void:
	var speed := Vector2(velocity.x, velocity.z).length()
	var intensity := clampf(speed / maxf(tuning.sprint_speed, 0.01), 0.0, 1.0)
	EventBus.player_footstep.emit(_footstep_surface(), global_position, intensity)


## 发一次落地。
##
## 冲击强度按落地前的竖直速度算：轻轻落地几乎没有声音，
## 从高处砸下来是一声闷响。
func _emit_landing() -> void:
	var impact := clampf(absf(_prev_velocity_y) / 12.0, 0.0, 1.0)
	EventBus.player_landed.emit(_footstep_surface(), global_position, impact)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		if _mouse_captured and _control_enabled:
			_handle_look(event as InputEventMouseMotion)
		return

	if event is InputEventMouseButton and event.is_pressed():
		# 点击画面才捕获鼠标；已捕获时不重复触发
		if not is_mouse_captured():
			capture_mouse()
		return

	if event.is_action_pressed("jump") and _control_enabled and is_on_floor():
		velocity.y = tuning.jump_velocity

	if event.is_action_pressed("flashlight") and _control_enabled:
		toggle_flashlight()

	if event.is_action_pressed("pause"):
		handle_escape()

	if event.is_action_pressed("toggle_view"):
		toggle_view_mode()


# ------------------------------------------------------------------ 移动

func _handle_look(event: InputEventMouseMotion) -> void:
	var sensitivity: float = SettingsManager.mouse_sensitivity
	if sensitivity <= 0.0:
		sensitivity = tuning.mouse_sensitivity
	sensitivity *= look_sensitivity_scale

	rotate_y(-event.relative.x * sensitivity)

	var pitch := -event.relative.y * sensitivity
	if SettingsManager.invert_y:
		pitch = -pitch
	var limit := deg_to_rad(tuning.max_pitch_degrees)
	head.rotation.x = clampf(head.rotation.x + pitch, -limit, limit)
	# 第三人称相机绕着同一个俯仰轴转，否则上下看时相机会不跟手
	if camera_pivot != null:
		camera_pivot.rotation.x = head.rotation.x


func _update_movement(delta: float) -> void:
	var input_dir := Input.get_vector("move_left", "move_right", "move_forward", "move_back")
	var speed := _target_speed()
	var direction := (transform.basis * Vector3(input_dir.x, 0.0, input_dir.y)).normalized()

	var acceleration := tuning.acceleration
	if not is_on_floor():
		acceleration *= tuning.air_control

	var target := direction * speed
	velocity.x = move_toward(velocity.x, target.x, acceleration * delta)
	velocity.z = move_toward(velocity.z, target.z, acceleration * delta)


func _apply_gravity(delta: float) -> void:
	if not is_on_floor():
		velocity.y -= 9.8 * tuning.gravity_scale * delta
	elif velocity.y < 0.0:
		velocity.y = -2.0


func _update_state() -> void:
	if not _control_enabled:
		state_machine.transition_to(PlayerStateMachine.State.DISABLED)
		return
	if not is_on_floor():
		state_machine.transition_to(PlayerStateMachine.State.AIRBORNE)
	elif _crouching:
		state_machine.transition_to(PlayerStateMachine.State.CROUCHING)
	elif _wants_sprint():
		state_machine.transition_to(PlayerStateMachine.State.SPRINTING)
	else:
		state_machine.transition_to(PlayerStateMachine.State.GROUNDED)


# ------------------------------------------------------------------ 状态

func _wants_sprint() -> bool:
	return Input.is_action_pressed("sprint") and stamina > 0.0 and not _crouching


func _target_speed() -> float:
	var base := tuning.walk_speed
	if _crouching:
		base = tuning.crouch_speed
	elif _wants_sprint():
		base = tuning.sprint_speed
	# 举着望远镜要慢下来：放慢脚步才看得清远处有什么。
	return base * observation_speed_scale


func _update_crouch() -> void:
	var want_crouch := Input.is_action_pressed("crouch")
	if want_crouch == _crouching:
		return
	_crouching = want_crouch
	_apply_body_size(_crouching)


func _apply_body_size(crouching: bool) -> void:
	var height: float = tuning.crouch_height if crouching else tuning.stand_height
	var radius: float = tuning.crouch_radius if crouching else tuning.stand_radius
	_capsule.height = height
	_capsule.radius = radius
	_collision_shape.position.y = height * 0.5
	head.position.y = tuning.eye_offset_crouch if crouching else tuning.eye_offset_stand
	# 第三人称枢轴跟着蹲伏一起压低，镜头不会一直停在站立高度
	if camera_pivot != null:
		camera_pivot.position.y = THIRD_PERSON_HEIGHT_CROUCH if crouching else THIRD_PERSON_HEIGHT
	_update_body_scale()


## 身体模型跟着相机高度整体压缩。
##
## 蹲下时相机降到 0.95 m，躯干还在 1.5 m 的话相机会钻进身体里，
## 低头直接看到躯干内壁（背面剔除后是一块空洞）。
## 规则很简单：身体顶端永远略低于相机。
## 脚不动、整体压扁——低多边形灰盒够用，不必去摆真正的蹲姿。
func _update_body_scale() -> void:
	var body := get_node_or_null("Body") as Node3D
	if body == null:
		return
	body.scale.y = clampf((head.position.y - 0.12) / BODY_TOP_HEIGHT, 0.35, 1.0)


func _update_noise(delta: float) -> void:
	if _noise_timer > 0.0:
		_noise_timer = maxf(0.0, _noise_timer - delta)


func _update_stamina(delta: float) -> void:
	if _wants_sprint():
		stamina = maxf(0.0, stamina - tuning.stamina_drain_per_second * delta)
		_stamina_regen_blocked = true
	else:
		if _stamina_regen_blocked:
			_stamina_regen_timer -= delta
			if _stamina_regen_timer <= 0.0:
				_stamina_regen_blocked = false
				stamina = minf(tuning.max_stamina, stamina + tuning.stamina_regen_per_second * delta)
		else:
			stamina = minf(tuning.max_stamina, stamina + tuning.stamina_regen_per_second * delta)
	_broadcast_stamina()


func _update_fall() -> void:
	if is_on_floor():
		if _airborne:
			_airborne = false
			var drop := _fall_apex_y - global_position.y
			if drop > tuning.safe_fall_distance:
				apply_damage((drop - tuning.safe_fall_distance) * tuning.fall_damage_per_meter)
		return

	if not _airborne:
		_airborne = true
		_fall_apex_y = global_position.y
	else:
		_fall_apex_y = maxf(_fall_apex_y, global_position.y)


func _on_state_changed(new_state: PlayerStateMachine.State, _old_state: PlayerStateMachine.State) -> void:
	GameLog.info("玩家状态切换", {"state": state_machine.state_name(new_state)})


# ------------------------------------------------------------------ 生命

func apply_damage(amount: float) -> void:
	if amount <= 0.0 or is_dead:
		return
	health = maxf(0.0, health - amount)
	_broadcast_health()
	GameLog.info("玩家受伤", {"amount": amount, "health": health})
	if health <= 0.0:
		EventBus.player_died.emit()


func heal(amount: float) -> void:
	if amount <= 0.0 or is_dead:
		return
	health = minf(tuning.max_health, health + amount)
	_broadcast_health()


## 体力回复（口粮等消耗品）。
func restore_stamina(amount: float) -> void:
	if amount <= 0.0:
		return
	stamina = minf(tuning.max_stamina, stamina + amount)
	_broadcast_stamina()


## 手电电量补充（备用电池）。
func recharge_flashlight(amount: float) -> void:
	if amount <= 0.0:
		return
	flashlight_battery = minf(tuning.flashlight_battery_max, flashlight_battery + amount)
	GameLog.info("手电电量补充", {"amount": amount, "battery": flashlight_battery})


## 消费品的实际效果在这里落地。
##
## 背包只发 ``item_used``，效果由玩家自己解释——这样背包不依赖 Player，
## NPC / 载具也能复用同一套消耗品定义。
func _on_item_used(item_id: StringName, effect: StringName, amount: float) -> void:
	if is_dead:
		return
	match effect:
		&"heal":
			heal(amount)
		&"stamina":
			restore_stamina(amount)
		&"battery":
			recharge_flashlight(amount)
		_:
			GameLog.warn("未知的物品使用效果", {"item": item_id, "effect": effect})


## 死亡后原地复活：满血满体力、重新接管操作。
##
## 死亡界面在 HUD 上（R 重生 / L 读档 / Q 退出），这里只负责把玩家状态清干净。
func revive() -> void:
	clear_death_state()
	health = tuning.max_health
	stamina = tuning.max_stamina
	_broadcast_health(true)
	_broadcast_stamina(true)
	GameLog.info("玩家已复活", {"health": health})


## 只清「死亡」标记、恢复操作，**不动生命值**。
##
## 读档路径用它：血量与体力已经由存档恢复，再调 revive() 会把人奶满，
## 等于把存档里的受伤状态抹掉。
func clear_death_state() -> void:
	is_dead = false
	set_control_enabled(true)
	# **坠落记录也要清**：玩家是在空中咽的气时，最高点还记在山崖上，
	# 复活后一落地就被算成「从那儿摔下来」——当场再死一次。
	reset_fall_state()


## 把玩家放到某个位置（瞬移）。
##
## **为什么要有这个函数，而不是直接写 `global_position`**：
## 坠落伤害算的是「起跳到落地的高度差」，而最高点是在**起跳那一刻**
## 记下的。玩家被瞬移之后，那个最高点还留在原地——于是他一落地
## 就被算成「从三十米高处摔下来」，白挨一顿摔死伤害：
## 在高处摔死的人重生后会被再摔一次（`revive` → `respawn_player`
## 正好是这个顺序），测试里挪个位置也能摔死人。
##
## **传送不是坠落**：之前那次记录不算数。
##
## 所有传送点都走这里（重生、快速旅行、读档、测试挪位置），
## 免得哪天多一个传送点就漏了复位。
func teleport_to(position: Vector3) -> void:
	global_position = position
	velocity = Vector3.ZERO
	_last_position = position
	reset_fall_state()


## 清掉「正在下落」的记录。
##
## 见 `teleport_to` 的说明：传送与复活之后都要调，
## 否则上一次坠落留下的最高点会被算进这一次。
func reset_fall_state() -> void:
	_airborne = false
	_fall_apex_y = global_position.y


## 消耗体力。蓄力、重击等动作用。
func spend_stamina(amount: float) -> void:
	if amount <= 0.0:
		return
	stamina = maxf(0.0, stamina - amount)
	_broadcast_stamina()


## 制造噪声，持续一段时间内敌人容易听见（docs/combat-and-progression.md §4）。
func notify_noise(duration: float) -> void:
	_noise_timer = maxf(_noise_timer, duration)


## 当前是否在制造噪声。
func is_making_noise() -> bool:
	if _noise_timer > 0.0:
		return true
	if not _control_enabled:
		return false
	return state_machine.current_state == PlayerStateMachine.State.SPRINTING


func _on_died() -> void:
	if is_dead:
		return
	is_dead = true
	set_control_enabled(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _broadcast_health(force: bool = false) -> void:
	if force or absf(health - _last_health_broadcast) > 0.5:
		_last_health_broadcast = health
		EventBus.health_changed.emit(health, tuning.max_health)


func _broadcast_stamina(force: bool = false) -> void:
	if force or absf(stamina - _last_stamina_broadcast) > 0.5:
		_last_stamina_broadcast = stamina
		EventBus.stamina_changed.emit(stamina, tuning.max_stamina)


# ------------------------------------------------------------------ 手电筒

func toggle_flashlight() -> void:
	if not flashlight_on and flashlight_battery <= 0.0:
		GameLog.warn("手电筒电量耗尽")
		return
	flashlight_on = not flashlight_on
	flashlight.visible = flashlight_on
	EventBus.flashlight_toggled.emit(flashlight_on)
	GameLog.info("手电筒切换", {"on": flashlight_on})


func _update_flashlight(delta: float) -> void:
	if not flashlight_on:
		return
	flashlight_battery = maxf(0.0, flashlight_battery - tuning.flashlight_drain_per_second * delta)
	if flashlight_battery <= 0.0:
		flashlight_on = false
		flashlight.visible = false
		EventBus.flashlight_toggled.emit(false)


# ------------------------------------------------------------------ 控制与存档

func set_control_enabled(enabled: bool) -> void:
	_control_enabled = enabled
	if not enabled:
		state_machine.transition_to(PlayerStateMachine.State.DISABLED)


func is_control_enabled() -> bool:
	return _control_enabled


func to_dict() -> Dictionary:
	return {
		"player_transform": {
			"position": [global_position.x, global_position.y, global_position.z],
			"rotation_y": rotation.y,
		},
		"player_state": {
			"health": health,
			"stamina": stamina,
			"flashlight_on": flashlight_on,
			"flashlight_battery": flashlight_battery,
			"crouching": _crouching,
		},
	}


func from_dict(data: Dictionary) -> void:
	var transform_data: Dictionary = data.get("player_transform", {})
	var position: Array = transform_data.get("position", [0.0, 0.0, 0.0])
	if position.size() == 3:
		# **走 teleport_to**：读档也是一次传送，坠落记录得一起清掉
		# （存档里没有速度，传送把速度归零正合适）。
		teleport_to(Vector3(float(position[0]), float(position[1]), float(position[2])))
	rotation.y = float(transform_data.get("rotation_y", 0.0))

	var state: Dictionary = data.get("player_state", {})
	health = float(state.get("health", tuning.max_health))
	stamina = float(state.get("stamina", tuning.max_stamina))
	flashlight_battery = float(state.get("flashlight_battery", tuning.flashlight_battery_max))
	flashlight_on = bool(state.get("flashlight_on", false))
	flashlight.visible = flashlight_on

	var crouching := bool(state.get("crouching", false))
	_crouching = crouching
	_apply_body_size(_crouching)

	_broadcast_health(true)
	_broadcast_stamina(true)
