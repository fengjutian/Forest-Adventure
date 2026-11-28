# 森林生成管线规格（M3）

- 文档版本：V1.1（M3-1 实现期间修订：§4.1 键数 24→29、§5.2 一致性机制、§7 totals）
- 适用阶段：M3 程序化森林管线 → M4 内容替换
- 权威范围：SceneSpec 结构、资产契约、确定性契约、manifest 格式、Godot 导入检查规则
- 非权威范围：命名与 PBR 细节以 [`content-pipeline.md`](./content-pipeline.md) §4 为准；性能预算以 [`technical-design.md`](./technical-design.md) §5.4 为准；本文与两者冲突时以本文为准

---

## 1. 为什么需要这份文档

`technical-design.md` §6 与 `content-pipeline.md` §3 描述的是一条 **Blender 生成整场景、Godot 导入 GLB** 的管线。
但在这两份文档写下的同时，运行时已经长出了一套自己的世界生成系统，并且它已经跑通：

| 运行时事实 | 位置 |
|---|---|
| 全局高度真相 `TerrainField.height_at(x, z)` | `game/scripts/world/terrain_field.gd` |
| 区块流式加载、生成预算、种子派生 | `game/scripts/world/chunked_world.gd` |
| 区块网格、凹多边形碰撞、全局格点撒植被 | `game/scripts/world/world_chunk.gd` |
| 程序化网格与材质库 | `game/scripts/world/prop_kit.gd` |

两套系统都声称要"生成地形与植被"，**如果照原文实施，会出现两个高度真相、两套撒点逻辑**。
本文先裁决职责边界，再给出管线规格。

---

## 2. D1：职责边界（决策）

### 2.1 裁决

| 关注点 | 归属 | 落地位置 |
|---|---|---|
| 地形高度真相 | **运行时** | `TerrainField.height_at()` |
| 区块流式加载、生成预算、卸载 | **运行时** | `ChunkedWorld` |
| 植被撒点：在哪、哪种、多少 | **运行时** | `WorldChunk.build_vegetation()` |
| 资产网格：长什么样 | **Blender 管线** | `tools/forest_generator/` → `game/assets/generated/` |
| 材质、LOD、碰撞代理 | **Blender 管线** | 同上 |
| 稳定对象 ID、任务绑定、存档 | **Godot** | `EventBus` / `GameState` |
| manifest、校验值、预算统计 | **Blender 产出**，Godot 校验 | §7 / §8 |

一句话：**管线生产"资产"，运行时生产"世界"。**

### 2.2 理由

1. **无缝性已经是结构性保证，不是靠缝合补救的。**
   相邻区块在边界顶点上采样同一个 `height_at()`，世界坐标相同则高度必然相同，结构上不可能裂开。
   换成 Blender 烘焙地形，就必须另做一套"全局高度图采样器"来支撑玩家贴地、敌人落地和撒点，
   而 `TerrainField` 里已经调好的营地平整、溪谷下切、脊线门控三段逻辑会全部失效。
   单人开发下，这是**用一次高风险重写换一个离线烘焙速度**。

2. **撒点必须实时查询地形。**
   `WorldChunk` 的撒点规则同时用到坡度、密度噪声、溪谷距离、主路径距离和营地半径。
   这些量只有在地形生成时才知道，搬到 Blender 意味着运行时拿不到同等信息，
   只能把结果烘成一张点位表——而那样一来"改密度"就要重新烘焙全图。

3. **M3 真正要解决的是资产生产，不是场景烘焙。**
   M4 的交付物写得很清楚：「灰盒替换为正式或中等精度资产」。
   `PropKit` 里那些用基础几何体拼出来的低多边形树和石头，就是 M3 要替换的对象。
   让管线专注产资产，M3 的产出在 M4 可以直接交付。

4. **符合项目既定的策略。**
   `development-plan.md` §1 要求「先验证可玩性，再扩展世界，再提高内容生产效率」，
   §6 的风险应对写的是「锁定 P0，减少敌人和系统种类」。
   保留已经跑通的世界生成、把新增复杂度限制在"资产"这一个边界内，符合这两条。

### 2.3 被否决的替代方案

| 方案 | 否决理由 |
|---|---|
| **A. Blender 生成地形分块 GLB，Godot 导入** | 需要重写 `TerrainField` 为 heightmap 采样器，丢掉全部参数化调优；已验证的跨块无缝与确定性保证需要重新做一遍；单人开发风险过高 |
| **B. Blender 生成整个场景（含撒点）** | 运行时与管线各有一份撒点逻辑，必然随时间漂移；与存档的"改动区块"稀疏模型冲突（`GameState.chunk_modifications` 只能表达运行时改动，无法表达烘焙点位） |
| **C. Blender 出地形 GLB，Godot 仍用 `TerrainField` 查询** | 产生两个不一致的地形：一个决定看到什么，一个决定踩在哪。属于最坏情况 |

### 2.4 需要签字

D1 是本管线最大的架构决策。**在 M3-1 动工前需要项目负责人确认。**
若否决 D1，则方案 A 需要一份独立的迁移设计（heightmap 采样器、`TerrainField` 参数化回归、存档兼容），
工作量约为本文档其余部分的三倍。

---

## 3. SceneSpec

### 3.1 分层结构

```text
SceneSpec
├── schema_version   规格版本
├── seed             资产种子（决定资产形态；不是运行时的世界种子）
├── region           区域身份与规模
├── world            世界外观参数  ← v1 不参与生成，v2 预留
├── assets           资产生产清单    ← v1 的主体
├── budget           资源预算
└── export           导出配置
```

### 3.2 完整结构（schema_version 1.1）

```json
{
  "schema_version": "1.1",
  "seed": 41721,
  "region": {
    "id": "pine_valley",
    "size_m": [1024, 1024],
    "style": "realistic",
    "season": "late_summer"
  },
  "world": {
    "terrain": {
      "amplitude": 7.0,
      "macro_amplitude": 26.0,
      "detail_amplitude": 1.4,
      "ridge_center_z": -340.0,
      "ridge_width": 140.0,
      "ridge_height": 50.0
    },
    "creek": {
      "center_x": 11.0,
      "half_width": 2.4,
      "depth": -1.15
    },
    "camp": {
      "flat_radius": 15.0,
      "blend_radius": 24.0,
      "height": 0.0
    },
    "vegetation": {
      "max_density": 0.72,
      "birch_ratio": 0.22,
      "snag_ratio": 0.07,
      "deadwood_ratio": 0.012,
      "rock_density": 0.16,
      "shrub_density": 0.30,
      "ground_cover_density": 0.50
    }
  },
  "assets": {
    "vegetation": [
      {
        "key": "pine_0",
        "variant": "pine",
        "lods": [0, 1, 2],
        "collision": "capsule",
        "height_m": [7.5, 12.0],
        "tags": ["sway"]
      },
      {
        "key": "rock",
        "variant": "rock",
        "lods": [0, 1],
        "collision": "box",
        "height_m": [0.6, 1.8],
        "tags": []
      }
    ],
    "props": [
      {
        "key": "cabin",
        "variant": "building",
        "lods": [0, 1, 2, 3],
        "collision": "box",
        "height_m": [3.0, 3.6],
        "tags": ["authored"]
      }
    ]
  },
  "budget": {
    "max_tris_lod0_per_asset": 900,
    "max_tris_lod1_per_asset": 300,
    "max_materials": 24,
    "max_textures": 48,
    "max_total_bytes": 33554432
  },
  "export": {
    "format": "glb",
    "apply_transform": true,
    "material_mode": "vertex_color"
  }
}
```

