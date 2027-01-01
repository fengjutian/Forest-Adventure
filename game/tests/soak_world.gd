extends Node
## 长时间运行稳定性测试（长跑 / soak）。
##
## 用法：
## ~~~
## godot --headless --path game res://tests/soak_world.tscn -- --minutes 60 --out build/perf/soak.json
## godot --path game res://tests/soak_world.tscn -- --minutes 10 --out build/perf/soak_windowed.json
## ~~~
##
## `--minutes` 默认 60。`--out` 相对**仓库根目录**解析（Godot 工程根是 `game/`）。
##
## 它做什么：
## 1. **预热阶段**：先把整张地图的区块与植被走一遍，让世界加载完。
##    这一段**不采样**——不预热的话，量到的「增长」是植被在渐进构建，
##    不是泄漏，两回事混在一起就分不出真假了。
## 2. **测量阶段**：玩家沿路点漫游并周期性瞬移，持续触发区块的加载与卸载；
## 3. **轮换天气与昼夜**，并反复 `force_start` / `force_end` 四个世界事件
##    （`night_bloom` 生成 48 丛发光植物，`creek_surge` 改水位与碰撞，
##    `fog_creep` 压能见度，`fog_lanterns` 点亮雾林那串灯）——
##    「事件开始时造对象、结束时必须释放」是泄漏的头号嫌疑；
## 4. 每 `--sample-seconds` 采样一次内存、对象数、帧时间；
## 5. **记下这一轮到底走到了哪儿**：每个生态区待了多久、每个路点去了几次、
##    刷怪器在雾林刷出过多少只狼。写进 JSON 的 `coverage` 段。
##
## ## 为什么第 5 条这么要紧
##
## 「60 分钟没问题」这句话，只对它**走过的地方**成立。
## 原来的六个路点全在松木林里（z ≥ −300），而雾林在 z ≤ −400——
## **它从来没被走到过**。雾林的内容是 2026-12 之后才有的，
## 于是那份「内存几乎不涨」的结论从来没覆盖过雾林：
## 见 docs/performance-and-stability.md §7.5。
##
## 现在路线覆盖了每一个生态区，而且**脚本启动时会自检**：
## 路线漏了哪个区，它直接退出（退出码 4），
## 而不是给出一份「只覆盖半张图」却看着很好的报告。
##
## `--event-seconds 0` 表示**不强制开关事件**，让事件只按条件自然发生。
## 这一档必须留着：强制开关会把「条件成立 → 事件自动开始」这条路径
## 完全盖住（事件一直处于 ACTIVE，根本轮不到自然触发），
## 于是长跑报告里「自然触发 0 次」看着像正常，其实是**根本没测到**。
##
## 它**不判定**。阈值与基线判定在 `tools/perf_baseline.py`——
## 那边才有阈值和单测，这边只负责测量并写 JSON。
##
## 退出码：0 = 跑完并写出了 JSON；1 = 区域触发器接线有问题（功能静默失效）；
## 2 = 用法错误；3 = 看门狗超时；4 = 路线没覆盖到全部生态区。
##
## 注意：**无头模式测不出渲染帧率**。`--headless` 用的是空渲染器，
## 帧时间只反映游戏逻辑与流式加载的开销。30 FPS 那条退出条件要用带窗口的跑法验。

const DEFAULT_MINUTES := 60.0
const DEFAULT_SAMPLE_SECONDS := 10.0
const DEFAULT_HOP_SECONDS := 20.0
const DEFAULT_WEATHER_SECONDS := 45.0
const DEFAULT_EVENT_SECONDS := 15.0
const DEFAULT_WARMUP_SECONDS := 180.0
const DEFAULT_OUT := "build/perf/soak.json"

## 看门狗比计划时长多留 90 秒。脚本中途出错时它兜底退出，
## 否则进程会一直转到天荒地老（CI 上表现为「卡住了」而不是「失败了」）。
const WATCHDOG_MARGIN_SECONDS := 90.0

## 预热阶段的瞬移间隔：比测量阶段快，好尽快把整张地图走一遍。
const WARMUP_HOP_SECONDS := 3.0

