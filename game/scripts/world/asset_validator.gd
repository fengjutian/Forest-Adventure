class_name AssetValidator
extends RefCounted
## 生成资产的导入检查器（docs/forest-pipeline-spec.md §8）。
##
## **这个类只读、只报告，不改任何文件。** 它回答一个问题：
## 「仓库里这份 manifest 描述的资产，和磁盘上真正的 GLB 对得上吗？」
##
## 检查项一共 14 条，分三级（development-plan.md §5）：
##
## - P0：阻断。资产根本不能用（文件对不上、超预算、缺键）。
## - P1：阻断。资产能用但不对（原点没贴地、几何高度与声明不符）。
## - P2：只记录。命名不规范、manifest 带 warning。
##
## 为什么要独立于 manifest 自查：manifest 是管线写的，
## 它自己声称「这个文件有 62 个三角面」并没什么意义——
## 真正要紧的是**磁盘上的那个 GLB 到底长什么样**。
## 这一轮开发里正是这一层抓住了两个真 bug：
## manifest 的包围盒写的是 Blender 的 Z-up 坐标，
## 以及六个 builder 把竖直偏移写进了水平分量。
##
## **键表不在这里抄。** §4.1 的键表由 Python 侧导出成
## `game/tests/fixtures/asset_table.json`，本类只读不抄——
## 抄过一次就漏了 `grass_tuft`，而且「变体字母」的推导规则抄一次就要抄两遍。
## 契约文件漂移由 Python 侧的 `tests/test_asset_table.py` 拦下。

const LEVEL_P0 := "P0"
const LEVEL_P1 := "P1"
const LEVEL_P2 := "P2"

## 键表契约文件（Python 侧生成，tests/test_asset_table.py 断言不漂移）。
const TABLE_PATH := "res://tests/fixtures/asset_table.json"

## 管线版本契约文件（Python 侧生成）。
const VERSION_PATH := "res://tests/fixtures/generator_version.json"

## 几何高度允许的相对误差。
##
## 几何高度按构造应当**正好等于**声明的 height_m，所以 5% 足够；
## 留一点余量是为了容忍浮点与四舍五入。
const HEIGHT_TOLERANCE := 0.05

## 原点贴地的容差（米）：草叶与岩石的底面会探进土里一点，这是对的。
const GROUND_TOLERANCE := 0.05

## manifest 声明的包围盒与 GLB 真实包围盒的允许偏差（米）。
const BOUNDS_TOLERANCE := 0.01


## 跑完整检查。
##
## `manifest_path` 用 res:// 路径；`spec_path` 是 SceneSpec（可选，
## 拿不到时依赖 SceneSpec 的检查项会被跳过并记一条 P2）。
## 返回 `{ok, issues, checks_run, summary}`。
static func validate(manifest_path: String, spec_path: String = "", verbose: bool = false) -> Dictionary:
	var issues: Array = []
	var checks_run := 0

	var manifest := _read_json(manifest_path)
	if manifest.is_empty():
		issues.append(_issue(LEVEL_P0, 1, "manifest 缺失或不是合法 JSON", {"path": manifest_path}))
		return _result(issues, checks_run)

	var spec := _read_json(spec_path) if not spec_path.is_empty() else {}
	if not spec_path.is_empty() and spec.is_empty():
		issues.append(_issue(LEVEL_P2, 0, "读不到 SceneSpec，依赖它的检查项已跳过", {"path": spec_path}))

	var table := _read_json(TABLE_PATH)
	if table.is_empty():
		issues.append(_issue(LEVEL_P0, 2,
			"读不到键表契约文件，检查项 2 与 11 无法执行", {"path": TABLE_PATH}))

	if verbose:
		print("  · 检查项 1：manifest 结构")
	checks_run += _check_manifest_structure(manifest, issues)

	if verbose:
		print("  · 检查项 2：键表")
	checks_run += _check_keys(table, manifest, spec, issues)

	if verbose:
		print("  · 检查项 3：文件存在性与 sha256")
	checks_run += _check_files(manifest, manifest_path, issues)

	if verbose:
		print("  · 检查项 4/5/7/8/10：真实几何")
	checks_run += _check_geometry(manifest, manifest_path, spec, table, issues)

	if verbose:
		print("  · 检查项 6：碰撞代理")
	checks_run += _check_collision(table, manifest, issues)

	if verbose:
		print("  · 检查项 9：材质 / 纹理 / 体积预算")
	checks_run += _check_budget(manifest, spec, issues)

	if verbose:
		print("  · 检查项 11：文件命名")
	checks_run += _check_naming(table, manifest, issues)

	if verbose:
		print("  · 检查项 12：派生种子")
	checks_run += _check_seed_report(manifest, manifest_path, issues)

	if verbose:
		print("  · 检查项 13：管线版本")
	checks_run += _check_generator_version(manifest, issues)

	if verbose:
		print("  · 检查项 14：warnings")
	checks_run += _check_warnings(manifest, issues)

	return _result(issues, checks_run)


