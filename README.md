# Forest Adventure

第三人称开放世界深林冒险（瞄准时切第一人称）。Godot 4.x + Blender + 程序化生成，单人开发，Windows PC 首发。

完整设计见 [`docs/README.md`](./docs/README.md)。

## 当前状态

**M0 工程基础已完成，M1 灰盒任务链可玩，M2 战斗垂直切片（弓箭 + 林狼 + 异常守护者）已跑通，世界已扩到 1 km × 1 km 分块流式加载。**

- 设计文档与落地清单（见 [`docs/`](./docs/README.md)）
- Godot 4 工程：输入映射、玩家控制器（第三人称 + 瞄准第一人称）、统一交互接口、背包、任务系统、版本化存档
- **1 km × 1 km 分块世界**：全局高度场保证跨块无缝，16 × 16 个 64 m 区块按玩家位置流式加载 / 卸载，植被按块确定性生成
- 灰盒营地场景 + 三阶段任务链（拾取保险丝 → 修复无线电 → 返回营火）
- 程序化营地：噪声地形、溪谷、松林、灌木、地被草丛，人工地标（木屋 / 物资棚 / 发电机 / 靶场 / 帐篷 / 灯柱 / 柴堆 / 路牌 / 营火）
- 战斗闭环：弓箭（瞄准 / 蓄力 / 发射 / 命中 / 弱点）与林狼（成群示警 / 听觉优先 / 包围 / 畏火光）完整可玩
- **异常守护者**：守在溪谷上游涌泉的单体敌人。慢、不会逃、不怕火、攻击前摇 1.15 秒；
  背上的结晶要**命中 3 次观察到了**才算弱点，而且必须绕到背后才打得到
- **箭矢无限供应**：不再有弹药计数，体力是唯一的消耗型资源。
  但射出去的箭**留在森林里**——插在树干上、插在地上，还带着几帧余震。
  场上最多留 40 支，超出的最早那支消失
- **隐藏地点**：松木林深处的猎人营地遗址（世界坐标 142, -168），进去即发现，发猎人笔记与护身符
- **两个世界事件**：夜间发光植物带（引导到涌泉方向）、雨后涨水（踩石过河点被淹，东岸捷径断掉）
- **背包可用**：Tab 打开列表，数字键 1–9 直接使用；急救包回血、口粮回体力、备用电池补手电。
  背包只扣物品并发 `item_used` 事件，效果由玩家自己解释——背包不认识 Player
- **导航**：M 打开纸地图（营地 / 溪谷 / 山脊，隐藏地点发现后才上图，**不显示实时位置**），
  按住 C 看方位条（只有刻度和 N/E/S/W，没有目标箭头——按设计让玩家自己对地形）
- **死亡闭环**：倒下后弹死亡界面，R 原地重生（回营地满血）/ L 读取存档 / Q 退出；
  以前 `_on_died()` 只关控制，玩家 0 血后只能杀进程
- **暂停与设置**：Esc 打开暂停菜单（继续 / 设置 / 保存进度 / 退出），`SceneTree.paused` 真暂停；
  设置页可改鼠标灵敏度、视野、主音量、反转 Y，写 `user://settings.cfg` 并即时生效
  （视野会同时改相机与弓的基础 FOV，否则下次瞄准/收弓会弹回旧值）
- **守林站**：垂直切片第四个区域，世界坐标 (40, −240)（8 m 半径高差 1.45 m、植被密度 0.17 的天然空地）。
  木屋 + 地基 + 灯柱 + 无线电桌，周围三根勘测桩分别对着山脊 / 溪谷 / 旧路
- **守林站谜题链**：勘测三处地标 → 校准无线电（前置条件不满足会被挡下）→ 拿到「守林员的录音」。
  三根桩用 `object.inspected` 推进任务，录音用 `item.collected` 收尾；站点走近才上图、才启动任务
- **线索可读**：守林站的日志（交互物）与「守林员的录音」（物品）都能打开阅读界面；
  交互物与背包都只发 `document_opened`，HUD 负责显示。录音读了不消耗，日志可反复翻阅
  （阅读界面只让 Esc 关——交互键是打开它的同一个键，用它关会开了立刻关）