## 漫游路点（X, Z）。
##
## 覆盖松木林的东西（营地、涌泉、猎人营地、守林站）、两个远端，
## 以及**越岭往北的雾林**：岭上装置、灯链起点、灯链中段、灯龛、狼窝、林中旧柴棚。
##
## **雾林这一段是后加的**：原来的六个路点 z 全部 ≥ −300，
## 而雾林在 z ≤ −400——那份「60 分钟内存几乎不涨」的结论
## **从来没覆盖过雾林内容**（docs/performance-and-stability.md §7.5）。
##
## 顺带把雾林里几处内容都压到了：灯链（22 盏灯 + 石头 + 矮桩）、
## 狼窝（据点里三只狼）、柴棚（安全据点）、灯龛（北界那盏灯）。
const ROUTE: Array[Vector2] = [
	Vector2(0.0, 0.0),
	Vector2(18.0, -130.0),
	Vector2(142.0, -168.0),
	Vector2(40.0, -240.0),
	Vector2(-320.0, 240.0),
	Vector2(330.0, -300.0),
	Vector2(-30.0, -380.0),
	Vector2(-6.0, -404.0),
	Vector2(-60.0, -468.0),
	Vector2(-140.0, -492.0),
	Vector2(-230.0, -470.0),
	Vector2(185.0, -498.0),
]

## 路点的人话名字。与 `ROUTE` 一一对应（启动时自检长度）。
## 只写给人看：报告里说「灯龛」比说「(−140, −492)」有用得多。
const ROUTE_LABELS: Array[String] = [
	"营地",
	"涌泉",
	"猎人营地",
	"守林站",
	"西南远端",
	"东南远端",
	"岭上装置",
	"灯链起点",
	"灯链中段",
	"灯龛",
	"狼窝",
	"林中旧柴棚",
]

## 强制开合的世界事件。**事件表里有的每一个都得压到**：
## 「事件开始时造对象、结束时必须释放」是泄漏的头号嫌疑，
## 而漏掉的事件谁也不会发现——原来的长跑只压了 4 个里的 2 个
## （`night_bloom` 与 `creek_surge`），
## `fog_creep`（压能见度）与 `fog_lanterns`（点亮雾林那串灯）从来没被压过。
const FORCED_EVENTS: Array[StringName] = [
	&"night_bloom",
	&"creek_surge",
	&"fog_creep",
	&"fog_lanterns",
]

## 天气轮换表。`creek_surge` 需要连续下雨 3 分钟才会触发，
## 正常轮换凑不满这个时长，所以下面还会用 `force_start` 单独打它。
const WEATHER_CYCLE: Array[StringName] = [&"clear", &"cloudy", &"rain", &"fog"]

const WALK_SPEED := 8.0
const ARRIVE_RADIUS := 3.0
const BYTES_PER_MB := 1048576.0

var _minutes := DEFAULT_MINUTES
var _sample_seconds := DEFAULT_SAMPLE_SECONDS
var _hop_seconds := DEFAULT_HOP_SECONDS
var _weather_seconds := DEFAULT_WEATHER_SECONDS
var _event_seconds := DEFAULT_EVENT_SECONDS
var _warmup_seconds := DEFAULT_WARMUP_SECONDS
var _out_path := DEFAULT_OUT
## 画质档位 id。空 = 用存档里那一档（默认「高」）。
var _quality := ""

var _player: Player
var _world: ChunkedWorld
var _events: WorldEventManager
var _weather: WeatherController
var _time: TimeOfDay

var _samples: Array[Dictionary] = []
var _route_index := 0
var _weather_index := 0
var _event_phase := 0

## 每个生态区待了多久（秒）、进去过几次。
##
## **这是长跑的自证**：报告说「60 分钟没问题」的时候，
## 这段数据说明它到底覆盖了哪里。
## 没有它，「没问题」就只是一句没人能核对的话——
## 原来的长跑正是这样：路线从没到过雾林，报告却长得像覆盖了全世界。
var _region_stats: Dictionary = {}
## 上一次所在的区。区变了才算「进去过一次」。
var _last_region_id: StringName = &""
## 每个路点被瞬移到过几次。
var _waypoint_visits: Dictionary = {}
## 长跑开始时替玩家打开的门槛旗标。
var _opened_flags: Array[String] = []
## 刷怪器同时在场上的狼的峰值。
##
## **覆盖到雾林不等于刷怪器在雾林刷过狼**：刷怪器只在「玩家当前所在、
## 且已经开放」的区刷（`RegionThreatSpawner._tick`）。这个峰值是
## 「雾林那套刷怪→回收」这条路径真的被跑到过的唯一证据。
var _spawned_wolves_max := 0
## 上一次数场上有多少只狼是什么时候（秒）。每秒数一次就够。
var _last_spawn_check_at := 0.0
## 玩家死过几次。
##
## 玩家死了狼就不再追，整轮测的就是另一件事了；
## 而且死亡界面会留在屏幕上。所以这里让玩家不死，并记下发生过几次。
var _player_deaths := 0

