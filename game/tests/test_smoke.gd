extends Node
## 无头冒烟测试（docs/development-plan.md M0 / M1）。
##
## 运行：godot --headless --path game res://tests/test_smoke.tscn
##
## 覆盖：autoload 注册、输入映射、任务推进、背包、存档写读与迁移。

const REQUIRED_ACTIONS := [
	"move_forward", "move_back", "move_left", "move_right",
	"sprint", "crouch", "jump", "interact", "flashlight",
	"inventory", "map", "compass", "pause", "quick_save", "quick_load",
	"aim", "fire", "toggle_help", "craft",
]

const REQUIRED_SAVE_KEYS := [
	"save_version", "current_scene", "player_transform", "player_state",
	"inventory", "quest_states", "world_flags", "changed_objects", "time_and_weather",
]

var _checks: int = 0
var _failures: Array[String] = []
var _main: Node
var _player: Player
var _inventory: Inventory
var _quest_manager: QuestManager

func _ready() -> void:
	# 看门狗靠这个标记判断「主脚本跑起来了」。
	# **必须打在第一行**：脚本编译失败时 `_ready()` 根本不会执行，
	# 看门狗等不到标记就会报错退出——把「挂死」变成「失败」。
	set_meta("smoke_started", Time.get_ticks_msec())

	await get_tree().process_frame

	_clear_test_saves()

	_main = get_node_or_null("Main")
	if _main == null:
		_fail("主场景未实例化")
		_finish()
		return

	_player = _main.get("player")
	_inventory = _main.get("inventory")
	_quest_manager = _main.get("quest_manager")

	_test_autoloads()
	_test_input_map()
	_test_default_view()
	_test_mouse_capture()
	_test_controls_hint_auto_show()
	await _test_player_grounding()
	await _test_chunked_world()
	await _test_chunk_scatter_ranges()
	await _test_collision_queue_invariant()
	await _test_first_person_motion()
	await _test_view_model_world_isolation()
	_test_third_person_camera()
	_test_character_materials()
	_test_visual_layers()
	await _test_skeletal_animations()
	await _test_stride_calibration()
	await _test_foot_planting()
	await _test_ground_snap()
	await _test_bow_raise()
	await _test_step_up()
	_test_crosshair_centered()
	_test_hud_key_hints()
	_test_quest_definition()
	_test_quest_chain()
	_test_inventory()
	_test_item_use()
	_test_crafting()
	await _test_enemy_perception()
	await _test_arrow_follows_enemy()
	await _test_combat()
	await _test_arrows()
	await _test_bow_fatigue()
	await _test_arrow_surfaces()
	await _test_sfx()
	await _test_footsteps()
	_test_seed_consistency()
	_test_generated_assets()
	_test_asset_validator()
	_test_save_keys()
	_test_save_load_round_trip()
	_test_migration()
	_test_backup()
	_test_world_seed_scoping()
	await _test_m2_content()
	await _test_audio()
	_test_navigation_panels()
	await _test_quality_tiers()
	await _test_impact_particles()
	_test_pause_and_settings()
	_test_ranger_station()
	await _test_world_regions()
	await _test_fog_never_out_trigger()
	await _test_fog_forest_soundscape()
	await _test_fog_forest_sites()
	await _test_fog_forest_camp()
	await _test_fog_lanterns()
	await _test_overhunting()
	await _test_fog_lamp_niche()
	await _test_fog_never_out_chain()
	await _test_wolf_den()
	await _test_west_gully()
	await _test_exploration_tools()
	_test_clue_documents()
	_test_death_loop()
	await _test_side_quests()
	await _test_fog_forest_quests()
	# **必须 await**：这个用例里有 await（等雾的渐变），
	# 不等的话它会在 teardown 之后才恢复——那时节点已经被释放，
	# 断言会变成「对已释放对象调用方法」的脚本报错，而不是一条检查。
	await _test_world_event_table()
	# **必须 await**：这条用例里有 await（存档/读档要等帧），
	# 不等的话它会在 teardown 之后才恢复——那时节点已经被释放，
	# 报错是「对已释放对象调用方法」而不是一条检查。
	await _test_enemy_persistence()

	_finish()


# ------------------------------------------------------------------ 检查项

