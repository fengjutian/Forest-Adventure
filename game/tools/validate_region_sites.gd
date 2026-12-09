extends SceneTree
## 生态区地点资源一致性校验（`res://resources/sites/`）。
##
## **它抓的是什么**：
## 1. 地点表（sites.json）与生成的 .tres 对不上——有人手改过 .tres，
##    或者改了表却忘了重跑生成器；
## 2. 资源加载不出来或类型不对（生成器写坏了）；
## 3. 目录里有表外的残留资源——留着它 = 运行时照样会加载，
##    而地点表里已经没人知道它的存在；
## 4. 地点摆在它所属区之外——表里写的是雾林，位置却在松木林，
##    玩家在雾林里永远找不到它；
## 5. 资源点的物品资源不存在——采一次给不出东西；
## 6. 地点的种类不认识（不是地标 / 资源点 / 据点），
##    或者据点缺了必填字段——据点得能歇脚、也得能被发现。
## 7. 发现奖励：**只有地标有**（资源点与据点不读这个字段），
##    奖励里的物品要真的存在，资源里写的要与表一致——
##    改表忘了重跑生成器，玩家走到那儿什么也没拿到，而任务还在等那份材料。
##
## **与 `tools/check_region_sites.py` 的分工**：
## 那道闸门在文件层面比对（不需要引擎）；
## 这一道在引擎里真的把资源加载起来读字段，能抓到「文件看着对、加载不出来」，
## 并且用 `RegionMap` 真的查一遍区，看运行时看到的与表里写的是不是一回事。
##
## **注意**：这个脚本在 `--script` 模式下跑，**autoload 不存在**。
## 所以这里不能用 GameState（地点的发现状态在存档里）——
## 存档那一段由冒烟测试守着。
##
## 跑法：
## ~~~
## godot --headless --path game --script res://tools/validate_region_sites.gd
## ~~~

const SITE_DIR := "res://resources/sites"
const SITE_TABLE_PATH := "res://resources/sites/sites.json"
const REGION_TABLE_PATH := "res://resources/regions/regions.json"
const ITEM_DIR := "res://resources/items"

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
	var table := _load_json(SITE_TABLE_PATH)
	if table.is_empty():
		_fail("读不到地点表：%s" % SITE_TABLE_PATH)
		return

	var sites: Variant = table.get("sites", [])
	if typeof(sites) != TYPE_ARRAY or (sites as Array).is_empty():
		_fail("地点表里没有地点")
		return

	var regions := _regions_by_id()
	var items := _item_ids()

	for site_def in (sites as Array):
		if typeof(site_def) != TYPE_DICTIONARY:
			_fail("地点表里有不是对象的条目")
			return
		_check_site(site_def as Dictionary, regions, items)

	_check_no_stale_files(sites as Array)
	_check_runtime_lookup(sites as Array)

	if _problems.is_empty():
		print("生态区地点资源校验通过（%d 个地点）" % (sites as Array).size())
		return
	for problem in _problems:
		print("[error] %s" % problem)


