class_name AudioZone
extends Resource
## 一个音频分区（docs/audio.md）。
##
## 分区直接复用世界的 `LocationTrigger`（location_id），不另加触发器：
## 营地、溪谷上游、守林站、猎人营地遗址各一套 zone 资源。
##
## 「全局层」（风、松针、林鸟、夜虫、雨）不属于任何分区，任何时候都在；
## 具体区域通过 `global_gain_db` 把它们压低——营地里风声该小一点，
## 森林里该大一点（docs/first-scene-design.md §9.2）。

@export var zone_id: StringName = &""
## 本区对全局层的压低量（dB）。多个区域同时生效时取**压得最狠**的那个。
@export var global_gain_db: float = 0.0
## 本区专属的环境声层。
@export var layers: Array[AudioLayer] = []