## 区域触发器的接线自检结果。整轮只查一次。
var _wiring: Array[Dictionary] = []

var _window_frames := 0
var _window_total_usec := 0
var _window_worst_usec := 0
var _last_hop_at := 0.0
var _last_weather_at := 0.0
var _last_event_at := 0.0

var _events_forced := 0
var _teleports := 0
var _finished := false

## 强制开关事件时置真，用来把「强制开始」和「自然开始」分开计数。
##
## `force_start` 内部是**同步**发信号的（`_start_event` 里直接 emit），
## 所以这里在调用前后包一层就能准确区分，不用去猜。
var _forcing := false
var _forced_starts := 0
var _natural_starts := 0

## 「条件成立过多少帧」。
##
## 光看「自然触发 0 次」没法下结论——条件可能压根没凑齐。
## 记下条件成立过的帧数，才能把「没机会触发」和「触发了但没成」分开。
var _condition_met_frames := 0


func _init() -> void:
	# **档位必须在世界建好之前定下来**：地形分段与区块半径决定这个世界长什么样，
	# 建完再改就得重建全部区块。
	# `_init` 在子节点（Main 场景）被创建之前跑，所以这里切档来得及。
	# 放在 `_ready` 里就晚了——那时候区块已经建好了。
	_quality = _extract_arg(OS.get_cmdline_user_args(), "--quality")
	_apply_quality_override()


func _extract_arg(args: PackedStringArray, key: String) -> String:
	for index in range(args.size() - 1):
		if args[index] == key:
			return str(args[index + 1])
	return ""


func _apply_quality_override() -> void:
	if _quality == "":
		return
	# `set_startup_override` 而不是 `apply_preset_id`：
	# 前者是「本次运行用这一档」（不写盘、优先于存档），
	# 后者是玩家在设置里切档。
	if not QualityManager.set_startup_override(StringName(_quality)):
		var known: Array[String] = []
		for preset_id in QualityManager.preset_ids():
			known.append(String(preset_id))
		push_error("没有这个画质档位：%s（可选：%s）" % [_quality, ", ".join(known)])
		return
	print("画质档位：%s" % _quality)