- **第三人称视角（默认）**：相机挂在角色后上方的弹簧臂上，玩家看得见自己的角色；
  V 键切换第一 / 第三人称，右键瞄准自动切到第一人称（弓的视图模型与手部只在那时显示）。
  准星只在第一人称出现——第三人称下它正好压在角色后脑勺上
- **第三人称角色**：拆件网格（躯干 / 头 / 手臂 / 腿 + 斗篷 / 箭袋 / 兜帽 / 护腕 / 靴口），
  按速度摆四肢、迈步抬脚、转身拧腰、蹲下压缩、离地收腿；蓄力时举弓；脚下有接触阴影。
  剪影配件让面数从 288 涨到约 540——低多边形风格里，「像不像个人」先看轮廓，不是面数
- **构图**：相机 3.0 m、右肩后偏 0.45 m；1.8 m 角色在 75° FOV 下占屏约 38%
  （原来 3.8 m 正后方时约 31%）
- **角色是 Blender 程序化生成的骨骼模型**：`tools/gen_character.py` 调 Blender 后台构建
  `ranger.glb`（288 顶点 / 18 骨骼 / 3 材质面 / 5 段动作 idle·walk·run·crouch·aim），
  运行时按速度、蹲伏、举弓切动画并带 0.2 s 混合；同参数重跑 sha256 一致。
  没有 GLB 时自动退回程序化拆件角色（`ThirdPersonBody._build_procedural`）
- **角色材质分层**：布料 / 皮革 / 皮肤三套材质（roughness 0.95 / 0.55 / 0.72，specular 各不相同），
  网格按材质分 surface、顶点色只负责 albedo，并按高度烘焙了一层假 AO（脚踝 0.72 → 胸口 1.0）。
  只有一张材质时，袖子到手套会是同一块塑料的高光
- **程序化细节贴图**：`tools/gen_character_textures.py` 生成 512² 的织纹 / 皮革颗粒+裂纹 / 皮肤贴图，
  角色材质用 **triplanar** 采样（盒体没有可用 UV，展 UV 不如按世界坐标投影），
  贴图只做 detail、颜色仍由顶点色决定
- **轮廓光**：角色专用视觉层 + 一盏只照该层的冷色补光；第三人称下角色边缘不会糊进背景
- **台阶与镜头**：`_try_step_up()` 让 0.3 m 以下的台阶直接迈上去（`test_move` 三段判定，陡壁不会「爬」）；
  近景与稀疏带（半径 5 圈）的树都有 `camera_blocker` 碰撞层，弹簧臂不会钻进树干；
  着色器按「相机 → 角色」胶囊做**真遮挡淡出**，挡在角色前面的树才变透明
- 交互射线从**当前在渲染的相机**发出：第三人称下准星不再等于眼睛朝向，否则屏幕对着门、
  提示却在说另一件东西
- 第一人称有**完整的身体**：双手 + 两条小臂（挂在弓的视图模型上）+ 躯干与双腿（玩家本体网格），
  低头看得到自己的胸口和腿；这套只在第一人称显示，第三人称用上面那套拆件角色
- 无头冒烟测试全绿（检查项数以运行输出为准，不在文档里写死）

> **M2 代码已收尾，M3 管线的 M3-1（规格与骨架）与 M3-2（单资产端到端）都已完成。**
> - [`docs/vertical-slice-completion.md`](./docs/vertical-slice-completion.md)
>   —— 异常守护者、两个世界事件、一个隐藏地点的可实现规格与实现记录。
> - [`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md)
>   —— M3 管线规格。**含一个已签字的架构决策 D1：Blender 生产资产、运行时生产世界**，
>   避免与已跑通的分块世界系统产生两套高度真相。
> - [`tools/forest_generator/README.md`](./tools/forest_generator/README.md)
>   —— 管线工具链：SceneSpec 校验、种子派生、预算检查、manifest 读写、Blender 构建。
>
> **M3-1 查出一处规格错误并已修正**：[`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md) §4.1 的资产键表有 24 **行**，
> 但 `pine_0…pine_4` / `birch_0…birch_1` 是区间，展开后是 **29 个键**。
> 原文把表格行数当成了键数，写进了 manifest 示例与 M3-3 退出条件。已按运行时代码逐键核对修正。
>
> **M3-2**：`pine_0` 一个松树资产走完 SceneSpec → Blender → GLB → manifest →
> 运行时 `mesh_for("pine_0")` 取到的已经是**管线产的 GLB**，
> 不再是 `PropKit` 的程序化网格。同 seed 重跑，3 档 LOD 的 sha256 逐字节不变。