# ------------------------------------------------------------------ 检查项 1


## §7 结构：必备字段齐全，assets 是数组。
static func _check_manifest_structure(manifest: Dictionary, issues: Array) -> int:
	var required: Array[String] = [
		"manifest_version", "schema_version", "generator_version",
		"seed", "region_id", "assets", "totals",
	]
	for field in required:
		if not manifest.has(field):
			issues.append(_issue(LEVEL_P0, 1, "manifest 缺少字段 '%s'" % field))
	if not manifest.has("assets") or not (manifest["assets"] is Array):
		issues.append(_issue(LEVEL_P0, 1, "manifest 的 assets 必须是数组"))
	elif (manifest["assets"] as Array).is_empty():
		issues.append(_issue(LEVEL_P0, 1, "manifest 的 assets 是空的"))
	return 1


# ------------------------------------------------------------------ 检查项 2


## §4.1 键表：manifest 里的键都要认识，而且该有的键一个不能少。
##
## **缺键一律 P0**，这是 spec §8 检查项 2 的口径（决策 D2）：
##
## - 植被键（13 个）由管线产出，缺了就等于资产永远不会被生产出来。
## - 道具键（16 个）同样由管线产出（M3-3 起接管 `PropKit.make_prop()` 的几何），
##   缺了同样是资产不存在。
##
## 两条接缝的产物都进了 manifest，所以缺键的后果一样：都是资产不存在。
##
## 未知键一律 P0：manifest 里出现键表之外的东西，说明两侧对不上。
static func _check_keys(table: Dictionary, manifest: Dictionary, spec: Dictionary, issues: Array) -> int:
	if table.is_empty():
		return 0

	var vegetation: Array = table.get("vegetation_keys", [])
	var props: Array = table.get("prop_keys", [])

	var present: Array[String] = []
	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		if key.is_empty():
			issues.append(_issue(LEVEL_P0, 2, "资产条目缺少 key"))
			continue
		present.append(key)
		if not (table.get("keys", []) as Array).has(key):
			issues.append(_issue(LEVEL_P0, 2, "未知资产键 '%s'（不在 §4.1 的键表内）" % key))

	for key in vegetation:
		if not present.has(str(key)):
			issues.append(_issue(LEVEL_P0, 2, "缺少管线必须产出的植被键 '%s'" % str(key)))
	for key in props:
		if not present.has(str(key)):
			issues.append(_issue(LEVEL_P0, 2, "缺少管线必须产出的道具键 '%s'" % str(key)))

	# SceneSpec 声明了、但 manifest 里没有的键：规格与产物不一致。
	if not spec.is_empty():
		for key in _spec_keys(spec):
			if not present.has(key) and (vegetation.has(key) or props.has(key)):
				issues.append(_issue(LEVEL_P1, 2,
					"SceneSpec 声明了 '%s'，manifest 里没有" % key))
	return 1


# ------------------------------------------------------------------ 检查项 3


