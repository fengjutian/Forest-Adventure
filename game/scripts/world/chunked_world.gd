class_name ChunkedWorld
extends Node3D
## 1 km × 1 km 分块世界（docs/technical-design.md §5.1 / docs/open-world-design.md §1）。
##
## 职责：
##  - 持有全局高度场 TerrainField，作为 terrain 分组的高度提供者
##  - 以玩家所在区块为锚点，按距离流式加载 / 卸载地形区块
##  - 给近处区块加碰撞、给中距离区块加植被，远处只保留地形
##  - 把世界种子与「被改动过的区块」写进存档
##
## 内存与耗时都是有界的：同时存在的区块数只由半径决定，与玩家走多远无关。

signal chunk_loaded(coord: Vector2i)
signal chunk_unloaded(coord: Vector2i)
signal world_ready()

const TERRAIN_GROUP := &"terrain"
const WORLD_GROUP := &"chunked_world"

@export var world_seed: int = TerrainField.DEFAULT_SEED
@export var world_size: float = 1024.0
@export var chunk_size: float = 64.0
## 每个区块的网格分段数。40 段 / 64 m = 1.6 m 一格。
##
## 这个值就是地面的「精度」：段数不够时坡面是一块块折面，
## 树影落在坡上的边界也会被网格折线切成锯齿；段数越高，
## 高度函数被还原得越准，代价是顶点数与生成耗时按平方增长。
## 三个实测档位（1080p，225 块全加载）：
##   32 段（2.00 m）— 最省，坡面折面明显
##   40 段（1.60 m）— 默认，折面基本看不出来
##   48 段（1.33 m）— 更顺，但流式加载平均帧再涨约 17%
@export var terrain_resolution: int = 40
@export_range(0, 8) var terrain_radius_chunks: int = 7
@export_range(0, 8) var collision_radius_chunks: int = 2
@export_range(0, 8) var vegetation_radius_chunks: int = 2
@export_range(0, 8) var sparse_vegetation_radius_chunks: int = 5
## 每帧给区块生成的时间预算（毫秒），避免一次性加载时掉帧。
@export var build_budget_ms: float = 3.0
## 启动时同步生成几圈区块，保证出生点附近立刻可站。
@export var initial_radius_chunks: int = 3

var field: TerrainField

var _grid: int = 16
var _chunks: Dictionary = {}          # Vector2i -> WorldChunk
var _queue: Array[Vector2i] = []
var _veg_queue: Array = []
var _collision_queue: Array[Vector2i] = []
var _anchor_chunk: Vector2i = Vector2i(-9999, -9999)
var _refresh_timer: float = 0.0
var _player: Node3D
## 场景里的平行光：树的受光/背光冷暖分离按它的方向算。
var _sun: DirectionalLight3D

var _terrain_mat: StandardMaterial3D
var _painted_mat: StandardMaterial3D
var _sway_mat: ShaderMaterial
var _meshes: Dictionary = {}
## 「别长植被」的区域。作者摆的场所自己登记（见 register_clearance）。
var _clearance_zones: Array[Dictionary] = []


func _enter_tree() -> void:
	add_to_group(TERRAIN_GROUP)
	add_to_group(WORLD_GROUP)

	field = TerrainField.new(world_seed, world_size)
	# 读档前的默认种子就是场景里的种子；读档后由存档覆盖
	if GameState.world_seed > 0 and GameState.world_seed != field.world_seed:
		field.set_seed(int(GameState.world_seed))

	_grid = maxi(1, int(round(world_size / chunk_size)))


func _ready() -> void:
	_terrain_mat = StandardMaterial3D.new()
	_terrain_mat.vertex_color_use_as_albedo = true
	_terrain_mat.roughness = 0.95
	_terrain_mat.metallic = 0.0
	_terrain_mat.specular_mode = BaseMaterial3D.SPECULAR_DISABLED

	_painted_mat = PropKit.painted_material()
	_sway_mat = PropKit.swaying_material()

	# 远景天际线：雾墙之外的一圈山脊剪影。
	#
	# **为什么挂在世界下面而不是主场景**：有几个抓图/探针场景自己拼世界，
	# 挂在世界里才能保证「有世界就有天际线」，不会有的地方有、有的地方空。
	_build_sky_ridge()

	# 种子变更会连带丢弃旧世界的区块改动（见 GameState.set_world_seed）
	GameState.set_world_seed(field.world_seed)

	# **画质档位在建区块之前应用**：地形分段与区块半径决定这个世界长什么样，
	# 建完再改就得重建全部区块（运行中换地形会「跳变」）。
	QualityManager.apply_to_world(self, true)

	_build_initial_chunks()
	EventBus.game_loaded.connect(_on_game_loaded)

	GameLog.info("分块世界就绪", {
		"size": world_size,
		"chunk_size": chunk_size,
		"grid": "%dx%d" % [_grid, _grid],
		"seed": field.world_seed,
	})

	world_ready.emit()


