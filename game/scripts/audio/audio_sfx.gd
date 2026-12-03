class_name AudioSfx
extends Resource
## 一条交互音效（一次性音）的声明（docs/audio.md）。
##
## **与环境声层分开**：环境声是循环的持续声，按 RMS 混音、有分区；
## 一次性音是短促的事件声（弓弦、命中、狼嚎），按峰值混音、无分区。
## 两者的导入预设也不同（循环音开循环、一次性音关循环），
## 混在一个资源类型里迟早会有人把循环标志搞反。
##
## **音源是可替换的一层**：这里只声明「要什么声音、响多大」，
## 具体文件由 `stream` 指向。换素材库或 AI 生成的音轨时，
## 替换文件与这里的引用即可，脚本一行都不用改。

@export var sfx_id: StringName = &""
## 音源。**这一项就是「可替换」的地方。**
@export var stream: AudioStream = null
## 这条音效自己的音量（dB）。
@export var volume_db: float = 0.0
## 要循环播吗（弓弦张力、箭矢破空）。一次性音开循环会一直重复。
@export var loop: bool = false
## 空间音源：声音从命中/发声的位置传来，随距离衰减。
## 玩家自己的声音（弓弦、脚步）不该用空间音源。
@export var spatial: bool = true
## 空间音源的可听距离（米）。
@export var max_distance: float = 45.0
## 播放时的随机音高浮动（比例）。0.08 = ±8%。
##
## 连着打十箭，每一箭的音色都一模一样的话，听着像机关枪。
## 一点随机音高能让它像真的。
@export var pitch_variation: float = 0.0
## 播放时的随机音量浮动（比例）。
@export var volume_variation: float = 0.0


## 这一条是不是「有声音可放」。**没有素材的音效不许悄悄混过去**——
## 冒烟测试会逐条检查这一项。
func has_source() -> bool:
	return stream != null