func _ready() -> void:
	_parse_args(OS.get_cmdline_user_args())
	if _minutes <= 0.0:
		print("[error] --minutes 必须大于 0")
		get_tree().quit(2)
		return

	# 路点与路点名字必须一一对应。名字只写给人看，但它也进了报告——
	# 对不上会让报告里的人话和坐标各说各的。
	if ROUTE_LABELS.size() != ROUTE.size():
		push_error("长跑路点与路点名字对不上：%d 个路点，%d 个名字" % [
			ROUTE.size(), ROUTE_LABELS.size(),
		])
		get_tree().quit(4)
		return

	# 路线自检：**开跑之前**先查路线覆盖了哪些区。
	#
	# 路线漏了一个区，长跑就会给出一份「只覆盖部分内容」的报告，
	# 而报告本身看不出这一点（这就是 §7.5 那个坑）。
	# 所以这里直接退出（退出码 4）：与其给一份好看的报告，
	# 不如让「加了区却忘了改路线」这件事当场暴露。
	#
	# **区表读空时也要拦**：读不到区 → 上面那个循环一次都不跑 →
	# 路线自检会**静默通过**，等于闸门不存在。
	var regions := RegionMap.all()
	if regions.is_empty():
		push_error("生态区表读不到（%s）：路线自检没法做，直接退出" % RegionMap.REGION_DIR)
		get_tree().quit(4)
		return
	var missing := _missing_regions()
	if not missing.is_empty():
		push_error("长跑路线没覆盖这些生态区：%s" % ", ".join(missing))
		get_tree().quit(4)
		return

	# 看门狗先挂上：后面任何一步出错中断了 _ready，它也能把进程带出来。
	var watchdog := get_tree().create_timer(_minutes * 60.0 + WATCHDOG_MARGIN_SECONDS)
	watchdog.timeout.connect(_on_watchdog)

	await get_tree().process_frame
	_player = get_tree().get_first_node_in_group(&"player") as Player
	_world = get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	_events = get_tree().get_first_node_in_group(&"world_event_manager") as WorldEventManager
	_weather = get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
	_time = get_tree().get_first_node_in_group(&"time_of_day") as TimeOfDay
	if _player == null or _world == null:
		push_error("缺少玩家或分块世界")
		get_tree().quit(1)
		return

	# 把所有**有门槛的区**都打开。
	#
	# 雾林是有一道门槛的（世界旗标 `fog_forest_open`）：
	# 旗标没置上时，区域系统会把玩家挡在岭上（`RegionSystem._block`），
	# 长跑根本进不去雾林——那份「60 分钟没问题」就只覆盖了半张图。
	#
	# 这里直接置旗标，而不是去修岭上的装置：
	# 长跑是**测量工具**，它要的是「每个区的内容被反复加载与卸载」；
	# 「修装置这条路径」有冒烟测试守着，不必在这里重跑一遍。
	# 门槛清单来自区表（单一事实源），所以以后新增一个有门槛的区，
	# 这里自动会把它打开，不用改代码。
	for region in RegionMap.all():
		if not region.is_gated():
			continue
		if GameState.get_flag(region.gate_flag, false):
			continue
		GameState.set_flag(region.gate_flag, true)
		_opened_flags.append(String(region.gate_flag))

	# 长跑不测操作手感，关掉玩家物理，改由脚本驱动位置。
	_player.set_physics_process(false)

	# 分开统计「强制开始」与「自然开始」。两者在旧日志里长得一模一样，
	# 根本分不出自然触发到底有没有发生过。
	EventBus.world_event_started.connect(_on_world_event_started)

	# 起点就是第一个路点，算它去过一次。
	_waypoint_visits[0] = 1

	print("=== 长跑稳定性测试 ===")
	print("时长 %.1f 分钟｜预热 %.1f 秒｜采样 %.1f 秒｜瞬移 %.1f 秒｜事件 %.1f 秒｜天气 %.1f 秒" % [
		_minutes, _warmup_seconds, _sample_seconds, _hop_seconds, _event_seconds, _weather_seconds,
	])
	print("渲染模式：%s" % DisplayServer.get_name())
	print("路线覆盖：%s" % ", ".join(_route_coverage_text()))
	if not _opened_flags.is_empty():
		print("替玩家打开的门槛：%s" % ", ".join(_opened_flags))

	await _run()


func _run() -> void:
	var total_seconds := _minutes * 60.0
	var start_usec := Time.get_ticks_usec()
	var elapsed := 0.0
	var measuring := false
	var measure_elapsed := 0.0
	var measure_start_usec := 0

	while elapsed < total_seconds:
		var frame_start := Time.get_ticks_usec()
		await get_tree().process_frame
		var frame_usec := Time.get_ticks_usec() - frame_start
		elapsed = float(Time.get_ticks_usec() - start_usec) / 1_000_000.0

		if not measuring:
			# 预热：先把世界走一遍，不采样。
			_drive(elapsed, true)
			if elapsed >= _warmup_seconds:
				measuring = true
				measure_start_usec = Time.get_ticks_usec()
				_window_frames = 0
				_window_total_usec = 0
				_window_worst_usec = 0
				print("预热结束（%.1f 秒），开始测量" % elapsed)
			continue

		measure_elapsed = float(Time.get_ticks_usec() - measure_start_usec) / 1_000_000.0
		_window_frames += 1
		_window_total_usec += frame_usec
		if frame_usec > _window_worst_usec:
			_window_worst_usec = frame_usec

		_drive(elapsed, false)

		if measure_elapsed - float(_samples.size()) * _sample_seconds >= _sample_seconds:
			_sample(measure_elapsed)
			# 每采一个样就落一次盘：**中途被打断也不至于丢掉已采到的数据**。
			# （原来只在整轮结束时写一次，中途崩了就什么都没了。）
			_write_json(measure_elapsed)
		_finished = true
	# 接线自检放在**最后**：预热把整张地图走完了，
	# 这时候世界的区域触发器一定已经加载出来。
	_check_wiring()
	_print_coverage()
	_write_json(measure_elapsed)
	if _wiring.is_empty():
		get_tree().quit(0)
	else:
		# 区域触发器没接好 = 那个区域从来不会触发 = 功能静默失效。
		# 这条必须让退出码反映出来，不能只打一行警告就放过。
		get_tree().quit(1)


