extends SceneTree
## 路线资源一致性校验（`res://resources/routes/`）。
##
## **它抓的是什么**：
## 1. 路线表（routes.json）与生成的 .tres 对不上——有人手改过 .tres，
##    或者改了表却忘了重跑生成器；
## 2. 资源加载不出来或类型不对（生成器写坏了）；
## 3. 目录里有表外的残留资源——留着它 = 运行时照样会加载，
##    而路线表里已经没人知道它的存在；
## 4. 路线没有真的穿过它所属区的边界——表里写的是通向雾林，
##    中线却整条都在雾林里，那它连松木林都到不了；
## 5. 门槛旗标与提示没配对——玩家撞上关着的路却不知道为什么；
## 6. **关口算错了**：关口是路线与分界线的交点，
##    摆件与判定都落在它身上；算错的话，倒木会横在路中间偏十米的地方。
##
## **与 `tools/check_routes.py` 的分工**：
## 那道闸门在文件层面比对（不需要引擎）；
## 这一道在引擎里真的把资源加载起来读字段，能抓到「文件看着对、加载不出来」，
## 并且用 `RouteMap` 真的查一遍路，看运行时看到的与表里写的是不是一回事。
##
## **注意**：这个脚本在 `--script` 模式下跑，**autoload 不存在**。
## 所以这里不能用 GameState（路线的门槛旗标在存档里）——
## 存档那一段由冒烟测试守着。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/validate_routes.gd
## ~~~

const ROUTE_DIR := "res://resources/routes"
const ROUTE_TABLE_PATH := "res://resources/routes/routes.json"
const REGION_TABLE_PATH := "res://resources/regions/regions.json"

## 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
## 留一点余量是为了不因浮点表示差异误报。
const EPSILON := 0.0001

var _problems: Array[String] = []


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	_run()
	quit(1 if not _problems.is_empty() else 0)


func _run() -> void:
	var table := _load_json(ROUTE_TABLE_PATH)
	if table.is_empty():
		_fail("读不到路线表：%s" % ROUTE_TABLE_PATH)
		return

	var routes: Variant = table.get("routes", [])
	if typeof(routes) != TYPE_ARRAY or (routes as Array).is_empty():
		_fail("路线表里没有路线")
		return

	var regions := _regions_by_id()

	for route_def in (routes as Array):
		if typeof(route_def) != TYPE_DICTIONARY:
			_fail("路线表里有不是对象的条目")
			return
		_check_route(route_def as Dictionary, regions)

	_check_no_stale_files(routes as Array)
	_check_runtime_lookup(routes as Array)

	if _problems.is_empty():
		print("路线资源校验通过（%d 条路线）" % (routes as Array).size())
		return
	for problem in _problems:
		print("[error] %s" % problem)


