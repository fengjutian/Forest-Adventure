class_name RouteGate
extends RefCounted
## 路线的门槛：这条路现在开没开。
##
## **为什么单独一个类**：门槛要读世界旗标（`GameState`），
## 而 `RouteMap` 在 `--script` 模式（生成器、校验器）下也会被加载——
## 那种模式下 autoload 在编译期不可见，引用它会直接编译失败。
##
## 所以拆成两半：
## - `RouteMap`：查表（纯资源，不碰 autoload）；
## - `RouteGate`：读旗标（只在运行时用）。
##
## **旗标是世界事实，不是任务状态**：倒木被拖开了就是拖开了，
## 跟那条支线有没有被领走无关（与 `RegionGate` 同一套道理）。
##
## **路线的门槛叠在区的门槛之上**：区没开的时候谁都别想进；
## 区开了，这条路自己的条件也满足了，它才真的能走。

## 这条路线现在开没开。没有自己门槛的路线永远开着。
static func is_open(route: RouteDefinition) -> bool:
	if route == null:
		return false
	if not route.is_gated():
		return true
	return GameState.get_flag(route.gate_flag, false)