### 3.3 字段说明与约束

| 字段 | 类型 | 约束 | 说明 |
|---|---|---|---|
| `schema_version` | string | `"1.1"` | 不兼容变更必须升主版本 |
| `seed` | int | 0 ≤ s < 2³¹ | 决定所有资产形态。**这是资产种子**，与运行时的世界种子（`TerrainField.DEFAULT_SEED`，决定地形与撒点）是两个不同的量，不要混用 |
| `region.id` | string | `^[a-z][a-z0-9_]*$` | 同时用作产物目录名 |
| `region.size_m` | [number, number] | 均为正 | 区域边长（米） |
| `assets.*[].key` | string | 见 §4.1 | **必须与运行时 `mesh_for()` 的键完全一致** |
| `assets.*[].lods` | int[] | 升序、连续、从 0 开始 | LOD 编号集合 |
| `assets.*[].collision` | enum | `capsule` \| `box` \| `none` | 禁止三角网格碰撞 |
| `assets.*[].height_m` | [number, number] | min < max，均 > 0 | 用于边界检查与摆放缩放 |
| `assets.*[].tags` | string[] | 已知标签：`sway` `authored` `emissive` | `sway` 触发运行时风摆着色器 |
| `budget.max_tris_lod0_per_asset` | int | > 0 | 超预算即失败，不静默截断 |
| `export.material_mode` | enum | `vertex_color` | v1 仅支持该值 |

### 3.4 `world` 段在 v1 不参与生成

`world` 段的参数**逐项对应 `TerrainField` 与 `WorldChunk` 里的现有常量**
（见 `terrain_field.gd` 的 `amplitude` / `macro_amplitude` / `ridge_*` / `creek_*` / `camp_*`，
以及 `world_chunk.gd` 的 `BIRCH_RATIO` / `SNAG_RATIO` / `ROCK_DENSITY` 等）。

它当前的作用是**世界外观基准**：让管线产出的资产与运行时世界的地貌、密度、比例对齐。
v1 的管线**不读取**这一段去生成任何东西。

接入运行时的时点定为 v2：届时 `TerrainField` 改为从 `scene_spec.json` 加载参数，
并补一条回归测试保证「加载后的高度场与硬编码常量逐点一致」。
**在 v2 之前，`world` 段的所有数值改动不产生任何运行时效果**——这一点必须写进工具提示，避免误以为改了参数就能改地形。

---

## 4. 资产契约

### 4.1 资产键（接缝）

运行时通过字符串键取网格。**这个键就是管线与运行时的接缝**，键名不一致 = 运行时拿不到资产。

但运行时**有两处不同的取网格方式**，不是一处：

| 接缝 | 调用点 | 键数 | 说明 |
|---|---|---|---|
| `mesh_for` | `ChunkedWorld.mesh_for(key)`（`chunked_world.gd`） | 13 | 植被，`WorldChunk` 按字符串键批量取网格 |
| `make_prop` | `PropKit.make_prop(key)`（`prop_kit.gd`） | 16 | 道具，按 `StringName` match 分支取 |

M3-1 时道具键里有 5 个（`cabin` / `cabin_windows` / `supply_shed` / `target` / `lantern_glass`）
曾是**第三种接缝** `direct`：营地装配处硬编码调用 `PropKit.make_cabin()` 这类函数，
运行时没有字符串键可查，管线产的 GLB 接不上。
**M3-2 已补齐**：`PropKit.make_prop()` 扩成完整的 16 键注册表，
营地装配处的调用点也全部改成 `PropKit.make_prop(&"cabin")` 形式。`direct` 这一类因此消失。

管线必须生产的键，以及它们在运行时的用途：

| 键 | 类型 | 接缝 | 变体 | 运行时用途 | 撒点占比 |
|---|---|---|---|---|---|
| `pine_0` … `pine_4` | 树 | `mesh_for` | 5 | 松树乔木 | 与桦树合计 100% |
| `birch_0` … `birch_1` | 树 | `mesh_for` | 2 | 桦树乔木 | 22% |
| `snag` | 树 | `mesh_for` | 1 | 枯立木 | 7% |
| `log` | 木 | `mesh_for` | 1 | 倒木 | 1.2% |
| `stump` | 木 | `mesh_for` | 1 | 树桩 | 1.2% |
| `rock` | 岩石 | `mesh_for` | 1 | 岩石 | 16% |
| `shrub` | 灌木 | `mesh_for` | 1 | 灌木 | 30% |
| `grass` | 地被 | `mesh_for` | 1 | 草丛 | 50% |
| `cabin` | 建筑 | `make_prop` | 1 | 营地木屋 | 营地装配 |
| `cabin_windows` | 特效 | `make_prop` | 1 | 窗内暖光（自发光） | 营地装配 |
| `supply_shed` | 建筑 | `make_prop` | 1 | 物资棚 | 营地装配 |
| `generator` | 道具 | `make_prop` | 1 | 发电机 | 营地装配 |
| `target` | 道具 | `make_prop` | 1 | 训练靶 | 靶场 |
| `signpost` | 道具 | `make_prop` | 1 | 路牌 | 营地装配 |
| `tent` | 道具 | `make_prop` | 1 | 帐篷 | 营地装配 |
| `lantern_post` | 道具 | `make_prop` | 1 | 灯柱 | 营地装配 |
| `lantern_glass` | 特效 | `make_prop` | 1 | 灯柱玻璃（自发光） | 营地装配 |
| `woodpile` | 道具 | `make_prop` | 1 | 柴堆 | 营地装配 |
| `barrel` | 道具 | `make_prop` | 1 | 木桶 | 营地装配 |
| `crate` | 道具 | `make_prop` | 1 | 物资箱 | 可交互物 |
| `radio` | 道具 | `make_prop` | 1 | 无线电 | 可交互物 |
| `campfire_stones` | 道具 | `make_prop` | 1 | 营火石圈 | 可交互物 |
| `campfire_logs` | 道具 | `make_prop` | 1 | 营火柴 | 可交互物 |
| `grass_tuft` | 植被 | `make_prop` | 1 | 拾取物视觉 | 掉落物 |

> **这张表有 24 行，但展开后是 29 个键。**
> `pine_0 … pine_4` 与 `birch_0 … birch_1` 是区间，各占 5 个和 2 个键；
> 13 个植被键 + 16 个道具键 = **29 个键**。
> 早先版本把「24 个键」写进 §7 的 manifest 示例与 §10 的 M3-3 退出条件，
> 是把**表格行数**当成了**键数**。以本节为准。

