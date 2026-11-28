# 森林生成管线工具链（M3-1）

对应规格文档 [`docs/forest-pipeline-spec.md`](../../docs/forest-pipeline-spec.md)。
**本文中的 `§N` 一律指该文档的第 N 节。**

本目录是 M3 管线的 Python 侧。**M3-1 只做纯逻辑骨架**：SceneSpec 校验、种子派生、
预算检查、manifest 读写。**M3-1 不碰 Blender**（`blender/` 目录属于 M3-2/M3-3）。

职责边界见规格 §2：**管线生产"资产"，运行时生产"世界"**。地形高度、撒点、植被密度
仍然由运行时的 `TerrainField` / `WorldChunk` 决定，管线不烘焙任何场景数据。

## 目录

```text
tools/forest_generator/
├── main.py                      命令行入口
├── lib/
│   ├── seed.py                  §5.2 种子派生（FNV-1a 32 位）
│   ├── asset_keys.py            §4.1 资产键表（唯一真相源）
│   ├── asset_table.py           把键表导出成跨语言契约（Godot 侧读它）
│   ├── fixture_glb.py           手写最小 glTF：造「故意做坏」的 GLB 夹具
│   ├── jsonschema_mini.py       JSON Schema 子集校验器（零依赖）
│   ├── spec.py                  §3.2 / §3.3 SceneSpec 两层校验
│   ├── params.py                §5.3 形态参数派生与 LOD 规则
│   ├── budget.py                §3.3 预算检查
│   ├── manifest.py              §7 manifest 读写与统计
│   └── build.py                 构建编排：参数 → Blender → GLB → manifest
├── blender/
│   ├── vegetation.py            按参数建网格（纯函数）
│   ├── exporter.py              GLB 导出
│   └── build_asset.py           Blender 侧命令行入口
├── schemas/
│   └── scene_spec.schema.json   §3 的 JSON Schema（draft 2020-12）
├── presets/
│   └── pine_valley.json         §3.2 的合法实例
├── tests/                       pytest 用例
└── output/                      构建暂存（不入库）
```

## 命令

```powershell
python tools/forest_generator/main.py --validate tools/forest_generator/presets/pine_valley.json
python tools/forest_generator/main.py --keys
python tools/forest_generator/main.py --derive-seeds 41721
python tools/forest_generator/main.py --emit-golden
python tools/forest_generator/main.py --check-golden
python tools/forest_generator/main.py --emit-asset-table
python tools/forest_generator/main.py --check-asset-table

# 构建资产（M3-2）：参数 → Blender → GLB → manifest
python tools/forest_generator/main.py --build --build-keys pine_0

# 局部重生成（M3-4 / §9）：只重建一个键，其余资产一个字节都不动
python tools/forest_generator/main.py --update-asset op.json
```

- `--validate`：合法时退出 0 并打印 `OK`；非法时**非零退出**并逐条打印 error / warning。
- `--keys`：打印 §4.1 的 29 个键及其运行时接缝。
- `--derive-seeds`：打印所有键的派生种子（§5.2）。
- `--emit-golden` / `--check-golden`：黄金向量的写出与比对（自检用）。
- `--emit-asset-table` / `--check-asset-table`：键表契约的写出与比对（自检用）。
- `--build`：真的调 Blender 建网格、导 GLB、产出 manifest。
  `--build-keys` 指定要建哪些键（逗号分隔，默认全部 `pine_*`），
  `--out` 指定产物目录（默认 `game/assets/generated/<region_id>/`）。
- `--update-asset`：按**资产粒度**局部重生成（§9），读一个 `update_asset` 操作文件。
  `--spec` 指定 SceneSpec（默认 `pine_valley.json`），`--out` 指定产物目录。

所有输出走 UTF-8。

## 依赖

运行期**只依赖 Python 3.12 标准库**，`lib/` 下没有任何第三方 import。
开发期依赖（pytest、jsonschema）列在 [`requirements.txt`](./requirements.txt)：

```powershell
python -m pip install -r tools/forest_generator/requirements.txt
python -m pytest tools/forest_generator/tests -q
```

`jsonschema` 只出现在测试里：用于把 `lib/jsonschema_mini.py` 与标准库交叉验证
（同一批用例，两个实现"有/无 error"的结论必须一致）。没装 `jsonschema` 时
该交叉验证自动跳过，其余用例照常运行。

## 种子契约（§5.2）

```text
seed = base_seed AND 0xFFFFFFFF
for each byte b in utf8(key):
    seed = (seed XOR b) * 16777619 AND 0xFFFFFFFF
seed = (seed MOD 2147483647) + 1
```

