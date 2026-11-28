extends Node3D
## 生成资产的预览图：每个资产键一张 PNG。
##
## 用法：godot --path game res://tests/capture_previews.tscn
## 输出：build/screenshots/previews/<key>.png
##
## **为什么需要预览图**
##
## 导入检查器能验结构（COLOR_0、Y-up、贴地、三角面数、预算），
## 但「这个木屋像不像木屋」「柴堆看着别扭吗」只能靠眼睛。
## 而眼睛看的是**渲染结果**，不是数字——
## 顶点位置全对，法线翻了一面，数字一样，画面全反。
##
## **取景是确定的**，所以同一个资产每次拍出来都一样：
## 相机按资产的包围盒自动定距离，方向固定（正前方偏右偏高 3/4 视角）。
## 这样预览图既能给人看，也能当视觉基线比。
##
## **材质跟运行时一致**：顶点色当反照率（`PropKit.painted_material()`），
## 自发光资产（`emissive` 标签）用 `PropKit.glow_material()`——
## 否则预览里的窗玻璃是灰的，运行时却是暖黄的，看不出问题。
##
## 这个场景**不挂 Main**：独立布光与地面，避免营地植被挡住视线。

const OUT_DIR := "res://../build/screenshots/previews"

## 固定抓图分辨率。基线要进 Git 就不能与窗口大小有关。
const CAPTURE_SIZE := Vector2i(512, 512)

## 相机的垂直 FOV（度）。方形视口，水平 FOV 与之相同。
const CAMERA_FOV := 45.0

## 取景留边系数：相机退到「包围球刚好进画面」的这么多倍之外。
const FRAME_MARGIN := 1.25

## 相机的观察方向（从资产指向相机）：右前上方 3/4 视角。
##
## **不能写成 const**：``.normalized()`` 是方法调用，不是常量表达式，
## GDScript 会在解析期直接报 parse error——而脚本加载失败意味着
## 这个场景没有任何退出逻辑，Godot 会带着一个空窗口一直转下去。
var _view_direction: Vector3 = Vector3(0.85, 0.45, 1.0).normalized()

## 每张图之间等几帧：让上一张的材质与阴影落定。
const SETTLE_FRAMES := 3

## 看门狗（秒）。脚本中途出错时的兜底退出。
##
## 这个场景是普通 Node3D（不是 SceneTree 脚本），脚本一加载失败就**没有任何退出逻辑**，
## Godot 会带着一个空窗口一直转下去——CI 上表现为「卡住了」而不是「失败了」。
## 另有一层保险：CI 里用 ``--quit-after`` 限制总帧数。
const WATCHDOG_SECONDS := 180.0

@onready var _camera: Camera3D = $Camera3D


func _ready() -> void:
	var watchdog := get_tree().create_timer(WATCHDOG_SECONDS)
	watchdog.timeout.connect(func() -> void:
		push_error("预览图渲染超过 %d 秒仍未完成，强制退出" % int(WATCHDOG_SECONDS))
		get_tree().quit(3))

	get_window().size = CAPTURE_SIZE
	await get_tree().process_frame
	get_window().size = CAPTURE_SIZE
	for i in 3:
		await get_tree().process_frame

	var out_dir := ProjectSettings.globalize_path(OUT_DIR)
	DirAccess.make_dir_recursive_absolute(out_dir)

	var ground := _make_ground()
	add_child(ground)

	var keys := _asset_keys()
	if keys.is_empty():
		push_error("manifest 里没有资产——先跑 tools/forest_generator/main.py --build")
		get_tree().quit(1)
		return

	var rendered := 0
	for key in keys:
		var mesh := AssetLibrary.mesh_for(key)
		if mesh == null:
			push_error("取不到 '%s' 的网格" % key)
			continue
		if await _capture_one(key, mesh):
			rendered += 1

	print("PREVIEW %d/%d 张已写出：%s" % [rendered, keys.size(), out_dir])
	get_tree().quit(0)


## manifest 里的全部资产键（按 manifest 的顺序）。
func _asset_keys() -> Array[String]:
	var result: Array[String] = []
	var manifest := AssetLibrary.manifest()
	if manifest.is_empty():
		return result
	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		if not key.is_empty():
			result.append(key)
	return result


func _make_ground() -> MeshInstance3D:
	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(200.0, 200.0)
	ground.mesh = plane
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.16, 0.24, 0.13)
	material.roughness = 0.95
	ground.material_override = material
	return ground


## 拍一张：摆好资产、定好相机、等画面稳定、存盘。
func _capture_one(key: String, mesh: Mesh) -> bool:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = _material_for(key)
	add_child(instance)

	var aabb := mesh.get_aabb()
	_frame_camera(aabb)

	for i in SETTLE_FRAMES:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw

	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("无法取得渲染结果（%s）" % key)
		instance.queue_free()
		return false

	var path := ProjectSettings.globalize_path("%s/%s.png" % [OUT_DIR, key])
	if image.save_png(path) != OK:
		push_error("截图写入失败：%s" % path)
		instance.queue_free()
		return false

	print("PREVIEW %-16s 高度 %6.2f m  宽 %6.2f m  min.y %7.3f" % [
		key, aabb.size.y, aabb.size.x, aabb.position.y,
	])
	instance.queue_free()
	return true


## 材质：跟运行时一致。自发光资产用自发光材质。
func _material_for(key: String) -> Material:
	if _is_emissive(key):
		return PropKit.glow_material(Color(1.0, 0.75, 0.42), 2.2)
	return PropKit.painted_material()


func _is_emissive(key: String) -> bool:
	var manifest := AssetLibrary.manifest()
	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var info := entry as Dictionary
		if str(info.get("key", "")) != key:
			continue
		var tags: Variant = info.get("tags", [])
		return tags is Array and (tags as Array).has("emissive")
	return false


## 按包围盒定相机：包围球刚好进画面。
func _frame_camera(aabb: AABB) -> void:
	var center := aabb.get_center()
	var radius := maxf(aabb.size.length() * 0.5, 0.25)
	var distance := radius * FRAME_MARGIN / tan(deg_to_rad(CAMERA_FOV) * 0.5)
	_camera.fov = CAMERA_FOV
	_camera.position = center + _view_direction * distance
	_camera.look_at(center, Vector3.UP)
	_camera.far = maxf(distance * 4.0, 200.0)
