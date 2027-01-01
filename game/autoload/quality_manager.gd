extends Node
## 画质档位（docs/quality-tiers.md）。
##
## 档位是**声明**（`game/resources/quality/*.tres`），这里负责把它落到引擎上。
##
## 落点分三处：
## 1. **视口**：渲染缩放、MSAA。
## 2. **场景**：平行光阴影（太阳）。
## 3. **世界**：区块半径、生成预算、地形分段。
##
## **地形分段下次启动才生效**：改了要重建全部区块，
## 运行中换会让地形「跳变」——那种「切了档但地形没变」的半吊子体验比不切更糟。
## 所以切档时立刻生效的是渲染与半径类旋钮；地形分段留到下次启动
## （档位本身落盘，启动时先读档再建世界，所以下次启动自然就对了）。
##
## 切档是**纯表现**的事：不影响存档、不影响玩法、不影响任务。

const PRESET_DIR := "res://resources/quality"
const DEFAULT_PRESET_ID := &"high"

## 换档时发出。参数是新档位。
signal preset_changed(preset: QualityPreset)

var _presets: Dictionary = {}
var _current: QualityPreset = null
## 地形分段是否与「世界建好时用的那一版」不同——
## 不同的话界面上要写明「下次启动生效」。
var _terrain_resolution_pending: bool = false
## 本次运行的档位覆盖（命令行 / 测量脚本用）。优先级高于存档。
var _startup_override: StringName = &""


func _init() -> void:
	# **在 `_init` 里读档，不在 `_ready` 里。**
	#
	# Godot 的就绪顺序有个坑：**自动加载的 `_ready` 比主场景的 `_init` 还晚**。
	# 主场景是在 `SceneTree::initialize()` 之后才被实例化的，
	# 而自动加载节点的 `_ready` 是等根节点 `_propagate_ready` 时才触发——
	# 也就是说，主场景的 `_init` 跑的时候，自动加载里的状态**还没就绪**。
	#
	# 后果很具体：测量脚本在 `_init` 里切画质档位时，
	# 档位表还没读进来 → 切不动 → 世界按默认档建。
	# 所以档位表必须在 `_init` 里读（自动加载比主场景先实例化）。
	_load_presets()


func _ready() -> void:
	if _presets.is_empty():
		GameLog.error("没有可用的画质档位", {"dir": PRESET_DIR})
		return
	var wanted := _startup_override
	if wanted == &"":
		wanted = SettingsManager.quality_preset
	if not _presets.has(wanted):
		GameLog.warn("存档里的画质档位不存在，用默认档", {"wanted": String(wanted)})
		wanted = DEFAULT_PRESET_ID
	if _current != null and _current.preset_id == wanted:
		# 启动覆盖里已经选好了（测量脚本那条路径）。
		# **但场景树现在才有**，所以引擎旋钮还得再落一遍。
		_apply_to_viewport(_current)
		_apply_to_sun(_current)
		_apply_to_world_knobs(_current, true)
		return
	_apply_preset(wanted, true)


# ---------------------------------------------------------------- 对外接口


## 当前档位。
func current_preset() -> QualityPreset:
	return _current


## 全部档位 id（按显示顺序：低 → 高）。
func preset_ids() -> Array[StringName]:
	var ordered: Array[QualityPreset] = []
	for preset in _presets.values():
		ordered.append(preset)
	ordered.sort_custom(func(a: QualityPreset, b: QualityPreset) -> bool:
		return a.sort_order < b.sort_order)
	var ids: Array[StringName] = []
	for preset in ordered:
		ids.append(preset.preset_id)
	return ids


## 按 id 取档位。
func preset_by_id(preset_id: StringName) -> QualityPreset:
	return _presets.get(preset_id, null)


## 切档。返回 false 表示 id 不存在（没切）。
func apply_preset_id(preset_id: StringName) -> bool:
	if not _presets.has(preset_id):
		return false
	if _current != null and _current.preset_id == preset_id:
		return true
	_apply_preset(preset_id, false)
	return true


## **本次运行**的档位覆盖（测量脚本 / 命令行用）。
##
## 必须在主场景的 `_init` 里调用——那时世界还没建，
## 地形分段与区块半径能按这一档来。
## 优先级高于存档：不写盘，也不影响玩家下次启动的设置。
func set_startup_override(preset_id: StringName) -> bool:
	if not _presets.has(preset_id):
		return false
	_startup_override = preset_id
	if _current == null or _current.preset_id != preset_id:
		_apply_preset(preset_id, true)
	return true


## 主场景就绪后调一次。
##
## 自动加载比场景先就绪，所以自动加载那一刻**太阳还不存在**，
## 场景级的旋钮（阴影）要等场景建好才能落。
func apply_scene() -> void:
	if _current == null:
		return
	_apply_to_sun(_current)
	_apply_to_environment(_current)
	_apply_to_world_knobs(_current, false)


## 地形分段是不是「要下次启动才生效」。
func is_terrain_pending() -> bool:
	return _terrain_resolution_pending


# ---------------------------------------------------------------- 应用