## 清掉冒烟测试自己会用的存档槽。
##
## **冒烟测试必须从干净状态起跑**，否则上一轮留下的存档会被读进来：
## 存档里有玩家的位置、血量、任务进度与已拾取状态，
## 于是同一份代码两次运行的结果可能不同——
## 实测过一次：主仓的冒烟测试因为读到了另一个工作树留下的存档，
## 两条战斗断言变红，看起来像「代码回退了」，其实是状态污染。
##
## 只清测试会用到的槽（0/1/2），玩家自己的其它存档不动。
func _clear_test_saves() -> void:
	for slot in [0, 1, 2]:
		for suffix in [".json", ".json.bak", ".json.tmp"]:
			var path := "user://saves/slot_%d%s" % [slot, suffix]
			if FileAccess.file_exists(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## 启动视角：默认第三人称（玩家看得见角色）。
##
## 这条必须在任何测试改动视角之前跑：view_mode 的初始值就等于默认值，
## 一旦「变了才切」的逻辑漏掉首次应用，启动时相机仍停在第一人称，
## 而后续用例各自显式切过视角，根本发现不了。
func _test_default_view() -> void:
	_assert(SettingsManager.third_person, "默认设置：第三人称视角")
	_assert(_player.is_third_person(), "启动即第三人称")
	var third := _player.get_node_or_null("CameraPivot/SpringArm3D/Camera3D") as Camera3D
	_assert(third != null and third.current, "启动时渲染第三人称相机")


func _test_autoloads() -> void:
	_assert(get_node_or_null("/root/EventBus") != null, "EventBus 已注册")
	_assert(get_node_or_null("/root/GameState") != null, "GameState 已注册")
	_assert(get_node_or_null("/root/SettingsManager") != null, "SettingsManager 已注册")
	_assert(get_node_or_null("/root/SaveManager") != null, "SaveManager 已注册")


func _test_input_map() -> void:
	for action in REQUIRED_ACTIONS:
		_assert(InputMap.has_action(action), "输入动作存在：%s" % action)
		if InputMap.has_action(action):
			_assert(InputMap.action_get_events(action).size() > 0, "输入动作已绑定事件：%s" % action)


## 鼠标不应该在启动时被夺走；Esc 必须能归还鼠标。
func _test_mouse_capture() -> void:
	_assert(not _player.is_mouse_captured(), "启动时鼠标未被捕获")

	_player.capture_mouse()
	_assert(_player.is_mouse_captured(), "调用 capture_mouse 后鼠标已捕获")

	_player.handle_escape()
	_assert(not _player.is_mouse_captured(), "Esc 后鼠标已释放")

	_player.capture_mouse()
	_player.release_mouse()
	_assert(not _player.is_mouse_captured(), "调用 release_mouse 后鼠标已释放")


## 玩家必须站在程序化地形上。
## 这条断言是「地形碰撞面绕向写反 → 角色直接穿地下落」的回归防护。
func _test_player_grounding() -> void:
	for i in 30:
		await get_tree().physics_frame

	_assert(_player.is_on_floor(), "玩家站在地面上（is_on_floor）")
	_assert(_player.state_machine.current_state == PlayerStateMachine.State.GROUNDED,
		"玩家状态为 Grounded（实际 %s）" % _player.state_machine.state_name(_player.state_machine.current_state))
	_assert(is_equal_approx(_player.health, _player.tuning.max_health),
		"出生没有跌落伤害（当前生命 %f）" % _player.health)

	var terrain := get_tree().get_first_node_in_group(&"terrain") as Node3D
	_assert(terrain != null, "地形已注册到 terrain 分组")
	if terrain != null:
		var ground := float(terrain.call("height_at", _player.global_position.x, _player.global_position.z))
		_assert(absf(_player.global_position.y - ground) < 1.0,
			"玩家高度贴近地面（y=%.2f 地面=%.2f）" % [_player.global_position.y, ground])

	# 掉出世界的兜底：把玩家塞到地底 50 m，0.5 s 内的兜底采样必须把人拉回来。
	# 这条兜的就是「传送/重生到还没建好碰撞的区块」——不兜住就一路掉到负无穷。
	if terrain != null:
		var spot := _player.global_position
		var ground_here := float(terrain.call("height_at", spot.x, spot.z))
		_player.global_position = Vector3(spot.x, ground_here - 50.0, spot.z)
		_player.velocity = Vector3.ZERO
		for i in 70:
			await get_tree().physics_frame
		_assert(_player.global_position.y > ground_here - 2.0,
			"掉出世界会被拉回地面（y=%.2f 地面=%.2f）" % [_player.global_position.y, ground_here])
		_player.global_position = Vector3(spot.x, ground_here + 0.05, spot.z)
		_player.velocity = Vector3.ZERO
		for i in 5:
			await get_tree().physics_frame


## 箭命中敌人后挂在敌人身上跟着走，敌人倒下后脱开留在原地。
##
## 这条兜的是「浮空的箭」：只钉世界坐标的话，狼一跑开，
## 箭就悬在它刚才站的地方，命中那一瞬间看不出来，半秒后非常明显。
func _test_arrow_follows_enemy() -> void:
	var scene := load("res://scenes/enemies/wolf.tscn") as PackedScene
	if scene == null:
		_assert(false, "林狼场景可加载")
		return

	# 用一只临时生成的狼，不动场上那只（后面的战斗测试还要用它）
	var wolf := scene.instantiate() as EnemyBase
	wolf.stable_id = &"wolf_arrow_probe"
	wolf.drops = []
	add_child(wolf)
	var terrain := get_tree().get_first_node_in_group(&"terrain") as Node3D
	var spawn := _player.global_position + Vector3(4.0, 0.0, 0.0)
	if terrain != null and terrain.has_method("height_at"):
		spawn.y = float(terrain.call("height_at", spawn.x, spawn.z)) + 0.05
	wolf.global_position = spawn
	wolf.set_physics_process(false)
	await get_tree().physics_frame

	var arrow := ArrowProjectile.new()
	add_child(arrow)
	var point := wolf.global_position + Vector3(0.0, 0.6, 0.0)
	arrow.global_position = point
	arrow.call("_stick", point, Vector3.UP)
	arrow.call("_follow", wolf)
	_assert(arrow.get_parent() == wolf, "命中敌人后箭挂在敌人节点下")

	var before := arrow.global_position
	wolf.global_position += Vector3(3.0, 0.0, 0.0)
	await get_tree().physics_frame
	_assert(arrow.global_position.distance_to(before) > 2.0,
		"敌人移动时箭跟着走（位移 %.2f m）" % arrow.global_position.distance_to(before))

	wolf.apply_damage(99999.0)
	await get_tree().process_frame
	_assert(arrow.get_parent() != wolf, "敌人倒下后箭脱开")
	_assert(is_instance_valid(arrow) and arrow.is_inside_tree(), "脱开的箭留在世界里")

	var dropped_at := arrow.global_position
	await get_tree().physics_frame
	_assert(arrow.global_position.distance_to(dropped_at) < 0.5, "脱开后箭停在敌人倒下的地方")

	arrow.queue_free()
	wolf.queue_free()
	await get_tree().process_frame


## 分块世界：1 km 范围、跨块无缝、流式加载、可重复生成（docs/open-world-design.md §1）。
func _test_chunked_world() -> void:
	var world := _find_world()
	_assert(world != null, "分块世界已加载")
	if world == null:
		return

	_assert(is_equal_approx(world.world_size, 1024.0), "世界边长 1 km（实际 %.0f）" % world.world_size)
	_assert(is_equal_approx(world.chunk_size, 64.0), "区块边长 64 m（实际 %.0f）" % world.chunk_size)
	_assert(world.loaded_chunk_count() > 0, "启动即加载了出生点附近的区块")
	var chunk_bound := (2 * world.terrain_radius_chunks + 1) * (2 * world.terrain_radius_chunks + 1)
	_assert(world.loaded_chunk_count() <= chunk_bound,
		"同时存在的区块数有上界（%d / %d）" % [world.loaded_chunk_count(), chunk_bound])

	_assert(absf(world.height_at(0.0, 0.0)) < 0.05,
		"营地中心被压平（高度 %.3f）" % world.height_at(0.0, 0.0))
	_assert(world.height_at(11.0, 40.0) < -1.0,
		"溪谷贯穿营地之外（河床 %.2f）" % world.height_at(11.0, 40.0))

	# 跨块连续：边界两侧的场值必须几乎相等
	var max_jump := 0.0
	for z in [-200.0, -64.0, 0.0, 16.0, 64.0, 200.0]:
		max_jump = maxf(max_jump, absf(world.height_at(-0.01, z) - world.height_at(0.01, z)))
	_assert(max_jump < 0.1, "高度场跨区块边界连续（最大跳变 %.3f m）" % max_jump)

	# 网格接缝：相邻两块在共享边界上的顶点高度必须完全一致
	var camp_coord := world.world_to_chunk(Vector3(0.0, 0.0, 8.0))
	_assert(camp_coord == Vector2i(8, 8), "营地所在区块为 (8,8)（实际 %s）" % camp_coord)
	var camp := world.get_chunk(camp_coord)
	var west := world.get_chunk(Vector2i(7, 8))
	_assert(camp != null and west != null, "营地与西侧相邻区块都已加载")
	if camp == null or west == null:
		return

	var camp_edge := _mesh_height(camp, 0.0, 16.0)
	var west_edge := _mesh_height(west, world.chunk_size, 16.0)
	_assert(absf(camp_edge - world.height_at(0.0, 16.0)) < 0.01,
		"区块网格顶点取自同一高度场（%.3f）" % camp_edge)
	_assert(is_equal_approx(camp_edge, west_edge),
		"相邻区块共享边界高度一致（%.3f / %.3f）" % [camp_edge, west_edge])

	# 确定性：同一块重建后植被逐实例一致
	var signature := camp.signature()
	_assert(not signature.is_empty(), "营地区块有植被")
	world.rebuild_chunk(camp_coord)
	var rebuilt := world.get_chunk(camp_coord)
	_assert(rebuilt != null, "区块可以立即重建")
	if rebuilt != null:
		_assert(signature == rebuilt.signature(), "同一区块重建后植被逐实例一致")

	# 流式加载：走远后远端区块卸载、脚下加载。
	# 先把敌人冻住，免得它们追着瞬移的玩家跑出营地，影响后续感知测试。
	var enemies := get_tree().get_nodes_in_group(&"enemy")
	for enemy in enemies:
		(enemy as Node).set_physics_process(false)

	var remote_coord := Vector2i(1, 1)
	# 流式加载是逐帧铺开的：等远端区块被队列轮到
	for i in 300:
		if world.is_chunk_loaded(remote_coord):
			break
		await get_tree().process_frame
	_assert(world.is_chunk_loaded(remote_coord), "远端区块在出生点的流式半径内已加载")

	var saved_position := _player.global_position
	_player.set_physics_process(false)
	_player.global_position = Vector3(460.0, world.height_at(460.0, 460.0) + 2.0, 460.0)
	for i in 240:
		await get_tree().process_frame

	var far_coord := world.world_to_chunk(_player.global_position)
	_assert(world.is_chunk_loaded(far_coord), "远处脚下的区块已流式加载")
	_assert(not world.is_chunk_loaded(remote_coord), "远离后远端区块已卸载")
	_assert(world.loaded_chunk_count() <= chunk_bound, "流式加载后区块数仍有界")

	# 回到营地。
	#
	# 这里不能「瞬移回去就立刻开物理」：远行时营地所在的区块已经被卸载，
	# 碰撞还没重建，玩家会在虚空里一路加速下落（实测 ——53 m/s），
	# 之后所有依赖「站在地上」的断言都会连带失败（走路镜头起伏、感知距离……）。
	# 先把区块等回来、把玩家贴回地面，再开物理。
	_player.global_position = saved_position
	for i in 600:
		if world.is_chunk_loaded(camp_coord):
			break
		await get_tree().process_frame
	_assert(world.is_chunk_loaded(camp_coord), "回到营地后区块重新加载")

	# 区块标记为已加载不等于碰撞已经进物理空间，多给几帧再落地
	for i in 8:
		await get_tree().process_frame
	_player.global_position = Vector3(
		saved_position.x,
		world.height_at(saved_position.x, saved_position.z) + 0.05,
		saved_position.z)
	_player.velocity = Vector3.ZERO
	_player.set_physics_process(true)
	for i in 120:
		if _player.is_on_floor():
			break
		await get_tree().physics_frame
	_assert(_player.is_on_floor(), "回到营地后玩家重新站到地面")

	for enemy in enemies:
		(enemy as Node).set_physics_process(true)


## 植被候选格的归属：相邻区块的格区间不得相交，且每个区间里的格心都落在本块内。
##
## 回归用例（world_chunk.gd 的 cell_range）：旧写法是闭区间 `range(floor(org/C),
## floor((org+size)/C) + 1)`。4.2 m 的格与 64 m 的区块除不尽，`(org+size)/C`
## 不是整数，末尾那一格的中心其实已经在相邻区块里，两边各生成一次 ——
## 接缝附近就成对多出树和草。这条断言不依赖渲染，帧率再低也拦得住。
func _test_chunk_scatter_ranges() -> void:
	var org := -512.0
	var size := 64.0
	for cell: float in [WorldChunk.TREE_CELL, WorldChunk.GRASS_CELL]:
		var previous_max := -2147483647
		var outside := 0
		var covered := 0
		var expected := 0
		for step in 32:
			var origin := org + step * size
			var span := WorldChunk.cell_range(origin, size, cell)
			_assert(span.x <= span.y,
				"格区间非空（%.1f m 格，起点 %.1f）" % [cell, origin])
			_assert(span.x > previous_max,
				"相邻区块的格区间不相交（%.1f m 格，起点 %.1f）" % [cell, origin])
			previous_max = span.y

			for index in range(span.x, span.y + 1):
				var center := (float(index) + 0.5) * cell
				covered += 1
				if center < origin or center >= origin + size:
					outside += 1

			# 独立枚举：格心落在 [origin, origin + size) 的格一共该有几个
			var first := int(floor(origin / cell)) - 2
			var last := int(floor((origin + size) / cell)) + 2
			for index in range(first, last + 1):
				var check_center := (float(index) + 0.5) * cell
				if check_center >= origin and check_center < origin + size:
					expected += 1

		_assert(outside == 0, "区间内的格心都在本块内（%.1f m 格，越界 %d 个）" % [cell, outside])
		_assert(covered == expected,
			"本块内的格一个不漏（%.1f m 格，%d / %d）" % [cell, covered, expected])


## 碰撞队列不变量：`collision_pending` 为真的区块，坐标必须仍在碰撞队列里。
##
## 回归用例（chunked_world.gd 的 _clear_collision_pending）：`_refresh()` 每次都会
## 清空三条队列。若清队列时不复位 pending，被排进队列、还没轮到 `_pump()` 取走的区块
## 就会永久停在 `pending = true`，此后既不会重新入队、也永远不会建碰撞 ——
## 那块地形走进去就是掉出世界。触发条件是「一次刷新排了 ≥2 块 + 刷新比泵快」，
## 帧率越低越容易命中，所以必须有一条不靠帧率的断言。
func _test_collision_queue_invariant() -> void:
	var world := _find_world()
	if world == null:
		_fail("分块世界未加载，无法检查碰撞队列")
		return

	# 连续刷新两次：第一次把多块排进碰撞队列，第二次在 _pump() 取走之前就把它清空。
	world._refresh(world.get_player_chunk())
	world._refresh(world.get_player_chunk())

	var queue: Array = world.get("_collision_queue")
	var queued := {}
	for coord in queue:
		queued[coord] = true

	var orphans := 0
	for coord in world.get_loaded_chunk_coords():
		var chunk: WorldChunk = world.get_chunk(coord)
		if chunk != null and chunk.collision_pending and not queued.has(coord):
			orphans += 1
	_assert(orphans == 0, "没有「pending 却不在碰撞队列」的孤儿区块（%d 块）" % orphans)

	# 反向检查：近圈里该有碰撞却没有的区块，必须都还在队列里等着建。
	# 旧实现里这类区块会带着 pending = true 永远等不到下一次入队，这里就会漏出来。
	#
	# 注意不要在这里调 _pump() 把队列跑空：_pump() 同时会同步构建地形与植被区块，
	# 队列里还排着整个同心环，一次测试能把几十块世界建出来，跑几分钟。
	var anchor := world.get_player_chunk()
	var uncovered := 0
	for coord in world.get_loaded_chunk_coords():
		var chunk: WorldChunk = world.get_chunk(coord)
		if chunk == null:
			continue
		if world._chebyshev(coord, anchor) > world.collision_radius_chunks:
			continue
		if not chunk.has_collision() and not queued.has(coord):
			uncovered += 1
	_assert(uncovered == 0, "缺碰撞的近圈区块都在队列里（漏 %d 块）" % uncovered)


## 找到第一人称视图模型的根节点。
##
## 视图模型现在搬进了子视口自己的 World3D（为了让弓的零件之间能互相投影，
## 同时绝不往游戏世界里投影），所以它不再是主相机的直接子节点，
## "相机/BowViewModel" 这条路径已经取不到它了。
## 优先问弓本身要（旧路径留着兜底）。
func _view_root(bow: Bow, camera: Camera3D) -> Node3D:
	if bow != null:
		var root := bow.get_view_root()
		if root != null:
			return root
	if camera != null:
		return camera.get_node_or_null("BowViewModel") as Node3D
	return null


## 第一人称表现：手、手臂、拉弦与走路起伏必须真的在动，而不是一把浮空的弓。
func _test_first_person_motion() -> void:
	# 这些断言只对第一人称成立：第三人称下视图模型是收起的
	_player.set_view_mode(Player.ViewMode.FIRST_PERSON)
	var bow := _player.get_node_or_null("Bow") as Bow
	_assert(bow != null, "玩家身上挂着弓节点（第一人称表现）")
	if bow == null:
		return

	var camera := _player.camera
	_assert(camera != null, "玩家有第一人称相机")
	if camera == null:
		return
	var view := _view_root(bow, camera)
	_assert(view != null, "第一人称持弓节点存在")
	if view == null:
		return
	var pivot := view.get_node_or_null("BowPivot") as Node3D
	_assert(pivot != null, "弓有单独的抬放枢轴")
	if pivot == null:
		return
	# 手挂在弓身上，和弓共用缩放：缩小后的弓配真人尺寸的手会立刻穿帮
	var left_hand := pivot.get_node_or_null("LeftHand") as Node3D
	var right_hand := pivot.get_node_or_null("RightHand") as Node3D
	var nocked := view.get_node_or_null("NockedArrow") as Node3D
	_assert(left_hand != null and right_hand != null, "有左手和右手（挂在弓身上）")
	_assert(view.get_node_or_null("BowPivot/StringTop") != null
		and view.get_node_or_null("BowPivot/StringBottom") != null, "弓弦是两段可拉开的折线")
	if right_hand == null or nocked == null:
		return

	# 蓄力时右手必须把弦往后拉（而不是一只静态的手）。
	# 用 charge 而不是帧数等待：无头模式帧率不稳定，按帧等会等不够。
	_player.capture_mouse()
	Input.action_press("aim")
	# 必须等举弓动作**做完**再取基准点。
	#
	# 举弓是有明确时长的（bow.gd 的 RAISE_TIME），举起的过程中
	# 弓整个从垂弓位走到瞄准位，那段移动和拉弦无关。
	# 之前基准点是在举起途中取的（举起只用了 3 帧就 lerp 到大半），
	# 断言「弦心后移」其实是拿举起途中的位置在比，语义是错的。
	var raise_guard := 0
	while bow.get_raise() < 0.999 and raise_guard < 600:
		await get_tree().process_frame
		raise_guard += 1
	var rest := right_hand.position
	# 弦心用箭尾量：拉弦方向是「弦心朝射手移动」，
	# 而手现在要先把弦心「捏住」——手本身在扣扳机时会先朝弦心移动，
	# 再跟着弦心一起往后走，所以手的 z 方向不能直接当「弦被拉开」来断言。
	var rest_nock := pivot.global_transform.affine_inverse() * nocked.global_position
	Input.action_press("fire")
	var guard := 0
	while bow.get_charge() < 0.5 and guard < 900:
		await get_tree().process_frame
		guard += 1
	var drawn := right_hand.position
	var drawn_nock := pivot.global_transform.affine_inverse() * nocked.global_position
	Input.action_release("fire")
	Input.action_release("aim")
	_player.release_mouse()
	_assert(drawn.distance_to(rest) > 0.003,
		"蓄力时右手把弦拉开（位移 %.3f）" % drawn.distance_to(rest))
	_assert(drawn_nock.z > rest_nock.z + 0.01,
		"拉弦方向朝向后（弦心后移 %.3f m）" % (drawn_nock.z - rest_nock.z))

	# 蓄到一半松手会真的射出一支箭：等它生成后清掉，别干扰后面的射击断言
	await get_tree().process_frame
	await get_tree().process_frame
	var arrow_parent := _player.get_parent()
	if arrow_parent != null:
		for child in arrow_parent.get_children():
			if child is ArrowProjectile:
				child.queue_free()
	await get_tree().process_frame

	# 走起来镜头要有起伏；站定时回到静止位置
	Input.action_press("move_forward")
	var max_offset := 0.0
	for i in 40:
		await get_tree().process_frame
		max_offset = maxf(max_offset, camera.position.length())
	Input.action_release("move_forward")
	_assert(max_offset > 0.002, "走路时镜头有起伏（峰值 %.3f m）" % max_offset)


## 视图模型必须活在**另一个 World3D** 里。
##
## 这是「弓有真自投影」和「弓绝不往游戏世界投影」能同时成立的前提：
## Godot 4 的灯光**不按 light_cull_mask 过滤阴影投射者**（实测见 bow.gd 的注释），
## 所以只要弓还在主世界里开着 cast_shadow，就会在地上投出弓的影子。
##
## 光靠截图看不出这件事（得把机位摆到特定角度才拍得到），
## 所以在这里直接断言场景图：弓的世界 ≠ 主世界。
func _test_view_model_world_isolation() -> void:
	var bow := _player.get_node_or_null("Bow") as Bow
	_assert(bow != null, "玩家身上挂着弓节点（世界隔离检查）")
	if bow == null:
		return
	var camera := _player.camera
	if camera == null:
		return
	var view := _view_root(bow, camera)
	_assert(view != null, "视图模型根节点存在（世界隔离检查）")
	if view == null:
		return

	# 弓必须渲染在独立的子视口里
	var view_viewport := view.get_viewport()
	_assert(view_viewport is SubViewport
		and view_viewport != camera.get_viewport(),
		"视图模型渲染在独立的子视口里")

	# 世界必须是两个不同的 World3D
	var main_world := camera.get_world_3d()
	var view_world := view.get_world_3d()
	_assert(main_world != null and view_world != null and main_world != view_world,
		"视图模型活在独立的 World3D 里（不与游戏世界共享）")

	# 合成面片必须在主世界里，否则弓的画面根本显示不出来
	var quad := camera.get_node_or_null("BowViewQuad") as MeshInstance3D
	_assert(quad != null, "子视口合成面片挂在主相机下")
	if quad != null:
		_assert(quad.get_world_3d() == main_world,
			"合成面片在主世界里（弓的画面显示在游戏画面上）")

	# 恢复默认第三人称：后面的用例按默认视角跑
	_player.set_view_mode(Player.ViewMode.THIRD_PERSON)


## 准星必须正好落在屏幕中心。
##
## Crosshair 控件以屏幕中心为锚点、上下左右各偏 16 px，
## 但绘制时把「线宽的一半」当成了中心（局部 (3,3)），
## 准星实际落在屏幕中心偏左上 13 px 的地方——
## 箭尖明明压在正中，屏幕上的准星却偏在一边，看着像箭没对准。
func _test_crosshair_centered() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 已实例化")
	if hud == null:
		return
	var crosshair := hud.get_node_or_null("Crosshair") as Crosshair
	_assert(crosshair != null, "HUD 有准星控件")
	if crosshair == null:
		return
	# 锚点全在中心 + 偏移左右上下对称 = 控件的矩形中心正好在屏幕中心
	var anchored := is_equal_approx(crosshair.anchor_left, 0.5) \
		and is_equal_approx(crosshair.anchor_top, 0.5) \
		and is_equal_approx(crosshair.anchor_right, 0.5) \
		and is_equal_approx(crosshair.anchor_bottom, 0.5)
	_assert(anchored, "准星控件锚在屏幕中心")
	_assert(is_equal_approx(crosshair.offset_left, -crosshair.offset_right)
		and is_equal_approx(crosshair.offset_top, -crosshair.offset_bottom),
		"准星控件的偏移左右、上下对称")
	# 画在控件的正中心，而不是左上角 + 线宽的一半
	_assert(crosshair.get_crosshair_center().distance_to(crosshair.size * 0.5) < 0.01,
		"准星画在控件的正中心")


## 进游戏先自动显示按键提示。
##
## 这条必须在整套测试**开头**断言：面板会自动收起
## （HUD 的 CONTROLS_HINT_SECONDS = 9 秒），等跑完全部测试再回头看，
## 面板早就没了——断言放在后面就成了一条随机器快慢漂移的假失败。
func _test_controls_hint_auto_show() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	if hud == null:
		_fail("HUD 未实例化")
		return
	var hint := hud.get_node_or_null("ControlsHint")
	if hint == null:
		_fail("HUD 没有按键提示层")
		return
	var panel := hint.get_node_or_null("ControlsPanel") as Control
	_assert(panel != null and panel.visible, "进游戏先自动显示按键提示")


## HUD 按键提示：面板、H 开关、交互提示带按键。
func _test_hud_key_hints() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 已实例化")
	if hud == null:
		return
	var hint := hud.get_node_or_null("ControlsHint")
	_assert(hint != null, "HUD 有按键提示层")
	if hint == null:
		return
	var panel := hint.get_node_or_null("ControlsPanel") as Control
	_assert(panel != null, "按键提示面板已创建")
	if panel == null:
		return

	# 面板会自动收起（HUD 的 CONTROLS_HINT_SECONDS = 9 秒），整套测试跑到这里时
	# 面板开还是关取决于机器有多快——直接断言就是个随运行时长漂移的假失败。
	# 先手动打开到一个确定的状态，再测开关。
	if not panel.visible:
		hud.toggle_controls_hint()
	_assert(panel.visible, "按键提示面板可以打开")

	var toggle := hint.get_node_or_null("ToggleHint") as Control
	hud.toggle_controls_hint()
	_assert(not panel.visible, "H 可以收起按键提示")
	_assert(toggle != null and toggle.visible, "收起后角落保留 H 角标")
	hud.toggle_controls_hint()
	_assert(panel.visible, "再按 H 能重新打开按键提示")

	# 交互提示要带当前按键：拾取时显示「[E] 拾取」
	var crate := _find_interactable(&"supply_crate")
	_assert(crate != null, "找到可交互的物资箱（按键提示测试）")
	if crate == null:
		return
	EventBus.interaction_target_changed.emit(crate)
	var prompt := (hud.get_node("InteractionPrompt") as Label).text
	_assert(prompt.begins_with("[") and prompt.contains("]"), "交互提示带按键前缀（%s）" % prompt)
	EventBus.interaction_target_changed.emit(null)


func _test_quest_definition() -> void:
	var definition := _quest_manager.get_definition(&"camp_comm_radio")
	_assert(definition != null, "任务定义已注册")
	if definition == null:
		return
	_assert(definition.stages.size() == 3, "任务阶段数为 3（实际 %d）" % definition.stages.size())
	_assert(_quest_manager.get_active_quests().has(&"camp_comm_radio"), "任务已自动开始")
	_assert(not _quest_manager.is_quest_completed(&"camp_comm_radio"), "任务初始未处于完成状态")


## 端到端驱动 M1 灰盒链路：拾取保险丝 → 修复无线电 → 返回营火。
func _test_quest_chain() -> void:
	var crate := _find_interactable(&"supply_crate")
	var radio := _find_interactable(&"camp_radio")
	var campfire := _find_interactable(&"campfire")
	_assert(crate != null, "物资箱已找到")
	_assert(radio != null, "无线电已找到")
	_assert(campfire != null, "营火已找到")
	if crate == null or radio == null or campfire == null:
		return

	var state := _quest_manager.get_state(&"camp_comm_radio")
	_assert(state.current_stage == 0, "初始阶段为 0（实际 %d）" % state.current_stage)

	# 第一步：拾取保险丝
	crate.interact(_player)
	_assert(_inventory.has_item(&"fuse"), "保险丝已进入背包")
	_assert(state.current_stage == 1, "拾取后阶段为 1（实际 %d）" % state.current_stage)

	# 第二步：修复无线电（消耗保险丝）
	radio.interact(_player)
	_assert(not _inventory.has_item(&"fuse"), "修复后保险丝已被消耗")
	_assert(state.current_stage == 2, "修复后阶段为 2（实际 %d）" % state.current_stage)

	# 第三步：返回营火
	campfire.interact(_player)
	_assert(_quest_manager.is_quest_completed(&"camp_comm_radio"), "返回营火后任务已完成")
	_assert(state.is_completed, "任务状态已标记完成")


func _test_inventory() -> void:
	_assert(_inventory.count_item(&"fuse") == 0, "修复后背包已无保险丝")

	# 用 anomaly_core 做纯背包操作测试：
	# 箭矢已经无限供应，不再作为背包里的常规物品出现。
	var before := _inventory.count_item(&"anomaly_core")
	_inventory.add_item(&"anomaly_core", 3)
	_assert(_inventory.count_item(&"anomaly_core") == before + 3, "物品数量已增加")
	_assert(_inventory.remove_item(&"anomaly_core", 2), "物品已移除")
	_assert(_inventory.count_item(&"anomaly_core") == before + 1, "移除物品数量正确")
	_assert(not _inventory.remove_item(&"anomaly_core", 999), "数量不足时移除被正确拒绝")


func _test_save_keys() -> void:
	_assert(SaveManager.save_game(0), "存档写入成功")

	var path := "user://saves/slot_0.json"
	_assert(FileAccess.file_exists(path), "存档文件已生成")

	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	_assert(parsed is Dictionary, "存档为合法 JSON")
	if not (parsed is Dictionary):
		return

	var data: Dictionary = parsed
	for key in REQUIRED_SAVE_KEYS:
		_assert(data.has(key), "存档含必需字段：%s" % key)
	_assert(int(data.get("save_version", 0)) == SaveManager.SAVE_VERSION, "存档版本号正确")

	# 分块世界：种子与改动区块必须进存档，否则换机器读档会生成另一张地图
	var chunked: Dictionary = data.get("chunked_world", {})
	_assert(not chunked.is_empty(), "存档含 chunked_world 字段")
	var world := _find_world()
	if world != null:
		_assert(int(chunked.get("seed", 0)) == world.field.world_seed,
			"存档记录世界种子（%d）" % int(chunked.get("seed", 0)))
		_assert(chunked.get("modifications", null) is Dictionary, "存档记录区块改动表")


func _test_save_load_round_trip() -> void:
	# 存档后破坏状态，再读档验证恢复
	_inventory.add_item(&"test_marker", 3)
	GameState.set_flag(&"test_flag", true)
	var world := _find_world()
	var modified_coord := Vector2i(9, 9)
	if world != null:
		world.mark_chunk_modified(modified_coord, {"no_vegetation": true})
	SaveManager.save_game(0)

	_inventory.remove_item(&"test_marker", 3)
	GameState.set_flag(&"test_flag", false)
	_assert(not _inventory.has_item(&"test_marker"), "破坏状态成功：物品已从背包移除")
	_assert(not GameState.get_flag(&"test_flag"), "破坏状态成功：标记已置假")

	_assert(SaveManager.load_game(0), "读档成功")
	_assert(_inventory.has_item(&"test_marker"), "读档后物品已恢复")
	_assert(GameState.get_flag(&"test_flag"), "读档后世界标记已恢复")
	_assert(_quest_manager.is_quest_completed(&"camp_comm_radio"), "读档后任务完成状态已恢复")

	# 对象状态也应恢复：已拾取的物资箱应保持隐藏
	var crate := _find_interactable(&"supply_crate")
	if crate != null:
		_assert(not crate.can_interact(_player), "读档后已拾取的物资箱不可交互")

	# 区块改动应恢复：存档里被清空植被的区块，读档后重建仍是空的
	_assert(GameState.get_chunk_modification(modified_coord).get("no_vegetation", false),
		"读档后区块改动已恢复")
	if world != null:
		var chunk := world.get_chunk(modified_coord)
		_assert(chunk != null and chunk.instance_count() == 0,
			"读档后被改动区块按存档重建（植被实例 %d）" % (chunk.instance_count() if chunk != null else -1))


func _test_migration() -> void:
	# 构造一个 v0 存档（缺少 v1 引入的字段），验证迁移路径
	var legacy := {
		"format": "forest_adventure_save",
		"save_version": 0,
		"player_transform": {"position": [1.0, 2.0, 3.0]},
	}
	var dir := DirAccess.open("user://saves")
	_assert(dir != null, "存档目录可打开")
	if dir == null:
		return
	var file := FileAccess.open("user://saves/slot_2.json", FileAccess.WRITE)
	_assert(file != null, "迁移测试存档已写入")
	if file == null:
		return
	file.store_string(JSON.stringify(legacy))
	file.close()

	_assert(SaveManager.load_game(2), "v0 存档迁移后加载成功")

	var text := FileAccess.get_file_as_string("user://saves/slot_2.json")
	var parsed: Variant = JSON.parse_string(text)
	if parsed is Dictionary:
		_assert(int((parsed as Dictionary).get("save_version", 0)) == SaveManager.SAVE_VERSION,
			"迁移后版本号已提升")


func _test_backup() -> void:
	SaveManager.save_game(0)
	SaveManager.save_game(0)
	_assert(FileAccess.file_exists("user://saves/slot_0.json.bak"), "已生成上一版本备份")
	_assert(not FileAccess.file_exists("user://saves/slot_0.json.tmp"), "临时文件已清理")


## 区块改动的种子归属：换世界不能把旧改动套到新地形上。
##
## 改动表是 "x,z" → {no_vegetation: ...} 这样按坐标存的。同样的键在新种子下
## 指向完全不同的地理特征，沿用旧表等于把 A 世界砍掉的树搬到 B 世界。
func _test_world_seed_scoping() -> void:
	var original_seed := GameState.world_seed
	var key := Vector2i(3, 4)

	GameState.set_world_seed(original_seed + 1)
	GameState.mark_chunk_modified(key, {"no_vegetation": true})
	_assert(GameState.has_chunk_modification(key), "同种子下区块改动被记录")

	# 同一个种子再设一次：不应误删
	GameState.set_world_seed(original_seed + 1)
	_assert(GameState.has_chunk_modification(key), "同种子重设不清空改动")

	GameState.set_world_seed(original_seed + 2)
	_assert(not GameState.has_chunk_modification(key), "换种子后旧世界的区块改动被丢弃")

	GameState.mark_chunk_modified(key, {"no_vegetation": true})
	GameState.clear_chunk_modification(key)
	_assert(not GameState.has_chunk_modification(key), "单个区块改动可单独撤销")

	# 恢复现场：种子变更会顺手清空改动表，这里再清一次保证不污染后续用例
	GameState.set_world_seed(original_seed)
	GameState.clear_chunk_modifications()
	_assert(GameState.world_seed == original_seed, "世界种子已恢复")


## 战斗闭环：装备 → 射箭 → 命中 → 敌人受伤死亡 → 掉落 → 拾取。
func _test_combat() -> void:
	_assert(_inventory.has_item(&"bow"), "出发时带着弓")
	_assert(_inventory.count_item(&"arrow") == 0, "出发时不携带箭矢（无限供应）")

	# 真实发射路径：箭必须按世界坐标落在射手手边。
	# 这里把主场景整体横移 5m：如果箭是按父节点的局部坐标定位的，
	# 它会跟着偏移 5m（父节点在原点时看不出来，所以普通断言抓不到）。
	var main_node := _main as Node3D
	var origin_backup := Vector3.ZERO
	if main_node != null:
		origin_backup = main_node.position
		main_node.position = Vector3(5.0, 0.0, 0.0)
		await get_tree().process_frame

	var bow := _player.get_node_or_null("Bow") as Bow
	_assert(bow != null, "玩家身上挂着弓节点")
	if bow != null:
		var camera := _player.get_node_or_null("Head/Camera3D") as Camera3D
		var fired := bow.spawn_arrow(1.0)
		# 生成后立刻取位置：箭速 42 m/s，等一帧就已经飞出去 0.7 m 了
		var spawned := fired if fired != null else _find_arrow()
		_assert(spawned != null, "弓能生成箭矢实体")
		if spawned != null and camera != null:
			var forward := -camera.global_transform.basis.z
			var to_arrow := spawned.global_position - camera.global_position
			# 出膛点是弦心（约 1.2 m 外），不是屏幕中央；主场景横移 5 m 后
			# 如果这里算出来还是 5 m 左右，说明箭是按父节点局部坐标定位的。
			_assert(to_arrow.length() < 1.8,
				"箭矢出膛点在射手手边（离相机 %.2f m）" % to_arrow.length())
			_assert(to_arrow.dot(forward) > 0.5,
				"箭矢出膛点在射手前方（前方投影 %.2f m）" % to_arrow.dot(forward))
			var nocked := _view_root(bow, camera)
			if nocked != null:
				nocked = nocked.get_node_or_null("NockedArrow") as Node3D
			if nocked != null:
				var nock_gap := spawned.global_position.distance_to(nocked.global_position)
				_assert(nock_gap < 0.3, "箭从弦上射出（距弦心 %.2f m）" % nock_gap)
			_assert(spawned.velocity.length() > 0.0, "箭矢带有飞行速度")

			# 箭矢网格的箭头必须朝 -Z，才能用 look_at 对齐飞行方向
			var mesh := spawned.get_node_or_null("ArrowMesh") as MeshInstance3D
			_assert(mesh != null, "箭矢带网格")
			if mesh != null and mesh.mesh != null:
				var bounds := mesh.mesh.get_aabb()
				_assert(bounds.size.z > bounds.size.x,
					"箭矢网格朝向 -Z（Z 边 %.2f > X 边 %.2f）" % [bounds.size.z, bounds.size.x])
			spawned.queue_free()

	if main_node != null:
		main_node.position = origin_backup
		await get_tree().process_frame

	var wolf := _find_enemy(&"wolf_01")
	_assert(wolf != null, "场景里有林狼")
	if wolf == null:
		return

	# 别的敌人站进弹道会把箭截住，而且它们还在走（只有目标狼被冻住）。
	# 这里把它们挪到 45 m 外并冻住，打完再放回去——这条用例要验的是
	# 「这一箭打不打得到狼」，不是「当时有几只狼站在中间」。
	var parked := _park_other_enemies(wolf)

	# 冻结林狼，保证命中判定可复现
	wolf.set_physics_process(false)
	# **挪完要等一帧物理**：`global_position` 改完，物理服务器上的碰撞体
	# 要等下一个物理帧才跟过来（实测：瞬移后当帧射线打不到狼，下一帧才有）。
	# 上面挪走的别的敌人同理——不等的话，挑弹道时它们还「站在」旧位置上。
	await get_tree().physics_frame
	var health_before := wolf.get_health()

	# 从林狼正面射一支箭。
	#
	# 起点不能随便取：箭是逐帧射线检测，撞上地形就停在半路，
	# 林狼一滴血都不会掉；别的狼站在中间也会截住箭。
	# 所以先用**箭自己的判定**挑一处真的打得通的位置
	# （见 `_clear_shot_route`：必要时会把狼挪到一处四周空旷的地上）。
	var arrow := ArrowProjectile.new()
	add_child(arrow)
	var route: Array = await _clear_shot_route(wolf, arrow)
	_assert(not route.is_empty(),
		"存在一条箭先打到林狼的弹道（狼在 %s）" % str(wolf.global_position.round()))
	var shot_dir: Vector3 = Vector3(0.0, 0.0, -1.0)
	var shot_distance: float = 1.0
	if not route.is_empty():
		shot_dir = route[0]
		shot_distance = route[1]
	var target_point: Vector3 = wolf.global_position + Vector3(0.0, 0.45, 0.0)
	var start_point: Vector3 = target_point + shot_dir * shot_distance
	arrow.global_position = start_point
	arrow.launch((target_point - start_point).normalized(), 1.0)

	for i in 40:
		await get_tree().physics_frame

	_assert(wolf.get_health() < health_before,
		"箭矢命中林狼造成伤害（%.0f → %.0f；起点 %s，方向 %s，距离 %.1f m）" % [
			health_before, wolf.get_health(), str(start_point.round()), str(shot_dir.round()), shot_distance
		])
	_assert(is_equal_approx(wolf.get_health(), health_before - arrow.damage),
		"普通伤害按弓的基础伤害结算")

	# 放回别的敌人：后面的用例（守护者、雾林狼窝）还要用它们自己的敌人。
	_restore_parked_enemies(parked)

	# 弱点判定：命中点高于阈值算弱点，伤害翻倍
	var weak_point: Vector3 = wolf.global_position + Vector3(0.0, wolf.weak_point_height + 0.1, 0.0)
	_assert(wolf.is_weak_point(weak_point), "头部高度判定为弱点")
	_assert(not wolf.is_weak_point(wolf.global_position + Vector3(0.0, 0.2, 0.0)),
		"腿部高度不算弱点")

	# 击杀并检查掉落
	var health_now := wolf.get_health()
	wolf.apply_damage(health_now + 10.0)
	_assert(not wolf.is_alive(), "林狼被击杀")
	await get_tree().process_frame

	var drop := _find_drop(&"ration")
	_assert(drop != null, "林狼死亡掉落口粮")
	if drop != null:
		var food_before := _inventory.count_item(&"ration")
		drop.interact(_player)
		_assert(_inventory.count_item(&"ration") > food_before, "掉落物可以被拾取")
		_assert(not drop.can_interact(_player), "拾取后掉落物不再可交互")


## 箭矢无限供应与永久留痕（docs/archery-and-realism.md §2、§3）。
func _test_arrows() -> void:
	var player := _main.get("player") as Player
	if player == null:
		return
	var bow := player.get_node_or_null("Bow") as Bow
	var world := get_tree().get_first_node_in_group(&"terrain") as ChunkedWorld
	if bow == null or world == null or world.field == null:
		return

	# 1) 射箭不消耗任何东西
	var arrows_before := _inventory.count_item(&"arrow")
	var fired := bow.spawn_arrow(1.0)
	await get_tree().physics_frame
	_assert(_inventory.count_item(&"arrow") == arrows_before,
		"射箭不消耗箭矢（无限供应）")
	if fired != null:
		fired.queue_free()

	# 2) 命中地面后箭留在世界里，不自动消失
	var ground := world.field.height_at(6.0, 6.0)
	var arrow := ArrowProjectile.new()
	add_child(arrow)
	arrow.global_position = Vector3(6.0, ground + 3.0, 6.0)
	arrow.launch(Vector3.DOWN, 0.2)
	for i in 60:
		await get_tree().physics_frame
		if arrow.is_stuck():
			break
	_assert(arrow.is_stuck(), "箭命中地面后钉住")
	_assert(is_instance_valid(arrow) and not arrow.is_queued_for_deletion(),
		"插在地上的箭留在世界里，不会自动消失")

	# 3) 场上箭矢数量上限：超出时最早的那支消失
	var spawned: Array[ArrowProjectile] = []
	for i in ArrowProjectile.MAX_STUCK_ARROWS + 5:
		var extra := ArrowProjectile.new()
		add_child(extra)
		extra.global_position = Vector3(24.0 + float(i) * 0.25, ground + 2.0, 12.0)
		extra._stick(extra.global_position, Vector3.UP)
		spawned.append(extra)
		await get_tree().process_frame
	var stuck_count := ArrowProjectile.count_stuck(get_tree())
	_assert(stuck_count <= ArrowProjectile.MAX_STUCK_ARROWS,
		"场上插着的箭不超过上限 %d（实际 %d）" % [ArrowProjectile.MAX_STUCK_ARROWS, stuck_count])

	for extra in spawned:
		if is_instance_valid(extra):
			extra.queue_free()
	await get_tree().process_frame


## 手臂疲劳（docs/archery-and-realism.md §4 P0-1）。
##
## 这一组断言的不是数值好不好看，而是**机制有没有真的接上**：
## 散布为 0 时偏移必须严格为 0（手稳必中准星中心），
## 疲劳与连射必须真的让箭偏出去，满蓄力死举必须会脱手。
func _test_bow_fatigue() -> void:
	var player := _main.get("player") as Player
	if player == null:
		return
	var bow := player.get_node_or_null("Bow") as Bow
	if bow == null:
		_fail("玩家身上没有弓")
		return
	var camera := player.get_node_or_null("Head/Camera3D") as Camera3D

	# 1) 手稳时散布为 0：箭精确命中准星中心
	bow.set_fatigue(0.0)
	bow.set_recent_shots(0)
	_assert(is_zero_approx(bow.get_spread_degrees()), "手稳时散布为 0")
	_assert(is_equal_approx(bow.get_stability(), 1.0), "手稳时稳定度为 1")
	if camera != null:
		var forward := -camera.global_transform.basis.z
		var exact := bow._apply_spread(forward)
		_assert(exact.distance_to(forward) < 0.0001,
			"散布为 0 时发射方向严格不变（手稳必中准星中心）")

	# 2) 疲劳会让箭真的变飘，而且偏得在声明的范围内
	bow.set_fatigue(1.0)
	_assert(bow.get_spread_degrees() > 0.0, "疲劳时箭会飘")
	_assert(bow.get_stability() < 0.05, "疲劳时稳定度掉到底")
	if camera != null:
		var forward := -camera.global_transform.basis.z
		var spread := bow._apply_spread(forward)
		var deviation := rad_to_deg(forward.angle_to(spread))
		_assert(deviation > 0.1,
			"疲劳时发射方向真的偏了（实际 %.2f 度）" % deviation)
		_assert(deviation <= bow.fatigue_spread_deg + 0.5,
			"偏差不超过声明的疲劳散布上限 %.2f 度（实际 %.2f 度）"
			% [bow.fatigue_spread_deg, deviation])
	bow.set_fatigue(0.0)

	# 3) 连射手抖：刚好到阈值不抖，超过就开始抖
	bow.set_recent_shots(bow.recent_shot_threshold)
	_assert(is_zero_approx(bow.get_spread_degrees()),
		"连射刚好到阈值还不抖")
	bow.set_recent_shots(bow.recent_shot_threshold + 1)
	_assert(bow.get_spread_degrees() > 0.0, "连射超过阈值开始手抖")
	bow.set_recent_shots(0)
	_assert(is_zero_approx(bow.get_spread_degrees()), "停手后散布归零")

	# 4) 满蓄力死举会脱手，脱手过一会儿能重新搭箭
	#
	# 蓄力要花体力，所以先把体力补满并在结束时还原：
	# 否则这条测试会把玩家的体力吃掉，后面几条测试的蓄力速率就不对了。
	var saved_stamina := player.stamina
	player.stamina = player.tuning.max_stamina
	for i in 400:
		bow._charge_up(0.05)
		if bow.get_charge() >= 1.0:
			break
	_assert(bow.get_charge() >= 1.0, "弓能蓄满")
	var dropped := false
	for i in 400:
		bow._charge_up(0.05)
		if bow.is_dropped():
			dropped = true
			break
	_assert(dropped, "满蓄力后继续举弓会脱手")
	_assert(is_zero_approx(bow.get_charge()), "脱手时弦上的蓄力清空")
	await get_tree().create_timer(bow.drop_recovery_seconds + 0.3).timeout
	_assert(not bow.is_dropped(), "脱手过一会儿可以重新搭箭")
	player.stamina = saved_stamina

	# 5) 准星张开与箭的散布用的是同一个稳定度
	var hud := _main.get_node_or_null("UI") as HUD
	var crosshair := hud.get_node_or_null("Crosshair") as Crosshair if hud != null else null
	if crosshair != null:
		_assert(hud.get("_bow") != null, "HUD 拿到了弓")
		# 比较期间先关掉疲劳消退。
		#
		# 消退是逐帧的（0.55/s，一帧约 0.009）：HUD 采样和我这边采样
		# 不在同一帧的话，两个数会差这么一点——
		# 断言的是「准星和箭用的是同一个数」，不是「差不多」，
		# 所以要让这个数在比较期间保持不变。
		var saved_recovery := bow.fatigue_recovery
		bow.fatigue_recovery = 0.0
		bow.set_fatigue(0.4)
		# HUD 每帧把弓的稳定度刷到准星上，等它刷到。
		#
		# `process_frame` 信号在 `_process` 之前发出，只等一帧的话，
		# 读到的还是上一帧刷进去的旧值。
		for i in 8:
			await get_tree().process_frame
			if is_equal_approx(crosshair.get_stability(), bow.get_stability()):
				break
		_assert(is_equal_approx(crosshair.get_stability(), bow.get_stability()),
			"准星张开与箭的散布用的是同一个稳定度（准星=%.4f 弓=%.4f）"
			% [crosshair.get_stability(), bow.get_stability()])
		bow.fatigue_recovery = saved_recovery
		bow.set_fatigue(0.0)
		await get_tree().process_frame


## 箭矢落点反馈（docs/archery-and-realism.md §4 P0-2）。
##
## 同一支箭插在不同东西上应该不一样：
## 木头垂直钉入、泥土斜插、石头弹开掉落、水里沉掉。
##
## 这里用带 `arrow_surface` 元数据的方块来验证：
## 真实场景里地形与道具各自标了自己的材质，
## 但那些位置会被地形起伏和树挡住，测不出姿态差异。
func _test_arrow_surfaces() -> void:
	# 探针放在高空，避开地形、树和营地道具。
	var base := Vector3(0.0, 150.0, 0.0)
	# 方块 -Z 面的外法线。箭从 -Z 方向射过去，打到的就是这一面。
	var face_normal := Vector3(0.0, 0.0, -1.0)
	# 斜着射：飞行方向与表面法线不平行，
	# 这样「垂直钉入」与「沿入射方向斜插」才区分得开。
	var direction := Vector3(0.35, 0.0, 1.0).normalized()

	# 1) 木头：垂直于表面钉入
	var wood := await _probe_surface(ArrowProjectile.SURFACE_WOOD, base)
	_assert(wood.get("seen", false), "命中木头时箭发出了命中事件")
	_assert(wood.get("surface", &"") == ArrowProjectile.SURFACE_WOOD,
		"命中木头时上报的材质是 wood")
	_assert(wood.get("sound", &"") == &"hit_wood", "命中木头时响的是 hit_wood")
	_assert(wood.get("stuck", false), "箭钉在木头上")
	if wood.get("stuck", false):
		var axis: Vector3 = wood.get("axis", Vector3.ZERO)
		_assert(axis.dot(face_normal) > 0.99,
			"木头上的箭垂直于表面钉入（dot=%.3f）" % axis.dot(face_normal))

	# 2) 泥土（没标材质时按泥土算）：沿入射方向斜插
	var soil := await _probe_surface(&"", base + Vector3(30.0, 0.0, 0.0))
	_assert(soil.get("seen", false), "命中地面时箭发出了命中事件")
	_assert(soil.get("surface", &"") == ArrowProjectile.SURFACE_SOIL,
		"没标材质的碰撞体按泥土算")
	_assert(soil.get("sound", &"") == &"hit_soil", "命中地面时响的是 hit_soil")
	_assert(soil.get("stuck", false), "箭插在地面上")
	if soil.get("stuck", false):
		var axis: Vector3 = soil.get("axis", Vector3.ZERO)
		_assert(axis.dot(face_normal) < 0.99,
			"地面上的箭不是垂直钉入，是斜插（dot=%.3f）" % axis.dot(face_normal))
		_assert(axis.dot(direction) < -0.99,
			"地面上的箭沿入射方向插进去")

	# 3) 石头：弹开掉落，不插住
	var stone := await _probe_surface(ArrowProjectile.SURFACE_STONE, base + Vector3(60.0, 0.0, 0.0))
	_assert(stone.get("seen", false), "命中石头时箭发出了命中事件")
	_assert(stone.get("surface", &"") == ArrowProjectile.SURFACE_STONE,
		"命中石头时上报的材质是 stone")
	_assert(stone.get("sound", &"") == &"hit_stone", "命中石头时响的是 hit_stone")
	_assert(not stone.get("stuck", true), "石头上的箭不插住")
	if not stone.get("freed", false):
		var velocity: Vector3 = stone.get("velocity", Vector3.ZERO)
		_assert(velocity.length_squared() > 0.01, "石头上的箭被弹开了")
		if velocity.length_squared() > 0.01:
			_assert(velocity.normalized().dot(direction) < 0.0,
				"石头上的箭被弹向反方向")

	# 4) 水：沉进去，不留在水面上
	var water := await _probe_surface(ArrowProjectile.SURFACE_WATER, base + Vector3(90.0, 0.0, 0.0))
	_assert(water.get("seen", false), "命中水面时箭发出了命中事件")
	_assert(water.get("surface", &"") == ArrowProjectile.SURFACE_WATER,
		"命中水面时上报的材质是 water")
	_assert(water.get("sound", &"") == &"hit_water", "命中水面时响的是 hit_water")
	_assert(water.get("freed", false), "水里的箭沉掉，不留在水面上")


## 交互音效（docs/audio.md §5）。
##
## 这一组断言几件事：
## 1. 音效库是完整的——声明的每一条都加载到了，且都有素材；
## 2. 声音真的能播出去；
## 3. 循环通道能起能停；
## 4. 弓的接线：拉弓起弦声，松手停；
## 5. 敌人的叫声：狼会嚎，守护者不会（它是晶体）。
##
## 「命中什么材质就响什么声音」在 `_test_arrow_surfaces` 里断言——
## 那边的探针本来就对着各种材质射箭，顺手就能验。
func _test_sfx() -> void:
	_assert(Sfx != null, "Sfx 服务已注册")
	if Sfx == null:
		return
	_assert(Sfx.bank_size() > 0, "音效库不是空的（实际 %d 条）" % Sfx.bank_size())

	# 1) 声明的每一条都要在，且都有素材
	for sfx_id in [&"bow_draw", &"bow_release", &"bow_drop", &"arrow_whoosh",
			&"hit_soil", &"hit_wood", &"hit_stone", &"hit_metal", &"hit_water",
			&"hit_enemy", &"wolf_howl", &"wolf_hurt", &"wolf_death",
			&"guardian_hurt", &"guardian_death"]:
		_assert(Sfx.has(sfx_id), "音效库里有 %s" % sfx_id)
		var sfx := Sfx.get_sfx(sfx_id)
		if sfx != null:
			_assert(sfx.has_source(), "音效 %s 有素材" % sfx_id)

	# 2) 能播
	_assert(Sfx.play(&"bow_release"), "能播 bow_release")
	_assert(Sfx.last_played_id() == &"bow_release", "播的是 bow_release")

	# 3) 循环通道：起 → 改音高 → 停
	_assert(Sfx.start_loop(&"test_loop", &"bow_draw"), "能起循环通道")
	_assert(Sfx.is_looping(&"test_loop"), "循环通道在响")
	Sfx.set_loop_pitch(&"test_loop", 1.2)
	Sfx.stop_loop(&"test_loop")
	_assert(not Sfx.is_looping(&"test_loop"), "循环通道停了")

	# 4) 弓的接线：拉弓起弦声，松手停
	var player := _main.get("player") as Player
	var bow := player.get_node_or_null("Bow") as Bow if player != null else null
	if bow != null:
		# 蓄力一点点就够：**不越过发射阈值**，免得这一箭真的飞出去。
		bow._charge_up(0.01)
		_assert(Sfx.is_looping(Bow.BOW_DRAW_CHANNEL), "拉弓时弦声在响")
		bow._release_and_fire()
		_assert(not Sfx.is_looping(Bow.BOW_DRAW_CHANNEL), "松手后弦声停了")

	# 5) 敌人的叫声：狼会嚎，守护者不会（它是晶体）
	var wolves := 0
	var guardians := 0
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy == null:
			continue
		if enemy is WolfEnemy:
			wolves += 1
			_assert(enemy.alert_sfx_id() == &"wolf_howl", "狼察觉玩家时嚎叫")
			_assert(enemy.hurt_sfx_id() == &"wolf_hurt", "狼受击时惊叫")
			_assert(enemy.death_sfx_id() == &"wolf_death", "狼死时呜咽")
		elif enemy is GuardianEnemy:
			guardians += 1
			_assert(enemy.alert_sfx_id() == &"", "守护者不会嚎叫")
			_assert(enemy.hurt_sfx_id() == &"guardian_hurt", "守护者受击时晶体共鸣")
			_assert(enemy.death_sfx_id() == &"guardian_death", "守护者死时晶体碎裂")
	_assert(wolves + guardians > 0, "场上找得到敌人（狼 %d / 守护者 %d）" % [wolves, guardians])


## 脚步与落地（docs/audio.md §5）。
##
## **走真实路径**：玩家真的走起来，脚步事件真的从玩家发出来，
## 音频层真的订阅到、真的按材质播不同的声音。
## 伪造事件的话，材质映射错了也不会有任何测试变红——
## 「区域触发器没挂碰撞体、冒烟一直是绿的」就是这么发生的。
##
## 这里断言四件事：
## 1. 音效库里有这些声音，且都有素材；
## 2. 踩在木板上，脚步报的材质是 wood，响的是 step_wood；
## 3. 脚步数与步幅对得上（不是每帧都响一声）；
## 4. 从半空落下来会发落地事件，响的是 land_thud。
func _test_footsteps() -> void:
	var player := _main.get("player") as Player
	if player == null:
		return

	# 1) 音效库完整
	for sfx_id in [&"step_soil", &"step_wood", &"step_stone",
			&"step_metal", &"step_water", &"land_thud"]:
		_assert(Sfx.has(sfx_id), "音效库里有 %s" % sfx_id)
		var sfx := Sfx.get_sfx(sfx_id)
		if sfx != null:
			_assert(sfx.has_source(), "音效 %s 有素材" % sfx_id)

	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		_fail("缺少分块世界，无法测试脚步")
		return

	# 空地（离营地远一点，免得射线打到营地里的道具）。
	var spot := Vector3(0.0, 0.0, 26.0)
	var ground := world.height_at(spot.x, spot.z)

	# 木板：和箭命中读的是**同一份元数据**（SurfaceType）。
	#
	# **做得很厚**：地形本身有 1.4 m 的细节起伏，
	# 薄板子会被土包戳穿——玩家撞在土包上走不出 2 m，一步都听不到，
	# 那样这条用例就成了「什么都没测到还是绿的」。
	var platform := StaticBody3D.new()
	platform.collision_layer = 1
	platform.collision_mask = 0
	platform.set_meta("arrow_surface", &"wood")
	var shape := BoxShape3D.new()
	shape.size = Vector3(4.0, 6.0, 14.0)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	platform.add_child(collision)
	_main.add_child(platform)
	# 台面在地面上方 4 m：地形再怎么起伏也戳不穿。
	platform.global_position = Vector3(spot.x, ground + 1.0, spot.z)

	var steps: Array[Dictionary] = []
	var landings: Array[Dictionary] = []
	# **在事件回调里抓「这时候响的是什么」**：
	# 音频层是 autoload，比测试先连上同一个信号，所以它先处理——
	# 事件一发出，声音就已经响了。
	var on_step := func(surface: StringName, position: Vector3, intensity: float) -> void:
		steps.append({
			"surface": surface,
			"position": position,
			"intensity": intensity,
			"sound": Sfx.last_played_id(),
		})
	var on_land := func(surface: StringName, position: Vector3, impact: float) -> void:
		landings.append({
			"surface": surface,
			"position": position,
			"impact": impact,
			"sound": Sfx.last_played_id(),
		})
	EventBus.player_footstep.connect(on_step)
	EventBus.player_landed.connect(on_land)

	var saved := player.global_position
	var saved_yaw := player.rotation.y
	# 放上台面。**一次传送超过 4 m**：顺便把步幅累积清零，
	# 于是「走多少才响一步」是从零开始算的。
	player.global_position = Vector3(spot.x, ground + 4.6, spot.z)
	player.rotation.y = 0.0
	player.velocity = Vector3.ZERO
	for i in 10:
		await get_tree().physics_frame

	# 2) 走起来
	var before := player.global_position
	Input.action_press("move_forward")
	for i in 90:
		await get_tree().physics_frame
	Input.action_release("move_forward")
	var walked := Vector2(
		player.global_position.x - before.x,
		player.global_position.z - before.z
	).length()

	_assert(steps.size() > 0,
		"走起来会有脚步声（走了 %.1f m，响了 %d 声）" % [walked, steps.size()])
	var wood_steps := 0
	var played_wood := false
	for step in steps:
		if step["surface"] == &"wood":
			wood_steps += 1
		if step["sound"] == &"step_wood":
			played_wood = true
	_assert(wood_steps > 0,
		"木板上的脚步报的是 wood（实际 %s）" % (
			steps[0]["surface"] if steps.size() > 0 else &"没有脚步"))
	_assert(played_wood,
		"木板上踩出的是 step_wood（实际 %s）" % (
			steps[0]["sound"] if steps.size() > 0 else &"没有声音"))

	# 3) 步幅：走 %.1f m 不该响出上百声。
	_assert(steps.size() <= int(walked / Player.FOOTSTEP_STRIDE) + 2,
		"脚步数与步幅对得上（走了 %.1f m，响了 %d 声）" % [walked, steps.size()])

	# 4) 落地：从半空落下来
	player.global_position = Vector3(spot.x, ground + 6.6, spot.z)
	player.velocity = Vector3.ZERO
	for i in 60:
		await get_tree().physics_frame
	_assert(landings.size() > 0, "从半空落下来会有落地声")
	if landings.size() > 0:
		var landing := landings[landings.size() - 1]
		_assert(landing["surface"] == &"wood",
			"落在木板上报的材质是 wood（实际 %s）" % landing["surface"])
		_assert(landing["sound"] == &"land_thud",
			"落地响的是 land_thud（实际 %s）" % landing["sound"])
		_assert(landing["impact"] > 0.0,
			"落地有冲击强度（%.2f）" % landing["impact"])

	EventBus.player_footstep.disconnect(on_step)
	EventBus.player_landed.disconnect(on_land)
	platform.queue_free()
	player.global_position = saved
	player.rotation.y = saved_yaw
	player.velocity = Vector3.ZERO
	for i in 4:
		await get_tree().physics_frame


## 朝一个指定材质的方块射一支箭，等命中，返回命中瞬间箭的状态。
##
## 返回的字典：
## - seen：有没有等到命中
## - surface：这次命中上报的材质
## - stuck：命中瞬间箭是不是插住了
## - freed：命中瞬间箭是不是已经被销毁
## - axis：命中瞬间箭身的朝向（+Z 轴）
## - velocity：命中瞬间箭的速度
func _probe_surface(surface: StringName, center: Vector3) -> Dictionary:
	var result := {
		"seen": false,
		"surface": &"",
		"sound": &"",
		"stuck": false,
		"freed": false,
		"axis": Vector3.ZERO,
		"velocity": Vector3.ZERO,
	}
	var surfaces: Array[StringName] = []
	# 命中事件带两个参数：材质与命中点。
	# **签名必须对上**，对不上信号连不上，材质就一条都收不到。
	var on_impact := func(s: StringName, _position: Vector3) -> void:
		surfaces.append(s)
	EventBus.arrow_impact.connect(on_impact)

	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	# 空材质表示「不标 meta」，用来验证默认按泥土算。
	if surface != &"":
		body.set_meta("arrow_surface", surface)
	var shape := BoxShape3D.new()
	shape.size = Vector3(2.0, 2.0, 2.0)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	body.add_child(collision)
	add_child(body)
	body.global_position = center

	var arrow := ArrowProjectile.new()
	add_child(arrow)
	var direction := Vector3(0.35, 0.0, 1.0).normalized()
	arrow.global_position = center - direction * 6.0
	arrow.launch(direction, 1.0)
	# 用箭自己的 hit 信号记录命中瞬间的状态：
	# 它跟这支箭一一对应，不会被场上别的箭的命中事件串味。
	arrow.hit.connect(func(_target: Node, _damage: float, _weak: bool) -> void:
		if result["seen"]:
			return
		result["seen"] = true
		result["stuck"] = arrow.is_stuck()
		result["freed"] = arrow.is_queued_for_deletion()
		result["axis"] = arrow.global_transform.basis.z
		result["velocity"] = arrow.velocity
		# 命中事件紧挨着 hit 事件发出，所以最后一个就是这支箭的材质。
		if surfaces.size() > 0:
			result["surface"] = surfaces[surfaces.size() - 1]
		# 命中事件先发、hit 后发，所以这时候声音已经播了：
		# 「命中什么材质就响什么声音」可以直接断言。
		result["sound"] = Sfx.last_played_id())

	for i in 40:
		await get_tree().physics_frame
		if result["seen"]:
			break

	EventBus.arrow_impact.disconnect(on_impact)
	if is_instance_valid(arrow):
		arrow.queue_free()
	if is_instance_valid(body):
		body.queue_free()
	await get_tree().process_frame
	return result


## 敌人感知：玩家靠近后，林狼应从巡逻转入警戒或追逐。
func _test_enemy_perception() -> void:
	var wolf := _find_enemy(&"wolf_01")
	if wolf == null:
		return

	wolf.set_physics_process(true)
	var start_state := wolf.state

	# 把玩家挪到林狼**确实看得见**的地方。
	#
	# 「正前方 3 m」是不作数的：那个点可能正好在半坡上，
	# 视线被地形挡住，林狼当然看不见（实测十轮里会红一轮）。
	# 所以按林狼自己的视线判定去挑一个真的看得见的点（见 `_visible_spot`）。
	#
	# **重试三轮**：狼在巡逻，测试的这半秒里它会转身走位——
	# 挑好的位置可能掉出它的视野角（70°）。这是时序，不是功能坏了，
	# 所以每次重新挑一个「此刻确实看得见」的位置，而不是把断言改软。
	var noticed := false
	for attempt in range(3):
		var facing := -wolf.global_transform.basis.z
		var spot := _visible_spot(wolf, facing)
		_player.global_position = spot
		_player.velocity = Vector3.ZERO
		EnemyBase.los_ray_casts = 0
		for i in 30:
			await get_tree().physics_frame
		if wolf.state != start_state or wolf.is_threatening():
			noticed = true
			break

	_assert(noticed,
		"林狼发现靠近的玩家（状态 %s）" % wolf.state_name_text())
	# 感知节流的回归护栏：30 帧 = 0.5 s，10 Hz 下每只敌人最多 5 次；
	# 没节流时是 30 次/只。留一倍余量，仍能一眼看出退化成逐帧。
	var enemy_count := get_tree().get_nodes_in_group(&"enemy").size()
	_assert(EnemyBase.los_ray_casts <= enemy_count * 8,
		"敌人感知被节流（30 帧内 %d 次视线射线，%d 只敌人）" % [
			EnemyBase.los_ray_casts, enemy_count])
	_player.global_position = Vector3(0.0, 0.05, 7.5)
	_player.heal(_player.tuning.max_health)


## 找一个「林狼确实看得见」的位置。
##
## **按林狼自己的视线判定挑**：同样的射线、同样的碰撞掩码（只查世界层），
## 只是把林狼自己排除掉。视线还要在它的视野角里（70°），
## 所以只在它正前方 ±40°、1.5～3 m 这一小片里找。
##
## 找不到就退回「正前方 2 m」——那时候断言会红，
## 而且红得有理由（那个位置林狼真的看不见）。
func _visible_spot(wolf: EnemyBase, facing: Vector3) -> Vector3:
	var world := _find_world()
	var space := wolf.get_world_3d().direct_space_state
	var eye := wolf.global_position + Vector3(0.0, 0.85, 0.0)
	var fallback := wolf.global_position + facing * 2.0
	var offsets: Array[float] = [0.0, 0.35, -0.35, 0.7, -0.7]
	var distances: Array[float] = [3.0, 2.5, 2.0, 1.5]
	for angle_offset in offsets:
		for distance in distances:
			var dir := facing.rotated(Vector3.UP, angle_offset).normalized()
			var spot := wolf.global_position + dir * distance
			if world != null:
				# 站在地面上：林狼的原点在脚底，玩家也一样，
				# 直接沿用它的高度会有一半沉进地里。
				spot.y = world.height_at(spot.x, spot.z) + 0.05
			var probe := spot + Vector3(0.0, 0.9, 0.0)
			var query := PhysicsRayQueryParameters3D.create(eye, probe)
			query.collision_mask = 1
			query.exclude = [wolf.get_rid()]
			if space.intersect_ray(query).is_empty():
				return spot
	return fallback


# ------------------------------------------------------------------ 工具

func _find_world() -> ChunkedWorld:
	return get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld


## 挑一条不会被地形挡住的射击路线。
##
## 箭的命中判定是逐帧射线，撞上地形就停在半路，敌人一点血都不会掉。
## 林狼会走动，它身前 4 米的地面高低随之变化，固定朝一个方向射就是靠运气。
## 这里沿八个方向、五个距离采样地形高度，取「地面最高点低于胸口」的最长一条。
## 返回 [方向, 距离]。
## 挑一处「箭能先打到这只狼」的射击位置。返回 [方向, 距离]；空数组 = 没找到。
##
## **用箭自己的判定来挑**：同一条射线、同一个碰撞掩码，
## 要求第一眼打到的是**这只**狼——别的狼站在中间也会截住箭。
##
## 之前是按 1 米一步采样地形高度来「猜」哪条路干净：
## 地形在两个采样点之间鼓起来的地方就漏过去了，
## 那种配置下箭会插进地里，林狼一滴血都不会掉——
## 实测十轮里会红三轮，这一项测试本来就是靠运气。
##
## **连「站哪儿」都要一起挑**：营地一带是营火、柴堆、帐篷与发电机，
## 狼晃进去就四面被挡，箭根本出不去（实测十轮里会红一轮）。
## 所以先在附近找一处四周打得通的空地，把狼挪过去，再挑弹道。
## 从林狼周围挑一条真的打得通的弹道（方向、距离）。挑不到返回 []。
##
## **挪完狼要等一帧物理**：`CharacterBody3D` 的 `global_position` 改完，
## 物理服务器上的碰撞体要等下一个物理帧才跟过来。不等的话，
## 这里问到的是**旧位置**的几何——实测：瞬移后当帧射线打不到狼，
## 下一帧就打得到。这就是那条「箭矢命中林狼」偶发失败的根因：
## 挑弹道时的那几帧里，物理世界和场景里的狼不是同一个位置。
func _clear_shot_route(wolf: EnemyBase, arrow: ArrowProjectile) -> Array:
	var origin := wolf.global_position
	var space := wolf.get_world_3d().direct_space_state
	var spot := _open_spot(space, wolf, origin)
	if spot != origin:
		wolf.global_position = spot
		await get_tree().physics_frame
		# 跨帧之后重新取一次：上一帧的 space state 不能继续用。
		space = wolf.get_world_3d().direct_space_state

	var target_point: Vector3 = wolf.global_position + Vector3(0.0, 0.45, 0.0)
	# 近处优先（越近越不容易被别的东西挡住），也试远一点的：
	# 贴着营地道具时，4 m 内的每一个方向都可能被挡。
	var distances: Array[float] = [4.0, 3.0, 2.0, 1.5, 1.0, 6.0, 8.0]
	for i in 8:
		var dir := Vector3(sin(float(i) * PI * 0.25), 0.0, cos(float(i) * PI * 0.25))
		for distance in distances:
			var start_point := target_point + dir * distance
			if _shot_hits_wolf(space, start_point, target_point, arrow, wolf):
				return [dir, distance]
	return []


## 把别的敌人挪到 45 m 外并冻住，返回恢复用的快照。
##
## **为什么要挪**：箭是逐帧射线检测，别的狼站在弹道中间就会把箭截住；
## 而它们没被冻住，还在朝玩家走——「挑好的弹道」在箭飞出去的半秒里
## 可能被一只路过的狼堵上。这类偶发失败看起来像「箭的命中坏了」，
## 实际上是测试没控制住它自己依赖的状态。
func _park_other_enemies(keep: EnemyBase) -> Array:
	var parked: Array = []
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy == null or enemy == keep or not enemy.is_alive():
			continue
		parked.append({
			"enemy": enemy,
			"position": enemy.global_position,
			"physics": enemy.is_physics_processing(),
		})
		enemy.global_position += Vector3(0.0, 0.0, 45.0)
		enemy.set_physics_process(false)
	return parked


## 把 `_park_other_enemies` 挪走的敌人放回去。
func _restore_parked_enemies(parked: Array) -> void:
	for entry in parked:
		var enemy: EnemyBase = entry["enemy"]
		if not is_instance_valid(enemy):
			continue
		enemy.global_position = entry["position"]
		enemy.set_physics_process(bool(entry["physics"]))


## 找一处「四周打得通」的空地：胸口高度上，八个方向 1.5 m 内都没有东西。
##
## 地形起伏也算——箭是水平飞出去的，胸口高度上横着一块石头就出不去。
func _open_spot(
	space: PhysicsDirectSpaceState3D, wolf: EnemyBase, origin: Vector3
) -> Vector3:
	var world := _find_world()
	# 半径一路放大到 16 m：营地边上道具密，贴着一圈木箱找空地时
	# 2～8 m 可能每个方向都被挡（那些位置本来就不该用来射箭）。
	var radii: Array[float] = [0.0, 2.0, 4.0, 6.0, 8.0, 12.0, 16.0]
	for radius in radii:
		for i in 8:
			var dir := Vector3(sin(float(i) * PI * 0.25), 0.0, cos(float(i) * PI * 0.25))
			var spot := origin + dir * radius
			if world != null:
				spot.y = world.height_at(spot.x, spot.z)
			var chest := spot + Vector3(0.0, 0.45, 0.0)
			if _surroundings_clear(space, chest, wolf):
				return spot
	return origin


## 胸口高度上，八个方向 1.5 m 内有没有东西挡着。
func _surroundings_clear(
	space: PhysicsDirectSpaceState3D, chest: Vector3, wolf: Node3D
) -> bool:
	for i in 8:
		var dir := Vector3(sin(float(i) * PI * 0.25), 0.0, cos(float(i) * PI * 0.25))
		var query := PhysicsRayQueryParameters3D.create(chest, chest + dir * 1.5)
		query.collision_mask = ArrowProjectile.COLLISION_MASK
		query.collide_with_areas = false
		query.exclude = [wolf.get_rid()]
		if not space.intersect_ray(query).is_empty():
			return false
	return true


## 从起点射向林狼，沿**箭自己的飞行轨迹**走一遍，看它会不会打到林狼。
##
## **判定与箭完全一致**：同一条射线、同一个碰撞掩码，
## 连速度与重力都用箭自己的值。
##
## **为什么必须走轨迹而不是直线**：箭是抛物线，42 m/s 跑 4 米要 0.1 秒，
## 期间下坠 4～5 厘米。拿直线去判会漏掉「箭擦着地面先撞上」的那一段——
## 地形在那儿鼓起来 3 厘米的话，直线是干净的，箭却先撞了地。
##
## 「第一眼打到谁」就是箭实际会打在谁身上——
## 别的狼站在中间也会截住箭，所以不能只看地形。
func _shot_hits_wolf(
	space: PhysicsDirectSpaceState3D,
	from: Vector3,
	to: Vector3,
	arrow: ArrowProjectile,
	wolf: Node3D,
) -> bool:
	var delta := get_physics_process_delta_time()
	var velocity := (to - from).normalized() * arrow.max_speed
	var position := from
	for _i in 32:
		var next := position + velocity * delta
		var query := PhysicsRayQueryParameters3D.create(position, next)
		query.collision_mask = ArrowProjectile.COLLISION_MASK
		query.collide_with_areas = false
		var hit := space.intersect_ray(query)
		if not hit.is_empty():
			# 箭撞上什么就停在什么上：第一眼打到谁，箭就打在谁身上。
			return hit.get("collider") == wolf
		position = next
		velocity.y -= arrow.gravity * delta
	return false


## 取区块网格上某个局部坐标处的顶点高度，用来验证接缝。
func _mesh_height(chunk: WorldChunk, local_x: float, local_z: float) -> float:
	var mesh_instance := chunk.get_node_or_null("TerrainMesh") as MeshInstance3D
	if mesh_instance == null or mesh_instance.mesh == null:
		return NAN
	var cell := chunk.chunk_size / float(chunk.resolution)
	var i := int(round(local_x / cell))
	var j := int(round(local_z / cell))
	var arrays := mesh_instance.mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var index := j * (chunk.resolution + 1) + i
	if index < 0 or index >= vertices.size():
		return NAN
	return vertices[index].y


func _find_interactable(object_id: StringName) -> Node:
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as Interactable
		if interactable != null and interactable.stable_id == object_id:
			return interactable
	return null


## 按稳定 ID 找敌人。
func _find_enemy(enemy_id: StringName) -> EnemyBase:
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy != null and enemy.stable_id == enemy_id:
			return enemy
	return null


## 找掉落物。
func _find_drop(item_id: StringName) -> PickupInteractable:
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var pickup := node as PickupInteractable
		if pickup != null and pickup.item_id == item_id:
			return pickup
	return null


## 找玩家身边刚生成的箭矢。
func _find_arrow() -> ArrowProjectile:
	var parent := _player.get_parent()
	if parent == null:
		return null
	for child in parent.get_children():
		if child is ArrowProjectile:
			return child as ArrowProjectile
	return null


## M2 收尾内容：异常守护者、隐藏地点、两个世界事件。
## 见 docs/vertical-slice-completion.md。
##
## 放在所有存档测试之后：这里会改 GameState 的时间、天气和事件状态，
## 也会往背包里发隐藏地点的奖励，放最后就不会污染前面的断言。
func _test_m2_content() -> void:
	await _test_guardian()
	await _test_hidden_location()
	await _test_world_events()
	await _test_natural_event_trigger()
	_test_m2_save_fields()


## 异常守护者：与林狼的差异、弱点观察机制、掉落。
func _test_guardian() -> void:
	var guardian := _find_enemy(&"guardian_01")
	_assert(guardian != null, "场景里有异常守护者")
	if guardian == null:
		return

	# 贴地：守护者的 y 应该等于脚下的地形高度。
	#
	# 容差 0.25 m 不是随便给的：守护者守的涌泉在离营地 3 圈远，
	# 那一圈的区块还没建碰撞（碰撞只做玩家附近 2 圈），
	# 它会自由落体一小段再被 lerp 拉回，因此稳定悬在地面下约 0.1 m。
	# 玩家走近到 2 圈内、区块碰撞建好后就严丝合缝了。
	var world := get_tree().get_first_node_in_group(&"terrain") as ChunkedWorld
	if world != null and world.field != null:
		var ground := world.field.height_at(guardian.global_position.x, guardian.global_position.z)
		_assert(absf(guardian.global_position.y - ground) < 0.25,
			"守护者贴在地面上（%.2f vs %.2f @ %s）" % [
				guardian.global_position.y, ground, str(guardian.global_position.round())])

	# 与林狼的关键差异：慢、不逃、前摇长、不追远
	_assert(not guardian.can_flee, "守护者不会逃跑")
	_assert(guardian.chase_speed < 7.0,
		"守护者追不上玩家奔跑速度（%.1f < 7.0）" % guardian.chase_speed)
	_assert(guardian.attack_windup >= 1.0,
		"守护者攻击前摇明显（%.2f s）" % guardian.attack_windup)
	_assert(guardian.leash_radius <= 20.0,
		"守护者不追远（leash %.0f m）" % guardian.leash_radius)
	_assert(guardian.weak_point_requires_discovery, "守护者弱点需要被观察")
	_assert(guardian.weak_point_requires_behind, "守护者弱点在背面")

	# 林狼不受新机制影响
	var wolf := _find_enemy(&"wolf_01")
	if wolf != null:
		_assert(wolf.can_flee, "林狼仍会在血量过低时逃跑")
		_assert(not wolf.weak_point_requires_discovery, "林狼弱点不受观察机制影响")

	# 弱点：未观察时不生效
	guardian.set_physics_process(false)
	var basis := guardian.global_transform.basis
	var front := guardian.global_position - basis.z * 0.6 \
		+ Vector3(0.0, guardian.weak_point_height + 0.2, 0.0)
	var back := guardian.global_position + basis.z * 0.6 \
		+ Vector3(0.0, guardian.weak_point_height + 0.2, 0.0)

	_assert(not guardian.is_weak_point(front), "未观察时弱点不生效")
	_assert(not guardian.is_weak_point(back), "未观察时背面也不算弱点")

	# 命中 3 次普通伤害后解锁
	guardian.apply_damage(5.0, EnemyBase.DamageKind.NORMAL, front)
	_assert(not guardian.is_weak_point_unlocked(), "命中 1 次还没解锁弱点")
	guardian.apply_damage(5.0, EnemyBase.DamageKind.NORMAL, front)
	guardian.apply_damage(5.0, EnemyBase.DamageKind.NORMAL, front)
	_assert(guardian.is_weak_point_unlocked(), "命中 3 次后弱点被发现")

	# 解锁后仍要方向对：正面不算，背面才算
	_assert(not guardian.is_weak_point(front), "正面上方不是弱点（要绕到背后）")
	_assert(guardian.is_weak_point(back), "背面高位判定为弱点")

	# 掉落
	var drops_core := false
	var drops_med := false
	for drop in guardian.drops:
		var drop_id := StringName(drop.get("id", &""))
		if drop_id == &"anomaly_core":
			drops_core = true
		elif drop_id == &"first_aid":
			drops_med = true
	_assert(drops_core, "守护者掉落异常结晶")
	_assert(drops_med, "守护者掉落急救包")

	# 击败后进入死亡状态，存档键是稳定 ID
	guardian.apply_damage(9999.0, EnemyBase.DamageKind.NORMAL)
	_assert(not guardian.is_alive(), "守护者可以被打死")
	_assert(guardian.stable_id == &"guardian_01", "守护者使用稳定 ID 作存档键")


## 隐藏地点：发现流程、奖励只发一次。
func _test_hidden_location() -> void:
	var trigger := _find_location(&"ranger_camp")
	_assert(trigger != null, "场景里有猎人营地遗址")
	if trigger == null:
		return
	_assert(trigger.discoverable, "猎人营地遗址是可发现的隐藏地点")

	var notes_before := _inventory.count_item(&"ranger_note")
	# 奖励也是「拾取到东西」：它进背包的方式与在世界里捡起一件物品一样。
	# 以前隐藏地点只发 location_reward_claimed、不发 item.collected，
	# 于是「拿到护身符」这类目标在任务系统眼里从来没发生过。
	var collected: Array[StringName] = []
	var on_collected := func(item_id: StringName, _amount: int) -> void:
		collected.append(item_id)
	EventBus.item_collected.connect(on_collected)
	trigger._discover()
	EventBus.item_collected.disconnect(on_collected)

	_assert(GameState.is_location_discovered(&"ranger_camp"), "地点已记录为发现")
	_assert(_inventory.count_item(&"ranger_note") == notes_before + 1, "发现后拿到猎人笔记")
	_assert(_inventory.count_item(&"charm_ward") >= 1, "发现后拿到护身符")
	_assert(collected.has(&"ranger_note"), "发现奖励发出了 item.collected（猎人笔记）")
	_assert(collected.has(&"charm_ward"), "发现奖励发出了 item.collected（护身符）")

	# 重复进入不重复发放
	var notes_now := _inventory.count_item(&"ranger_note")
	trigger._discover()
	_assert(_inventory.count_item(&"ranger_note") == notes_now, "重复进入不重复发放奖励")

	# 发现会打开那段话（HUD 订阅 location_discovered；discovery_text 以前是死数据）。
	#
	# **这里必须收起来**：阅读界面开着时指南针是藏起来的，
	# 留着它会让后面「按住 C 看指南针」那条用例变红——
	# 症状出现在别的用例上，根因在这条用例没收拾现场。
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		_assert(hud.is_document_open(), "发现遗址时那段话被打开了")
		_assert(hud.get_document_body().contains("昨天"),
			"打开的就是触发器上的 discovery_text")
		hud.close_document()


## 两个世界事件：条件求值、表现开关、存档。
func _test_world_events() -> void:
	var manager := get_tree().get_first_node_in_group(&"world_event_manager") as WorldEventManager
	_assert(manager != null, "世界事件管理器已挂载")
	if manager == null:
		return

	# --- 夜间发光 ---
	GameState.set_time_of_day(22.0 * 60.0)
	GameState.weather_id = &"clear"
	EventBus.location_entered.emit(&"creek_upper")
	_assert(manager.conditions_met_for(&"night_bloom"),
		"夜间 + 晴天 + 玩家在溪谷上游 → 满足夜间发光条件")

	GameState.set_time_of_day(12.0 * 60.0)
	_assert(not manager.conditions_met_for(&"night_bloom"), "白天不满足夜间发光条件")

	GameState.weather_id = &"rain"
	_assert(not manager.conditions_met_for(&"night_bloom"), "下雨天不满足夜间发光条件")
	GameState.weather_id = &"clear"

	var bloom := _find_night_bloom()
	_assert(bloom != null, "场景里有夜间发光植物带")
	if bloom != null:
		manager.force_start(&"night_bloom")
		await get_tree().process_frame
		await get_tree().process_frame
		_assert(bloom.is_lit(), "夜间发光事件点亮植物带")
		manager.force_end(&"night_bloom")
		# 淡出是渐变的：目标强度立刻归零，实际亮度再慢慢降下去
		_assert(is_zero_approx(bloom.target_glow()), "事件结束后植物带开始淡出")
		for i in 120:
			await get_tree().process_frame
			if not bloom.is_lit():
				break
		_assert(not bloom.is_lit(), "事件结束后植物带熄灭")

	# --- 雨后涨水 ---
	EventBus.location_exited.emit(&"creek_upper")
	GameState.weather_id = &"rain"
	EventBus.weather_changed.emit(&"rain")
	_assert(not manager.conditions_met_for(&"creek_surge"), "刚下雨不满 3 分钟不触发涨水")

	manager.shift_weather_start(200.0)
	_assert(manager.conditions_met_for(&"creek_surge"), "连续下雨超过 3 分钟触发涨水")

	var water := _find_creek_water()
	_assert(water != null, "场景里有溪流水面")
	if water != null:
		_assert(not water.is_surging(), "初始没有涨水")
		_assert(not water.is_crossing_blocked(), "初始涉水点可以通行")

		manager.force_start(&"creek_surge")
		await get_tree().process_frame
		await get_tree().process_frame
		_assert(water.is_surging(), "涨水事件让水位上升")
		_assert(water.is_crossing_blocked(), "涨水时涉水点被挡住")

		manager.force_end(&"creek_surge")
		await get_tree().process_frame
		await get_tree().process_frame
		_assert(not water.is_surging(), "退水后水位回落")
		_assert(not water.is_crossing_blocked(), "退水后涉水点恢复通行")

	# 主线不受涨水影响：营地到守林站的路不经过涉水点
	var cache := _find_interactable_by_id(&"east_bank_cache")
	_assert(cache != null, "东岸的猎人补给堆在场景里（涨水关掉的捷径终点）")


## 世界事件的**自然触发**路径：条件成立 → 管理器自己把事件拉起来。
##
## 这条路径以前**从来没被测过**，三处都绕开了它：
## - 冒烟测试只验 `conditions_met_for`（条件求值），而且区域信号是伪造的；
## - 效果验证用 `force_start`，等于把「自动开始」这一步整个跳过去；
## - 长跑脚本每 30 秒强制开一次事件，事件一直处于 ACTIVE，
##   管理器根本没有机会走 IDLE → 条件成立 → 开始。
##
## 于是「区域检测坏掉」这种问题**不会让任何测试变红**——
## `creek_upper` 的碰撞体曾经就没挂上，冒烟测试却一直是绿的。
func _test_natural_event_trigger() -> void:
	var manager := get_tree().get_first_node_in_group(&"world_event_manager") as WorldEventManager
	if manager == null:
		return
	var time_node := get_tree().get_first_node_in_group(&"time_of_day") as TimeOfDay
	if time_node == null:
		return

	# 把时间**锁在夜里**。不锁的话 TimeOfDay 每帧都会把 GameState 的时间
	# 写回自己的循环值，我设的 22:00 下一帧就没了。
	var was_locked := time_node.time_locked
	var was_minutes := time_node.locked_minutes
	time_node.time_locked = true
	time_node.locked_minutes = 22.0 * 60.0
	time_node.set_minutes(22.0 * 60.0)

	GameState.weather_id = &"clear"
	EventBus.location_entered.emit(&"creek_upper")

	# 回到 IDLE：上一条用例 force_end 之后事件进了冷却，
	# 而 `night_bloom` 的冷却是 480 分钟，不重置就永远轮不到自然触发。
	GameState.set_world_event_state(&"night_bloom", {"state": 0})

	# 等管理器自己的求值循环跑一轮（`eval_interval` 是 0.5 秒）。
	await get_tree().create_timer(0.9).timeout
	var state := int(GameState.get_world_event_state(&"night_bloom").get("state", -1))
	_assert(state == 1,
		"夜间 + 晴天 + 在溪谷上游 → 管理器自己触发了夜间发光（自然触发路径）")

	# 收尾：恢复现场，别影响后面的存档用例。
	manager.force_end(&"night_bloom", &"test")
	EventBus.location_exited.emit(&"creek_upper")
	time_node.time_locked = was_locked
	time_node.locked_minutes = was_minutes


## 环境声层：素材、循环、分区、天气、昼夜、空间音源。
##
## **区域这一段走真实检测路径**：玩家出生点就在营地的触发器里，
## 所以「进了营地」这件事是 Area3D 自己检测出来的，不是伪造的信号。
## 伪造 `EventBus.location_entered.emit(...)` 只能测「音频怎么响应信号」，
## 测不到「区域到底会不会被触发」——
## `creek_upper` 的碰撞体曾经就没挂上，而伪造信号的用例一直是绿的
## （docs/performance-and-stability.md §7.1）。
func _test_audio() -> void:
	var audio := get_tree().get_first_node_in_group(&"world_audio") as WorldAudio
	_assert(audio != null, "WorldAudio 已挂载")
	if audio == null:
		return

	_test_audio_sources(audio)
	await _test_audio_spatial_source(audio)
	await _test_audio_weather(audio)
	await _test_audio_day_night(audio)
	await _test_audio_zones(audio)
	_test_audio_master_volume()


## 每一层都要有素材，而且素材必须在循环。
##
## 「素材不在」和「素材不循环」都是静默失效：
## 前者那一层永远没声音，后者每 8 秒硬切一次、接缝处「咔」一下。
func _test_audio_sources(audio: WorldAudio) -> void:
	_assert(audio.zone_count() >= 5,
		"音频分区全部加载（%d 个）" % audio.zone_count())
	var missing: Array[String] = []
	var not_looping: Array[String] = []
	for layer_id in audio.layer_ids():
		if not audio.layer_has_source(layer_id):
			missing.append(String(layer_id))
		if not audio.layer_loops(layer_id):
			not_looping.append(String(layer_id))
	_assert(missing.is_empty(), "每一层都有音源（缺：%s）" % ", ".join(missing))
	_assert(not_looping.is_empty(),
		"每一层的素材都在循环（没循环：%s）" % ", ".join(not_looping))


## 溪水声是空间音源，位置从 `creek_water` 分组解析——
## 写死坐标的话，场景挪一下声音就不在水边了。
func _test_audio_spatial_source(audio: WorldAudio) -> void:
	_assert(audio.layer_is_spatial(&"creek"), "溪水声是空间音源")
	var water := _find_creek_water()
	if water == null:
		_fail("场景里找不到溪流水面，无法验证空间音源定位")
		return
	# 位置是「第一次真正要响的时候」才解析的，得等它开始播。
	for i in 30:
		await get_tree().process_frame
		if audio.layer_position(&"creek").distance_to(water.global_position) < 0.5:
			break
	var distance := audio.layer_position(&"creek").distance_to(water.global_position)
	_assert(distance < 0.5,
		"溪水声钉在溪流水面上（偏差 %.2f m）" % distance)


## 天气驱动的层：下雨才有雨声。
func _test_audio_weather(audio: WorldAudio) -> void:
	var weather := get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
	_assert(weather != null, "天气控制器已挂载")
	if weather == null:
		return
	var was_locked := weather.weather_locked
	var original := weather.current_weather
	weather.weather_locked = false
	weather.set_weather(&"rain")
	await get_tree().process_frame
	_assert(audio.layer_wants_audio(&"rain"), "下雨 → 雨声层开始响")
	weather.set_weather(&"clear")
	await get_tree().process_frame
	_assert(not audio.layer_wants_audio(&"rain"), "雨停 → 雨声层不再响")
	weather.set_weather(original)
	weather.weather_locked = was_locked


## 昼夜驱动的层：白天有林鸟，夜里换成虫鸣。
func _test_audio_day_night(audio: WorldAudio) -> void:
	var time_node := get_tree().get_first_node_in_group(&"time_of_day") as TimeOfDay
	_assert(time_node != null, "昼夜控制器已挂载")
	if time_node == null:
		return
	var was_locked := time_node.time_locked
	var was_minutes := time_node.locked_minutes
	# 锁住时间。不锁的话 TimeOfDay 每帧都会把 GameState 的时间写回自己的值。
	time_node.time_locked = true
	time_node.set_minutes(22.0 * 60.0)
	await get_tree().process_frame
	_assert(audio.layer_wants_audio(&"night_insects"), "夜晚 → 夜虫层开始响")
	_assert(not audio.layer_wants_audio(&"birds"), "夜晚 → 林鸟层不再响")
	time_node.set_minutes(12.0 * 60.0)
	await get_tree().process_frame
	_assert(audio.layer_wants_audio(&"birds"), "白天 → 林鸟层开始响")
	_assert(not audio.layer_wants_audio(&"night_insects"), "白天 → 夜虫层不再响")
	time_node.time_locked = was_locked
	time_node.locked_minutes = was_minutes


## 分区：进营地 → 营地的层响、全局层被压低；走出去 → 复原。
##
## 这一段**不伪造信号**：靠把玩家挪进 / 挪出触发器，
## 让 Area3D 自己报 `location_entered` / `location_exited`。
func _test_audio_zones(audio: WorldAudio) -> void:
	# 每个区域触发器都得有碰撞体。
	# 没有碰撞体的 Area3D 永远不会触发——那种坏法不会有任何测试变红。
	for node in get_tree().get_nodes_in_group(&"location_trigger"):
		var trigger := node as LocationTrigger
		if trigger == null:
			continue
		var shapes := 0
		for child in trigger.get_children():
			var shape := child as CollisionShape3D
			if shape != null and not shape.disabled and shape.shape != null:
				shapes += 1
		_assert(shapes > 0,
			"区域 '%s' 的触发器挂了可用的碰撞体" % trigger.location_id)

	# 玩家出生就在营地里 → 这时音频已经知道玩家在营地了。
	_assert(audio.active_locations().has(&"camp"),
		"玩家出生在营地里 → 触发器真的报了 location_entered（真实检测路径）")
	_assert(audio.layer_wants_audio(&"campfire"), "营地里营火声在响")
	# 「该响」和「真的在播」是两回事：音量算对了但播放器没启动，一样是哑的。
	_assert(audio.layer_is_playing(&"campfire"), "营火声真的在播（播放器已启动）")
	var camp_gain := audio.zone_gain_db(&"camp")
	_assert(is_equal_approx(audio.layer_target_db(&"wind_forest"),
			audio.layer_base_db(&"wind_forest") + camp_gain),
		"营地里全局层被压低 %.1f dB" % camp_gain)

	# 走出营地（挪到触发器盒子外面，但还在营地附近，不动地形）。
	var saved_transform := _player.global_transform
	_player.global_position = Vector3(26.0, 2.0, 0.0)
	_player.velocity = Vector3.ZERO
	for i in 8:
		await get_tree().physics_frame
	_assert(not audio.active_locations().has(&"camp"),
		"走出营地 → 触发器报了 location_exited（真实检测路径）")
	_assert(not audio.layer_wants_audio(&"campfire"), "离开营地后营火声不再响")
	_assert(is_equal_approx(audio.layer_target_db(&"wind_forest"),
			audio.layer_base_db(&"wind_forest")),
		"离开营地后全局层不再被压低")

	# 走回营地。
	_player.global_position = Vector3(0.0, 2.0, 8.0)
	_player.velocity = Vector3.ZERO
	for i in 8:
		await get_tree().physics_frame
	_assert(audio.active_locations().has(&"camp"), "走回营地 → 重新触发 location_entered")
	_assert(audio.layer_wants_audio(&"campfire"), "走回营地后营火声又响起来")
	_assert(audio.layer_is_playing(&"campfire"), "走回营地后营火声真的在播")

	# 交叉淡化：音量是渐变的，不是啪地一下跳到目标。
	var before := audio.layer_current_db(&"campfire")
	for i in 10:
		await get_tree().process_frame
	var after := audio.layer_current_db(&"campfire")
	_assert(after > before,
		"营火声在交叉淡化（音量从 %.1f 升到 %.1f dB）" % [before, after])

	_player.global_transform = saved_transform
	_player.velocity = Vector3.ZERO


## 存档里的主音量必须在启动时就生效。
## 之前 `load_settings()` 只读不应用，玩家改完音量重启就变回引擎默认。
func _test_audio_master_volume() -> void:
	var expected := linear_to_db(maxf(SettingsManager.master_volume, 0.0001))
	_assert(is_equal_approx(AudioServer.get_bus_volume_db(0), expected),
		"存档里的主音量已经应用到总线（%.2f dB）" % expected)


## 新增的两段存档字段。
func _test_m2_save_fields() -> void:
	var data := GameState.to_dict()
	_assert(data.has("discovered_locations"), "存档含已发现地点段")
	_assert(data.has("world_events"), "存档含世界事件段")

	GameState.set_world_event_state(&"night_bloom", {"state": 1, "active_since": 123.0})
	var saved := GameState.to_dict()
	GameState.world_events.clear()
	GameState.from_dict(saved)
	_assert(int(GameState.get_world_event_state(&"night_bloom").get("state", -1)) == 1,
		"世界事件状态可存可读")

	# 旧存档缺这两段时按空处理，不能读崩
	GameState.from_dict({"world_flags": {}, "changed_objects": {}})
	_assert(GameState.discovered_locations.is_empty(), "旧存档缺少已发现地点段时按空处理")
	_assert(GameState.world_events.is_empty(), "旧存档缺少世界事件段时按空处理")


## 跨语言种子一致性（docs/forest-pipeline-spec.md §5.2、§5.4）。
##
## 黄金向量 game/tests/fixtures/seed_golden.json 由独立的第三份实现算出，
## Python 侧（tools/forest_generator/lib/seed.py）与本文件各自复现它。
## 这条断言防的是"两侧算术不一致"——那种 bug 不会让程序崩，
## 只会在资产形态上悄悄分叉，肉眼根本看不出来。
func _test_seed_consistency() -> void:
	const GOLDEN_PATH := "res://tests/fixtures/seed_golden.json"

	if not FileAccess.file_exists(GOLDEN_PATH):
		_fail("黄金种子向量夹具缺失")
		return

	var text := FileAccess.get_file_as_string(GOLDEN_PATH)
	var parsed: Variant = JSON.parse_string(text)
	_assert(parsed is Dictionary, "黄金种子向量是合法 JSON")
	if not (parsed is Dictionary):
		return
	var golden := parsed as Dictionary

	var keys: Array = golden.get("asset_keys", [])
	_assert(keys.size() == 29, "黄金向量覆盖 29 个资产键（§4.1 是 24 行表格，展开后 29 键）")

	# 键表必须跟运行时的变体数量一致：改了 PINE_VARIANTS 忘了同步管线，这里会炸
	var source := FileAccess.get_file_as_string("res://scripts/world/world_chunk.gd")
	var pine_re := RegEx.new()
	pine_re.compile("const PINE_VARIANTS := (\\d+)")
	var birch_re := RegEx.new()
	birch_re.compile("const BIRCH_VARIANTS := (\\d+)")
	var pine_match := pine_re.search(source)
	var birch_match := birch_re.search(source)
	_assert(pine_match != null and birch_match != null, "能读到运行时的树木变体数量")
	if pine_match == null or birch_match == null:
		return

	var pine_count := int(pine_match.get_string(1))
	var birch_count := int(birch_match.get_string(1))
	var pine_keys := 0
	var birch_keys := 0
	for k in keys:
		if str(k).begins_with("pine_"):
			pine_keys += 1
		elif str(k).begins_with("birch_"):
			birch_keys += 1
	_assert(pine_keys == pine_count, "黄金向量的松树键数与运行时 PINE_VARIANTS 一致")
	_assert(birch_keys == birch_count, "黄金向量的桦树键数与运行时 BIRCH_VARIANTS 一致")

	var vectors: Array = golden.get("vectors", [])
	_assert(vectors.size() == 174, "黄金向量含 174 组派生结果")

	# 按 base_seed 分组比对：全对时每个种子只占一行断言，出错时逐键列出差异
	var base_totals := {}
	var mismatches := {}
	for v in vectors:
		var entry := v as Dictionary
		var base := int(entry.get("base_seed", 0))
		var key := str(entry.get("key", ""))
		var expected := int(entry.get("seed", 0))
		var actual := SeedUtil.derive_seed(base, key)
		base_totals[base] = int(base_totals.get(base, 0)) + 1
		if actual != expected:
			if not mismatches.has(base):
				mismatches[base] = []
			(mismatches[base] as Array).append("%s 期望 %d 实得 %d" % [key, expected, actual])

	for base in base_totals.keys():
		var bad: Array = mismatches.get(base, [])
		if bad.is_empty():
			_assert(true, "base_seed=%d 的 %d 个资产键派生种子逐位一致" % [base, base_totals[base]])
		else:
			_fail("base_seed=%d 有 %d 个键派生不一致：%s" % [base, bad.size(), ", ".join(bad)])

	var edges: Array = golden.get("edge_cases", [])
	_assert(edges.size() == 6, "黄金向量含 6 组边界用例")
	for e in edges:
		var entry := e as Dictionary
		var base := int(entry.get("base_seed", 0))
		var key := str(entry.get("key", ""))
		var expected := int(entry.get("seed", 0))
		var note := str(entry.get("note", ""))
		var actual := SeedUtil.derive_seed(base, key)
		_assert(actual == expected, "边界用例一致（%s）" % note)

	_assert(SeedUtil.derive_seed(41721, "pine_0") == SeedUtil.derive_seed(41721, "pine_0"),
		"同输入同输出的确定性")
	_assert(SeedUtil.derive_seed(41721, "pine_0") >= 1, "派生种子落在正整数区间")


## 生成资产接入（docs/forest-pipeline-spec.md §2、§4.2、§4.3，M3-2）。
##
## 断言三件事：
## 1. §4.1 的 16 个道具键现在**都能按字符串键取到网格**——`direct` 接缝补齐了；
## 2. 运行时 `mesh_for("pine_0")` 返回的**就是**管线产的 GLB 网格，
##    不是 PropKit 的程序化网格（M3-2 的退出条件）；
## 3. 生成资产满足 §4.2 的原点约定（贴地）与 §4.3 的顶点色契约（非全白）。
func _test_generated_assets() -> void:
	for key in ["crate", "radio", "campfire_stones", "campfire_logs", "generator",
			"signpost", "woodpile", "tent", "lantern_post", "barrel", "grass_tuft",
			"cabin", "cabin_windows", "supply_shed", "target", "lantern_glass"]:
		_assert(PropKit.make_prop(StringName(key)) != null,
			"道具键 '%s' 能按字符串键取到网格" % key)

	var world := _find_world()
	if world == null:
		_fail("分块世界未加载，无法验证生成资产接入")
		return

	var manifest_path := "res://assets/generated/pine_valley/manifest.json"
	if not FileAccess.file_exists(manifest_path):
		_fail("生成资产 manifest 缺失（跑一次 tools/forest_generator/main.py --build）")
		return
	_assert(true, "生成资产 manifest 存在")

	var generated := AssetLibrary.mesh_for("pine_0")
	_assert(generated != null, "AssetLibrary 取到 pine_0 的生成网格")
	if generated == null:
		return

	var via_world := world.mesh_for("pine_0")
	_assert(via_world == generated,
		"运行时 mesh_for 取到的是管线产的 GLB，不是 PropKit 的程序化网格")

	var aabb := generated.get_aabb()
	_assert(absf(aabb.position.y) < 0.01,
		"生成资产的原点贴在地面（min.y = %.4f）" % aabb.position.y)
	_assert(aabb.size.y > 1.0, "生成资产有实际高度（%.2f m）" % aabb.size.y)

	var arrays := generated.surface_get_arrays(0)
	var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR] if arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
	_assert(colors.size() > 0, "生成资产带 COLOR_0 顶点色")
	if colors.size() > 0:
		var all_white := true
		for c in colors:
			if c.r < 0.98 or c.g < 0.98 or c.b < 0.98:
				all_white = false
				break
		_assert(not all_white, "生成资产的顶点色不是全白")

	_test_generated_vegetation(world)
	_test_generated_props()


