extends Node
## 画质档位对比截图 + 帧时间测量。
##
## 这份脚本干两件事：**出图**（进视觉门禁的像素基线）与**测帧时间**（各档位真实开销）。
## 两件事用**同一条命令**，因为它们要的都是「不被刷新率篡改」的帧时长：
##
##   godot --disable-vsync --path game res://tests/capture_quality.tscn
##
## **为什么必须带 `--disable-vsync`**：
##
## - 测帧时间：垂直同步开着时，所有档位都被刷新率压平成同一个 16.6 ms，
##   看不出真实开销（见 docs/quality-tiers.md §7.4）。
## - 出图：开着垂直同步抓的图，与自由跑抓的**同一份代码**差 2%~3%
##   （2026-12-07 实测 2.19%~3.10%）——差异全落在树枝、草叶、人物轮廓这些细边上。
##   原因是帧时长被钉成固定值时「跑满 N 帧」对应的时间点每次都一样，
##   TIME 驱动的动画（草木摇曳、火焰摇曳）落在同一个相位上；
##   自由跑时帧时长随负载浮动，累计时间飘了几十毫秒，动画就摆到了不同角度。
##   所以**基线和本次抓图必须是同一条命令**，否则闸门会把帧节奏差当成画面坏了。
##
## 脚本会打印 `CAPTURE vsync=on/off timescale=0`；
## 垂直同步开着时**不打印帧时间数字**（那是刷新率，不是渲染开销）。
##
## **为什么把时间冻住**（`Engine.time_scale = 0.0`）：
##
## 草木摇曳是 TIME 驱动的，相位取决于「开跑到现在过了多少秒」，
## 而那取决于机器当时的负载。实测（2026-12-08）：**同一份代码只多等 6 帧**
## （0.1 秒），像素差异就达到 **2.27%~2.61%**——比阈值 2.5% 还大。
## 闸门会把「这次抓图晚了 0.1 秒」当成「画面坏了」，
## 而画面其实一个字都没改。
##
## 冻住时间之后动画停在初始相位：同一份代码无论早晚抓、机器多忙，
## 抓出来的图**逐字节相同**（实测 0.00%）。闸门于是只反映**内容**的变化。
## 代价是基线里看不到摆动——那是内容闸门本来就不管的事。
##
## 输出：build/screenshots/quality/<档位>_<机位>.png
##
## 每个档位都从同一机位、同一时间点取景，档位之间只有渲染参数不同，
## 于是可以直接把两张图叠在一起看差异。

const OUT_DIR := "res://../build/screenshots/quality"

## 固定抓图分辨率。
##
## 基线要进 Git，就必须与窗口大小无关：截图的分辨率由窗口决定，
## 同一台机器改个窗口大小，像素差就会全红，看起来像「画面坏了」。
## 这里把窗口钉死，基线才可跨会话、跨机器比对。
const CAPTURE_SIZE := Vector2i(1280, 720)

## 取样用的两个机位：营地（建筑 + 阴影 + 近景）与林道（大量树冠边缘，最吃抗锯齿）。
const VIEWS := [
	{"name": "camp", "position": Vector3(0.0, 0.0, 7.5), "yaw": 0.0, "pitch": -4.0},
	{"name": "path", "position": Vector3(1.5, 0.0, -24.0), "yaw": 0.0, "pitch": 0.0},
]

