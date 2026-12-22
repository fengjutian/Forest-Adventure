extends SceneTree
## 生成路线资源（`res://resources/routes/*.tres`）。
##
## **路线表在 routes.json 里**，不在这个脚本里：
## `res://resources/routes/routes.json` 是单一事实源，
## `tools/check_routes.py` 读同一份文件做一致性校验——
## 路线不会「脚本里一份、校验器里另一份」。
##
## **为什么不手写 .tres**：字段多（中线折线、走廊宽、两个门槛、挖多深），
## 手写时类型后缀错一个地方，Godot 只会报一句「资源找不到」。
## 所以资源由这个脚本生成再入库，直接改 .tres 会被下次重跑覆盖回去。
##
## **生成器不校验外键**：区表在另一份文件里，
## 外键闭环由文件级闸门 `tools/check_routes.py` 守着——
## 生成器只管把表变成资源。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/build_routes.gd
## ~~~
##
## 失败时**退出码非 0**：生成器报错了还返回 0，
## 「跑过了」和「生成成功」就长得一模一样，那道闸门等于没写。

const ROUTE_DIR := "res://resources/routes"
const ROUTE_TABLE_PATH := "res://resources/routes/routes.json"
const REGION_TABLE_PATH := "res://resources/regions/regions.json"


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	if not _build():
		quit(1)
		return
	quit(0)


func _build() -> bool:
	var table := _load_table()
	if table.is_empty():
		push_error("读不到路线表：%s" % ROUTE_TABLE_PATH)
		return false

	var regions := _load_regions()
	if regions.is_empty():
		push_error("读不到区表：%s" % REGION_TABLE_PATH)
		return false

	var dir_error := DirAccess.make_dir_recursive_absolute(ROUTE_DIR)
	if dir_error != OK and dir_error != ERR_ALREADY_EXISTS:
		push_error("建目录失败：%s（错误 %d）" % [ROUTE_DIR, dir_error])
		return false

	var expected: Array[String] = []
	for route_def in table:
		if typeof(route_def) != TYPE_DICTIONARY:
			push_error("路线表里有不是对象的条目")
			return false
		var route_id := String(route_def.get("id", ""))
		if route_id == "":
			push_error("路线表里有条目缺 id")
			return false
		expected.append(route_id)
		if not _build_route(route_def, route_id, regions):
			return false

	_remove_stale(expected)
	return true


## 写一条路线的 .tres。返回 false 表示失败（调用方要就此停下）。
func _build_route(route_def: Dictionary, route_id: String, regions: Dictionary) -> bool:
	var region_id := String(route_def.get("region_id", ""))
	if not regions.has(region_id):
		# 外键闭环由文件级闸门守着；这里只是不写一份指向空气的资源。
		push_error("路线 %s 指向不存在的区 %s" % [route_id, region_id])
		return false
	var region: Dictionary = regions[region_id]

	var route := RouteDefinition.new()
	route.id = StringName(route_id)
	route.display_name = String(route_def.get("display_name", ""))
	route.region_id = StringName(region_id)
	route.gate_flag = StringName(route_def.get("gate_flag", ""))
	route.gate_message = String(route_def.get("gate_message", ""))
	route.width = float(route_def.get("width", 9.0))
	route.clear_radius = float(route_def.get("clear_radius", 4.2))
	route.carve_depth = float(route_def.get("carve_depth", 0.0))
	route.carve_width = float(route_def.get("carve_width", 6.0))
	# 区表里的区间：关口的坐标（路线与分界线的交点）靠它算。
	route.region_z_min = float(region.get("z_min", 0.0))
	route.region_z_max = float(region.get("z_max", 0.0))

	var points := PackedVector2Array()
	for point in route_def.get("points", []):
		if typeof(point) != TYPE_ARRAY or (point as Array).size() < 2:
			push_error("路线 %s 的中线里有不是坐标的条目" % route_id)
			return false
		var pair: Array = point
		points.append(Vector2(float(pair[0]), float(pair[1])))
	if points.size() < 2:
		push_error("路线 %s 的中线至少要有两个点" % route_id)
		return false
	route.points = points

	var path := "%s/%s.tres" % [ROUTE_DIR, route_id]
	var error := ResourceSaver.save(route, path)
	if error != OK:
		push_error("写路线资源失败：%s（错误 %d）" % [path, error])
		return false
	_normalize_ids(path)
	print("已写入 %s" % path)
	return true