## M3-3 的退出条件（道具部分）：§4.1 的 16 个道具键**全部**由管线产出并被运行时装载。
##
## 逐键检查四件事：
## 1. manifest 登记了；
## 2. `PropKit.make_prop()` 取得到网格；
## 3. 取到的**就是**管线产的 GLB；
## 4. 原点符合 §4.2 的接触面约定（允许键表声明的埋入深度）。
##
## 第 3 条最要紧：`make_prop()` 是**两级**取网格——查不到 `AssetLibrary` 就回退
## 程序化网格。所以「取得到」本身证明不了管线接管了，
## 回退能取到恰恰是接缝没接上的表现。
func _test_generated_props() -> void:
	var keys: Array[String] = ["cabin", "cabin_windows", "supply_shed", "generator",
		"target", "signpost", "tent", "lantern_post", "lantern_glass", "woodpile",
		"barrel", "crate", "radio", "campfire_stones", "campfire_logs", "grass_tuft"]
	var missing: Array[String] = []
	var no_mesh: Array[String] = []
	var not_generated: Array[String] = []
	var bad_origin: Array[String] = []

	var sinks := _ground_sink_map()
	for key in keys:
		if not AssetLibrary.has_asset(StringName(key)):
			missing.append(key)
			continue
		var generated := AssetLibrary.mesh_for(StringName(key))
		var mesh := PropKit.make_prop(StringName(key))
		if mesh == null:
			no_mesh.append(key)
			continue
		if generated != null and mesh != generated:
			not_generated.append(key)
			continue
		var aabb := mesh.get_aabb()
		var allowed: float = maxf(0.05, float(sinks.get(key, 0.0)))
		if aabb.position.y < -allowed:
			bad_origin.append("%s(min.y=%.3f)" % [key, aabb.position.y])

	_assert(missing.is_empty(),
		"16 个道具键都已进 manifest（缺：%s）" % ", ".join(missing))
	_assert(no_mesh.is_empty(),
		"16 个道具键运行时都能取到网格（取不到：%s）" % ", ".join(no_mesh))
	_assert(not_generated.is_empty(),
		"16 个道具键取到的都是管线产的 GLB，不是程序化回退（回退了：%s）" % ", ".join(not_generated))
	_assert(bad_origin.is_empty(),
		"16 个道具键的原点都符合 §4.2 接触面约定（不贴地：%s）" % ", ".join(bad_origin))


