class_name RegionMap
extends RefCounted
## 生态区表：世界坐标 → 区定义。
##
## 区资源由 `res://tools/build_world_regions.gd` 从
## `res://resources/regions/regions.json` 生成，这里只负责读与查。
##
## **区是南北向的带**（z 轴区间，x 方向贯通全图）：
## 主山脊把 1 km 见方的图分成两半，南边松木林，越岭往北是雾林。
##
## **区表必须铺满整个世界**（`tools/check_world_regions.py` 守着这条）：
## 坐标落在所有区之外 = 表有洞。运行时不该默默用一份「默认值」顶上——
## 那等于又冒出第二个事实源，区的规则会各说各话。
##
## 加载是懒的：谁第一次用谁触发。生成器与校验器在 `--script` 模式下跑，
## 那时资源系统还没准备好，不能在类初始化时就去读资源。

const REGION_DIR := "res://resources/regions/"

static var _regions: Array[RegionDefinition] = []
static var _loaded := false
static var _fallback: RegionDefinition = null


## 查不到区时的兜底定义（区表有洞时用）。
##
## 字段默认值就是松木林那套（`RegionDefinition` 的导出默认值）。
## **只警告一次**：区表有洞是设计事故，不是运行时常态。
static func fallback() -> RegionDefinition:
	if _fallback == null:
		_fallback = RegionDefinition.new()
		_fallback.id = &"unknown_region"
		_fallback.display_name = "无名之地"
		push_warning("生态区表有洞：坐标落在所有区之外，按兜底定义算")
	return _fallback


## 读一次区资源。读过了就直接返回。
static func ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true

	var dir := DirAccess.open(REGION_DIR)
	if dir == null:
		push_warning("生态区目录读不到：%s" % REGION_DIR)
		return

	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var definition := load(REGION_DIR.path_join(file_name)) as RegionDefinition
		if definition == null:
			push_warning("生态区资源类型不对：%s" % file_name)
			continue
		_regions.append(definition)

	# 按 z 从小到大排：查区时从北往南扫，命中就返回。
	_regions.sort_custom(func(a: RegionDefinition, b: RegionDefinition) -> bool:
		return a.z_min < b.z_min)


## 全部区。测试用。
static func all() -> Array[RegionDefinition]:
	ensure_loaded()
	return _regions


## 按 id 找区。找不到返回 null。
static func by_id(region_id: StringName) -> RegionDefinition:
	ensure_loaded()
	for region in _regions:
		if region.id == region_id:
			return region
	return null


## 某个 z 落在哪个区。落在所有区之外返回 null（表有洞）。
static func region_at_z(z: float) -> RegionDefinition:
	ensure_loaded()
	for region in _regions:
		if region.contains(z):
			return region
	return null


## 坐标落在哪个区。返回 null 表示表有洞。
static func region_at(x: float, z: float) -> RegionDefinition:
	return region_at_z(z)
