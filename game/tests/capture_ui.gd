extends Node
## 抓 HUD 面板的画面：背包与死亡界面。
##
## 用法：godot --path game res://tests/capture_ui.tscn
## 必须用带图形后端的 Godot（不能 --headless），否则拿到空帧。
##
## 存在的理由：面板是代码搭的，布局问题（溢出、压住血条、字太小）只有看图才能发现。
## 冒烟测试能断言「面板打开了、文本非空」，但断言不了「它长得对不对」。

## 固定窗口尺寸，和 capture_quality 一致，保证截图可对比。
const CAPTURE_SIZE := Vector2i(1280, 720)
const OUT_DIR := "res://../build/screenshots/ui"

## 分块世界逐帧加载，等一会儿再截，免得背景还是半成品。
const SETTLE_FRAMES := 120

var _hud: HUD


func _ready() -> void:
	get_window().size = CAPTURE_SIZE
	await get_tree().process_frame
	get_window().size = CAPTURE_SIZE

	for i in SETTLE_FRAMES:
		await get_tree().process_frame

	_hud = get_tree().get_first_node_in_group(&"hud") as HUD
	if _hud == null:
		_hud = get_node_or_null("Main/UI") as HUD
	if _hud == null:
		push_error("找不到 HUD")
		get_tree().quit(1)
		return

	_hud.close_controls_hint()

	# 背包面板
	_hud.toggle_inventory()
	await _capture("ui_inventory.png")
	_hud.toggle_inventory()

	# 制作面板：给一份材料，好让「材料够 / 差几个」两种状态都出现在图里
	var inventory := get_tree().get_first_node_in_group(&"inventory") as Inventory
	if inventory != null:
		inventory.add_item(&"wood", 2)
		inventory.add_item(&"herb", 1)
	_hud.toggle_crafting()
	await _capture("ui_craft.png")
	_hud.toggle_crafting()

	# 纸地图
	_hud.toggle_map()
	await _capture("ui_map.png")
	_hud.toggle_map()

	# 指南针（按住 C 才显示，抓图时强制打开）
	_hud.set_compass_forced(true)
	await _capture("ui_compass.png")
	_hud.set_compass_forced(false)

	# 暂停菜单与设置页（抓图时树是暂停的，等帧仍然有效）
	_hud.open_pause_menu()
	await _capture("ui_pause.png")
	_hud.open_settings()
	await _capture("ui_settings.png")
	_hud.close_pause_menu()

	# 阅读界面（线索文本）
	_hud.show_document("守林日志", "【守林日志 · 最后几页】\n\n"
		+ "第二天：北面的雾比往年早了六周。山脊的反射板被挪过，基座上有新的撬痕。\n\n"
		+ "第四天：无线电能收到回话，但呼号不是我们的人。\n\n"
		+ "第七天：我不打算再往北走了。日志留在这里——谁找到它，谁就替我把三处地标记下来。")
	await _capture("ui_document.png")
	_hud.close_document()

	# 死亡界面
	_hud.show_death_screen()
	await _capture("ui_death.png")
	_hud.hide_death_screen()

	get_tree().quit(0)


func _capture(file_name: String) -> void:
	# 面板显示后至少等一帧，让 CanvasLayer 重新排布
	for i in 6:
		await get_tree().process_frame

	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("无法取得渲染结果")
		return
	var absolute := ProjectSettings.globalize_path(OUT_DIR + "/" + file_name)
	DirAccess.make_dir_recursive_absolute(absolute.get_base_dir())
	if image.save_png(absolute) != OK:
		push_error("截图写入失败：%s" % absolute)
		return
	print("SHOT %s %dx%d" % [absolute, image.get_width(), image.get_height()])