## 键表契约里的「允许埋入深度」：键 -> 米。
##
## 少数资产的造型就是下半截埋进土里（营火石圈），
## 键表里逐键声明了允许埋多深，检查器与这里用的是同一份数据。
func _ground_sink_map() -> Dictionary:
	var result: Dictionary = {}
	var path := "res://tests/fixtures/asset_table.json"
	if not FileAccess.file_exists(path):
		return result
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not (parsed is Dictionary):
		return result
	for entry in (parsed as Dictionary).get("assets", []):
		if not (entry is Dictionary):
			continue
		var info := entry as Dictionary
		result[str(info.get("key", ""))] = float(info.get("ground_sink_m", 0.0))
	return result


## M3-3 的退出条件：§4.1 的 13 个植被键**全部**由管线产出并被运行时装载。
##
## 逐键检查三件事：manifest 登记了、运行时取得到、原点贴地且有实际高度。
## 少一个键就说明还有资产停在 staging 里没发布。
func _test_generated_vegetation(world: ChunkedWorld) -> void:
	var keys := ["pine_0", "pine_1", "pine_2", "pine_3", "pine_4",
		"birch_0", "birch_1", "snag", "log", "stump", "rock", "shrub", "grass"]
	var missing: Array[String] = []
	var bad_origin: Array[String] = []
	var no_mesh: Array[String] = []

	for key in keys:
		if not AssetLibrary.has_asset(StringName(key)):
			missing.append(key)
			continue
		var mesh := world.mesh_for(StringName(key))
		if mesh == null:
			no_mesh.append(key)
			continue
		var aabb := mesh.get_aabb()
		# 原点约定：底面贴地。允许一点点的入土（草叶、岩石的底部会探进土里），
		# 但不能整体沉下去——那说明几何的竖直轴摆错了。
		if aabb.position.y < -0.05:
			bad_origin.append("%s(min.y=%.3f)" % [key, aabb.position.y])

	_assert(missing.is_empty(),
		"13 个植被键都已进 manifest（缺：%s）" % ", ".join(missing))
	_assert(no_mesh.is_empty(),
		"13 个植被键运行时都能取到网格（取不到：%s）" % ", ".join(no_mesh))
	_assert(bad_origin.is_empty(),
		"13 个植被键的原点都贴在地面（不贴地：%s）" % ", ".join(bad_origin))


# ------------------------------------------------------------------ 导入检查器
##
## 生成资产的导入检查器（docs/forest-pipeline-spec.md §8）。
##
## 两条断言，缺一不可：
##
## 1. **真产物必须过关** —— 管线出的 13 个植被键不该有 P0 / P1。
## 2. **坏夹具必须被抓住** —— 而且要抓住**全部 14 项**。
##
## 只断言「夹具报错了」是不够的：某一项检查要是因为一个笔误静默失效，
## 「检查器永远通过」和「检查器有效」就分不出来了——这正是 spec §8
## 那句警告的意思。所以这里逐项核对被触发的检查编号。
func _test_asset_validator() -> void:
	var real_result := AssetValidator.validate(
		"res://assets/generated/pine_valley/manifest.json",
		"res://../tools/forest_generator/presets/pine_valley.json",
	)
	var real_summary: Dictionary = real_result.get("summary", {})
	_assert(int(real_summary.get("P0", -1)) == 0,
		"真实产物的导入检查没有 P0")
	_assert(int(real_summary.get("P1", -1)) == 0,
		"真实产物的导入检查没有 P1")

	var bad_result := AssetValidator.validate(
		"res://tests/fixtures/asset_check_bad/manifest.json",
		"res://tests/fixtures/asset_check_bad/scene_spec.json",
	)
	_assert(not bool(bad_result.get("ok", true)),
		"坏夹具被导入检查判为不通过")

	var fired: Dictionary = {}
	for issue: Dictionary in bad_result.get("issues", []):
		fired[int(issue.get("check", 0))] = true
	var missing: Array[String] = []
	for check in range(1, 15):
		if not fired.has(check):
			missing.append(str(check))
	_assert(missing.is_empty(),
		"坏夹具触发了全部 14 项检查（没触发的：%s）" % ", ".join(missing))


# ------------------------------------------------------------------ 制作系统
##
## 制作闭环（docs/combat-and-progression.md §6、§8「一种制作配方」）：
## 材料不够不能做 → 够材料能做 → 材料扣掉、产物到手 → 事件发出。
## 外加一条：背包放不下产物时不能把材料吃掉。
func _test_crafting() -> void:
	var crafting := get_tree().get_first_node_in_group(&"crafting") as CraftingManager
	_assert(crafting != null, "制作系统已注册")
	if crafting == null:
		return

	var recipes := crafting.get_recipes()
	_assert(recipes.size() >= 1, "至少有一条制作配方（实际 %d 条）" % recipes.size())
	if recipes.is_empty():
		return

	# 材料不够时不能制作
	_inventory.remove_item(&"wood", 99)
	_inventory.remove_item(&"herb", 99)
	_inventory.remove_item(&"cord", 99)
	_assert(not crafting.can_craft(&"cord", _inventory), "没有木材时不能搓绳索")

	# 给足木材 → 能做
	_inventory.add_item(&"wood", 2)
	_assert(crafting.can_craft(&"cord", _inventory), "木材够时能搓绳索")

	var cord_before := _inventory.count_item(&"cord")
	var wood_before := _inventory.count_item(&"wood")
	var crafted_signal := {"count": 0, "item": &""}
	var on_crafted := func(recipe_id: StringName, output_item_id: StringName, amount: int) -> void:
		crafted_signal["count"] = int(crafted_signal["count"]) + 1
		crafted_signal["item"] = output_item_id
	EventBus.item_crafted.connect(on_crafted)

	_assert(crafting.craft(&"cord", _inventory), "搓绳索成功")
	_assert(_inventory.count_item(&"cord") == cord_before + 1, "绳索进了背包")
	_assert(_inventory.count_item(&"wood") == wood_before - 2, "木材被扣掉")
	_assert(int(crafted_signal["count"]) == 1, "制作事件已发出")
	_assert(StringName(crafted_signal["item"]) == &"cord", "制作事件带的是产物")

	# 复合配方：草药 + 绳索 → 急救包
	_inventory.add_item(&"herb", 2)
	_assert(crafting.can_craft(&"first_aid", _inventory), "材料齐了能做急救包")
	var aid_before := _inventory.count_item(&"first_aid")
	_assert(crafting.craft(&"first_aid", _inventory), "做急救包成功")
	_assert(_inventory.count_item(&"first_aid") == aid_before + 1, "急救包进了背包")
	_assert(_inventory.count_item(&"herb") == 0, "草药被扣光")
	_assert(_inventory.count_item(&"cord") == cord_before, "绳索被扣掉一个")

	EventBus.item_crafted.disconnect(on_crafted)

	# 背包放不下产物时：不能把材料吃掉
	_inventory.add_item(&"wood", 2)
	var wood_now := _inventory.count_item(&"wood")
	var cord_now := _inventory.count_item(&"cord")
	# 塞满背包（普通槽位 12 格）
	while _inventory.get_slots().size() < _inventory.capacity:
		_inventory.add_item(&"filler_%d" % _inventory.get_slots().size(), 1)
	var full := crafting.craft(&"cord", _inventory)
	if not full:
		_assert(_inventory.count_item(&"wood") == wood_now, "背包满时材料没有被吃掉")
		_assert(_inventory.count_item(&"cord") == cord_now, "背包满时没有产出")
	else:
		_assert(true, "背包满时仍能制作（绳索可叠加，占用已有槽位）")

	# 清理：把测试塞进去的填充物清掉，别影响后面的用例
	for slot in _inventory.get_slots():
		var item_id: StringName = slot["id"]
		if String(item_id).begins_with("filler_"):
			_inventory.remove_item(item_id, int(slot["amount"]))


# ------------------------------------------------------------------ 查找辅助


## 按 location_id 找区域触发器。
func _find_location(location_id: StringName) -> LocationTrigger:
	for node in get_tree().get_nodes_in_group(&"location_trigger"):
		var trigger := node as LocationTrigger
		if trigger != null and trigger.location_id == location_id:
			return trigger
	return null


## 按稳定 ID 找可交互物。
func _find_interactable_by_id(object_id: StringName) -> Interactable:
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as Interactable
		if interactable != null and interactable.stable_id == object_id:
			return interactable
	return null


## 找溪流水面。
func _find_creek_water() -> CreekWater:
	for node in get_tree().get_nodes_in_group(&"world_event_effect"):
		var water := node as CreekWater
		if water != null:
			return water
	return null


## 找「雾提前」的表现节点。
func _find_fog_creep() -> FogCreep:
	for node in get_tree().get_nodes_in_group(&"world_event_effect"):
		var fog := node as FogCreep
		if fog != null:
			return fog
	return null


## 找夜间发光植物带。
func _find_night_bloom() -> NightBloom:
	for node in get_tree().get_nodes_in_group(&"world_event_effect"):
		var bloom := node as NightBloom
		if bloom != null:
			return bloom
	return null


## 找「雾里的灯」的表现节点。
func _find_fog_lanterns() -> FogLanterns:
	for node in get_tree().get_nodes_in_group(&"world_event_effect"):
		var lanterns := node as FogLanterns
		if lanterns != null:
			return lanterns
	return null


## 消耗品：背包扣一件、效果落在玩家身上、面板能列出来。
##
## 这条链以前是断的：物品定义与初始数量都在，但 Inventory 没有 use_item，
## 急救包 / 口粮拿了用不了，「受伤 → 急救包」停在文档里。
func _test_item_use() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 存在（背包与死亡界面挂在它上面）")

	_assert(_inventory.get_definition(&"first_aid") != null, "急救包定义已加载")
	_assert(_inventory.can_use(&"first_aid"), "急救包可使用")
	_assert(not _inventory.can_use(&"bow"), "弓是工具，不能当消耗品使用")
	_assert(not _inventory.can_use(&"fuse"), "任务物品不可使用")

	# 急救包回血
	_player.health = 40.0
	var first_aid := _inventory.count_item(&"first_aid")
	_assert(first_aid > 0, "出发时带着急救包")
	_assert(_inventory.use_item(&"first_aid"), "急救包使用成功")
	_assert(is_equal_approx(_player.health, 80.0),
		"急救包回复 40 点生命（实际 %.1f）" % _player.health)
	_assert(_inventory.count_item(&"first_aid") == first_aid - 1, "使用后消耗一件")

	# 口粮回体力
	_player.stamina = 20.0
	var ration := _inventory.count_item(&"ration")
	_assert(_inventory.use_item(&"ration"), "口粮使用成功")
	_assert(_player.stamina > 20.0, "口粮恢复体力（实际 %.1f）" % _player.stamina)
	_assert(_inventory.count_item(&"ration") == ration - 1, "口粮消耗一件")

	# 备用电池补手电
	_player.flashlight_battery = 10.0
	var battery := _inventory.count_item(&"battery")
	_assert(_inventory.use_item(&"battery"), "备用电池使用成功")
	_assert(_player.flashlight_battery > 10.0,
		"电池补充手电电量（实际 %.1f）" % _player.flashlight_battery)
	_assert(_inventory.count_item(&"battery") == battery - 1, "电池消耗一件")

	# 库存清零后不能再使用
	_inventory.remove_item(&"first_aid", _inventory.count_item(&"first_aid"))
	_assert(not _inventory.use_item(&"first_aid"), "没有库存时不能使用")

	# 面板：Tab 打开后能列出物品，再按一次收起
	if hud != null:
		hud.toggle_inventory()
		_assert(hud.is_inventory_open(), "背包面板可打开")
		var label := hud.find_child("InventoryText", true, false) as Label
		_assert(label != null and not label.text.is_empty(), "背包面板列出了条目")
		hud.toggle_inventory()
		_assert(not hud.is_inventory_open(), "背包面板可关闭")


## 死亡闭环：倒下 → 界面弹出 → 重生后满血可操作。
##
## 以前 _on_died() 只做两件事（关控制、显示鼠标），没有界面也没有重生路径，
## 玩家 0 血后只能杀进程。
func _test_death_loop() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_player.apply_damage(9999.0)
	_assert(_player.is_dead, "致命伤害后进入死亡状态")
	_assert(not _player.is_control_enabled(), "死亡时禁用操作")
	_assert(is_equal_approx(_player.health, 0.0), "生命归零")
	if hud != null:
		_assert(hud.is_death_screen_open(), "死亡界面弹出")

	# 死亡后继续挨打不应再触发一轮信号（is_dead 守卫）
	_player.apply_damage(10.0)
	_assert(is_equal_approx(_player.health, 0.0), "死亡后不再扣血")

	if _main.has_method("_on_respawn_requested"):
		_main.call("_on_respawn_requested")
	_assert(not _player.is_dead, "重生后清除死亡状态")
	_assert(is_equal_approx(_player.health, _player.tuning.max_health), "重生后满血")
	_assert(_player.is_control_enabled(), "重生后恢复操作")
	if hud != null:
		_assert(not hud.is_death_screen_open(), "重生后关闭死亡界面")

	# **没歇过脚时回主营地**：据点那一套（检查点）不能改掉原来的行为。
	# 主营地的出生点在 (0, 0, 7.5)。
	_assert(GameState.get_last_camp() == &"",
		"没歇过脚时没有检查点")
	var camp_spawn := Vector2(0.0, 7.5)
	var landed := Vector2(_player.global_position.x, _player.global_position.z)
	_assert(landed.distance_to(camp_spawn) < 3.0,
		"没有检查点时重生回主营地（落在 %s）" % landed)


## 导航面板：指南针方位与纸地图。
##
## 指南针最容易写错的是正负号：Godot 里面向 -Z 是北，右转让 yaw 变负，
## 所以方位 = -yaw。这里用「面向东 = 90°」把它钉住。
func _test_navigation_panels() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 存在（地图与指南针挂在它上面）")
	if hud == null:
		return

	var original_yaw := _player.rotation.y
	_player.rotation.y = 0.0
	hud.update_compass()
	_assert(absf(hud.get_compass_bearing()) < 0.5,
		"面向北时方位 0°（实际 %.1f）" % hud.get_compass_bearing())

	# 面向东：右转 90°，yaw = -π/2
	_player.rotation.y = -PI / 2.0
	hud.update_compass()
	_assert(absf(hud.get_compass_bearing() - 90.0) < 0.5,
		"面向东时方位 90°（实际 %.1f）" % hud.get_compass_bearing())
	_player.rotation.y = original_yaw

	hud.set_compass_forced(true)
	_assert(hud.is_compass_visible(), "按住 C / 强制时显示指南针")
	hud.set_compass_forced(false)
	_assert(not hud.is_compass_visible(), "松开后收起指南针")

	hud.toggle_map()
	_assert(hud.is_map_open(), "地图可打开")
	var names := hud.get_map_landmark_names()
	_assert(names.has("林间营地"), "地图标出营地")
	_assert(names.has("溪谷") and names.has("北侧山脊"), "地图标出溪谷与主山脊")
	var discovered := GameState.is_location_discovered(&"ranger_camp")
	_assert(names.has("猎人营地遗址") == discovered,
		"隐藏地点按发现状态决定是否上图（已发现=%s）" % discovered)
	hud.toggle_map()
	_assert(not hud.is_map_open(), "地图可关闭")


## 画质档位：切档**真的改了引擎状态**，而且档位能落盘回读。
##
## 这条的意义在 M4 退出条件里：「最低配置达到 30 FPS」。
## **没有能调的档位，任何机器上都无从谈「最低配置」**——
## 所以档位系统本身就是那条退出条件的前提。
##
## 断言的是**引擎里的实际状态**（视口缩放、MSAA、太阳阴影、区块半径），
## 不是「管理器说自己切了」。
func _test_quality_tiers() -> void:
	var viewport := get_viewport()
	var ids := QualityManager.preset_ids()
	_assert(ids.size() >= 3, "三档画质都在（%d 档）" % ids.size())
	if ids.size() >= 3:
		_assert(ids[0] == &"low" and ids[1] == &"medium" and ids[2] == &"high",
			"档位按低 → 中 → 高排序")

	var sun := get_tree().get_first_node_in_group(&"sun") as DirectionalLight3D
	_assert(sun != null, "场景里有太阳（阴影旋钮要落在它身上）")
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	_assert(world != null, "场景里有分块世界（区块半径旋钮要落在它身上）")
	if sun == null or world == null:
		return

	var original := SettingsManager.quality_preset

	# --- 切到低档 ---
	_assert(QualityManager.apply_preset_id(&"low"), "能切到低档")
	await get_tree().process_frame
	_assert(is_equal_approx(viewport.scaling_3d_scale, 0.7),
		"低档：渲染分辨率缩到 0.7（实际 %.2f）" % viewport.scaling_3d_scale)
	_assert(viewport.msaa_3d == Viewport.MSAA_DISABLED, "低档：MSAA 关掉")
	_assert(not sun.shadow_enabled, "低档：阴影关掉")
	_assert(world.vegetation_radius_chunks == 1,
		"低档：植被半径缩到 1 圈（实际 %d）" % world.vegetation_radius_chunks)
	_assert(world.terrain_radius_chunks == 4,
		"低档：地形半径缩到 4 圈（实际 %d）" % world.terrain_radius_chunks)
	_assert(QualityManager.is_terrain_pending(),
		"低档的地形分段要下次启动生效，界面得提示")

	# --- 切回高档 ---
	_assert(QualityManager.apply_preset_id(&"high"), "能切回高档")
	await get_tree().process_frame
	_assert(is_equal_approx(viewport.scaling_3d_scale, 1.0), "高档：渲染分辨率回到 1.0")
	_assert(viewport.msaa_3d == Viewport.MSAA_8X, "高档：MSAA 回到 8x")
	_assert(sun.shadow_enabled, "高档：阴影开回来")
	_assert(world.vegetation_radius_chunks == 2, "高档：植被半径回到 2 圈")
	_assert(not QualityManager.is_terrain_pending(), "回到高档后没有待生效的地形分段")

	# --- 落盘回读 ---
	SettingsManager.set_quality_preset(&"medium")
	SettingsManager.quality_preset = &"low"  # 内存里改成别的，看读盘能不能纠正
	SettingsManager.load_settings()
	_assert(SettingsManager.quality_preset == &"medium", "画质档位能落盘并读回")
	_assert(SettingsManager.to_dict().has("quality_preset"), "设置字典里有画质档位")

	# --- 收尾：复原，别把下一轮跑歪 ---
	SettingsManager.set_quality_preset(original)
	QualityManager.apply_preset_id(original)


## 命中粒子（docs/archery-and-realism.md §4 P1-1）。
##
## 这一组断言五件事：
## 1. 每种材质都生成对应的效果（尘土 / 木屑 / 石屑 / 火花 / 水花 / 血雾）；
## 2. 效果是一次性的（放完就删），并且记着自己的材质；
## 3. 方向按材质分：尘土往上飘，火花朝来箭的方向飞回去；
## 4. 画质档位真的改变粒子数量——低档确实更少；
## 5. **真的射一箭**：命中木头时场上真的多出一个木屑效果。
##
## 第 5 条最要紧：直接调 `ImpactEffect.spawn` 的话，
## 「箭到底有没有接上粒子」这条线断了也不会有任何测试变红——
## 效果层自己跑得好好的，箭却不生成效果，测试照样全绿。
##
## **放在画质档位那一组后面**：这条用例要切档位，
## 紧挨着切，别把世界的区块半径搅在半路。
func _test_impact_particles() -> void:
	var host := _main
	if host == null:
		return

	var normal := Vector3(0.0, 0.0, -1.0)
	var incoming := Vector3(0.0, 0.0, 1.0)
	var origin := Vector3(0.0, 150.0, 0.0)

	# 1~3) 每种材质：生成、方向、一次性
	var expected_dirs := {
		ArrowProjectile.SURFACE_SOIL: Vector3.UP,
		ArrowProjectile.SURFACE_WOOD: normal,
		ArrowProjectile.SURFACE_STONE: normal,
		ArrowProjectile.SURFACE_METAL: -incoming,
		ArrowProjectile.SURFACE_WATER: Vector3.UP,
		ArrowProjectile.SURFACE_ENEMY: normal,
	}
	for key in expected_dirs:
		var surface: StringName = key
		var effect := ImpactEffect.spawn(surface, origin, normal, incoming, host)
		_assert(effect != null, "%s 能生成命中效果" % surface)
		if effect == null:
			continue
		_assert(effect.surface == surface, "%s 的效果记着自己的材质" % surface)
		_assert(effect.particle_amount > 0, "%s 的效果至少有一粒粒子" % surface)
		_assert(effect.is_in_group(ImpactEffect.GROUP), "%s 的效果进了分组" % surface)
		var expected: Vector3 = expected_dirs[surface]
		_assert(effect.emission_direction.dot(expected) > 0.99,
			"%s 的发射方向是 %s（实际 %s）" % [surface, expected, effect.emission_direction])
		var particles := effect.get_node_or_null("Particles") as CPUParticles3D
		_assert(particles != null, "%s 的效果带着粒子节点" % surface)
		if particles != null:
			_assert(particles.one_shot, "%s 的粒子是一次性的" % surface)
			_assert(particles.emitting, "%s 的粒子在放" % surface)
			_assert(particles.amount == effect.particle_amount,
				"%s 的粒子数与记录的一致（%d）" % [surface, particles.amount])
		effect.queue_free()
	await get_tree().process_frame

	# 4) 画质档位：低档的粒子确实更少。
	#
	# **这条是「低档省资源」在命中效果上的兑现**：不接档位的话，
	# 低档和高档的粒子一样多，「低档更便宜」就漏了这一块。
	var original := SettingsManager.quality_preset
	QualityManager.apply_preset_id(&"low")
	await get_tree().process_frame
	var low_effect := ImpactEffect.spawn(ArrowProjectile.SURFACE_WOOD, origin, normal, incoming, host)
	var low_amount := 0
	if low_effect != null:
		low_amount = low_effect.particle_amount
	QualityManager.apply_preset_id(&"high")
	await get_tree().process_frame
	var high_effect := ImpactEffect.spawn(ArrowProjectile.SURFACE_WOOD, origin, normal, incoming, host)
	var high_amount := 0
	if high_effect != null:
		high_amount = high_effect.particle_amount
	_assert(low_amount > 0 and high_amount > low_amount,
		"低档的粒子确实比高档少（低 %d / 高 %d）" % [low_amount, high_amount])
	SettingsManager.set_quality_preset(original)
	QualityManager.apply_preset_id(original)
	await get_tree().process_frame

	# 5) 端到端：真的射一箭，场上真的多出效果。
	for node in get_tree().get_nodes_in_group(ImpactEffect.GROUP):
		node.queue_free()
	await get_tree().process_frame
	var before := ImpactEffect.count_active(get_tree())
	var probe := await _probe_surface(ArrowProjectile.SURFACE_WOOD, Vector3(0.0, 150.0, 0.0))
	_assert(probe.get("seen", false), "射出的箭命中了木头")
	var after := ImpactEffect.count_active(get_tree())
	_assert(after > before,
		"命中木头后场上真的多出了命中效果（%d → %d）" % [before, after])
	var found_wood := false
	for node in get_tree().get_nodes_in_group(ImpactEffect.GROUP):
		var effect := node as ImpactEffect
		if effect != null and effect.surface == ArrowProjectile.SURFACE_WOOD:
			found_wood = true
	_assert(found_wood, "命中出来的效果是木头材质")

	# 6) 效果放完就删：不删的话，一场战斗下来会攒几百个粒子节点。
	#
	# 等待时间**从效果自己的计时器上读**，不写死数字——
	# 写死的话改了粒子寿命，这里就会变成一个「等错了时间还绿着」的假通过。
	var leak_check := ImpactEffect.spawn(ArrowProjectile.SURFACE_METAL, origin, normal, incoming, host)
	if leak_check != null:
		var timer := leak_check.get_node_or_null("FreeTimer") as Timer
		_assert(timer != null, "效果带着收摊用的计时器")
		if timer != null:
			_assert(timer.one_shot, "计时器是一次性的")
			await get_tree().create_timer(timer.wait_time + 0.4).timeout
			_assert(not is_instance_valid(leak_check), "效果放完就自己删掉了")