## 每个文件存在，sha256 与字节数与 manifest 一致。
static func _check_files(manifest: Dictionary, manifest_path: String, issues: Array) -> int:
	var base_dir := manifest_path.get_base_dir()
	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		for file_entry in (entry as Dictionary).get("files", []):
			if not (file_entry is Dictionary):
				continue
			var relative := str((file_entry as Dictionary).get("path", ""))
			if relative.is_empty():
				issues.append(_issue(LEVEL_P0, 3, "资产 '%s' 的文件条目缺少 path" % key))
				continue
			var path := base_dir.path_join(relative)
			if not FileAccess.file_exists(path):
				issues.append(_issue(LEVEL_P0, 3, "文件不存在：%s" % relative, {"key": key}))
				continue
			var expected := str((file_entry as Dictionary).get("sha256", ""))
			if not expected.is_empty():
				var actual := FileAccess.get_sha256(path)
				if actual != expected:
					issues.append(_issue(LEVEL_P0, 3,
						"sha256 与 manifest 不一致：%s" % relative,
						{"key": key, "manifest": expected, "实际": actual}))
			var expected_bytes := int((file_entry as Dictionary).get("bytes", -1))
			if expected_bytes >= 0:
				var actual_bytes := FileAccess.get_file_as_bytes(path).size()
				if actual_bytes != expected_bytes:
					issues.append(_issue(LEVEL_P0, 3,
						"字节数与 manifest 不一致：%s" % relative,
						{"key": key, "manifest": expected_bytes, "实际": actual_bytes}))
	return 1


# ------------------------------------------------------------------ 检查项 4/5/7/8/10


