class_name SfxPlayer
extends Node
## 交互音效（一次性音）的运行时（docs/audio.md §5）。
##
## **它与环境声（`WorldAudio`）是两套东西**：
## 环境声是循环的持续声，有分区、有交叉淡化，响多久由世界决定；
## 一次性音是短促的事件声（弓弦、命中、狼嚎），响一次就完，
## 什么时候响由**发生的事**决定——所以这里不查分区，只查「有没有这条音效」。
##
## ## 为什么做成 autoload
##
## 触发音效的地方到处都是：弓（拉弦、松弦）、箭（破空、命中）、
## 狼（嚎叫、受击、死亡）。它们互相不认识，也不该互相认识。
## 做成全局服务，任何脚本一句 `Sfx.play(&"hit_wood", position)` 就能发声，
## 不用到处找节点、也不用判空。
##
## ## 混音
##
## 一次性音走独立的 `Sfx` 总线，主音量照旧走总线 0。
## 每条音效自己的电平在 `AudioSfx.volume_db` 里（由 `build_audio_sfx.gd` 按混音表算好）。

const SFX_DIR := "res://resources/audio/sfx"
## 交互音效专用总线。与环境声的 `Ambient` 分开，将来要压低交互音时有地方下手。
const SFX_BUS := &"Sfx"

## 非空间音效的播放器数量。玩家自己的声音（拉弦、松弦）走这一组。
const VOICE_COUNT := 8
## 空间音效的播放器数量。命中、狼叫走这一组。
const SPATIAL_VOICE_COUNT := 8
## 同时最多有几个循环通道（弓弦、破空）。
const MAX_LOOP_CHANNELS := 8
## 脚步最轻时的音量比例。力度 0 也不该完全没声音——
## 站定前迈出的最后半步是很轻的，但完全静音会显得「没走到」。
const FOOTSTEP_MIN_SCALE := 0.45
## 落地最轻时的音量比例。轻轻落地本来就没多大动静。
const LAND_MIN_SCALE := 0.5

## 命中面材质 → 音效 id。**箭命中什么材质，就响什么声音**
## （docs/archery-and-realism.md §4 P0-1 / P0-2）。
const SURFACE_SFX := {
	&"soil": &"hit_soil",
	&"wood": &"hit_wood",
	&"stone": &"hit_stone",
	&"metal": &"hit_metal",
	&"water": &"hit_water",
	&"enemy": &"hit_enemy",
}

## 脚下表面材质 → 脚步音效 id。**箭命中与脚步踩是两种声音**：
## 箭扎进土里是一声噗，脚步踩在土上是沙沙。
##
## 键与 `SURFACE_SFX` 是同一套材质（同一份 `arrow_surface` 元数据）。
const FOOTSTEP_SFX := {
	&"soil": &"step_soil",
	&"wood": &"step_wood",
	&"stone": &"step_stone",
	&"metal": &"step_metal",
	&"water": &"step_water",
}

## 落地的声音。**不分材质**：落地是整个身体砸下去，
## 材质那点差别被冲击声盖住了，硬要分只会多出一堆没人听得出的音效。
const LAND_SFX := &"land_thud"

var _bank: Dictionary = {}                       # sfx_id → AudioSfx
var _voices: Array[AudioStreamPlayer] = []
var _spatial_voices: Array[AudioStreamPlayer3D] = []
var _voice_index: int = 0
var _spatial_index: int = 0
## 循环通道：channel → {"player": ..., "sfx": ...}
var _loops: Dictionary = {}
## 最后一次播的音效 id。
##
## **供测试断言「箭命中什么材质就响什么声音」**——
## 材质到音效的映射错了的话，玩家听到的永远是同一个声音。
var _last_played: StringName = &""


func _ready() -> void:
	_ensure_bus()
	_load_sfx()
	_build_voices()
	_connect_signals()
	GameLog.info("Sfx 就绪", {"sfx": _bank.size(), "voices": _voices.size()})


# ---------------------------------------------------------------- 装配


## 交互音效总线。运行时建一条，免得改总线布局影响存档与其它流程。
func _ensure_bus() -> void:
	if AudioServer.get_bus_index(SFX_BUS) >= 0:
		return
	AudioServer.add_bus()
	var index := AudioServer.bus_count - 1
	AudioServer.set_bus_name(index, SFX_BUS)
	AudioServer.set_bus_send(index, &"Master")


## 读音效资源。**缺资源要报出来**，不能默默少一条——
## 「声明了但素材不在」是这类系统最常见的静默失效。
func _load_sfx() -> void:
	var dir := DirAccess.open(SFX_DIR)
	if dir == null:
		GameLog.warn("找不到音效资源目录", {"dir": SFX_DIR})
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var sfx := load(SFX_DIR.path_join(file_name)) as AudioSfx
		if sfx == null:
			GameLog.warn("音效资源类型不对", {"file": file_name})
			continue
		if sfx.sfx_id == &"":
			GameLog.warn("音效资源缺 sfx_id", {"file": file_name})
			continue
		if sfx.stream == null:
			GameLog.warn("音效资源没有素材", {"file": file_name})
			continue
		_bank[sfx.sfx_id] = sfx


