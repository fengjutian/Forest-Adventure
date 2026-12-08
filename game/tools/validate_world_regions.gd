extends SceneTree
## 生态区资源一致性校验（`res://resources/regions/`）。
##
## **它抓的是什么**：
## 1. 区表（regions.json）与生成的 .tres 对不上——有人手改过 .tres，
##    或者改了表却忘了重跑生成器；
## 2. 资源加载不出来或类型不对（生成器写坏了）；
## 3. 目录里有表外的残留资源——留着它 = 运行时照样会加载，
##    而区表里已经没人知道它的存在；
## 4. 区表有缝或有重叠——玩家走进洞里，运行时只能默默用兜底定义顶上。
## 5. 区带来的专属声景（``audio_zone``）指向的分区资源加载不出来，
##    或者那一层没有音源——声景会一直是静音的，而区表看起来一切正常。
##
## **与 `tools/check_world_regions.py` 的分工**：
## 那道闸门在文件层面比对（不需要引擎）；
## 这一道在引擎里真的把资源加载起来读字段，能抓到「文件看着对、加载不出来」，
## 并且用 `RegionMap` 真的查一遍区，看运行时看到的与表里写的是不是一回事。
##
## **注意**：这个脚本在 `--script` 模式下跑，**autoload 不存在**。
## 所以这里不能用 GameState（区域门槛要读世界旗标）——
## 门槛闭环由文件级闸门 `tools/check_world_regions.py` 守着。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/validate_world_regions.gd
## ~~~

const REGION_DIR := "res://resources/regions"
const REGION_TABLE_PATH := "res://resources/regions/regions.json"
## 音频分区资源目录。区表的 audio_zone 指到这里的某个分区。
const ZONE_DIR := "res://resources/audio/zones"

## 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
## 留一点余量是为了不因浮点表示差异误报。
const EPSILON := 0.0001

## 世界边长的一半（米）。区表必须盖住整个世界。
const WORLD_HALF_SIZE := 512.0

var _problems: Array[String] = []


func _initialize() -> void:
	# 看门狗：脚本报错时 SceneTree 照常进主循环，没有它进程会一直转到超时。
	var watchdog := create_timer(120.0)
	watchdog.timeout.connect(func() -> void: quit(3))
	_run()
	quit(1 if not _problems.is_empty() else 0)


func _run() -> void:
	var table := _load_json(REGION_TABLE_PATH)
	if table.is_empty():
		_fail("读不到区表：%s" % REGION_TABLE_PATH)
		return

	var regions: Variant = table.get("regions", [])
	if typeof(regions) != TYPE_ARRAY or (regions as Array).is_empty():
		_fail("区表里没有区域")
		return

	for region_def in (regions as Array):
		if typeof(region_def) != TYPE_DICTIONARY:
			_fail("区表里有不是对象的条目")
			return
		_check_region(region_def as Dictionary)

	_check_coverage(regions as Array)
	_check_no_stale_files(regions as Array)
	_check_runtime_lookup(regions as Array)
	_check_audio_zones(regions as Array)

	if _problems.is_empty():
		print("生态区资源校验通过（%d 个区）" % (regions as Array).size())
		return
	for problem in _problems:
		print("[error] %s" % problem)


## 一个区：资源存在、加载得起来、逐字段与表一致。
func _check_region(region_def: Dictionary) -> void:
	var region_id := String(region_def.get("id", ""))
	if region_id == "":
		_fail("区表里有条目缺 id")
		return

	var path := "%s/%s.tres" % [REGION_DIR, region_id]
	if not ResourceLoader.exists(path):
		_fail("区 %s 缺少资源：%s（跑一次生成器）" % [region_id, path])
		return

	var definition := load(path) as RegionDefinition
	if definition == null:
		_fail("区 %s 的资源加载失败或类型不对：%s" % [region_id, path])
		return

	if definition.id != StringName(region_id):
		_fail("区 %s：资源里的 id 是 %s" % [region_id, definition.id])
	if definition.display_name != String(region_def.get("display_name", "")):
		_fail(
			"区 %s：display_name 是「%s」，与表的「%s」不一致" % [
				region_id, definition.display_name, region_def.get("display_name", "")
			]
		)

	_check_float(region_id, "z_min", float(region_def.get("z_min", 0.0)), definition.z_min)
	_check_float(region_id, "z_max", float(region_def.get("z_max", 0.0)), definition.z_max)
	_check_float(
		region_id, "visibility_cap",
		float(region_def.get("visibility_cap", 0.0)), definition.visibility_cap
	)
	_check_float(
		region_id, "vegetation_density",
		float(region_def.get("vegetation_density", 0.72)), definition.vegetation_density
	)
	_check_float(
		region_id, "birch_ratio",
		float(region_def.get("birch_ratio", 0.22)), definition.birch_ratio
	)
	_check_float(
		region_id, "snag_ratio",
		float(region_def.get("snag_ratio", 0.07)), definition.snag_ratio
	)
	_check_float(
		region_id, "deadwood_ratio",
		float(region_def.get("deadwood_ratio", 0.012)), definition.deadwood_ratio
	)
	_check_float(
		region_id, "ground_tint_amount",
		float(region_def.get("ground_tint_amount", 0.0)), definition.ground_tint_amount
	)
	_check_float(
		region_id, "threat_multiplier",
		float(region_def.get("threat_multiplier", 1.0)), definition.threat_multiplier
	)
	_check_float(region_id, "gate_message_is_empty",
		1.0 if definition.gate_message.is_empty() else 0.0,
		1.0 if String(region_def.get("gate_message", "")).is_empty() else 0.0)

	if definition.gate_flag != StringName(region_def.get("gate_flag", "")):
		_fail(
			"区 %s：gate_flag 是 %s，与表的 %s 不一致" % [
				region_id, definition.gate_flag, region_def.get("gate_flag", "")
			]
		)

	# 色调：三个分量逐一比
	var tint: Variant = region_def.get("ground_tint", [])
	if typeof(tint) != TYPE_ARRAY or (tint as Array).size() < 3:
		_fail("区 %s：表里的 ground_tint 不是三个分量的数组" % region_id)
		return
	var parts := tint as Array
	var components := [definition.ground_tint.r, definition.ground_tint.g, definition.ground_tint.b]
	for index in range(3):
		var expected := float(parts[index])
		var got := float(components[index])
		if absf(got - expected) > EPSILON:
			_fail(
				"区 %s：ground_tint[%d] 是 %s，与表的 %s 不一致" % [
					region_id, index, got, expected
				]
			)