**清单外的键一律不生产。** 运行时 `mesh_for()` 对未知键只打一条 `GameLog.warn`，
不会崩——这类问题必须在导入检查阶段就被拦住（§8 检查项 2）。
反过来，**清单内的键一个都不能少**：管线的 SceneSpec 必须恰好声明这 29 个键，
少一个意味着该资产永远不会被生产（§8 检查项 2 的完整性校验）。

键表的唯一真相源是 `tools/forest_generator/lib/asset_keys.py`，
并由 `tools/forest_generator/tests/test_asset_keys.py` 反向解析
`world_chunk.gd` / `prop_kit.gd` / `chunked_world.gd` 核对——
改了运行时的变体数量而忘了同步管线，测试会直接失败。

角色与第一人称视图模型（`wolf_body`、`wolf_leg`、`arrow`、`bow_frame`、`bow_string`、
`player_hand`、`player_forearm`、`nocked_arrow`、`player_body`）**不属于本管线**，
它们是 M4 的人工资产，沿用 `PropKit` 的调用点。

### 4.2 原点约定

- 网格原点必须位于**资产落地接触面**，即 y = 0 是地面。
- 树资产的原点必须在**树根**，不能在几何中心。
  原因：运行时风摆着色器 `PropKit.swaying_material()` 用
  `VERTEX.y / sway_height` 做高度加权，原点错了会导致整棵树以腰为轴摆动，或根部摆动而树冠不动。
- 建筑类资产的原点在其底面中心。
- **允许刻意埋入**：少数资产的造型就是下半截埋进土里（营火石圈），
  这类键在键表契约里声明 `ground_sink_m`（允许的埋入深度，米），
  检查项 8 按它放宽。没有声明的键一律按 0.05 m 的通用容差判。
- 禁止负缩放（`content-pipeline.md` §4.1 已规定，导入检查会复核）。

### 4.3 材质契约

**v1 只支持 `material_mode: "vertex_color"`。**

GLB 必须包含 `COLOR_0` 顶点色属性，运行时继续使用现有的两张材质：

| 运行时材质 | 用途 | 对管线的要求 |
|---|---|---|
| `PropKit.painted_material()` | 顶点色即反照率 | 顶点色必须非空且不全是白色 |
| `PropKit.swaying_material()` | 顶点色 + 高度加权风摆 | 同上；资产须带 `sway` 标签 |

**为什么 v1 不做 PBR 贴图**：`swaying_material()` 是手写 shader，`fragment()` 里只有
`ALBEDO = COLOR.rgb`，不采样任何贴图。若此时引入贴图资产，贴图会被静默丢弃——
画面看起来"没贴图"，但排查起来要跨 GDScript 和 Blender 两侧。

PBR 留到 v2，届时需要：改写风摆 shader 支持 albedo texture 与法线贴图、
引入材质库与纹理数组、以及贴图分辨率预算。v2 的改动范围见 §10 里程碑 M3-4。

`glow_material()`（自发光）用于 `cabin_windows` 与 `lantern_glass`：
这两个资产的顶点色需配合运行时既有的自发光材质使用，**v1 仍走顶点色路径**，不产出 Emission 贴图。

### 4.4 LOD 与碰撞

- LOD 编号从 0 开始、连续、升序。LOD0 精度最高。
- 三角面数随 LOD 递增方向**递减**，且 LOD1 ≤ LOD0、LOD2 ≤ LOD1。
- 碰撞代理类型限 `capsule` / `box` / `none`，**禁止用三角网格碰撞**。
- 草丛、灌木默认 `collision: "none"`。
- LOD 资产与碰撞代理可以放在同一个 GLB 里（多 primitive + 命名约定），
  但必须能从文件名区分：`env_tree_pine_a_lod0.glb`（命名规范见 `content-pipeline.md` §4.2）。

---

## 5. 确定性契约

### 5.1 目标

同一 `generator_version` + 同一 `seed` + 同一 SceneSpec → 逐字节相同的 manifest。
这是 M3 的退出条件之一（`development-plan.md` M3 退出条件第 1 条）。

### 5.2 种子派生算法（FNV-1a 32 位）

管线与运行时必须使用**同一个算法**，且该算法不依赖语言特有的整数语义。

```text
seed = base_seed AND 0xFFFFFFFF
for each byte b in utf8(key):
    seed = (seed XOR b) * 16777619 AND 0xFFFFFFFF
seed = (seed MOD 2147483647) + 1
```

- Python：`seed = (seed ^ b) * 16777619 & 0xFFFFFFFF`，每步都截断。
- GDScript：`*` 是 64 位有符号，但 `& 0xFFFFFFFF` 之后结果与 Python 一致。
  GDScript 的 `&` 对负数按二进制补码处理，因此**必须先 `& 0xFFFFFFFF` 再算**，
  或在最后统一 `& 0x7FFFFFFF`（两种写法等价，实现时选一种并写进单元测试）。

参考实现：`tools/forest_generator/lib/seed.py` 与 `game/scripts/core/seed_util.gd`。
两侧**不是互相比对**，而是对同一份**黄金向量**各自复现——
`game/tests/fixtures/seed_golden.json` 由第三份独立实现算出，
含 29 个资产键 × 6 个 base_seed 共 174 组结果，外加 6 组边界用例
（空串、非 ASCII、超长键、结尾换行）。
Python 侧由 `tools/forest_generator/tests/test_seed.py` 校验，
GDScript 侧由 `game/tests/test_smoke.gd` 的 `_test_seed_consistency()` 校验。

这样做的理由：两侧互相比对只能证明"它们一样"，不能证明"它们对"。
三方一致才能排除两侧犯了同一个错。

### 5.3 浮点与顺序

- 所有随机取样使用固定的派生种子，**不得依赖遍历顺序之外的任何隐式状态**。
- 资产形态的随机数按"每个资产一个种子、每次取样推进序列"的方式消费，
  避免同一资产在不同调用点取到不同结果。
- Blender 的随机数不参与资产形态生成：形态种子一旦确定就固定，
  Blender 只负责把确定下来的参数变成网格。
- 顶点顺序、索引顺序、材质槽顺序都必须稳定，否则 sha256 会漂移。
  glTF 导出前按材质名与顶点位置排序。

### 5.4 跨语言一致性检查清单

生成 manifest 时，管线必须额外产出一份 `seed_report.json`，列出每个资产的
`key` 与最终派生种子。Godot 侧的导入检查器重算一遍并比对——
这是抓"Python 与 GDScript 算术不一致"的最直接手段。

---

## 6. 目录与产物布局

