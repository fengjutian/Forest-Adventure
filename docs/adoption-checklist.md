# 可借鉴实践落地清单

- 版本：V1.0
- 用途：把「这个项目里哪些做法值得学」从评审意见变成**可勾选、可验收、有代码落点**的清单。
- 适用对象：本仓库（Forest-Adventure），以及任何想复用这些做法的 Godot / 程序化内容项目。

## 0. 怎么用这份清单

1. 每条都有**唯一编号**（`A1`…`D5`）、**做法**、**在本仓库的落点**、**现状**、**验收判据**。
2. 「现状」只有三种取值：
   - ✅ 已落地：代码与测试都在，判据可直接跑。
   - 🟡 部分：有实现但有缺口，缺口写在该行「现状」里。
   - ⬜ 未落地：只有设计文档或只有代码骨架。
3. 「验收判据」必须是**能跑的命令**或**能对着代码指认的位置**。
   写不出判据的做法不进清单——那是个人偏好，不是工程实践。
4. 改动完成后回填「现状」，并在 §5 追加一条变更记录；**不要**在正文里写「共 257 项」这类会漂移的数字。

判定一条做法值不值得借鉴，只看三条：

| 判据 | 含义 | 反例 |
|---|---|---|
| 可验证 | 能给出命令、断言或对照图，而不是「感觉更稳」 | 「加了分层架构所以更好维护」 |
| 可迁移 | 换引擎、换题材仍成立 | 「Godot 的 `@export` 真好用」 |
| 失败可见 | 出错时会报错、会非零退出、会留下证据 | 静默截断、静默回退、日志里一句 warning |

## 1. 清单总表

图例：✅ 已落地 · 🟡 部分 · ⬜ 未落地

### A. 架构：把「连续」变成「采样」

| 编号 | 做法 | 落点 | 现状 | 验收判据 |
|---|---|---|---|---|
| A1 | **全局高度真相**：整片世界只有一个 `height_at(x,z)`，地形网格、碰撞、植被落地、角色贴地全部采样它；相邻区块在边界取同一世界坐标 ⇒ 接缝结构上不可能裂，不需要缝合算法或边界遮罩 | `game/scripts/world/terrain_field.gd`、`world_chunk.gd:98-102`、`chunked_world.gd:116` | ✅ | 任取相邻两块的公共边界顶点，`height_at` 返回值相同；`test_smoke.gd` 的 `_test_chunked_world` 对区块重建一致性有断言 |
| A2 | **存档 = 种子 + 稀疏改动**：只存 `{seed, {"x,z": {...}}}`，同种子重建、异种子整图重建 | `game/autoload/game_state.gd` 的 `set_world_seed()`、`chunked_world.gd` 的 `_on_game_loaded()` | ✅ | 换种子会连带作废旧世界的区块改动（同一个 `"x,z"` 在新地形上指向完全不同的地理特征）；`test_smoke.gd` 的 `_test_world_seed_scoping` 断言同种子保留、换种子清空、单块可撤销。旧存档缺 `seed` 字段时按当前种子沿用并记 warning——无法证实归属，但不能扔掉玩家修改 |
| A3 | **随机与加载顺序解耦**：区块种子 = `world_seed ^ x*73856093 ^ y*19349663`，形态种子用 FNV-1a；重建多少次、从哪个方向走进去，结果一致 | `chunked_world.gd:223-225`、`seed_util.gd` | ✅ | `test_smoke.gd` 比较同区块两次生成的 `signature()`；`python tools/forest_generator/main.py --check-golden` |
| A4 | **分帧预算 + 优先级队列**：碰撞 > 地形 > 植被，共享每帧 3 ms 软预算；碰撞不进预算队列（脚下必须先能站人） | `chunked_world.gd` 的 `_pump()` / `_clear_collision_pending()` | ✅ | `bench_world` 打印最差帧；`test_smoke.gd` 的 `_test_collision_queue_invariant` 断言「pending ⇒ 仍在队列里」，T1 修复前会漏出 9 块孤儿 |
| A5 | **全局格点唯一归属**：一个候选格只属于一个区块，密度用跨块共享的低频噪声调制，避免边界密度突变 | `world_chunk.gd` 的 `build_vegetation()` / `_build_ground_cover()` / `cell_range()` | ✅ | `cell_range()` 取半开区间；`test_smoke.gd` 的 `_test_chunk_scatter_ranges` 断言相邻区块格区间不相交、块内格不漏，T2 修复前 128 条边界断言全红 |

### B. 内容管线：把「随机」变成「可复现」

| 编号 | 做法 | 落点 | 现状 | 验收判据 |
|---|---|---|---|---|
| B1 | **AI 只产 SceneSpec**：不执行模型给的代码；schema 层（类型/范围）+ 语义层（跨字段规则）两层校验；失败按 0/1/2 分退出码 | `tools/forest_generator/lib/spec.py`、`main.py:13` | ✅ | `python tools/forest_generator/main.py --validate <非法 spec>` 退出码 1；坏 JSON 退出码 2 |
| B2 | **预算闸门**：超预算即失败，不静默截断 | `lib/budget.py`、`lib/build.py`、`lib/glb.py` | ✅ | 安装前调用 `check_budget`；三角面取构建报告，materials / textures 由 `lib/glb.py` **直接读 GLB 的 JSON chunk** 统计（按名字去重，顶点色流程下实测 0 / 0）。用例覆盖超三角面、超材质、预算内三种情况 |
| B3 | **按资产键局部重建 + staging + manifest 最后写**：单个资产重做不波及其它产物；失败不覆盖上一版 | `lib/build.py` 的 `build_assets()` / `_install()` | ✅ | `--build-keys pine_0` 只改 `pine_0` 的 GLB；`test_build.py::test_failed_build_keeps_previous_output` 断言失败后旧 manifest 原样保留 |
| B4 | **逐字节稳定**：时间戳由调用方注入（库内不读时钟）、`sorted()` 遍历、浮点按位 round、`newline=""` 防换行翻译、sha256 分块 | `lib/manifest.py`、`lib/build.py` 的 `build_assets()` | ✅ | `test_build.py::test_same_seed_rebuilds_identical_bytes` 断言同 seed 两次构建的 manifest 全等 |
| B5 | **黄金向量三方复现**：Python 与 GDScript 各自对同一份独立算出的 fixture 断言，而不是互相比较 | `lib/seed.py:11-12`、`game/tests/fixtures/seed_golden.json` | ✅ | `main.py --check-golden`；`test_seed.py` 断言重建的 fixture 逐字节相等 |
| B6 | **契约测试反查运行时源码**：测试去读 `world_chunk.gd` / `prop_kit.gd` 的常量与 match 分支，键表与运行时不一致就失败 | `test_asset_keys.py` 的 `test_*_match_*` 系列 | ✅ | `python -m pytest tools -q`；本次追加「文档 §4.1 表格 ↔ 代码键表」契约（T5） |
| B7 | **零依赖 schema 校验器**：不引第三方库，并用标准库交叉验证 | `lib/jsonschema_mini.py` | ✅ | `test_jsonschema_mini.py` 与 `jsonschema` 包对同一批用例结果一致（无该包时跳过） |
| B8 | **素材与用法解耦**：来源（程序化合成 / 素材库 / AI 生成）可换，运行时代码只管「哪层该响、响多大」，具体文件由资源指向；换素材 = 换文件 + 改清单一行 | `tools/audio_synth.py`、`game/assets/generated/audio/manifest.json`、`game/scripts/audio/audio_layer.gd`、`game/scripts/audio/audio_sfx.gd` | ✅ | `python tools/audio_synth.py --add <wav> --id <id>` 登记素材库音轨后，脚本与分区资源不用改；`docs/audio.md` §10 是换素材的四步 |

### C. 工程方法：把「做完了」变成「可验收」