## 暂停与设置：Esc 打开菜单 → 游戏树真的暂停 → 设置写入并即时生效。
##
## 注意这些断言之间不能 await：树一暂停，任何等帧的测试都会卡住。
func _test_pause_and_settings() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 存在（暂停菜单挂在它上面）")
	if hud == null:
		return

	var original_sensitivity := SettingsManager.mouse_sensitivity
	var original_fov := SettingsManager.field_of_view

	hud.open_pause_menu()
	_assert(hud.is_pause_open(), "暂停菜单可打开")
	_assert(get_tree().paused, "打开暂停菜单会暂停游戏树")

	hud.open_settings()
	_assert(hud.is_settings_open(), "设置页可打开")

	SettingsManager.set_mouse_sensitivity(0.003)
	_assert(absf(SettingsManager.mouse_sensitivity - 0.003) < 0.000001,
		"灵敏度写入设置")

	SettingsManager.set_field_of_view(90.0)
	_assert(absf(SettingsManager.field_of_view - 90.0) < 0.01, "视野写入设置")
	_assert(is_equal_approx(_player.camera.fov, 90.0),
		"视野即时应用到相机（实际 %.1f）" % _player.camera.fov)

	hud.close_settings()
	_assert(not hud.is_settings_open(), "设置页可关闭")

	hud.close_pause_menu()
	_assert(not get_tree().paused, "关闭暂停菜单后游戏继续")
	_assert(not hud.is_pause_open(), "暂停菜单已关闭")

	# 恢复现场：设置会写进 user://settings.cfg，别把测试值留给下一轮
	SettingsManager.set_mouse_sensitivity(original_sensitivity)
	SettingsManager.set_field_of_view(original_fov)


## 守林站谜题链：三处勘测 → 校准无线电 → 拿到录音。
##
## 这条链把四套系统串起来：交互契约（勘测桩 / 设备）、任务事件匹配、
## 稳定 ID 持久化（GameState.changed_objects）、地图探索解锁。
func _test_ranger_station() -> void:
	var station := get_tree().get_first_node_in_group(&"ranger_station")
	_assert(station != null, "守林站已加载")
	if station == null:
		return

	var wanted := [&"survey_north", &"survey_east", &"survey_south", &"ranger_radio"]
	var found := {}
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as Interactable
		if interactable == null or not wanted.has(interactable.stable_id):
			continue
		found[interactable.stable_id] = interactable
	for id: StringName in wanted:
		_assert(found.has(id), "守林站有交互物 %s" % id)
	if found.size() < wanted.size():
		return

	var radio := found[&"ranger_radio"] as DeviceInteractable
	_assert(radio != null, "无线电是可修复设备")
	if radio == null:
		return
	_assert(not radio.is_repaired(), "无线电初始未修复")
	_assert(radio.get_prompt(_player).contains("还差"), "未勘测时提示还差地标")

	# 前置不满足时修复必须被挡住，不能靠「先点设备」跳过勘测
	radio.interact(_player)
	_assert(not radio.is_repaired(), "没勘测完不能修复无线电")

	# 正常情况下由进入站点触发；这里直接启动，避免依赖玩家走位
	_quest_manager.start_quest(&"ranger_station_signal")
	var state := _quest_manager.get_state(&"ranger_station_signal")
	_assert(state != null, "守林站任务已注册并启动")
	if state == null:
		return
	_assert(state.current_stage == 0, "任务从勘测阶段开始")

	for id: StringName in [&"survey_north", &"survey_east", &"survey_south"]:
		found[id].interact(_player)
	_assert(GameState.has_changed(&"survey_north"), "勘测记录写入 GameState（稳定 ID）")
	_assert(state.current_stage == 1,
		"三处勘测后进入校准阶段（实际 %d）" % state.current_stage)
	_assert(not radio.get_prompt(_player).contains("还差"), "勘测后提示不再缺地标")

	var recording_before := _inventory.count_item(&"ranger_recording")
	radio.interact(_player)
	_assert(radio.is_repaired(), "前置齐全后无线电修复成功")
	_assert(_inventory.count_item(&"ranger_recording") == recording_before + 1,
		"修复后拿到守林员录音")
	_assert(_quest_manager.is_quest_completed(&"ranger_station_signal"),
		"拿到录音后任务完成")

	# 地图：站点要走过去一次才上图
	if not GameState.is_location_discovered(&"ranger_station"):
		GameState.mark_location_discovered(&"ranger_station")
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		hud.toggle_map()
		_assert(hud.get_map_landmark_names().has("废弃守林站"),
			"发现后守林站出现在地图上")
		hud.toggle_map()


## 生态区、区域门槛、岭上的信号装置与快速旅行（M5 第一章）。
##
## 这一组断言的是「世界真的分成了两区，而且门真的会关」：
## - 区表铺满世界：玩家不会走进「没有区」的地方；
## - 雾林在装置修好之前进不去，而且**有世界内反馈**（不是隐形墙）；
## - 装置修好后旗标置上、雾林开放；
## - 快速旅行能把玩家送到去过的据点，没去过的不给送。
func _test_world_regions() -> void:
	# --- 区表 ---
	var fog_forest := RegionMap.by_id(&"fog_forest")
	_assert(fog_forest != null, "区表里有雾林")
	if fog_forest == null:
		return
	var pine_valley := RegionMap.by_id(&"pine_valley")
	_assert(pine_valley != null, "区表里有松木林")
	_assert(RegionMap.region_at_z(-450.0) == fog_forest, "z=-450 落在雾林")
	_assert(RegionMap.region_at_z(0.0) == pine_valley, "z=0 落在松木林")
	_assert(RegionMap.region_at_z(-1000.0) == null, "世界之外没有区")

	# --- 门槛 ---
	var flag := fog_forest.gate_flag
	_assert(fog_forest.is_gated(), "雾林有门槛")
	_assert(not fog_forest.gate_message.is_empty(), "雾林门槛有世界内反馈文案")
	GameState.set_flag(flag, false)
	_assert(not RegionGate.is_open(fog_forest), "旗标没置上时雾林是关的")
	_assert(RegionGate.is_open(pine_valley), "松木林没有门槛，永远开着")

	# --- 岭上的装置 ---
	var device: DeviceInteractable = null
	var reflector_pickup: PickupInteractable = null
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as Interactable
		if interactable == null:
			continue
		if interactable is DeviceInteractable and interactable.device_id == &"ridge_signal_device":
			device = interactable as DeviceInteractable
		elif interactable is PickupInteractable and interactable.stable_id == &"station_reflector":
			reflector_pickup = interactable as PickupInteractable

	_assert(device != null, "岭上有信号装置")
	_assert(reflector_pickup != null, "守林站有反射板可拾取")
	if device == null:
		return
	_assert(not device.is_repaired(), "装置初始未修复")
	_assert(device.required_item_id == &"reflector_plate", "装置需要反射板")
	_assert(device.sets_world_flag == flag, "装置修好后置上雾林旗标")

	# 没有板子时修不了：不能靠「先点装置」跳过取板子这一步。
	device.interact(_player)
	_assert(not device.is_repaired(), "没有反射板时装置修不了")
	_assert(device.get_prompt(_player).contains("还缺"), "缺板子时提示还缺反射板")

	# --- 任务链 ---
	_quest_manager.start_quest(&"ridge_signal_device")
	var state := _quest_manager.get_state(&"ridge_signal_device")
	_assert(state != null, "岭上任务已注册并启动")
	if state == null:
		return
	_assert(state.current_stage == 0, "岭上任务从取反射板开始")

	if reflector_pickup != null:
		reflector_pickup.interact(_player)
	_assert(_inventory.count_item(&"reflector_plate") >= 1, "拿到反射板")
	_assert(state.current_stage == 1,
		"拿到反射板后进入装装置阶段（实际 %d）" % state.current_stage)

	device.interact(_player)
	_assert(device.is_repaired(), "有反射板时装置修复成功")
	_assert(GameState.get_flag(flag, false), "装置修好后置上雾林旗标")
	_assert(RegionGate.is_open(fog_forest), "旗标置上后雾林开放")
	_assert(state.current_stage == 2,
		"装置修好后进入回营地阶段（实际 %d）" % state.current_stage)

	# --- 门槛真的会挡住人，而且给理由 ---
	await _test_region_gate_blocks(flag)

	# --- 能见度上限归天气控制器所有 ---
	#
	# 这里量的是**区域上限**自己的语义，所以用 `baseline_without_event()`：
	# 「雾提前」事件结束后还有一段把能见度往回抬的动画，
	# 那段时间里 `effective_baseline()` 本来就该低于天气基准——
	# 拿它来断言「上限撤掉后回到天气基准」会随机变红。
	# 事件的效果由上面「雾提前让能见度下降」那条断言管。
	var weather := get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
	_assert(weather != null, "天气控制器已加载")
	if weather != null:
		weather.set_visibility_cap(fog_forest.visibility_cap)
		_assert(is_equal_approx(weather.baseline_without_event(), fog_forest.visibility_cap),
			"区域上限压住基准能见度")
		weather.set_visibility_cap(0.0)
		_assert(is_equal_approx(weather.baseline_without_event(), weather.weather_baseline()),
			"撤掉上限后回到天气自己的基准")

	# --- 区域威胁倍率 ---
	_assert(RegionThreatSpawner.extra_count(1.0) == 0, "倍率 1.0 的区不多刷怪")
	_assert(RegionThreatSpawner.extra_count(1.8) == 2, "倍率 1.8 的区多刷 2 只")

	# --- 植被密度受区域上限约束 ---
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world != null and world.field != null:
		var density := world.field.vegetation_density(0.0, -450.0)
		_assert(density <= fog_forest.vegetation_density + 0.001,
			"雾林里的植被密度不超过该区上限（%.3f ≤ %.3f）" % [
				density, fog_forest.vegetation_density
			])

	# --- 快速旅行 ---
	await _test_fast_travel()


## 雾林没开放时，玩家走不进去，而且知道自己为什么进不去。
func _test_region_gate_blocks(flag: StringName) -> void:
	var region_system := get_tree().get_first_node_in_group(&"region_system") as RegionSystem
	_assert(region_system != null, "区域系统已加载")
	if region_system == null:
		return

	var saved := _player.global_position
	GameState.set_flag(flag, false)
	_player.global_position = Vector3(saved.x, saved.y, -430.0)
	_player.velocity = Vector3.ZERO

	for _i in range(12):
		await get_tree().process_frame
		if _player.global_position.z > -400.0:
			break

	_assert(_player.global_position.z > -400.0,
		"雾林没开放时玩家被挡在边界内侧（z=%.1f）" % _player.global_position.z)

	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		_assert(hud.get_notice_text().length() > 0, "被挡住时 HUD 上有提示")
		var message := RegionMap.by_id(&"fog_forest").gate_message
		_assert(hud.get_notice_text().contains(message),
			"提示里说明了为什么进不去")

	_player.global_position = saved
	_player.velocity = Vector3.ZERO
	GameState.set_flag(flag, true)


## 雾林那一章「别把灯关掉」的**触发**：走进雾林这一区，章节就起头。
##
## **为什么单独一条用例盯触发**：这一章的起点是「一片林子」而不是「一个地点」。
## 接线错在信号上（听的是 `location_entered` 而不是 `region_changed`）时，
## 章节要么永远不开始，要么在玩家已经走远之后才开始——
## 两种都很难从画面上看出来，所以这里从**还没进过雾林**的状态走一遍真实路径。
##
## **必须排在别的雾林用例前面**：那些用例早把玩家搬进雾林了，
## 那样「章节还没启动」这句就没法验了。
func _test_fog_never_out_trigger() -> void:
	_assert(_quest_manager.get_definition(&"fog_never_out") != null,
		"雾林那一章「别把灯关掉」已注册")
	_assert(_quest_manager.get_state(&"fog_never_out") == null,
		"还没走进雾林，章节没有启动（它不自动开始）")

	var saved_position := _player.global_position
	var saved_velocity := _player.velocity

	# 走真实路径：把玩家挪进雾林，让区域系统自己判出进区、自己发信号。
	# **不伪造 region_changed**——那样测的是「我发个信号，监听者会不会动」。
	await _move_to_region(Vector3(-30.0, 0.0, -420.0), &"fog_forest")

	var state := _quest_manager.get_state(&"fog_never_out")
	_assert(state != null, "走进雾林 → 章节起头")
	if state != null:
		_assert(state.current_stage == 0,
			"章节从「去取灯油」开始（实际第 %d 阶段）" % state.current_stage)
		_assert(not state.is_objective_completed(&"take_lamp_oil"),
			"刚进雾林时还没拿到灯油")

	# 复原现场：后面的用例对「玩家现在在哪一区」有前提
	# （比如声景用例一上来就断言「当前区不带专属分区」）。
	_player.global_position = saved_position
	_player.velocity = saved_velocity
	for _i in range(30):
		await get_tree().process_frame



## 雾林的专属声景：区 → 音频分区 → 声景开关。
##
## **走真实路径**：把玩家挪进雾林，让区域系统自己判断进区、自己转发信号，
## 音频层自己换分区——不伪造信号。
## （伪造 `EventBus.region_changed` 测出来的是「我发个信号，监听者会不会动」，
## 不是「玩家走进雾林，雾林的声音真的会响起来」。后者才是玩家遇到的事。）
func _test_fog_forest_soundscape() -> void:
	var audio := get_tree().get_first_node_in_group(&"world_audio") as WorldAudio
	_assert(audio != null, "WorldAudio 已挂载")
	if audio == null:
		return

	var fog_forest := RegionMap.by_id(&"fog_forest")
	var pine_valley := RegionMap.by_id(&"pine_valley")
	_assert(fog_forest != null, "区表里有雾林")
	_assert(pine_valley != null, "区表里有松木林")
	if fog_forest == null or pine_valley == null:
		return

	# --- 静态接线：区指向的分区必须真的在 ---
	_assert(fog_forest.audio_zone == &"fog_forest", "雾林带着自己的音频分区")
	_assert(pine_valley.audio_zone == &"", "松木林没有专属音频分区（用全局层）")
	_assert(audio.zone_exists(&"fog_forest"), "雾林的音频分区被加载了")
	var fog_layers := audio.zone_layer_ids(&"fog_forest")
	_assert(fog_layers.has(&"fog_drone"), "雾林分区有底噪层")
	_assert(fog_layers.has(&"fog_call"), "雾林分区有异常声响层")
	for layer_id in [&"fog_drone", &"fog_call"]:
		_assert(audio.layer_has_source(layer_id), "层 %s 有音源" % layer_id)
		_assert(audio.layer_loops(layer_id), "层 %s 的素材在循环" % layer_id)

	# --- 玩家在松木林：这一区不带分区，所以没有专属声景 ---
	_assert(audio.active_region_zones().is_empty(),
		"松木林没有专属声景（当前区不带分区）")

	var region_system := get_tree().get_first_node_in_group(&"region_system") as RegionSystem
	_assert(region_system != null, "区域系统已加载")
	if region_system == null:
		return

	# 能见度上限从 420 m 压到 70 m 要走将近 4 秒。
	# **那一段动画与声景无关，却会把「上限还没退干净」的状态漏给后面的断言**，
	# 所以这里把过渡速度拉满，让它一帧之内走完。
	var saved_blend := region_system.blend_speed
	region_system.blend_speed = 100000.0

	var saved_position := _player.global_position
	var saved_velocity := _player.velocity

	# --- 走进雾林 ---
	_player.global_position = Vector3(saved_position.x, saved_position.y, -430.0)
	_player.velocity = Vector3.ZERO
	for _i in range(30):
		await get_tree().process_frame
		if audio.active_region_zones().has(&"fog_forest"):
			break

	_assert(audio.active_region_zones().has(&"fog_forest"),
		"走进雾林 → 声景换成雾林那套")
	_assert(audio.layer_wants_audio(&"fog_drone"), "雾林底噪开始响")
	_assert(audio.layer_wants_audio(&"fog_call"), "雾林的异常声响开始响")
	var fog_gain := audio.zone_gain_db(&"fog_forest")
	_assert(fog_gain < 0.0, "雾林分区把全局层压低（%.1f dB）" % fog_gain)
	_assert(is_equal_approx(audio.layer_target_db(&"wind_forest"),
			audio.layer_base_db(&"wind_forest") + fog_gain),
		"雾林里全局层被压低 %.1f dB" % fog_gain)

	# --- 走出雾林 ---
	_player.global_position = saved_position
	_player.velocity = saved_velocity
	for _i in range(60):
		await get_tree().process_frame
		if audio.active_region_zones().is_empty():
			break

	_assert(audio.active_region_zones().is_empty(), "走出雾林 → 专属声景关掉")
	_assert(not audio.layer_wants_audio(&"fog_drone"), "走出雾林 → 雾林底噪不再响")
	_assert(not audio.layer_wants_audio(&"fog_call"), "走出雾林 → 异常声响不再响")

	region_system.blend_speed = saved_blend


## 雾林的地标与资源点：区里有内容了。
##
## 雾林原先「只有规则，没有内容」——能见度、植被、威胁倍率都有，
## 但地标与资源点都是空的（docs/open-world-design.md §2.2 那张表）。
## 这一条查的是那些内容**真的在世界里、真的能用**。
##
## **走真实路径**：把玩家挪到地点上，让触发器自己判定「到了」——
## 不直接调 `_discover()`，那样测的是「我调一下方法会不会有反应」，
## 不是「玩家走到那儿，地点会不会被发现」。
func _test_fog_forest_sites() -> void:
	var sites := get_tree().get_first_node_in_group(&"region_sites") as RegionSites
	_assert(sites != null, "地点系统已加载")
	if sites == null:
		return

	# --- 表里的地点都变成了世界里的地点 ---
	var all := sites.all_sites()
	_assert(all.size() > 0, "地点系统读到了地点")
	var fog_sites := sites.sites_in_region(&"fog_forest")
	_assert(fog_sites.size() == all.size(),
		"所有地点都在雾林（表里 %d 个，雾林里 %d 个）" % [all.size(), fog_sites.size()])

	# 每条地点都要落在雾林那条 z 带里（z ∈ [-512, -400]）：
	# 摆在松木林里的地点，玩家在雾林里永远找不到。
	for site in all:
		_assert(site.z >= -512.0 and site.z < -400.0,
			"地点 %s 在雾林那条带子里（z=%.1f）" % [site.id, site.z])
		_assert(RegionMap.region_at_z(site.z) == RegionMap.by_id(&"fog_forest"),
			"地点 %s 按坐标查也在雾林" % site.id)

	# **地点必须贴在真实地形高度上**。
	#
	# 这一条是有来历的：地点节点曾经在分块世界还没进分组时就建造，
	# 于是拿不到地形高度，全部被摆在 y=0——
	# 道具半截陷进地里，而「四周空旷地」的掩体判定跟着错，
	# 连带把**别的用例**（射箭打林狼）搞红了。
	# 症状出现在另一处，根因在这里，所以这条断言钉在这个点上。
	var world := _find_world()
	for site in all:
		var holder := _find_site_holder(site.id)
		if holder == null:
			continue
		var ground := world.height_at(site.x, site.z) if world != null else 0.0
		_assert(absf(holder.global_position.y - ground) < 0.5,
			"地点 %s 贴在地形上（y=%.2f，地形 %.2f）" % [
				site.id, holder.global_position.y, ground
			])

	# 地标与资源点各有各的东西：地标有发现文案，资源点有产出。
	var landmark: RegionSite = null
	var resource: RegionSite = null
	for site in all:
		if landmark == null and site.is_landmark():
			landmark = site
		if resource == null and site.is_resource():
			resource = site
	_assert(landmark != null, "有地标")
	_assert(resource != null, "有资源点")
	if landmark == null or resource == null:
		return
	_assert(not landmark.discovery_text.is_empty(), "地标 %s 有发现文案" % landmark.id)
	_assert(not resource.item_id.is_empty(), "资源点 %s 有产出" % resource.id)
	_assert(resource.amount > 0, "资源点 %s 的产出数量为正" % resource.id)

	# --- 地标：走到上面就被发现 ---
	var saved_position := _player.global_position
	var saved_velocity := _player.velocity

	_assert(not GameState.is_location_discovered(landmark.id),
		"走之前 %s 还没被发现" % landmark.id)
	_player.global_position = Vector3(
		landmark.x, _ground_height(landmark.x, landmark.z), landmark.z
	)
	_player.velocity = Vector3.ZERO
	for _i in range(20):
		await get_tree().physics_frame
		if GameState.is_location_discovered(landmark.id):
			break

	_assert(GameState.is_location_discovered(landmark.id),
		"走到地标 %s 上 → 被发现" % landmark.id)

	# --- 地标上了地图（位置从地点读，不抄一份坐标）---
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		hud.toggle_map()
		await get_tree().process_frame
		var names := hud.get_map_landmark_names()
		_assert(names.has(landmark.display_name),
			"发现的地标 %s 上了地图" % landmark.display_name)
		hud.toggle_map()
		await get_tree().process_frame

	# --- 资源点：采一次就采走，采第二次没有 ---
	var inventory := _player.get_node_or_null("Inventory") as Inventory
	if inventory == null:
		_inventory = get_tree().get_first_node_in_group(&"inventory") as Inventory
		inventory = _inventory
	var herb_before := 0
	if inventory != null:
		herb_before = inventory.count_item(resource.item_id)

	var pickup := _find_pickup(resource.id)
	_assert(pickup != null, "资源点 %s 在世界里有一个采集点" % resource.id)
	if pickup != null:
		_assert(pickup.can_interact(_player), "采集点一开始可以采")
		pickup.interact(_player)
		if inventory != null:
			_assert(inventory.count_item(resource.item_id) == herb_before + resource.amount,
				"采到了 %d 个 %s" % [resource.amount, resource.item_id])
		_assert(not pickup.can_interact(_player), "采过之后采点不能再采")

	_player.global_position = saved_position
	_player.velocity = saved_velocity


## 雾林的安全据点：能歇脚、上了地图、成了落脚点、倒下后能回到这儿。
##
## **据点比地标多两件事**，两件都要验：
## 1. 能休息（回血与体力），并且**记下检查点**；
## 2. 倒下后重生**回到这儿**，而不是三百米外的主营地。
##
## 没有第 2 条，雾林里死了还是被送回老远的主营地——
## 那儿就不能叫「据点」，只是一堆能生火的木头。
func _test_fog_forest_camp() -> void:
	var sites := get_tree().get_first_node_in_group(&"region_sites") as RegionSites
	if sites == null:
		return

	var camp: RegionSite = null
	for site in sites.all_sites():
		if site.is_camp():
			camp = site
			break
	_assert(camp != null, "雾林有安全据点")
	if camp == null:
		return

	var holder := _find_site_holder(camp.id)
	_assert(holder != null, "据点 %s 在世界里" % camp.id)
	if holder == null:
		return

	# 柴棚是房子：周围要登记清林区，否则树会从檐下穿过去。
	# 而「贴着地形」那条断言只量高度，穿模它管不着。
	var world := _find_world()
	if world != null:
		_assert(world.in_clearance(Vector2(camp.x, camp.z)),
			"据点 %s 周围登记了清林区" % camp.id)

	# --- 营火在这儿，而且认得清自己是谁的 ---
	var campfire := _find_campfire(camp.id)
	_assert(campfire != null, "据点 %s 有营火" % camp.id)
	if campfire == null:
		return
	_assert(campfire.camp_id == camp.id, "营火记的是据点自己的 id")
	_assert(campfire.get_prompt(_player) == camp.rest_prompt,
		"营火的提示语来自表（%s）" % camp.rest_prompt)

	# 这一条用例会改玩家位置、生命与检查点。
	# **必须复原**：否则后面的用例（比如死亡重生）会被送到雾林里去，
	# 症状会落在毫不相干的地方。
	var saved_position := _player.global_position
	var saved_velocity := _player.velocity
	var saved_health := _player.health
	var saved_stamina := _player.stamina
	var saved_camp := GameState.get_last_camp()

	# --- 走到据点上 → 被发现 ---
	_player.global_position = Vector3(camp.x, _ground_height(camp.x, camp.z), camp.z)
	_player.velocity = Vector3.ZERO
	for _i in range(20):
		await get_tree().physics_frame
		if GameState.is_location_discovered(camp.id):
			break
	_assert(GameState.is_location_discovered(camp.id), "走到据点 %s 上 → 被发现" % camp.id)

	# --- 上了地图，而且画成「落脚点」而不是普通地标 ---
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		hud.toggle_map()
		await get_tree().process_frame
		var on_map := false
		var map_kind := ""
		for entry in hud.get_map_landmark_entries():
			if StringName(entry.get("id", "")) == camp.id:
				on_map = true
				map_kind = String(entry.get("kind", ""))
		_assert(on_map, "据点 %s 上了地图" % camp.display_name)
		_assert(map_kind == "safe",
			"据点在地图上画成落脚点（kind=%s）" % map_kind)
		hud.toggle_map()
		await get_tree().process_frame

	# --- 歇脚：回血、回体力、记下检查点 ---
	_player.health = 30.0
	_player.stamina = 5.0
	campfire.interact(_player)
	_assert(is_equal_approx(_player.health, _player.tuning.max_health),
		"在据点歇脚回满血（实际 %.1f）" % _player.health)
	_assert(is_equal_approx(_player.stamina, _player.tuning.max_stamina),
		"在据点歇脚回满体力（实际 %.1f）" % _player.stamina)
	_assert(GameState.get_last_camp() == camp.id,
		"歇脚后检查点记成了据点自己（%s）" % GameState.get_last_camp())

	# --- 倒下后回到这儿 ---
	# 走真实路径：Main 读检查点 → SpawnManager 按 id 找出生点。
	_player.global_position = Vector3(0.0, _ground_height(0.0, 0.0), 0.0)
	if _main.has_method("_on_respawn_requested"):
		_main.call("_on_respawn_requested")
	var spawn := holder.get_node_or_null("SpawnPoint") as Node3D
	_assert(spawn != null, "据点有出生点标记")
	if spawn != null:
		var distance := _player.global_position.distance_to(spawn.global_position)
		_assert(distance < 3.0, "倒下重生回到据点（离出生点 %.1f m）" % distance)

	# --- 复原 ---
	if saved_camp == &"":
		GameState.clear_last_camp()
	else:
		GameState.set_last_camp(saved_camp)
	_player.global_position = saved_position
	_player.velocity = saved_velocity
	_player.health = saved_health
	_player.stamina = saved_stamina


## 雾林自己的世界事件：夜里在雾林，北去的路旁亮起一串灯。
##
## **它验的是三件事**，三件都是「世界事件」这件事本身的性质：
## 1. 条件读的是**生态区**（RegionSystem 判的「片」），
##    不是某个地点触发器（那些「点」）——白天不亮，站在松木林里也不亮；
## 2. 灯链在**世界里站得住**：每一盏都落在雾林那条 z 带里、都贴在地形上；
## 3. 灯链**收在灯龛前**：一串灯指的不是「那边」，是「那儿」。
##
## 第 2、3 条是这一轮最容易静默失效的两处：灯全掉在雾林外面、
## 或者灯链的尽头是片空地——事件照样「点亮」，玩家跟过去什么也找不到。
func _test_fog_lanterns() -> void:
	var manager := get_tree().get_first_node_in_group(&"world_event_manager") as WorldEventManager
	_assert(manager != null, "世界事件管理器已挂载")
	if manager == null:
		return
	var lanterns := _find_fog_lanterns()
	_assert(lanterns != null, "场景里有「雾里的灯」表现节点")
	if lanterns == null:
		return
	var region_system := get_tree().get_first_node_in_group(&"region_system") as RegionSystem
	_assert(region_system != null, "区域系统已加载")
	if region_system == null:
		return
	var time_node := get_tree().get_first_node_in_group(&"time_of_day") as TimeOfDay
	_assert(time_node != null, "昼夜系统已加载")
	if time_node == null:
		return

	var saved_position := _player.global_position
	var saved_velocity := _player.velocity
	var was_locked := time_node.time_locked
	var was_minutes := time_node.locked_minutes

	# 先把事件收干净，再验「点亮 / 熄灭」。
	#
	# 前面的用例把玩家在雾林里放了好一阵子，那时如果刚好是夜里，
	# 管理器会**自然**把这条事件拉起来——那是它该做的事。
	# 用例要验的是切换，不是「它有没有自己起来」（后者由条件断言管）。
	time_node.time_locked = true
	time_node.locked_minutes = 12.0 * 60.0
	time_node.set_minutes(12.0 * 60.0)
	await _move_to_region(Vector3(0.0, 0.0, 8.0), &"pine_valley")
	if lanterns.is_lit():
		manager.force_end(&"fog_lanterns", &"test")
		for _i in range(180):
			await get_tree().process_frame
			if not lanterns.is_lit():
				break
	_assert(not lanterns.is_lit(), "事件之外灯链是暗的")

	# 时间锁在夜里：不锁的话 TimeOfDay 每帧把 GameState 的时间写回自己的循环值。
	time_node.locked_minutes = 22.0 * 60.0
	time_node.set_minutes(22.0 * 60.0)

	# 把玩家挪进雾林，让区域系统自己判断（不伪造 region_changed）。
	await _move_to_region(Vector3(-140.0, 0.0, -480.0), &"fog_forest")
	_assert(region_system.current_region() != null
			and region_system.current_region().id == &"fog_forest",
		"玩家真的在雾林里（区域系统自己判的）")
	_assert(manager.conditions_met_for(&"fog_lanterns"),
		"夜里在雾林 → 满足「雾里的灯」")

	# 白天不亮。
	time_node.locked_minutes = 12.0 * 60.0
	time_node.set_minutes(12.0 * 60.0)
	_assert(not manager.conditions_met_for(&"fog_lanterns"), "白天不满足「雾里的灯」")
	time_node.locked_minutes = 22.0 * 60.0
	time_node.set_minutes(22.0 * 60.0)

	# 同样是夜里，站在松木林里不满足：它只发生在雾林。
	await _move_to_region(Vector3(0.0, 0.0, 8.0), &"pine_valley")
	_assert(not manager.conditions_met_for(&"fog_lanterns"),
		"夜里在松木林不满足「雾里的灯」（它读的是生态区，不是全图）")
	await _move_to_region(Vector3(-140.0, 0.0, -480.0), &"fog_forest")

	# --- 点亮 ---
	# 从这两行起不再断言「它是暗的」：玩家现在夜里站在雾林里，
	# 管理器随时可能把事件自然拉起来——那是对的，断言它暗着才是错的。
	manager.force_start(&"fog_lanterns")
	for _i in range(120):
		await get_tree().process_frame
		if lanterns.is_lit():
			break
	_assert(lanterns.is_lit(), "事件点亮了灯链")

	# --- 灯链站在世界里 ---
	var world := _find_world()
	var positions := lanterns.light_positions()
	_assert(positions.size() >= 10, "灯链上有若干盏灯（%d 盏）" % positions.size())
	var fog_forest := RegionMap.by_id(&"fog_forest")
	var outside := 0
	var floating := 0
	for position in positions:
		if RegionMap.region_at_z(position.z) != fog_forest:
			outside += 1
		if world != null and absf(position.y - world.height_at(position.x, position.z)) > 0.05:
			floating += 1
	_assert(outside == 0, "灯链全部落在雾林那一条带子里（越界 %d 盏）" % outside)
	_assert(floating == 0, "灯链全部贴在地形上（悬空 %d 盏）" % floating)

	# 灯与灯之间要清出来：雾林密得视线只有十几米，树会把一串灯切成碎段——
	# 玩家看得见一盏，看不见「一串」。这条量的是**路**，不是灯。
	if world != null and positions.size() >= 2:
		var a := Vector2(positions[0].x, positions[0].z)
		var b := Vector2(positions[1].x, positions[1].z)
		_assert(world.in_clearance((a + b) * 0.5),
			"两盏灯之间清出来了（灯链才连得起来，不是散点）")

	# --- 灯链的尽头是灯龛 ---
	var niche := get_tree().get_first_node_in_group(&"lamp_niche") as LampNiche
	_assert(niche != null, "场景里有北界灯龛")
	if niche != null:
		var end := lanterns.path_end()
		var niche_xz := Vector2(niche.global_position.x, niche.global_position.z)
		_assert(end.distance_to(niche_xz) < 20.0,
			"灯链收在灯龛前（尽头离灯龛 %.1f m）" % end.distance_to(niche_xz))
	# 起点在岭隘口：灯链从玩家进雾林的那条路开始，不是从林子中间冒出来。
	_assert(absf(lanterns.path_start().y - (-400.0)) < 15.0,
		"灯链从岭隘口（雾林南界）开始（z=%.1f）" % lanterns.path_start().y)

	# --- 事件结束就暗下去 ---
	#
	# 先把时间拨回白天再结束事件：这条事件**没有冷却**（它不是一个稀有事件，
	# 是这条路入夜之后的样子），所以只要条件还成立，管理器会在下一个求值周期
	# 把它重新拉起来——那样就测不到「结束之后熄灭」了。
	time_node.locked_minutes = 12.0 * 60.0
	time_node.set_minutes(12.0 * 60.0)
	manager.force_end(&"fog_lanterns")
	_assert(is_zero_approx(lanterns.target_glow()), "事件结束后灯链开始暗下去")
	# **等的是时间，不是帧数**：淡出是按秒走的（1.2 强度/秒，
	# 从 3.6 淡到 0 要三秒），而 headless 下一帧可能只有几毫秒——
	# 按 180 帧来等，在跑得快的机器上根本不够，灯还没淡完就断言「熄灭了」。
	var deadline := Time.get_ticks_msec() + 8000
	while Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
		if not lanterns.is_lit():
			break
	_assert(not lanterns.is_lit(), "事件结束后灯链熄灭")

	# 复原现场。
	_player.global_position = saved_position
	_player.velocity = saved_velocity
	time_node.time_locked = was_locked
	time_node.locked_minutes = was_minutes