## 建播放器组。两种：贴着耳朵的（无空间）与从某处传来的（有空间）。
func _build_voices() -> void:
	for i in VOICE_COUNT:
		var voice := AudioStreamPlayer.new()
		voice.name = "Voice%d" % i
		voice.bus = SFX_BUS
		add_child(voice)
		_voices.append(voice)
	for i in SPATIAL_VOICE_COUNT:
		var voice := AudioStreamPlayer3D.new()
		voice.name = "SpatialVoice%d" % i
		voice.bus = SFX_BUS
		voice.max_distance = 45.0
		voice.unit_size = 12.0
		add_child(voice)
		_spatial_voices.append(voice)


func _connect_signals() -> void:
	# **箭命中什么材质，就响什么声音**。
	# 事件在命中效果生效之后才发（箭的姿态已经是命中后的样子），
	# 位置也一起带过来——命中音该从命中点传来，不是从玩家耳边。
	if not EventBus.arrow_impact.is_connected(_on_arrow_impact):
		EventBus.arrow_impact.connect(_on_arrow_impact)

	# **脚步踩什么材质，就响什么声音**。
	# 这两条是玩家**自己**的声音，所以不走空间音源：
	# 空间音源会让脚步声随着离玩家的距离衰减，而它本来就来自脚下。
	if not EventBus.player_footstep.is_connected(_on_player_footstep):
		EventBus.player_footstep.connect(_on_player_footstep)
	if not EventBus.player_landed.is_connected(_on_player_landed):
		EventBus.player_landed.connect(_on_player_landed)


# ---------------------------------------------------------------- 播放


## 播一条音效（贴着耳朵，不带位置）。
func play(sfx_id: StringName, volume_scale: float = 1.0, pitch: float = 1.0) -> bool:
	var sfx := _bank.get(sfx_id) as AudioSfx
	if sfx == null:
		return false
	var voice := _next_voice()
	if voice == null:
		return false
	_prepare(sfx)
	voice.stream = sfx.stream
	voice.volume_db = sfx.volume_db + _volume_scale_db(volume_scale) + _volume_variation(sfx)
	voice.pitch_scale = maxf(0.01, pitch + _pitch_offset(sfx))
	voice.play()
	_last_played = sfx_id
	return true


## 播一条音效（从某个位置传来）。
func play_at(sfx_id: StringName, position: Vector3, volume_scale: float = 1.0, pitch: float = 1.0) -> bool:
	var sfx := _bank.get(sfx_id) as AudioSfx
	if sfx == null:
		return false
	var voice := _next_spatial_voice()
	if voice == null:
		return false
	_prepare(sfx)
	voice.stream = sfx.stream
	voice.global_position = position
	voice.max_distance = maxf(1.0, sfx.max_distance)
	voice.volume_db = sfx.volume_db + _volume_scale_db(volume_scale) + _volume_variation(sfx)
	voice.pitch_scale = maxf(0.01, pitch + _pitch_offset(sfx))
	voice.play()
	_last_played = sfx_id
	return true


## 开始一个循环通道（弓弦张力、箭矢破空）。
##
## 通道是**带名字的**：同一时刻可能有多个箭在飞，
## 每支箭都要有自己的破空声，所以不能只有一个循环播放器。
func start_loop(channel: StringName, sfx_id: StringName, position: Vector3 = Vector3.ZERO) -> bool:
	var sfx := _bank.get(sfx_id) as AudioSfx
	if sfx == null:
		return false
	if _loops.has(channel):
		stop_loop(channel)
	if _loops.size() >= MAX_LOOP_CHANNELS:
		return false
	_prepare(sfx)
	var voice := AudioStreamPlayer.new()
	voice.name = "Loop_%s" % String(channel)
	voice.bus = SFX_BUS
	add_child(voice)
	voice.stream = sfx.stream
	voice.volume_db = sfx.volume_db
	voice.play()
	_loops[channel] = {"player": voice, "sfx": sfx, "position": position}
	return true


## 开始一个**空间**循环通道（箭在飞时的破空声）。
func start_loop_at(channel: StringName, sfx_id: StringName, position: Vector3) -> bool:
	var sfx := _bank.get(sfx_id) as AudioSfx
	if sfx == null:
		return false
	if _loops.has(channel):
		stop_loop(channel)
	if _loops.size() >= MAX_LOOP_CHANNELS:
		return false
	_prepare(sfx)
	var voice := AudioStreamPlayer3D.new()
	voice.name = "Loop_%s" % String(channel)
	voice.bus = SFX_BUS
	voice.max_distance = maxf(1.0, sfx.max_distance)
	add_child(voice)
	voice.stream = sfx.stream
	voice.global_position = position
	voice.volume_db = sfx.volume_db
	voice.play()
	_loops[channel] = {"player": voice, "sfx": sfx, "position": position}
	return true