| 编号 | 做法 | 落点 | 现状 | 验收判据 |
|---|---|---|---|---|
| C1 | **完成定义 + 里程碑退出条件 + P0–P3 缺陷等级**：功能要同时满足行为对、错误路径有处理、关键状态可存读、有测试、不破预算、文档已同步才算完成 | `docs/development-plan.md` §4–§5 | ✅ | 每个里程碑都有「交付 / 退出条件」两段 |
| C2 | **决策登记制**：裁决 + 理由 + **被否决的方案** + 否决成本 + 签字；冲突显式登记为「已知待裁决」，不在代码里偷偷裁决 | `docs/forest-pipeline-spec.md` §2、`docs/game-design.md` §11、根 README「已知待裁决事项」 | ✅ | D1 决策表（管线）、D2 决策表（主线）；根 README 的「已知待裁决事项」 |
| C3 | **零框架冒烟当门禁**：单文件 + `_assert/_fail` + 累计计数 + `quit(0/1)`，构建脚本数 PASS/FAIL 兜底 | `game/tests/test_smoke.gd` 的 `_assert()` / `_finish()` | ✅ | `godot --headless --path game res://tests/test_smoke.tscn` 退出码 0 |
| C4 | **固定机位视觉门禁**：锁时间天气、冻结玩家、预热 30 帧、窗口钉死 1280×720，同机位抓图；本次截图与**入库基线**逐像素比对 | `game/tests/capture_quality.gd`、`tools/quality_diff.py`、`tools/baselines/quality/` | ✅ | `capture_quality.tscn` 产出 5 档 × 2 机位；`python tools/quality_diff.py --fail-over 2.5` 比对基线，超阈值退出码 1。基线是 2 张 `q2_ssao`（项目默认的 MSAA8+SSAO），改画面必须连同基线一起提交。**档位名按真实采样数写**：`msaa_3d` 枚举 3 = MSAA 8x，早期把 3 当成「4 倍」导致文档长期写着「默认 MSAA 4x」。**基线会漂，但根因是抓图命令**：2026-12-07 实测，同一份代码、开着垂直同步抓的与自由跑抓的差 **2.19%～3.10%**（差异全落在树枝、草叶、人物轮廓这些细边上——帧时长被钉死，TIME 驱动的动画落在不同相位）；那时的入库基线与重抓差 3.76%，闸门早就一直报红，没人发现，根因同样是**基线是用另一种命令抓的**。现在的规矩：抓图命令必须与录基线时一字不差（`--disable-vsync`）、浮层里的实时 FPS 读数从抓图里去掉、脚本打印 `CAPTURE vsync=on/off` 且同步开着时不打印帧时间数字。实测噪声底 0.07%～0.22%（机器空闲）/ 1.00%～1.46%（机器有负载，SSAO 每帧随机采样），阈值 2.5% 落在最坏噪声底之上、真实变化之下（右移 1 像素 5.5%、模糊 4.8%、调亮 25% 99.8%，都退出码 1）。**2026-12-08 更正并修掉**：噪声真身不是 SSAO 随机采样，而是 **TIME 驱动的动画相位**——判据是「同一份代码只多等 6 帧（0.1 秒）」差异就到了 2.27%～2.61%，比阈值还大。抓图因此**冻住时间**（`Engine.time_scale = 0.0`），同一份代码无论早晚抓、机器多忙都逐字节相同（0.00%），闸门只反映内容变化；基线随之重录（旧基线与冻结抓图差 2.46%/1.76%）；冻结后玩家不会自己落地，脚本手动把状态切回 `Grounded` |
| C5 | **性能基准脚本**：瞬移穿越全图、逐帧计时、打印 avg / worst / 最差 step | `game/tests/bench_world.gd` | ✅ | `godot --headless --path game res://tests/bench_world.tscn` |
| C6 | **一条命令构建**：自动定位引擎、首次导入兜底、无导出模板时降级 `-SkipExport` | `tools/run.ps1`、`tools/build_windows.ps1` | ✅ | 新克隆仓库 `.\tools\build_windows.ps1 -SkipExport` 可跑通 |
| C7 | **长跑稳定性 + 性能基线**：预热后长时间跑，反复加载/卸载区块与开关世界事件，按**机器无关的绝对阈值**（内存漂移、孤儿节点）判定，帧时间只跟同机基线比 | `game/tests/soak_world.gd`、`tools/perf_baseline.py`、`tools/baselines/perf/` | ✅ | `python tools/perf_baseline.py --current build/perf/soak.json` 退出码 0；无头模式不判帧率（空渲染器测不出渲染性能）；基线里记着拍摄时的**机器状态**，GPU 被占时 `--record` 拒绝写基线；详见 [`performance-and-stability.md`](./performance-and-stability.md) |
| C8 | **静态扫描 .tscn 的 parent 路径**：Godot 只解析场景根的**直接**子节点，写成孙节点会让碰撞体变孤儿、触发器静默失效 | `tools/scan_scene_parents.py` | ✅ | `python tools/scan_scene_parents.py` 退出码 0；已修 `pine_valley.tscn` 的 `ChunkedWorld/CreekUpperRegion`（此前 `creek_upper` 区域从未生效过，而冒烟测试一直是绿的） |
| C9 | **区分「自然触发」与「强制触发」**：压测脚本自己施加的压力会盖住要测的路径，所以日志必须带来源、计数必须分开 | `world_event_manager.gd`（日志 `source`）、`soak_world.gd`（`natural_event_starts` / `forced_event_starts` / `condition_met_frames`）、`test_smoke.gd`（`_test_natural_event_trigger`） | ✅ | 冒烟测试断言「管理器自己触发了夜间发光」；`--event-seconds 0` 跑自然触发模式，判定工具在「条件成立过却一次没触发」时判 FAIL；此前 60 分钟长跑里自然触发**一次都没发生过**，而报告看着像正常 |
| C10 | **一份事实源 + 生成的资源 + 分级校验**：设计表写在一处（`zones.json` / `sfx.json` / `events.json` / `sites.json`），资源由脚本生成，校验按「文件级 / 资源级 / 运行时」三级分工，每级都配**负例**证明自己会失败 | `game/resources/audio/zones/zones.json`、`game/resources/audio/sfx/sfx.json`、`game/resources/events/events.json`、`game/resources/sites/sites.json`、`game/tools/build_audio_zones.gd`、`game/tools/build_audio_sfx.gd`、`game/tools/build_world_events.gd`、`game/tools/build_region_sites.gd`、`tools/check_audio_assets.py`、`tools/check_world_events.py`、`tools/check_world_regions.py`、`tools/check_region_sites.py`、`game/tools/validate_audio.gd`、`game/tools/validate_world_events.gd`、`game/tools/validate_region_sites.gd`、`tools/tests/test_check_audio_assets.py`、`tools/tests/test_check_world_events.py`、`game/resources/regions/regions.json`、`game/tools/build_world_regions.gd`、`tools/check_world_regions.py`、`game/tools/validate_world_regions.gd`、`tools/tests/test_check_world_regions.py`、`tools/tests/test_check_region_sites.py` | ✅ | `python tools/check_audio_assets.py`、`python tools/check_world_events.py`、`python tools/check_world_regions.py`、`python tools/check_region_sites.py` 与四个 `validate_*.gd` 退出码 0；**每条检查都有对应负例**（把该坏的东西弄坏，断言它确实被报出来）。只断言「仓库里通过」是不够的——那和「检查器有效」看起来一模一样。**闸门必须解析事实源、不能匹配写法**：箭的掩码从字面量改成常量后，那道正则匹配的闸门读到了空集，「什么都没查」与「全部通过」在输出上长得一模一样。**新增一种 kind 的规矩**（地点表已有地标 / 资源点 / 安全据点三种）：要有确实不同的行为、要有显式必填字段、要把互斥关系写进闸门——三样齐了才算数；「这一条属于哪类」的判断只有一份（`RegionSite.is_landmark()` / `is_resource()` / `is_camp()`） |
| C12 | **测试从干净状态起跑**：存档、配置与其它残留物都可能污染测试；`user://` 按**项目名**分目录，跨工作树共享，所以「在另一个目录跑一遍」会互相污染 | `game/tests/test_smoke.gd` 的 `_clear_test_saves()` | ✅ | 冒烟测试起跑时清掉 0/1/2 号槽；实测：不清的话，主仓的冒烟测试会读到另一个工作树留下的存档，两条战斗断言变红——看起来像「代码回退了」，其实是状态污染 |
| C13 | **任务目标要能落到真实存在的东西**：任务链的形状（阶段顺序、目标 ID、**目标数量**、`auto_start`）与目标的可解析性都由机器守着；主线与支线**分开登记**，不能因为「现在有支线了」就放宽「多出任务资源」那条；**目标要认得出运行时造出来的地方**（地点表里的 id 不在任何 `.tscn` 里，只扫场景会误判「找不到」）；**任务还得真被加载**：每条任务必须在 `main.gd` 的 `QUEST_DEFINITIONS` 里注册过——**资源存在 ≠ 任务被加载**，忘了注册的话那一章永远不会出现在任务栏里，而形状检查、可解析性检查全是绿的 | `tools/check_mainline_alignment.py` 的 `EXPECTED_QUESTS` / `SIDE_QUESTS`、`load_site_ids()`、`load_registered_quest_ids()` / `check_quests_registered()` | ✅ | `python tools/check_mainline_alignment.py` 退出码 0；负例覆盖：支线缺失、支线阶段顺序漂移、支线被改成自动开始、`item.crafted` 目标指向不存在的物品、没登记过的任务资源、**目标数量漂移**（「采 20 份草药」的任务永远做不完）、**据点 id 目标可解析 / 不可解析**、地点表读不到、**任务忘了在 `main.gd` 注册**、**注册了没登记过的任务** |
| C11 | **「最低配置」变成可切换的档位**：档位是一份声明（`.tres`），不是脚本里的常量；旋钮分「即时生效」与「下次启动生效」两类；**低档必须真的比高档便宜**，靠机器校验守住；性能基线**按档位分开**，否则低档会被高档基线判成劣化 | `game/resources/quality/*.tres`、`game/autoload/quality_manager.gd`、`tools/check_quality_presets.py`、`tools/perf_baseline.py`、`docs/quality-tiers.md` | ✅ | `python tools/check_quality_presets.py` 退出码 0；`python tools/quality_bench.py --dir build/perf --pattern "soak_windowed_*.json"` 出一张三档对照表；负例：把低档的渲染缩放改成比高档高，校验器必须报错（`tools/tests/test_check_quality_presets.py`）；档位不匹配的基线不许拿来比帧时间（`tools/tests/test_perf_baseline.py`） |
| C14 | **区域门槛用世界事实，不用任务状态；一件事只留一个写者；边界必须有世界内反馈**：区表（`regions.json`）是唯一事实源，区域带着规则（能见度上限 / 植被构成 / 地表色调 / 威胁倍率）而不只是名字；门槛读的是**世界旗标**（装置修好了就是修好了，与任务有没有被领走无关），旗标进存档；环境的雾**只由一个控制器写**（天气定基准、区域压上限、事件往下拉，三者取最小），两边都写会互相覆盖；临时边界分三层给反馈（远处路障 → 可交互告示 → 撞上边界时的一行理由），不做透明墙；**区域的内容另有其表**（`sites.json` 放地标与资源点），地点指向的区必须存在，且**位置必须落在那个区的 z 区间内**；**旗标要么当门槛、要么有人读**：装置置上的世界旗标只有两种正当用途——当区/路线的门槛，或者**有代码读它**（世界事实，例如守林人的灯油倒进灯桩之后，雾林那串灯从此常亮）；两种都不是就是**死旗标**：写进去了没人读，而那段代码看上去全对；**世界事实不止是旗标**：旗标是「是/不是」，过度狩猎那种「有多少」也是世界事实（各区累计杀过多少只狼：计数进存档、只有一个写者、读它的是刷怪器）——**别拿旗标记数量**； | `game/resources/regions/regions.json`、`game/resources/sites/sites.json`、`tools/world_flags.py`、`tools/check_routes.py`、`game/scripts/world/region_map.gd`、`region_gate.gd`、`region_system.gd`、`weather_controller.gd`、`region_threat_spawner.gd`、`world_audio.gd`、`region_sites.gd`、`spawn_point.gd`、`spawn_manager.gd`、`game/autoload/event_bus.gd`、`game/autoload/game_state.gd`、`tools/check_world_regions.py`、`tools/check_region_sites.py`、`docs/world-regions.md` | ✅ | `python tools/check_world_regions.py` 退出码 0（39 条负例：区表有缝 / 有重叠 / 缺了生成资源 / 改了表没重生成 / 脚本默认值漂了 / 门槛旗标没有装置能置上 / **装置置的旗标没人读（死旗标）** / 区指向的音频分区不存在 / 音频分区没人认领）；`python tools/check_routes.py` 退出码 0（32 条负例，含同一条死旗标检查）；`python tools/check_region_sites.py` 退出码 0（43 条负例：schema 不符 / id 重复或非法 / 种类未知 / 坐标出界 / **三种各自的必填缺失** / **三类字段互斥** / 区不存在 / **位置不在所属区** / 物品不存在 / 缺生成物 / 有残留 / **发现奖励只有地标有** / **奖励里的物品必须存在** / **奖励形状不对** / **表与资源的奖励逐条比对**）；两个 `validate_*.gd` 退出码 0；冒烟 `_test_world_regions` 断言「门槛真的会挡住人而且给理由」「装置修好后旗标置上、雾林开放」；冒烟 `_test_fog_forest_soundscape` 断言「走进雾林会换成雾林那套声景并压低全局层、走出来会关掉」（走真实路径：不伪造 `EventBus.region_changed`）；冒烟 `_test_fog_forest_sites` 断言「地点全在雾林那条 z 带子里」「**地点贴在地形上（±0.5 m）**」「走到地标上真的被发现」「资源点采一次就没」；冒烟 `_test_fog_forest_camp` 断言「据点能歇脚」「歇脚后记下检查点」「**倒下重生真的回到据点**」「**没有检查点时仍然回主营地**」；冒烟 `_test_fog_forest_quests` 断言「**走进地标 → 支线才启动**」「**发现奖励发得出材料**」「真实制作推进阶段」「在火塘边歇脚交回、奖励发到手」（走真实路径：不伪造 `EventBus.item_collected`）；**写权冲突是实测出来的**：区域过渡与「雾提前」同时发生时，能见度被两边互相拉回去，冒烟里那条「雾提前让能见度下降」直接变红；**高度不能拿 0 顶上**：地点在分块世界就绪前建造会全被摆在 y=0，掩体判定跟着错，症状出现在别的用例（射箭打林狼）上；**默认出生点要写死**：靠「谁先注册谁当默认」的话，注册顺序一变默认就变了——而「倒下后回哪儿」不该取决于场景加载顺序 |

