class_name RegionDefinition
extends Resource
## 生态区定义。**不要手写 .tres**：区表在 `res://resources/regions/regions.json`，
## 由 `res://tools/build_world_regions.gd` 生成，这里只定义字段。
##
## 一个区是一段南北向的世界地带（z 轴区间），x 方向贯通全图。
## 山脊把图分成两半：南边是松木林，越岭往北是雾林。

## 区 id。稳定 ID，进存档与日志用。
@export var id: StringName = &""
## 显示名。HUD 提示与日志用。
@export var display_name: String = ""
## 带的北界（z 更小的一侧）。含。
@export var z_min: float = 0.0
## 带的南界（z 更大的一侧）。不含。
@export var z_max: float = 0.0

## 能见度上限（米）。0 = 不限。
##
## 雾林里常年有雾：能见距离被压到 70 m 左右，
## 出了林子再回到天气的基准能见度。
@export var visibility_cap: float = 0.0

## 植被密度上限。0～1，超过 1 的部分会被裁掉。
@export var vegetation_density: float = 0.72
## 白桦占比（雾林里白桦是主要的活树）。
@export var birch_ratio: float = 0.22
## 枯立木（断头死树）占比。雾林里死树多。
@export var snag_ratio: float = 0.07
## 倒木占比。
@export var deadwood_ratio: float = 0.012

## 地表色调。区域地面往这个颜色偏。
@export var ground_tint: Color = Color(0.19, 0.29, 0.15)
## 偏向地表色调的力度。0 = 完全不偏。
@export var ground_tint_amount: float = 0.0

## 威胁倍率：这一带刷多少敌人（1.0 = 基准）。
@export var threat_multiplier: float = 1.0

## 进入这一区需要的世界旗标。空 = 不需要门槛。
##
## 雾林要等山脊上的信号装置修好（`fog_forest_open`）才开：
## 门槛是**世界里的事实**，不是任务状态——
## 装置修好了就是修好了，跟任务有没有领不领无关。
@export var gate_flag: StringName = &""
## 门槛没开时给玩家看的世界内反馈。
@export var gate_message: String = ""

## 这一区**专属的音频分区**。空 = 没有专属分区（用全局层）。
##
## 分区资源在 `res://resources/audio/zones/`（分区表 `zones.json`）。
## 玩家的区一变，这一套声景就跟着开关：雾林有自己的底噪与异常声响，
## 同时把全局层（风、松针、林鸟）压低——雾林听起来该是「闷」的。
##
## **这是个外键**：指向的分区必须真实存在，
## `tools/check_world_regions.py` 守着这条（否则声景是静音的，而且没人发现）。
@export var audio_zone: StringName = &""


## 这个区是否要旗标才能进。
func is_gated() -> bool:
	return gate_flag != &""


## 区的 z 区间是否包含这个坐标。
func contains(z: float) -> bool:
	return z >= z_min and z < z_max
