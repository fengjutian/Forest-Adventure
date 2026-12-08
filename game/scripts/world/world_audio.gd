class_name WorldAudio
extends Node
## 环境声层（docs/technical-design.md §4.1；docs/audio.md）。
##
## 职责只有一句话：**决定哪一层该响、响多大、什么时候交叉淡化**。
##
## **音源是可替换的一层**：具体文件由 zone 资源里的 `AudioLayer.stream` 指向，
## 换成素材库或 AI 生成的音轨时，替换文件与资源引用即可，这个脚本一行都不用改。
##
## 分区直接复用世界的 `LocationTrigger`（location_id），不另加触发器：
## 营地 / 溪谷上游 / 守林站 / 猎人营地遗址 各有一套 zone 资源。
## 「全局层」（风、松针、林鸟、夜虫、雨）任何时候都在，
## 具体区域用 zone 的 `global_gain_db` 把它们压低——
## 营地里风声该小一点，森林里该大一点（docs/first-scene-design.md §9.2）。
##
## **分区还有第二种进入方式：生态区带来的专属声景。**
## 区表（`res://resources/regions/regions.json`）的 `audio_zone` 字段指到某个分区，
## 玩家的区一变（`EventBus.region_changed`），这一套声景就跟着开关：
## 雾林有自己的底噪与异常声响，并把全局层压低 6 dB——雾林听起来该是「闷」的。
##
## 空间音源（溪水）按位置衰减，它同时是**导航线索**：
## 玩家靠水声判断哪边是溪流（docs/first-scene-design.md §12）。
##
## 主音量走 `SettingsManager`（总线 0），这里只管各层自己的增益。

const ZONE_DIR := "res://resources/audio/zones"
## 环境声专用总线。将来要压低环境声（对话、无线电）时有地方下手。
const AMBIENT_BUS := &"Ambient"

## 交叉淡化速度（dB/秒）。太小会听出「切」的那一下，太大会糊在一起。
const FADE_DB_PER_SECOND := 8.0
## 视为静音的分贝。-60 dB 在线性域是 0.001，耳朵听不见。
const SILENCE_DB := AudioChannel.SILENCE_DB

## 夜晚的时段。与 `night_bloom.tres` 的时间窗口一致（21:00 → 04:00）。
## 冒烟测试会断言这两处没有走偏。
const NIGHT_START_MINUTES := 1260.0
const NIGHT_END_MINUTES := 240.0

var _zones: Dictionary = {}            # zone_id → AudioZone
var _channels: Dictionary = {}         # layer_id → AudioChannel
var _active_locations: Dictionary = {}  # location_id → true
## 当前生态区带来的专属分区。zone_id → true。
##
## **与位置触发器分开记**：位置分区有空间锚点（触发器在那儿），
## 生态区分区没有——它是「整片林子都是这个声景」，不是「某个点」。
var _region_zones: Dictionary = {}
var _weather: StringName = &"clear"
var _night: bool = false


func _ready() -> void:
	_ensure_bus()
	_load_zones()
	_build_channels()
	_connect_signals()
	_refresh_targets()
	GameLog.info("WorldAudio 就绪", {"zones": _zones.size(), "layers": _channels.size()})


func _process(delta: float) -> void:
	_update_night_state()
	_fade_channels(delta)


# ---------------------------------------------------------------- 装配


## 环境声总线。运行时建一条，免得改总线布局影响存档与其它流程。
func _ensure_bus() -> void:
	if AudioServer.get_bus_index(AMBIENT_BUS) >= 0:
		return
	AudioServer.add_bus()
	var index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(index, AMBIENT_BUS)
	AudioServer.set_bus_send(index, &"Master")


## 读分区资源。**缺资源要报出来**，不能默默少一层——
## 「声明了但素材不在」是这类系统最常见的静默失效。
func _load_zones() -> void:
	var dir := DirAccess.open(ZONE_DIR)
	if dir == null:
		GameLog.warn("找不到音频分区目录", {"dir": ZONE_DIR})
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var zone := load(ZONE_DIR.path_join(file_name)) as AudioZone
		if zone == null:
			GameLog.warn("音频分区资源类型不对", {"file": file_name})
			continue
		if zone.zone_id == &"":
			GameLog.warn("音频分区缺 zone_id", {"file": file_name})
			continue
		_zones[zone.zone_id] = zone