| C15 | **支线任务的目标事件要挑「可重复」的那种**：终点用**只有营火才发、且可重复**的事件（`camp.returned`）——玩家歇几次脚都行，任务不会卡在「交过了但没交上」；中间步骤用「材料够就能再做一次」的制作事件；**起步那一步的材料由任务启动地点的发现奖励当场给**（发的量正好够一次制作），玩家走进那个地方东西就到手了，不用满地图找材料。**不要拿「进入某地」当目标**：事件连接的先后决定它会不会被提前消费掉 | `game/resources/quests/fog_birch_wood.tres` / `fog_warden_kit.tres` / `fog_deadfall_trail.tres`、`game/scripts/main.gd` 的 `SIDE_QUESTS_BY_LOCATION`、`game/scripts/world/region_sites.gd`、`docs/world-regions.md` §10.7 | ✅ | 冒烟 `_test_fog_forest_quests` 让三条支线各走一遍真实路径（走进地标 → 领到材料 → 真实制作 → 在火塘边歇脚交回 → 奖励到手）；`python tools/check_mainline_alignment.py` 退出码 0；**「进入某地」当目标为什么不行**：任务管理器是 `Main` 的子节点，它的 `_ready()` 先于父节点，于是「进入区域」这个事件在支线启动**之前**就被消费掉了——拿它当目标，任务永远差那一步，而它看上去一切正常：任务在、阶段在，就是推不动 |
| C16 | **「谁进存档」要显式声明，不能从 ID 的形状猜**：作者摆的敌人（稳定 ID 是场景里写死的）进存档——死了就是死了，读档不复活；**威胁刷怪器临时刷出来的敌人不入档**，因为它们的 ID 是会话内计数派生的、**跨会话不可复现**——记进去只会让读档回来时「碰巧同号」的那只替它挨刀。**通用场景不要写死存档键**：`wolf.tscn` 原本把 `stable_id` 写成 `wolf_01`，那是营地 / 狼窝 / 刷怪器共用的场景，继承它又没改 ID 的实例会与营地那只狼共用一个存档键，一只死了另一只跟着「死」，而且没有任何报错会响。**恢复要幂等**（跑两遍死亡表现会生成两份掉落 → 物品凭空多出来）；**掉落跟着恢复但已捡走的不再出现**；**「早就死了」不等于「刚刚死了」**（不播死亡音效、不发 `died`）；**读档不是时光机**（是「把存档盖在当前世界上」，不是「回到存档那一刻」） | `game/scripts/combat/enemy_base.gd` 的 `persistent` / `_save_state()` / `_restore_from_save()` / `mark_dead()`、`game/scripts/main.gd` 的 `_apply_changed_objects`、`game/scripts/world/region_threat_spawner.gd`、`game/scripts/world/wolf_den.gd`、`game/scenes/enemies/wolf.tscn` | ✅ | 冒烟 `_test_enemy_persistence`：稳定 ID 不撞号、刷怪器的狼死了不进存档、死掉的敌人进存档（存档文件里查得到）、**读档后不复活**、没捡走的掉落重新出现、捡走的不再出现、没被杀过的敌人读档后还是活的；`docs/vertical-slice-completion.md` §4「读档后不复活」与 `docs/combat-and-progression.md` §9「存档加载后已击败的关键敌人状态正确」这两条规格**一直都在、代码里一直没做**，本轮补上；**踩过的坑**：① 读档之后才出现的敌人若在自己的 `_ready` 里被恢复成死的，父节点正在装配子节点 → `add_child` 失败 → **掉落凭空丢失**且那个节点泄漏到退出（`add_child` 在 Godot 4 返回 void，检测不到「父节点正忙」，只能让这条路径延后一帧入树）；② 存档键要显式声明：靠 ID 形状猜的话，动态刷出来的狼和作者摆的狼分不开 |