func _apply_preset(preset_id: StringName, initial: bool) -> void:
	var preset: QualityPreset = _presets[preset_id]
	_current = preset
	_apply_to_viewport(preset)
	_apply_to_sun(preset)
	_apply_to_environment(preset)
	# 启动时（initial=true）可以把地形分段一起落下去；
	# 运行中切档**不能**改地形分段——改了要重建全部区块，地形会「跳变」。
	_apply_to_world_knobs(preset, initial)
	GameLog.info("画质档位已应用", {
		"preset": String(preset.preset_id),
		"initial": initial,
		"resolution_scale": preset.resolution_scale,
		"msaa": preset.msaa,
	})
	preset_changed.emit(preset)


## 视口：渲染缩放与 MSAA。
func _apply_to_viewport(preset: QualityPreset) -> void:
	# `get_viewport()` / `get_tree()` 在节点**不在场景树里**时会自己报错
	# （不是返回 null），所以先问 `is_inside_tree()`。
	if not is_inside_tree():
		return
	var viewport := get_viewport()
	if viewport == null:
		return
	viewport.scaling_3d_scale = preset.resolution_scale
	if preset.resolution_scale < 1.0:
		# 缩放模式必须是插值型的，否则缩放根本不生效。
		# （Godot 4.6 的枚举名是 SCALING_3D_MODE_*，4.4 及以前叫 SCALING_3D_*。）
		viewport.scaling_3d_mode = Viewport.SCALING_3D_MODE_BILINEAR
	viewport.msaa_3d = _msaa_mode(preset.msaa)


## 太阳：阴影开关与阴影距离。
func _apply_to_sun(preset: QualityPreset) -> void:
	if not is_inside_tree():
		return
	for node in get_tree().get_nodes_in_group(&"sun"):
		var sun := node as DirectionalLight3D
		if sun == null:
			continue
		sun.shadow_enabled = preset.shadows_enabled
		sun.directional_shadow_max_distance = preset.shadow_distance


## 环境：辉光与体积雾。
##
## 这两个是**场景级**旋钮（写在 Environment 资源上），和太阳一样：
## 自动加载那一刻环境还没建好，所以真正生效是在 `apply_scene()`。
##
## **只写开关，不写参数**：强度、密度、颜色归 `TimeOfDay`（美术），
## 档位只决定「开不开」「关不关」——两个主人抢同一个属性的事不能干。
func _apply_to_environment(preset: QualityPreset) -> void:
	if not is_inside_tree():
		return
	for node in get_tree().get_nodes_in_group(&"world_environment"):
		var world_environment := node as WorldEnvironment
		if world_environment == null or world_environment.environment == null:
			continue
		world_environment.environment.glow_enabled = preset.glow_enabled
		world_environment.environment.volumetric_fog_enabled = preset.volumetric_fog_enabled


## 世界：区块半径与生成预算。**地形分段不在这里**——
## 它只在世界建好之前应用（见 `apply_to_world`）。
func _apply_to_world_knobs(preset: QualityPreset, include_terrain_resolution: bool) -> void:
	if not is_inside_tree():
		return
	for node in get_tree().get_nodes_in_group(&"chunked_world"):
		var world := node as ChunkedWorld
		if world == null:
			continue
		apply_to_world(world, include_terrain_resolution)


## 把档位落到分块世界上。
##
## `include_terrain_resolution` 为 false 时**不改地形分段**——
## 改了要重建全部区块，运行中换地形会「跳变」。
func apply_to_world(world: ChunkedWorld, include_terrain_resolution: bool = true) -> void:
	if world == null or _current == null:
		return
	var preset := _current
	if include_terrain_resolution:
		world.terrain_resolution = preset.terrain_resolution
		_terrain_resolution_pending = false
	else:
		_terrain_resolution_pending = world.terrain_resolution != preset.terrain_resolution
	world.terrain_radius_chunks = preset.terrain_radius_chunks
	world.collision_radius_chunks = preset.collision_radius_chunks
	world.vegetation_radius_chunks = preset.vegetation_radius_chunks
	world.sparse_vegetation_radius_chunks = preset.sparse_vegetation_radius_chunks
	world.build_budget_ms = preset.build_budget_ms


# ---------------------------------------------------------------- 工具


func _load_presets() -> void:
	_presets.clear()
	var dir := DirAccess.open(PRESET_DIR)
	if dir == null:
		GameLog.error("找不到画质档位目录", {"dir": PRESET_DIR})
		return
	var files := dir.get_files()
	files.sort()  # 文件名排序：high / low / medium → 顺序不保证，按 display 再排
	for file_name in files:
		if not file_name.ends_with(".tres"):
			continue
		var preset := load(PRESET_DIR.path_join(file_name)) as QualityPreset
		if preset == null:
			GameLog.warn("画质档位资源类型不对", {"file": file_name})
			continue
		if preset.preset_id == &"":
			GameLog.warn("画质档位缺 preset_id", {"file": file_name})
			continue
		_presets[preset.preset_id] = preset


## 采样数 → Viewport 的 MSAA 枚举。
##
## 预设里存的是「几倍采样」（0/2/4/8，读起来直观），
## 引擎的枚举是 0/1/2/3，两边不是一回事，必须翻译。
func _msaa_mode(samples: int) -> int:
	match samples:
		2:
			return Viewport.MSAA_2X
		4:
			return Viewport.MSAA_4X
		8:
			return Viewport.MSAA_8X
	return Viewport.MSAA_DISABLED