## 每条层建一个播放器。
func _build_channels() -> void:
	for zone_id in _zones:
		var zone: AudioZone = _zones[zone_id]
		for layer in zone.layers:
			if layer == null:
				continue
			if layer.layer_id == &"":
				GameLog.warn("音频层缺 layer_id", {"zone": zone_id})
				continue
			if _channels.has(layer.layer_id):
				GameLog.warn("音频层重复声明，后者被忽略", {
					"layer": layer.layer_id, "zone": zone_id,
				})
				continue
			_channels[layer.layer_id] = _make_channel(layer, zone)


func _make_channel(layer: AudioLayer, zone: AudioZone) -> AudioChannel:
	var channel := AudioChannel.new()
	channel.definition = layer
	if layer.spatial:
		var spatial := AudioStreamPlayer3D.new()
		spatial.max_distance = layer.max_distance
		spatial.unit_size = layer.unit_size
		spatial.bus = AMBIENT_BUS
		add_child(spatial)
		channel.player = spatial
	else:
		var flat := AudioStreamPlayer.new()
		flat.bus = AMBIENT_BUS
		add_child(flat)
		channel.player = flat
	channel.player.stream = layer.stream
	_ensure_looping(channel.player.stream)
	return channel


## 保证素材是**循环**的。
##
## 环境声靠循环撑起整段体验：不循环的话每 8 秒硬切一次，接缝处的「咔」会被听见。
## 导入预设里已经设成 Forward（`edit/loop_mode=2`），这里是兜底——
## 换成素材库的音轨时，它的导入预设未必带循环标记。
func _ensure_looping(stream: AudioStream) -> void:
	var wav := stream as AudioStreamWAV
	if wav == null:
		return
	if wav.loop_mode == AudioStreamWAV.LOOP_FORWARD and wav.loop_end > 0:
		return
	var frames := int(round(wav.get_length() * wav.mix_rate))
	if frames <= 0:
		GameLog.warn("音源长度为 0，没法设循环", {"stream": stream.resource_path})
		return
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = frames
	GameLog.info("音源没有循环标记，已在运行时打开循环", {
		"stream": stream.resource_path, "frames": frames,
	})


func _connect_signals() -> void:
	EventBus.location_entered.connect(_on_location_entered)
	EventBus.location_exited.connect(_on_location_exited)
	EventBus.weather_changed.connect(_on_weather_changed)
	EventBus.region_changed.connect(_on_region_changed)


# ---------------------------------------------------------------- 区域与条件


func _on_location_entered(location_id: StringName) -> void:
	_active_locations[location_id] = true
	_refresh_targets()


func _on_location_exited(location_id: StringName) -> void:
	_active_locations.erase(location_id)
	_refresh_targets()


func _on_weather_changed(new_weather: StringName) -> void:
	_weather = new_weather
	_refresh_targets()


## 玩家的区变了。换成这一区带来的专属声景。
##
## **区的 audio_zone 是外键**：它指向的分区必须真的在 `_zones` 里。
## 找不到（表里写错了、或生成资源没入库）就当这一区没有专属声景——
## 但要在日志里报出来，**不能默默少一套声景**：
## 「声明了但没生效」是这类系统最常见的静默失效。
func _on_region_changed(region_id: StringName, _display_name: String) -> void:
	_region_zones.clear()
	var region := RegionMap.by_id(region_id)
	if region == null:
		GameLog.warn("收到未知生态区的变更", {"region": region_id})
		_refresh_targets()
		return
	if region.audio_zone == &"":
		_refresh_targets()
		return
	if not _zones.has(region.audio_zone):
		GameLog.warn("生态区指向的音频分区不存在", {
			"region": region_id, "audio_zone": region.audio_zone,
		})
		_refresh_targets()
		return
	_region_zones[region.audio_zone] = true
	_refresh_targets()