### 分块世界

| 模块 | 职责 |
|---|---|
| `scripts/world/terrain_field.gd` | **全局高度真相**：`height_at(x, z)` 叠加基础起伏、大尺度地貌、北侧主山脊、溪谷下切与营地平整；顶点色按高度/坡度/区域着色 |
| `scripts/world/chunked_world.gd` | 流式加载：以玩家所在区块为锚点，按同心环排队生成 / 卸载区块；持有材质与树木网格缓存；把世界种子和改动区块接入存档 |
| `scripts/world/world_chunk.gd` | 单个区块：41 × 41 地形网格（1.6 m 一格）、凹多边形碰撞、按全局格点撒植被（松树 5 变体 / 桦树 2 变体 / 枯木 / 岩石 / 灌木 / 地被） |
| `scripts/world/camp_site.gd` | 营地装配：人工地标 → 贴地 → 水面动画；营地不参与分块，常驻世界 |
| `scripts/world/camp_builder.gd` | 人工地标：木屋、物资棚、发电机、训练靶场、倒木、路牌、帐篷、灯柱、柴堆、木桶、溪流水面 |
| `scripts/world/prop_kit.gd` | 程序化网格与材质库（顶点色即反照率），正式美术资产到位后只替换这里 |

加载半径：

| 距离 | 内容 |
|---:|---|
| 0～2 圈（≤128 m） | 地形 + 碰撞 + 完整植被（含地被） |
| 3～5 圈（≤320 m） | 地形 + 稀疏乔木 |
| 6～7 圈（≤448 m） | 仅地形（距离雾遮住边缘） |
| > 7 圈 | 卸载 |

> **跨块无缝靠的是「只有一个高度函数」，不是缝合算法。** 相邻区块在边界顶点上采样同一个
> `TerrainField.height_at()`，世界坐标相同则高度必然相同；区块外还多采一圈顶点用于算法线，
> 光照接缝也不会露。区块网格、碰撞、植被落地全部走这一个函数。
>
> **同一个 seed 必得同一个世界**：区块随机数由（世界种子, 区块坐标）派生，与加载顺序和方向无关；
> 植被候选点是全局格点，一个格只归属一个区块，密度由跨块共享的低频噪声调制。
> 存档只写 `{seed, 改动过的区块}`，不写整张地图。
>
> **性能**：生成按帧分摊（地形 / 植被 / 碰撞各有队列，共享 3 ms 预算），碰撞单独排队，
> 避免玩家跨区块时一帧内建好几块碰撞。1080p 下 225 块全加载保持 60 FPS；
> 瞬移 23 m / 8 帧的流式压力测试最差帧 14.6 ms。

### 树木

- 每棵树都是独立生成的形态：**5 个松树变体 + 2 个桦树变体**，层数、半径、层间偏移都随 seed 变化，森林里没有两棵完全一样的树
- 混交林：桦树占乔木 22%，另有枯立木、倒木、树桩提供林下层次
- 树冠用顶点着色器**随风轻摆**（`PropKit.swaying_material()`）：高度加权，越高摆得越多；每棵树的相位写在 MultiMesh 实例自定义数据里，整片林子不会齐刷刷一起晃
- 被测层不投影：看不出来却要多走一遍阴影 pass，关掉后每帧三角形数从 1.5M 降到 0.9M

### 画面精度

「画面糊」要分清是分辨率、采样，还是资产精度，三者的代价差一个数量级：