## 过度狩猎：这一区杀得越多，常驻的狼越多。
##
## **走真实路径**：把玩家挪进雾林，等刷怪器自己刷出狼，
## 再一只只打死——账是刷怪器记的，不是测试替它写的。
## 狼刚刷出来时离玩家 40～70 m，还没发现玩家，所以这一轮不会打起来。
##
## **为什么单独一条用例**：过度狩猎改写的正是「这一区该多刷几只」，
## 而「清掉狼窝之后这一区不再多刷怪」那条断言看的是同一个数。
## 所以这条必须自己把现场复原干净——否则症状会落在好几层之外。
func _test_overhunting() -> void:
	var spawner := get_tree().get_first_node_in_group(&"region_threat_spawner") as RegionThreatSpawner
	_assert(spawner != null, "区域威胁刷怪器已挂载")
	if spawner == null:
		return
	var fog_forest := RegionMap.by_id(&"fog_forest")
	_assert(fog_forest != null, "区表里有雾林")
	if fog_forest == null:
		return

	# **从干净的账开始**：前面的用例可能已经杀过狼。
	var saved_kills := GameState.hunt_kills.duplicate(true)
	GameState.hunt_kills.clear()
	var saved_position := _player.global_position
	var saved_velocity := _player.velocity
	var saved_health := _player.health

	await _move_to_region(Vector3(-140.0, 0.0, -480.0), &"fog_forest")

	# --- 把刷出来的狼冻住 ---
	#
	# 狼会追着玩家跑，也会咬（一下 10 点）。这条用例要跑好几秒
	# （等刷怪器补狼得等完一整个检查周期），玩家站在雾林里一动不动，
	# 狼迟早扑上来——**咬死了也一样要命**：死亡界面留在场上，
	# 后面的用例里 `toggle_map()` 直接早退，地图断言全红，
	# 而那条用例跟这里一点关系都没有。
	# 冻住它们的物理：照样打得死（`apply_damage` 是方法调用），只是不会扑上来。
	_freeze_spawned_wolves()

	# 等刷怪器刷出狼。
	for _i in range(240):
		await get_tree().process_frame
		_freeze_spawned_wolves()
		if spawner.spawned_count() >= 2:
			break
	_assert(spawner.spawned_count() >= 2,
		"雾林里刷出了狼（实际 %d 只）" % spawner.spawned_count())

	_assert(RegionThreatSpawner.hunt_extra(&"fog_forest") == 0,
		"还没杀够，额外狼为 0")
	_assert(spawner.effective_extra(fog_forest) == 2,
		"常态下雾林多刷 2 只（威胁倍率 1.8）")

	# 一只只打死，直到越过门槛。
	var killed := 0
	for _round in range(12):
		var wolves := _spawned_wolves()
		if wolves.is_empty():
			# 刷怪器每 2 秒补一次，等它补上再打下一轮。
			for _i in range(150):
				await get_tree().process_frame
				_freeze_spawned_wolves()
				if not _spawned_wolves().is_empty():
					break
			wolves = _spawned_wolves()
		for wolf in wolves:
			wolf.apply_damage(99999.0)
			killed += 1
		for _i in range(3):
			await get_tree().process_frame
		if killed >= RegionThreatSpawner.HUNT_THRESHOLD:
			break

	_assert(killed >= RegionThreatSpawner.HUNT_THRESHOLD,
		"打死了够数的狼（实际 %d 只）" % killed)
	_assert(int(GameState.hunt_kills.get(&"fog_forest", 0)) == killed,
		"这一区的账记在世界里")
	_assert(RegionThreatSpawner.hunt_extra(&"fog_forest") >= 1,
		"杀够了 → 这一区多出来的狼")
	_assert(spawner.effective_extra(fog_forest) >= 3,
		"这一区因此多刷狼（实际 %d 只）" % spawner.effective_extra(fog_forest))

	# 反馈：森林有反应，而且说得出话。
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		_assert(hud.get_notice_text().contains("狼比往常多"),
			"过度狩猎时给玩家一句提示（实际「%s」）" % hud.get_notice_text())

	# --- 这笔账要能存回来 ---
	#
	# **走真正的存档路径**（JSON 往返）：存档是 `JSON.stringify` 出来的，
	# 键会变成字符串——不回转成 StringName 的话，查询就落空了
	# （`hunt_kills` 是**有类型**的字典，键不是 StringName 直接报错）。
	var json := JSON.stringify(GameState.to_dict())
	var restored: Dictionary = JSON.parse_string(json)
	GameState.hunt_kills.clear()
	GameState.from_dict(restored)
	_assert(int(GameState.hunt_kills.get(&"fog_forest", 0)) == killed,
		"这笔账进存档：JSON 存回去再读回来还在")
	# 旧存档里没有这一段：按「没杀过」处理，不能让读档失败。
	var legacy: Dictionary = GameState.to_dict()
	legacy.erase("hunt_kills")
	GameState.from_dict(legacy)
	_assert(GameState.hunt_kills.is_empty(),
		"旧存档缺这一段时按「没杀过」处理")

	# --- 复原现场 ---
	#
	# **必须复原**：账不清掉的话，后面的用例会看到「多刷几只」，
	# 而「清掉狼窝之后这一区不再多刷怪」那条断言就红了——
	# 症状落在离原因好几层的地方。
	#
	# **狼也要解冻**：它们是刷怪器刷出来的，下一条用例还要跟它们打交道。
	_unfreeze_spawned_wolves()
	GameState.hunt_kills.clear()
	for key in saved_kills:
		GameState.hunt_kills[StringName(key)] = int(saved_kills[key])
	_player.health = saved_health
	_player.global_position = saved_position
	_player.velocity = saved_velocity
	# **玩家必须还活着**：死了会留下死亡界面，而死亡界面一开，
	# 后面用例里的 `toggle_map()` 直接早退——那条断言红得毫无道理。
	var alive_at_end := not _player.is_dead
	if not alive_at_end:
		# 复原要**连界面一起收**：死亡界面挂在 HUD 上，
		# 只把玩家复活、界面留着，地图就再也开不了（见 `_place_player`）。
		_player.revive()
		if hud != null and hud.is_death_screen_open():
			hud.hide_death_screen()
	_assert(alive_at_end,
		"这条用例结束时玩家还活着（死了的话死亡界面会挡住后面的用例）")


## 由刷怪器刷出来的、还活着的狼。
func _spawned_wolves() -> Array[EnemyBase]:
	var wolves: Array[EnemyBase] = []
	for node in get_tree().get_nodes_in_group(RegionThreatSpawner.SPAWNED_GROUP):
		var enemy := node as EnemyBase
		if enemy != null and enemy.is_alive():
			wolves.append(enemy)
	return wolves


## 把刷怪器刷出来的狼冻住：不会追、不会咬，但照样能打死。
##
## **为什么要冻**：狼会追着玩家跑、也会咬。这条用例要跑好几秒
## （等刷怪器补狼得等完一整个检查周期），玩家站在雾林里一动不动，
## 狼迟早扑上来——**咬死了也一样要命**：死亡界面留在场上，
## 后面的用例里 `toggle_map()` 直接早退，地图断言全红。
##
## 冻的是物理，不是「死亡」：`apply_damage` 是方法调用，照样能打死、
## 照样发 `died`，账照样记得上。
func _freeze_spawned_wolves() -> void:
	for wolf in _spawned_wolves():
		if wolf.is_physics_processing():
			wolf.set_physics_process(false)


## 把冻住的狼放回去。
func _unfreeze_spawned_wolves() -> void:
	for node in get_tree().get_nodes_in_group(RegionThreatSpawner.SPAWNED_GROUP):
		var enemy := node as EnemyBase
		if enemy == null or not enemy.is_alive():
			continue
		enemy.set_physics_process(true)


## 雾林的敌人据点：雾里的狼窝。
##
## 验的是「清理据点」这条闭环——它是**世界事实**，不是任务：
## ① 三只狼都倒下 → 清理标记置上（进存档）、补给箱打开、这一区不再多刷怪；
## ② 只倒下两只不算清；③ 读档回来狼窝还是清的（据点自己记着）。
##
## **为什么「只清一只就安全」那条也要验**：清点的是「一开始有几只」，
## 不是「现在还剩几只」。写成后者的话，死到只剩最后一只时
## `alive_count() == 0` 与 `_pack.size()` 的关系会骗过「全清」判定。
func _test_wolf_den() -> void:
	var den := get_tree().get_first_node_in_group(&"enemy_outpost") as WolfDen
	_assert(den != null, "雾林里有敌人据点（雾里的狼窝）")
	if den == null:
		return

	var fog_forest := RegionMap.by_id(&"fog_forest")
	_assert(RegionMap.region_at_z(den.global_position.z) == fog_forest,
		"狼窝在雾林那条带子里（z=%.1f）" % den.global_position.z)
	_assert(den.region_id() == &"fog_forest", "狼窝自己报的区也是雾林（从坐标查，不另存一份）")

	var world := _find_world()
	if world != null:
		var ground := world.height_at(den.global_position.x, den.global_position.z)
		_assert(absf(den.global_position.y - ground) < 0.5,
			"狼窝贴在地形上（y=%.2f，地形 %.2f）" % [den.global_position.y, ground])
		_assert(world.in_clearance(Vector2(den.global_position.x, den.global_position.z)),
			"狼窝周围登记了清林区（狼窝不是长在草丛里的）")

	# --- 一开始：三只狼都在、窝没被清、补给拿不到、这一区还多刷 2 只 ---
	_assert(den.pack_size() >= 3, "窝里有三只狼（实际 %d）" % den.pack_size())
	_assert(den.alive_count() == den.pack_size(), "一开始狼都还在")
	_assert(not den.is_cleared(), "一开始狼窝没被清")
	_assert(not den.cache_enabled(), "清之前补给箱拿不到")
	_assert(not GameState.get_flag(WolfDen.CLEARED_FLAG), "清之前没有清理标记")

	var spawner := get_tree().get_first_node_in_group(&"region_threat_spawner") as RegionThreatSpawner
	_assert(spawner != null, "区域威胁刷怪器已加载")
	if spawner != null:
		_assert(spawner.effective_extra(fog_forest) == 2,
			"清之前雾林多刷 2 只（实际 %d）" % spawner.effective_extra(fog_forest))

	var wolves := den.wolves()
	if wolves.size() < 3:
		_fail("狼窝里的狼不够三只，后面的清理断言没法验")
		return

	# --- 只清掉两只：还不算清 ---
	wolves[0].apply_damage(99999.0)
	wolves[1].apply_damage(99999.0)
	for _i in range(5):
		await get_tree().process_frame
	_assert(den.alive_count() == 1, "倒了两只还剩一只（实际 %d）" % den.alive_count())
	_assert(not den.is_cleared(), "只清掉两只不算清理")

	# --- 三只都倒下：清理 ---
	wolves[2].apply_damage(99999.0)
	for _i in range(10):
		await get_tree().process_frame
	_assert(den.is_cleared(), "三只都倒下 → 狼窝被清理")
	_assert(GameState.get_flag(WolfDen.CLEARED_FLAG), "清理标记置上（进存档）")
	_assert(den.cache_enabled(), "清理之后补给箱能拿了")
	if spawner != null:
		_assert(spawner.effective_extra(fog_forest) == 0,
			"清理之后雾林不再多刷怪（实际 %d）" % spawner.effective_extra(fog_forest))
		var pine_valley := RegionMap.by_id(&"pine_valley")
		_assert(spawner.effective_extra(pine_valley) == 0, "松木林本来就不多刷怪")

	# --- 拿补给：狼牙只拿一次 ---
	var fang := _find_pickup(&"fog_den_cache_fang")
	_assert(fang != null, "窝口的补给箱里有狼牙")
	if fang != null:
		_assert(_inventory.can_add(&"wolf_fang", 1), "背包放得下狼牙")
		_assert(fang.can_interact(_player), "清完之后狼牙能拿")
		fang.interact(_player)
		_assert(_inventory.count_item(&"wolf_fang") == 1, "拿到狼牙")
		_assert(not fang.can_interact(_player), "狼牙只拿一次")

	# --- 读档回来还是清的 ---
	#
	# 敌人的状态整体还不入档（作者摆的敌人读档会复活），
	# 所以「狼窝清过」只能由据点自己记着。新起一个狼窝节点：
	# 它一 `_ready` 就该读到标记、把窝里的狼收掉、把补给箱打开。
	var scene := load("res://scenes/world/wolf_den.tscn") as PackedScene
	_assert(scene != null, "狼窝场景加载得起来")
	if scene != null and world != null:
		var reloaded := scene.instantiate() as WolfDen
		reloaded.position = den.position
		world.add_child(reloaded)
		for _i in range(6):
			await get_tree().process_frame
		_assert(reloaded.is_cleared(), "读档回来狼窝还是清的")
		_assert(reloaded.alive_count() == 0, "读档回来窝里的狼不在了")
		_assert(reloaded.cache_enabled(), "读档回来补给箱是开着的")
		reloaded.queue_free()
		await get_tree().process_frame


## 西坡的碎石沟：通往雾林的**第二条路线**。
##
## 验的是这条路从表到世界是通的：
## ① 路线表里雾林至少有两条路线（设计要求 §2：每个区至少两条）；
## ② 沟真的挖进了地形（拿同一份高度场「挖」与「不挖」各算一遍，比差值——
##    光看两次采样是说不准的，地形噪声能差好几米）；
## ③ 倒木真的横在关口上，绞盘没有绳索就用不了；
## ④ 绳索到手 → 绞盘拖开倒木 → 旗标置上 → 这条路由关变开；
## ⑤ **理由的优先级**：区还没开时说区的（岭上的装置没响），
##    区开了才说路的（倒木太粗）——两件事说反了，玩家会白折腾。
func _test_west_gully() -> void:
	var gully := get_tree().get_first_node_in_group(&"west_gully") as WestGully
	_assert(gully != null, "世界里有西坡的碎石沟")
	if gully == null:
		return

	var route := RouteMap.by_id(&"west_gully")
	_assert(route != null, "路线表里有西坡的碎石沟")
	if route == null:
		return

	# --- ① 雾林至少两条路线 ---
	var fog_routes := RouteMap.routes_of(&"fog_forest")
	_assert(fog_routes.size() >= 2,
		"雾林至少有两条路线（实际 %d 条）" % fog_routes.size())

	# --- ② 沟真的挖进了地形 ---
	var world := _find_world()
	var gate := route.gate_point()
	if world != null and world.field != null:
		# 同一份高度场算两遍：一遍挖、一遍不挖。
		# 差值才是这条沟挖了多深——地形有噪声，
		# 拿两次普通采样相减，差的是噪声不是沟。
		var plain := TerrainField.new(world.field.world_seed, world.field.world_size)
		plain.apply_route_carve = false
		var carved := world.field.height_at(gate.x, gate.y)
		var uncarved := plain.height_at(gate.x, gate.y)
		_assert(carved < uncarved - 1.0,
			"沟口真的挖下去了（挖过的 %.2f m，没挖的 %.2f m）" % [carved, uncarved])
		_assert(absf(carved - gully.global_position.y) < 0.5,
			"碎石沟贴在挖出来的地形上（沟 %.2f，地形 %.2f）" % [
				gully.global_position.y, carved])

	# --- 关口认得出是哪条路 ---
	var found := RouteMap.route_at(gate.x, gate.y)
	_assert(found != null and found.id == &"west_gully",
		"关口落在碎石沟的走廊里（查到的是 %s）" % [
			found.id if found != null else &"无"])

	# --- ③ 倒木与绞盘 ---
	var jam := gully.props.get_node_or_null("LogJam") as Node3D
	_assert(jam != null, "沟口有挡路的倒木")

	# 背包里的绳索先清掉：这条用例要验「没有绳索时拖不动」。
	# （前面的制作用例搓过绳索，背包里是有的。）
	var cord_before := _inventory.count_item(&"cord")
	while _inventory.count_item(&"cord") > 0:
		_inventory.remove_item(&"cord", 1)

	var winch := _find_interactable_by_id(&"west_gully_winch") as DeviceInteractable
	_assert(winch != null, "沟口有一台绞盘")
	if winch == null:
		return
	_assert(winch.required_item_id == &"cord", "绞盘要的是绳索")

	# --- ⑤ 理由的优先级（先把两个旗标都还原成「没开」）---
	var region_was_open := GameState.get_flag(&"fog_forest_open", false)
	var route_was_open := GameState.get_flag(&"west_gully_open", false)
	GameState.set_flag(&"fog_forest_open", false)
	GameState.set_flag(&"west_gully_open", false)
	var saved_position := _player.global_position
	var hud := _main.get_node_or_null("UI") as HUD
	var region_system := get_tree().get_first_node_in_group(&"region_system") as RegionSystem

	# 站在关口南侧（松木林那一边），离关口几米。
	await _place_player(gate.x, gate.y + 3.0)
	for _i in range(4):
		await get_tree().process_frame
	if hud != null:
		_assert(not hud.get_notice_text().contains(route.gate_message),
			"区还没开时不提路的理由（现在提示的是「%s」）" % hud.get_notice_text())

	# 往北撞边界：这次该说区的理由。
	#
	# **提示有两秒的节流**：上一条提示还挂着的时候再来一条，会被节流吞掉，
	# 于是量到的还是上一次的文字——「区没开时说的是区的理由」就会量到狼窝那条。
	# 测试要量「这次说的是哪一条理由」，先把节流清掉。
	if region_system != null:
		region_system.reset_notice_throttle()
	await _place_player(gate.x, gate.y - 3.0)
	for _i in range(6):
		await get_tree().process_frame
	if hud != null:
		var region_message := RegionMap.by_id(&"fog_forest").gate_message
		_assert(hud.get_notice_text().contains(region_message),
			"区没开时说的是区的理由（现在提示的是「%s」）" % hud.get_notice_text())
		_assert(_player.global_position.z > gate.y - 3.0,
			"区没开时被挡在边界外")

	# --- ④ 区开了、路还关着：这才是路的理由该出场的时候 ---
	#
	# **这一步必须排在用绞盘之前**：绞盘一用，旗标置上，路就开了，
	# 「路还关着」这个前提没了，`RouteGate.is_open` 直接返回 true，
	# 后面的断言就再也量不到路的理由了。
	GameState.set_flag(&"fog_forest_open", true)
	await _place_player(gate.x, gate.y + 3.0)
	if region_system != null:
		region_system.reset_notice_throttle()
	for _i in range(6):
		await get_tree().process_frame
	if hud != null:
		_assert(hud.get_notice_text().contains(route.gate_message),
			"区开了、路还关着时说的是路的理由（现在提示的是「%s」）" % hud.get_notice_text())

	# --- ③ 没有绳索：绞盘用不了 ---
	var prompt := winch.get_prompt(_player)
	_assert(prompt.contains("绳索"),
		"绞盘的提示里说缺什么（实际「%s」）" % prompt)
	winch.interact(_player)
	_assert(not GameState.get_flag(&"west_gully_open"),
		"没有绳索时绞盘拖不动倒木")
	if jam != null:
		_assert(_collision_enabled(jam), "没有绳索时倒木还挡在路上")

	# --- ④ 有绳索：拖开 ---
	_inventory.add_item(&"cord", 1)
	winch.interact(_player)
	_assert(GameState.get_flag(&"west_gully_open"),
		"拖开倒木后旗标置上（世界事实，进存档）")
	_assert(_inventory.count_item(&"cord") == 0, "绳索被绞盘吃掉了")
	_assert(RouteGate.is_open(route), "这条路线现在开着")
	await get_tree().process_frame
	if jam != null:
		_assert(not _collision_enabled(jam), "倒木被挪开了（碰撞也关掉了）")

	# 旗标进存档。
	var flags: Variant = GameState.to_dict().get("world_flags", {})
	_assert(flags is Dictionary and (flags as Dictionary).has(&"west_gully_open"),
		"拖开倒木的旗标进了存档")

	# --- 复原现场 ---
	_player.global_position = saved_position
	GameState.set_flag(&"fog_forest_open", region_was_open)
	GameState.set_flag(&"west_gully_open", route_was_open)
	if cord_before > 0:
		_inventory.add_item(&"cord", cord_before)


## 探索工具：望远镜与相机（docs/game-design.md §4.2）。
##
## **要验的不是「按了键有反应」，而是三条性质**：
## 1. **看得见才谈得上记**：距离、角度、遮挡三条判据缺一不可；
## 2. **记录 ≠ 发现**：记下只是地图上多一个点，
##    不开门槛、不发奖励、不把任何地点变成「已发现」；
## 3. **记录进存档**：读档回来那个点还在图上。
func _test_exploration_tools() -> void:
	var binoculars := get_tree().get_first_node_in_group(&"binoculars") as Binoculars
	var recorder := get_tree().get_first_node_in_group(&"field_recorder") as FieldRecorder
	_assert(binoculars != null, "望远镜已装上")
	_assert(recorder != null, "相机已装上")
	if binoculars == null or recorder == null:
		return

	var saved_position := _player.global_position
	var saved_rotation := _player.rotation
	var saved_pitch := _player.head.rotation.x

	# --- ① 举起望远镜：视野收窄、慢下来、切第一人称 ---
	var base_fov := _player.camera.fov
	_player.capture_mouse()
	Input.action_press("binocular")
	for _i in range(30):
		await get_tree().process_frame
	_assert(binoculars.is_raised(),
		"按住 Z，望远镜举起来了（%s）" % binoculars.blocking_reason())
	_assert(_player.camera.fov < base_fov - 10.0,
		"举望远镜视野收窄（%.1f → %.1f）" % [base_fov, _player.camera.fov])
	_assert(not _player.is_third_person(),
		"举望远镜切第一人称（窄视野下第三人称的角色会占满屏幕）")
	_assert(_player.look_sensitivity_scale < 0.9,
		"举望远镜鼠标变慢（实际 %.2f）" % _player.look_sensitivity_scale)
	_assert(_player.observation_speed_scale < 0.9,
		"举望远镜脚步变慢（实际 %.2f）" % _player.observation_speed_scale)

	# --- ② 放下望远镜：视野要还回去 ---
	Input.action_release("binocular")
	for _i in range(30):
		await get_tree().process_frame
	_assert(not binoculars.is_raised(), "松开 Z，望远镜放下了")
	_assert(absf(_player.camera.fov - base_fov) < 1.0,
		"放下望远镜视野回到基准（%.1f，基准 %.1f）" % [_player.camera.fov, base_fov])
	# **灵敏度也得还回去**：视野恢复了、手却还是 0.30 倍，
	# 玩家会以为游戏卡了——而这个症状和「望远镜没放下」长得一模一样。
	_assert(is_equal_approx(_player.look_sensitivity_scale, 1.0),
		"放下望远镜鼠标灵敏度回到基准（实际 %.2f）" % _player.look_sensitivity_scale)

	# --- ③ 记一个远处看得见的地标 ---
	var target := _find_recordable(&"west_gully")
	_assert(target != null, "西坡的碎石沟是可记录地标")
	if target == null:
		return

	var viewpoint := _viewpoint_for(target, recorder)
	_assert(viewpoint != Vector2.ZERO, "找得到能看见碎石沟的机位")
	if viewpoint == Vector2.ZERO:
		return

	# 记录之前的状态：记录既不该改「发现」，也不该开门槛。
	var discovered_before := GameState.is_location_discovered(&"fog_den")
	var gate_before := GameState.get_flag(&"west_gully_open", false)

	await _stand_and_look(viewpoint, target.focus_point())
	Input.action_press("binocular")
	for _i in range(30):
		await get_tree().process_frame
	_assert(binoculars.is_raised(), "在机位上望远镜举得起来")

	var picked := recorder.pick_target()
	_assert(picked != null and picked.record_id == &"west_gully",
		"准星对着碎石沟时取景框里是它（实际 %s）" % [
			String(picked.record_id) if picked != null else "无"])

	Input.action_press("record")
	for _i in range(4):
		await get_tree().process_frame
	Input.action_release("record")

	_assert(target.is_recorded(), "按快门把碎石沟记下来了")
	_assert(GameState.get_flag(&"recorded_west_gully", false),
		"记录的旗标写进了世界旗标")
	_assert(GameState.is_location_discovered(&"fog_den") == discovered_before,
		"记录不等于发现：没有把任何地点变成「已发现」")
	_assert(GameState.get_flag(&"west_gully_open", false) == gate_before,
		"记录不等于开门：那条路还是关着的")

	# --- ④ 记录要进存档 ---
	var flags: Variant = GameState.to_dict().get("world_flags", {})
	_assert(flags is Dictionary and (flags as Dictionary).has(&"recorded_west_gully"),
		"记录进存档（世界旗标里有它）")

	# --- ⑤ 地图上多一个「记下的」点 ---
	var hud := _main.get_node_or_null("UI") as HUD
	if hud != null:
		# **先确保地图是关着的**：`toggle_map()` 是开关，不是「打开」。
		# 若前一个用例把地图留开着，这里就变成「关地图」，
		# 拿到的还是上一次的旧条目——症状是「点少了」，
		# 而真正的原因是开关状态，隔了好几层。
		if hud.is_map_open():
			hud.toggle_map()
		hud.toggle_map()
		await get_tree().process_frame
		_assert(hud.is_map_open(), "地图打开了（打不开的话下面那条只会说「0 个」，看不出原因）")
		var recorded := 0
		var recorded_pos := Vector2.ZERO
		var recorded_matched := false
		for entry in hud.get_map_landmark_entries():
			if String(entry.get("kind", "")) != "recorded":
				continue
			recorded += 1
			# **按 id 认领那一个**：存档里可能还记着别处（上一轮跑出来的），
			# 拿「最后一个记下的点」来对位置，对上的可能是另一个地标。
			if StringName(entry.get("id", "")) == target.record_id:
				recorded_pos = entry.get("pos", Vector2.ZERO)
				recorded_matched = true
		_assert(recorded >= 1, "地图上多了一个「记下的」点（实际 %d 个）" % recorded)
		# **位置得是从节点读的**（坐标只有这一份）：
		# 抄一份坐标的话，地图上迟早会出现一个不存在的地标，
		# 而那时没有任何报错会响——地标还在，只是跑到别处去了。
		var node_xz := Vector2(target.global_position.x, target.global_position.z)
		_assert(recorded_matched and recorded_pos.distance_to(node_xz) < 1.0,
			"地图上的记号位置是从节点读的（差 %.1f m）" % recorded_pos.distance_to(node_xz))
		hud.toggle_map()
		await get_tree().process_frame

	# --- ⑥ 太近的不给记 ---
	Input.action_press("binocular")
	for _i in range(20):
		await get_tree().process_frame
	var close_spot := Vector2(target.global_position.x, target.global_position.z)
	await _stand_and_look(close_spot + Vector2(0.0, 12.0), target.focus_point())
	for _i in range(4):
		await get_tree().process_frame
	_assert(recorder.pick_target() == null,
		"站得太近不给记（走过去就发现了，记它没意义）")
	Input.action_release("binocular")

	# --- ⑦ 不在准星里不给记 ---
	Input.action_press("binocular")
	for _i in range(20):
		await get_tree().process_frame
	await _stand_and_look(viewpoint, target.focus_point())
	# 转过身去：背对着地标。
	_player.rotation.y += PI
	for _i in range(4):
		await get_tree().process_frame
	_assert(recorder.pick_target() == null,
		"背对着地标时取景框里没有它")
	Input.action_release("binocular")
	for _i in range(10):
		await get_tree().process_frame

	# --- ⑧ 视线被地形挡住的不给记 ---
	# **用合成的两点来量**：拿真实地形去构造「被挡住」的局面很脆，
	# 而这里要验的是判定本身——山挡住了就是挡住了。
	var world := _find_world()
	if world != null and world.field != null:
		var buried := Vector3(0.0, world.field.height_at(0.0, 0.0) - 5.0, 0.0)
		var above := Vector3(0.0, world.field.height_at(0.0, 0.0) + 40.0, 0.0)
		_assert(recorder.terrain_blocks(buried, above),
			"视线被山挡住时判为挡住")
		_assert(not recorder.terrain_blocks(above, above + Vector3(0.0, -1.0, 0.0)),
			"空中的两点之间没有遮挡")

	# --- 复原现场 ---
	Input.action_release("binocular")
	Input.action_release("record")
	_player.global_position = saved_position
	_player.rotation = saved_rotation
	_player.head.rotation.x = saved_pitch
	_player.release_mouse()


## 按稳定 ID 找可记录地标。
func _find_recordable(record_id: StringName) -> FieldRecordable:
	for node in get_tree().get_nodes_in_group(FieldRecordable.GROUP):
		var recordable := node as FieldRecordable
		if recordable != null and recordable.record_id == record_id:
			return recordable
	return null


## 找一个能看见某个地标的机位（世界 XZ）。
##
## **为什么要找而不是写死一个坐标**：地形是程序化生成的，
## 写死的机位换个种子就会被山挡住——
## 那样断言会随机变红，而红的原因不是功能坏了。
## 这里沿八个方向、三个距离挨个试，取第一个视线通的。
func _viewpoint_for(target: FieldRecordable, recorder: FieldRecorder) -> Vector2:
	var focus := target.focus_point()
	var base := Vector2(target.global_position.x, target.global_position.z)
	var distances: Array[float] = [45.0, 70.0, 100.0]
	for distance in distances:
		for step in 8:
			var angle := TAU * float(step) / 8.0
			var spot := base + Vector2(cos(angle), sin(angle)) * distance
			var origin := Vector3(spot.x, _ground_height(spot.x, spot.y) + 1.62, spot.y)
			if not recorder.terrain_blocks(origin, focus):
				return spot
	return Vector2.ZERO


## 把玩家挪到某处，并等脚下的地建好。
##
## **为什么必须等**：区块的碰撞是流式建起来的。
## 传送过去的那一刻，脚底下可能还没有地面——玩家会先掉下去，
## 摔出一身跌落伤害。雾林那一带落差大，摔十几米就够死一次：
## 那条用例会因为「摔死了」而变红，而红的原因跟它要验的东西毫无关系。
##
## **摔出来的伤要还原**：这些用例不验战斗，
## 让上一次传送的余波把它们变成红的不划算。
func _place_player(x: float, z: float) -> void:
	var world := _find_world()
	var ground := 0.0
	if world != null:
		ground = world.height_at(x, z)
	_player.global_position = Vector3(x, ground + 0.8, z)
	_player.velocity = Vector3.ZERO
	for _i in range(180):
		await get_tree().physics_frame
		if _player.is_on_floor() and absf(_player.global_position.y - ground) < 3.0:
			break
	_player.velocity = Vector3.ZERO
	if _player.is_dead:
		_player.revive()
		# **复活要连界面一起复原**：死亡界面挂在 HUD 上，
		# 而 HUD 的 `toggle_map()` 在死亡界面开着的时候会直接早退。
		# 只把玩家复活、界面留着，地图就再也开不了——
		# 症状会落在很远的地方（地图上少一个地标），跟真正的原因隔了好几层。
		var hud := _main.get_node_or_null("UI") as HUD
		if hud != null and hud.is_death_screen_open():
			hud.hide_death_screen()
	if _player.tuning != null:
		_player.health = _player.tuning.max_health
		_player.stamina = _player.tuning.max_stamina


## 把玩家挪到某处并转向某个世界坐标。
##
## **落地由 `_place_player` 负责**：直接写 `global_position` 会让玩家悬空，
## 掉下去摔出跌落伤害（见 `_place_player` 的说明）。
func _stand_and_look(spot: Vector2, look_at: Vector3) -> void:
	await _place_player(spot.x, spot.y)
	var to_target := look_at - _player.global_position
	var flat := Vector2(to_target.x, to_target.z)
	_player.rotation.y = atan2(-flat.x, -flat.y)
	if flat.length() > 0.01:
		_player.head.rotation.x = atan2(to_target.y, flat.length())
	for _i in range(4):
		await get_tree().process_frame


## 这个节点（或它的后代）里有没有还开着的碰撞体。
func _collision_enabled(node: Node) -> bool:
	for child in node.get_children():
		if child is CollisionObject3D:
			if (child as CollisionObject3D).collision_layer != 0:
				return true
		if _collision_enabled(child):
			return true
	return false