## 昼夜由 GameState 的时间推。TimeOfDay 每帧更新它，
## 这里不另外接信号，少一处可能对不上的地方。
func _update_night_state() -> void:
	var minutes := GameState.time_of_day_minutes
	var is_night := false
	if NIGHT_START_MINUTES <= NIGHT_END_MINUTES:
		is_night = minutes >= NIGHT_START_MINUTES and minutes <= NIGHT_END_MINUTES
	else:
		# 跨零点（21:00 → 04:00）
		is_night = minutes >= NIGHT_START_MINUTES or minutes <= NIGHT_END_MINUTES
	if is_night == _night:
		return
	_night = is_night
	_refresh_targets()


## 某一层现在该不该响。
##
## **一条层有两条路可以响**：跟着位置触发器（营地、溪谷上游……），
## 或者跟着当前生态区（雾林那套专属声景）。两条都不在 → 不响。
func _layer_active(layer: AudioLayer) -> bool:
	if layer.zone_id != &"":
		if not _active_locations.has(layer.zone_id) and not _region_zones.has(layer.zone_id):
			return false
	return _condition_met(layer.condition)


func _condition_met(condition: StringName) -> bool:
	match condition:
		&"":
			return true
		&"rain":
			return _weather == &"rain"
		&"night":
			return _night
		&"day":
			return not _night
		&"fog":
			return _weather == &"fog"
	return true


## 当前区域对全局层的压低量。多个区域同时生效时取压得最狠的那个。
##
## **生效的分区有两类**：位置触发器所在的分区 + 当前生态区带来的专属分区。
## 两者都算，因为它们压的是同一批全局层（风、松针、林鸟）。
func _active_duck_db() -> float:
	var duck := 0.0
	var found := false
	for zone_id in _duck_sources():
		var zone: AudioZone = _zones.get(zone_id, null)
		if zone == null:
			continue
		if not found or zone.global_gain_db < duck:
			duck = zone.global_gain_db
			found = true
	return duck


## 所有对全局层生效的分区。
func _duck_sources() -> Array[StringName]:
	var result: Array[StringName] = []
	for zone_id in _active_locations:
		result.append(zone_id)
	for zone_id in _region_zones:
		if not result.has(zone_id):
			result.append(zone_id)
	return result


## 重算每层的目标音量。
func _refresh_targets() -> void:
	var duck := _active_duck_db()
	for channel_id in _channels:
		var channel: AudioChannel = _channels[channel_id]
		var layer := channel.definition
		var target := SILENCE_DB
		if _layer_active(layer):
			target = layer.volume_db
			if layer.zone_id == &"":
				# 全局层：被当前区域压低
				target += duck
		channel.target_db = target


# ---------------------------------------------------------------- 播放


## 向目标音量渐变。渐完之后停掉播放器，省得空转。
##
## 起停与渐变分开判：**渐变结束的那一帧也要管起停**，
## 否则「音量恰好等于目标」的时刻会漏掉播放器的启停。
func _fade_channels(delta: float) -> void:
	var step := FADE_DB_PER_SECOND * delta
	for channel_id in _channels:
		var channel: AudioChannel = _channels[channel_id]
		var player := channel.player
		if player == null:
			continue
		if not is_equal_approx(channel.current_db, channel.target_db):
			channel.current_db = move_toward(channel.current_db, channel.target_db, step)
			player.volume_db = channel.current_db
		if channel.wants_audio():
			if not player.playing:
				_resolve_spatial_position(channel)
				player.play()
		elif player.playing and channel.current_db <= SILENCE_DB:
			player.stop()


## 空间音源的位置。**第一次真正要响的时候才解析**——
## 那时世界场景一定已经加载完了（启动早期解析会拿到空场景）。
func _resolve_spatial_position(channel: AudioChannel) -> void:
	if channel.position_resolved:
		return
	channel.position_resolved = true
	var player := channel.player as AudioStreamPlayer3D
	if player == null:
		return
	var layer := channel.definition
	var position := Vector3.ZERO
	if layer.position_from_group != &"":
		for node in get_tree().get_nodes_in_group(layer.position_from_group):
			var node3d := node as Node3D
			if node3d != null:
				position = node3d.global_position
				break
	else:
		position = _zone_anchor(layer.zone_id)
	player.global_position = position


