class_name SpawnPoint
extends Marker3D
## 出生点：玩家倒下后回到这里。
##
## **为什么要有稳定 ID**：节点名是场景里的名字，存档与世界事实只该记稳定 ID。
## 营地的据点 id（`camp` / `fog_wood_shed`）就是稳定 ID——
## 玩家在哪儿歇的脚、倒下后回哪儿，用的是同一串 ID。
##
## 形状与 `FastTravelPoint` 一致：那也是一个「按稳定 ID 认地方」的标记。

## 稳定 ID。进存档与重生流程用。
@export var spawn_id: StringName = &""
## 显示名。给日志与界面用。
@export var display_name: String = ""


func _ready() -> void:
	add_to_group(&"spawn_point")