## 档位：名称 + 渲染参数。terrain_resolution 为 0 表示不改地形网格密度。
##
## 阴影距离固定 60 m：把它拉远会让同样的阴影贴图摊到更大范围，
## 近处阴影反而变糊，那不是「提高精度」。
##
## **MSAA 那一列是引擎枚举，不是「几倍采样」**：
## `Viewport.MSAA_DISABLED / 2X / 4X / 8X` = 0 / 1 / 2 / 3。
## 所以 2 是 **4x**、3 是 **8x**。
## 档位名以前写成「q1_msaa4」而实际取的是 3（8x），
## 文档里的「项目默认 MSAA 4x」就是这么看错的——名字按真实采样数写。
const TIERS := [
	{"name": "q0_msaa4", "msaa": 2, "ssao": false, "shadow_distance": 60.0,
		"render_scale": 1.0, "terrain_resolution": 0},
	{"name": "q1_msaa8", "msaa": 3, "ssao": false, "shadow_distance": 60.0,
		"render_scale": 1.0, "terrain_resolution": 0},
	{"name": "q2_ssao", "msaa": 3, "ssao": true, "shadow_distance": 60.0,
		"render_scale": 1.0, "terrain_resolution": 0},
	{"name": "q3_terrain40", "msaa": 3, "ssao": true, "shadow_distance": 60.0,
		"render_scale": 1.0, "terrain_resolution": 40},
	{"name": "q4_terrain48", "msaa": 3, "ssao": true, "shadow_distance": 60.0,
		"render_scale": 1.0, "terrain_resolution": 48},
]

const WARMUP_FRAMES := 40
const MEASURE_FRAMES := 120

var _player: Player
var _world: ChunkedWorld
var _environment: Environment
var _sun: DirectionalLight3D
var _current_tier: String = ""
## 垂直同步是否开着。开着时帧时间会被刷新率钉平，数字无效。
var _vsync_enabled: bool = false


func _ready() -> void:
	# **把时间冻住**：草与树叶的摆动是 TIME 驱动的，
	# 相位取决于「开跑到现在过了多少秒」，而那取决于机器当时的负载。
	# 不冻住的话，同一份代码只要早抓 0.1 秒，差异就能到 2.6%——
	# 比阈值还大（实测：多等 6 帧 = 2.27%～2.61%）。
	# 冻住之后动画停在初始相位，抓图只反映**内容**的变化。
	Engine.time_scale = 0.0

	# 垂直同步开着时，帧时间会被刷新率钉平（60 Hz 屏上全是 16.6 ms），
	# 这种数字拿来比档位是自欺欺人。命令行的 --disable-vsync
	# 只改显示端、项目设置仍然是「开」，所以只能问显示端本身。
	_vsync_enabled = DisplayServer.get_name() != "headless" \
		and DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED
	print("CAPTURE vsync=%s timescale=%s（时间冻结后抓图只反映内容变化）" % [
		("on" if _vsync_enabled else "off"), Engine.time_scale,
	])

	# 先钉窗口尺寸，再等几帧让 viewport 按新尺寸重建
	get_window().size = CAPTURE_SIZE
	await get_tree().process_frame
	get_window().size = CAPTURE_SIZE

	for i in 3:
		await get_tree().process_frame

	_player = get_tree().get_first_node_in_group(&"player") as Player
	_world = get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	var world_environment := get_node_or_null("Main/WorldEnvironment") as WorldEnvironment
	_sun = get_node_or_null("Main/Sun") as DirectionalLight3D
	if _player == null or _world == null or world_environment == null:
		push_error("缺少玩家、分块世界或 WorldEnvironment")
		get_tree().quit(1)
		return
	_environment = world_environment.environment
	_player.set_physics_process(false)
	# 冻结时间后玩家不会自己落到地面上，状态机会停在 Airborne，
	# HUD 左下角就显示「状态: Airborne」——基线图不该看起来像人在空中。
	# 状态机是独立节点，物理停掉之后它不会再改状态，直接切回 Grounded 即可。
	if _player.state_machine != null:
		_player.state_machine.transition_to(PlayerStateMachine.State.GROUNDED)
	# 关掉玩家的每帧逻辑（持弓呼吸/惯性），否则同一机位每张图的弓都在动
	_player.set_process(false)

	# 锁死时间与天气：档位之间唯一的变量必须是渲染参数，
	# 否则太阳角度一变，阴影和色温的差异会盖过画质本身的差异。
	var time_of_day := get_node_or_null("Main/WorldManager/TimeOfDay") as TimeOfDay
	if time_of_day != null:
		time_of_day.time_locked = true
		time_of_day.set_minutes(510.0)
	var weather := get_node_or_null("Main/WorldManager/WeatherController") as WeatherController
	if weather != null:
		weather.weather_locked = true

	var hud := get_node_or_null("Main/UI") as HUD
	if hud != null:
		hud.close_controls_hint()
		# 调试浮层里有**实时 FPS** 和速度读数，每次跑都不一样，
		# 像素门禁对这种「每次必变的字」没有意义——它只会把
		# 「画面真变了」和「帧率读数变了」混在一起。
		# 整个浮层藏掉：它是开发者仪表，不是游戏画面。
		hud.debug_overlay.visible = false

	# 第一档总要替所有档位付一次着色器编译的钱，先空跑几帧把它摊掉，
	# 否则测出来的「基线最慢」其实是编译开销，不是渲染开销。
	await _apply_tier(TIERS[0])
	for i in 30:
		await get_tree().process_frame

	# 敌人会自己走动：不冻住的话，两档之间狼的位置就不一样，像素差异没法比
	for node in get_tree().get_nodes_in_group(&"enemy"):
		node.set_physics_process(false)
		node.set_process(false)

	for tier in TIERS:
		await _run_tier(tier)

	get_tree().quit(0)