## 区域触发器的位置。区域没找到就回原点（总比没有强）。
func _zone_anchor(zone_id: StringName) -> Vector3:
	if zone_id == &"":
		return Vector3.ZERO
	for node in get_tree().get_nodes_in_group(&"location_trigger"):
		var trigger := node as LocationTrigger
		if trigger != null and trigger.location_id == zone_id:
			return trigger.global_position
	return Vector3.ZERO


# ---------------------------------------------------------------- 对外接口


## 当前生效的区域（location_id 列表）。
func active_locations() -> Array[StringName]:
	var result: Array[StringName] = []
	for zone_id in _active_locations:
		result.append(zone_id)
	return result


## 某一层的目标音量（dB）。测试用。
func layer_target_db(layer_id: StringName) -> float:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return SILENCE_DB
	return channel.target_db


## 某一层是不是「应该响」。
func layer_wants_audio(layer_id: StringName) -> bool:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return false
	return channel.wants_audio()


## 某一层是不是真的在播。
func layer_is_playing(layer_id: StringName) -> bool:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return false
	return channel.is_playing()


## 已装配的层数。
func channel_count() -> int:
	return _channels.size()


## 已装配的分区数。
func zone_count() -> int:
	return _zones.size()


## 某个分区在不在。区表指向的分区不存在时，靠它查出来。
func zone_exists(zone_id: StringName) -> bool:
	return _zones.has(zone_id)


## 某个分区里的层 id。测试用它检查「分区该有的层齐不齐」。
func zone_layer_ids(zone_id: StringName) -> Array[StringName]:
	var result: Array[StringName] = []
	var zone: AudioZone = _zones.get(zone_id, null)
	if zone == null:
		return result
	for layer in zone.layers:
		if layer != null:
			result.append(layer.layer_id)
	return result


## 当前生态区带来的专属分区。测试用。
func active_region_zones() -> Array[StringName]:
	var result: Array[StringName] = []
	for zone_id in _region_zones:
		result.append(zone_id)
	return result


## 列出所有层 id。测试用它逐层检查素材齐不齐。
func layer_ids() -> Array[StringName]:
	var result: Array[StringName] = []
	for channel_id in _channels:
		result.append(channel_id)
	return result


## 某一层有没有音源。**没有素材的层要能被查出来**。
func layer_has_source(layer_id: StringName) -> bool:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return false
	return channel.definition.has_source()


## 某一层现在的音量（dB）。正在向目标渐变——测试用来看交叉淡化有没有在动。
func layer_current_db(layer_id: StringName) -> float:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return SILENCE_DB
	return channel.current_db


## 某一层的素材是不是**循环**的。
##
## 环境声靠循环撑起整段体验：不循环的话每 8 秒硬切一次，接缝处的「咔」会被听见。
func layer_loops(layer_id: StringName) -> bool:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return false
	var wav := channel.definition.stream as AudioStreamWAV
	if wav == null:
		return false
	return wav.loop_mode == AudioStreamWAV.LOOP_FORWARD and wav.loop_end > 0


## 某一层是不是空间音源（用 AudioStreamPlayer3D 播，随距离衰减）。
func layer_is_spatial(layer_id: StringName) -> bool:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return false
	return channel.player is AudioStreamPlayer3D


## 空间音源解析出来的位置。测试用来看声音是不是真的钉在溪水上。
func layer_position(layer_id: StringName) -> Vector3:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return Vector3.ZERO
	var spatial := channel.player as AudioStreamPlayer3D
	if spatial == null:
		return Vector3.ZERO
	return spatial.global_position


## 某个分区对全局层的压低量（dB）。
func zone_gain_db(zone_id: StringName) -> float:
	var zone: AudioZone = _zones.get(zone_id, null)
	if zone == null:
		return 0.0
	return zone.global_gain_db


## 某一层自己的音量（dB），不含区域压低。测试用来推算期望值。
func layer_base_db(layer_id: StringName) -> float:
	var channel: AudioChannel = _channels.get(layer_id, null)
	if channel == null:
		return SILENCE_DB
	return channel.definition.volume_db
