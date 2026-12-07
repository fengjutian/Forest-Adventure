class_name RegionGate
extends RefCounted
## 区域门槛：某个区现在开没开。
##
## **为什么单独一个类**：门槛要读世界旗标（`GameState`），
## 而 `RegionMap` 在 `--script` 模式（生成器 `build_world_regions.gd`、
## 资源校验器 `validate_world_regions.gd`）下也会被加载——
## 那种模式下 autoload 在编译期不可见，引用它会直接编译失败。
##
## 所以拆成两半：
## - `RegionMap`：查表（纯资源，不碰 autoload）；
## - `RegionGate`：读旗标（只在运行时用）。
##
## **旗标是世界事实，不是任务状态**：山脊上的装置修好了就是修好了，
## 跟那条任务有没有被领走无关（docs/game-design.md §11 D2 的伏笔就是这么铺的）。

## 某个区现在开没开。空旗标的区永远开着。
static func is_open(region: RegionDefinition) -> bool:
	if region == null:
		return false
	if not region.is_gated():
		return true
	return GameState.get_flag(region.gate_flag, false)
