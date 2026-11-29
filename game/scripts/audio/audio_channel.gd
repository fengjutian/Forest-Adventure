class_name AudioChannel
extends RefCounted
## 一条正在播放的环境声层：定义 + 播放器 + 淡化状态。
##
## 单独一个类，是因为「定义」是静态资源（.tres，进仓库），
## 而「当前音量」是运行时状态——两者混在一起会让资源被运行时改脏。

## 视为静音的分贝。-60 dB 在线性域是 0.001，耳朵听不见。
const SILENCE_DB := -60.0

var definition: AudioLayer = null
## AudioStreamPlayer 或 AudioStreamPlayer3D。
var player: Node = null
## 目标音量（dB）。
var target_db: float = SILENCE_DB
## 当前音量（dB），向 target_db 渐变。
var current_db: float = SILENCE_DB
## 空间音源的位置是否已经解析过。
var position_resolved: bool = false


## 这一层现在是不是「应该响」。
func wants_audio() -> bool:
	return target_db > SILENCE_DB


## 播放器是不是真的在播。
func is_playing() -> bool:
	if player == null:
		return false
	return bool(player.playing)