- Python 参考实现：[`lib/seed.py`](./lib/seed.py)
- GDScript 参考实现：`game/scripts/core/seed_util.gd`
- 黄金向量：`game/tests/fixtures/seed_golden.json`（29 个键 × 6 个 base_seed = 174 组，
  外加 6 组边界用例：空串、非 ASCII、超长键、结尾换行）

两侧**不是互相比对**，而是对同一份黄金向量各自复现——黄金向量由第三份独立实现算出，
三方一致才能排除两侧犯了同一个错。

## 资产键与运行时接缝（§4.1）

§4.1 的表格有 24 **行**，展开后是 **29 个键**（13 个植被 + 16 个道具）。
`lib/asset_keys.py` 是这张表的唯一真相源，运行时**有两处不同的取网格方式**：

| 接缝 | 调用点 | 键数 | 说明 |
|---|---|---|---|
| `mesh_for` | `ChunkedWorld.mesh_for(key)` | 13 | 植被键 |
| `make_prop` | `PropKit.make_prop(key)` | 16 | 道具键 |

M3-1 时道具键里有 5 个是第三种接缝 `direct`（营地装配处硬编码调用
`PropKit.make_cabin()`，运行时没有字符串键可查，管线产的 GLB 接不上）。
**M3-2 已补齐**：`PropKit.make_prop()` 扩成完整的 16 键注册表，
营地装配处的调用点也全部改成 `PropKit.make_prop(&"cabin")` 形式。

`tests/test_asset_keys.py` 会反向解析 `world_chunk.gd` / `prop_kit.gd` /
`chunked_world.gd` / `camp_builder.gd` 核对变体数量与接缝分支——
改了运行时却忘了同步管线，测试会直接失败。

## 两层校验

**第一层（schema 层）**：`lib/jsonschema_mini.py` 校验 `schemas/scene_spec.schema.json`。
它自己实现了用到的 JSON Schema 子集（`type` / `const` / `enum` / `required` /
`properties` / `additionalProperties` / `items` / `prefixItems` / `minItems` / `maxItems` /
`uniqueItems` / `minimum` / `maximum` / `exclusiveMinimum` / `exclusiveMaximum` /
`minLength` / `maxLength` / `pattern` / `$ref`（仅 `#/$defs/<name>`）/ `$defs` /
`allOf` / `anyOf` / `oneOf` / `not`），路径是 JSON Pointer 风格。

**第二层（语义层）**：`lib/spec.py` 校验 schema 表达不了的跨字段规则：

1. `assets.*[].key` 必须 ∈ 29 个已知键；
2. 完整性：植被 + 道具的键并集**恰好等于** 29 个键（少一个、多一个、重复都报错）；
3. `height_m[0] < height_m[1]`，且两者都 > 0；
4. `lods` 升序、连续、从 0 开始；
5. `tags` 元素 ∈ `sway` / `authored` / `emissive`；
6. `region.size_m` 两项均 > 0；
7. `budget` 各字段范围合法。

issue 结构是 `{"level": "error"|"warning", "path": ..., "message": ...}`。
schema 层的 `path` 是 JSON Pointer（`/assets/vegetation/0/height_m/1`），
语义层的 `path` 是点号风格（`assets.vegetation[3].height_m`）。

## 构建（M3-2）

```powershell
python tools/forest_generator/main.py --build --build-keys pine_0
```

流程是**两段**的，中间用暂存目录隔开：

1. **形态参数**（`lib/params.py`）——从派生种子算出树高、冠幅、树干粗细、层数、
   每层的半径微扰、颜色乘系数。**Blender 的随机数不参与形态生成**（§5.3）：
   种子在这里定死，Blender 只负责把确定下来的参数变成网格。
   随机数发生器是自己实现的 xorshift32，不用标准库 `random`——
   后者的实现细节可能随版本变化，而这里是跨版本的长期契约。
2. **Blender**（`blender/build_asset.py`）——读 build spec JSON，建网格、导 GLB，
   打印一行 `BUILD_JSON:` 开头的统计。Blender 5.3 的 glTF 导出器参数名和旧教程不同，
   用的是 `export_vertex_color="ACTIVE"`，没有 `export_colors`。

产物先落在 `output/<region_id>/staging/`，全部成功后才装进
`game/assets/generated/<region_id>/`，并且 **manifest 最后写**——
中途被打断时 manifest 里的 sha256 仍指向旧文件，导入检查器能查出不一致，
而不是静默损坏。

Blender 的位置：环境变量 `BLENDER_EXE` 优先，否则找默认安装路径。

### 运行时怎么接

`ChunkedWorld.mesh_for(key)` 改成两级：先查 `AssetLibrary`（读 manifest → 加载 GLB），
取不到才回退 `PropKit` 的程序化网格。管线没跑过时全部走回退，现有玩法不受影响。