## 几何相关的检查：三角面、LOD、顶点色、原点、尺寸。
##
## 三角面与包围盒都从**磁盘上的 GLB** 重新算，不信 manifest 里的数字。
## 预算也按真实三角面判定——manifest 声称自己没超预算没有意义。
static func _check_geometry(
	manifest: Dictionary, manifest_path: String, spec: Dictionary, table: Dictionary, issues: Array
) -> int:
	var base_dir := manifest_path.get_base_dir()
	var declared := _spec_asset_map(spec)
	var budget: Dictionary = spec.get("budget", {}) if not spec.is_empty() else {}
	var max_tris_lod0 := int(budget.get("max_tris_lod0_per_asset", 0))
	var max_tris_lod1 := int(budget.get("max_tris_lod1_per_asset", 0))

	# 每个键允许的埋入深度（米）。键表契约里的 ground_sink_m。
	var sinks: Dictionary = {}
	for entry in table.get("assets", []):
		if not (entry is Dictionary):
			continue
		var info := entry as Dictionary
		sinks[str(info.get("key", ""))] = float(info.get("ground_sink_m", 0.0))

	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var asset := entry as Dictionary
		var key := str(asset.get("key", ""))
		var files: Array = asset.get("files", [])
		if files.is_empty():
			issues.append(_issue(LEVEL_P0, 5, "资产 '%s' 没有任何 LOD 文件" % key))
			continue

		# --- 逐个 LOD 把真实网格量出来
		var lods: Array[int] = []
		var real_tris: Array[int] = []
		var mesh_by_lod: Dictionary = {}
		for file_entry in files:
			if not (file_entry is Dictionary):
				continue
			var lod := int((file_entry as Dictionary).get("lod", -1))
			lods.append(lod)
			var glb_path := base_dir.path_join(str((file_entry as Dictionary).get("path", "")))
			var mesh := _load_mesh(glb_path)
			if mesh == null:
				issues.append(_issue(LEVEL_P0, 3,
					"资产 '%s' 的 GLB 读不出网格：%s" % [key, str((file_entry as Dictionary).get("path", ""))]))
				real_tris.append(0)
				continue
			real_tris.append(_triangle_count(mesh))
			mesh_by_lod[lod] = mesh

		if not mesh_by_lod.has(0):
			issues.append(_issue(LEVEL_P0, 5, "资产 '%s' 缺少 LOD0 文件" % key))

		# --- 检查项 5：LOD 编号连续升序
		for i in range(1, lods.size()):
			if lods[i] <= lods[i - 1]:
				issues.append(_issue(LEVEL_P0, 5,
					"资产 '%s' 的 LOD 编号不是连续升序：%s" % [key, str(lods)]))
				break

		# --- 检查项 5：三角面随 LOD 递减（按真实值）
		for i in range(1, real_tris.size()):
			if real_tris[i] > real_tris[i - 1]:
				issues.append(_issue(LEVEL_P0, 5,
					"资产 '%s' 的三角面没有随 LOD 递减（真实值 %s）" % [key, str(real_tris)]))
				break

		# --- 检查项 5：LOD 数量与 SceneSpec 声明一致
		if declared.has(key):
			var want: Array = (declared[key] as Dictionary).get("lods", [])
			if not want.is_empty():
				# SceneSpec 的 LOD 号是 JSON 数字，解析成 float；manifest 里是 int。
				# 直接比数组会因 0.0 与 0 不相等而误判，所以先统一成整数。
				var want_ints: Array[int] = []
				for value in want:
					want_ints.append(int(value))
				var got_ints: Array[int] = []
				for value in lods:
					got_ints.append(value)
				if want_ints != got_ints:
					issues.append(_issue(LEVEL_P0, 5,
						"资产 '%s' 的 LOD 数量与 SceneSpec 声明不一致：声明 %s，实际 %s"
						% [key, str(want_ints), str(got_ints)]))

		# --- 检查项 4：真实三角面 vs manifest 声称 vs 预算
		var claimed: Dictionary = asset.get("tris", {})
		for i in range(lods.size()):
			var lod := lods[i]
			var claimed_tris := int(claimed.get("lod%d" % lod, 0))
			if claimed_tris > 0 and real_tris[i] != claimed_tris:
				issues.append(_issue(LEVEL_P0, 4,
					"资产 '%s' 的 LOD%d 三角面与 manifest 不符：manifest %d，实际 %d"
					% [key, lod, claimed_tris, real_tris[i]]))
			if lod == 0 and max_tris_lod0 > 0 and real_tris[i] > max_tris_lod0:
				issues.append(_issue(LEVEL_P0, 4,
					"资产 '%s' 的 LOD0 三角面 %d 超过预算 %d" % [key, real_tris[i], max_tris_lod0]))
			if lod == 1 and max_tris_lod1 > 0 and real_tris[i] > max_tris_lod1:
				issues.append(_issue(LEVEL_P0, 4,
					"资产 '%s' 的 LOD1 三角面 %d 超过预算 %d" % [key, real_tris[i], max_tris_lod1]))

		# --- 检查项 7 / 8 / 10：看 LOD0 的真实网格
		var mesh0: Mesh = mesh_by_lod.get(0, null)
		if mesh0 == null:
			continue

		if str(manifest.get("material_mode", "")) == "vertex_color":
			var colors := _vertex_colors(mesh0)
			if colors.is_empty():
				issues.append(_issue(LEVEL_P0, 7, "资产 '%s' 没有 COLOR_0 顶点色" % key))
			else:
				var all_white := true
				for c in colors:
					if c.r < 0.98 or c.g < 0.98 or c.b < 0.98:
						all_white = false
						break
				# 自发光资产的 albedo 来自运行时的自发光材质（material_override），
				# 顶点色是白的**才是对的**——玻璃罩本来就该是白的，
				# 颜色是运行时给的。带 emissive 标签的键豁免这一条。
				if all_white and not _has_tag(asset, "emissive"):
					issues.append(_issue(LEVEL_P0, 7, "资产 '%s' 的顶点色全是白色" % key))

		# --- 检查项 8：原点贴地（§4.2 的接触面约定）
		#
		# 允许的下探深度 = max(通用容差, 键表声明的埋入深度)。
		# 通用容差覆盖「草叶、岩石的底面探进土里一点」；
		# 键表里的 ground_sink_m 覆盖**刻意**埋进去的造型
		# （营火石圈：石头下半截埋进土里才像嵌在地上）。
		var sink_allowance: float = float(sinks.get(key, 0.0))
		var allowed_sink: float = maxf(GROUND_TOLERANCE, sink_allowance)
		var aabb := mesh0.get_aabb()
		if aabb.position.y < -allowed_sink:
			issues.append(_issue(LEVEL_P1, 8,
				"资产 '%s' 的原点没贴地：min.y = %.4f（最多允许下探 %.3f m）"
				% [key, aabb.position.y, allowed_sink]))

		# --- 检查项 8：manifest 声明的包围盒要跟真实几何一致（运行时 Y-up 坐标系）
		var declared_bounds: Dictionary = asset.get("bounds", {})
		if not declared_bounds.is_empty():
			var min_arr: Array = declared_bounds.get("min", [])
			var max_arr: Array = declared_bounds.get("max", [])
			if min_arr.size() == 3 and max_arr.size() == 3:
				var real_min := Vector3(aabb.position.x, aabb.position.y, aabb.position.z)
				var real_max := real_min + aabb.size
				var want_min := Vector3(float(min_arr[0]), float(min_arr[1]), float(min_arr[2]))
				var want_max := Vector3(float(max_arr[0]), float(max_arr[1]), float(max_arr[2]))
				if real_min.distance_to(want_min) > BOUNDS_TOLERANCE \
						or real_max.distance_to(want_max) > BOUNDS_TOLERANCE:
					issues.append(_issue(LEVEL_P1, 8,
						"资产 '%s' 的包围盒声明与 GLB 真实几何不符：声明 min %s / max %s，实际 min %s / max %s"
						% [key, str(want_min), str(want_max), str(real_min), str(real_max)]))

		# --- 检查项 10：几何高度落在 SceneSpec 声明的 height_m 区间内
		if declared.has(key):
			var height_range: Array = (declared[key] as Dictionary).get("height_m", [])
			if height_range.size() == 2:
				var low := float(height_range[0])
				var high := float(height_range[1])
				var real_height := aabb.size.y
				if real_height < low * (1.0 - HEIGHT_TOLERANCE) \
						or real_height > high * (1.0 + HEIGHT_TOLERANCE):
					issues.append(_issue(LEVEL_P1, 10,
						"资产 '%s' 的几何高度 %.3f m 不在 SceneSpec 声明的 [%.2f, %.2f] 内"
						% [key, real_height, low, high]))
	# 这一段覆盖 spec §8 的 5 个检查项：4（三角面与预算）、5（LOD）、7（顶点色）、8（原点）、10（高度）
	return 5