```text
tools/forest_generator/
├── main.py                      命令行入口
├── lib/
│   ├── seed.py                  §5.2 种子派生
│   ├── manifest.py              manifest 读写与统计
│   └── budget.py                预算检查
├── schemas/
│   └── scene_spec.schema.json   §3 的 JSON Schema
├── presets/
│   └── pine_valley.json         §3.2 的实例
├── blender/
│   ├── vegetation.py            树、灌木、草、岩石
│   ├── props.py                 建筑与道具
│   ├── materials.py             顶点色材质
│   ├── exporter.py              GLB 导出
│   └── renderer.py              预览图
└── output/                      生成产物（不入库）

game/assets/generated/
└── pine_valley/
    ├── manifest.json
    ├── seed_report.json
    └── meshes/
        ├── env_tree_pine_a_lod0.glb
        └── ...
```

生成产物与人工资产分目录保存（分层见 `content-pipeline.md` §2，
"生成器不得覆盖 authored 目录"见 `technical-design.md` §6.4），
**生成器不得覆盖 `game/assets/authored/`**。

---

## 7. manifest 格式

```json
{
  "manifest_version": "1.0",
  "schema_version": "1.1",
  "generator_version": "0.1.0",
  "seed": 41721,
  "region_id": "pine_valley",
  "material_mode": "vertex_color",
  "generated_at": "2026-11-17T12:00:00Z",
  "environment": {
    "python": "3.13",
    "blender": "5.3.0"
  },
  "assets": [
    {
      "key": "pine_0",
      "variant": "pine",
      "files": [
        { "lod": 0, "path": "meshes/env_tree_pine_a_lod0.glb", "sha256": "…", "bytes": 51234 }
      ],
      "tris": { "lod0": 412, "lod1": 96, "lod2": 24 },
      "bounds": {
        "min": [-1.20, 0.00, -1.20],
        "max": [ 1.20, 9.80,  1.20]
      },
      "collision": { "type": "capsule", "radius": 0.28, "height": 9.80 },
      "tags": ["sway"]
    }
  ],
  "totals": {
    "assets": 29,
    "files": 81,
    "bytes": 4821004,
    "tris_lod0": 8012,
    "materials": 9,
    "textures": 0
  },
  "warnings": []
}
```

> **示例里哪些数字是实数、哪些是示意值：**
>
> - `assets: 29` —— 由 §4.1 的键表展开而来，**可推导**。
> - `files: 81` —— 各资产声明的 LOD 数之和，**可推导**
>   （松树 5×3 + 桦树 2×3 + 枯立木 1×3 + 倒木/树桩/岩石/灌木/草丛 5×2 = 34，
>   道具 47，合计 81）。
> - `bytes` / `tris_lod0` / `materials` / `textures` —— **示意值**。
>   真实值必须由 `lib/manifest.py` 从实际产物统计得出，不允许手写
>   （下面「约束」第 2 条）。
> - `textures: 0` —— v1 只做顶点色，不产出贴图，这个数是**确定**的。

约束：

- `manifest_version` 与 `schema_version` 都必须记录。`generator_version` 变化导致输出变化时必须提升它
  （`content-pipeline.md` §9）。
- `totals` 必须由实际产物统计得出，不允许手写。
- `warnings` 非空时不阻断产出，但导入检查器会把非空 warning 标为需人工确认。
- 写入采用**临时文件 + 原子替换**，并保留上一版有效输出；
  失败的任务不得覆盖上一版有效输出（`content-pipeline.md` §8）。
- **`bounds` 用运行时坐标系（Y-up），不是 Blender 的 Z-up。**
  Blender 报告的包围盒是本地坐标（Z 是高度轴），导出成 glTF 时 Blender 会自动转成 Y-up，
  但报告里的数字不会跟着转——原样写进 manifest 就会把树高读成树宽
  （`pine_0` 是 11.28 m 的树，Blender 原值 `z∈[0, 11.28]`，
  原样写出来读成「X 跨度 5.08 m 的矮桩」）。
  换算规则在 `lib/build.py` 的 `_bounds_to_runtime_frame()`：
  **x 不变、y 取 Blender 的 z、z 取 Blender 的 −y**。
  导入检查器（§8 检查项 6）按本约定校验，不按 Blender 坐标校验。

---

## 8. Godot 导入检查器

位置：`game/scripts/world/asset_validator.gd`（检查逻辑，`class_name AssetValidator`）
与 `game/tests/asset_check.gd`（命令行入口，`extends SceneTree`，可在无头模式运行）。
**逻辑与入口分开**，是为了让冒烟测试能直接调用检查逻辑，而不是只能通过命令行间接验证。

调用：

```powershell
& $env:GODOT_EXE --headless --path game --script res://tests/asset_check.gd
```

也可以指定别的 manifest / SceneSpec（负例夹具就是这么跑的）：

```powershell
& $env:GODOT_EXE --headless --path game --script res://tests/asset_check.gd -- `
    --manifest res://tests/fixtures/asset_check_bad/manifest.json `
    --spec res://tests/fixtures/asset_check_bad/scene_spec.json