```powershell
# 目视对比：管线产的 pine_0 与 PropKit 程序化的 pine_1 并排
& $env:GODOT_EXE --path game res://tests/capture_asset.tscn
# 输出：build/screenshots/asset_compare.png
```

## 道具建模（M3-3 道具部分）

§4.1 的 16 个道具键也已由管线产出。道具**不是重新设计出来的，是复刻出来的**——
营地的木屋是手工调过的，管线一旦接管就走形，等于把用户调好的画面改坏。

所以道具的来源是 `lib/prop_specs/` 的**零件表**：`PropKit` 构造函数的逐零件转录
（形状 / 尺寸 / 半径 / 棱数 / 位置 / 旋转 / 缩放 / 颜色乘系数）。
`blender/props.py` 只负责把零件表里的图元摆到该在的位置，不做任何设计决策。

| 文件 | 职责 |
|---|---|
| `lib/prop_specs/__init__.py` | 零件表 schema、注册表、Godot Y-up 与颜色乘系数约定 |
| `lib/prop_specs/buildings.py` | cabin / cabin_windows / supply_shed / tent / lantern_post / lantern_glass |
| `lib/prop_specs/campsite.py` | target / woodpile / campfire_stones / campfire_logs / signpost / grass_tuft |
| `lib/prop_specs/utility.py` | generator / barrel / crate / radio |
| `blender/godot_primitives.py` | 复刻 Godot 五种图元的顶点布局 + Y-up→Z-up 换算 |
| `blender/props.py` | 通用道具建模器 |

**变换顺序必须与 Godot 一致，而且顺序是量出来的，不是猜的。**
`PropKit._xform()` 是 `Transform3D(Basis.from_euler(rot).scaled(scale), pos)`：

| 事实 | 判据 | 结论 |
|---|---|---|
| `Basis.from_euler()` 的组合顺序 | `Ry·Rx·Rz` vs `Rz·Ry·Rx` | **Ry·Rx·Rz** → Blender 用 `Euler(..., 'ZXY')` |
| `Basis.scaled()` 的缩放语义 | `R·S`（局部轴）vs `S·R`（全局轴） | **S·R** → **先旋转再缩放** |

基准矩阵由 `game/tests/capture_euler_basis.gd` 在 Godot 真机上导出，
落到 `game/tests/fixtures/euler_reference.json`。
第二条尤其反直觉：`Basis.scaled()` 是**全局轴缩放**，
写成本地轴的 `T·R·S` 会让「Y 方向压扁」的营火柴堆歪掉。

**保真度是硬闸门**：`tests/test_prop_parity.py` 把管线产出的 GLB 与
`PropKit` 的网格**逐顶点**比对（基准是 `game/tests/fixtures/prop_reference.json`，
由 `game/tests/capture_prop_meshes.gd` 在 Godot 侧导出）。
比对用**容差邻域匹配**而不是按小数位分桶——
分桶会把落在舍入边界两侧的同一个顶点判成「少一个多一个」。

```powershell
# 只重建几个道具并快速比对（改一处验一处用）
python tools/forest_generator/main.py --build --build-keys campfire_logs,grass_tuft --out build/props_probe
python tools/forest_generator/tests/probe_prop_parity.py campfire_logs grass_tuft
```

## 局部重生成（§9）

```json
{
  "operation": "update_asset",
  "region_id": "pine_valley",
  "key": "pine_0",
  "changes": { "height_m": [16.0, 20.0], "tags": ["sway"] }
}
```

```powershell
python tools/forest_generator/main.py --update-asset op.json
```

**只重建这一个键**，其他资产的文件与 sha256 必须保持不变。

**为什么不能直接用 `--build --build-keys pine_0`**：
`build_assets()` 产出的 manifest 只含它构建的那几个键。
局部重生成时改一棵树的高度，manifest 里其余 28 个键的条目全被抹掉了——
运行时那些资产直接「不存在」，而且**不会报任何错**。
所以局部重生成走另一条路：构建完一个键之后**合并**进已有的 manifest。
为此 `build_assets()` 多了一个 `install=False`：只构建、不安装。

| 环节 | 做法 |
|---|---|
| 操作校验 | `parse_operation()`：操作类型、键在 §4.1 表内、`changes` 字段在白名单内；不合法就**一个文件都不动** |
| 改动落点 | 改动应用到 SceneSpec 的**副本**上，副本先过一遍两层校验，不合法就整个拒绝 |
| 构建 | 只构建该键，`install=False` |
| 合并 | manifest 里该键的条目换掉，其余条目原样保留；`totals` 按合并后的全集重算 |
| 预算 | 按**合并后的全集**判——只看被重建的那一个键是不够的 |
| 种子 | `seed_report.json` 里该键的条目重算，其余不动 |
| 落盘顺序 | 文件 → SceneSpec → seed_report → **manifest 最后写** |