func _run_tier(tier: Dictionary) -> void:
	_current_tier = String(tier["name"])
	await _apply_tier(tier)

	# 地形网格换了密度要等重建完，其他参数立刻生效
	for i in WARMUP_FRAMES:
		await get_tree().process_frame

	var frame_ms := await _measure_frames(MEASURE_FRAMES)

	for view in VIEWS:
		await _capture(view)

	# 垂直同步开着时上面的数字是刷新率，不是渲染开销——不印假数据。
	print("TIER %s avg_ms=%s fps=%s" % [
			tier["name"],
			("n/a" if _vsync_enabled else "%.2f" % frame_ms),
			("n/a" if _vsync_enabled else "%.1f" % (1000.0 / maxf(frame_ms, 0.001))),
		])


func _apply_tier(tier: Dictionary) -> void:
	get_viewport().msaa_3d = int(tier["msaa"])
	get_viewport().scaling_3d_scale = float(tier["render_scale"])

	_environment.ssao_enabled = bool(tier["ssao"])
	_environment.ssao_radius = 2.4
	_environment.ssao_intensity = 1.8
	_environment.ssao_power = 1.6

	if _sun != null:
		_sun.directional_shadow_max_distance = float(tier["shadow_distance"])

	var resolution := int(tier["terrain_resolution"])
	if resolution > 0 and resolution != _world.terrain_resolution:
		_world.set_terrain_resolution(resolution)
		await get_tree().process_frame


func _measure_frames(frames: int) -> float:
	var start := Time.get_ticks_usec()
	for i in frames:
		await get_tree().process_frame
	var elapsed := Time.get_ticks_usec() - start
	return float(elapsed) / float(frames) / 1000.0


func _capture(view: Dictionary) -> void:
	var position: Vector3 = view["position"]
	var ground := _world.height_at(position.x, position.z)
	_player.global_position = Vector3(position.x, ground, position.z)
	_player.rotation.y = deg_to_rad(float(view["yaw"]))
	var head := _player.get_node_or_null("Head") as Node3D
	if head != null:
		head.rotation.x = deg_to_rad(float(view["pitch"]))

	for i in 12:
		await get_tree().process_frame

	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	if image == null:
		push_error("无法取得渲染结果")
		return
	var path := ProjectSettings.globalize_path(OUT_DIR + "/%s_%s.png" % [_current_tier, view["name"]])
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if image.save_png(path) != OK:
		push_error("截图写入失败：%s" % path)
		return
	print("SHOT %s %dx%d" % [path, image.get_width(), image.get_height()])
