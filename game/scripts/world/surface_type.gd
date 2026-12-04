class_name SurfaceType
extends RefCounted
## 表面材质（碰撞体上的元数据 `arrow_surface`）。
##
## **箭与脚步共用这一份事实源**：地面上是什么材质，只声明一次。
## 箭命中它读的是这个元数据，脚步踩它读的也是这个元数据。
## 两边各写一套判定的话，「木头」迟早在一边是 wood、另一边是 timber。
##
## 元数据键名沿用 `arrow_surface`：
## 它已经入库，闸门（`tools/check_arrow_surfaces.py`）也在读它。
## 改名要连带动那个闸门和一堆场景，而改名并不带来任何功能上的好处。

## 元数据键名。
const META := &"arrow_surface"

## 表面材质的名字。箭、脚步、粒子共用这一组。
##
## **常量放在这里而不是箭里**：箭的 `SURFACE_*` 是历史名字，
## 已经被冒烟测试引用着；后来加入的脚步与粒子都该认这份清单，
## 「木头」迟早在一边是 wood、另一边是 timber 的事不能再来一次。
const SOIL := &"soil"
## 树干 / 木质。
const WOOD := &"wood"
## 石头。
const STONE := &"stone"
## 金属。
const METAL := &"metal"
## 水面。
const WATER := &"water"
## 敌人。
const ENEMY := &"enemy"

## 读不到元数据时的兜底：地形按泥土算。
const FALLBACK := SOIL

## 这个碰撞体是什么表面材质。
##
## 读不到就按 `fallback` 算——**不猜**：材质猜错了，箭的插法会错，
## 脚步的声音也会错。
static func of(collider: Object, fallback: StringName = FALLBACK) -> StringName:
	if collider == null:
		return fallback
	var tagged: Variant = collider.get_meta(META, null)
	if tagged == null:
		return fallback
	return StringName(str(tagged))