## 敌人状态入档：作者摆的敌人死了就是死了，读档不复活。
##
## 规格出处：docs/vertical-slice-completion.md §4「读档后不复活」、
## docs/combat-and-progression.md §4「存档加载后已击败的关键敌人状态正确」。
##
## 这条用例盯的是**三条各走各的路**，少验一条就会出现「看起来正常、
## 其实没验」的情况：
##   1. **写**：死掉的敌人把稳定 ID 记进存档，存档文件里查得到；
##   2. **读（全场覆盖）**：世界先建好、存档之后才读 → 存档里死了的敌人
##      被盖成死的。这对应真实场景——**玩家从主菜单读档**：世界的敌人在建场时
##      就已经在了，那时存档还没读，它们的 `_ready` 里读不到任何东西；
##   3. **读（迟到的敌人）**：读档**之后**才出现在世界里的敌人
##      （新建的据点节点、重新生成的区块），在自己的 `_ready` 里把状态捡回来。
##
## 外加三条反向的：
##   - 刷怪器临时刷出来的狼**不入档**（它们的 ID 跨会话不可复现）；
##   - 场上活着的敌人**不会**因为读档变成死的；
##   - 已经捡走的掉落**不会**因为读档重新出现（否则物品凭空多出来）。
func _test_enemy_persistence() -> void:
	# --- 反向：稳定 ID 不能撞号 ---
	# 两只狼共用一个存档键时，一只死了另一只也跟着「死」，
	# 读档回来场上就没狼了——而且没有任何报错会响。
	#
	# **必须钉住「确实检查到了敌人」**：分组是空的时这个循环一次都不跑，
	# 断言会少几项而失败数仍然是 0——
	# 「没测到」与「测过了」在汇总里长得一模一样
	# （实测：场上多一只狼，冒烟的检查项数就多 4 项）。
	# 那 4 项的差别说明断言的**条数**会随现场浮动，
	# 所以更要钉住「真的检查到了」，不能靠条数反推。
	var seen := {}
	var checked_enemies := 0
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy == null or enemy.stable_id == &"":
			continue
		checked_enemies += 1
		_assert(not seen.has(enemy.stable_id),
			"敌人的稳定 ID 不重复（%s）" % enemy.stable_id)
		seen[enemy.stable_id] = true
	_assert(checked_enemies > 0, "场上确实有敌人被检查（检查了 %d 只）" % checked_enemies)

	# --- 反向：刷怪器刷出来的狼不入档 ---
	var spawner := get_tree().get_first_node_in_group(&"region_threat_spawner") as RegionThreatSpawner
	_assert(spawner != null, "区域威胁刷怪器已加载")
	var fog_forest := RegionMap.by_id(&"fog_forest")
	if spawner != null and fog_forest != null:
		spawner.call("_spawn", fog_forest, _player.global_position)
		# 同样要钉住「真的检查到了刷怪器刷出来的狼」：
		# 下面三条断言写在循环里，分组空的时候一次都不跑，
		# 而「刷怪器的狼不入档」这条规格照样**没有被验证过**。
		var checked_spawned := 0
		for node in get_tree().get_nodes_in_group(&"region_spawned_enemy"):
			var spawned := node as EnemyBase
			if spawned == null:
				continue
			checked_spawned += 1
			_assert(not spawned.persistent,
				"刷怪器刷出来的狼不入档（%s）" % spawned.stable_id)
			_assert(spawned.stable_id != &"",
				"刷出来的狼有自己的稳定 ID（%s）" % spawned.stable_id)
			# 刷出来的狼死了也不进存档：它的 ID 跨会话不可复现，
			# 记进去只会让读档回来时「碰巧同号」的那只替它挨刀。
			var spawned_id := spawned.stable_id
			spawned.apply_damage(99999.0)
			await get_tree().process_frame
			_assert(not GameState.changed_objects.has(spawned_id),
				"刷出来的狼死了也不进存档（%s）" % spawned_id)
			spawned.queue_free()
			await get_tree().process_frame
		_assert(checked_spawned > 0,
			"确实检查到了刷怪器刷出来的狼（检查了 %d 只）" % checked_spawned)

	var scene := load("res://scenes/enemies/wolf.tscn") as PackedScene
	_assert(scene != null, "林狼场景可加载")
	if scene == null:
		return

	# --- 写：死掉的敌人把稳定 ID 记进存档 ---
	var wolf := scene.instantiate() as EnemyBase
	wolf.stable_id = &"smoke_persist_wolf"
	add_child(wolf)
	await get_tree().process_frame
	_assert(wolf.is_alive(), "自己的狼一开始是活的")

	wolf.apply_damage(99999.0)
	await get_tree().process_frame
	_assert(not wolf.is_alive(), "狼被击杀")
	_assert(GameState.changed_objects.has(&"smoke_persist_wolf"),
		"死掉的敌人把稳定 ID 记进存档")

	# 掉落也在世界里（它也有自己的稳定 ID）
	var drop := _find_pickup(&"smoke_persist_wolf_drop_ration")
	_assert(drop != null, "死掉的敌人留下掉落")
	if drop != null:
		drop.queue_free()
		await get_tree().process_frame

	_assert(SaveManager.save_game(0), "存档写入成功")

	# 存档文件里真的查得到这一条（不是只在内存里有）
	var text := FileAccess.get_file_as_string("user://saves/slot_0.json")
	var parsed: Variant = JSON.parse_string(text)
	if parsed is Dictionary:
		var saved_changed: Dictionary = (parsed as Dictionary).get("changed_objects", {})
		_assert(saved_changed.has("smoke_persist_wolf"),
			"存档文件里记着死掉的敌人（用稳定 ID 当键）")

	# --- 读（迟到的敌人）：读档之前才出现的敌人 ---
	#
	# 这里先把内存里的状态清空，模拟「刚启动、存档还没读」：
	# 此时再出现的敌人读不到任何东西，只能是活的。
	GameState.changed_objects.clear()
	var late := scene.instantiate() as EnemyBase
	late.stable_id = &"smoke_persist_wolf"
	add_child(late)
	await get_tree().process_frame
	_assert(late.is_alive(),
		"存档还没读时出现的敌人是活的（它读不到任何状态）")

	# --- 读（全场覆盖）：读档那一刻，存档里的状态盖回全场 ---
	_assert(SaveManager.load_game(0), "读档成功")
	await get_tree().process_frame
	_assert(not late.is_alive(),
		"读档后死掉的敌人被盖成死的（不会复活）")
	_assert(GameState.changed_objects.has(&"smoke_persist_wolf"),
		"读档后存档里的敌人记录回来了")

	# 没捡走的掉落重新出现（它还在世界里，只是换了个世界）
	var restored_drop := _find_pickup(&"smoke_persist_wolf_drop_ration")
	_assert(restored_drop != null, "读档后没捡走的掉落重新出现")

	# --- 反向：捡走过的掉落不再出现（否则物品凭空多出来） ---
	if restored_drop != null:
		restored_drop.interact(_player)
		await get_tree().process_frame
		restored_drop.queue_free()
		await get_tree().process_frame
		_assert(SaveManager.save_game(0), "再次存档写入成功")
		_assert(SaveManager.load_game(0), "再次读档成功")
		await get_tree().process_frame
		_assert(_find_pickup(&"smoke_persist_wolf_drop_ration") == null,
			"读档后已经捡走的掉落不再出现（物品不会凭空多出来）")

	# --- 反向：活着的敌人不会因为读档变成死的 ---
	var alive_wolf := _find_enemy(&"wolf_02")
	if alive_wolf != null:
		_assert(alive_wolf.is_alive(),
			"没被杀过的敌人读档后还是活的（存档里没有它的记录）")

	late.queue_free()
	wolf.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame


## 把玩家挪到某处并等区域系统自己判出来。测试里「走真实路径」的那一步。
##
## **瞬移时必须把物理关掉**：远处区块的碰撞是**流式建**的，
## 目标那块地还没建好时，玩家会一路掉进虚空（实测 ——53 m/s），
## 等区块终于建好、玩家砸回地面时，落差十几米 → **摔死**。
##
## 症状落在离原因好几层的地方：死亡界面一开，后面的用例里
## `toggle_map()` 直接早退（地图打不开），地图相关的断言全红——
## 而那条用例跟「瞬移」一点关系都没有。
## 所以这里的顺序是：关物理 → 瞬移 → 等区块 → 贴回地面 → 开物理 → 等站住。
func _move_to_region(spot: Vector3, region_id: StringName) -> void:
	var region_system := get_tree().get_first_node_in_group(&"region_system") as RegionSystem
	var world := _find_world()

	_player.set_physics_process(false)
	# **走 teleport_to**：挪位置也是传送，坠落记录得一起清掉——
	# 不然从高处挪到低处，一落地就被算成摔了三十米（当场摔死）。
	_player.teleport_to(Vector3(spot.x, _ground_height(spot.x, spot.z), spot.z))

	if world != null:
		var coord := world.world_to_chunk(_player.global_position)
		# **要等的是「碰撞」，不是「区块」**：区块建起来只要几帧，
		# 而碰撞走的是另一条队列（每帧只建一块），还得等下一次刷新才排得上队。
		# 早到一步，脚下就没有地面，玩家会一路掉进虚空（实测 ——53 m/s）。
		for _i in range(600):
			var chunk := world.get_chunk(coord)
			if chunk != null and chunk.has_collision():
				break
			await get_tree().process_frame
		for _i in range(4):
			await get_tree().physics_frame
		_player.teleport_to(Vector3(spot.x, world.height_at(spot.x, spot.z) + 0.05, spot.z))

	_player.set_physics_process(true)
	for _i in range(120):
		await get_tree().physics_frame
		if _player.is_on_floor():
			break

	for _i in range(30):
		await get_tree().process_frame
		var current := region_system.current_region() if region_system != null else null
		if current != null and current.id == region_id:
			return


## 雾林的隐藏地点：北界灯龛。
##
## **隐藏地点不是地点表里的一条**：它由作者摆进场景，因为它的价值在布置与来历，
## 不在「地图上一个点」。这条用例验的是它**真的在世界里**：
## 在雾林里、贴在地形上、走进去会被发现、发现时那段话读得到、
## 两件独特物品只发一次、而且发现之后才上地图（位置从节点读，不抄坐标）。
##
## **顺带守住发现文案**：`discovery_text` 以前是**死数据**——
## 触发器带着它、闸门要求它，但没有任何一处订阅 `location_discovered`，
## 玩家走到地方只会看到一行区域名。这条用例盯着那段话真的被打开。
func _test_fog_lamp_niche() -> void:
	var niche := get_tree().get_first_node_in_group(&"lamp_niche") as LampNiche
	_assert(niche != null, "场景里有北界灯龛（雾林的隐藏地点）")
	if niche == null:
		return

	var fog_forest := RegionMap.by_id(&"fog_forest")
	_assert(RegionMap.region_at_z(niche.global_position.z) == fog_forest,
		"灯龛在雾林那条带子里（z=%.1f）" % niche.global_position.z)

	var world := _find_world()
	if world != null:
		var ground := world.height_at(niche.global_position.x, niche.global_position.z)
		_assert(absf(niche.global_position.y - ground) < 0.5,
			"灯龛贴在地形上（y=%.2f，地形 %.2f）" % [niche.global_position.y, ground])

		# 石龛是人立起来的东西：周围要登记清林区。
		# **不登记的话，一棵树会从屋顶中间长出来**——而「贴着地形」照样成立，
		# 别的断言也照样绿。这条只能靠「量清林区」抓。
		var niche_xz := Vector2(niche.global_position.x, niche.global_position.z)
		_assert(world.in_clearance(niche_xz), "灯龛登记了清林区（否则树会从屋顶长出来）")
		_assert(not world.in_clearance(niche_xz + Vector2(40.0, 0.0)),
			"清林区只盖住灯龛周围，不是把整片林子清掉")

	# 灯在龛里：那团暖光就是「灯链的尽头」所指的东西。
	_assert(niche.lamp_position().distance_to(niche.global_position) < 4.0, "灯立在龛里")

	var trigger := _find_location(&"fog_lamp_niche")
	_assert(trigger != null, "灯龛有发现触发器")
	if trigger == null:
		return
	_assert(trigger.discoverable, "灯龛是一处可发现的地点")
	_assert(not trigger.discovery_text.is_empty(), "灯龛有发现文案")

	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 存在（发现文案与地图都挂在它上面）")
	if hud == null:
		return

	# --- 没发现之前不上图 ---
	hud.toggle_map()
	await get_tree().process_frame
	_assert(not hud.get_map_landmark_names().has("北界灯龛"), "没发现之前灯龛不上地图")
	hud.toggle_map()
	await get_tree().process_frame

	# --- 走进去：真实路径，让 Area3D 自己判定 ---
	#
	# 两件奖励是**线索/纪念品**，不占任务物品那四个槽位（它们不是任何任务需要的东西）。
	# 背包满了奖励不发是既定行为，不是这条用例要验的东西——所以先断言放得下，
	# 否则测出来的红会是「包满了」，指的却不是奖励没实现。
	_assert(_inventory.can_add(&"lamp_tablet", 1) and _inventory.can_add(&"lamp_ember", 1),
		"背包放得下这两件发现奖励")

	var saved_position := _player.global_position
	var saved_velocity := _player.velocity
	# 站在龛口前三四米：半径 6 的触发器够得着，又不至于卡进石头里。
	var approach := Vector3(niche.global_position.x, 0.0, niche.global_position.z + 3.5)
	_player.global_position = Vector3(approach.x, _ground_height(approach.x, approach.z), approach.z)
	_player.velocity = Vector3.ZERO
	for _i in range(20):
		await get_tree().physics_frame
		if GameState.is_location_discovered(&"fog_lamp_niche"):
			break
	_assert(GameState.is_location_discovered(&"fog_lamp_niche"), "走进灯龛 → 被发现")

	# --- 那段话真的打开了 ---
	_assert(hud.is_document_open(), "发现后打开了灯龛的那段话")
	_assert(hud.get_document_title() == "北界灯龛", "那段话的标题是地点名")
	_assert(hud.get_document_body().contains("别把灯关掉"), "那段话里有那句话")
	hud.close_document()

	# --- 奖励：两件独特物品，只发一次 ---
	_assert(_inventory.count_item(&"lamp_tablet") == 1, "拿到灯下的木牌")
	_assert(_inventory.count_item(&"lamp_ember") == 1, "拿到守林员的灯油")
	_assert(_inventory.get_definition(&"lamp_tablet") != null, "木牌有物品定义")
	_assert(_inventory.can_use(&"lamp_tablet"), "木牌可阅读")
	_inventory.use_item(&"lamp_tablet")
	_assert(hud.is_document_open(), "木牌打开了阅读界面")
	_assert(hud.get_document_body().contains("别把灯关掉"), "木牌上写着同一句话")
	hud.close_document()

	# --- 发现之后上图，而且位置是从节点读的 ---
	hud.toggle_map()
	await get_tree().process_frame
	_assert(hud.get_map_landmark_names().has("北界灯龛"), "发现后灯龛上了地图")
	var map_position := Vector2.ZERO
	var on_map := false
	for entry in hud.get_map_landmark_entries():
		if StringName(entry.get("id", "")) == &"fog_lamp_niche":
			on_map = true
			map_position = entry.get("pos", Vector2.ZERO)
	hud.toggle_map()
	await get_tree().process_frame
	_assert(on_map, "地图条目认得灯龛自己（id=~fog_lamp_niche）")
	var node_xz := Vector2(niche.global_position.x, niche.global_position.z)
	_assert(map_position.distance_to(node_xz) < 0.5,
		"地图上的位置就是从节点读的（差 %.2f m）" % map_position.distance_to(node_xz))

	# --- 再走一遍不重复发放 ---
	trigger._discover()
	_assert(_inventory.count_item(&"lamp_tablet") == 1, "重复进入不重复发放")
	_assert(_inventory.count_item(&"lamp_ember") == 1, "重复进入不重复发放（灯油）")

	_player.global_position = saved_position
	_player.velocity = saved_velocity


## 雾林那一章「别把灯关掉」的**全程**：灯油 → 续灯桩 → 回柴棚歇脚。
##
## 走的是真实路径：灯油由灯龛的发现奖励给（前面的用例已经取到了），
## 灯桩是场景里的一台设备，柴棚的火塘是真正的营火。
##
## **顺带验一件容易忘掉的事**：油倒进去之后，灯链**从此常亮**——
## 不是「今晚亮一晚」。那是世界旗标 `fog_lamps_lit` 干的，
## 与那条任务有没有被领走无关（docs/world-regions.md §10.11）。
func _test_fog_never_out_chain() -> void:
	var state := _quest_manager.get_state(&"fog_never_out")
	_assert(state != null, "雾林那一章已经起头")
	if state == null:
		return

	# --- 第一步：灯油（灯龛的发现奖励，前面的用例已经取到）---
	_assert(_inventory.count_item(&"lamp_ember") == 1, "拿到了守林人的灯油")
	_assert(state.is_objective_completed(&"take_lamp_oil"), "「取回灯油」完成")

	# --- 油桩在世界里 ---
	var device: DeviceInteractable = null
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as DeviceInteractable
		if interactable != null and interactable.device_id == &"fog_lantern_stake":
			device = interactable
			break
	_assert(device != null, "雾林里有那根油桩")
	if device == null:
		return

	var fog_forest := RegionMap.by_id(&"fog_forest")
	_assert(RegionMap.region_at_z(device.global_position.z) == fog_forest,
		"油桩在雾林那条带子里（z=%.1f）" % device.global_position.z)
	var world := _find_world()
	if world != null:
		var ground := world.height_at(device.global_position.x, device.global_position.z)
		_assert(absf(device.global_position.y - ground) < 0.5,
			"油桩贴在地形上（y=%.2f，地形 %.2f）" % [device.global_position.y, ground])
		_assert(world.in_clearance(Vector2(device.global_position.x, device.global_position.z)),
			"油桩周围登记了清林区（树不该从桩子上长出来）")

	# --- 灯链：白天是暗的（旗标还没置上）---
	#
	# **锁在白天**：夜里那条事件会把灯点亮，那时候就分不清
	# 「灯亮着」是旗标干的还是事件干的。
	var lanterns := _find_fog_lanterns()
	_assert(lanterns != null, "场景里有「雾里的灯」表现节点")
	var time_node := get_tree().get_first_node_in_group(&"time_of_day") as TimeOfDay
	_assert(time_node != null, "昼夜系统已加载")
	if time_node == null:
		return
	var was_locked := time_node.time_locked
	var was_minutes := time_node.locked_minutes
	time_node.time_locked = true
	time_node.locked_minutes = 12.0 * 60.0
	time_node.set_minutes(12.0 * 60.0)
	if lanterns != null:
		_assert(not lanterns.is_filled(), "还没续油，灯链没有续上")
		_assert(is_zero_approx(lanterns.target_glow()), "白天没续油时灯链是暗的")

	# --- 没有油就续不上：不能靠「先点桩子」跳过取油这一步 ---
	var saved_capacity := _inventory.capacity
	_inventory.capacity = maxi(saved_capacity, 24)
	_inventory.remove_item(&"lamp_ember", 1)
	device.interact(_player)
	_assert(not device.is_repaired(), "没有灯油时油桩续不上")
	_assert(not GameState.get_flag(&"fog_lamps_lit"), "没有灯油时旗标没有置上")
	_assert(device.get_prompt(_player).contains("还缺"), "缺油时提示还缺灯油")
	# 把油放回去。**这一放不发 item.collected**：那是「捡到」的信号，
	# 这里只是把背包恢复原状，不是让玩家又捡了一次。
	_inventory.add_item(&"lamp_ember", 1)
	_assert(_inventory.count_item(&"lamp_ember") == 1, "灯油放回背包")

	# --- 倒油 ---
	device.interact(_player)
	_assert(device.is_repaired(), "有灯油时油桩续上了")
	_assert(_inventory.count_item(&"lamp_ember") == 0, "灯油倒进桩里（被消耗了）")
	_assert(GameState.get_flag(&"fog_lamps_lit"), "续上油后旗标置上")
	_assert(state.current_stage == 2,
		"续上油后进入回柴棚歇脚的阶段（实际第 %d 阶段）" % state.current_stage)

	# --- 灯链从此常亮 ---
	if lanterns != null:
		_assert(lanterns.is_filled(), "灯链认得自己已经续过油了")
		for _i in range(5):
			await get_tree().process_frame
		_assert(lanterns.target_glow() > 0.0,
			"白天也亮：灯链常亮，不再只亮在夜里")
		# 亮起来要淡入（强度 3.6、速度 1.2/秒 → 约三秒）。
		for _i in range(240):
			await get_tree().process_frame
			if lanterns.is_lit():
				break
		_assert(lanterns.is_lit(), "灯链真的亮起来了")

	# --- 末一步：回柴棚歇脚 ---
	var saved_camp := GameState.get_last_camp()
	var ration_before := _inventory.count_item(&"ration")
	var fire := _find_campfire(&"fog_wood_shed")
	_assert(fire != null, "柴棚的营火在世界里")
	if fire != null:
		fire.interact(_player)
	_assert(state.is_completed, "雾林那一章「别把灯关掉」完成")
	_assert(_inventory.count_item(&"ration") == ration_before + 1,
		"章节奖励已发放（口粮 ×1）")

	# --- 复原现场 ---
	#
	# 这一章把世界旗标 `fog_lamps_lit` 置上了、也把灯桩修好了。
	# 后面的用例不该继承这些：灯链「事件之外是暗的」那条断言
	# 会在旗标还亮着的时候变红，而症状落在毫不相干的地方。
	GameState.set_flag(&"fog_lamps_lit", false)
	device.apply_persistent_state({"repaired": false})
	GameState.mark_changed(device.stable_id, {"repaired": false})
	_inventory.capacity = saved_capacity
	if saved_camp == &"":
		GameState.clear_last_camp()
	else:
		GameState.set_last_camp(saved_camp)
	time_node.time_locked = was_locked
	time_node.locked_minutes = was_minutes


## 找某个据点的营火。世界里还有主营地的营火，按 stable_id 认才准。
func _find_campfire(camp_id: StringName) -> CampfireInteractable:
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var campfire := node as CampfireInteractable
		if campfire != null and campfire.stable_id == camp_id:
			return campfire
	return null


## 找某个地点的采集点。世界里可能有别的采集点，
## 按 stable_id 认才准。
func _find_pickup(pickup_id: StringName) -> PickupInteractable:
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var pickup := node as PickupInteractable
		if pickup != null and pickup.stable_id == pickup_id:
			return pickup
	return null


## 找某个地点在世界里的那个节点。
func _find_site_holder(site_id: StringName) -> Node3D:
	var sites := get_tree().get_first_node_in_group(&"region_sites") as RegionSites
	if sites == null:
		return null
	for child in sites.get_children():
		var holder := child as Node3D
		if holder != null and holder.name == String(site_id):
			return holder
	return null


## 某处的地面高度。
func _ground_height(x: float, z: float) -> float:
	var world := _find_world()
	if world == null:
		return 0.0
	return world.height_at(x, z)


## 快速旅行：去过的据点能传，没去过的不给传。
func _test_fast_travel() -> void:
	var fast_travel := get_tree().get_first_node_in_group(&"fast_travel") as FastTravel
	_assert(fast_travel != null, "快速旅行系统已加载")
	if fast_travel == null:
		return

	var camp_point: FastTravelPoint = null
	var ridge_point: FastTravelPoint = null
	for point in fast_travel.available_points():
		if point.fast_travel_id == &"camp":
			camp_point = point
		elif point.fast_travel_id == &"ridge_signal":
			ridge_point = point
	_assert(camp_point != null, "营地在快速旅行列表里")
	_assert(ridge_point == null, "没去过的岭上还不是落脚点")

	GameState.mark_location_discovered(&"ridge_signal")
	ridge_point = null
	for point in fast_travel.available_points():
		if point.fast_travel_id == &"ridge_signal":
			ridge_point = point
	_assert(ridge_point != null, "发现岭上之后它成了可传送的落脚点")

	if camp_point == null:
		return
	var saved := _player.global_position
	_player.global_position = Vector3(0.0, 200.0, 0.0)
	_assert(fast_travel.travel_to(camp_point), "传送到营地成功")
	_assert(_player.global_position.distance_to(camp_point.destination()) < 1.0,
		"传送后玩家落在落脚点附近")
	_player.global_position = saved


## 第三人称：玩家看得见自己的角色（更像原神的视角）。
##
## 断言的是「相机真的在角色身后」——弹簧臂的方向（沿 +Z 还是 -Z）最容易装反，
## 装反的话相机跑到角色正前方，画面里只有一个放大到糊的脸。
func _test_third_person_camera() -> void:
	_player.set_view_mode(Player.ViewMode.THIRD_PERSON)
	_assert(_player.is_third_person(), "默认/切回第三人称")

	var third_cam := _player.get_node_or_null("CameraPivot/SpringArm3D/Camera3D") as Camera3D
	_assert(third_cam != null, "玩家挂着第三人称相机")
	if third_cam == null:
		return
	_assert(third_cam.current, "第三人称相机在渲染")
	_assert(not _player.camera.current, "第一人称相机已让位")

	var offset := third_cam.global_position - _player.global_position
	var forward := -_player.global_transform.basis.z
	_assert(offset.dot(forward) < -0.5,
		"第三人称相机在角色身后（偏移 %s）" % offset)
	_assert(offset.length() > 1.5 and offset.length() < 5.5,
		"相机与角色有合理距离（%.2f m）" % offset.length())
	var right := _player.global_transform.basis.x
	_assert(absf(offset.dot(right)) > 0.2,
		"相机有过肩偏移（横向 %.2f m）" % offset.dot(right))

	var body := _player.get_node_or_null("Body") as Node3D
	var tp_body := _player.get_node_or_null("ThirdPersonBody") as Node3D
	_assert(tp_body != null and tp_body.visible, "第三人称显示拆件角色")
	_assert(body != null and not body.visible, "第三人称隐藏第一人称身体")
	if tp_body != null:
		var held := tp_body.call("get_held_bow") as Node3D
		_assert(held != null and held.visible, "角色手里拿着弓")

	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world != null:
		var blockers := 0
		for coord in world.get_loaded_chunk_coords():
			var chunk := world.get_chunk(coord)
			if chunk != null and chunk.get_node_or_null("CameraBlockers") != null:
				blockers += 1
		_assert(blockers > 0, "近景区块带树干相机碰撞（%d 块）" % blockers)

	var bow := _player.get_node_or_null("Bow") as Bow
	_assert(bow != null and not bow.is_view_model_enabled(),
		"第三人称收起第一人称视图模型（手持弓与双手）")

	var hud := _main.get_node_or_null("UI") as HUD
	var crosshair: Crosshair = null
	if hud != null:
		crosshair = hud.get_node_or_null("Crosshair") as Crosshair
	if crosshair != null:
		_assert(not crosshair.visible, "第三人称隐藏准星（否则正压在角色头上）")

	# 第一人称：相机回到眼睛、拆件角色收起、第一人称身体与弓的视图模型重新启用
	_player.set_view_mode(Player.ViewMode.FIRST_PERSON)
	_assert(_player.camera.current, "切到第一人称后眼睛相机在渲染")
	if tp_body != null:
		_assert(not tp_body.visible, "第一人称隐藏拆件角色")
	if body != null:
		_assert(body.visible, "第一人称恢复低头可见的身体")
	if bow != null:
		_assert(bow.is_view_model_enabled(), "第一人称重新启用视图模型")

	_player.set_view_mode(Player.ViewMode.THIRD_PERSON)


## 线索可读：守林日志（交互物）与录音（物品）。
##
## 两条路径都汇到同一个 EventBus.document_opened：交互物不认识 UI，
## 背包也不认识 UI——阅读界面只由 HUD 订阅。
func _test_clue_documents() -> void:
	var hud := _main.get_node_or_null("UI") as HUD
	_assert(hud != null, "HUD 存在（阅读界面挂在它上面）")
	if hud == null:
		return

	var log_node: ClueInteractable = null
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var clue := node as ClueInteractable
		if clue != null and clue.stable_id == &"ranger_log":
			log_node = clue
			break
	_assert(log_node != null, "守林站有可阅读的日志")
	if log_node == null:
		return

	log_node.interact(_player)
	_assert(hud.is_document_open(), "阅读日志打开阅读界面")
	_assert(hud.get_document_title() == "守林日志", "阅读界面标题正确")
	_assert(hud.get_document_body().contains("反射板"), "日志正文包含线索内容")
	_assert(GameState.has_changed(&"ranger_log"), "阅读记录写入 GameState（稳定 ID）")
	hud.close_document()
	_assert(not hud.is_document_open(), "可关闭阅读界面")

	# 录音走物品路径：可读、且不消耗
	_inventory.add_item(&"ranger_recording", 1)
	var before := _inventory.count_item(&"ranger_recording")
	_assert(_inventory.can_use(&"ranger_recording"), "录音可阅读")
	_assert(_inventory.use_item(&"ranger_recording"), "使用录音打开文本")
	_assert(hud.is_document_open(), "录音打开了阅读界面")
	_assert(hud.get_document_body().contains("雾"), "录音正文包含文本")
	_assert(_inventory.count_item(&"ranger_recording") == before, "阅读不消耗物品")
	hud.close_document()


## 第三人称蓄力时，角色手里的弓要抬起来（否则弓永远垂在身侧）。
func _test_bow_raise() -> void:
	var tp_body := _player.get_node_or_null("ThirdPersonBody")
	_assert(tp_body != null, "第三人称角色存在")
	if tp_body == null:
		return

	_player.set_view_mode(Player.ViewMode.THIRD_PERSON)
	_player.capture_mouse()
	Input.action_press("fire")
	for i in 8:
		await get_tree().process_frame
	_assert(tp_body.call("is_bow_raised"), "蓄力时第三人称抬起弓")

	Input.action_release("fire")
	for i in 6:
		await get_tree().process_frame
	_assert(not tp_body.call("is_bow_raised"), "松手后放下弓")

	# 蓄力会真的射出一支箭，清掉别干扰后面的射击断言
	var parent := _player.get_parent()
	if parent != null:
		for child in parent.get_children():
			if child is ArrowProjectile:
				child.queue_free()
	await get_tree().process_frame


## 低矮台阶：走过去应该被迈上去，而不是顶住。
##
## 灰盒世界里没有专门建模的台阶，这里在空地上放一块 0.3 m 高的板子当测试台。
func _test_step_up() -> void:
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		_fail("缺少分块世界，无法测试台阶")
		return

	var spot := Vector3(0.0, 0.0, 22.0)
	var ground := world.height_at(spot.x, spot.z)

	var platform := StaticBody3D.new()
	platform.collision_layer = 1
	platform.collision_mask = 0
	var shape := BoxShape3D.new()
	shape.size = Vector3(1.4, 0.3, 1.4)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	platform.add_child(collision)
	_main.add_child(platform)
	platform.global_position = Vector3(spot.x, ground + 0.15, spot.z - 1.2)

	var saved := _player.global_position
	var saved_yaw := _player.rotation.y
	_player.global_position = Vector3(spot.x, ground + 0.1, spot.z)
	_player.rotation.y = 0.0
	_player.velocity = Vector3.ZERO
	for i in 4:
		await get_tree().physics_frame

	Input.action_press("move_forward")
	for i in 14:
		await get_tree().physics_frame
	Input.action_release("move_forward")

	var climbed := _player.global_position.y
	# 站上台子时脚底应比原地地面高一个台阶还多；走过头掉到低处则不算通过
	_assert(climbed > ground + 0.18,
		"0.3 m 台阶被迈上去（脚底 %.2f，原地地面 %.2f）" % [climbed, ground])

	platform.queue_free()
	_player.global_position = saved
	_player.rotation.y = saved_yaw
	_player.velocity = Vector3.ZERO
	for i in 4:
		await get_tree().physics_frame


## 画面分层：远景山脊、树的受光方向、地被种类、角色材质分色。
##
## **这四条都是「接线」，不是「算法」**：任何一处没接上，画面照样出得来，
## 只是少一层层次——运行时不会有任何别的东西变红。
## 所以这里逐条钉住接线本身（和脚部倾斜那条回归断言一个道理：
## 「看起来不对」不能当证据）。
func _test_visual_layers() -> void:
	var world := _find_world()
	if world == null:
		_fail("缺少分块世界，无法检查画面分层")
		return

	# 1) 地被种类：落叶与碎石各自有网格（管线没产出时走程序化兜底）
	_assert(world.mesh_for("leaf_litter") != null, "落叶网格存在")
	_assert(world.mesh_for("pebble") != null, "碎石网格存在")

	# 2) 远景山脊：存在，且色调跟着环境雾走
	var ridge := get_tree().get_first_node_in_group(&"sky_ridge") as SkyRidge
	_assert(ridge != null, "远景山脊存在")
	var world_environment := _main.get_node_or_null("WorldEnvironment") as WorldEnvironment
	if ridge != null and world_environment != null and world_environment.environment != null:
		var fog_color := world_environment.environment.fog_light_color
		# 留 0.15 的容差：天气控制器在天气/能见度变化时也会写一次雾色，
		# 那一帧里山脊还拿着上一帧的值（下一帧就追上了）。
		# 这个容差仍然能抓住「山脊不跟雾、拿一个写死的颜色」那种错。
		var drift := maxf(
			absf(ridge.haze_color.r - fog_color.r),
			maxf(absf(ridge.haze_color.g - fog_color.g), absf(ridge.haze_color.b - fog_color.b))
		)
		_assert(drift <= 0.15,
			"山脊的雾色跟着环境雾走（山 %s / 雾 %s，偏差 %.3f）" % [
				ridge.haze_color, fog_color, drift])
		# 剪影必须比身后的雾暗，否则它就是一块雾，看不出是山
		_assert(ridge.ridge_color.get_luminance() < fog_color.get_luminance(),
			"山脊比雾墙深（山 %.3f / 雾 %.3f）" % [
				ridge.ridge_color.get_luminance(), fog_color.get_luminance()])

	# 3) 树的受光/背光冷暖分离：方向取自场景里那盏真实的太阳
	var sun := get_tree().get_first_node_in_group(&"sun") as DirectionalLight3D
	var sway := world.swaying_material()
	if sun != null and sway != null:
		var pushed: Variant = sway.get_shader_parameter("sun_dir")
		if pushed is Vector3:
			# 太阳每帧都在走，推给着色器的方向可能比这一帧的太阳晚一帧，
			# 所以按角度比（1° 之内算一致），不按向量逐分量比。
			var angle := rad_to_deg(sun.global_transform.basis.z.angle_to(pushed as Vector3))
			_assert(angle < 2.0, "树的受光方向取自场景里那盏太阳（偏差 %.2f°）" % angle)
		else:
			_assert(false, "树的受光方向已推给着色器")

	# 4) 角色材质分色：布料偏冷、皮革偏暖
	var tp_body := _player.get_node_or_null("ThirdPersonBody")
	if tp_body != null:
		var surfaces: Dictionary = tp_body.get("_surface_materials")
		var cloth := surfaces.get(&"cloth") as StandardMaterial3D
		var leather := surfaces.get(&"leather") as StandardMaterial3D
		if cloth != null and leather != null:
			_assert(cloth.albedo_color.b > cloth.albedo_color.r,
				"角色布料偏冷（%.2f, %.2f, %.2f）" % [
					cloth.albedo_color.r, cloth.albedo_color.g, cloth.albedo_color.b])
			_assert(leather.albedo_color.r > leather.albedo_color.b,
				"角色皮革偏暖（%.2f, %.2f, %.2f）" % [
					leather.albedo_color.r, leather.albedo_color.g, leather.albedo_color.b])
		var rim := tp_body.get_node_or_null("RimLight") as OmniLight3D
		_assert(rim != null and rim.light_energy > 0.0,
			"角色轮廓光在位（能量 %.2f）" % (rim.light_energy if rim != null else 0.0))