# ------------------------------------------------------------------ 检查项 6


## 碰撞代理存在、类型合法，且不是三角网格。
static func _check_collision(table: Dictionary, manifest: Dictionary, issues: Array) -> int:
	var known: Array = table.get("known_collisions", []) if not table.is_empty() else []
	if known.is_empty():
		known = ["capsule", "box", "none"]
	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		var collision: Variant = (entry as Dictionary).get("collision")
		if not (collision is Dictionary):
			issues.append(_issue(LEVEL_P0, 6, "资产 '%s' 缺少碰撞代理" % key))
			continue
		var collision_type := str((collision as Dictionary).get("type", ""))
		if not known.has(collision_type):
			issues.append(_issue(LEVEL_P0, 6,
				"资产 '%s' 的碰撞类型非法：'%s'（允许 %s）"
				% [key, collision_type, str(known)]))
			continue
		if collision_type == "capsule":
			var radius := float((collision as Dictionary).get("radius", 0.0))
			var height := float((collision as Dictionary).get("height", 0.0))
			if radius <= 0.0 or height <= 0.0:
				issues.append(_issue(LEVEL_P0, 6,
					"资产 '%s' 的胶囊碰撞尺寸非法：r=%.3f h=%.3f" % [key, radius, height]))
		elif collision_type == "box":
			var size: Array = (collision as Dictionary).get("size", [])
			if size.size() != 3:
				issues.append(_issue(LEVEL_P0, 6, "资产 '%s' 的盒碰撞缺少尺寸" % key))
			else:
				for axis in size:
					if float(axis) <= 0.0:
						issues.append(_issue(LEVEL_P0, 6,
							"资产 '%s' 的盒碰撞尺寸非法：%s" % [key, str(size)]))
						break
	return 1


# ------------------------------------------------------------------ 检查项 9


## 材质 / 纹理总数、总字节数不超过预算。
##
## 材质与纹理的计数口径：按名字去重，多档 LOD 共用材质只算一个
## （content-pipeline.md §4.2）。当前导出侧是顶点色 + 运行时共享材质，
## 所以真实产物是 0 / 0——这项因此恒真，是**设计结果**而不是接线缺失。
static func _check_budget(manifest: Dictionary, spec: Dictionary, issues: Array) -> int:
	if spec.is_empty():
		return 0
	var budget: Dictionary = spec.get("budget", {})
	if budget.is_empty():
		return 0
	var totals: Dictionary = manifest.get("totals", {})

	var max_materials := int(budget.get("max_materials", 0))
	if max_materials > 0:
		var materials := int(totals.get("materials", 0))
		if materials > max_materials:
			issues.append(_issue(LEVEL_P1, 9,
				"材质数 %d 超过预算 %d" % [materials, max_materials]))
	var max_textures := int(budget.get("max_textures", 0))
	if max_textures > 0:
		var textures := int(totals.get("textures", 0))
		if textures > max_textures:
			issues.append(_issue(LEVEL_P1, 9,
				"纹理数 %d 超过预算 %d" % [textures, max_textures]))
	var max_total_bytes := int(budget.get("max_total_bytes", 0))
	if max_total_bytes > 0:
		var total_bytes := int(totals.get("bytes", 0))
		if total_bytes > max_total_bytes:
			issues.append(_issue(LEVEL_P1, 9,
				"产物体积 %d 字节超过预算 %d" % [total_bytes, max_total_bytes]))
	return 1