func _process(delta: float) -> void:
	if _player == null or not is_instance_valid(_player):
		_player = get_tree().get_first_node_in_group(&"player") as Node3D

	var anchor := Vector3.ZERO
	if _player != null:
		anchor = _player.global_position
		# 遮挡淡出要知道角色在哪：着色器用「相机→角色」这条线段判断谁真的挡住视线
		if _sway_mat != null:
			_sway_mat.set_shader_parameter(
				"player_pos", _player.global_position + Vector3(0.0, 1.2, 0.0)
			)
	_sync_sun_tint()

	_refresh_timer -= delta
	var anchor_chunk := world_to_chunk(anchor)
	if anchor_chunk != _anchor_chunk or _refresh_timer <= 0.0:
		_refresh_timer = 0.5
		_refresh(anchor_chunk)

	_pump()


## 建远景山脊剪影。
##
## 色调由 `TimeOfDay` 按昼夜推给它（`set_tone`），这里只管把节点建出来。
func _build_sky_ridge() -> void:
	var ridge := SkyRidge.new()
	ridge.name = "SkyRidge"
	add_child(ridge)


## 把太阳的方向与强度推给树的着色器。
##
## **为什么每帧推而不是写死**：太阳会走（昼夜循环），时辰还能被任务锁住；
## 写死的方向只对某一种光线成立。这里的方向取自场景里那盏真实的平行光，
## 着色器画的冷暖分离因此永远和画面里的光一致。
##
## 平行光沿自身 -Z 出射，所以 basis.z 才是「朝太阳」的方向。
func _sync_sun_tint() -> void:
	if _sway_mat == null:
		return
	if _sun == null or not is_instance_valid(_sun):
		_sun = get_tree().get_first_node_in_group(&"sun") as DirectionalLight3D
		if _sun == null:
			return
	_sway_mat.set_shader_parameter("sun_dir", _sun.global_transform.basis.z)
	# 太阳越弱，冷暖分离越弱：夜里只剩环境光，硬套冷暖只会把树染成一块假塑料。
	# 1.15 是正午的太阳能量（time_of_day.gd 里的上限）。
	_sway_mat.set_shader_parameter("sun_strength", clampf(_sun.light_energy / 1.15, 0.0, 1.0))


# ------------------------------------------------------------------ 查询接口

## 全局地面高度。加入 terrain 分组后，出生点、敌人、营地都通过它贴地。
func height_at(x: float, z: float) -> float:
	return field.height_at(x, z)


## 登记一块「别长植被」的地方（作者摆的场所：石龛、柴棚……）。
##
## **为什么要有这个接口，而不是再加一条常量**：营地与守林站的清空半径
## 是 `world_chunk.gd` 里的常量（那两处的坐标也写在世界里），
## 再加一处就等于**同一个坐标有两个来源**——场景挪了、常量没挪，
## 症状是「树穿过屋顶」，而没有任何东西会变红。
## 摆件自己知道自己在哪（节点位置），登记一次就够。
##
## **必须在区块建起来之前登记**：区块的植被是建块时按这组区域筛出来的。
## 场景里的作者节点在 `_ready` 里登记——子节点的 `_ready` 早于世界的
## `_ready`，而初始区块是在世界 `_ready` 里建的，所以来得及。
## （运行时才造出来的地方要清树，得重建那几块，还没做。）
func register_clearance(center: Vector2, radius: float) -> void:
	if radius <= 0.0:
		return
	_clearance_zones.append({"center": center, "radius": radius})
	GameLog.info("登记清林区", {"center": center, "radius": radius})


## 这个位置属于「别长植被」的区域吗。区块生成植被时逐点问它。
func in_clearance(position: Vector2) -> bool:
	for zone: Dictionary in _clearance_zones:
		if position.distance_to(zone["center"]) < float(zone["radius"]):
			return true
	return false