| 层 | 现状 | 代价 |
|---|---|---|
| 渲染分辨率 | 窗口多大就渲多大；2560 × 1440 窗口实测输出 2560 × 1440 | 0 |
| 抗锯齿 | MSAA 4x + 天空抖动去色带（debanding） | 几乎为零 |
| 接触阴影 | SSAO，半径 2.2 m | 1440p 下约 1 ms/帧 |
| 地形网格 | 1.6 m 一格（40 段 / 64 m 区块） | 流式压力测试平均帧 7.56 → 7.78 ms |
| 几何 / 材质 | 树冠 8 段锥、顶点色、无贴图 | **这是美术方向，不是渲染参数** |

- **分辨率不是瓶颈**：`window/stretch/mode="canvas_items"` 只缩放 2D，3D 视口跟随窗口尺寸，
  所以高分辨率屏幕上不会把 1080p 拉大糊掉。
- **MSAA 2x → 4x**：整个场景都是硬边低多边形，斜边最吃采样；这是性价比最高的一档。
- **SSAO**：顶点色材质没有贴图也没有法线细节，物体「贴不贴地」只能靠接触阴影交代。
- **阴影距离保持 60 m**：拉到 110 m 会把同一张阴影贴图摊到更大范围，近处阴影反而变糊 —— 那是降精度，不是提精度。
- **不采用**：TAA（运动时糊，低多边形更明显）、超采样 1.25x（1440p 下约 +50% 帧时间，观感更柔）、
  阴影距离拉远（见上）。

再往上就要动物件本身：树冠加段、地形换贴图、建筑换正式资产，属于 M3/M4 的内容替换。

> 对比工具：`godot --disable-vsync --path game res://tests/capture_quality.tscn` 按档位抓同机位截图
> 并打印帧时间（窗口钉死 1280 × 720，否则基线换机器就对不上），
> `tools/quality_compare.py` 把两档裁 1:1 拼成对照图。
>
> **视觉回归**：`python tools/quality_diff.py --fail-over 1.0` 拿本次截图和入库基线
> `tools/baselines/quality/` 逐像素比，超阈值退出码 1。改了画面就要连同基线一起提交，
> 并在提交信息里说明为什么画面该变——否则下次别人跑门禁会看到一片红。

### 战斗系统

垂直切片只做**弓箭**这一种主武器和**林狼**一种敌人（`docs/combat-and-progression.md §1、§4`）。

**弓箭**

| 操作 | 效果 |
|---|---|
| 鼠标右键（按住） | 瞄准：视野 75° → 55°，鼠标灵敏度 ×0.45，准星张开 |
| 鼠标左键（按住 → 松开） | 蓄力射击：蓄满 1.1s，基础伤害 32，箭速 16→42 m/s |
| 蓄力 | 持续消耗体力（14/s）；体力不足时蓄得更慢，体力耗尽就完全蓄不满 |
| 发射 | **箭矢无限供应**，不消耗背包，右下角显示「箭矢 ∞」；射箭产生 1.2s 噪声，会暴露位置 |

- 弓常驻在第一人称画面右下，瞄准时抬到屏幕左侧三分之一，箭尖收拢到准星附近
- 弓是**「人」的动作**而不是一把浮空的弓：左手扣握把、右手捏弦（垂弓时右手自然垂在弓把下方，不跟左手挤一起），双手直接挂在弓身上；蓄力时弓弦折成 V 形、箭随之后移；走路与冲刺有持弓摆动，站定时有呼吸起伏，转视角有惯性滞后
- **两条小臂**：手模只画手，小臂是单独成件（`make_player_forearm`），从画面底边斜插进来给手一个锚点。左手往左下、右手往右下；拉弦手的肘部朝**后下方**——肘部朝前的话小臂会横着掠过画面中段像一根横杆。袖子刻意做得比真人小臂长（0.88 m），必须一直延伸到画面外才不会被看到断口
- 第一人称弓是**独立打光的视图模型**：单独占一层视觉层，太阳与手电都不照它——否则弓背光时是一块黑影、白天又被顶成奶白；木色、皮手套与红色箭羽的取值都是按实机渲染结果反推调出来的
- **视图模型的调色一律用乘系数，不用 `Color.lightened()`**：`lightened()` 是往白色混，混完饱和度就没了，深棕手套会变成一块灰砖。配色深浅按「实机取色 → 反推 albedo」迭代，配套工装是 `res://tests/capture_bow.tscn`
- 玩家有**本体模型**（`PropKit.make_player_body`）：躯干、腰、双腿、靴子。肩线在 1.44 m、低于站立相机 1.62 m，所以平视时身体完全在画面外，低头才看得到胸口和腿，不会再出现「低头一片空洞」。蹲下时整个身体按 Y 压缩，保证相机不会钻进躯干
- 箭矢是**手动积分 + 射线检测**（`Node3D` 而非 `RigidBody3D`）：42 m/s 下物理帧之间会穿过去，手动射线还能精确取命中点判断弱点
- 命中判定取自命中点高度，高于狼的 `weak_point_height` 算弱点，**弱点伤害 ×2**
- 命中敌人扣血并显示命中标记；命中环境则钉在表面 6 秒后消失