# ------------------------------------------------------------------ 检查项 11


## 文件命名符合 `type_variant_lod` 规范（content-pipeline.md §4.2）。
##
## 期望的文件名前缀由**键表契约**给出（`env_<category>_<name>_<字母>`），
## 这里不自己推导——推导规则抄一次就会抄歪。
static func _check_naming(table: Dictionary, manifest: Dictionary, issues: Array) -> int:
	if table.is_empty():
		return 0
	var prefixes: Dictionary = {}
	for entry in table.get("assets", []):
		if entry is Dictionary:
			var key := str((entry as Dictionary).get("key", ""))
			prefixes[key] = str((entry as Dictionary).get("glb_prefix", ""))

	for entry in manifest.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		if not prefixes.has(key):
			continue
		var expected_prefix := str(prefixes[key])
		for file_entry in (entry as Dictionary).get("files", []):
			if not (file_entry is Dictionary):
				continue
			var path := str((file_entry as Dictionary).get("path", ""))
			var file_name := path.get_file()
			var lod := int((file_entry as Dictionary).get("lod", -1))
			var want := "%s_lod%d.glb" % [expected_prefix, lod]
			if file_name != want:
				issues.append(_issue(LEVEL_P2, 11,
					"资产 '%s' 的文件名不符规范：'%s'（应为 '%s'）" % [key, file_name, want]))
	return 1


# ------------------------------------------------------------------ 检查项 12


## 重算种子与 seed_report.json 一致。
##
## 用的是 GDScript 侧的 SeedUtil —— 它和 Python 侧的 seed.py 是同一算法的
## 两份实现，黄金向量在 game/tests/fixtures/seed_golden.json。
## 这里用 manifest 里的 seed 当 base_seed 重算一遍。
static func _check_seed_report(manifest: Dictionary, manifest_path: String, issues: Array) -> int:
	var report_path := manifest_path.get_base_dir().path_join("seed_report.json")
	if not FileAccess.file_exists(report_path):
		issues.append(_issue(LEVEL_P0, 12, "seed_report.json 缺失"))
		return 1
	var report := _read_json(report_path)
	if report.is_empty():
		issues.append(_issue(LEVEL_P0, 12, "seed_report.json 不是合法 JSON"))
		return 1

	var base_seed := int(manifest.get("seed", report.get("base_seed", 0)))
	for entry in report.get("assets", []):
		if not (entry is Dictionary):
			continue
		var key := str((entry as Dictionary).get("key", ""))
		var expected := int((entry as Dictionary).get("seed", 0))
		var actual := SeedUtil.derive_seed(base_seed, key)
		if actual != expected:
			issues.append(_issue(LEVEL_P0, 12,
				"资产 '%s' 的派生种子不一致：seed_report 记 %d，重算得 %d"
				% [key, expected, actual]))
	return 1


# ------------------------------------------------------------------ 检查项 13


## generator_version 与管线当前版本一致。
##
## 管线版本写在跨语言契约文件 game/tests/fixtures/generator_version.json
## （Python 与 GDScript 共读），两边各写一份必然会写歪。
static func _check_generator_version(manifest: Dictionary, issues: Array) -> int:
	var version_doc := _read_json(VERSION_PATH)
	if version_doc.is_empty():
		issues.append(_issue(LEVEL_P0, 13,
			"读不到管线版本契约文件", {"path": VERSION_PATH}))
		return 1
	var expected := str(version_doc.get("generator_version", ""))
	var actual := str(manifest.get("generator_version", ""))
	if expected != actual:
		issues.append(_issue(LEVEL_P1, 13,
			"generator_version 与管线当前版本不一致：manifest '%s'，管线 '%s'"
			% [actual, expected]))
	return 1


# ------------------------------------------------------------------ 检查项 14


## manifest 的 warnings 应为空。
static func _check_warnings(manifest: Dictionary, issues: Array) -> int:
	var warnings: Array = manifest.get("warnings", [])
	for warning in warnings:
		issues.append(_issue(LEVEL_P2, 14, "manifest 带 warning：%s" % str(warning)))
	return 1