## 路线漏掉的生态区。空 = 全覆盖。
##
## **这道自检是长跑的自证**：没有它，「60 分钟没问题」这句话
## 只对它走过的地方成立，而报告里根本看不出它走过哪里。
## 清单来自区表（单一事实源）：以后加一个区却忘了改路线，
## 这道自检会让长跑直接退出，而不是给出一份看着很好的报告。
func _missing_regions() -> Array[String]:
	var missing: Array[String] = []
	for region in RegionMap.all():
		var covered := false
		for point in ROUTE:
			if region.contains(point.y):
				covered = true
				break
		if not covered:
			missing.append(String(region.id))
	return missing


## 路线覆盖的一句话描述，给人看的。
func _route_coverage_text() -> Array[String]:
	var parts: Array[String] = []
	for region in RegionMap.all():
		var count := 0
		for point in ROUTE:
			if region.contains(point.y):
				count += 1
		parts.append("%s %d 个路点" % [region.display_name, count])
	return parts


## 把这一轮走过哪儿打印出来。
##
## **报告里必须有这一段**：否则「60 分钟没问题」这句话
## 没人能核对它覆盖了哪些内容。
func _print_coverage() -> void:
	print("--- 覆盖 ---")
	for region in RegionMap.all():
		var stat: Dictionary = _region_stats.get(region.id, {"seconds": 0.0, "visits": 0})
		print("  %s：%.0f 秒，进入 %d 次" % [
			region.display_name,
			float(stat.get("seconds", 0.0)),
			int(stat.get("visits", 0)),
		])
	for index in range(ROUTE.size()):
		var label := ROUTE_LABELS[index] if index < ROUTE_LABELS.size() else "?"
		print("  路点 %2d %s：%d 次" % [
			index,
			label,
			int(_waypoint_visits.get(index, 0)),
		])
	print("  刷出来的狼（峰值）：%d 只｜玩家死亡：%d 次" % [_spawned_wolves_max, _player_deaths])


## 每帧推进：朝当前路点走、按节奏瞬移、轮换天气与事件。
##
## `warmup` 为真时用更快的瞬移节奏，好尽快把整张地图走一遍。
func _drive(elapsed: float, warmup: bool) -> void:
	var hop_seconds := WARMUP_HOP_SECONDS if warmup else _hop_seconds
	var target: Vector2 = ROUTE[_route_index]
	var current := Vector2(_player.global_position.x, _player.global_position.z)
	var to_target := target - current

	# 瞬移：直接换路点，逼出区块重建与卸载。
	if elapsed - _last_hop_at >= hop_seconds:
		_last_hop_at = elapsed
		_route_index = (_route_index + 1) % ROUTE.size()
		target = ROUTE[_route_index]
		to_target = target - current
		_teleports += 1
		_place_player(target)
		to_target = Vector2.ZERO
		_waypoint_visits[_route_index] = int(_waypoint_visits.get(_route_index, 0)) + 1

	# 漫游：朝路点走一段，让区块自然地加载与卸载。
	if to_target.length() > ARRIVE_RADIUS:
		var step := to_target.normalized() * WALK_SPEED * get_process_delta_time()
		_place_player(current + step)

	_keep_player_alive()
	_track_coverage(elapsed)

	# 天气轮换。
	if elapsed - _last_weather_at >= _weather_seconds:
		_last_weather_at = elapsed
		_weather_index = (_weather_index + 1) % WEATHER_CYCLE.size()
		var weather_id: StringName = WEATHER_CYCLE[_weather_index]
		if _weather != null:
			_weather.set_weather(weather_id)

	# 记一下条件有没有成立过（每帧查，开销可以忽略）。
	#
	# 这一项是「自然触发 0 次」的**对照项**：只有它才能区分
	# 「条件根本没凑齐」和「条件凑齐了但事件没起来」。
	if _events != null:
		if _events.conditions_met_for(&"night_bloom"):
			_condition_met_frames += 1
		if _events.conditions_met_for(&"creek_surge"):
			_condition_met_frames += 1

	# 事件开合：交替开关**事件表里的每一个**事件，
	# 逼出「开始时造对象、结束时释放」这条路径。
	#
	# 频率必须受控——早期版本把它写在了每帧里，一分钟触发了 1652 次，
	# 那不是「压测」，那是「自己制造事件风暴」。
	#
	# `--event-seconds 0` = 完全不强制，让事件只按条件自然发生。
	# 这一档是验「自然触发路径」的唯一办法：事件被强制开着的时候，
	# 它一直处于 ACTIVE，管理器根本没有机会走 IDLE → 条件成立 → 开始。
	if _events != null and _event_seconds > 0.0 and elapsed - _last_event_at >= _event_seconds:
		_last_event_at = elapsed
		_event_phase += 1
		if _event_phase % 2 == 0:
			_forcing = true
			for event_id in FORCED_EVENTS:
				_events.force_start(event_id)
			_forcing = false
			_events_forced += FORCED_EVENTS.size()
		else:
			for event_id in FORCED_EVENTS:
				_events.force_end(event_id, &"soak")