| C17 | **「脚本编译失败」必须表现为失败，不能表现为挂死**：GDScript 编译不过时，Godot 会把错误打进日志，但**场景照常加载、照常运行**——测试一条都没跑，而场景里没有退出逻辑，进程就一直转到超时才被发现。**挂死的排查成本远高于失败**：2026-12-22 冒烟脚本里同一个函数写了两遍 `var roughness`，本地挂了十五分钟才定位。做法是给冒烟场景挂一个**独立脚本**的看门狗（主脚本编译失败时它照样编译得过），靠两个 meta 标记对坐标：`smoke_started`（主脚本 `_ready()` 开头打，**没打 = 编译失败**）与 `smoke_finished`（跑完打，没打 = 跑到一半卡住了） | `game/tests/smoke_watchdog.gd`、`game/tests/test_smoke.tscn`、`game/tests/test_smoke.gd` 的 `_ready()` / `_finish()` | ✅ | 负例实测：故意写重复变量声明 → 脚本编译失败 → 看门狗在时限内报错退出（退出码 1，实测 17 秒），不再挂死；正例：冒烟 1120 项全绿、退出码 0。时限可用 `--watchdog-seconds=N` 覆盖（`godot --headless --path game res://tests/test_smoke.tscn -- --watchdog-seconds=15`） |
| C18 | **按秒走的效果要按**时间**等，不能按帧数等**：淡出、冷却、渐变这类**以秒计**的东西，用「等 N 帧」来等是错的——headless 下一帧可能只有几毫秒（跑得快的机器上 180 帧连半秒都不到），而淡出要三秒，于是断言在东西还没变完的时候就去查了。**症状是「同一个用例偶发变红」**：慢机器上绿、快机器上红，而它验的东西跟帧率毫无关系。做法是用 `Time.get_ticks_msec()` 算一个截止时间，超时了才算失败 | `game/tests/test_smoke.gd` 的 `_test_fog_lanterns`（灯链熄灭那条） | ✅ | 负例实测：把等待改回「等 180 帧」→ 灯链那条断言变红（灯还没淡完，差 0.001 就到线）；改回等时间 → 全绿 |
| C19 | **压测 / 长跑必须回答「这一轮覆盖了哪些内容」**：一份「跑了 60 分钟没问题」的报告，**只对它走过的地方成立**——没走到的地方当然不会出问题，而报告里没有任何地方能看出这一点。**「没跑到」和「跑了没事」在报告里长得一模一样**。做法三层缺一不可：① 测量侧把**覆盖证据**写进结果（每个区待了多久、每个路点去了几次、关键对象在场上的峰值）；② 判定侧拿它对照**事实源**（区表），漏掉任何一个区或路点直接判 FAIL——要求清单读事实源本身，不读手抄的清单（手抄的会漏，新增一个区就失效）；③ 脚本侧**启动时自检**，路线漏了区直接退出（退出码 4），别给出一份「只覆盖半张图」却看着很好的报告 | `game/tests/soak_world.gd`（`ROUTE` / `_missing_regions()` / `_coverage_payload()`）、`tools/perf_baseline.py`（`required_regions()` / `coverage_issues()`）、`tools/tests/test_perf_baseline.py`、`game/resources/regions/regions.json` | ✅ | 负例实测：把区表里的雾林从覆盖里去掉 → 判定工具判 FAIL（退出码 1）；把长跑路线的雾林段删掉 → 长跑**启动就退出**（退出码 4）。正例：覆盖齐了才通过。**教训**：冒烟测功能不看内存、长跑测内存不看自己走了哪儿、判定工具判阈值而样本里没有「覆盖」维度——三个环节各自尽职尽责，合起来漏掉了整片林子（`docs/performance-and-stability.md` §7.5） |