```

退出码：`0` = 没有 P0/P1；`1` = 有 P0 或 P1；`2` = 用法错误；`3` = 执行超时。

资产本身能否被 Godot 导入，由 `--import` 步骤覆盖（导入失败即非零退出码）。

> **`--script` 模式的一个坑（真踩过）**：`extends SceneTree` 的脚本里，
> 只要 `_initialize()` 中途有一处脚本报错，GDScript 会当场中断整个函数，
> 后面的 `quit()` 永远轮不到执行——SceneTree 照常进入主循环，
> 进程就一直转下去，CI 上表现为「卡住了」而不是「失败了」。
> 所以 `asset_check.gd` 挂了一个 60 秒的看门狗定时器，
> 保证无论怎么出错进程都会退出，并给出非零退出码。

### 跨语言契约

检查器要用到 §4.1 的键表和管线的当前版本。这两样**不在 GDScript 侧抄**，
而是由 Python 侧生成契约文件、两侧共读：

| 契约 | 维护方 | 读取方 |
|---|---|---|
| `game/tests/fixtures/asset_table.json` | `main.py --emit-asset-table` | `AssetValidator` |
| `game/tests/fixtures/generator_version.json` | 手工维护 | `AssetValidator` + `lib/build.py` |

键表曾经被 GDScript 抄了一份，那份副本已经漏过 `grass_tuft`；
「变体字母」的推导规则（`pine_3` → `d`，无序号后缀 → `a`）抄一次就要抄两遍。
所以现在 GDScript 侧只读不抄，漂移由 `tests/test_asset_table.py` 断言拦下：
改了 `asset_keys.py` 忘了重新生成契约文件，测试就红。

### 检查项

| # | 检查 | 失败级别 |
|---|---|---|
| 1 | manifest 存在且符合 §7 结构 | P0 |
| 2 | 每个 `key` 在 §4.1 的已知键表内，且该有的键一个不少 | 见下方「检查项 2 的分级」 |
| 3 | 每个文件存在，sha256 与字节数与 manifest 一致 | P0 |
| 4 | 单资产 LOD0 三角面 ≤ 预算（按**真实几何**判定，不信 manifest 自称） | P0 |
| 5 | LOD 数量与声明一致，且三角面随 LOD 递减 | P0 |
| 6 | 碰撞代理存在且类型合法（非三角网格） | P0 |
| 7 | `material_mode = vertex_color` 时 COLOR_0 存在且非全白（带 `emissive` 标签的键豁免「全白」这半条） | P0 |
| 8 | 包围盒 min.y ≈ 0（原点接触面约定，允许键表声明的埋入深度），且 manifest 声明的包围盒与真实几何一致 | P1 |
| 9 | 材质总数 ≤ 预算，纹理数 ≤ 预算，总字节数 ≤ 预算 | P1 |
| 10 | 资产包围盒尺寸在 SceneSpec 声明的 `height_m` 区间附近 | P1 |
| 11 | 文件命名符合 `type_variant_lod` 规范 | P2 |
| 12 | 重算种子与 `seed_report.json` 一致 | P0 |
| 13 | `generator_version` 与管线当前版本一致 | P1 |
| 14 | `warnings` 为空 | P2 |

P0 / P1 阻断构建（`development-plan.md` §5：垂直切片发布前必须清除所有 P0/P1 缺陷）。
P2 记录到日志不阻断。

> **检查项 2 的分级（决策 D2）**
>
> §4.1 的 29 个键分属两条接缝，缺键的后果一样，所以分级也一样：
>
> - **植被键（13 个）缺失 = P0**。这 13 个由管线产出，缺了就等于资产永远不会被生产。
> - **道具键（16 个）缺失 = P0**。M3-3 起这 16 个也由管线产出
>   （`PropKit.make_prop()` 的几何已被管线逐顶点复刻并接管），
>   缺了同样是资产不存在。此前道具由运行时程序化生成、缺了不算事，才定成 P2；
>   管线接管后已翻转为 P0。
> - **未知键（不在 §4.1 表内）= P0**。manifest 里出现表外的东西，说明两侧对不上。
> - **SceneSpec 声明了、manifest 里没有的键 = P1**。规格与产物不一致。

> **检查项 4 按真实几何判定**：manifest 声称自己没超预算没有意义，
> 三角面从磁盘上的 GLB 重新数。LOD1 的预算（`max_tris_lod1_per_asset`）也查，
> 与 `lib/budget.py` 对齐——两侧查的不是同一套预算，那才叫漏。

> **检查项 8 的后半段**是抓住「manifest 的包围盒写成了 Blender 的 Z-up 坐标」
> 那个 bug 的地方。manifest 的 `bounds` 必须用运行时坐标系（Y-up，§7），
> 而检查器量的是 Godot 导入后的真实网格。
>
> **检查项 8 的前半段问的是设计问题，不是数据问题**：
> 「这个资产的原点站在地上吗？」数据那一半（min.y 到底是不是 manifest 写的那个数）
> 由后半段盯着，而后半段管不了「这个资产**故意**把下半截埋进土里」。
>
> 所以键表契约里给每个键一个 `ground_sink_m`（允许的埋入深度，单位米，默认 0）：
> 通用容差 0.05 m 覆盖「草叶、岩石的底面探进土里一点」，
> 键表声明的 `ground_sink_m` 覆盖**刻意**埋进去的造型。
> 目前只有一个键需要：`campfire_stones` —— 营火石圈的石头下半截埋进土里才像嵌在地上，
> 球心在 y = 0.1、Y 向压扁到 0.165，实测 min.y = -0.065。
> 这是手工调出来的造型，**不能为了让检查器闭嘴就把石头抬起来**——
> 抬起来石圈会浮在地表上，一眼假。

> **材质 / 纹理计数口径**：`materials` / `textures` 由 `lib/glb.py` 直接读 GLB 的 JSON chunk 统计
> （按名字去重，多档 LOD 共用材质只算一个），不再写死 0。
> 当前导出侧是 `export_materials="NONE"`（顶点色 + 运行时共享材质），所以真实产物是 0 / 0 ——
> 检查项 9 因此恒真，这是**设计结果**，不是接线缺失；接入材料库后数字会自动进预算。
>
> **检查项 7 的「全白」豁免**：自发光资产（`cabin_windows` / `lantern_glass`，
> manifest 条目里带 `emissive` 标签）的 albedo 来自运行时的自发光材质
> （`PropKit.glow_material()` 经 `material_override` 套上去），
> 顶点色是白的是**对的**——玻璃罩本来就该是白的，颜色是运行时给的。
> 这类键豁免「全白」这半条检查（COLOR_0 存在这半条仍然查）。
> 这条豁免不是为了让检查器闭嘴：没有它，`lantern_glass` 会被判成
> 「导出漏了颜色」的 P0，而它的顶点色确实就是白的。

### 检查器自身的可靠性

检查器必须有一个**已知会失败的夹具**（故意越界的 manifest），
随管线一起进版本库，并由无头测试跑一次，确认它真的报错。
否则"检查器永远通过"和"检查器有效"无法区分。

夹具在 `game/tests/fixtures/asset_check_bad/`：

| 文件 | 作用 |
|---|---|
| `manifest.json` | 故意做坏的 manifest：缺字段、未知键、错 sha256、错三角面数、非法碰撞类型 |
| `scene_spec.json` | 故意做坏的 SceneSpec：高度区间离谱、预算压到 1 |
| `seed_report.json` | 故意写错的派生种子 |
| `*.glb` | 四份**故意做坏**的 GLB（手写最小 glTF 二进制，不依赖 Blender） |

**夹具必须触发全部 14 项检查**，冒烟测试逐项核对被触发的检查编号。
只断言「报错了」是不够的：某一项检查要是因为一个笔误静默失效，
"检查器永远通过"和"检查器有效"就分不出来了。

坏 GLB 之所以要造真的二进制，而不只是把 manifest 里的数字写错：
manifest 说自己有多少三角面不算数，磁盘上那个 GLB 到底长什么样才算数。
检查项 7（顶点色）和检查项 8（原点贴地）只能从真实网格上看出来。

生成器在 `tools/forest_generator/lib/fixture_glb.py`，
`tests/test_fixture_glb.py` 断言夹具与生成器输出逐字节一致——
夹具进了版本库就必须能原样重建。

---

## 9. 局部重生成

`content-pipeline.md` §7 给出的 `update_layer` 操作需要扩展为按**资产**粒度：

```json
{
  "operation": "update_asset",
  "region_id": "pine_valley",
  "key": "pine_0",
  "changes": { "height_m": [8.0, 13.0], "tags": ["sway"] }
}
```

规则：

- 重生成单个资产**只影响该 key**，其他资产的文件与 sha256 必须保持不变。
- 重生成后重新计算该资产的派生种子，manifest 中其余条目原样保留。
- **不得触碰 `game/assets/authored/`**（`technical-design.md` §6.4；分层见 `content-pipeline.md` §2）。
- 人工在 Godot 侧对生成资产做的调整不能写在生成文件内部；
  重新生成时只替换生成部分，人工部分由稳定锚点 ID 重新绑定。

实现上，manifest 的每个资产条目独立可寻址，是"局部重生成不波及他人"的前提。

### 9.1 实现现状

`tools/forest_generator/lib/update.py` + `main.py --update-asset <op.json>`：

```powershell
python tools/forest_generator/main.py --update-asset op.json
```

**为什么不能直接用 `--build --build-keys pine_0`**

`build_assets()` 产出的 manifest 只含它构建的那几个键。
全量构建时这是对的；局部重生成时却是灾难——
改一棵树的高度，manifest 里其余 28 个键的条目全被抹掉了，
运行时那些资产直接「不存在」，而且**不会报任何错**。

所以局部重生成走另一条路：构建完一个键之后**合并**进已有的 manifest，
其余条目原样保留。为此 `build_assets()` 多了一个 `install=False`：
只构建、不安装，产物留在暂存目录里等合并。

| 环节 | 做法 |
|---|---|
| 操作校验 | `parse_operation()`：操作类型、键在 §4.1 表内、`changes` 字段在白名单内；不合法就**一个文件都不动** |
| 改动落点 | 改动应用到 SceneSpec 的**副本**上，副本先过一遍两层校验（schema + 语义），不合法就整个拒绝 |
| 构建 | 只构建该键，`install=False` |
| 合并 | manifest 里该键的条目换掉，其余条目**原对象保留**；`totals` 按合并后的全集重算 |
| 预算 | 按**合并后的全集**判——只看被重建的那一个键是不够的 |
| 种子 | `seed_report.json` 里该键的条目重算（`derive_seed(base_seed, key)`），其余不动 |
| 落盘顺序 | 文件 → SceneSpec → seed_report → **manifest 最后写** |

manifest 最后写跟全量构建一个理由（§6）：中途被打断时 manifest 里的 sha256
仍指向旧文件，导入检查器能查出不一致，而不是静默损坏。

该键不再需要的旧文件（LOD 变少时）在 manifest 写完之后才删——
留着只是个没人引用的孤儿文件；删早了则会让 manifest 指向不存在的文件（P0）。

**SceneSpec 会被一起改**。不改的话，下次全量构建会把这次改动冲掉——
manifest 说 pine_0 是 16~20 m，SceneSpec 还写着 7.5~12 m，检查项 10 立刻报出来。
这跟 `content-pipeline.md` §7 的口径一致：AI 的输出就是 SceneSpec JSON。

#### 顺带查出一个真 bug：SceneSpec 的 `height_m` 没接进派生

写隔离性测试时发现：改了 `height_m` 重生成，**产出的 GLB 一个字节都没变**。

根因在 `lib/build.py`：

```python
build_spec = params.derive_params(base_seed, key, info, lod)   # ← 少传了 SceneSpec 条目
```

`derive_params()` 的高度区间来自它的 `entry` 参数（SceneSpec 的资产条目），
不传就回落到形态模板的默认 `height_range`。
也就是说 **SceneSpec 声明的 `height_m` 从来没进过派生**——
声明与模板默认值恰好相同，所以这个缺陷一直没暴露。

接上之后现有产物**一个字节都不变**（13 个植被键的声明区间与模板默认区间逐个核对过，
零个不一致），但 `update_asset` 改高度从此真正生效。

这正是局部重生成该有的价值：**它把「声明」和「产物」之间的缝给顶开了。**
全量构建只会原样重跑一遍，声明改了而产物没跟着改的事，它发现不了。

---

## 10. 里程碑拆分

| 里程碑 | 交付 | 退出条件 |
|---|---|---|
| **M3-1** 规格与骨架 | 本文档冻结；SceneSpec JSON Schema；`lib/seed.py` + `seed_util.gd` 与一致性单测；`main.py --validate` 能校验 SceneSpec | SceneSpec 非法输入必须失败；两侧种子派生结果逐位一致 |
| **M3-2** 单资产端到端 | 1 个松树资产（`pine_0`）走完：SceneSpec → Blender → GLB → manifest → Godot 侧 `mesh_for("pine_0")` 能取到该网格 | 运行时加载的是管线产出的 GLB 而不是 `PropKit` 的程序化网格；同 seed 重跑 sha256 不变 |
| **M3-3** 全量资产 | §4.1 全部 29 个键 | 导入检查器全部通过；帧时间不劣于现状（当前 1080p 平均帧 7.8 ms） |
| **M3-4** 工程化 | 导入检查器 + 失败夹具；局部重生成；预览图渲染；CI 接入 | 局部重生成不波及其他资产；失败夹具能触发 P0 |

**M3-1 不碰 Blender。** 先把 Schema、种子、预算、manifest 这些纯逻辑跑通并测住，
再接 Blender。这样出问题时能立刻分清是"规格错了"还是"Blender 脚本错了"——
这正是 `development-plan.md` §1「AI 接入晚于确定性的 Blender 生成器」要防的那类混淆。

### 10.1 M3-1 实现现状

M3-1 已完成。交付物与实测结果：

| 交付 | 位置 | 实测 |
|---|---|---|
| SceneSpec JSON Schema（draft 2020-12） | `tools/forest_generator/schemas/scene_spec.schema.json` | 零依赖子集校验器 `lib/jsonschema_mini.py` 校验通过 |
| 两层校验 | `lib/spec.py` | 25 个改坏场景**全部**非零退出并打印具体 error；合法 preset 退出 0 |
| 种子派生（Python） | `lib/seed.py` | 174 组向量 + 6 组边界用例逐位复现黄金向量 |
| 种子派生（GDScript） | `game/scripts/core/seed_util.gd` | 同上，`test_smoke.gd` 的 `_test_seed_consistency()` 校验 |
| 资产键表 | `lib/asset_keys.py` | 29 键 / 13 植被 / 16 道具；接缝 13 / 11 / 5 |
| 预算检查、manifest 读写 | `lib/budget.py`、`lib/manifest.py` | `totals` 由实际数据统计；原子替换；失败不破坏旧文件 |
| 命令行 | `main.py` | `--validate` / `--keys` / `--derive-seeds` / `--emit-golden` / `--check-golden` |

测试：Python 侧 327 项；Godot 侧并入冒烟测试（234 项）。

**本文档在 M3-1 期间修订为 V1.1**，改了三处实质错误：

1. §4.1 资产键数由「24」改为 **29**（原数是表格行数，不是键数）。
2. §7 manifest 示例的 `totals` 由手写改为可推导值，并标明哪些是示意值。
3. §5.2 的一致性机制由「两侧互相比对」改为**对同一份黄金向量各自复现**——
   互相比对只能证明"它们一样"，不能证明"它们对"。

**M3-2 的前置条件**：§4.1 的 `direct` 接缝那 5 个键必须先补齐字符串键接缝
（把 `PropKit.make_prop()` 扩成完整的 16 键注册表），
否则 M3-2 的退出条件「运行时加载的是管线产出的 GLB」在道具类资产上无法成立。

### 10.2 M3-2 实现现状（单资产端到端）

M3-2 已完成，范围是 `pine_0` 一个资产走完全程。

**新增的东西**

| 位置 | 职责 |
|---|---|
| `tools/forest_generator/lib/params.py` | 从派生种子生成形态参数；LOD 精简规则也在这里（确定性契约在 Python 侧） |
| `tools/forest_generator/lib/build.py` | 构建编排：参数 → Blender → GLB → manifest + seed_report |
| `tools/forest_generator/blender/vegetation.py` | 按参数建松树网格（**纯函数**） |
| `tools/forest_generator/blender/exporter.py` | 导出 GLB（顶点色即反照率，不带材质） |
| `tools/forest_generator/blender/build_asset.py` | Blender 侧命令行入口 |
| `game/scripts/world/asset_library.gd` | 运行时读 manifest、按字符串键加载 GLB 网格 |

**运行时怎么用管线产物**

`ChunkedWorld.mesh_for(key)` 改成两级：

```text
AssetLibrary.mesh_for(key)   ← 管线产的 GLB（manifest 里登记的）
  ↓ 取不到时