func world_to_chunk(position: Vector3) -> Vector2i:
	var half := world_size * 0.5
	var cx := int(floor((position.x + half) / chunk_size))
	var cz := int(floor((position.z + half) / chunk_size))
	return Vector2i(clampi(cx, 0, _grid - 1), clampi(cz, 0, _grid - 1))


func chunk_origin(coord: Vector2i) -> Vector2:
	var half := world_size * 0.5
	return Vector2(coord.x * chunk_size - half, coord.y * chunk_size - half)


func in_bounds(coord: Vector2i) -> bool:
	return coord.x >= 0 and coord.y >= 0 and coord.x < _grid and coord.y < _grid


func get_chunk(coord: Vector2i) -> WorldChunk:
	return _chunks.get(coord, null)


func is_chunk_loaded(coord: Vector2i) -> bool:
	return _chunks.has(coord)


func loaded_chunk_count() -> int:
	return _chunks.size()


func get_loaded_chunk_coords() -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for coord in _chunks.keys():
		out.append(coord)
	return out


func get_player_chunk() -> Vector2i:
	var anchor := _player.global_position if _player != null else Vector3.ZERO
	return world_to_chunk(anchor)


# ------------------------------------------------------------------ 资源

func terrain_material() -> StandardMaterial3D:
	return _terrain_mat


func painted_material() -> StandardMaterial3D:
	return _painted_mat


func swaying_material() -> ShaderMaterial:
	return _sway_mat


## 树木网格全局缓存：1024 m 世界里同一种树被撒几万次，不能每块都重新拼网格。
##
## 取网格的顺序（docs/forest-pipeline-spec.md §2）：
## 1. 管线产出的 GLB（`AssetLibrary`）——M4 的内容替换就靠这一层；
## 2. 回退到 `PropKit` 的程序化网格——管线没跑过时现有玩法照旧。
func mesh_for(key: String) -> Mesh:
	if _meshes.has(key):
		return _meshes[key]

	var mesh: Mesh = AssetLibrary.mesh_for(key)
	if mesh == null:
		mesh = _procedural_mesh_for(key)

	_meshes[key] = mesh
	return mesh


## PropKit 的程序化网格：管线没有产出该键时的回退。
func _procedural_mesh_for(key: String) -> Mesh:
	var mesh: Mesh = null
	if key.begins_with("pine_"):
		var index := int(key.substr(5))
		mesh = PropKit.make_pine_tree(
			Color(0.27, 0.19, 0.14), Color(0.15, 0.29, 0.17),
			field.world_seed + 131 * (index + 1))
	elif key.begins_with("birch_"):
		var index := int(key.substr(6))
		mesh = PropKit.make_birch_tree(
			Color(0.76, 0.73, 0.66), Color(0.21, 0.32, 0.15),
			field.world_seed + 977 * (index + 1))
	else:
		match key:
			"snag":
				mesh = PropKit.make_dead_tree(Color(0.34, 0.28, 0.22), field.world_seed + 613)
			"log":
				mesh = PropKit.make_fallen_log(field.world_seed + 71)
			"stump":
				mesh = PropKit.make_stump(field.world_seed + 89)
			"rock":
				mesh = PropKit.make_rock(field.world_seed + 5)
			"shrub":
				mesh = PropKit.make_shrub(Color(0.2, 0.32, 0.17))
			"grass":
				mesh = PropKit.make_grass_tuft(Color(0.19, 0.28, 0.12))
			"leaf_litter":
				mesh = PropKit.make_leaf_litter(field.world_seed + 311)
			"pebble":
				mesh = PropKit.make_pebbles(field.world_seed + 457)
			_:
				GameLog.warn("未知的植被网格", {"key": key})
	return mesh


func vegetation_seed(coord: Vector2i) -> int:
	var mixed := field.world_seed ^ (coord.x * 73856093) ^ (coord.y * 19349663)
	return int(abs(mixed) % 2147483647) + 1


# ------------------------------------------------------------------ 流式加载