## 让玩家活着。
##
## 雾林里刷怪器会放狼出来，狼会追着人咬。玩家一死，
## 狼就不再追了（整轮测的就是另一件事），死亡界面还会留在屏幕上。
## 所以这里每帧把血补满——`heal` 自己按上限截断，补不满也不会溢出——
## 并记下发生过几次死亡。
func _keep_player_alive() -> void:
	if _player.is_dead:
		_player_deaths += 1
		_player.revive()
		# 死亡界面归 HUD 管：`revive()` 只清玩家状态，界面得自己关。
		# 不关的话它会一直挂在屏幕上（还有别的接口会被它挡在早退里）。
		var hud := get_tree().get_first_node_in_group(&"hud") as HUD
		if hud != null:
			hud.hide_death_screen()
		return
	_player.heal(1000.0)


## 记下这一帧玩家在哪个区、场上有多少只刷出来的狼。
##
## **覆盖统计从第一帧就开始记（含预热）**：预热走的就是整张图，
## 它走过的区同样是这一轮覆盖到的区。
func _track_coverage(elapsed: float) -> void:
	var region := RegionMap.region_at_z(_player.global_position.z)
	if region != null:
		var stat: Dictionary = _region_stats.get(region.id, {"seconds": 0.0, "visits": 0})
		if region.id != _last_region_id:
			_last_region_id = region.id
			stat["visits"] = int(stat.get("visits", 0)) + 1
		stat["seconds"] = float(stat.get("seconds", 0.0)) + get_process_delta_time()
		_region_stats[region.id] = stat

	# 场上有多少只刷怪器刷出来的狼。每秒数一次就够。
	#
	# **这是「雾林那套刷怪→回收」真的被跑过的唯一证据**：
	# 刷怪器只在「玩家当前所在、且已经开放」的区刷，
	# 所以场上出现过狼，就说明这一轮确实在雾林里待过。
	if elapsed - _last_spawn_check_at >= 1.0:
		_last_spawn_check_at = elapsed
		var alive := get_tree().get_nodes_in_group(RegionThreatSpawner.SPAWNED_GROUP).size()
		_spawned_wolves_max = maxi(_spawned_wolves_max, alive)


## 事件开始的回调：区分是脚本强制开的，还是条件自然成立的。
func _on_world_event_started(_event_id: StringName) -> void:
	if _forcing:
		_forced_starts += 1
	else:
		_natural_starts += 1


## 把玩家放到地面上的目标位置。
func _place_player(target: Vector2) -> void:
	var height := _world.height_at(target.x, target.y) + 2.0
	_player.global_position = Vector3(target.x, height, target.y)


func _sample(elapsed: float) -> void:
	var frames := maxi(_window_frames, 1)
	_samples.append({
		"t": snappedf(elapsed, 0.01),
		# Performance.MEMORY_STATIC 返回的是**字节**，不是文档里写的 MB。
		# 不除以 1048576 的话，曲线会显示成「12 亿 MB」。
		"static_mem_mb": Performance.get_monitor(Performance.MEMORY_STATIC) / BYTES_PER_MB,
		"static_max_mb": Performance.get_monitor(Performance.MEMORY_STATIC_MAX) / BYTES_PER_MB,
		"object_count": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"node_count": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"orphan_node_count": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		"render_objects": int(Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME)),
		"render_primitives": int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)),
		"video_mem_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / BYTES_PER_MB,
		"avg_frame_ms": float(_window_total_usec) / float(frames) / 1000.0,
		"worst_frame_ms": float(_window_worst_usec) / 1000.0,
		"frames": _window_frames,
		"loaded_chunks": _world.loaded_chunk_count(),
	})
	_window_frames = 0
	_window_total_usec = 0
	_window_worst_usec = 0