manifest 最后写跟全量构建一个理由（§6）：中途被打断时 manifest 里的 sha256
仍指向旧文件，导入检查器能查出不一致，而不是静默损坏。

**SceneSpec 会被一起改**。不改的话下次全量构建会把这次改动冲掉。

隔离性由 `tests/test_update_asset.py` 盯着：对着磁盘上的真实文件与 manifest 条目逐一核对，
而不是只看「跑完了」。

## CI

`.github/workflows/ci.yml` 三道闸门：

| job | 内容 | 为什么是它 |
|---|---|---|
| `python` | 纯逻辑单测 + 契约自检 | 几秒出结果；不需要 Blender / Godot，依赖越少闸门越可靠 |
| `verify` | 全量构建 29 键 → 导入检查（真实产物零 P0/P1、坏夹具必须失败）→ 冒烟测试 | **「产物对不对」的真话**：前面的单测验的是零件，不是成品 |
| `visual` | 画质截图 + 每个资产一张预览图，产物作为 artifact 上传 | 抓数字验不出来的东西：法线翻了、颜色错了、比例歪了 |

Godot 与 Blender 都**锁版本并校验 sha256**（版本号与校验值写在工作流的 `env` 里）——
构建产物依赖生成器版本，生成器版本一变产物就可能变。

**视觉回归不在 CI 里当闸门**：基线 `tools/baselines/quality/` 是在 Windows + NVIDIA 上拍的，
CI 是 Linux + 软件光栅化，同一个场景出来的像素不一样是必然的——
拿它当闸门只会天天误报。所以 CI 只**出图并上传**，像素比对仍留在本机。

## 跨语言契约

Python 与 Godot 两侧要共用同一份数据的地方，**一律走契约文件，不各抄一份**。
契约文件都放在 `game/tests/fixtures/`（那边本来就是放跨语言夹具的地方）：

| 契约 | 真相源 | 生成方式 | 读取方 |
|---|---|---|---|
| `seed_golden.json` | `lib/seed.py` | `--emit-golden` | `game/scripts/core/seed_util.gd` |
| `asset_table.json` | `lib/asset_keys.py` | `--emit-asset-table` | `game/scripts/world/asset_validator.gd` |
| `generator_version.json` | 手工维护 | 手工 | `asset_validator.gd` + `lib/build.py` |

**为什么不让 GDScript 自己抄一份键表**：抄过一次就漏过 `grass_tuft`，
而且「变体字母」的推导规则（`pine_3` → `d`，无序号后缀 → `a`）抄一次就要抄两遍。
现在 GDScript 侧只读不抄，漂移由 `tests/test_asset_table.py` 断言拦下——
改了 `asset_keys.py` 忘了 `--emit-asset-table`，测试就红。

`asset_table.json` 的 schema 1.1 起，每个键多一个 `ground_sink_m`
（允许的埋入深度，米，默认 0）。它是**设计声明**：原点在地面，
但少数资产的造型就是下半截埋进土里（营火石圈），
检查项 8 按它放宽。没有声明的键一律按 0.05 m 的通用容差判。
目前只有 `campfire_stones` 需要（实测 min.y = -0.065）。

## 负例夹具（§8）

导入检查器必须有一份**故意做坏的**资产，否则「检查器永远通过」和「检查器有效」分不开。
夹具在 `game/tests/fixtures/asset_check_bad/`：

```text
manifest.json      故意做坏的 manifest
scene_spec.json    故意做坏的 SceneSpec
seed_report.json   故意写错的派生种子
*.glb              四份真的做坏的 GLB
```

坏 GLB 由 `lib/fixture_glb.py` **手写最小 glTF 二进制**生成，不依赖 Blender——
夹具进了版本库就必须能原样重建，Blender 的版本和导出参数都会让字节飘。
`tests/test_fixture_glb.py` 断言夹具与生成器输出逐字节一致。

重新生成：

```powershell
python tools\forest_generator\lib\fixture_glb.py
```

## 提示

`world` 段在 v1 **不参与生成**（§3.4）：它逐项对应 `TerrainField` / `WorldChunk` 的现有常量，
作用是让管线产出的资产与运行时世界的地貌、比例对齐。改动 `world` 段的数值**不会**
改变运行时地形——那要等 v2 由 `TerrainField` 从 `scene_spec.json` 加载参数。
`--validate` 每次都会打印这条提示。
