extends Node3D
## 远景天际线（SkyRidge）的实拍探针。
##
## 用法（**不能加 --headless**：headless 没有图形后端，拿不到画面）：
## godot --path game res://tests/probe_ridge.tscn --disable-vsync
##
## 输出：build/tmp/ridge_probe*.png
##
## 一次拍五张，为的是回答几个关键问题：
##
## A 标准雾（交付状态就该长这样）
## B 关雾——和 A 比，山脊变了就说明环境雾作用到了它
## C 红雾——最直白的判据：山脊被染红就是被雾吃到了
## D set_tone(红, 红, 0)——验证 set_tone 真的把 uniform 送进了着色器
## E set_tone(中灰, 中灰, 0)——验证颜色空间的处理方式（转没转 sRGB）
##
## 另外每张图都会在中轴列上找「天空 → 山脊」那道突变边，
## 打印边缘位置与山脊上的取样颜色，方便核对轮廓位置与浓淡。

const OUT_DIR := "res://../build/tmp"

## 每张图渲染几帧。等第一帧不够：着色器编译、天空更新都要时间。
const FRAMES := 12


func _ready() -> void:
	await get_tree().process_frame

	var world_environment := $WorldEnvironment as WorldEnvironment
	var environment := world_environment.environment
	if environment == null:
		push_error("探针场景缺少 Environment")
		get_tree().quit(1)
		return

	var ridge := get_tree().get_first_node_in_group(&"sky_ridge") as SkyRidge
	if ridge == null:
		push_error("场景里没有 sky_ridge 组成员")
		get_tree().quit(1)
		return

	_report_scene(ridge)

	# A：标准雾——交付状态就该长这样。
	await _shoot("ridge_probe", environment)

	# B：关雾——和 A 逐像素比，山脊变了就说明环境雾作用到了它。
	environment.fog_enabled = false
	await _shoot("ridge_probe_nofog", environment)

	# C：红雾——最直白的判据：山脊被染红就是被雾吃到了。
	environment.fog_enabled = true
	environment.fog_light_color = Color(1.0, 0.0, 0.0)
	await _shoot("ridge_probe_fogred", environment)

	# D：set_tone 通路——uniform 送不到着色器的话，这张图和 A 没区别。
	environment.fog_enabled = false
	ridge.set_tone(Color(1.0, 0.0, 0.0), Color(1.0, 0.0, 0.0), 0.0)
	await _shoot("ridge_probe_setred", environment)

	# E：颜色空间——中灰 0.5 若被当成线性值，山脊该显示在 0.6 上下；
	# 若被当成 sRGB 转到线性（0.214），就该显示在 0.4 上下。
	ridge.set_tone(Color(0.5, 0.5, 0.5), Color(0.5, 0.5, 0.5), 0.0)
	await _shoot("ridge_probe_setgray", environment)

	get_tree().quit(0)


func _report_scene(ridge: SkyRidge) -> void:
	var mesh_instance := ridge.get_node_or_null("RidgeMesh") as MeshInstance3D
	if mesh_instance == null or mesh_instance.mesh == null:
		push_error("SkyRidge 没有建出网格")
		return
	var mesh := mesh_instance.mesh
	var triangles := 0
	for surface in mesh.get_surface_count():
		triangles += mesh.surface_get_array_index_len(surface) / 3
	print("山脊：顶点 %d 三角形 %d 表面 %d" % [
		mesh.surface_get_array_len(0), triangles, mesh.get_surface_count(),
	])


func _shoot(shot_name: String, _environment: Environment) -> void:
	for _i in FRAMES:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw

	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("拿不到渲染结果")
		return

	var path := ProjectSettings.globalize_path("%s/%s.png" % [OUT_DIR, shot_name])
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var saved := _to_display_image(image)
	if saved.save_png(path) != OK:
		push_error("截图写入失败：%s" % path)
		return

	print("[%s] %dx%d 格式 %s → %s" % [shot_name, saved.get_width(), saved.get_height(),
		image.get_format(), path])
	_report_column(shot_name, saved)
	_report_calibration(shot_name, saved)


## 取色标定方块（中轴左侧那块 50% 灰）的像素。
##
## 引擎这条链路上「sRGB→线性→色调映射→sRGB 编码」到底走了哪几步，
## 靠这个方块就能定死：
##   显示值 0.50 = 没转没压；0.41 = 走了色调映射；0.14 = 只压没编码。
## 调山脊颜色必须知道走的是哪条。
func _report_calibration(shot_name: String, image: Image) -> void:
	var camera := $Camera3D as Camera3D
	var calibration := $Calibration as MeshInstance3D
	if camera == null or calibration == null:
		return
	var point := camera.unproject_position(calibration.global_position)
	var x := clampi(int(point.x), 0, image.get_width() - 1)
	var y := clampi(int(point.y), 0, image.get_height() - 1)
	print("  [%s] 色标(50%%灰) 屏幕(%d,%d) = %s" % [
		shot_name, x, y, image.get_pixel(x, y)])


## 视口纹理是线性 HDR 的话，存 PNG 前要按 sRGB 编码回显示数值，
## 否则存出来的图会比屏幕上暗一截。
func _to_display_image(image: Image) -> Image:
	var copy := image.duplicate()
	if copy.get_format() == Image.FORMAT_RGBAH or copy.get_format() == Image.FORMAT_RGBAF:
		copy.linear_to_srgb()
	copy.convert(Image.FORMAT_RGBA8)
	return copy


## 在画面中轴线上找「天空 → 山脊」的那道突变边，并打印取样颜色。
func _report_column(shot_name: String, image: Image) -> void:
	var column := image.get_width() / 2
	var edge := -1
	for y in range(1, image.get_height()):
		var above := _luma(image.get_pixel(column, y - 1))
		var here := _luma(image.get_pixel(column, y))
		if above - here > 0.08:
			edge = y
			break
	if edge < 0:
		print("  [%s] 中轴线上没找到山脊边缘（画面可能是空的）" % shot_name)
		return
	print("  [%s] 山脊上缘 y=%d" % [shot_name, edge])
	for offset in [0, 20, 60, 110]:
		var y := mini(edge + offset, image.get_height() - 1)
		print("    y=%d %s" % [y, image.get_pixel(column, y)])
	var sky_y := maxi(edge - 40, 0)
	print("    天空 y=%d %s" % [sky_y, image.get_pixel(column, sky_y)])


func _luma(color: Color) -> float:
	return color.r * 0.2126 + color.g * 0.7152 + color.b * 0.0722
