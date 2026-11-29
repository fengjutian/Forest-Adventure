class_name AudioLayer
extends Resource
## 一条环境声层（docs/audio.md）。
##
## **音源是可替换的一层**：这里只声明「要什么声音、什么时候响」，
## 具体文件由 `stream` 指向。换素材库或 AI 生成的音轨时，
## 替换文件与这里的引用即可，脚本一行都不用改。
##
## 条件（`condition`）：
## - 空 = 常驻；
## - `rain` = 下雨时；
## - `night` = 夜晚时；
## - `day` = 白天时；
## - `fog` = 雾天时。

@export var layer_id: StringName = &""
## 所属区域。对应世界的 location_id（营地 / 溪谷上游 / 守林站…）。
## 留空 = 全局层，任何时候都在。
@export var zone_id: StringName = &""
## 音源。**这一项就是「可替换」的地方。**
@export var stream: AudioStream = null
## 这层自己的音量（dB）。
@export var volume_db: float = 0.0
## 生效条件，见文件头的说明。
@export var condition: StringName = &""
## 空间音源：声音从某个位置传来，随距离衰减。
## 溪水声用它——它同时是**导航线索**（docs/first-scene-design.md §12）。
@export var spatial: bool = false
## 空间音源的位置从哪个分组解析（取第一个节点的世界坐标）。
## 留空则用所属区域的触发器位置。写分组而不是写死坐标，
## 是为了场景挪位置时声音跟着走。
@export var position_from_group: StringName = &""
## 空间音源的可听距离（米）。
@export var max_distance: float = 45.0
## 空间音源的衰减尺度。
@export var unit_size: float = 12.0


## 这一层是不是「有声音可放」。**没有素材的层不许悄悄混过去**——
## 冒烟测试会逐层检查这一项。
func has_source() -> bool:
	return stream != null