**林狼**

- **成群示警**：一只狼进入追逐时，30m 内的同伴一起转入追逐
- **听觉优先**：听觉 22m > 视觉 24m 但触发更直接——听到动静直接扑过来，看到目标先怀疑再确认
- **包围**：不去抢同一个落点，按稳定 ID 派生固定包抄侧，几只狼从不同方向围上来
- **畏火光**：靠近营火 7m 内会绕开
- **对角小跑**：4 条腿按对角步态摆动，速度越快步频越快
- 感知用射线遮挡检查，保证「敌人不能隔墙发现或攻击玩家」；`leash_radius` 之外脱离战斗返回

**伤害模型**：普通伤害 / 弱点伤害（×2）/ 火焰伤害 / 环境伤害。命中后有硬直，生命低于 25% 转入逃跑。

**敌人状态存档**：已击败的敌人通过稳定 ID 记进 `changed_objects`（如 `wolf_01_drop_arrow`），读档后不会复活；绝不使用运行时实例 ID。

> **切片范围裁剪**：[`docs/combat-and-progression.md`](./docs/combat-and-progression.md) §2 有「专注」资源，但 `game-design.md:184` 的切片范围不含专注，
> 因此蓄力消耗改用体力。这是为了在切片范围内自洽，不是对文档的裁决。

### 战斗模块

| 模块 | 职责 |
|---|---|
| `scripts/combat/enemy_base.gd` | 分层敌人基类：感知层 / 决策层 / 动作层 / 状态层四层分离，伤害、硬直、死亡、掉落与存档 |
| `scripts/combat/wolf_enemy.gd` | 林狼：成群示警、听觉优先、侧翼包围、畏火光、对角小跑步态 |
| `scripts/combat/arrow_projectile.gd` | 箭矢：手动积分 + 射线检测，命中敌人扣血并取命中点判弱点，命中后**留在世界里**（带余震，场上上限 40 支） |
| `scripts/gameplay/bow.gd` | 弓箭：瞄准收窄视野、蓄力耗体力、松开发射、第一人称弓模型（弓 + 双手 + 两条小臂） |
| `scripts/gameplay/player_body.gd` | 玩家本体网格：在 `_ready` 里用 `PropKit` 拼出躯干与双腿，低头时可见，蹲下时按相机高度压缩 |
| `scenes/enemies/wolf.tscn` | 林狼场景：碰撞层 `enemy`、胶囊碰撞体、掉落配置 |

## 仓库结构

```
Forest-Adventure/
├── docs/                    设计文档 + 可借鉴实践落地清单
├── game/                    Godot 4 工程
│   ├── autoload/            EventBus / GameState / SettingsManager / SaveManager
│   ├── scenes/
│   │   ├── main/            主场景
│   │   ├── player/          玩家
│   │   ├── world/           1 km 分块世界 + 营地 + 猎人营地 + 守林站
│   │   ├── enemies/         敌人场景
│   │   ├── interactables/   可交互物
│   │   └── ui/              HUD
│   ├── scripts/
│   │   ├── core/            结构化日志
│   │   ├── gameplay/        玩家、背包、任务、物品、弓箭
│   │   ├── combat/          敌人基类、林狼、箭矢投射物
│   │   ├── interaction/     交互契约、射线系统、勘测桩
│   │   ├── ui/              HUD、准星、指南针、纸地图
│   │   └── world/           昼夜、天气、区块、出生点、音频、守林站
│   ├── resources/
│   │   ├── items/           物品定义（.tres）
│   │   └── quests/          任务定义（.tres）
│   ├── assets/              generated / authored / third_party
│   ├── tests/               无头冒烟测试 + 截图工具
│   ├── project.godot
│   └── export_presets.cfg
├── tools/
│   ├── run.ps1              一键启动
│   ├── build_windows.ps1    导入 → 测试 → 导出
│   └── forest_generator/    AI → Blender 管线（M3-1 骨架 + M3-2 单资产端到端已就位）
├── build/                   构建产物（不入库）
└── README.md
```