## 角色材质分层：布料 / 皮革 / 皮肤 / 金属各自一套 roughness。
##
## 只有一张材质时高光同一个值，整条手臂从袖子到手套都像同一块塑料。
## 这里直接查每个 surface 的 override 材质，并把粗糙度集合与预期值对照。
func _test_character_materials() -> void:
	var tp_body := _player.get_node_or_null("ThirdPersonBody")
	_assert(tp_body != null, "第三人称角色存在（材质检查）")
	if tp_body == null:
		return

	# 管线角色：骨骼 + 三段动画 + 四个材质面；程序化兜底：拆件网格
	if tp_body.call("is_skeletal"):
		_test_skeletal_character(tp_body)
		return

	var roughness: Dictionary = {}
	var surface_total := 0
	var stack: Array[Node] = [tp_body]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var instance := node as MeshInstance3D
		if instance == null or instance.mesh == null:
			continue
		for index in instance.mesh.get_surface_count():
			surface_total += 1
			var material := instance.get_surface_override_material(index) as StandardMaterial3D
			if material == null:
				material = instance.material_override as StandardMaterial3D
			if material != null:
				# 用整数百分比做键：0.95 这类浮点直接比会差一个 ulp
				roughness[int(round(material.roughness * 100.0))] = true

	_assert(surface_total >= 10, "角色由多个材质分组构成（surface 数 %d）" % surface_total)
	_assert(roughness.size() >= 3,
		"至少三种粗糙度（实际 %s）" % str(roughness.keys()))
	_assert(roughness.has(95), "布料粗糙度 0.95")
	_assert(roughness.has(55), "皮革粗糙度 0.55")
	_assert(roughness.has(72), "皮肤粗糙度 0.72")

	# 头部必须同时有皮肤和兜帽布两层
	var head := tp_body.get_node_or_null("HeadMesh") as MeshInstance3D
	_assert(head != null and head.mesh.get_surface_count() >= 2,
		"头部是皮肤 + 兜帽布两层")

	# 细节贴图必须真的接上（triplanar：盒体没有可用 UV）
	var textured := 0
	stack = [tp_body]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var instance := node as MeshInstance3D
		if instance == null or instance.mesh == null:
			continue
		for index in instance.mesh.get_surface_count():
			var material := instance.get_surface_override_material(index) as StandardMaterial3D
			if material == null:
				continue
			if material.albedo_texture != null and material.uv1_triplanar:
				textured += 1
	_assert(textured >= 3, "至少三种材质带 triplanar 细节贴图（实际 %d）" % textured)

	# 轮廓光：只照角色层
	var rim := tp_body.get_node_or_null("RimLight") as OmniLight3D
	_assert(rim != null, "角色有轮廓光")
	if rim != null:
		_assert(rim.light_cull_mask == ThirdPersonBody.CHARACTER_LAYER,
			"轮廓光只照角色层（mask %d）" % rim.light_cull_mask)
	if head != null:
		_assert((head.layers & ThirdPersonBody.CHARACTER_LAYER) != 0,
			"角色网格在轮廓光层上")


## 管线角色的检查：骨骼、动画、四个材质面、逐顶点烘焙的顶点色、手部挂弓。
func _test_skeletal_character(tp_body: Node) -> void:
	var anim := tp_body.call("get_animation_player") as AnimationPlayer
	var skeleton := tp_body.call("get_skeleton") as Skeleton3D
	var mesh_instance := tp_body.call("get_character_mesh") as MeshInstance3D
	_assert(anim != null and skeleton != null and mesh_instance != null,
		"管线角色具备动画 / 骨骼 / 网格")
	if anim == null or skeleton == null or mesh_instance == null:
		return

	_assert(skeleton.get_bone_count() >= 18,
		"骨骼数 %d" % skeleton.get_bone_count())
	for clip in ["idle", "walk", "run", "sprint", "crouch_walk", "crouch", "aim"]:
		_assert(anim.has_animation(clip), "有动画 %s" % clip)

	_assert(mesh_instance.mesh.get_surface_count() == 4,
		"四个材质面（布料/皮革/皮肤/金属，实际 %d）" % mesh_instance.mesh.get_surface_count())

	# 四个面必须各有各的材质：材质槽顺序错了，皮革和皮肤会互换，
	# 而**截图看不出来**——顶点色决定颜色，材质只管高光。

	# 低模预算：盒体时代 288 面，放样+倒角后 2024 面。
	# 设区间而不是精确值：允许建模迭代，但挡住「退回方块人」和「误导入高模」。
	var tri_count := mesh_instance.mesh.get_faces().size() / 3
	_assert(tri_count >= 800 and tri_count <= 5000,
		"角色三角面在低模预算内（%d）" % tri_count)

	# 软蒙皮：关节附近应有顶点同时受两根骨骼影响（权重混合），
	# 否则弯肘 / 弯膝时能看到部件断面。
	var arrays := mesh_instance.mesh.surface_get_arrays(0)
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var blend_count := 0
	for index in range(0, weights.size(), 4):
		var influences := 0
		for slot in 4:
			if index + slot < weights.size() and weights[index + slot] > 0.05:
				influences += 1
		if influences >= 2:
			blend_count += 1
	_assert(weights.size() > 0, "网格带蒙皮权重")
	_assert(blend_count > 20,
		"关节处有软权重混合顶点（%d）" % blend_count)
	var roughness: Dictionary = {}
	for index in mesh_instance.mesh.get_surface_count():
		var material := mesh_instance.get_surface_override_material(index) as StandardMaterial3D
		_assert(material != null, "surface %d 有材质" % index)
		if material == null:
			continue
		# 用整数百分比做键：0.95 这类浮点直接比会差一个 ulp
		roughness[int(round(material.roughness * 100.0))] = true
		_assert(material.albedo_texture != null and material.uv1_triplanar,
			"surface %d 带 triplanar 细节贴图" % index)
	_assert(roughness.size() == 4,
		"四个材质面各有各的粗糙度（实际 %s）" % str(roughness.keys()))
	_assert(roughness.has(95), "布料粗糙度 0.95")
	_assert(roughness.has(55), "皮革粗糙度 0.55")
	_assert(roughness.has(72), "皮肤粗糙度 0.72")
	_assert(roughness.has(35), "金属粗糙度 0.35")

	# 顶点色必须是**逐顶点烘焙**的：整块 surface 若只有一个颜色，
	# 角色就退回一整块平涂——立体感全丢，而且画面照样出图，
	# 肉眼看过去只会觉得「这个角色有点朴素」，不会知道出了什么事。
	var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var distinct := {}
	for index in range(0, colors.size(), 4):
		distinct[colors[index]] = true
	_assert(colors.size() > 0, "网格带顶点色")
	_assert(distinct.size() >= 8,
		"顶点色是逐顶点烘焙的（布料面上有 %d 种不同红通道值）" % distinct.size())

	_assert((mesh_instance.layers & ThirdPersonBody.CHARACTER_LAYER) != 0,
		"角色网格在轮廓光层上")
	var bow := tp_body.call("get_held_bow") as MeshInstance3D
	_assert(bow != null, "角色手里挂着弓")
	if bow != null:
		_assert(bow.get_parent() is BoneAttachment3D, "弓挂在手部骨骼上")
		var up := bow.global_transform.basis.y.normalized()
		_assert(absf(up.dot(Vector3.UP)) > 0.8,
			"待机时弓基本竖直（up·Y=%.2f）" % up.dot(Vector3.UP))


## 骨骼动画按速度 / 蹲伏切段。这里临时关掉玩家的每帧驱动，
## 直接喂 set_locomotion，验证的是「状态 → 动画段」的映射。
func _test_skeletal_animations() -> void:
	var body := _player.get_node_or_null("ThirdPersonBody")
	if body == null or not body.call("is_skeletal"):
		return

	_player.set_process(false)

	body.call("set_locomotion", 3.0, false, true, 0.0)
	await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"walk",
		"3 m/s 播 walk（实际 %s）" % body.call("get_current_clip"))

	body.call("set_locomotion", 6.0, false, true, 0.0)
	await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"sprint",
		"6 m/s 播 sprint（实际 %s）" % body.call("get_current_clip"))

	body.call("set_locomotion", 0.0, true, true, 0.0)
	await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"crouch",
		"静止蹲下播 crouch（实际 %s）" % body.call("get_current_clip"))

	body.call("set_locomotion", 1.4, true, true, 0.0)
	await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"crouch_walk",
		"蹲着移动播 crouch_walk（实际 %s）" % body.call("get_current_clip"))

	body.call("set_locomotion", 0.0, false, true, 0.0)
	await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"idle",
		"静止播 idle（实际 %s）" % body.call("get_current_clip"))

	_player.set_process(true)
	await get_tree().process_frame


## 步幅校准：manifest 里的动画速度 × 播放速率应该等于实际移动速度。
##
## 之前 speed_scale 是硬编码的 2.6 / 5.5，动画改过一次就全错；
## 现在用 Blender 量出的支撑期脚速当分母。
func _test_stride_calibration() -> void:
	var body := _player.get_node_or_null("ThirdPersonBody")
	if body == null or not body.call("is_skeletal"):
		return

	var path := "res://assets/generated/character/ranger.manifest.json"
	_assert(FileAccess.file_exists(path), "角色 manifest 存在")
	if not FileAccess.file_exists(path):
		return

	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	_assert(data is Dictionary and data.has("animation_speeds"),
		"manifest 含动画速度标定")
	if not (data is Dictionary) or not data.has("animation_speeds"):
		return

	var speeds: Dictionary = data["animation_speeds"]
	for key in ["walk", "run", "sprint", "crouch_walk"]:
		_assert(speeds.has(key), "有 %s 的速度标定" % key)
		if not speeds.has(key):
			return
	var walk_speed := float(speeds.get("walk", 0.0))
	var run_speed := float(speeds.get("run", 0.0))
	_assert(walk_speed > 0.5 and run_speed > walk_speed,
		"标定速度合理（walk %.2f / run %.2f m/s）" % [walk_speed, run_speed])

	_player.set_process(false)

	# 按标定速度移动：播放速率应回到 1.0，脚掌正好不打滑
	body.call("set_locomotion", walk_speed, false, true, 0.0)
	for i in 30:
		await get_tree().process_frame
	var matched: float = body.call("get_animation_speed_scale")
	_assert(absf(matched - 1.0) < 0.15,
		"按 walk 标定速度移动时播放速率≈1（%.2f×）" % matched)

	# 4.5 m/s 的走路速度远快于动画设计速度，应当切 run 并加速播放
	body.call("set_locomotion", 4.5, false, true, 0.0)
	for i in 30:
		await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"run",
		"4.5 m/s 播 run（实际 %s）" % body.call("get_current_clip"))
	var fast: float = body.call("get_animation_speed_scale")
	_assert(fast > 1.2 and fast < 2.45, "4.5 m/s 时动画加速到 %.2f×" % fast)

	# 冲刺：7 m/s 应切 sprint，播放速率仍在上限内
	body.call("set_locomotion", 7.0, false, true, 0.0)
	for i in 30:
		await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"sprint",
		"7 m/s 播 sprint（实际 %s）" % body.call("get_current_clip"))
	var sprint_scale: float = body.call("get_animation_speed_scale")
	_assert(sprint_scale > 2.2 and sprint_scale < 2.65,
		"7 m/s 时 sprint 播放 %.2f×（上限 2.6）" % sprint_scale)

	# 蹲行：2.2 m/s 应切 crouch_walk
	body.call("set_locomotion", 2.2, true, true, 0.0)
	for i in 30:
		await get_tree().process_frame
	_assert(body.call("get_current_clip") == &"crouch_walk",
		"蹲着 2.2 m/s 播 crouch_walk（实际 %s）" % body.call("get_current_clip"))
	var crouch_scale: float = body.call("get_animation_speed_scale")
	_assert(crouch_scale > 1.5 and crouch_scale < 2.6,
		"蹲行播放 %.2f×" % crouch_scale)

	_player.set_process(true)
	await get_tree().process_frame


## 脚部贴地：站到斜坡上，最低那只脚与地形的间隙必须接近 0。
##
## 这条测的是「没有 IK 时的整体 Y 补偿」：动画原地循环，上坡会陷、下坡会悬，
## ThirdPersonBody 每帧把角色整体抬/降，让支撑脚贴地。
func _test_foot_planting() -> void:
	var body := _player.get_node_or_null("ThirdPersonBody")
	if body == null or not body.call("is_skeletal"):
		return
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		return

	# 找一处横向落差明显的坡
	var best := Vector3.ZERO
	var best_drop := 0.0
	for index in 80:
		var x := -160.0 + float(index) * 4.0
		for z in [40.0, 80.0, -60.0]:
			var drop := absf(world.height_at(x + 2.0, z) - world.height_at(x - 2.0, z))
			if drop > best_drop:
				best_drop = drop
				best = Vector3(x, 0.0, z)
	if best_drop < 0.25:
		return

	var saved := _player.global_position
	_player.global_position = Vector3(best.x, world.height_at(best.x, best.z) + 0.1, best.z)
	_player.velocity = Vector3.ZERO
	_player.rotation.y = 0.0
	for i in 40:
		await get_tree().physics_frame

	var clearance: float = body.call("get_min_foot_clearance")
	_assert(absf(clearance) < 0.1,
		"斜坡上脚贴地（间隙 %.3f m，坡度落差 %.2f m）" % [clearance, best_drop])

	# 脚还应随坡度倾斜：法线不为竖直时，脚骨被覆盖成倾斜姿态
	var tilt: float = body.call("get_foot_tilt_degrees")
	_assert(tilt > 2.0, "斜坡上脚随坡度倾斜（%.1f°）" % tilt)

	# --- 脚不能自己在原地转 ---
	#
	# 坡度对齐是「给动画姿态叠**一次**倾斜」，不是「每帧再叠一次」。
	# 写成后者的话，倾斜会逐帧累加：30° 的坡每帧多转 30°，脚在原地打转
	# （实测十帧转了三圈多）。光看「倾斜角 > 2°」抓不到——
	# 累加出来的倾斜角照样 > 2°，所以要量**实际施加到脚骨上的**角度。
	var skeleton := body.call("get_skeleton") as Skeleton3D
	var foot_index := skeleton.find_bone("foot.L") if skeleton != null else -1
	if foot_index >= 0:
		# 施加到脚骨上的旋转应约等于坡度倾斜角，而不是它的整数倍
		var anim := skeleton.get_bone_global_pose_no_override(foot_index)
		var applied := rad_to_deg(
			skeleton.get_bone_global_pose(foot_index).basis.x.angle_to(anim.basis.x)
		)
		_assert(absf(applied - tilt) < 6.0,
			"脚只叠了一次坡度倾斜（施加 %.1f°，坡度 %.1f°）" % [applied, tilt])

		# 站定时脚应当基本不动：十帧姿态漂移一大截就是打转
		var before := skeleton.get_bone_global_pose(foot_index).basis.x
		for i in 10:
			await get_tree().physics_frame
		var after := skeleton.get_bone_global_pose(foot_index).basis.x
		var drift := rad_to_deg(before.angle_to(after))
		_assert(drift < 5.0, "斜坡上脚不原地打转（10 帧姿态漂移 %.1f°）" % drift)

	# 回到平地后倾斜应收回
	_player.global_position = saved
	_player.velocity = Vector3.ZERO
	for i in 20:
		await get_tree().physics_frame
	var flat_tilt: float = body.call("get_foot_tilt_degrees")
	_assert(flat_tilt < 2.0, "平地脚不倾斜（%.1f°）" % flat_tilt)

	_player.global_position = saved
	_player.velocity = Vector3.ZERO
	for i in 10:
		await get_tree().physics_frame


## 冲刺下坡吸附：高速下坡时胶囊不应反复离地「蹦」。
##
## 在空地上搭一条 25° 的斜坡，并把 floor_snap_length 压到 0.02——
## 引擎自带的贴地吸附在这种坡度和 7 m/s 下不够用，正好逼出 Player._snap_to_slope。
func _test_ground_snap() -> void:
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld
	if world == null:
		return

	var spot := Vector3(0.0, 0.0, 40.0)
	var ground := world.height_at(spot.x, spot.z)

	var ramp := StaticBody3D.new()
	ramp.name = "SnapTestRamp"
	ramp.collision_layer = 1
	ramp.collision_mask = 0
	var shape := BoxShape3D.new()
	shape.size = Vector3(5.0, 0.4, 14.0)
	var collision := CollisionShape3D.new()
	collision.shape = shape
	ramp.add_child(collision)
	_main.add_child(ramp)
	ramp.global_position = Vector3(spot.x, ground + 1.6, spot.z)
	# 绕 X 轴 -25°：+Z 一端高，向 -Z 下坡（玩家 yaw=0 正好朝 -Z）
	ramp.rotation_degrees = Vector3(-25.0, 0.0, 0.0)
	await get_tree().physics_frame

	var saved := _player.global_position
	var saved_yaw := _player.rotation.y
	var saved_snap := _player.floor_snap_length
	_player.floor_snap_length = 0.02
	_player.global_position = ramp.global_transform * Vector3(0.0, 0.25, 5.5)
	_player.rotation.y = 0.0
	_player.velocity = Vector3.ZERO
	for i in 20:
		await get_tree().physics_frame

	Input.action_press("move_forward")
	Input.action_press("sprint")
	var airborne := 0
	var top_speed := 0.0
	for i in 45:
		await get_tree().physics_frame
		if not _player.is_on_floor():
			airborne += 1
		top_speed = maxf(top_speed, Vector2(_player.velocity.x, _player.velocity.z).length())
	Input.action_release("sprint")
	Input.action_release("move_forward")

	_assert(top_speed > 5.0, "斜坡上达到冲刺速度（%.1f m/s）" % top_speed)
	_assert(airborne <= 3, "冲刺下坡不脱地（离地 %d / 45 帧）" % airborne)

	_player.global_position = saved
	_player.rotation.y = saved_yaw
	_player.floor_snap_length = saved_snap
	_player.velocity = Vector3.ZERO
	ramp.queue_free()
	for i in 12:
		await get_tree().physics_frame


# ------------------------------------------------------------------ 支线世界任务


## 三条支线世界任务：注册、推进、奖励。
##
## **每一步都走真实路径**：采草药用守林站的草药丛（真的走过去拾取），
## 搓绳索与做急救包走真实的制作流程，交回营火用真实的营火交互。
## 伪造 `EventBus.item_collected.emit(...)` 只能测「收到信号会怎样」，
## 测不到「东西到底拿不拿得到」——而后者才是支线会不会卡死的原因。
func _test_side_quests() -> void:
	for quest_id in [&"camp_herbalist", &"hunter_legacy", &"guardian_crystal"]:
		_assert(_quest_manager.get_definition(quest_id) != null,
			"支线任务 %s 已注册" % quest_id)

	_test_camp_herbalist()
	_test_hunter_legacy()
	_test_guardian_crystal()


## 营地的药草：采药 → 搓绳索 → 做急救包 → 交回营火 → 拿奖励。
func _test_camp_herbalist() -> void:
	var state := _quest_manager.get_state(&"camp_herbalist")
	_assert(state != null, "支线「营地的药草」在进入营地时启动")
	if state == null:
		return

	# 第一阶段：采草药。守林站的草药丛给 3 份，任务只要 2 份。
	if state.current_stage == 0:
		var bush := _find_interactable_by_id(&"station_herb_bush")
		_assert(bush != null, "守林站的草药丛在场景里")
		if bush != null:
			bush.interact(_player)
			_assert(state.current_stage >= 1,
				"采到草药后进入制作阶段（实际阶段 %d）" % state.current_stage)

	# 第二阶段：搓绳索 + 做急救包。材料必须真的进背包，做得出来。
	if state.current_stage == 1:
		var woodpile := _find_interactable_by_id(&"camp_woodpile")
		_assert(woodpile != null, "营地的柴堆在场景里")
		if woodpile != null:
			woodpile.interact(_player)
		var crafting := get_tree().get_first_node_in_group(&"crafting") as CraftingManager
		_assert(crafting != null, "制作管理器已挂载")
		if crafting != null:
			_assert(crafting.craft(&"cord", _inventory), "搓出绳索")
			_assert(crafting.craft(&"first_aid", _inventory), "做出急救包")
			_assert(state.current_stage >= 2,
				"做出急救包后进入交付阶段（实际阶段 %d）" % state.current_stage)

	# 第三阶段：交回营火，任务完成并发奖励。
	if state.current_stage == 2:
		var fire := _find_interactable_by_id(&"campfire")
		_assert(fire != null, "中央营火在场景里")
		var aid_before := _inventory.count_item(&"first_aid")
		if fire != null:
			fire.interact(_player)
		_assert(state.is_completed, "支线「营地的药草」完成")
		_assert(_inventory.count_item(&"first_aid") == aid_before + 1,
			"支线奖励已发放（急救包 ×1）")


## 猎人的遗物：物品已经在背包里时，目标按背包现状补齐。
##
## 这模拟的是「玩家早就发现过遗址，支线任务之后才启动」：
## 隐藏地点的奖励**只发一次**，「拾取」事件不会再来第二次。
## 不同步的话这条支线会永远卡在第一阶段——
## 而它看起来一切正常：物品在背包里，任务也在，就是推不动。
func _test_hunter_legacy() -> void:
	_assert(_inventory.count_item(&"charm_ward") >= 1,
		"护身符已在背包里（发现遗址时发的）")
	_assert(_inventory.count_item(&"ranger_note") >= 1, "猎人笔记已在背包里")

	_quest_manager.start_quest(&"hunter_legacy")
	var state := _quest_manager.get_state(&"hunter_legacy")
	_assert(state != null, "支线「猎人的遗物」已启动")
	if state == null:
		return
	_assert(state.current_stage >= 1,
		"背包里已有的护身符与笔记补齐了第一阶段（实际阶段 %d）" % state.current_stage)

	var ration_before := _inventory.count_item(&"ration")
	var fire := _find_interactable_by_id(&"campfire")
	if fire != null:
		fire.interact(_player)
	_assert(_quest_manager.is_quest_completed(&"hunter_legacy"), "支线「猎人的遗物」完成")
	_assert(_inventory.count_item(&"ration") == ration_before + 2,
		"支线奖励已发放（口粮 ×2）")


## 涌泉的结晶：拾取守护者的掉落 → 交回营火。
func _test_guardian_crystal() -> void:
	_quest_manager.start_quest(&"guardian_crystal")
	var state := _quest_manager.get_state(&"guardian_crystal")
	_assert(state != null, "支线「涌泉的结晶」已启动")
	if state == null:
		return

	# 守护者前面已经被打死，掉落物在尸体旁边
	var drop := _find_drop(&"anomaly_core")
	_assert(drop != null, "守护者的异常结晶掉落在场景里")
	if drop != null:
		drop.interact(_player)
	_assert(state.current_stage >= 1,
		"拾取结晶后进入回营阶段（实际阶段 %d）" % state.current_stage)

	var aid_before := _inventory.count_item(&"first_aid")
	var fire := _find_interactable_by_id(&"campfire")
	if fire != null:
		fire.interact(_player)
	_assert(_quest_manager.is_quest_completed(&"guardian_crystal"), "支线「涌泉的结晶」完成")
	_assert(_inventory.count_item(&"first_aid") == aid_before + 1,
		"支线奖励已发放（急救包 ×1）")


# ------------------------------------------------------------------ 雾林的世界任务


## 雾林的三条支线：走到地方才启动 → 发现奖励发材料 → 制作 → 交回柴棚。
##
## **每一步都走真实路径**：走进地标（真的触发发现与奖励）、
## 搓绳索与包急救包走真实的制作流程、交回用真实的营火交互。
## 伪造 `EventBus.item_collected.emit(...)` 只能测「收到信号会怎样」，
## 测不到「东西到底拿不拿得到」——而后者才是支线会不会卡死的原因。
##
## **为什么先把发现状态清掉**：发现奖励**只发一次**。
## 前面的用例已经把三个地标走过去了（发现状态早置上了），
## 不清掉的话奖励不会再发，这条链就测不到「发现 → 拿到材料」。
func _test_fog_forest_quests() -> void:
	for quest_id in [&"fog_birch_wood", &"fog_warden_kit", &"fog_deadfall_trail"]:
		_assert(_quest_manager.get_definition(quest_id) != null,
			"雾林支线任务 %s 已注册" % quest_id)

	# 这一组用例会把玩家搬到雾林、歇脚（会记检查点）。
	# **必须复原**：否则后面的用例会跟着跑到雾林里去，
	# 症状会落在毫不相干的地方。
	var saved_position := _player.global_position
	var saved_velocity := _player.velocity
	var saved_camp := GameState.get_last_camp()
	# 发现奖励要发得进背包。测试走到这里时背包基本满了
	# （前面几十个用例收集了十来种东西），发不出去的话
	# 测的就不是「发现 → 拿到材料 → 任务推进」这条链了。
	var saved_capacity := _inventory.capacity
	_inventory.capacity = maxi(saved_capacity, 24)

	await _test_fog_birch_wood()
	await _test_fog_warden_kit()
	await _test_fog_deadfall_trail()

	_inventory.capacity = saved_capacity
	GameState.set_last_camp(saved_camp)
	_player.global_position = saved_position
	_player.velocity = saved_velocity


## 白桦林里的柴：掰干木 → 搓绳索 → 交回柴棚。
func _test_fog_birch_wood() -> void:
	# 发现奖励：白桦林给 2 份干木（正好够搓一根绳索）。
	#
	# **先把发现状态清掉**：奖励只发一次，前面的用例已经走过白桦林了。
	# 清掉之后重新走一遍「第一次发现」，这条链才测得到。
	#
	# **先走进地方，再看任务**：支线是走到那儿才启动的，
	# 顺序反了的话，看到的是「任务还没启动」，而不是「任务没被触发」。
	var wood_before := _inventory.count_item(&"wood")
	GameState.discovered_locations.erase(&"fog_birch_grove")
	await _walk_to_site(&"fog_birch_grove")

	var state := _quest_manager.get_state(&"fog_birch_wood")
	_assert(state != null, "支线「白桦林里的柴」在走进白桦林时启动")
	if state == null:
		return

	_assert(_inventory.count_item(&"wood") == wood_before + 2,
		"发现白桦林 → 拿到 2 份干木（实际多了 %d 份）"
		% (_inventory.count_item(&"wood") - wood_before))
	_assert(state.is_objective_completed(&"gather_birch_wood"),
		"「掰下 2 份干木」完成")

	# 搓绳索：走真实制作流程（2 份干木 → 1 根绳索）。
	var crafting := get_tree().get_first_node_in_group(&"crafting") as CraftingManager
	_assert(crafting != null, "制作管理器已挂载")
	if crafting != null:
		_assert(crafting.craft(&"cord", _inventory), "搓出绳索")
	_assert(state.is_objective_completed(&"twist_cord"), "「搓出 1 根绳索」完成")

	# 交回柴棚：在据点的火塘边歇一脚。
	var fire := _find_campfire(&"fog_wood_shed")
	_assert(fire != null, "柴棚的营火在世界里")
	var battery_before := _inventory.count_item(&"battery")
	if fire != null:
		fire.interact(_player)
	_assert(state.is_completed, "支线「白桦林里的柴」完成")
	_assert(_inventory.count_item(&"battery") == battery_before + 1,
		"支线奖励已发放（电池 ×1）")


## 守林人的旧窝棚：拿草药 → 包急救包 → 交回柴棚。
func _test_fog_warden_kit() -> void:
	# 发现奖励：一把草药 + 两块干木（正好够包一个急救包）。
	var herb_before := _inventory.count_item(&"herb")
	GameState.discovered_locations.erase(&"fog_warden_camp")
	await _walk_to_site(&"fog_warden_camp")

	var state := _quest_manager.get_state(&"fog_warden_kit")
	_assert(state != null, "支线「守林人的旧窝棚」在走进窝棚时启动")
	if state == null:
		return

	_assert(_inventory.count_item(&"herb") == herb_before + 2,
		"发现守林人的旧窝棚 → 拿到 2 份草药（实际多了 %d 份）"
		% (_inventory.count_item(&"herb") - herb_before))

	# 包急救包：2 份草药 + 1 根绳索。绳索先用窝棚给的干木搓出来。
	var crafting := get_tree().get_first_node_in_group(&"crafting") as CraftingManager
	_assert(crafting != null, "制作管理器已挂载")
	if crafting != null:
		_assert(crafting.craft(&"cord", _inventory), "搓出绳索")
		_assert(crafting.craft(&"first_aid", _inventory), "包出急救包")
	_assert(state.is_objective_completed(&"make_first_aid"), "「包好 1 个急救包」完成")

	var fire := _find_campfire(&"fog_wood_shed")
	_assert(fire != null, "柴棚的营火在世界里")
	var ration_before := _inventory.count_item(&"ration")
	if fire != null:
		fire.interact(_player)
	_assert(state.is_completed, "支线「守林人的旧窝棚」完成")
	_assert(_inventory.count_item(&"ration") == ration_before + 1,
		"支线奖励已发放（口粮 ×1）")


## 倒木的新断口：掰干木 → 堆到柴棚 → 回主营地报一声。
func _test_fog_deadfall_trail() -> void:
	# 发现奖励：3 份干木。
	var wood_before := _inventory.count_item(&"wood")
	GameState.discovered_locations.erase(&"fog_deadfall")
	await _walk_to_site(&"fog_deadfall")

	var state := _quest_manager.get_state(&"fog_deadfall_trail")
	_assert(state != null, "支线「倒木的新断口」在走进倒木时启动")
	if state == null:
		return

	_assert(_inventory.count_item(&"wood") == wood_before + 3,
		"发现倒木 → 拿到 3 份干木（实际多了 %d 份）"
		% (_inventory.count_item(&"wood") - wood_before))
	_assert(state.is_objective_completed(&"take_deadfall_wood"),
		"「掰下 3 份干木」完成")

	# 堆到柴棚：在据点的火塘边歇一脚。
	var shed_fire := _find_campfire(&"fog_wood_shed")
	_assert(shed_fire != null, "柴棚的营火在世界里")
	if shed_fire != null:
		shed_fire.interact(_player)
	_assert(state.is_objective_completed(&"stack_at_shed"), "「在柴棚歇脚把柴堆上」完成")

	# 回主营地报一声：这一条交回的是中央营火。
	var main_fire := _find_interactable_by_id(&"campfire")
	_assert(main_fire != null, "中央营火在场景里")
	var aid_before := _inventory.count_item(&"first_aid")
	if main_fire != null:
		main_fire.interact(_player)
	_assert(state.is_completed, "支线「倒木的新断口」完成")
	_assert(_inventory.count_item(&"first_aid") == aid_before + 1,
		"支线奖励已发放（急救包 ×1）")


## 走到某个地点上（真的踩进它的触发器里）。
func _walk_to_site(site_id: StringName) -> void:
	var sites := get_tree().get_first_node_in_group(&"region_sites") as RegionSites
	if sites == null:
		return
	var site := sites.site_by_id(site_id)
	if site == null:
		return
	_player.global_position = Vector3(site.x, _ground_height(site.x, site.z), site.z)
	_player.velocity = Vector3.ZERO
	for _i in range(20):
		await get_tree().physics_frame


## 事件表与运行时一致：管理器加载了哪些事件、表现节点在不在、雾提前的效果。
func _test_world_event_table() -> void:
	var manager := get_tree().get_first_node_in_group(&"world_event_manager") as WorldEventManager
	_assert(manager != null, "世界事件管理器已挂载")
	if manager == null:
		return

	# 事件表（events.json）是唯一事实源：表里几个事件，运行时就该加载几个
	_assert(manager.definition_count() == 4,
		"管理器加载了 4 个事件定义（实际 %d）" % manager.definition_count())
	for event_id in [&"night_bloom", &"creek_surge", &"fog_creep", &"fog_lanterns"]:
		_assert(manager.has_definition(event_id), "事件 %s 已加载" % event_id)

	# 雾提前：夜间 + 下雨 → 条件成立；事件生效 → 能见度下降
	var fog := _find_fog_creep()
	_assert(fog != null, "场景里有「雾提前」的表现节点")
	if fog == null:
		return

	GameState.set_time_of_day(23.0 * 60.0)
	GameState.weather_id = &"rain"
	EventBus.weather_changed.emit(&"rain")
	_assert(manager.conditions_met_for(&"fog_creep"),
		"夜间 + 下雨 → 满足雾提前的条件")

	# **先把可能早就自己开始的事件收掉**：
	# 「夜间 + 下雨」这套条件在整份用例跑的过程中随时成立，
	# 事件可能早就自动开始、把雾压到了 dense_end（55 m）。
	# 那时量到的 before 就是 55，再等 60 帧也不会更浓——
	# 断言「下降」量到的不是下降，是噪声。
	# 所以先强制收事件、把雾放回基准，再从基准量 before。
	var weather := get_tree().get_first_node_in_group(&"weather_controller") as WeatherController
	manager.force_end(&"fog_creep")
	if weather != null:
		weather.set_event_target(-1.0)
	await get_tree().process_frame

	manager.force_start(&"fog_creep")
	await get_tree().process_frame
	_assert(fog.is_active(), "雾提前事件已生效")

	var visibility_before := fog.visibility()
	for i in 60:
		await get_tree().process_frame
	_assert(fog.visibility() < visibility_before,
		"雾提前让能见度下降（%.1f → %.1f）" % [visibility_before, fog.visibility()])

	manager.force_end(&"fog_creep")
	await get_tree().process_frame
	_assert(not fog.is_active(), "雾提前事件结束后表现关闭")


func _assert(condition: bool, message: String) -> void:
	_checks += 1
	if condition:
		print("  PASS  %s" % message)
	else:
		_failures.append(message)
		push_error("  FAIL  %s" % message)


func _fail(message: String) -> void:
	_checks += 1
	_failures.append(message)
	push_error("  FAIL  %s" % message)


func _finish() -> void:
	# 看门狗靠这个标记判断「测试跑完了」。打在这一行的**前面**：
	# 后面还有 `_teardown()` 要拆场景树，那段时间看门狗不该再盯着。
	set_meta("smoke_finished", Time.get_ticks_msec())

	print("")
	print("── 冒烟测试结果 ──")
	print("检查项：%d    失败：%d" % [_checks, _failures.size()])
	if _failures.is_empty():
		print("结果：全部通过")
		await _teardown()
		get_tree().quit(0)
	else:
		for failure in _failures:
			print("  - %s" % failure)
		print("结果：存在失败项")
		await _teardown()
		get_tree().quit(1)


## 退出前主动拆掉场景树。
##
## Godot 关闭阶段的资源释放顺序不稳定：任务系统里绑定了 Callable 的存档提供者
## 会让 quest_state.gd 的脚本资源在退出时仍未释放，偶尔触发访问冲突，
## 表现为测试明明全部通过、退出码却是 0xC0000005。
## 先把场景清干净再退出，可以避开这段不确定的清理过程。
func _teardown() -> void:
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
		_main = null
	await get_tree().process_frame
	await get_tree().process_frame