func _write_json(elapsed: float) -> void:
	var payload: Dictionary = {
		"schema": "perf-soak/1",
		"mode": "headless" if DisplayServer.get_name() == "headless" else "windowed",
		# 跑的是哪一档画质。**帧时间必须跟同档比**——
		# 低档与高档的数字放在一起比较没有意义。
		"quality": _effective_quality(),
		# **垂直同步有没有开**。开着的话帧时间会被刷新率压平
		# （60 Hz 屏上恒定 16.6 ms），三档测出来一模一样，
		# 根本反映不出渲染开销的差别。
		# 判据用 DisplayServer 而不是项目设置：命令行的 --disable-vsync
		# 只改显示端，项目设置仍然是「开」。
		"vsync_enabled": _vsync_enabled(),
		"duration_seconds": snappedf(elapsed, 0.01),
		"warmup_seconds": snappedf(_warmup_seconds, 0.01),
		"sample_interval_seconds": _sample_seconds,
		"samples": _samples,
		"summary": {
			"teleports": _teleports,
			"events_forced": _events_forced,
			"forced_event_starts": _forced_starts,
			"natural_event_starts": _natural_starts,
			"condition_met_frames": _condition_met_frames,
			"sample_count": _samples.size(),
		},
		# **覆盖证据**。判定工具拿它对照区表：
		# 这一轮没跑到哪个区，直接判失败——
		# 「60 分钟没问题」只对它走过的地方成立。
		"coverage": _coverage_payload(),
		"world_wiring": _wiring,
	}

	var path := _resolve_out_path(_out_path)
	var base := path.get_base_dir()
	if base != "" and not DirAccess.dir_exists_absolute(base):
		DirAccess.make_dir_recursive_absolute(base)

	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		# 目标路径写不进去就退回 user://，并把实际落点打印出来。
		path = "user://soak.json"
		file = FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("写不出去：%s" % path)
		get_tree().quit(2)
		return

	file.store_string(JSON.stringify(payload, "  "))
	file.close()
	print("长跑结果已写入：%s" % ProjectSettings.globalize_path(path))


## 跑一次接线自检，并把结果记下来。
##
## 整轮只查一次：它要遍历整棵场景树，没必要反复做。
func _check_wiring() -> void:
	_wiring = _verify_wiring()
	for problem: Dictionary in _wiring:
		print("[warn] %s：%s（%s）" % [
			str(problem.get("location_id", "?")),
			str(problem.get("issue", "")),
			str(problem.get("path", "")),
		])
	if not _wiring.is_empty():
		push_error("区域触发器接线有问题：%d 处" % _wiring.size())


## 检查世界里的区域触发器是不是都接好了。
##
## **这是被一条真实告警逼出来的**：Godot 加载 `pine_valley.tscn` 时会报
## 「Parent path './CreekUpperRegion' for node 'CollisionShape3D' has vanished」，
## 而冒烟测试是直接 emit 事件来绕过区域检测的，从不验证玩家真的能被检测到。
## 一旦碰撞体没挂上，那个区域**永远**不会触发，`night_bloom` 的自然触发条件
## 就永远不会成立——而且不会有任何测试变红。
func _verify_wiring() -> Array[Dictionary]:
	var problems: Array[Dictionary] = []
	for node in _walk(self):
		var area := node as Area3D
		if area == null:
			continue
		if not _has_property(area, "location_id"):
			continue
		var location_id := StringName(str(area.get("location_id")))
		if location_id == &"":
			continue
		var shapes := 0
		for child in area.get_children():
			var shape := child as CollisionShape3D
			if shape != null and shape.shape != null:
				shapes += 1
		if shapes == 0:
			problems.append({
				"location_id": location_id,
				"path": String(area.get_path()),
				"issue": "区域触发器没有可用碰撞体，玩家永远进不来",
			})
	return problems


func _walk(node: Node) -> Array[Node]:
	var found: Array[Node] = [node]
	for child in node.get_children():
		found.append_array(_walk(child))
	return found


func _has_property(object: Object, property_name: String) -> bool:
	for property: Dictionary in object.get_property_list():
		if str(property.get("name", "")) == property_name:
			return true
	return false


func _on_watchdog() -> void:
	if _finished:
		return
	print("[error] 长跑超过计划时长仍未结束，强制退出")
	get_tree().quit(3)


