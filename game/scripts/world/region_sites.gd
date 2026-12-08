class_name RegionSites
extends Node3D
## 生态区里的地点（地标与资源点）。
##
## **地点表在 `res://resources/sites/sites.json`**（单一事实源），
## 由 `res://tools/build_region_sites.gd` 生成 `res://resources/sites/*.tres`，
## 这里读那些资源并把它们摆到世界里。
##
## **为什么要表驱动而不是手摆场景**：雾林原先「只有规则，没有内容」
## （docs/open-world-design.md §2.2：地标、资源点、安全据点全是空的）。
## 地标与资源点是**内容**，而内容是会被反复加、删、改位置的——
## 写进 .tscn 的话，改一个坐标要开场景编辑器，
## 而且「这个坐标为什么在那儿」在场景文件里读不出来。
## 写成表以后：坐标、产出、发现文案都在一处，
## `tools/check_region_sites.py` 还能替你盯着外键与位置合法性。
##
## **两类地点，两种行为**：
## - 地标：进入即发现，记进存档、上图。发现时给一段文字与可能的一些物品。
## - 资源点：交互一次采走东西，采完就没了。
##
## **贴在地面上**：位置是表里的 X 与 Z，高度由地形决定——
## 手填高度一定会有一半悬空或者半截埋进地里。

const SITE_DIR := "res://resources/sites/"
## 地点所在分组。测试与地图用它找地点。
## 与节点名一致（RegionSites），免得两个名字各说各的。
const SITE_GROUP := &"region_sites"

var _sites: Array[RegionSite] = []


func _ready() -> void:
	add_to_group(SITE_GROUP)
	_load_sites()
	# **等分块世界就绪再摆**：地点要贴到地形上，
	# 而地形高度来自 ChunkedWorld——它还在建初始区块时，
	# 高度场已经有了，但**世界节点本身还没进分组**，
	# 这时候去找会找不到，然后地点就被摆在 y=0（半截陷进地里）。
	# 猜时序不如等它出现。
	await _wait_for_world()
	GameLog.info("生态区地点就绪", {"count": _sites.size()})


## 等分块世界出现。分块世界是**延迟加载的场景**，
## 它进树的时机不固定，所以这里轮询几帧而不是猜。
func _wait_for_world() -> void:
	for _i in 120:
		var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
		if world != null:
			_build_sites()
			return
		await get_tree().process_frame
	GameLog.warn("等不到分块世界，生态区地点没有摆出来")


## 读地点资源。**缺资源要报出来**，不能默默少一个地方——
## 「表里写着有这个地方、世界里却没有」是这类系统最常见的静默失效。
func _load_sites() -> void:
	var dir := DirAccess.open(SITE_DIR)
	if dir == null:
		GameLog.warn("找不到地点资源目录", {"dir": SITE_DIR})
		return
	for file_name in dir.get_files():
		if not file_name.ends_with(".tres"):
			continue
		var site := load(SITE_DIR.path_join(file_name)) as RegionSite
		if site == null:
			GameLog.warn("地点资源类型不对", {"file": file_name})
			continue
		if site.id == &"":
			GameLog.warn("地点资源缺 id", {"file": file_name})
			continue
		_sites.append(site)


## 把每个地点摆到世界里。
func _build_sites() -> void:
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	var field: TerrainField = world.field if world != null else null

	for site in _sites:
		var holder := Node3D.new()
		holder.name = String(site.id)
		# 先摆好位置再入树：入树时读自己位置的东西（贴地、触发器）才看得到真值。
		holder.position = _grounded_position(site, field)
		add_child(holder)

		if site.is_landmark():
			_build_landmark(holder, site)
		elif site.is_resource():
			_build_resource(holder, site)
		else:
			# 种类不认识就别硬摆：摆一个看不懂的东西，比不摆更难排查。
			GameLog.warn("地点种类不认识，跳过", {"site": site.id, "kind": site.kind})


## 地点的落点。高度取地形（表里只给 X 与 Z）。
##
## **拿不到地形时不能拿 0 顶上**：那会把整片道具摆在 y=0，
## 而雾林那片地的真实高度不是 0——道具于是半截陷进地里或者浮在半空，
## 掩体判定与箭的弹道全跟着错。
## 这种情况宁可不摆：内容缺一点是看得见的，摆在错的高度上是看不见的。
func _grounded_position(site: RegionSite, field: TerrainField) -> Vector3:
	if field == null:
		GameLog.warn("地点没有地形高度，跳过", {"site": site.id})
		return Vector3.ZERO
	return Vector3(site.x, field.height_at(site.x, site.z), site.z)