## 环境要求

| 依赖 | 版本 | 说明 |
|---|---|---|
| Godot | 4.6 stable | 默认查找 `C:\Godot_v4.6-stable_win64.exe\` |
| Export Templates | 4.6 stable | **仅导出发布版时需要**，用 Godot 管理器安装 |
| Python | 3.12 | 生成器，M3 起需要 |
| Blender | 5.x | 生成器，M3 起需要 |

用 `GODOT_EXE` / `BLENDER_EXE` 环境变量或 `-GodotExe` 参数覆盖默认路径。

## 常用命令

```powershell
# 一条命令启动（自动定位 Godot，必要时先导入资源）
.\tools\run.ps1

# 用 Godot 编辑器打开工程
.\tools\run.ps1 -Editor

# 运行游戏（等价于 tools\run.ps1，但需要自己处理首次导入）
& $env:GODOT_EXE --path game

# 导入资源（新克隆后必须先跑一次，生成全局类缓存）
& $env:GODOT_EXE --headless --path game --import

# 无头冒烟测试（退出码 0 即通过）
& $env:GODOT_EXE --headless --path game res://tests/test_smoke.tscn

# 分块世界压力测试（无头，瞬移穿越全图，打印最差帧时间）
& $env:GODOT_EXE --headless --path game res://tests/bench_world.tscn

# 分块世界多机位截图（营地 / 溪谷 / 俯瞰 / 林道 / 山脊）
& $env:GODOT_EXE --path game res://tests/capture_world.tscn

# 抓取渲染帧（需要图形后端，不能 --headless）
& $env:GODOT_EXE --path game res://tests/capture_screenshot.tscn

# 抓取战斗画面（林狼 / 举弓瞄准 / 营地俯视）
& $env:GODOT_EXE --path game res://tests/capture_combat.tscn

# 抓取持弓特写（垂弓 / 举弓蓄力两张，用于调弓的构图与配色）
& $env:GODOT_EXE --path game res://tests/capture_bow.tscn

# 抓取玩家本体（略低头看胸口 / 深度低头看腿 / 蹲下三张）
& $env:GODOT_EXE --path game res://tests/capture_body.tscn

# 抓 HUD 面板（背包 / 地图 / 指南针 / 死亡界面），面板是代码搭的，布局只能看图验
& $env:GODOT_EXE --path game res://tests/capture_ui.tscn

# 抓第三人称角色（待机 / 走路两帧 / 蹲下 / 守林站机位），步态只能靠两帧对比来验
& $env:GODOT_EXE --path game res://tests/capture_third_person.tscn

# 画质档位对比（同机位、锁时间与天气，窗口锁 1280×720，逐档打印帧时间）
& $env:GODOT_EXE --disable-vsync --path game res://tests/capture_quality.tscn

# 视觉回归：本次截图 vs 入库基线，超 1% 像素变化即失败
python tools\quality_diff.py --fail-over 1.0

# 完整构建（导入 → 测试 → 导出）；无导出模板时用 -SkipExport
.\tools\build_windows.ps1
.\tools\build_windows.ps1 -SkipExport

# 森林管线：校验 SceneSpec（非法输入必须非零退出）
python tools\forest_generator\main.py --validate tools\forest_generator\presets\pine_valley.json

# 森林管线：打印 29 个资产键及其运行时接缝 / 派生种子
python tools\forest_generator\main.py --keys
python tools\forest_generator\main.py --derive-seeds 41721

# 森林管线：构建资产（SceneSpec → Blender → GLB → manifest）
python tools\forest_generator\main.py --build --build-keys pine_0

# 森林管线：Python 侧测试
python -m pytest tools\forest_generator\tests -q

