class_name Binoculars
extends Node
## 望远镜（docs/game-design.md §4.2 探索工具）。
##
## **它是「看得见」的那一半**：举起来，视野收窄、鼠标变慢、脚步变慢，
## 远处那些原本只是一团轮廓的东西才认得出是什么。
## 「记下来」的那一半是相机（`FieldRecorder`）。
##
## **与弓互斥**：两样东西都写同一个相机的视野，
## 同时举着的话画面会在两个焦距之间来回跳。
## 所以举弓时望远镜不响应，反过来也一样。
##
## **举起来要切第一人称**：窄视野配第三人称，角色会占满屏幕
## （视野越窄，画面里那一块越大）。这跟举弓切第一人称是同一个道理。
##
## ## 视野是谁写的
##
## 视野有三个写者：设置（基准）、弓（瞄准焦距）、望远镜（望远焦距）。
## 三者串起来是「基准 → 瞄准 → 望远」，但**弓与望远镜互斥**，
## 同一时刻只有一个在写。写权不清的话，画面会一帧一个焦距地抖。

## 分组。测试用它找这件工具。
const GROUP := &"binoculars"

## 举起来时的视野（度）。越小看得越远。
##
## **18° 约等于 8 倍放大**：这个世界的雾林能见度上限是 70 m，
## 18° 的视野在 200 m 外还有可辨认的轮廓，够认出一个地标是什么。
@export var binocular_fov: float = 18.0
## 举起来时的鼠标灵敏度倍率。
@export var sensitivity_scale: float = 0.30
## 举起来时的移速倍率。
##
## **举着望远镜走路要慢**：真实世界里举着望远镜没法快走，
## 而且放慢脚步才看得清远处有什么。
@export var speed_scale: float = 0.45
## 举起 / 放下的快慢（每秒走多少）。
@export var raise_rate: float = 9.0

var _player: Player = null
var _camera: Camera3D = null
## 当前是不是举着（玩家的意图）。
var _raised: bool = false
## 举起进度 0→1。放下时反向走回来，视野是连续过渡的。
var _raise_t: float = 0.0
## 视野基准（设置里的那个）。
var _base_fov: float = 75.0


func _ready() -> void:
	add_to_group(GROUP)
	_player = get_tree().get_first_node_in_group(&"player") as Player
	if _player == null:
		# 玩家还没进树时先挂着，等它进来再找。
		await get_tree().process_frame
		_player = get_tree().get_first_node_in_group(&"player") as Player
	if _player == null:
		GameLog.error("望远镜找不到玩家")
		return
	_camera = _player.get_node_or_null("Head/Camera3D") as Camera3D
	_base_fov = SettingsManager.field_of_view

	# **比玩家与弓先处理**：弓每帧写视野，
	# 望远镜晚一帧才写的话，两者交接的那一帧会闪一下。
	process_priority = -20


func _process(delta: float) -> void:
	if _player == null:
		return
	_base_fov = SettingsManager.field_of_view

	var want := _wants_raised()
	if want != _raised:
		_raised = want
		_player.set_observing(_raised)

	_raise_t = move_toward(_raise_t, 1.0 if _raised else 0.0, raise_rate * delta)
	_player.observation_speed_scale = speed_scale if _raised else 1.0

	# **只在举起过程中写视野**：放下之后要把基准视野还回去，
	# 但还回去之后就该闭嘴——弓要瞄准的时候，视野归弓写。
	if _raise_t > 0.0:
		_apply_fov()
	else:
		if _camera != null and not is_equal_approx(_camera.fov, _base_fov):
			_camera.fov = _base_fov
		# **灵敏度也一起还回去**：视野还回去了、鼠标却还是 0.30 倍，
		# 玩家会以为游戏卡了。
		# **不能指望弓来复位**：玩家没带弓时弓那套会提前返回、根本不写这个值，
		# 灵敏度就会永远停在 0.30 上——而症状和「望远镜没放下」一模一样。
		_player.look_sensitivity_scale = 1.0


## 现在该不该举起来。
func _wants_raised() -> bool:
	return blocking_reason() == ""


## 举不起来的原因。空字符串 = 可以举。
##
## **把它做成一个方法而不是塞在 `_wants_raised` 里**：那样一旦举不起来，
## 排查就只能靠猜（是键没按上？鼠标没捕获？弓还举着？），
## 而这里能一句话说出到底是哪一条。
func blocking_reason() -> String:
	if _player == null:
		return "找不到玩家"
	if _player.is_dead:
		return "玩家已死亡"
	if not _player.is_control_enabled():
		return "操作被关掉了"
	if not Input.is_action_pressed("binocular"):
		return "没按住望远镜键"
	if not _player.is_mouse_captured():
		return "鼠标没捕获（没在看着画面）"
	var bow := _player.get_node_or_null("Bow") as Bow
	if bow != null and bow.is_aiming():
		return "弓还举着（两者互斥）"
	return ""


## 把视野推到望远焦距。
##
## **灵敏度也一起压**：视野窄了，同样的鼠标位移会甩得更远，
## 不压灵敏度的话，望远镜根本没法用。
##
## **灵敏度跟着视野一起走**（不是举到一半才生效）：放下时它跟着回到 1.0，
## 不留在 0.30 上——那种「画面恢复了、手却还是慢的」很难让人看出原因。
func _apply_fov() -> void:
	if _camera == null:
		return
	_camera.fov = lerpf(_base_fov, binocular_fov, _raise_t)
	_player.look_sensitivity_scale = lerpf(1.0, sensitivity_scale, _raise_t)


## 望远镜是不是举着。
func is_raised() -> bool:
	return _raised


## 举起进度 0→1。测试用它判断「举到位了没有」。
func raise_progress() -> float:
	return _raise_t


## 当前视野。测试用。
func current_fov() -> float:
	return _camera.fov if _camera != null else 0.0