## 一条路线：资源存在、加载得起来、逐字段与表一致、真的穿过区的边界。
func _check_route(route_def: Dictionary, regions: Dictionary) -> void:
	var route_id := String(route_def.get("id", ""))
	if route_id == "":
		_fail("路线表里有条目缺 id")
		return

	var path := "%s/%s.tres" % [ROUTE_DIR, route_id]
	if not ResourceLoader.exists(path):
		_fail("路线 %s 缺少资源：%s（跑一次生成器）" % [route_id, path])
		return

	var route := load(path) as RouteDefinition
	if route == null:
		_fail("路线 %s 的资源加载失败或类型不对：%s" % [route_id, path])
		return

	if route.id != StringName(route_id):
		_fail("路线 %s：资源里的 id 是 %s" % [route_id, route.id])
	if route.display_name != String(route_def.get("display_name", "")):
		_fail("路线 %s：display_name 是「%s」，与表的「%s」不一致" % [
			route_id, route.display_name, route_def.get("display_name", "")
		])
	if route.region_id != StringName(route_def.get("region_id", "")):
		_fail("路线 %s：region_id 是 %s，与表的 %s 不一致" % [
			route_id, route.region_id, route_def.get("region_id", "")
		])
	if route.gate_flag != StringName(route_def.get("gate_flag", "")):
		_fail("路线 %s：gate_flag 是 %s，与表的 %s 不一致" % [
			route_id, route.gate_flag, route_def.get("gate_flag", "")
		])
	if route.gate_message != String(route_def.get("gate_message", "")):
		_fail("路线 %s：gate_message 与表不一致" % route_id)

	_check_float(route_id, "width", float(route_def.get("width", 9.0)), route.width)
	_check_float(route_id, "clear_radius", float(route_def.get("clear_radius", 4.2)), route.clear_radius)
	_check_float(route_id, "carve_depth", float(route_def.get("carve_depth", 0.0)), route.carve_depth)
	_check_float(route_id, "carve_width", float(route_def.get("carve_width", 6.0)), route.carve_width)

	# 中线：点数与每个坐标都要对。
	var table_points: Array = []
	for point in route_def.get("points", []):
		if typeof(point) != TYPE_ARRAY or (point as Array).size() < 2:
			continue
		table_points.append(Vector2(float((point as Array)[0]), float((point as Array)[1])))
	if route.points.size() != table_points.size():
		_fail("路线 %s：中线有 %d 个点，与表的 %d 个不一致" % [
			route_id, route.points.size(), table_points.size()
		])
	else:
		for index in table_points.size():
			var expected: Vector2 = table_points[index]
			var got: Vector2 = route.points[index]
			if absf(got.x - expected.x) > EPSILON or absf(got.y - expected.y) > EPSILON:
				_fail("路线 %s：第 %d 个点是 %s，与表的 %s 不一致" % [
					route_id, index + 1, got, expected
				])

	# 门槛旗标与提示必须配对：有旗标没提示 = 一堵透明墙。
	if route.is_gated() != (route.gate_message.strip_edges() != ""):
		_fail("路线 %s：gate_flag 与 gate_message 必须同时有或同时没有" % route_id)

	# 外键与边界：路线必须真的从相邻区穿过来。
	var region_id := String(route_def.get("region_id", ""))
	var region: Variant = regions.get(region_id)
	if typeof(region) != TYPE_DICTIONARY:
		_fail("路线 %s：所属区 %s 在区表里不存在" % [route_id, region_id])
		return
	var region_dict := region as Dictionary
	var z_min := float(region_dict.get("z_min", 0.0))
	var z_max := float(region_dict.get("z_max", 0.0))
	if absf(route.region_z_min - z_min) > EPSILON or absf(route.region_z_max - z_max) > EPSILON:
		_fail("路线 %s：资源里的区间 [%f, %f] 与区表里的 [%f, %f] 不一致" % [
			route_id, route.region_z_min, route.region_z_max, z_min, z_max
		])

	var inside := 0
	var outside := 0
	for point in route.points:
		if point.y >= z_min - EPSILON and point.y < z_max:
			inside += 1
		else:
			outside += 1
	if inside == 0 or outside == 0:
		_fail("路线 %s：中线没有穿过区 %s 的边界（区内 %d 个点、区外 %d 个点）" % [
			route_id, region_id, inside, outside
		])

	# 关口：路线与分界线的交点。它必须真的落在分界线上。
	var gate := route.gate_point()
	var gate_distance := minf(absf(gate.y - z_min), absf(gate.y - z_max))
	if gate_distance > 1.0:
		_fail("路线 %s：关口 %s 离分界线有 %.1f m（摆件与判定都落在它身上）" % [
			route_id, gate, gate_distance
		])


func _check_float(route_id: String, field: String, expected: float, got: float) -> void:
	if absf(got - expected) > EPSILON:
		_fail("路线 %s：%s 是 %s，与表的 %s 不一致" % [route_id, field, got, expected])


## 目录里不能有表外的残留。
func _check_no_stale_files(routes: Array) -> void:
	var expected: Array[String] = []
	for route_def in routes:
		if typeof(route_def) == TYPE_DICTIONARY:
			expected.append(String((route_def as Dictionary).get("id", "")))

	var dir := DirAccess.open(ROUTE_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		_fail("多余的路线资源 %s：路线表里没有它" % file_name)


## 运行时查得到吗？
##
## 这一条是给 `RouteMap` 用的：它从资源目录里读路线，
## 文件层面对上了不代表运行时读得对（类型不对、资源没被索引都会在这里露馅）。
func _check_runtime_lookup(routes: Array) -> void:
	for route_def in routes:
		if typeof(route_def) != TYPE_DICTIONARY:
			continue
		var route_def_dict := route_def as Dictionary
		var route_id := String(route_def_dict.get("id", ""))

		var route := RouteMap.by_id(StringName(route_id))
		if route == null:
			_fail("运行时的 RouteMap 查不到路线 %s" % route_id)
			continue

		# 所属区查得到：门槛判断要知道区开没开。
		var region := RouteMap.owner_of(route)
		if region == null:
			_fail("路线 %s：运行时查不到它所属的区" % route_id)

		# 关口上的点必须落在这条路的走廊里——
		# 玩家站在关口上时，判定要认得出自己站在哪条路上。
		var gate := route.gate_point()
		var found := RouteMap.route_at(gate.x, gate.y)
		if found == null or found.id != route.id:
			_fail("路线 %s：关口 %s 不在自己的走廊里（运行时认不出这条路）" % [route_id, gate])


## 区表里的区，按 id 索引。
##
## **区表顶层是对象，区在 `regions` 数组里**：直接拿顶层当 map 查，
## 会得到「区不存在」——看上去像外键坏了，其实是读错了地方。
func _regions_by_id() -> Dictionary:
	var result: Dictionary = {}
	var table := _load_json(REGION_TABLE_PATH)
	var regions: Variant = table.get("regions", [])
	if typeof(regions) != TYPE_ARRAY:
		return result
	for region in (regions as Array):
		if typeof(region) != TYPE_DICTIONARY:
			continue
		var region_dict := region as Dictionary
		var id_value := String(region_dict.get("id", ""))
		if id_value != "":
			result[id_value] = region_dict
	return result


func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return parsed as Dictionary


func _fail(message: String) -> void:
	_problems.append(message)