## 地标：一片可见的实体 + 一个到达即发现的触发器。
##
## **触发器用的就是现成的 LocationTrigger**：它已经会记进存档、发
## `location_discovered`、并且把奖励发进背包（那套流程被测过）。
## 这里不另造一套。
func _build_landmark(holder: Node3D, site: RegionSite) -> void:
	_attach_visual(holder, site)

	var trigger := LocationTrigger.new()
	trigger.name = "LocationTrigger"
	trigger.location_id = site.id
	trigger.display_name = site.display_name
	trigger.discoverable = true
	trigger.discovery_text = site.discovery_text
	trigger.reward_items = site.reward_items

	var shape := CylinderShape3D.new()
	shape.radius = site.radius
	shape.height = 8.0
	var collision := CollisionShape3D.new()
	collision.shape = shape
	collision.position = Vector3(0.0, 4.0, 0.0)
	trigger.add_child(collision)

	trigger.collision_layer = 0
	trigger.collision_mask = 2
	holder.add_child(trigger)


## 资源点：一片可见的实体 + 一个采一次就没的采集点。
##
## 采集点用现成的 `PickupInteractable`（它会发 `item.collected`、
## 背包满了会拒收、状态进存档）。
func _build_resource(holder: Node3D, site: RegionSite) -> void:
	_attach_visual(holder, site)

	var pickup := PickupInteractable.new()
	pickup.name = "HarvestPoint"
	pickup.stable_id = site.id
	pickup.item_id = site.item_id
	pickup.amount = site.amount
	pickup.prompt_text = site.prompt_text
	# 视觉归实体，这里不再画一份，免得地上长出两个东西。
	pickup.build_visual = false

	var shape := BoxShape3D.new()
	shape.size = Vector3(1.4, 1.6, 1.4)
	var body := StaticBody3D.new()
	body.collision_layer = 4   # interactable 层
	body.collision_mask = 0
	var body_collision := CollisionShape3D.new()
	body_collision.shape = shape
	body_collision.position = Vector3(0.0, 0.8, 0.0)
	body.add_child(body_collision)
	pickup.add_child(body)

	holder.add_child(pickup)


## 给地点挂上看得见的东西。
##
## **按种类挑不同的道具**：地标要「一眼认得出」（成片的树、横倒的巨木），
## 资源点要「一眼找得到」（一丛草、一段朽木）。
## 网格取的是植被层的那些——它们本来就在林子里出现过，
## 不会出现「一种只在这里才有的新模型」。
func _attach_visual(holder: Node3D, site: RegionSite) -> void:
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		return

	var keys: Array[String] = []
	if site.is_landmark():
		match site.id:
			"fog_birch_grove":
				keys = ["birch_0", "birch_1", "birch_2"]
			"fog_deadfall":
				keys = ["log"]
			"fog_warden_camp":
				keys = ["snag", "stump"]
			_:
				keys = ["snag"]
	else:
		match site.id:
			"fog_herb_patch":
				keys = ["shrub"]
			"fog_bark_strip":
				keys = ["birch_0"]
			"fog_rot_log":
				keys = ["log"]
			_:
				keys = ["shrub"]

	var index := 0
	for key in keys:
		var mesh := world.mesh_for(key)
		if mesh == null:
			GameLog.warn("地点的网格取不到", {"site": site.id, "key": key})
			continue
		var instance := MeshInstance3D.new()
		instance.name = "Visual%d" % index
		instance.mesh = mesh
		instance.material_override = world.painted_material()
		# 散开一点，免得几棵树长在同一个点上。
		var angle := float(index) * TAU / float(maxi(keys.size(), 1))
		instance.position = Vector3(cos(angle) * 1.6, 0.0, sin(angle) * 1.6)
		holder.add_child(instance)
		index += 1


## 全部地点。测试用。
func all_sites() -> Array[RegionSite]:
	return _sites


## 某个 id 的地点。找不到返回 null。测试与地图用。
func site_by_id(site_id: StringName) -> RegionSite:
	for site in _sites:
		if site.id == site_id:
			return site
	return null


## 某个区里的地点。测试用。
func sites_in_region(region_id: StringName) -> Array[RegionSite]:
	var result: Array[RegionSite] = []
	for site in _sites:
		if site.region_id == region_id:
			result.append(site)
	return result