_procedural_mesh_for(key)    ← PropKit 的程序化网格（回退）
```

管线没跑过时全部走回退，现有玩法不受影响。

**接缝补齐**：`PropKit.make_prop()` 扩成完整的 16 键注册表，
营地装配处的硬编码调用（`PropKit.make_cabin()` 等）全部改成
`PropKit.make_prop(&"cabin")` 形式。§4.1 的 `direct` 接缝因此消失，只剩两种。

**实测结果**

| 检查 | 结果 |
|---|---|
| `--build --build-keys pine_0` | 1 个资产 / 3 个文件（LOD0-2）/ 11920 字节 / LOD0 62 三角面 |
| 同 seed 重跑 | 3 个 LOD 的 sha256 **逐字节不变** |
| GLB 结构 | 有 `COLOR_0`、无 material、POSITION 的 Y 跨度 = `height_m`（11.28 m）且 min.y = 0 |
| LOD 递减 | LOD0 62 → LOD1 39 → LOD2 22 三角面 |
| 运行时 | `mesh_for("pine_0")` 取到的是管线产的 GLB，**不是** PropKit 的程序化网格 |
| 目视 | 与 PropKit 松树同一套低多边形锥形语汇，色系一致，树根处露出树干 |

**M3-3 的下一步**：把 §4.1 的其余 28 个键也做出来。
`lib/params.py` 里的 `_VARIANT_TEMPLATES` 目前只有 `pine` 一个模板，
其余变体（桦树、枯立木、岩石、灌木、草、道具）要按同样方式补模板与建模函数。

### 10.3 M3-3 实现现状（29 个键）

M3-3 的**植被部分已完成**：§4.1 的 13 个植被键全部由管线产出，
装进 `game/assets/generated/pine_valley/`，运行时 `mesh_for()` 取到的就是管线产的 GLB。

| 交付 | 位置 | 实测 |
|---|---|---|
| 8 个形态模板 | `lib/params.py` 的 `_VARIANT_TEMPLATES` | pine / birch / snag / log / stump / rock / shrub / grass |
| 8 个建模函数 | `blender/vegetation.py` | 与模板一一对应，由 `blender/build_asset.py` 按 kind 分发 |
| 13 个植被键 | `game/assets/generated/pine_valley/` | 13 资产 / 34 文件 / 158 KB / LOD0 三角面 824 |
| 原点贴地校验 | `game/tests/test_smoke.gd` 的 `_test_generated_vegetation()` | 逐键校验「接入 + 贴地」 |
| 原点贴地单测 | `tools/forest_generator/tests/test_build.py` | birch_0 / rock / grass 三种形态各建一次 |
**M3-3 查出一处系统性缺陷并已修复**：8 个 builder 里只有 `build_pine` 与 `build_log`
遵守了「Blender 是 Z-up、竖直轴是坐标第三个分量」这条约定，其余六个把竖直偏移
写进了**水平**分量——白桦的树冠、枯立木的枯枝、树桩的根部、灌木与草丛全都躺倒了，
包围盒下界跑到地面以下（白桦 -1.45 m）。这些资产此前从未发布到运行时，所以问题一直没暴露。

修复时顺带校正了两处比例：

- 白桦的几何高度只有声明 `height_m` 的一半（5.8 m vs 10.0 m），
  现在主冠顶落在 `height_m` 上、树干伸进树冠里，**几何高度 = 声明高度 = 碰撞胶囊高度**；
- 白桦的树皮斑纹原本被放到水平方向 1.14 m 开外（悬在空中的黑条），现已贴在树干侧面。

#### M3-3 道具部分：16 个道具键

M3-3 的**道具部分也已完成**：§4.1 的 16 个道具键全部由管线产出，
运行时 `PropKit.make_prop()` 取到的就是管线产的 GLB。

| 交付 | 位置 | 说明 |
|---|---|---|
| 零件表 | `lib/prop_specs/`（`buildings` / `campsite` / `utility`） | `PropKit` 构造函数的**逐零件转录**，声明式 |
| 图元复刻 | `blender/godot_primitives.py` | 复刻 Godot 五种图元的顶点布局（box / cylinder / cone / sphere / prism） |
| 建模器 | `blender/props.py` | 按零件表摆件；变换顺序与 Godot 逐位一致 |
| LOD 削减 | `lib/params.py` 的 `_derive_prop_params()` | 零件按 `lod_max` 丢弃、棱数随 LOD 收缩 |
| 保真度闸门 | `tools/forest_generator/tests/test_prop_parity.py` | 管线 GLB 与 `PropKit` 网格**逐顶点**比对 |
| 基准数据 | `game/tests/fixtures/prop_reference.json` | Godot 侧导出的真实顶点 |
| 发布产物 | `game/assets/generated/pine_valley/` | 连植被共 **29 资产 / 81 文件 / 542 KB / LOD0 三角面 3620** |

**道具不是重新设计出来的，是复刻出来的。** 营地的木屋是手工调过的，
管线一旦接管就走形，等于把用户调好的画面改坏——而且这种改坏**不会让程序崩**，
也不会让任何单测变红，只有把两版网格放在一起比才看得出来。所以保真度是硬闸门：
16 个道具的顶点位置集合必须与 `PropKit` 完全一致。

复刻过程中量出两件 Godot 的事，都是**猜不出来的**：

| 事实 | 判据 | 结论 |
|---|---|---|
| `Basis.from_euler()` 的组合顺序 | `Ry·Rx·Rz` vs `Rz·Ry·Rx` | **Ry·Rx·Rz**（误差 3.8e-08 vs 9.2e-01）→ Blender 用 `Euler(..., 'ZXY')` |
| `Basis.scaled()` 的缩放语义 | `R·S`（局部轴）vs `S·R`（全局轴） | **S·R**（误差 1.8e-07 vs 5.9e-01）→ **先旋转再缩放** |

第二条尤其反直觉：`Basis.scaled()` 是**全局轴缩放**，
写成本地轴的 `T·R·S` 会让「Y 方向压扁」的营火柴堆压到零件自己的轴上，
柴堆在地面上就歪了。这条靠读文档是读不出来的，
基准矩阵由 `game/tests/capture_euler_basis.gd` 在 Godot 真机上导出。

> **M3-3 已全部完成**：29 个键都由管线产出。

### 10.4 M3-4 实现现状（导入检查器）

M3-4 的**导入检查器部分已完成**：§8 的 14 项检查全部实现，真实产物零 P0 / 零 P1。

| 交付 | 位置 | 实测 |
|---|---|---|
| 检查逻辑 | `game/scripts/world/asset_validator.gd` | 14 项检查，P0 / P1 / P2 三级；三角面按**真实几何**判定 |
| 命令行入口 | `game/tests/asset_check.gd` | 退出码 0 / 1 / 2 / 3；60 秒看门狗防挂死 |
| 键表契约 | `game/tests/fixtures/asset_table.json` | Python 生成、GDScript 只读；`test_asset_table.py` 断言不漂移 |
| 版本契约 | `game/tests/fixtures/generator_version.json` | Python 与 Godot 共读同一份 |
| 负例夹具 | `game/tests/fixtures/asset_check_bad/` | 触发**全部 14 项**检查 |
| 坏 GLB 生成器 | `tools/forest_generator/lib/fixture_glb.py` | 手写最小 glTF 二进制，不依赖 Blender；逐字节可重建 |

**M3-4 查出的两类问题，都出在检查器自己身上**

1. **检查器会挂死**：`extends SceneTree` 的脚本里，只要 `_initialize()` 中途有一处脚本报错，
   GDScript 会当场中断整个函数，后面的 `quit()` 永远轮不到执行——SceneTree 照常进入主循环，
   进程一直转下去，CI 上表现为「卡住了」而不是「失败了」。
   现在 CLI 挂了 60 秒看门狗定时器兜底，无论怎么出错都退出并给非零退出码。
2. **检查器也会骗人**：光断言「真产物过关」毫无意义——一个什么都不查的检查器同样能过关。
   所以负例夹具必须触发**全部 14 项**，冒烟测试逐项核对被触发的检查编号。
   为此造了四份**真的做坏的 GLB**：manifest 说自己有多少三角面不算数，
   磁盘上那个网格长什么样才算数。

**顺带修掉的**：键表曾在 GDScript 侧抄了一份，那份副本已经漏过 `grass_tuft`。
现在键表由 Python 生成成契约文件、GDScript 只读不抄，漂移由测试拦下。

#### M3-4 的局部重生成部分

§9 的 `update_asset` 已实现（`lib/update.py` + `main.py --update-asset`），细节见 §9.1。
隔离性由 `tools/forest_generator/tests/test_update_asset.py` 盯着。

它顺带查出一个真 bug：**SceneSpec 声明的 `height_m` 从来没进过派生**
（`build.py` 调 `derive_params()` 时少传了 SceneSpec 条目）。
声明与模板默认值恰好相同，所以这个缺陷一直没暴露——
直到有人改 `height_m` 重生成，发现产出的 GLB 一个字节都没变。

#### M3-4 的预览图部分

`game/tests/capture_previews.tscn` 给**每个资产键拍一张**（29 张）：

```powershell
godot --path game res://tests/capture_previews.tscn
# 输出：build/screenshots/previews/<key>.png
```

导入检查器能验结构（COLOR_0、Y-up、贴地、三角面数、预算），
但「这个木屋像不像木屋」「柴堆看着别扭吗」只能靠眼睛——
而眼睛看的是**渲染结果**：顶点位置全对、法线翻了一面，数字一样，画面全反。

**取景是确定的**：相机按包围盒自动定距离，方向固定（右前上方 3/4 视角），
所以同一个资产每次拍出来都一样——既能给人看，也能当视觉基线比。

**材质跟运行时一致**：顶点色当反照率（`PropKit.painted_material()`），
自发光资产（`emissive` 标签）用 `PropKit.glow_material()`。
否则预览里的窗玻璃是灰的、运行时却是暖黄的，看不出问题。

#### M3-4 的 CI 部分

`.github/workflows/ci.yml` 三道闸门：

| job | 内容 | 为什么是它 |
|---|---|---|
| `python` | 纯逻辑单测 + 契约自检 | 几秒出结果；不需要 Blender / Godot，依赖越少闸门越可靠 |
| `verify` | 全量构建 29 键 → 导入检查（真实产物零 P0/P1、坏夹具必须失败）→ 冒烟测试 | **「产物对不对」的真话**：前面的单测验的是零件，不是成品 |
| `visual` | 画质截图 + 29 张预览图，产物作为 artifact 上传 | 抓数字验不出来的东西：法线翻了、颜色错了、比例歪了 |

Godot 与 Blender 都**锁版本并校验 sha256**（版本号与校验值写在工作流的 `env` 里）——
构建产物依赖生成器版本，生成器版本一变产物就可能变（`content-pipeline.md` §9）。

**视觉回归不在 CI 里当闸门**：基线 `tools/baselines/quality/` 是在 Windows + NVIDIA 上拍的，
CI 是 Linux + 软件光栅化，同一个场景出来的像素不一样是必然的——
拿它当闸门只会天天误报。所以 CI 只**出图并上传**，像素比对仍留在本机
（同一块卡拍出来的基线才有可比性）。

> **M3-4 全部完成。**

---

## 11. 风险

| 风险 | 应对 |
|---|---|
| D1 被否决导致管线重做 | M3-1 开工前先签字；本文档把替代方案的成本写明 |
| 管线产出的资产与运行时参数不匹配 | 资产键表 §4.1 直接由 `mesh_for()` 反推；导入检查项 2 强制校验 |
| 顶点色在 Blender 与 Godot 之间色彩空间不一致 | Blender 端 sRGB 顶点色 → 导出后顶点色按线性处理；导入检查项 7 抽查非全白 |
| 导入检查器形同虚设 | 失败夹具随管线进版本库，且**必须触发全部 14 项检查**（已实现，§10.4） |
| 资产数量膨胀导致材质数超预算 | `budget.max_materials` 硬约束；共享顶点色材质，不新增材质槽 |
| 管线产出没人用 | M3-2 的退出条件就是"运行时真的加载了 GLB"，不接受"产出了但没接上" |

---

## 12. 与既有文档的关系

| 文档 | 关系 |
|---|---|
| `technical-design.md` §6 | **职责部分被本文 §2 取代**（原文描述 Blender 生成地形分块 GLB 并由 Godot 导入） |
| `content-pipeline.md` §3 | 流程保留（AI → SceneSpec → 校验 → 人工确认 → Blender → 检查 → 导出 → 导入），但"生成地形与撒点"改为"生成资产" |
| `content-pipeline.md` §4 | 命名与 PBR 规范继续有效；§4.4 的 LOD/碰撞要求由本文 §4.4 补充为可校验的硬约束 |
| `content-pipeline.md` §5 | Chunk 输出目录结构由本文 §6 取代（管线不再按世界分块输出） |
| `content-pipeline.md` §7 | `update_layer` 扩展为 `update_asset`，见本文 §9 |
| `development-plan.md` M3 | 交付项"分块 GLB"改为"资产 GLB"；退出条件第 1 条（确定性）细化见本文 §5 |