### D. 代码模式：小但好用的几个| 编号 | 做法 | 落点 | 现状 | 验收判据 |
|---|---|---|---|---|
| D1 | **交互契约**：`can_interact / get_prompt / interact` 三方法 + 射线命中后沿父链找组件 + 按键时复验 + 用 `stable_id` 发领域事件 | `game/scripts/interaction/interactable.gd`、`interaction_system.gd:25-77` | ✅ | 拾取/设备/营火三类交互物都只实现这三个方法 |
| D2 | **存档 provider/loader 注册制**：各模块自带片段，管理器只管组装、迁移、原子写；迁移逐级 + 死循环 guard + 强制版本递增 + 就地回写 | `game/autoload/save_manager.gd:149-232` | ✅ | `test_smoke.gd` 的 `_test_migration` / `_test_backup` |
| D3 | **任务三分离**：`QuestDefinition` 只读设计数据 / `QuestState` 运行态 / `QuestManager` 监听领域事件按 `event_type + target` 累加进度 | `quest_definition.gd`、`quest_manager.gd:123-190` | ✅ | `camp_comm_radio.tres` 三阶段任务链在冒烟里端到端跑通 |
| D4 | **强类型信号总线**：用 `signal` 而非字符串事件，IDE 可查发布者与参数 | `game/autoload/event_bus.gd:11-63` | ✅ | 新增事件必须在此声明，消费方 `connect` 有类型检查 |
| D5 | **敌人基类模板方法**：固定 `_physics_process` 骨架 + `_perceive`(10 Hz 相位错开) / `_decide` / `_act` / `_steer_direction` 钩子 | `enemy_base.gd:95-302`、`wolf_enemy.gd` | ✅ | 林狼只覆写四个钩子即得群嚎、包抄、怕火；**注**：状态层并未独立成类型，物种多了分支会膨胀，别当成「真四层」照抄 |
| D6 | **协程必须 await**：含 `await` 的测试函数不 `await` 就是**没测**——它在 teardown 之后才恢复，那时节点已经被释放，报错是「对已释放对象调用方法」而不是一条检查 | `game/tests/test_smoke.gd` 的 `_test_world_event_table` | ✅ | 漏写 `await` 时，断言不会失败而是抛脚本报错，且**冒烟的失败数仍然是 0**——「全绿」与「没测」在汇总里长得一样 |
| D7 | **传送/瞬移要清掉「不该延续的状态」**：状态是**连续量**时，瞬移会让上一次的值跟着跑到新地方去。坠落伤害算的是「起跳到落地的高度差」，最高点在**起跳那一刻**记下；玩家被传送（重生、快速旅行、读档）之后那个最高点还留在原地——**在柴棚高处摔死的人，重生后落地会被再算一次摔，当场再死一遍**。做法两条：① 传送收敛成**一个入口**（`Player.teleport_to()`），由它顺手清掉状态，重生 / 快速旅行 / 读档都走它；② 状态持有者**自己**认出「位置突变」（与「按上一帧速度推算的预期位置」差 3 m 以上就算被传送）——这样连直接写 `global_position` 的地方也一并安全 | `game/scripts/gameplay/player.gd` 的 `teleport_to()` / `reset_fall_state()` / `_check_teleport()`、`game/scripts/world/fast_travel.gd`、`game/scripts/world/spawn_manager.gd` | ✅ | 冒烟 `_test_overhunting` 断言「这条用例结束时玩家还活着」；**实测症状离原因隔了四层**：修之前，玩家被一次「三十米高的陈旧坠落记录」摔死，死亡界面留在场上 → 后面的用例里 `toggle_map()` 直接早退 → 地图上少了三个地标，而那条用例跟坠落一点关系都没有 |

## 2. 本轮落地（T1–T8，已完成）

| 编号 | 内容 | 对应清单 | 改动位置 | 结果 |
|---|---|---|---|---|
| T1 | 修碰撞队列死锁：`_refresh()` 清队列时复位全部 `collision_pending` | A4 | `game/scripts/world/chunked_world.gd` | ✅ 变异验证：移除修复后冒烟报「孤儿区块 9 块」、退出码 1 |
| T2 | 修接缝重复候选格：候选格按**格心归属**取半开区间，树与地被两处都改 | A5 | `game/scripts/world/world_chunk.gd` | ✅ 变异验证：恢复闭区间后 128 条边界断言全红 |
| T3 | 预算闸门接线：构建完成、安装之前跑 `check_budget`，超预算抛 `BuildError`，不覆盖旧产物 | B2 | `lib/build.py`、`tests/test_build.py` | ✅ 新增 2 个不依赖 Blender 的用例（超预算 / 预算内） |
| T4 | 视觉对照加阈值：`quality_diff.py` 支持 `--fail-over` 与 `--baseline`，超阈值退出码 1 | C4 | `tools/quality_diff.py`、`tools/tests/test_quality_diff.py` | ✅ 16 个用例：0/1/2 出口、尺寸不一致的跳过、档位过滤、uint8 回绕；**文档与抓图命令的一致性**（阈值必须等于 `DEFAULT_FAIL_OVER_PCT`、抓图命令处处带 `--disable-vsync`）；**对着真基线做负例**（整体右移 1 像素必须被抓到，5.48%/5.72%）；自比 0.00% |
| T5 | 契约测试补文档侧：解析 `forest-pipeline-spec.md` §4.1 的键表（含区间展开），与 `ASSET_KEYS` 比对 | B6 | `tests/test_asset_keys.py` | ✅ 新增 3 个用例：键表、接缝列、变体数 |
| T6 | 区块改动按世界种子归属：`set_world_seed()` 换种子即作废旧世界改动，单块可撤销 | A2 | `game/autoload/game_state.gd`、`chunked_world.gd` | ✅ 新增 `_test_world_seed_scoping`（5 条断言）；变异验证：去掉清理逻辑后只挂「换种子后丢弃」这一条、退出码 1 |
| T7 | 材质/纹理预算接通：从 GLB 的 JSON chunk 实测统计，不再写死 0 | B2 | `lib/glb.py`、`lib/build.py`、`tests/test_glb.py` | ✅ 新增 8 个 GLB 解析用例 + 3 个构建用例（含「超材质预算即失败」） |
| T8 | 视觉回归门禁：抓图固定分辨率、基线入库、本次图与基线逐像素比对；**抓图命令必须与录基线时一致**，否则噪声底会涨到 2%~3%；**抓图还必须冻住时间**，否则噪声量的是「抓图晚了多久」 | C4 | `capture_quality.gd`、`quality_diff.py`、`tools/baselines/quality/` | ✅ 基线 2 张 `q2_ssao`；变异验证：调亮 25% → changed 99.96%、右移 1 像素 → 5.48%、高斯模糊 → 4.84%，三者退出码均为 1；自比 0.00% / 退出码 0；新增 4 条钉住「抓图必须冻住时间」的用例（去掉 `Engine.time_scale = 0.0`、去掉 `timescale=` 日志、去掉状态切回 Grounded、文档不写冻时间，四条都逐一变红） |

**验收命令**（改完必须全部通过）：

```powershell
# Python 侧：管线权限校验、预算闸门、文档契约、画质 diff 工具
python -m pytest tools -q

# Godot 侧：无头冒烟（含新增的碰撞队列与候选格断言）
& $env:GODOT_EXE --headless --path game res://tests/test_smoke.tscn

# 分块世界流式基准（最差帧仍应在预算内）
& $env:GODOT_EXE --headless --path game res://tests/bench_world.tscn
```

本轮实测：`pytest tools -q` → **381 passed**；冒烟 → **412 项 / 0 失败 / 退出码 0**；视觉门禁自比 **0.00%**。

## 3. 明确不采纳

| 不采纳 | 理由 |
|---|---|
| 把冒烟项数写进 README / 文档 / 注释 | 一定会漂移：同一仓库里已同时存在 155 / 207 / 234 / 257 / 273 五个数字。以运行输出为准 |
| 「文档先行到 9 篇」当模板 | 文档规模要匹配团队；真正可复用只有「决策登记」「退出条件」「已知待裁决」三类段落 |
| 把截图 diff 直接叫「视觉回归测试」 | 基线不入库、无阈值、不返非零时，它只是人工验证。要当回归就必须有基线 + 阈值 + 失败退出 |
| 把一次性探针脚本留在仓库根目录 | `build/*.py` 里有个人绝对路径；这类脚本要么删，要么移到 `tools/probes/` 并参数化 |
| 认为「有测试」等于「已生效」 | `budget.py` 就是反例：实现与单测都在，`--build` 却从未调用它 |
| 用 `EventBus.emit(...)` 代替「真的走到那里」来测区域 | 这类测试**绕过了一半系统**：直接 emit `location_entered` 就不需要区域真的有碰撞体。`creek_upper` 因此从来没生效过，而冒烟一直是绿的。区域类功能必须验证真实检测 |
| 用无头模式的帧时间判 30 FPS | `--headless` 用空渲染器，帧时间只有逻辑与流式加载的开销，不代表渲染性能。用它冒充渲染开销，闸门就成了摆设 |
| 把文档当现状读 | 本仓库**曾有** 6 处 P0/P1 级文档–代码矛盾（见 `analysis-report.html` §04）。文档是设计意图，现状以代码与测试为准。其中「主线收尾的两种互斥读法」已于 2026-11-29 按 `docs/game-design.md` §11 决策 D2 裁决并修复 |

## 4. 回填与维护约定