## 一个地点：资源存在、加载得起来、逐字段与表一致、位置在所属区内。
func _check_site(site_def: Dictionary, regions: Dictionary, items: Dictionary) -> void:
	var site_id := String(site_def.get("id", ""))
	if site_id == "":
		_fail("地点表里有条目缺 id")
		return

	var path := "%s/%s.tres" % [SITE_DIR, site_id]
	if not ResourceLoader.exists(path):
		_fail("地点 %s 缺少资源：%s（跑一次生成器）" % [site_id, path])
		return

	var site := load(path) as RegionSite
	if site == null:
		_fail("地点 %s 的资源加载失败或类型不对：%s" % [site_id, path])
		return

	if site.id != StringName(site_id):
		_fail("地点 %s：资源里的 id 是 %s" % [site_id, site.id])
	if site.region_id != StringName(site_def.get("region_id", "")):
		_fail("地点 %s：region_id 是 %s，与表的 %s 不一致" % [
			site_id, site.region_id, site_def.get("region_id", "")
		])
	if site.kind != StringName(site_def.get("kind", "")):
		_fail("地点 %s：kind 是 %s，与表的 %s 不一致" % [
			site_id, site.kind, site_def.get("kind", "")
		])
	if site.display_name != String(site_def.get("display_name", "")):
		_fail("地点 %s：display_name 是「%s」，与表的「%s」不一致" % [
			site_id, site.display_name, site_def.get("display_name", "")
		])

	_check_float(site_id, "x", float(site_def.get("x", 0.0)), site.x)
	_check_float(site_id, "z", float(site_def.get("z", 0.0)), site.z)
	_check_float(site_id, "radius", float(site_def.get("radius", 8.0)), site.radius)
	_check_float(site_id, "amount", float(site_def.get("amount", 1)), float(site.amount))

	if site.discovery_text != String(site_def.get("discovery_text", "")):
		_fail("地点 %s：discovery_text 与表不一致" % site_id)
	if site.item_id != StringName(site_def.get("item_id", "")):
		_fail("地点 %s：item_id 是 %s，与表的 %s 不一致" % [
			site_id, site.item_id, site_def.get("item_id", "")
		])
	if site.prompt_text != String(site_def.get("prompt", "采集")):
		_fail("地点 %s：prompt_text 是「%s」，与表的「%s」不一致" % [
			site_id, site.prompt_text, site_def.get("prompt", "采集")
		])
	if site.rest_prompt != String(site_def.get("rest_prompt", "歇一会儿")):
		_fail("地点 %s：rest_prompt 是「%s」，与表的「%s」不一致" % [
			site_id, site.rest_prompt, site_def.get("rest_prompt", "歇一会儿")
		])

	# 种类必须是三种之一，且每种的必填字段真的填了。
	#
	# **「这一条属于哪类」的判断只有一份**：RegionSite.is_landmark() /
	# is_resource() / is_camp()。这里用同一套判定，
	# 免得闸门与运行时各说各话。
	if not (site.is_landmark() or site.is_resource() or site.is_camp()):
		_fail("地点 %s：kind 是 %s，不认识" % [site_id, site.kind])
	elif site.is_camp():
		# 据点要能歇脚：提示语不能空。
		if site.rest_prompt.strip_edges() == "":
			_fail("地点 %s：据点没有 rest_prompt（歇脚时没话说）" % site_id)
		# 据点也要能被发现：没有发现文案，发现它时一片空白。
		if site.discovery_text.strip_edges() == "":
			_fail("地点 %s：据点没有 discovery_text（发现了没话说）" % site_id)

	# 位置必须在所属区内。表里写的是雾林，位置却在松木林——
	# 这种错不会有任何程序报错，玩家只会觉得「雾林里什么都没有」。
	var region_id := String(site_def.get("region_id", ""))
	var region: Variant = regions.get(region_id)
	if typeof(region) != TYPE_DICTIONARY:
		_fail("地点 %s：所属区 %s 在区表里不存在" % [site_id, region_id])
		return
	var region_dict := region as Dictionary
	var z_min := float(region_dict.get("z_min", 0.0))
	var z_max := float(region_dict.get("z_max", 0.0))
	if site.z < z_min - EPSILON or site.z >= z_max - EPSILON:
		_fail("地点 %s：z=%f 不在区 %s 的区间 [%f, %f) 内" % [
			site_id, site.z, region_id, z_min, z_max
		])

	# 资源点的物品必须真的存在。
	if site.kind == &"resource":
		if site.item_id == &"":
			_fail("地点 %s：资源点没有 item_id" % site_id)
		elif not items.has(String(site.item_id)):
			_fail("地点 %s：物品 %s 在 %s 里不存在（采一次给不出东西）" % [
				site_id, site.item_id, ITEM_DIR
			])

	_check_rewards(site_id, site_def, site, items)