func _refresh(anchor_chunk: Vector2i) -> void:
	_anchor_chunk = anchor_chunk
	_queue.clear()
	_veg_queue.clear()
	# 清队列必须连带复位 pending，否则会留下没人认领的「排队中」状态（见 _clear_collision_pending）
	_clear_collision_pending()
	_collision_queue.clear()

	# 1. 卸载走远的区块
	var to_unload: Array[Vector2i] = []
	for key in _chunks.keys():
		var coord: Vector2i = key
		if _chebyshev(coord, anchor_chunk) > terrain_radius_chunks:
			to_unload.append(coord)
	for coord in to_unload:
		_unload_chunk(coord)

	# 2. 给已有区块更新碰撞与植被档位
	for key in _chunks.keys():
		var coord: Vector2i = key
		var chunk: WorldChunk = _chunks[coord]
		var distance := _chebyshev(coord, anchor_chunk)
		if distance <= collision_radius_chunks:
			if not chunk.has_collision() and not chunk.collision_pending:
				chunk.collision_pending = true
				_collision_queue.append(coord)
		elif chunk.has_collision():
			chunk.ensure_collision(false)

		var band := _band_for(distance)
		if chunk.vegetation_band != band:
			_veg_queue.append({"coord": coord, "band": band})

	# 3. 近处优先排队缺失的区块
	for ring in range(terrain_radius_chunks + 1):
		for coord in _ring_coords(anchor_chunk, ring):
			if not _chunks.has(coord):
				_queue.append(coord)


## 复位所有区块的「碰撞排队中」标记。
##
## 只清队列不复位会留下这种区块：它被排进过碰撞队列，但还没轮到 _pump 取走，
## 下一次 _refresh 就把队列清空了。此后它永远带着 collision_pending = true，
## 而 `_refresh()` 只在 `not pending` 时才重新入队 —— 于是这块地形直到卸载
## 都不会有碰撞，玩家走进去直接掉出世界。帧率越低、一次刷新排进越多块，越容易命中。
##
## 复位是安全的：`_refresh()` 每次都会按当前距离重新计算该谁排队，
## 不变量因此变成「pending 为真 ⇒ 坐标仍在 _collision_queue 里」。
func _clear_collision_pending() -> void:
	for key in _chunks.keys():
		var chunk: WorldChunk = _chunks[key]
		if chunk.collision_pending:
			chunk.collision_pending = false


func _pump() -> void:
	# 碰撞优先：脚下这块地必须尽快能站人
	if not _collision_queue.is_empty():
		var collision_coord: Vector2i = _collision_queue.pop_front()
		if _chunks.has(collision_coord):
			var chunk: WorldChunk = _chunks[collision_coord]
			chunk.collision_pending = false
			if _chebyshev(collision_coord, _anchor_chunk) <= collision_radius_chunks:
				chunk.ensure_collision(true)

	if not _queue.is_empty():
		var start := Time.get_ticks_usec()
		var built := 0
		while not _queue.is_empty() and built < 2:
			var coord: Vector2i = _queue.pop_front()
			if _chunks.has(coord) or not in_bounds(coord):
				continue
			_build_chunk(coord)
			built += 1
			if (Time.get_ticks_usec() - start) > build_budget_ms * 1000.0:
				break

	if not _veg_queue.is_empty():
		var veg_start := Time.get_ticks_usec()
		var veg_built := 0
		while not _veg_queue.is_empty() and veg_built < 1:
			var job: Dictionary = _veg_queue.pop_front()
			var coord: Vector2i = job["coord"]
			if not _chunks.has(coord):
				continue
			_chunks[coord].build_vegetation(int(job["band"]))
			veg_built += 1
			if (Time.get_ticks_usec() - veg_start) > build_budget_ms * 1000.0:
				break


func _build_chunk(coord: Vector2i) -> WorldChunk:
	var chunk := WorldChunk.new()
	chunk.setup(self, coord, chunk_size, terrain_resolution)
	add_child(chunk)
	chunk.build_terrain()

	var override := GameState.get_chunk_modification(coord)
	if not override.is_empty():
		chunk.apply_override(override)

	_chunks[coord] = chunk
	chunk_loaded.emit(coord)
	return chunk


func _unload_chunk(coord: Vector2i) -> void:
	if not _chunks.has(coord):
		return
	var chunk: WorldChunk = _chunks[coord]
	_chunks.erase(coord)
	chunk.queue_free()
	chunk_unloaded.emit(coord)


func _build_initial_chunks() -> void:
	var center := world_to_chunk(Vector3.ZERO)
	_anchor_chunk = center
	var radius := clampi(initial_radius_chunks, 0, terrain_radius_chunks)
	for ring in range(radius + 1):
		for coord in _ring_coords(center, ring):
			if not _chunks.has(coord):
				_build_chunk(coord)

	# 出生点周围同步建碰撞：玩家在下一帧就会被放下来，不能等分帧队列
	for key in _chunks.keys():
		var coord: Vector2i = key
		if _chebyshev(coord, center) <= collision_radius_chunks:
			_chunks[coord].ensure_collision(true)
	# 出生点的植被先排上队（下一帧起按预算逐块生成）
	_refresh(center)