- 新增做法：先写判据，再写实现；判据写不出来就先别进清单。
- 改动代码导致某条判据失效：同一次提交里把该条状态改回 🟡 或 ⬜，并在 §6 记一行。
- §1 的表格是**唯一索引**，其它文档不再重复维护同类清单。

## 5. 变更记录

| 日期 | 变更 | 结果（当时实测，仅作记录） |
|---|---|---|
| 2026-11-21 | 建立清单，登记 T1–T5 | `pytest tools -q` 354 passed；冒烟 273 项 / 0 失败 |
| 2026-11-21 | 完成 T1–T5：碰撞队列复位、候选格半开区间、预算闸门、视觉阈值、文档表契约 | `pytest tools -q` 368 passed；冒烟 407 项 / 0 失败 / 退出码 0；bench avg 7.61 ms、worst 14.71 ms |
| 2026-11-21 | 完成 T6–T7：区块改动按种子归属、材质/纹理预算从 GLB 实测 | `pytest tools -q` 379 passed；冒烟 412 项 / 0 失败 / 退出码 0 |
| 2026-11-21 | 完成 T8：视觉回归门禁（固定 1280×720 抓图 + 基线入库 + 逐像素比对） | 基线自比 0.00%；调亮 25% 后 changed 99.70%、退出码 1 |
| 2026-11-29 | 登记 B8（素材与用法解耦）与 C10（一份事实源 + 生成的资源 + 分级校验），落地音频环境声层 | `python tools/check_audio_assets.py` 退出码 0；`validate_audio.gd` 退出码 0；音频校验负例 17 条全过；冒烟含音频 622 项 / 0 失败 |
| 2026-12-03 | 落地交互音效层（B8 / C10 扩展）：15 条一次性音、`sfx.json` 混音表、`Sfx` autoload 运行时、命中按材质分级、狼与守护者叫声；文件级闸门扩到一次性音并补齐负例 | `python tools/check_audio_assets.py` 退出码 0；`validate_audio.gd` 退出码 0；`python -m pytest tools -q` 全绿；冒烟含音效断言全绿 |
| 2026-12-04 | 补上脚步：先建脚步事件系统（步幅累积 + 落地 + 脚下材质），再补 6 条音效；表面材质改成箭与脚步共用一份事实源（`surface_type.gd`） | `python tools/check_audio_assets.py` 退出码 0；`validate_audio.gd` 退出码 0；冒烟含脚步断言全绿 |
| 2026-12-04 | 补上命中粒子（P1-1 最后一项）：按材质分尘土 / 木屑 / 石屑 / 火花 / 水花 / 血雾，挂世界空间一次性播放，方向按材质分；粒子数量接进画质档位（`impact_particle_scale`），表面材质名字收成一份事实源 | `python tools/check_quality_presets.py` 退出码 0；`python -m pytest tools -q` 545 passed；冒烟含粒子断言全绿 |
| 2026-12-07 | 登记 C12（测试从干净状态起跑）、C13（任务目标要能落到真实存在的东西）、D6（协程必须 await）；世界事件接进 C10 的一份事实源范式；补上第三个世界事件 `fog_creep` 与三条支线世界任务 | `python tools/check_world_events.py` 退出码 0；`python tools/check_mainline_alignment.py` 退出码 0；`python -m pytest tools -q` 571 passed；冒烟 848 项 / 0 失败 / 退出码 0；视觉：基线与重抓差 3.76%——闸门早就在报红，根因见下一条 |
| 2026-12-07 | 登记 C14（区域门槛用世界事实 + 写权只留一个 + 边界必须有世界内反馈），C10 扩到生态区；落地第二生态区「雾林」与主线第一章 `ridge_signal_device`；能见度的写权从「天气写基准、表现节点写目标」收归 `WeatherController` 独家 | `python tools/check_world_regions.py` 退出码 0（30 条负例）；`validate_world_regions.gd` 退出码 0；`python tools/check_mainline_alignment.py` 退出码 0；冒烟全绿（新增区表分流 / 门槛挡人 / 装置开门 / 快速旅行四组断言）；**写权冲突是实测出来的**：区域过渡与「雾提前」同时发生时能见度被互相拉回去 |
| 2026-12-07 | 查清视觉基线漂移的真因，把闸门修成可信的：漂移**不是画面变了**，而是**抓图命令**不同——开着垂直同步抓的与自由跑抓的同一份代码差 2.19%～3.10%（差异全在树枝、草叶、人物轮廓这些细边上）。抓图脚本藏掉实时 FPS 浮层、打印 `CAPTURE vsync=on/off`、同步开着时不打印帧时间数字；阈值收敛成常量 `DEFAULT_FAIL_OVER_PCT = 2.5`，并加测试盯住「文档里的阈值」与「抓图命令处处带 `--disable-vsync`」 | 噪声底实测 0.07%～0.22%（机器空闲）/ 1.00%～1.46%（机器有负载）；另测得**不是相机位移**（整数与亚像素平移搜索最优解都是 (0,0)）、**不是抗锯齿**（模糊后噪声仍在）；负例：调亮 25% → 99.96%、右移 1 像素 → 5.48%、高斯模糊 → 4.84%，三者退出码均为 1；自比 0.00% / 退出码 0；一致性检查的负例：改文档阈值 / 改抓图命令，测试如期变红 |
| 2026-12-08 | 上一条里的「噪声来自 SSAO 随机采样」是猜的，这轮查清了：**噪声真身是 TIME 驱动的动画相位**。判据：同一份代码只多等 6 帧（0.1 秒），差异就到了 2.27%～2.61%，比阈值还大。抓图因此**冻住时间**（`Engine.time_scale = 0.0`），同一份代码无论早晚抓、机器多忙都逐字节相同（0.00%）；基线随此重录（旧基线与冻结抓图差 2.46%/1.76%）；冻结后玩家不会自己落地，脚本手动把状态切回 `Grounded`，基线图不会显示「状态: Airborne」。同时确认本轮 M5 改动**没有动画面**：旧代码与新代码的场景状态、地表颜色、区块植被签名逐字节相同 | 冻结后连抓两次 → 0.00% / 退出码 0；阈值仍 2.5%（噪声底 0.00%，真变化最小 5.48%）；新增 4 条负例钉住冻时间这条约定（去掉 `Engine.time_scale = 0.0` / 去掉 `timescale=` 日志 / 去掉状态切回 Grounded / 文档不写冻时间，四条逐一变红） |
| 2026-12-08 | 补上**雾林专属声景**（C10 / C14 扩展）：两层新素材（`fog_drone` 底噪 + `fog_call` 异常声响）、区表新增 `audio_zone` 外键字段、`EventBus.region_changed` 转发、`WorldAudio` 按区换分区并把全局层压低 6 dB | `python tools/check_world_regions.py` 退出码 0（37 条负例）；`validate_world_regions.gd` 退出码 0；`python tools/audio_synth.py --check` 退出码 0；`python tools/check_audio_assets.py` 退出码 0；冒烟 911 项 / 0 失败 / 退出码 0；**变异验证**：删掉信号转发 / 删掉按区激活 / 删掉按区压低，三处各自让冒烟如期变红；素材频谱实测：底噪 95% 能量在 400 Hz 以下、异常声响 100% 在 400 Hz 以下 |
| 2026-12-08 | 补上**雾林的地标与资源点**（C10 / C14 扩展）：雾林原先「只有规则，没有内容」。新增地点表 `sites.json`（唯一事实源）+ 生成器 + `RegionSites` 运行时（地标复用 `LocationTrigger`，资源点复用 `PickupInteractable`）+ 两道闸门与 23 条负例 | `python tools/check_region_sites.py` 退出码 0；`validate_region_sites.gd` 退出码 0；`python -m pytest tools/forest_generator/tests -q` 398 passed、`python -m pytest tools/tests -q` 247 passed；冒烟 948 项 / 0 失败 / 退出码 0；视觉门禁 0.00% / 退出码 0（雾林的道具没进抓图机位）；**变异验证**：把一个地点的 z 改到雾林带外 → 文件级与资源级闸门**各自**报红并点名是哪个地点；把 `RegionSites` 节点从场景摘掉 → 冒烟在「地点系统已加载」上如期变红；**高度不能拿 0 顶上**：地点在分块世界就绪前建造会全被摆在 y=0，掩体判定跟着错，症状却出现在另一处用例（射箭打林狼）上——症状在别处、根因在这里，所以改成轮询等分块世界出现，且冒烟钉了一条「地点贴在地形上（±0.5 m）」 |
| 2026-12-08 | 补上**雾林的安全据点**（C10 / C14 扩展）：地点表新增第三种 kind `camp`（**林中的旧柴棚**，x = 185 / z = −498）；据点能歇脚、记**检查点**、成为**快速旅行落脚点**，地图上画成绿色（`kind="safe"`）；新增 `SpawnPoint` 稳定 ID 与 `SpawnManager.DEFAULT_SPAWN_ID`（默认出生点写死，不靠「谁先注册谁当默认」）；`GameState.last_camp` 进存档 | `python tools/check_region_sites.py` 退出码 0（**30 条负例**，新增 7 条：据点缺 rest_prompt / 缺 discovery_text / 带 item_id、地标与资源点带 rest_prompt、据点摆到区外、合法据点不误报）；`validate_region_sites.gd` 退出码 0；冒烟 **967 项 / 0 失败** / 退出码 0（新增 `_test_fog_forest_camp`：能歇脚回满血与体力、歇脚后检查点记成据点自己、**倒下重生真的回到据点**、据点上了图且画成落脚点；死亡用例另加一条「**没有检查点时仍然回主营地**」）；视觉门禁 0.00% / 退出码 0；**查清一个真实的隐患**：据点是运行时造出来的，`SpawnManager` 分组扫描时它可能还不在树里——「据点没登记上出生点」会**静默**退化成「重生回主营地」，所以分组在场景里声明（`groups=["spawn_manager"]`）、`get_spawn()` 查不到时再扫一遍 |
| 2026-12-09 | 补上**雾林的世界任务**（C15 新登记 / C10 / C13 / C14 扩展）：`open-world-design.md` §2.2 那张表里空着的一格补上——三条支线 `fog_birch_wood` / `fog_warden_kit` / `fog_deadfall_trail` 挂在三个地标上，**走到地方才启动**；材料由地标的**发现奖励**当场给（发的量正好够一次制作），末了交回柴棚的火塘边（`camp.returned`，可重复）；地点表新增 `reward_items`（**只属于地标**）；任务闸门补上「地点表里的 id 也算可解析目标」与「目标数量也是形状的一部分」 | `python tools/check_region_sites.py` 退出码 0（**43 条负例**，新增 13 条）；`validate_region_sites.gd` 退出码 0；`python tools/check_mainline_alignment.py` 退出码 0（**25 条负例**，新增 6 条）；`python -m pytest tools/tests -q` 273 passed；冒烟 **996 项 / 0 失败** / 退出码 0（新增 `_test_fog_forest_quests`：走进地标 → 支线才启动、**发现奖励发得出材料**、真实制作推进阶段、真实营火交互交回、奖励发到手）；**变异验证 4 处**：删掉奖励挂载 → 11 条断言变红；摘掉任务注册 → 「支线启动」那条变红；把奖励比对弄瞎 → 地点闸门报红；把地点 id 读取弄瞎 → 任务闸门报红。**踩过的坑**：① Godot 写出的奖励是**跨行**数组、数量写成浮点、字典里的字符串不带 `&` 前缀——按想当然的格式去解析会一直读不出奖励；② **`location.entered` 目标不能用**：任务管理器是 `Main` 的子节点、`_ready()` 先于父节点，那个事件在支线启动**之前**就被消费掉了；③ 冒烟里**先走进地方、再看任务**，顺序反了看到的红是「任务还没启动」而不是「任务没被触发」 |
| 2026-12-11 | 补上**雾林的事件与隐藏地点**（C10 / C14 扩展）：`open-world-design.md` §2.2 里「动态事件、隐藏地点」这两格补上——事件 `fog_lanterns`「雾里的灯」（19:00–05:00 + 玩家在雾林 → 岭隘口往北亮起 22 盏灯，一路排到北界灯龛前 11 m）+ 隐藏地点「北界灯龛」（石龛、长明灯、写着「别把灯关掉」的木牌，两件独特物品，**不进地点表**——隐藏地点的价值在布置与来历）；事件系统新增 `region` 条件类型（读 `RegionSystem` 的生态区，不读地点触发器——前者是「片」，后者是「点」）；顺带修掉**发现文案从来没显示过**这个真缺陷（`discovery_text` 一直是死数据：触发器带着它、闸门要求它，但全仓库没有一处订阅 `location_discovered`） | `python tools/check_world_events.py` 退出码 0（**22 条负例**，新增「`region` 条件缺参数」一条）；`validate_world_events.gd` 退出码 0（4 个事件）；`validate_world_regions.gd` / `validate_region_sites.gd` 退出码 0；`python tools/check_mainline_alignment.py` 退出码 0；`python -m pytest tools/tests -q` **274 passed**；冒烟 **1043 项 / 0 失败** / 退出码 0（新增 `_test_fog_lanterns`：夜里在雾林成立、白天与松木林不成立、**灯链 22 盏全在雾林且贴地（悬空 0）**、末盏离灯龛 11.0 m、起点在岭隘口；新增 `_test_fog_lamp_niche`：灯龛在雾林里、贴地、走进去会被发现、**那段话真的打开**、两件独特物品只发一次、发现之前不上图、发现之后上图且位置从节点读）；视觉门禁 **0.00% / 退出码 0**（雾林的道具没进抓图机位）。**踩过的坑**：① 事件会**自然触发**——前面的用例把玩家在雾林里放了一阵，夜里事件就自己亮了，所以「事件之外灯链是暗的」不能想当然地断言，得先把事件收干净；② 发现会打开阅读界面，而**阅读界面开着时指南针是藏起来的**——猎人营地那条老用例没收拾现场，于是「按住 C 看指南针」变红，症状在别处、根因在发现流程；③ 两件奖励原先带 `quest_item` 标签，占的是**四个**任务物品槽位——前面用例塞满之后第二件发不出去，它们不是任何任务需要的东西，改成普通线索物品才对；④ **石龛第一版顶上长了一棵树**：程序化植被只认几处硬编码空地，作者摆的东西不在其中，而穿模不会让任何断言变红（「贴在地形上」只量高度）。补上 `ChunkedWorld.register_clearance()`：摆件**自己登记**清林区（不抄坐标），灯链沿途清一条 4.6 m 的窄路（必须大于灯间距的一半，否则相邻两片之间留缝、缝里照样长树），**据点（柴棚）周围也登记**；冒烟连**反向**断言一起钉着（清林区不能变成把整片林子清掉） |
| 2026-12-11 | 补上**敌人据点与「清理之后世界变了」**（`open-world-design.md` §5 / §8 第一次真正跑起来）：雾林西侧的**雾里的狼窝**（−230, −470）——三只狼守着一处岩檐；三只都倒下 → 世界旗标 `fog_den_cleared` 置上、窝口补给箱打开（狼牙 + 急救包）、**这一区不再多刷怪**（`RegionThreatSpawner.effective_extra`：区表里的 1.8 是规则、清过没有是处境，两者分开）；清理标记进存档，读档回来狼窝还是清的（敌人状态本身仍不入档，据点自己记着）。顺带把「作者摆的场所要登记清林区」用到据点上 | `python -m pytest tools/tests -q` 274 passed；八道 python 闸门退出码 0；冒烟 **1085 项 / 0 失败** / 退出码 0（新增 `_test_wolf_den`：贴地、登记清林区、清之前多刷 2 只、**只倒两只不算清**、三只都倒 → 这一区 0 只、狼牙只发一次、**新起一个狼窝节点验「读档回来还是清的」**）；视觉门禁 0.00% / 退出码 0。**踩过的坑**：① 冒烟红在一条**既有的偶发失败**上（「箭矢命中林狼」55→55 / 找不到弹道；2026-12-08 的旧代码上就有）——这轮把根因查清了：**瞬移 `CharacterBody3D` 之后物理服务器的碰撞体要等下一个物理帧才跟过来**，当帧射线读到的是旧位置（探针实测：当帧 nothing、一帧后 WOLF），而挑弹道的代码正是「瞬移完立刻搜索」；修法是挪完等一帧物理、跨帧后重取 space state、把别的狼挪开冻住（`_park_other_enemies`）、搜索半径放宽到 16 m，详见 [`performance-and-stability.md`](./performance-and-stability.md) §10；② 据点周围必须登记清林区，否则草与树会从岩檐里长出来 |
| 2026-12-22 | 补上**敌人状态入档**（C16 新登记 / C13 扩展）：`vertical-slice-completion.md` §4「击败后掉落……且**读档后不复活**」与 `combat-and-progression.md` §9「**存档加载后已击败的关键敌人状态正确**」这两条规格一直都在，代码里一直没做——`EnemyBase.get_persistent_state()` 写好了却**没有调用方**，作者的敌人死了读档会复活；狼窝那套「据点自己记着『清过了』」的世界旗标绕过了它，但那只管据点（营地那三只狼、守护者照样复活）。本轮把死亡写进存档（键是稳定 ID，与交互物同一套机制）、恢复分两条路径（读档那一刻盖回全场 / 读档之后才出现的敌人在自己的 `_ready` 里捡回来）、掉落跟着恢复但已捡走的不再出现；**谁进存档是显式声明**（`EnemyBase.persistent`），威胁刷怪器刷出来的野狼不入档——它们的 ID 跨会话不可复现 | `python -m pytest tools/tests -q` 全绿；冒烟 **1112 项 / 0 失败** / 退出码 0（新增 `_test_enemy_persistence`：稳定 ID 不撞号、刷怪器的狼死了不进存档、死掉的敌人进存档且存档文件里查得到、**读档后不复活**、没捡走的掉落重新出现、捡走的不再出现、没被杀过的敌人读档后还是活的）。**踩过的坑**：① 读档之后才出现的敌人若在自己的 `_ready` 里被恢复成死的，父节点正在装配子节点 → `add_child` 失败 → **掉落凭空丢失**，那个没入树的节点还会泄漏到退出（Godot 4 的 `add_child` 返回 void，检测不到「父节点正忙」，只能让这条路径延后一帧入树）；② `wolf.tscn` 把 `stable_id` 写死成 `wolf_01`，而那是营地 / 狼窝 / 刷怪器**共用**的通用场景——继承它又没改 ID 的实例会与营地那只狼共用一个存档键，一只死了另一只跟着「死」，读档回来就没狼了，而且没有任何报错会响；③ 恢复要**幂等**：跑两遍死亡表现会生成两份掉落，物品凭空多出来 |
| 2026-12-26 | 补上**雾林自己的主线**（C10 / C13 / C14 扩展）：章节 `fog_never_out`「别把灯关掉」——三步（北界灯龛取灯油 → 倒进岭隘口的灯桩 → 回柴棚歇脚），**走进雾林这一区就起头**（触发的是「区」不是一个点，与「雾里的灯」共用 `RegionSystem` 的判区逻辑：**判区只有这一份答案**）；新旗标 `fog_lamps_lit` 是**世界事实**（油倒进去之后灯链**从此常亮**，不再只亮在夜里），因此 C14 那条「装置置的旗标必须有人用」从「当门槛」扩到「**当门槛、或者有代码读它**」——两种都不是就是**死旗标**：写进去了没人读，而那段代码看上去全对；新增 `tools/world_flags.py` 扫 `game/scripts` 与 `game/autoload` 并**顺着 `const` 解一遍字面量**（代码里写的是 `get_flag(LAMP_FLAG, false)`，只认字面量会把读取漏掉、闸门自己就成了假警报）；C13 补上「**每条任务都得在 `main.gd` 里注册过**」——**资源存在 ≠ 任务被加载**，忘了注册的话那一章永远不会出现在任务栏里，而形状检查、可解析性检查全是绿的 | `python tools/check_mainline_alignment.py` 退出码 0（**28 条负例**，新增 4 条：忘了注册 / 注册了没登记过的任务 / 注册表真读自 main.gd / 读不到文件返回空集）；`python tools/check_world_regions.py` 与 `tools/check_routes.py` 退出码 0（**39 条** / **32 条负例**，各新增 2 条：有代码读它就不报 / 读的是别的旗标仍然要报）；`python -m pytest tools/tests -q` **337 passed**；冒烟 **1197 项 / 0 失败** / 退出码 0（新增 `_test_fog_never_out_trigger`：还没进雾林时章节没启动、走进雾林就起头——走真实路径让 `RegionSystem` 自己判；新增 `_test_fog_never_out_chain`：没拿到灯油就续不上桩子（提示写「还缺」）、油被消耗、旗标置上、**灯链白天也亮**、回柴棚歇脚章节完成、奖励到手）。**变异验证**：把两处旗标读取去掉 → 两道闸门立刻报红；放回去 → 变绿。**踩过的坑**：① 冒烟用例必须**拆成两条**——验「触发」那条要排在别的雾林用例前面（那些用例早把玩家搬进雾林了，「还没启动」就没法验），验「续油」那条又必须排在灯龛用例**后面**（油是灯龛的发现奖励），一条用例装不下这个先后关系；② `const LAMP_FLAG := &"…"` 这种**推断类型写法**的正则若只认 `: Type =`，常量就解不出来，旗标会被误判成没人用——闸门自己变成假警报 |
| 2026-12-29 | 补上**过度狩猎的代价**（C14 扩展 / C18 与 D7 新登记）：`archery-and-realism.md` §4 P2-1 那三条里，后两条落地——**杀得越多，这一区多刷狼**（账记在**世界事实** `GameState.hunt_kills` 里、进存档、与任务状态无关；只算**刷怪器刷出来的**狼，作者摆的不算滥杀；算**出生区**不算死亡地点；门槛 4 只、每多 2 只多刷 1 只、最多多刷 2 只；倍率 1.0 的区不受影响）与**守林日志里「狼比往常多」**（静态文本，守林员自己也杀了四只，后来又数到更多）。顺带修掉**坠落记录在传送后没复位**这个真 bug：坠落伤害算的是「起跳到落地的高度差」，最高点在起跳那一刻记下，传送之后那个最高点还留在原地——**在柴棚高处摔死的人，重生后落地会被再算一次摔，当场再死一遍**；修法是 `Player.teleport_to()` 成为唯一传送入口 + 玩家自己认出「位置突变」（与按上一帧速度推算的预期位置差 3 m 以上） | `python -m pytest tools/tests -q` 337 passed；冒烟 **1208 项 / 0 失败** / 退出码 0（新增 `_test_overhunting`：真实路径——进雾林 → 等刷怪器刷出狼 → 一只只打死 → 账涨 → 多刷 → 给提示；结束前复原账、复原玩家，并断言玩家还活着）。**变异验证**：把 `hunt_extra` 的加成去掉 → 「杀够了 → 这一区多出来的狼」变红；把 `hunt_kills` 的入档去掉 → 存档相关断言变红。**踩过的坑**：① **症状离原因隔了四层**：修之前玩家被一次「三十米高的陈旧坠落记录」摔死，**死亡界面留在场上** → 后面的用例里 `toggle_map()` 直接早退 → 地图上少了三个地标，而那条用例跟坠落一点关系都没有；② **瞬移要等的是「碰撞」不是「区块」**：区块建起来只要几帧，碰撞走的是另一条队列（每帧只建一块），早到一步脚下就没有地面，玩家会一路掉进虚空；③ **按秒走的效果要按时间等**：灯链淡出要三秒，而 headless 下一帧可能只有几毫秒——按 180 帧来等，在跑得快的机器上根本不够，断言在灯还没淡完的时候就去查了 |
