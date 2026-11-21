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

var _torso: MeshInstance3D
var _head: MeshInstance3D
var _shoulder_l: Node3D
var _shoulder_r: Node3D
var _hip_l: Node3D
var _hip_r: Node3D
var _held_bow: MeshInstance3D

var _phase: float = 0.0
var _time: float = 0.0
var _speed: float = 0.0
var _crouching: bool = false
var _grounded: bool = true
## 转身速度（度/秒，带符号）：用来让躯干比腿慢半拍，读起来像「转身」而不是整体旋钮。
var _turn: float = 0.0
## 蓄力/瞄准时把持弓手抬起来，别让弓一直垂在身侧。
var _bow_raised: bool = false


func _ready() -> void:
	_shared_material = PropKit.painted_material()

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
	_held_bow.position = Vector3(0.0, -0.60, 0.03)
	# 弓在网格里是竖着的（沿 Y 展开）；只做一点侧倾与前倾，别让它横躺在身侧
	_held_bow.rotation_degrees = Vector3(-8.0, -18.0, 0.0)
	_shoulder_l.add_child(_held_bow)


var _shared_material: Material


## 只创建网格节点，**不挂到树上**：躯干/头挂在本节点，四肢要挂在各自的枢轴下。
func _mesh(mesh: Mesh, node_name: String) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	instance.material_override = _shared_material
	return instance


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


func get_held_bow() -> MeshInstance3D:
	return _held_bow