# ------------------------------------------------------------------ 工具


static func _issue(level: String, check: int, message: String, context: Dictionary = {}) -> Dictionary:
	return {
		"level": level,
		"check": check,
		"message": message,
		"context": context,
	}


static func _result(issues: Array, checks_run: int) -> Dictionary:
	var p0 := 0
	var p1 := 0
	var p2 := 0
	for issue: Dictionary in issues:
		match str(issue.get("level", "")):
			LEVEL_P0:
				p0 += 1
			LEVEL_P1:
				p1 += 1
			_:
				p2 += 1
	return {
		"ok": p0 == 0 and p1 == 0,
		"issues": issues,
		"checks_run": checks_run,
		"summary": {"P0": p0, "P1": p1, "P2": p2},
	}


static func _read_json(path: String) -> Dictionary:
	if path.is_empty():
		return {}
	var absolute := path
	if not FileAccess.file_exists(absolute):
		absolute = ProjectSettings.globalize_path(path)
	if not FileAccess.file_exists(absolute):
		return {}
	var text := FileAccess.get_file_as_string(absolute)
	if text.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {}
	return parsed as Dictionary


## SceneSpec 里的键集合。
static func _spec_keys(spec: Dictionary) -> Array[String]:
	var keys: Array[String] = []
	var assets: Dictionary = spec.get("assets", {})
	for group: String in ["vegetation", "props"]:
		var group_entries: Variant = assets.get(group, [])
		if not (group_entries is Array):
			continue
		for entry in group_entries as Array:
			if entry is Dictionary:
				var key := str((entry as Dictionary).get("key", ""))
				if not key.is_empty():
					keys.append(key)
	return keys


## SceneSpec 的 {key: entry} 映射。
static func _spec_asset_map(spec: Dictionary) -> Dictionary:
	var map: Dictionary = {}
	var assets: Dictionary = spec.get("assets", {})
	for group: String in ["vegetation", "props"]:
		var group_entries: Variant = assets.get(group, [])
		if not (group_entries is Array):
			continue
		for entry in group_entries as Array:
			if entry is Dictionary:
				var key := str((entry as Dictionary).get("key", ""))
				if not key.is_empty():
					map[key] = entry
	return map


## 资产条目是否带某个标签。
##
## 标签写在 manifest 的资产条目里（`"tags": ["authored", "emissive"]`）。
## 检查项 7 用它区分「顶点色全白是导出漏了颜色」和「这资产本来就是白玻璃」。
static func _has_tag(asset: Dictionary, tag: String) -> bool:
	var tags: Variant = asset.get("tags", [])
	if not (tags is Array):
		return false
	return (tags as Array).has(tag)


## 载入 GLB 里的网格。取第一个带 MeshInstance3D 的实例。
static func _load_mesh(path: String) -> Mesh:
	if not FileAccess.file_exists(path):
		return null
	var packed := load(path)
	if not (packed is PackedScene):
		return null
	var instance := (packed as PackedScene).instantiate()
	var mesh := _find_mesh(instance)
	instance.free()
	return mesh


static func _find_mesh(node: Node) -> Mesh:
	if node is MeshInstance3D:
		var mesh := (node as MeshInstance3D).mesh
		if mesh != null:
			return mesh
	for child in node.get_children():
		var found := _find_mesh(child)
		if found != null:
			return found
	return null


static func _triangle_count(mesh: Mesh) -> int:
	var total := 0
	for surface in range(mesh.get_surface_count()):
		var arrays: Array = mesh.surface_get_arrays(surface)
		var indices: Variant = arrays[Mesh.ARRAY_INDEX]
		if indices is PackedInt32Array:
			var idx := indices as PackedInt32Array
			if idx.size() > 0:
				total += idx.size() / 3
				continue
		var vertices: Variant = arrays[Mesh.ARRAY_VERTEX]
		if vertices is PackedVector3Array:
			var verts := vertices as PackedVector3Array
			total += verts.size() / 3
	return total


static func _vertex_colors(mesh: Mesh) -> PackedColorArray:
	var result := PackedColorArray()
	for surface in range(mesh.get_surface_count()):
		var arrays: Array = mesh.surface_get_arrays(surface)
		var colors: Variant = arrays[Mesh.ARRAY_COLOR]
		if colors is PackedColorArray:
			result.append_array(colors as PackedColorArray)
	return result