func _check_float(region_id: String, field: String, expected: float, got: float) -> void:
	if absf(got - expected) > EPSILON:
		_fail("区 %s：%s 是 %s，与表的 %s 不一致" % [region_id, field, got, expected])


## 区表必须无缝无叠地盖住整个世界。
func _check_coverage(regions: Array) -> void:
	var ordered: Array = []
	for region_def in regions:
		if typeof(region_def) != TYPE_DICTIONARY:
			continue
		ordered.append(region_def as Dictionary)
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.get("z_min", 0.0)) < float(b.get("z_min", 0.0)))
	if ordered.is_empty():
		return

	if absf(float((ordered[0] as Dictionary).get("z_min", 0.0)) + WORLD_HALF_SIZE) > EPSILON:
		_fail("区表没盖住世界北界（z = -%f）" % WORLD_HALF_SIZE)

	for index in range(ordered.size() - 1):
		var previous := ordered[index] as Dictionary
		var current := ordered[index + 1] as Dictionary
		var previous_max := float(previous.get("z_max", 0.0))
		var current_min := float(current.get("z_min", 0.0))
		if absf(previous_max - current_min) > EPSILON:
			_fail(
				"区表在 %s 与 %s 之间有缝或重叠（%f → %f）" % [
					previous.get("id", "?"), current.get("id", "?"),
					previous_max, current_min
				]
			)

	if absf(float((ordered[-1] as Dictionary).get("z_max", 0.0)) - WORLD_HALF_SIZE) > EPSILON:
		_fail("区表没盖住世界南界（z = %f）" % WORLD_HALF_SIZE)


## 目录里不能有表外的残留。
func _check_no_stale_files(regions: Array) -> void:
	var expected: Array[String] = []
	for region_def in regions:
		if typeof(region_def) == TYPE_DICTIONARY:
			expected.append(String((region_def as Dictionary).get("id", "")))

	var dir := DirAccess.open(REGION_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		_fail("多余的区资源 %s：区表里没有它" % file_name)


## 运行时查得到吗？
##
## 这一条是给 `RegionMap` 用的：它从资源目录里读区，
## 文件层面对上了不代表运行时读得对（类型不对、资源没被索引都会在这里露馅）。
func _check_runtime_lookup(regions: Array) -> void:
	var loaded := RegionMap.all()
	if loaded.size() != regions.size():
		_fail(
			"运行时读到 %d 个区，区表里有 %d 个——两者对不上" % [loaded.size(), regions.size()]
		)

	# 沿 z 轴扫一遍：每个采样点都必须落在某个区里。
	var step := 8.0
	var z := -WORLD_HALF_SIZE
	while z < WORLD_HALF_SIZE:
		if RegionMap.region_at_z(z) == null:
			_fail("运行时有查不到的区：z = %f" % z)
			return
		z += step
	if RegionMap.region_at_z(WORLD_HALF_SIZE - 0.01) == null:
		_fail("运行时有查不到的区：世界南界")


## 生态区带来的专属声景：区的 audio_zone 必须指向一个真的能加载的分区。
##
## **这一条抓的是「声景一直是静音的」**：区表写了一个分区 id，
## 但那个分区资源没生成、加载不出来、里面一层都没有，
## 或者某一层没有素材——这些都不会让任何程序报错，
## 玩家只会觉得「雾林好像没什么声音」。
func _check_audio_zones(regions: Array) -> void:
	for region_def in regions:
		if typeof(region_def) != TYPE_DICTIONARY:
			continue
		var region := region_def as Dictionary
		var region_id := String(region.get("id", ""))
		var audio_zone := String(region.get("audio_zone", ""))
		if audio_zone == "":
			continue

		var path := "%s/%s.tres" % [ZONE_DIR, audio_zone]
		if not ResourceLoader.exists(path):
			_fail("区 %s：audio_zone 指向 %s，但分区资源不存在：%s" % [
				region_id, audio_zone, path
			])
			continue
		var zone := load(path) as AudioZone
		if zone == null:
			_fail("区 %s：音频分区 %s 加载失败或类型不对：%s" % [region_id, audio_zone, path])
			continue
		if zone.layers.is_empty():
			_fail("区 %s：音频分区 %s 一层都没有——它响不出任何东西" % [
				region_id, audio_zone
			])
		for layer in zone.layers:
			if layer == null:
				_fail("区 %s：音频分区 %s 里有空层" % [region_id, audio_zone])
				continue
			if layer.stream == null:
				_fail("区 %s：音频分区 %s 的层 %s 没有音源" % [
					region_id, audio_zone, layer.layer_id
				])
			if layer.zone_id != audio_zone:
				_fail("区 %s：音频分区 %s 的层 %s 的 zone_id 是 %s（不是这个分区）" % [
					region_id, audio_zone, layer.layer_id, layer.zone_id
				])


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