## 改循环通道的音高（拉弓时弦声升调、箭飞得越快破空声越高）。
func set_loop_pitch(channel: StringName, pitch: float) -> void:
	var record: Dictionary = _loops.get(channel, {})
	if record.is_empty():
		return
	var voice := record.get("player") as AudioStreamPlayer
	if voice == null:
		return
	voice.pitch_scale = maxf(0.01, pitch)


## 改循环通道的位置（箭在飞，位置一直在变）。
func set_loop_position(channel: StringName, position: Vector3) -> void:
	var record: Dictionary = _loops.get(channel, {})
	if record.is_empty():
		return
	var voice := record.get("player") as AudioStreamPlayer3D
	if voice == null:
		return
	voice.global_position = position


## 停一个循环通道。
func stop_loop(channel: StringName) -> void:
	var record: Dictionary = _loops.get(channel, {})
	if record.is_empty():
		return
	var voice := record.get("player") as Node
	_loops.erase(channel)
	if voice != null and is_instance_valid(voice):
		voice.queue_free()


## 这个循环通道在响吗（供测试断言）。
func is_looping(channel: StringName) -> bool:
	return _loops.has(channel)


# ---------------------------------------------------------------- 查询


## 有没有这条音效。
func has(sfx_id: StringName) -> bool:
	return _bank.has(sfx_id)


## 取一条音效的声明（供测试断言）。
func get_sfx(sfx_id: StringName) -> AudioSfx:
	return _bank.get(sfx_id) as AudioSfx


## 音效库里有多少条。
func bank_size() -> int:
	return _bank.size()


## 最后一次播的音效 id（供测试断言材质到音效的映射）。
func last_played_id() -> StringName:
	return _last_played


## 现在有几个循环通道在响（供测试断言）。
func loop_count() -> int:
	return _loops.size()


# ---------------------------------------------------------------- 内部


func _on_arrow_impact(surface: StringName, position: Vector3) -> void:
	var sfx_id: StringName = SURFACE_SFX.get(surface, &"")
	if sfx_id == &"":
		return
	play_at(sfx_id, position)


## 踩了一步。力度越低声音越小——蹲着走就该比走着轻。
func _on_player_footstep(surface: StringName, _position: Vector3, intensity: float) -> void:
	var sfx_id: StringName = FOOTSTEP_SFX.get(surface, &"")
	if sfx_id == &"":
		return
	play(sfx_id, lerpf(FOOTSTEP_MIN_SCALE, 1.0, clampf(intensity, 0.0, 1.0)))


## 落地。冲击越强声音越大。
func _on_player_landed(_surface: StringName, _position: Vector3, impact: float) -> void:
	play(LAND_SFX, lerpf(LAND_MIN_SCALE, 1.0, clampf(impact, 0.0, 1.0)))


func _next_voice() -> AudioStreamPlayer:
	if _voices.is_empty():
		return null
	var voice := _voices[_voice_index]
	_voice_index = (_voice_index + 1) % _voices.size()
	return voice


func _next_spatial_voice() -> AudioStreamPlayer3D:
	if _spatial_voices.is_empty():
		return null
	var voice := _spatial_voices[_spatial_index]
	_spatial_index = (_spatial_index + 1) % _spatial_voices.size()
	return voice


## 循环标志要对：循环音必须真的循环，一次性音必须真的不循环。
##
## **导入预设未必带对**：换素材库的音轨时它的预设可能开着循环，
## 那条「弓松手」就会每 0.35 秒重播一次。
func _prepare(sfx: AudioSfx) -> void:
	var wav := sfx.stream as AudioStreamWAV
	if wav == null:
		return
	if sfx.loop:
		if wav.loop_mode != AudioStreamWAV.LOOP_FORWARD or wav.loop_end <= 0:
			wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
			wav.loop_begin = 0
			wav.loop_end = int(round(wav.get_length() * wav.mix_rate))
	else:
		wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
		wav.loop_begin = 0
		wav.loop_end = 0


## 随机音高浮动。连着打十箭，每一箭音色一模一样的话听着像机关枪。
func _pitch_offset(sfx: AudioSfx) -> float:
	if sfx.pitch_variation <= 0.0:
		return 0.0
	return randf_range(-sfx.pitch_variation, sfx.pitch_variation)


## 随机音量浮动。
func _volume_variation(sfx: AudioSfx) -> float:
	if sfx.volume_variation <= 0.0:
		return 0.0
	return randf_range(-sfx.volume_variation, sfx.volume_variation)


## 调用方给的音量比例换算成 dB。1.0 = 不变，0.5 = -6 dB。
func _volume_scale_db(scale: float) -> float:
	return linear_to_db(maxf(scale, 0.0001))