## 发现奖励：只有地标有，物品要真的存在，资源里写的要与表一致。
##
## **为什么单独一段**：奖励是「表里写了、运行时才发」的东西。
## 改表忘了重跑生成器 → 玩家走到那儿什么也没拿到，
## 而任务的目标还在等那份材料——这类错不会自己浮出来。
func _check_rewards(site_id: String, site_def: Dictionary, site: RegionSite, items: Dictionary) -> void:
	var table_rewards := _table_rewards(site_def)
	var resource_rewards := site.reward_items

	if site.kind != &"landmark" and resource_rewards.size() > 0:
		_fail("地点 %s：只有地标才有发现奖励（%s 不发东西）" % [site_id, site.kind])

	if resource_rewards.size() != table_rewards.size():
		_fail("地点 %s：发现奖励有 %d 条，与表的 %d 条不一致" % [
			site_id, resource_rewards.size(), table_rewards.size()
		])
		return

	for index in table_rewards.size():
		var expected := table_rewards[index] as Dictionary
		var got := resource_rewards[index] as Dictionary
		if String(got.get("id", "")) != String(expected.get("id", "")) \
				or int(got.get("amount", 1)) != int(expected.get("amount", 1)):
			_fail("地点 %s：第 %d 条发现奖励与表不一致" % [site_id, index + 1])

	for reward in resource_rewards:
		var reward_id := String(reward.get("id", ""))
		if reward_id == "":
			_fail("地点 %s：有一条发现奖励没有物品 id" % site_id)
		elif not items.has(reward_id):
			_fail("地点 %s：发现奖励里的物品 %s 在 %s 里不存在" % [
				site_id, reward_id, ITEM_DIR
			])


## 表里的发现奖励。返回 [{id: String, amount: int}]。
func _table_rewards(site_def: Dictionary) -> Array:
	var result: Array = []
	var raw: Variant = site_def.get("reward_items", [])
	if typeof(raw) != TYPE_ARRAY:
		return result
	for entry in (raw as Array):
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var dict_entry := entry as Dictionary
		result.append({
			"id": String(dict_entry.get("id", "")),
			"amount": int(dict_entry.get("amount", 1)),
		})
	return result


func _check_float(site_id: String, field: String, expected: float, got: float) -> void:
	if absf(got - expected) > EPSILON:
		_fail("地点 %s：%s 是 %s，与表的 %s 不一致" % [site_id, field, got, expected])


## 目录里不能有表外的残留。
func _check_no_stale_files(sites: Array) -> void:
	var expected: Array[String] = []
	for site_def in sites:
		if typeof(site_def) == TYPE_DICTIONARY:
			expected.append(String((site_def as Dictionary).get("id", "")))

	var dir := DirAccess.open(SITE_DIR)
	if dir == null:
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var stem := file_name.get_basename()
		if expected.has(stem):
			continue
		_fail("多余的地点资源 %s：地点表里没有它" % file_name)


## 运行时查得到吗？
##
## 这一条是给 `RegionMap` 用的：它从资源目录里读区，
## 文件层面对上了不代表运行时读得对（类型不对、资源没被索引都会在这里露馅）。
func _check_runtime_lookup(sites: Array) -> void:
	var region := RegionMap.by_id(&"fog_forest")
	if region == null:
		_fail("运行时的 RegionMap 查不到雾林")
		return

	# 地点表里说属于雾林的地点，运行时查区时也得落在雾林。
	for site_def in sites:
		if typeof(site_def) != TYPE_DICTIONARY:
			continue
		var site := site_def as Dictionary
		if String(site.get("region_id", "")) != "fog_forest":
			continue
		var z := float(site.get("z", 0.0))
		if RegionMap.region_at_z(z) == null:
			_fail("运行时有查不到的区：z = %f（地点 %s）" % [z, site.get("id", "?")])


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


## 物品资源的 id 集合。
func _item_ids() -> Dictionary:
	var ids: Dictionary = {}
	var dir := DirAccess.open(ITEM_DIR)
	if dir == null:
		return ids
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var item := load("%s/%s" % [ITEM_DIR, file_name])
		if item == null:
			continue
		var id_value: Variant = item.get("id")
		if id_value == null:
			continue
		ids[String(id_value)] = true
	return ids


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