## 覆盖证据。这一段是长跑的**自证**：
## 判定工具拿它对照区表，缺哪个区就直接判失败。
func _coverage_payload() -> Dictionary:
	var regions: Dictionary = {}
	var unvisited: Array[String] = []
	for region in RegionMap.all():
		var stat: Dictionary = _region_stats.get(region.id, {"seconds": 0.0, "visits": 0})
		var seconds := float(stat.get("seconds", 0.0))
		regions[String(region.id)] = {
			"seconds": snappedf(seconds, 0.01),
			"visits": int(stat.get("visits", 0)),
		}
		if seconds <= 0.0:
			unvisited.append(String(region.id))

	var waypoints: Array[Dictionary] = []
	for index in range(ROUTE.size()):
		var point := ROUTE[index]
		var region := RegionMap.region_at_z(point.y)
		waypoints.append({
			"index": index,
			"label": ROUTE_LABELS[index] if index < ROUTE_LABELS.size() else "",
			"x": point.x,
			"z": point.y,
			"region": String(region.id) if region != null else "",
			"visits": int(_waypoint_visits.get(index, 0)),
		})

	return {
		"regions": regions,
		"waypoints": waypoints,
		# 这一轮**没走到**的区。判定工具主要看 `regions` 里的秒数，
		# 这一列是给人看的直白说法。
		"unvisited_regions": unvisited,
		# 路线本身漏掉的区（静态）。正常情况下是空的——
		# 启动时的自检会挡住这种情况（退出码 4）。
		"route_misses_regions": _missing_regions(),
		# 长跑替玩家打开的门槛旗标。
		"opened_flags": _opened_flags,
		"player_deaths": _player_deaths,
		# 刷怪器同时在场上的狼的峰值。> 0 = 雾林那套刷怪→回收真的跑过。
		"spawned_wolves_max": _spawned_wolves_max,
	}


## 实际跑的档位 id。没指定就是存档里那一档。
func _effective_quality() -> String:
	var preset := QualityManager.current_preset()
	if preset == null:
		return ""
	return String(preset.preset_id)


## **垂直同步是不是开着**。
##
## 它决定这一轮帧时间有没有意义：开着的时候帧时间被刷新率钉死
## （60 Hz 屏上恒定 16.6 ms），画质档位之间的真实开销差异**完全测不出来**——
## 实测低档与中档的平均帧时间一模一样，差别全被同步吞了。
## 量渲染性能必须加 `--disable-vsync`。
##
## 判据取显示端的实际状态，而不是项目设置：命令行的 `--disable-vsync`
## 只改显示端，项目设置仍然是「开」，读设置会得出相反的结论。
func _vsync_enabled() -> bool:
	if DisplayServer.get_name() == "headless":
		# 无头渲染器没有垂直同步这回事，帧时间只反映逻辑开销。
		return false
	return DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED


## `--out` 相对**仓库根目录**解析（Godot 工程根是 `game/`，仓库根在它上面一层）。
##
## 注意：Godot **不允许**经 `res://../` 写盘，所以这里解析成绝对路径再写。
## 真写不进去时才退回 `user://`，并把实际落点打印出来。
func _resolve_out_path(raw: String) -> String:
	if raw.begins_with("res://") or raw.begins_with("user://"):
		return raw
	if raw.is_absolute_path():
		return raw
	var repo_root := ProjectSettings.globalize_path("res://").trim_suffix("/").get_base_dir()
	return repo_root.path_join(raw)


## 解析 `--key value` 形式的参数（与 asset_check.gd 同一套约定）。
func _parse_args(args: PackedStringArray) -> void:
	var index := 0
	while index < args.size():
		var token := args[index]
		if token == "--help" or token == "-h":
			print("用法：godot --headless --path game res://tests/soak_world.tscn -- "
				+ "[--minutes <分钟>] [--warmup-seconds <秒>] [--sample-seconds <秒>] "
				+ "[--hop-seconds <秒>] [--event-seconds <秒>] [--weather-seconds <秒>] "
				+ "[--quality <档位>] [--out <路径>]")
			print("  --event-seconds 0 = 不强制开关事件，只让事件按条件自然发生")
			print("  --quality low|medium|high = 画质档位（默认用存档里那一档）")
			get_tree().quit(0)
			return
		if token.begins_with("--") and index + 1 < args.size():
			var key := token.substr(2)
			var value := args[index + 1]
			match key:
				"minutes":
					_minutes = float(value)
				"warmup-seconds":
					_warmup_seconds = float(value)
				"sample-seconds":
					_sample_seconds = float(value)
				"hop-seconds":
					_hop_seconds = float(value)
				"event-seconds":
					_event_seconds = float(value)
				"weather-seconds":
					_weather_seconds = float(value)
				"out":
					_out_path = value
			index += 2
			continue
		index += 1
