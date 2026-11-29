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
## 3. **轮换天气与昼夜**，并反复 `force_start` / `force_end` 两个世界事件
##    （`night_bloom` 生成 48 丛发光植物，`creek_surge` 改水位与碰撞）——
##    「事件开始时造对象、结束时必须释放」是泄漏的头号嫌疑；
## 4. 每 `--sample-seconds` 采样一次内存、对象数、帧时间。
##
## 它**不判定**。阈值与基线判定在 `tools/perf_baseline.py`——
## 那边才有阈值和单测，这边只负责测量并写 JSON。
##
## 退出码：0 = 跑完并写出了 JSON；2 = 用法错误；3 = 看门狗超时。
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

## 漫游路点（X, Z）。覆盖营地、涌泉、猎人营地、守林站与两个远端，
## 让区块加载/卸载的覆盖面尽量大。
const ROUTE: Array[Vector2] = [
	Vector2(0.0, 0.0),
	Vector2(18.0, -130.0),
	Vector2(142.0, -168.0),
	Vector2(40.0, -240.0),
	Vector2(-320.0, 240.0),
	Vector2(330.0, -300.0),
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

var _player: Player
var _world: ChunkedWorld
var _events: WorldEventManager
var _weather: WeatherController
var _time: TimeOfDay

var _samples: Array[Dictionary] = []
var _route_index := 0
var _weather_index := 0
var _event_phase := 0

var _window_frames := 0
var _window_total_usec := 0
var _window_worst_usec := 0
var _last_hop_at := 0.0
var _last_weather_at := 0.0
var _last_event_at := 0.0

var _events_forced := 0
var _teleports := 0
var _finished := false


func _ready() -> void:
	_parse_args(OS.get_cmdline_user_args())
	if _minutes <= 0.0:
		print("[error] --minutes 必须大于 0")
		get_tree().quit(2)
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

	# 长跑不测操作手感，关掉玩家物理，改由脚本驱动位置。
	_player.set_physics_process(false)

	print("=== 长跑稳定性测试 ===")
	print("时长 %.1f 分钟｜预热 %.1f 秒｜采样 %.1f 秒｜瞬移 %.1f 秒｜事件 %.1f 秒｜天气 %.1f 秒" % [
		_minutes, _warmup_seconds, _sample_seconds, _hop_seconds, _event_seconds, _weather_seconds,
	])
	print("渲染模式：%s" % DisplayServer.get_name())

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

	_write_json(measure_elapsed)
	_finished = true
	get_tree().quit(0)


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

	# 漫游：朝路点走一段，让区块自然地加载与卸载。
	if to_target.length() > ARRIVE_RADIUS:
		var step := to_target.normalized() * WALK_SPEED * get_process_delta_time()
		_place_player(current + step)

	# 天气轮换。
	if elapsed - _last_weather_at >= _weather_seconds:
		_last_weather_at = elapsed
		_weather_index = (_weather_index + 1) % WEATHER_CYCLE.size()
		var weather_id: StringName = WEATHER_CYCLE[_weather_index]
		if _weather != null:
			_weather.set_weather(weather_id)

	# 事件开合：交替开关两个事件，逼出「开始时造对象、结束时释放」这条路径。
	#
	# 频率必须受控——早期版本把它写在了每帧里，一分钟触发了 1652 次，
	# 那不是「压测」，那是「自己制造事件风暴」。
	if _events != null and elapsed - _last_event_at >= _event_seconds:
		_last_event_at = elapsed
		_event_phase += 1
		if _event_phase % 2 == 0:
			_events.force_start(&"night_bloom")
			_events.force_start(&"creek_surge")
			_events_forced += 2
		else:
			_events.force_end(&"night_bloom", &"soak")
			_events.force_end(&"creek_surge", &"soak")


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
		"video_mem_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED),
		"avg_frame_ms": float(_window_total_usec) / float(frames) / 1000.0,
		"worst_frame_ms": float(_window_worst_usec) / 1000.0,
		"frames": _window_frames,
		"loaded_chunks": _world.loaded_chunk_count(),
	})
	_window_frames = 0
	_window_total_usec = 0
	_window_worst_usec = 0


func _write_json(elapsed: float) -> void:
	var wiring := _verify_wiring()
	if not wiring.is_empty():
		for problem: Dictionary in wiring:
			print("[warn] %s：%s" % [str(problem.get("location_id", "?")), str(problem.get("issue", ""))])

	var payload: Dictionary = {
		"schema": "perf-soak/1",
		"mode": "headless" if DisplayServer.get_name() == "headless" else "windowed",
		"duration_seconds": snappedf(elapsed, 0.01),
		"warmup_seconds": snappedf(_warmup_seconds, 0.01),
		"sample_interval_seconds": _sample_seconds,
		"samples": _samples,
		"summary": {
			"teleports": _teleports,
			"events_forced": _events_forced,
			"sample_count": _samples.size(),
		},
		"world_wiring": wiring,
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
				+ "[--out <路径>]")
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