# 角色细节贴图（512² 织纹 / 皮革 / 皮肤，triplanar 用）
python tools\gen_character_textures.py

# 角色骨骼模型（Blender 后台构建 GLB，18 骨骼 / 5 段动作）
python tools\gen_character.py

# 森林管线：目视对比管线产的 pine_0 与 PropKit 程序化的 pine_1
& $env:GODOT_EXE --path game res://tests/capture_asset.tscn
```

> **首次运行必须先导入。** Godot 依赖 `.godot/global_script_class_cache.cfg` 解析
> `class_name` 声明的脚本。新克隆的仓库没有这个缓存，直接 `--path game` 会报
> `Identifier "GameLog" not declared in the current scope`。
> `tools\run.ps1` 会自动判断并补做导入；用编辑器打开时 Godot 也会自动导入。

## 操作

| 动作 | 键位 | 动作 | 键位 |
|---|---|---|---|
| 移动 | WASD | 交互 | E |
| 视角 | 鼠标（**先点击画面**激活） | 手电筒 | F |
| 冲刺 | Shift | 背包 | Tab |
| 下蹲 | Ctrl | 使用物品 | 数字键 1–9（背包打开时） |
| 跳跃 | Space | 纸地图 | M（Esc 也可关） |
| 瞄准 | 鼠标右键 | 射击 | 鼠标左键 |
| 指南针 | 按住 C | 暂停菜单 | Esc |
| 切换视角 | V | | |
| 快速保存 / 读取 | F5 / F9 | 按键提示 | H |
| 死亡界面 | R 重生 · L 读档 · Q 退出 | | |

> **鼠标不会被自动锁定。** 启动后光标仍在系统里，屏幕中央提示「点击画面控制视角 · Esc 暂停」。
> 点击画面才进入视角控制，Esc 打开暂停菜单并归还鼠标，切到别的程序时也会自动释放。

> **窗口焦点**：启动时游戏会主动把窗口提到前台。如果切到别的窗口再切回来，WASD 会打到那个窗口上，
> 看起来就像「角色不会动」——HUD 会显示「窗口未聚焦 — 点击游戏窗口继续」，点一下游戏窗口即可恢复。

> **按键提示**：进游戏先在右侧弹出按键表，9 秒后自动收起；之后按 H 随时开关，
> 收起时右上角保留「H 按键提示」角标。面板内容直接读输入映射，改键后不用同步改 UI；
> 交互提示同样带键位，例如「[E] 拾取备用保险丝」。

## 里程碑

M0 工程基础 → M1 灰盒可玩链路 → M2 探索与战斗垂直切片 → M3 程序化森林管线 → M4 内容替换与打磨 → M5 开放世界扩展

当前进度：**M0 / M1 / M2 已完成，M3-1 与 M3-2 已完成，M3-3 全量资产未开始**。

M3-1 交付的是纯逻辑骨架：SceneSpec 的 JSON Schema 与两层校验（schema 层 + 语义层）、
FNV-1a 种子派生（Python 与 GDScript 两侧各自复现同一份黄金向量）、预算检查、manifest 读写。
**没有碰 Blender**，出问题能立刻分清是"规格错了"还是"Blender 脚本错了"。

M3-2 把 `pine_0` 一个资产走通全链路，并把 [`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md) §4.1 里缺的那一类接缝补齐：
`PropKit.make_prop()` 扩成完整的 16 键注册表，营地装配处也改成走字符串键，
运行时取网格变成「先查管线产物，再回退程序化网格」。

详见 [`docs/development-plan.md`](./docs/development-plan.md)。

## 已知待裁决事项

主线任务的保险丝与信号装置流程在文档中存在两种互斥读法：

- `docs/game-design.md:158,203` — 在**山脊信号装置**修复并获得回应
- `docs/first-scene-design.md:100,151-160` — 在**营地无线电**装保险丝并获得信号

当前 M1 灰盒任务链取两者交集（拾取保险丝 → 修复设备 → 返回营地），
不预设最终裁决结果。裁决后需要同步修改 `docs/game-design.md`、
`docs/first-scene-design.md` 与 `docs/development-plan.md:43`。
