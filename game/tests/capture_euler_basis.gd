extends SceneTree
## 导出 Godot ``Basis.from_euler()`` 与 ``Basis.scaled()`` 的实际矩阵，
## 用来定 Blender 侧的旋转组合顺序与缩放语义。
##
## Godot 的欧拉角默认顺序是 YXZ，但**「YXZ」到底怎么乘**光看名字猜不出来——
## Blender 的 ``Euler(..., 'YXZ')`` 与 Godot 的 ``Basis.from_euler()``
## 在多轴旋转下不一定同序。
##
## 缩放同理：``Basis.scaled(scale)`` 到底是**局部轴缩放**（先缩再转，R·S）
## 还是**全局轴缩放**（先转再缩，S·R），文档里一句话说不清，
## 而 ``campfire_logs`` 的木柴正好是「Y 轴旋转 + Y 方向压扁」——
## 两种语义下柴堆的朝向完全不一样，地面上的木柴会横过来。
##
## 而多轴旋转恰好是道具里最容易踩坑的地方：营火的柴、帐篷的草叶都有。
## 所以这里把真实矩阵导出来，Python 侧拿去比对。

const CASES: Array[Vector3] = [
	Vector3(0, 70, 78),
	Vector3(0, 140, 96),
	Vector3(12, 40, -25),
	Vector3(-32, 0, 0),
	Vector3(0, 90, 0),
]

## 缩放语义探针：``euler`` 是欧拉角（度），``scale`` 是缩放系数。
## 第一组是营地柴堆的真实参数（Y 轴旋转 + Y 方向压扁），
## 其余几组用来把两种语义的差别放大到一眼可辨。
const SCALED_CASES: Array[Dictionary] = [
	{"euler": Vector3(0, 40, 0), "scale": Vector3(1.0, 0.75, 1.0)},
	{"euler": Vector3(0, 90, 0), "scale": Vector3(1.0, 0.75, 1.0)},
	{"euler": Vector3(30, 20, 10), "scale": Vector3(2.0, 3.0, 4.0)},
	{"euler": Vector3(-32, 0, 0), "scale": Vector3(1.0, 2.0, 3.0)},
]

const OUTPUT_PATH := "res://tests/fixtures/euler_reference.json"


func _initialize() -> void:
	# 看门狗：GDScript 在 `_initialize()` 里出错会当场中断整个函数，
	# 后面的 `quit()` 永远轮不到执行，SceneTree 照常进主循环空转挂死。
	var watchdog := create_timer(60.0)
	watchdog.timeout.connect(func() -> void:
		push_error("capture_euler_basis 超时")
		quit(3))

	var document := {"cases": [], "scaled_cases": []}
	for euler in CASES:
		var basis := Basis.from_euler(Vector3(
			deg_to_rad(euler.x), deg_to_rad(euler.y), deg_to_rad(euler.z)
		))
		document["cases"].append({
			"euler": [euler.x, euler.y, euler.z],
			# Basis 的三根轴向量（= 矩阵的三列）
			"columns": [
				[basis.x.x, basis.x.y, basis.x.z],
				[basis.y.x, basis.y.y, basis.y.z],
				[basis.z.x, basis.z.y, basis.z.z],
			],
		})

	for case in SCALED_CASES:
		var euler: Vector3 = case["euler"]
		var scale: Vector3 = case["scale"]
		var basis := Basis.from_euler(Vector3(
			deg_to_rad(euler.x), deg_to_rad(euler.y), deg_to_rad(euler.z)
		))
		var scaled := basis.scaled(scale)
		document["scaled_cases"].append({
			"euler": [euler.x, euler.y, euler.z],
			"scale": [scale.x, scale.y, scale.z],
			"columns": [
				[scaled.x.x, scaled.x.y, scaled.x.z],
				[scaled.y.x, scaled.y.y, scaled.y.z],
				[scaled.z.x, scaled.z.y, scaled.z.z],
			],
		})

	var file := FileAccess.open(OUTPUT_PATH, FileAccess.WRITE)
	if file == null:
		push_error("写不出 %s" % OUTPUT_PATH)
		quit(2)
		return
	file.store_string(JSON.stringify(document, "  ", false) + "\n")
	file.close()
	print("已写出 %s" % OUTPUT_PATH)
	quit(0)