func _band_for(distance: int) -> int:
	if distance <= vegetation_radius_chunks:
		return WorldChunk.BAND_FULL
	if distance <= sparse_vegetation_radius_chunks:
		return WorldChunk.BAND_SPARSE
	return -1


func _chebyshev(a: Vector2i, b: Vector2i) -> int:
	return maxi(absi(a.x - b.x), absi(a.y - b.y))


func _ring_coords(center: Vector2i, ring: int) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	for dz in range(-ring, ring + 1):
		for dx in range(-ring, ring + 1):
			if maxi(absi(dx), absi(dz)) != ring:
				continue
			var coord := center + Vector2i(dx, dz)
			if in_bounds(coord):
				out.append(coord)
	return out


# ------------------------------------------------------------------ 存档

## 记录某区块被永久改动（例如整块植被被清空）。重建区块时自动应用。
func mark_chunk_modified(coord: Vector2i, state_data: Dictionary) -> void:
	if not in_bounds(coord):
		return
	GameState.mark_chunk_modified(coord, state_data)
	rebuild_chunk(coord)


## 改变地形网格密度并重建当前加载的区块（画质设置用）。
##
## 地形顶点数随密度平方增长：32 段 / 64 m 是 2 m 一格，48 段是 1.33 m 一格。
## 重建是同步的，调用方应放在加载阶段或设置界面里，不要在跑图途中调用。
func set_terrain_resolution(resolution: int) -> void:
	var clamped := clampi(resolution, 8, 128)
	if clamped == terrain_resolution:
		return
	terrain_resolution = clamped
	for coord in get_loaded_chunk_coords():
		rebuild_chunk(coord)


## 强制重建某区块。用于应用存档改动，也用于确定性测试。
func rebuild_chunk(coord: Vector2i, immediate: bool = true) -> void:
	if _chunks.has(coord):
		var chunk: WorldChunk = _chunks[coord]
		_chunks.erase(coord)
		remove_child(chunk)
		chunk.queue_free()
	if not in_bounds(coord):
		return
	if immediate:
		var fresh := _build_chunk(coord)
		_refresh_vegetation_for(fresh)
		if _chebyshev(coord, _anchor_chunk) <= collision_radius_chunks:
			fresh.ensure_collision(true)
	else:
		_queue.append(coord)


func _refresh_vegetation_for(chunk: WorldChunk) -> void:
	var band := _band_for(_chebyshev(chunk.coord, _anchor_chunk))
	chunk.build_vegetation(band)


func _on_game_loaded(_slot: int) -> void:
	var saved_seed := int(GameState.world_seed)
	if saved_seed <= 0:
		# 旧存档没有种子：沿用当前世界，并把它写回存档。
		#
		# 这里刻意不进 set_world_seed()：那个 API 会清空区块改动，而旧存档的改动
		# 恰恰是唯一线索——它产生时场景种子就是现在这个。只能沿用并记一条警告，
		# 不能因为「无法证实归属」就把玩家的修改扔掉。
		GameState.world_seed = field.world_seed
		if not GameState.chunk_modifications.is_empty():
			GameLog.warn("旧存档缺少世界种子，区块改动按当前种子沿用", {
				"seed": field.world_seed,
				"count": GameState.chunk_modifications.size(),
			})
	elif saved_seed != field.world_seed:
		# 存档来自另一张地图：换种子并整世界重建
		field.set_seed(saved_seed)
		world_seed = saved_seed
		_meshes.clear()
		_clear_chunks()
		_build_initial_chunks()
		GameLog.info("世界种子已按存档切换", {"seed": saved_seed})
		return

	# 同一种子：把存档里记录过改动的区块重建一遍
	for key in _chunks.keys():
		var coord: Vector2i = key
		var override := GameState.get_chunk_modification(coord)
		if not override.is_empty():
			rebuild_chunk(coord)


func _clear_chunks() -> void:
	for key in _chunks.keys():
		var chunk: WorldChunk = _chunks[key]
		remove_child(chunk)
		chunk.queue_free()
	_chunks.clear()
	_queue.clear()
	_veg_queue.clear()
	_collision_queue.clear()