## 把 Godot 随机分配的 ext_resource id 换成固定值。
##
## 只改 id 与它的引用，不动别的内容：改坏了资源会加载失败。
## id 按出现顺序编号，所以重跑一次生成器是**逐字节稳定**的：
## diff 里出现的每一行，都是设计真的变了（docs/forest-pipeline-spec.md §2）。
func _normalize_ids(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("读不回刚写的资源：%s" % path)
		return
	var text := file.get_as_text()
	file.close()

	var id_regex := RegEx.new()
	id_regex.compile("\\[ext_resource[^\\]]*\\bid=\"([^\"]+)\"")
	var mapping: Dictionary = {}
	var counter := 0
	for match_result in id_regex.search_all(text):
		var old_id := match_result.get_string(1)
		if mapping.has(old_id):
			continue
		counter += 1
		mapping[old_id] = "%d_resource" % counter

	for old_id in mapping:
		var new_id := String(mapping[old_id])
		text = text.replace("ExtResource(\"%s\")" % old_id, "ExtResource(\"%s\")" % new_id)
		text = text.replace("id=\"%s\"" % old_id, "id=\"%s\"" % new_id)

	var out := FileAccess.open(path, FileAccess.WRITE)
	if out == null:
		push_error("写不回资源：%s" % path)
		return
	out.store_string(text)
	out.close()


## 路线表（routes.json）。返回 [] 表示读不到或格式不对。
func _load_table() -> Array:
	if not FileAccess.file_exists(ROUTE_TABLE_PATH):
		return []
	var text := FileAccess.get_file_as_string(ROUTE_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("路线表不是合法的 JSON 对象：%s" % ROUTE_TABLE_PATH)
		return []
	var routes: Variant = (parsed as Dictionary).get("routes", [])
	if typeof(routes) != TYPE_ARRAY:
		push_error("路线表里没有 routes 数组：%s" % ROUTE_TABLE_PATH)
		return []
	return routes


## 区表（regions.json）里的区 id → 区定义。
##
## **只为路线服务**：路线要知道自己通向的区在哪一段 z 上，
## 才能算出关口（路线与分界线的交点）在哪里。
func _load_regions() -> Dictionary:
	if not FileAccess.file_exists(REGION_TABLE_PATH):
		return {}
	var text := FileAccess.get_file_as_string(REGION_TABLE_PATH)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	var regions: Variant = (parsed as Dictionary).get("regions", [])
	if typeof(regions) != TYPE_ARRAY:
		return {}
	var result: Dictionary = {}
	for region in regions:
		if typeof(region) != TYPE_DICTIONARY:
			continue
		var region_id := String((region as Dictionary).get("id", ""))
		if region_id == "":
			continue
		result[region_id] = region
	return result


## 删掉表里已经没有的 .tres。
##
## 留着它 = 运行时照样会加载那条路线，而路线表里已经没人知道它的存在。
func _remove_stale(expected: Array[String]) -> void:
	var dir := DirAccess.open(ROUTE_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		var absolute := ProjectSettings.globalize_path("%s/%s" % [ROUTE_DIR, file_name])
		var error := DirAccess.remove_absolute(absolute)
		if error == OK:
			print("已删除过期路线资源：%s" % file_name)
		else:
			push_error("删除过期路线资源失败：%s（错误 %d）" % [file_name, error])
