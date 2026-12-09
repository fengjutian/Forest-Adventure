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
- **瞄准是有成本的**（[docs/archery-and-realism.md](./docs/archery-and-realism.md) §4 P0-1）：
  满蓄力后继续举弓，手臂会累——准星张开、箭**真的会偏**（最多 3°）；
  一直举着不放最后会脱手，弓掉下来得重新搭；短时间内连射超过 3 箭之后手会抖。
  箭是无限的，代价落在**时间**上，不是弹药上
- **箭打中什么，插法不一样**（同文档 §4 P0-2）：木头垂直钉入、地面斜插、
  石头和金属弹开掉落、水里沉掉。箭的射线现在也打得到树干——
  「射偏的箭插在树干上」这条承诺这才算兑现
- **隐藏地点**：松木林深处的猎人营地遗址（世界坐标 142, -168），进去即发现，发猎人笔记与护身符
- **三个世界事件**：夜间发光植物带（引导到涌泉方向）、雨后涨水（踩石过河点被淹，东岸捷径断掉）、
  雾提前（夜里的雨或雾把林子里的雾逼出来，能见度从 420 m 拉到 55 m）
- **世界事件表是一份事实源**：`game/resources/events/events.json` 是事件定义的唯一出处，
  生成器读它产出 `.tres`，文件级 / 资源级 / 运行时三道校验读**同一份**文件。
  手写 `.tres` 的日子结束了——条件是一串嵌套 Dictionary，错一个引号 Godot 只会说「资源找不到」。
  见 [`docs/world-events.md`](./docs/world-events.md)
- **六条支线世界任务**（走到那个地方才启动，任务栏会同时列出）：
  松木林三条——营地的药草（采草药 → 搓绳索做急救包 → 交回营火）、
  猎人的遗物（遗址发现 → 把护身符与笔记带回营地）、
  涌泉的结晶（取回守护者背上的结晶 → 带回营地）；
  雾林三条——白桦林里的柴（掰干木 → 搓绳索 → 交回柴棚）、
  守林人的旧窝棚（拿草药 → 包急救包 → 交回柴棚）、
  倒木的新断口（掰干木 → 堆到柴棚 → 回主营地报一声）。
  任务完成会发奖励；背包放不下时物品留在世界里，不会被吞掉
- **背包可用**：Tab 打开列表，数字键 1–9 直接使用；急救包回血、口粮回体力、备用电池补手电。
  背包只扣物品并发 `item_used` 事件，效果由玩家自己解释——背包不认识 Player
- **制作系统**：G 打开制作面板，数字键 1–9 做对应配方（和背包同一套肌肉记忆）。
  配方是静态资源（`resources/recipes/*.tres`），**材料扣掉、产物到手是一个整体**——
  背包放不下产物时材料会还回去，不会白掉一堆草药。
  - 当前两条配方：**绳索** ← 木材 ×2；**急救包** ← 草药 ×2 + 绳索 ×1
  - 材料来自世界采集点：营地柴堆（木材 ×4）、守林站柴堆（木材 ×3）与灌木（草药 ×3）、
    猎人营地遗址的发现奖励（草药 ×2）
  - `combat-and-progression.md` §8 把「一种制作配方」列为垂直切片必须项，
    这条补上的是 M2 一直漏着的那一格
- **导航**：M 打开纸地图（营地 / 溪谷 / 山脊，隐藏地点发现后才上图，**不显示实时位置**），
  按住 C 看方位条（只有刻度和 N/E/S/W，没有目标箭头——按设计让玩家自己对地形）
- **死亡闭环**：倒下后弹死亡界面，R 原地重生（回营地满血）/ L 读取存档 / Q 退出；
  以前 `_on_died()` 只关控制，玩家 0 血后只能杀进程
- **暂停与设置**：Esc 打开暂停菜单（继续 / 设置 / 保存进度 / 退出），`SceneTree.paused` 真暂停；
  设置页可改鼠标灵敏度、视野、主音量、反转 Y，写 `user://settings.cfg` 并即时生效
  （视野会同时改相机与弓的基础 FOV，否则下次瞄准/收弓会弹回旧值）
- **画质档位**：低 / 中 / 高三档，一份声明（`.tres`）落在引擎上——
  渲染分辨率缩放、MSAA、平行光阴影、区块半径、生成预算与命中粒子比例都是旋钮。
  档位本身是**纯表现**的事（不碰存档、不碰任务），**低档必须真的比高档便宜**
  这条性质由 `tools/check_quality_presets.py` 机器守着。
  「高档」就是引入档位之前的画面，一个像素都不差；
  地形网格分段属于「下次启动生效」，界面上会写明。
  见 [`docs/quality-tiers.md`](./docs/quality-tiers.md)
- **守林站**：垂直切片第四个区域，世界坐标 (40, −240)（8 m 半径高差 1.45 m、植被密度 0.17 的天然空地）。
  木屋 + 地基 + 灯柱 + 无线电桌，周围三根勘测桩分别对着山脊 / 溪谷 / 旧路
- **守林站谜题链**：勘测三处地标 → 校准无线电（前置条件不满足会被挡下）→ 拿到「守林员的录音」。
  三根桩用 `object.inspected` 推进任务，录音用 `item.collected` 收尾；站点走近才上图、才启动任务
- **第二生态区「雾林」**（M5 第一章）：设计里写了、代码里一直没有的那个区域，现在是真的了。
  区表 `game/resources/regions/regions.json` 是唯一事实源，区域带着**规则**而不只是名字——
  雾林能见度压到 70 m（雾里看不见远处，只能靠声音与地标辨方向）、
  林子更密白桦更多死树更多、地面偏冷偏暗、敌人多 80%。
  世界按 z 轴切成南北向的两条带，区表必须**无缝无叠地铺满整个世界**——
  表有洞时玩家会走进「没有区」的地方，那等于又冒出第二个事实源。见 [`docs/world-regions.md`](./docs/world-regions.md)
- **主线第一章 `ridge_signal_device`**：岭上的信号装置（世界坐标 −30, −380）。
  反射板在守林站里 → 带上岭装回基座 → 装置响了、雾林开放 → 回营地。
  垂直切片仍然收在守林站（裁决 D2 不变），这一章是**切片之后**另起的一章
- **区域门槛用世界旗标，不用任务状态**：装置修好了就是修好了，跟那条任务有没有被领走无关；
  旗标进存档，读档回来雾林还是开着的。门槛的反馈分三层——
  远处的倒木路障、可交互的《岭口告示》、撞上边界时 HUD 上的一行理由（不是一堵透明墙）
- **雾林有专属声景**：设计稿 §5.1 写的「浓雾、**异常声响**」，声响这一半现在是真实的。
  区表里的 `audio_zone` 字段把「雾林」与一套音频分区绑在一起，
  玩家的区一变（`EventBus.region_changed`）就换声景：底噪压着全局层（雾把高频吃掉，只剩低频在动），
  外加八秒四声的闷响。绑定关系由字段决定，**不是「区 id 与 zone id 同名」**：
  两道闸门盯着这件事（指向的分区必须存在、每个分区都必须有人认领）
- **雾林有内容了**：原先它「只有规则，没有内容」——能见度、威胁倍率都定好了，
  走进去却和松木林没两样。现在雾林里有了三个地标（白桦林、倒木、守林人的旧窝棚，
  走进去即发现、上了地图）与三个资源点（雾草、白桦皮、朽木，摘一次就没）。
  地点写在 `game/resources/sites/sites.json`（唯一事实源）→ 生成器产出 `.tres` → 运行时读它们摆进世界里。
  地点的位置**必须落在所属区的 z 区间内**，文件级、资源级、运行时三道闸门都盯着这条；
  高度由地形决定，**拿不到地形宁可不摆**——摆在错的高度上，症状会出现在别的用例上
- **雾林里有落脚点了**：**林中的旧柴棚**（雾林深处）是一处**安全据点**——
  能歇脚（回满血与体力），歇过脚就记下**检查点**，在雾林里倒下会从这里重生，
  而不是被送回三百米外的主营地；发现之后成为**快速旅行落脚点**，地图上画成绿色。
  据点不是「摆个火堆」：它有营火（`CampfireInteractable`）、有发现与上图
  （`LocationTrigger`）、有快速旅行（`FastTravelPoint`）、有出生点（`SpawnPoint`），
  四样都是现成的稳定 ID 机制。**没歇过脚时仍然回主营地**——这条不能被据点改掉
- **雾林里有事可做了**：三条支线挂在三个地标上——白桦林里的柴、
  守林人的旧窝棚、倒木的新断口。**走到地方才启动**，材料由那个地标的
  **发现奖励**当场给（发的量正好够一次制作），末了交回柴棚的火塘边
  （「交回」用的是 `camp.returned`，只有营火发这个事件，所以它可重复——
  玩家歇几次脚都行，任务不会卡在「交过了但没交上」）。
  倒木那条最后要回主营地报一声：雾林里的事得让大本营知道
- **快速旅行**：M 打开纸地图，按数字键选落脚点。解锁条件是「去过」——
  发现过那个地方才能传送；没去过的地方不给传送，那不是快速旅行，是剧透
- **环境的雾只有一个写者**：天气定基准、区域压上限、世界事件往下拉，三者取最小，
  最后由 `WeatherController` 独家写进环境。（原写法是「天气写基准、表现节点写它的目标」，
  看着分工清楚，实际上两边都写会互相覆盖——加上区域上限之后实测过一次：
  区域过渡与「雾提前」同时发生时，能见度被拉回去。）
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
  `ranger.glb`（830 顶点 / **1508 三角面** / 18 骨骼 / 3 材质面 / 7 段动作 idle·walk·run·sprint·crouch_walk·crouch·aim）。
  四肢与躯干是**椭圆截面放样**（肩→腕、髋→踝逐段收窄），关节附近多一环环切，
  头是一级细分球，肩甲/靴子/口袋用倒角盒，斗篷是带弧度的双层网格面。
  **软蒙皮**：104 个顶点带两骨混合权重（关节附近 45% 对侧骨），弯肘/弯膝不会露出断面
  运行时按速度、蹲伏、举弓切动画并带 0.2 s 混合；没有 GLB 时退回程序化拆件角色。
  弓挂在 `hand.L` 骨骼上（用骨骼 rest 的逆抵消 glTF 轴转换）；蹲下按腿长解算髋部下沉与膝/踝角度，
  让脚踝回到静息高度，而不是把整个人悬在空中
- **脚部贴地**：每帧取两只脚踝与地形的最小间隙，把角色整体沿 Y 补偿——没有脚部 IK 时，
  上坡会陷地、下坡会悬空，支撑脚贴地后这两个问题都消失（测试断言斜坡上间隙 < 0.1 m）
- **步幅校准**：Blender 侧量出每段移动动画的「支撑期脚相对身体的位移 ÷ 支撑时长」，
  写进 `ranger.manifest.json`（当前 walk 0.96 / run 2.27 / sprint 2.77 / crouch_walk 1.10 m/s）；运行时用
  `speed_scale = 实际速度 / 标定速度` 播放，不再依赖硬编码常数（上限 2.6×）；
  蹲着移动走 crouch_walk、>5.6 m/s 走 sprint，各自用本段标定速度
- **冲刺下坡吸附**：高速下坡时地形下降比重力快，胶囊会离地；`_snap_to_slope()` 在
  「上一帧还在地上、正在下落、速度 > 2.5」时向下探测并贴回，之后 `apply_floor_snap()`
  刷新 `is_on_floor`，否则下一帧又按空中处理（测试：25° 坡 + `floor_snap_length=0.02`，7 m/s 不脱地）
- **脚随坡度倾斜**：`_align_feet_to_slope()` 用地形法线（中心差分）给两只脚骨做世界空间姿态覆盖，
  倾斜角夹到 30°；只为「贴地」补偿高度时，靴底在斜坡上仍是水平的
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
- **环境声层**：分区直接复用世界的区域触发器（营地 / 溪谷上游 / 守林站 / 猎人营地遗址），
  不另加音频触发器；雨、风、溪流、营火、松针、林鸟、夜虫按**天气与昼夜**自动进出，
  交叉淡化 8 dB/秒。溪水是**空间音源**，位置从分组解析（场景挪了声音跟着走），
  同时是导航线索——玩家靠水声判断哪边是溪流
  生态区还能带自己的声景：区表里的 `audio_zone` 字段指到一套音频分区，
  玩家的区一变就换声景——雾林有自己的底噪与异常声响，并把全局层压低 6 dB
- **交互音效层**：拉弦（随蓄力升调）、松手、脱手、箭矢破空（随速度变音高，每支箭一个通道）、
  命中**按材质分级**（木 / 土 / 石 / 金属 / 水 / 敌人，声音从命中点传来）、狼嚎 / 受击 / 死亡、
  守护者受击 / 死亡、**脚步按地表材质** + 落地，共 21 条；走独立的 `Sfx` 总线，与环境声分开。
  脚步的「什么时候算一步」由玩家按走过的距离决定（走够 2 m 响一声），
  脚下的材质和箭命中读的是**同一份元数据**
- **命中粒子层**：箭命中时按材质爆出尘土 / 木屑 / 石屑 / 火花 / 水花 / 血雾，
  方向也按材质分（火花朝来箭的方向飞回去）。
  效果挂**世界空间**、一次性放完就删——不挂箭：命中敌人的箭会跟着狼跑，
  挂在箭上的尘土会被带着走。
  粒子数量跟画质档位走，低档确实更少
- 无头冒烟测试全绿（检查项数以运行输出为准，不在文档里写死）
  （退出时偶尔多打两行 `resources still in use` 是音频残留的**已知噪声**，
  不影响退出码与判定——见 [`docs/performance-and-stability.md`](./docs/performance-and-stability.md) §9）

> **M2 代码已收尾，M3 管线的 M3-1 ~ M3-4 全部完成。**
> - [`docs/vertical-slice-completion.md`](./docs/vertical-slice-completion.md)
>   —— 异常守护者、两个世界事件、一个隐藏地点的可实现规格与实现记录。
> - [`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md)
>   —— M3 管线规格。**含一个已签字的架构决策 D1：Blender 生产资产、运行时生产世界**，
>   避免与已跑通的分块世界系统产生两套高度真相。
> - [`docs/performance-and-stability.md`](./docs/performance-and-stability.md)
>   —— M4 的长跑稳定性与性能基线：60 分钟长跑、内存漂移与孤儿节点的机器无关阈值、
>   帧时间的同机基线比较，以及「无头模式测不出渲染帧率」这条口径。
>   另记了三个靠长跑查出来的真缺陷（区域触发器静默失效、压测盖住自然触发路径、
>   帧时间基线被 GPU 争用污染）。
> - [`docs/audio.md`](./docs/audio.md)
>   —— **两套**音频：环境声层（音源 / 分区 / 运行时三层的结构，程序化合成音轨与无缝循环的做法，
>   分区表与响度补偿）与交互音效层（21 条一次性音、按材质分级命中、峰值补偿、带名字的循环通道、
>   脚步与落地），以及「音源可替换」的具体换法。
>   音轨来源（自制 / 素材库 / AI 生成）**待裁决**，本轮用程序化合成先顶上。
> - [`docs/world-events.md`](./docs/world-events.md)
>   —— 世界事件的「一份事实源」工具链（表 → 生成器 → 三道校验）、三个现有事件、
>   六条支线世界任务，以及「拾取某物」目标为什么要按背包现状补齐。
> - [`docs/world-regions.md`](./docs/world-regions.md)
>   —— 生态区：区表作为唯一事实源、区域带着规则（能见度 / 植被 / 色调 / 威胁）、
>   门槛是世界事实而不是任务状态、环境的雾只留一个写者、边界的三层反馈，
>   以及主线第一章、快速旅行、雾林的专属声景、雾林的地标与据点、
>   以及雾林那三条世界任务是怎么排的。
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
>
> **M3-4（导入检查器）**：一份 manifest 声称「这个文件有 62 个三角面」不算数，
> 磁盘上那个 GLB 到底长什么样才算数。[`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md) §8
> 规定的 14 项检查已全部实现，真实产物零 P0 / 零 P1，
> 而一份**故意做坏的夹具**能触发全部 14 项——这后半句才是关键：
> 只断言「真产物过关」的话，一个永远返回「通过」的检查器也能蒙混过关。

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
| 渲染分辨率 | 窗口多大就渲多大；2560 × 1440 窗口实测输出 2560 × 1440。**低画质档渲到 70% 再放大** | 0 |
| 抗锯齿 | MSAA 8x + 天空抖动去色带（debanding）。**低档关、中档 4x、高档 8x** | 几乎为零 |
| 接触阴影 | SSAO，半径 2.2 m | 1440p 下约 1 ms/帧 |
| 地形网格 | 1.6 m 一格（40 段 / 64 m 区块） | 流式压力测试平均帧 7.56 → 7.78 ms |
| 几何 / 材质 | 树冠 8 段锥、顶点色、无贴图 | **这是美术方向，不是渲染参数** |

- **分辨率不是瓶颈**：`window/stretch/mode="canvas_items"` 只缩放 2D，3D 视口跟随窗口尺寸，
  所以高分辨率屏幕上不会把 1080p 拉大糊掉。
- **MSAA 8x 是当前默认**（`project.godot` 的 `anti_aliasing/quality/msaa_3d=3`）：
  整个场景都是硬边低多边形，斜边最吃采样。
  > **枚举不是倍数**：`Viewport.MSAA_DISABLED / 2X / 4X / 8X` = `0 / 1 / 2 / 3`。
  > 所以 `3` 是 **8x**。仓库里曾长期写着「默认 MSAA 4x」——
  > 那是把枚举值 3 当成了倍数 4 看错的（源头是截图档位名 `q1_msaa4` 实际取的是 3），
  > 已按真机探针修正。
- 抗锯齿现在是**画质档位的一个旋钮**（低档关、中档 4x、高档 8x），
  见 [`docs/quality-tiers.md`](./docs/quality-tiers.md)。
- **SSAO**：顶点色材质没有贴图也没有法线细节，物体「贴不贴地」只能靠接触阴影交代。
- **阴影距离保持 60 m**：拉到 110 m 会把同一张阴影贴图摊到更大范围，近处阴影反而变糊 —— 那是降精度，不是提精度。
- **不采用**：TAA（运动时糊，低多边形更明显）、超采样 1.25x（1440p 下约 +50% 帧时间，观感更柔）、
  阴影距离拉远（见上）。

再往上就要动物件本身：树冠加段、地形换贴图、建筑换正式资产，属于 M3/M4 的内容替换。

> 对比工具：`godot --disable-vsync --path game res://tests/capture_quality.tscn` 按档位抓同机位截图
> 并打印帧时间（窗口钉死 1280 × 720，否则基线换机器就对不上），
> `tools/quality_compare.py` 把两档裁 1:1 拼成对照图。
>
> **视觉回归**：`python tools/quality_diff.py --fail-over 2.5` 拿本次截图和入库基线
> `tools/baselines/quality/` 逐像素比，超阈值退出码 1。改了画面就要连同基线一起提交，
> 并在提交信息里说明为什么画面该变——否则下次别人跑门禁会看到一片红。
>
> **抓图命令必须与录基线时一字不差**（`--disable-vsync`）：开着垂直同步时帧时长被钉死，
> TIME 驱动的动画落在不同相位上，同一份代码能差出 2%~3%（差异全在树枝、草叶这些细边上）。
>
> **抓图还必须冻住时间**（`Engine.time_scale = 0.0`）：动画相位取决于「开跑到现在过了多少秒」，
> 而那取决于机器当时的负载——实测**同一份代码只多等 6 帧**（0.1 秒）就差出 2.27%~2.61%，
> 比阈值还大。那时候闸门量的是「这次抓图晚了多久」，不是「画面变了没有」。
> 冻住之后同一份代码无论早晚抓、机器多忙都**逐字节相同**（0.00%），闸门只反映内容的变化。
> 阈值 2.5% 不变：噪声底现在 0.00%，真变化最小是「右移 1 像素」= 5.5%。
>
> **基线已随 M3-3 重取**：13 个植被键换成管线产的 GLB 后，森林的画面本来就会变
> （白桦的树冠从几团小球变成完整的圆润树冠，针叶树的层次也更密）。
> 入库的两张基线（`q2_ssao_camp` / `q2_ssao_path`）已按新画面重取
> （2026-12-08 又随「抓图冻住时间」重取一次：旧基线是动画在跑时录的，与冻结后的抓图差 2.46%/1.76%）。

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

> **切片范围裁剪**：[`docs/combat-and-progression.md`](./docs/combat-and-progression.md) §2 有「专注」资源，但 `game-design.md` §9.1 的切片范围不含专注，
> 因此蓄力消耗改用体力。这是为了在切片范围内自洽，不是对文档的裁决。

### 战斗模块

| 模块 | 职责 |
|---|---|
| `scripts/combat/enemy_base.gd` | 分层敌人基类：感知层 / 决策层 / 动作层 / 状态层四层分离，伤害、硬直、死亡、掉落与存档 |
| `scripts/combat/wolf_enemy.gd` | 林狼：成群示警、听觉优先、侧翼包围、畏火光、对角小跑步态 |
| `scripts/combat/arrow_projectile.gd` | 箭矢：手动积分 + 射线检测，命中敌人扣血并取命中点判弱点，命中后**留在世界里**（带余震，场上上限 40 支） |
| `scripts/combat/impact_effect.gd` | 命中特效：按材质分尘土 / 木屑 / 石屑 / 火花 / 水花 / 血雾，世界空间一次性播放，粒子数量跟画质档位走 |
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
│   │   ├── world/           1 km 分块世界 + 营地 + 猎人营地 + 守林站 + 岭上信号装置
│   │   ├── enemies/         敌人场景
│   │   ├── interactables/   可交互物
│   │   └── ui/              HUD
│   ├── scripts/
│   │   ├── core/            结构化日志
│   │   ├── gameplay/        玩家、背包、任务、物品、弓箭
│   │   ├── combat/          敌人基类、林狼、箭矢投射物
│   │   ├── interaction/     交互契约、射线系统、勘测桩
│   │   ├── ui/              HUD、准星、指南针、纸地图
│   │   └── world/           昼夜、天气、区块、出生点、音频、守林站、生态区、生态区地点
│   ├── resources/
│   │   ├── items/           物品定义（.tres）
│   │   ├── quests/          任务定义（.tres）
│   │   ├── regions/         生态区表（regions.json 是事实源，.tres 是生成物）
│   │   └── sites/           地标与资源点表（sites.json 是事实源，.tres 是生成物）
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

# 长跑稳定性测试（默认 60 分钟；先预热 3 分钟再测量，结果写 build/perf/soak.json）
& $env:GODOT_EXE --headless --path game res://tests/soak_world.tscn -- --minutes 60 --out build/perf/soak.json

# 长跑判定（内存斜率 / 孤儿节点 / 帧时间；--record 可把本次结果记成基线）
python tools\perf_baseline.py --current build\perf\soak.json

# 想量带渲染的帧时间：必须带窗口 + 关掉垂直同步。
# 开着同步时帧时间被刷新率钉死（60 Hz 屏上恒定 16.6 ms），
# 量的是「跟不跟得上刷新率」，不是渲染开销。
# & $env:GODOT_EXE --disable-vsync --path game res://tests/soak_world.tscn -- --minutes 5 --out build/perf/soak_windowed.json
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

# 画质档位：声明校验（低档必须真的比高档便宜；CI 闸门）
python tools/check_quality_presets.py

# 画质档位：按档位跑长跑（带窗口才有渲染帧率，无头测不出来）
# --disable-vsync 不能少：开着同步帧时间会被刷新率压平，三档看起来一模一样
& $env:GODOT_EXE --disable-vsync --path game res://tests/soak_world.tscn -- --minutes 5 --warmup-seconds 120 --quality low --out build/perf/soak_windowed_low.json

# 画质档位：三档对照表（每档离 30 FPS 还有多少余量）
python tools/quality_bench.py --dir build/perf --pattern "soak_windowed_*.json"

# 视觉回归：本次截图 vs 入库基线，超 2.5% 像素变化即失败
python tools\quality_diff.py --fail-over 2.5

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

# 森林管线：按资产粒度局部重生成（只重建一个键，其余资产一个字节都不动）
python tools\forest_generator\main.py --update-asset op.json

# 森林管线：重新生成 / 自检跨语言契约（键表、版本）
python tools\forest_generator\main.py --emit-asset-table
python tools\forest_generator\main.py --check-asset-table

# 导入检查器：核对 manifest 与磁盘上的 GLB 对不对得上（14 项检查）
& $env:GODOT_EXE --headless --path game --script res://tests/asset_check.gd

# 导入检查器：对故意做坏的夹具跑一遍（必须报错，退出码 1）
& $env:GODOT_EXE --headless --path game --script res://tests/asset_check.gd -- `
    --manifest res://tests/fixtures/asset_check_bad/manifest.json `
    --spec res://tests/fixtures/asset_check_bad/scene_spec.json

# 森林管线：Python 侧测试
python -m pytest tools\forest_generator\tests -q

# 角色细节贴图（512² 织纹 / 皮革 / 皮肤，triplanar 用）
python tools\gen_character_textures.py

# 角色骨骼模型（Blender 后台构建 GLB，18 骨骼 / 5 段动作）
python tools\gen_character.py

# 森林管线：目视对比管线产的 pine_0 与 PropKit 程序化的 pine_1
& $env:GODOT_EXE --path game res://tests/capture_asset.tscn

# 森林管线：给每个资产键拍一张预览图（build/screenshots/previews/<key>.png）
& $env:GODOT_EXE --path game res://tests/capture_previews.tscn

# 音频：合成环境声层（13 层，结果逐字节可复现）+ 写清单
python tools\audio_synth.py

# 音频：只校验清单与文件（sha256 + 循环接缝）
python tools\audio_synth.py --check

# 音频：登记一条素材库音轨（换音源时用；自动算响度 / 峰值 / sha256）
python tools\audio_synth.py --add game\assets\third_party\audio\xxx.wav --id xxx

# 音频：生成 / 重建分区资源（读 game/resources/audio/zones/zones.json）
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_zones.gd

# 音频：修正导入预设（PCM 无损；循环音开循环、一次性音关循环）
#      ——新合成的 wav 要先 --import 一次（有 .import 文件才能改），改完再 --import 一次
& $env:GODOT_EXE --headless --path game --import
python tools\fix_audio_import_presets.py
& $env:GODOT_EXE --headless --path game --import

# 音频：生成 / 重建音效资源（读 game/resources/audio/sfx/sfx.json）
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_sfx.gd

# 音频：登记一条交互音效素材（--oneshot / --loop 决定它进哪段清单、要不要循环）
python tools\audio_synth.py --add game\assets\third_party\audio\xxx.wav --id xxx --oneshot

# 音频：两道校验（文件级 / 资源级）
python tools\check_audio_assets.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_audio.gd

# 世界事件：改了 events.json 之后重跑生成器（.tres 是生成物，直接改会被覆盖）
& $env:GODOT_EXE --headless --path game --script res://tools/build_world_events.gd

# 世界事件：两道校验（文件级 / 资源级）
python tools\check_world_events.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_world_events.gd

# 生态区：改了 regions.json 之后重跑生成器（.tres 是生成物，直接改会被覆盖）
& $env:GODOT_EXE --headless --path game --script res://tools/build_world_regions.gd

# 生态区：两道校验（文件级 / 资源级）
python tools\check_world_regions.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_world_regions.gd

# 地标与资源点：改了 sites.json 之后重跑生成器（.tres 是生成物，直接改会被覆盖）
& $env:GODOT_EXE --headless --path game --script res://tools/build_region_sites.gd

# 地标与资源点：两道校验（文件级 / 资源级）
python tools\check_region_sites.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_region_sites.gd

# 任务链：主线与支线的形状、目标可解析性
python tools\check_mainline_alignment.py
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
| 跳跃 | Space | **制作** | **G** |
| 瞄准 | 鼠标右键 | 制作配方 | 数字键 1–9（制作面板打开时） |
| 射击 | 鼠标左键 | 纸地图 | M（Esc 也可关） |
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

当前进度：**M0 / M1 / M2 已完成，M3-1 ~ M3-4 全部完成**
（M3-3 的 29 个键都已由管线产出并发布，M3-4 的导入检查器、局部重生成、预览图、CI 接入都已就位）。

M3-1 交付的是纯逻辑骨架：SceneSpec 的 JSON Schema 与两层校验（schema 层 + 语义层）、
FNV-1a 种子派生（Python 与 GDScript 两侧各自复现同一份黄金向量）、预算检查、manifest 读写。
**没有碰 Blender**，出问题能立刻分清是"规格错了"还是"Blender 脚本错了"。

M3-2 把 `pine_0` 一个资产走通全链路，并把 [`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md) §4.1 里缺的那一类接缝补齐：
`PropKit.make_prop()` 扩成完整的 16 键注册表，营地装配处也改成走字符串键，
运行时取网格变成「先查管线产物，再回退程序化网格」。

**M3-3 现状**：§4.1 的 **29 个键全部**由管线产出并装进 `game/assets/generated/pine_valley/`，
运行时 `mesh_for()` / `PropKit.make_prop()` 取到的已经是管线产的 GLB。
冒烟测试逐键校验「接入 + 贴地 + 取到的是管线产物而不是程序化回退」。

> **M3-3 顺带查出并修掉了一类真实事故**：8 个 builder 里只有 `build_pine` 和 `build_log`
> 遵守了「竖直轴是第三个分量」这条约定，其余六个把竖直偏移写进了水平分量——
> 白桦的树冠、枯立木的枯枝、树桩的根、灌木与草丛全都躺倒了，包围盒下界跑到地面以下。
> 这些资产此前从未发布到运行时，所以问题一直没暴露。
> 现在模块头部写死了轴序约定，Python 侧也加了「原点贴地」的单测盯着它。

**道具不是重新设计出来的，是复刻出来的**。营地的木屋是手工调过的，
管线一旦接管就走形，等于把用户调好的画面改坏——而且这种改坏**不会让程序崩**，
也不会让任何单测变红。所以道具的形状、尺寸、颜色全部来自
`tools/forest_generator/lib/prop_specs/` 的**零件表**（`PropKit` 构造函数的逐零件转录），
并由保真度测试盯着「管线产物与 `PropKit` 网格逐顶点一致」。
接上去之后视觉回归是 **0.00%**——一个像素都没变。

> 复刻过程中量出两件 Godot 的事，都是**猜不出来的**：
> `Basis.from_euler()` 的默认顺序 YXZ 等价于 `Ry·Rx·Rz`（Blender 侧要用 `'ZXY'`），
> 而 `Basis.scaled()` 是**全局轴缩放**（`S·R`，先旋转再缩放），
> 不是本地轴的 `R·S`。基准矩阵由 Godot 真机导出，见
> [`docs/forest-pipeline-spec.md`](./docs/forest-pipeline-spec.md) §10.3。

**M3-4 现状**：导入检查器（`game/scripts/world/asset_validator.gd` + `game/tests/asset_check.gd`）
已按 §8 实现全部 14 项检查，真实产物零 P0 / 零 P1。

> **M3-4 的第一课是「检查器自己也会骗人」**：写完 14 项检查后，
> 第一次跑却**挂死**了——`extends SceneTree` 的脚本里只要有一处脚本报错，
> `_initialize()` 就当场中断，后面的 `quit()` 永远轮不到执行，
> 进程在 CI 上表现为「卡住了」而不是「失败了」。
> 现在 CLI 挂了 60 秒看门狗定时器兜底。
>
> 第二课是**「永远通过」和「有效」分不开**：光断言「真产物过关」毫无意义——
> 一个什么都不查的检查器也能过关。所以负例夹具必须**触发全部 14 项检查**，
> 冒烟测试逐项核对被触发的检查编号。为此还造了四份**真的做坏的 GLB**
> （手写最小 glTF 二进制，不依赖 Blender）：manifest 说自己有多少三角面不算数，
> 磁盘上那个网格长什么样才算数。

**局部重生成**（§9 `update_asset`）：只重建一个资产键，其余资产的文件与 sha256
保持不变。隔离性由测试盯着——对着磁盘上的真实文件与 manifest 条目逐一核对。

> 它顺带查出另一个真缺陷：**SceneSpec 声明的 `height_m` 从来没进过派生**
> （`derive_params()` 少传了 SceneSpec 条目）。声明与模板默认值恰好相同，
> 所以一直没暴露——直到有人改 `height_m` 重生成，发现产出的 GLB 一个字节都没变。

**预览图**：每个资产键一张（`godot --path game res://tests/capture_previews.tscn`），
取景确定所以可比对。导入检查器能验结构，但「这个木屋像不像木屋」只能靠眼睛——
而眼睛看的是渲染结果：顶点全对、法线翻了一面，数字一样，画面全反。

**视觉基线会漂，而且漂的原因是抓图命令，不一定是画面变了**：
2026-12-07 实测，同一份代码、**抓图命令不同**就能差出 3%——
入库基线是自由跑抓的（画面左上角的浮层 FPS 184），
用垂直同步抓的同一份代码差 **2.19%～3.10%**，
热力图显示差异全落在树枝、草叶、人物轮廓这些细边上：
垂直同步把帧时长钉成固定值，TIME 驱动的动画（草木摇曳、火焰摇曳）
落在不同相位上，于是同一棵树的叶子摆到了不同的角度。
所以规矩是两条：**抓图命令必须与录基线时一字不差**，
以及**改画面必须连同基线一起提交**。

> 那道闸门在 2026-12-07 之前就一直在报红（入库基线与重抓差 3.76%），没人发现——
> 根因也是这条：基线是**用另一种命令**抓的。
> 现在浮层里那个实时 FPS 读数已从抓图里去掉（它每次必变，混进像素比对没有意义），
> 抓图脚本还会打印 `CAPTURE vsync=on/off timescale=0`，
> 垂直同步开着时它**拒绝打印帧时间数字**（那是刷新率，不是渲染开销）。
>
> 2026-12-08 查清了噪声的**真身**：不是 SSAO 的随机采样，是 **TIME 驱动的动画相位**——
> 判据是「同一份代码只多等 6 帧（0.1 秒）」，差异就到了 **2.27%～2.61%**。
> 抓图因此**把时间冻住**（`Engine.time_scale = 0.0`）：动画停在初始相位，
> 同一份代码无论早晚抓、机器多忙都**逐字节相同**（0.00%）。
> 阈值仍是 **2.5%**：噪声底 0.00%，真变化里最小的是「整体右移 1 像素」= 5.5%，
> 高斯模糊 4.8%，亮度 +25% 是 99.8%，都抓得住。
> 阈值不因为噪声底降了就收紧——换机器、换 GPU 渲染本来就有细微差别，
> 阈值要留跨机器的余量。

**CI**：`.github/workflows/ci.yml` 四道闸门——纯逻辑单测 / 全量构建 + 导入检查 + 冒烟 /
截图与预览图上传 / 长跑稳定性（仅报告）。Godot 与 Blender 锁版本并校验 sha256。

> 第一道闸门里还挂着两条**跨接缝**的自检：契约自检（键表与黄金向量）
> 和**主线对齐自检**（`tools/check_mainline_alignment.py`）。
> 后者把「主线收尾裁决 D2」变成退出码：文档里又冒出完整版专属的道具，
> 或者代码里的主线目标指向不存在的物品 / 场景对象，都直接失败。
> `tools/tests/` 里的测试也进 CI 了——它们之前从来没被跑过。
>
> 第一道闸门里还有一条**场景 parent 路径扫描**（`tools/scan_scene_parents.py`）。
> 它抓的是一类静默失效：Godot 的 `.tscn` 里 `parent="X"` 只解析场景根的**直接**子节点，
> 写成孙节点的话碰撞体会变成孤儿、区域触发器永远不触发，而且没有任何测试会变红。
>
> **音频**（[`docs/audio.md`](./docs/audio.md)）也有三道闸门，分工各不相同：
> 文件级 `tools/check_audio_assets.py`（素材在不在、循环开没开、响度对不对、一次性音的循环标志对不对）、
> 资源级 `game/tools/validate_audio.gd`（分区表与生成的资源对不对得上）、
> 运行时冒烟测试 `_test_audio` / `_test_sfx`（分区切换、天气、昼夜、空间音源定位、命中按材质发音）。
> 冒烟测试里音频的区域用例**走真实检测路径**——把玩家挪进触发器让 `Area3D` 自己报事件，
> 而不是伪造 `EventBus` 信号：伪造输入绕过了一半系统，区域检测坏掉时不会有任何测试变红。
> 生态区带来的声景也是同一套路子：`RegionSystem` 按玩家位置判断进区，
> 通过 `EventBus.region_changed` 告诉音频层换分区；区表与分区表之间的绑定由
> `tools/check_world_regions.py` 守着（指向的分区必须存在、每个分区都必须有人认领）。
>
> **世界事件**（[`docs/world-events.md`](./docs/world-events.md)）用的是同一套范式：
> 事件表 `events.json` 是唯一事实源 → 生成器产出 `.tres` → 文件级
> `tools/check_world_events.py` 与资源级 `game/tools/validate_world_events.gd` 读同一份表做校验，
> 运行时冒烟测试 `_test_world_event_table` 盯住管理器加载了什么、事件有没有表现。
> 任务链那边也归机器管：主线与支线**分开登记**，形状与目标可解析性都由
> `tools/check_mainline_alignment.py` 守着。
>
> **地标与资源点**（[`docs/world-regions.md`](./docs/world-regions.md) §10）也是这套范式：
> 地点表 `sites.json` 是唯一事实源 → 生成器产出 `.tres` → 文件级
> `tools/check_region_sites.py` 与资源级 `game/tools/validate_region_sites.gd` 读同一份表做校验，
> 运行时冒烟测试 `_test_fog_forest_sites` 盯住地点真的在世界里、真的能被走到、真的能被采。
> 这一道的闸门额外守着**外键闭环**：地点指向的区必须存在，
> 而且**位置必须落在那个区的 z 区间内**——
> 一条属于雾林却摆在松木林里的地点，玩家在雾林里永远找不到，而没有任何报错会响。
> 两道闸门都接进了 CI：文件级挂在 `python` job，资源级挂在 `verify` job——
> 闸门写好却不接进 CI，等于「让人以为这里一直有人看着」。
>
> **地点表有三种 kind**（地标 / 资源点 / 安全据点），每一种是一套**不同的行为**，
> 不是同一套行为的开关。互斥关系由闸门守着：
> 据点带 `item_id`、资源点带 `rest_prompt` 都是写错了。
> **新增一种 kind 的规矩**：要有确实不同的行为、要有显式必填字段、
> 要把互斥关系写进闸门——三样齐了才算数。
>
> **安全据点带出一条「世界事实」**：歇脚会记下**检查点**
> （`GameState.last_camp`，存的是据点 id 而不是坐标），
> 倒下后重生回到那里。默认出生点是**写死**的
> （`SpawnManager.DEFAULT_SPAWN_ID`），不靠「谁先注册谁当默认」——
> 注册顺序一变默认就变了，而「倒下后回哪儿」不该取决于场景加载顺序。

**长跑稳定性**（[`docs/performance-and-stability.md`](./docs/performance-and-stability.md)）：
`game/tests/soak_world.gd` 跑 60 分钟——先预热让世界加载完，
再让玩家在区块之间反复横跳并开合世界事件，测内存斜率、孤儿节点与帧时间；
`tools/perf_baseline.py` 按阈值与入库基线判定。

> **第一次跑满 60 分钟的结果**：逐周期峰值漂移 **0.009 MB/分钟**
> （123.6 → 124.3 MB，阈值 0.1，11 倍余量）、**孤儿节点 0**、
> 最差帧 P99 473 ms、瞬移 247 次、区块在 110～225 之间反复装卸。
> M4 退出条件里「连续运行 60 分钟无崩溃或严重内存增长」这条，
> 现在有工具能验了——`.\tools\build_windows.ps1 -PerfMinutes 60` 可以挂进发布构建。

> 它第一天上岗就查出一个**从来没生效过**的功能：Godot 的 `.tscn` 里
> `parent="CreekUpperRegion"` 写成了短路径，但它其实是根的孙节点
> （`ChunkedWorld/CreekUpperRegion`），碰撞体因此从未挂上——
> `creek_upper` 区域从来检测不到玩家，`night_bloom` 的自然触发条件**永远不可能成立**。
> 而冒烟测试是直接 emit 事件来绕过区域检测的，所以**它一直是绿的**。
>
> 它自己也被抓出一个毛病：**压测脚本自己把要测的路径盖住了**。
> 长跑每 15 秒强制开关一次世界事件，事件一直处于 ACTIVE，
> 管理器根本没有机会走「条件成立 → 自动开始」那条路——
> 那一轮 60 分钟里，**自然触发一次都没发生过**，
> 而旧日志里「自然开始」和「强制开始」长得一模一样，根本分不出来。
> 现在三处一起改：日志带上 `source`（`conditions` / `forced`）、
> 长跑分别统计两种开始次数、判定工具在「条件成立过却一次没触发」时直接判 FAIL。
> 冒烟测试也补了 `_test_natural_event_trigger`，这条进了 CI。
> 另跑一轮 `--event-seconds 0`（不强制开关）验证：真实世界里
> `night_bloom` **自然触发了 1 次**，区域碰撞检测、昼夜、天气全是真的。
>
> 内存漂移与孤儿节点是**机器无关的绝对阈值**，帧时间只跟同机基线比；
> 无头模式不判帧率——空渲染器测不出渲染性能。
>
> 它还查出了第三个问题：**帧时间基线会被「机器被占」污染**。
> 同一台机器、同一份脚本，GPU 空闲时 1080p 平均 16.6 ms（60 FPS），
> 而 `nvidia-smi` 显示 GPU 被别的程序占满（利用率 100%、显存 7.9/8.2 GB）时测出 31.5 ms。
> 现在基线文件里记着拍它时的**机器状态**，而且 GPU 被占时
> `perf_baseline.py --record` **直接拒绝写基线**（退出码 2）——
> 被污染的数字一旦钉成基线，后面每一轮都会被判成「劣化」。
> （顺带：机器上还留着两个 11/17、11/22 的卡死冒烟测试进程，各占 25~36% 单核。）

> 视觉回归**不在 CI 里当闸门**：基线是在 Windows + NVIDIA 上拍的，
> CI 是 Linux + 软件光栅化，像素不一样是必然的，拿它当闸门只会天天误报。
> CI 只出图并上传，像素比对留在本机（同一块卡拍出来的基线才有可比性）。
> 长跑在 CI 里同理：只跑 5 分钟短跑并上传结果。

详见 [`docs/development-plan.md`](./docs/development-plan.md)。

## 已知待裁决事项

主线收尾的互斥读法**已裁决**（`docs/game-design.md` §11 决策 D2）：

| | 垂直切片（M2/M3 交付） | 完整版（M5） |
|---|---|---|
| 收尾 | 营地无线电装保险丝 → 守林站（勘测三处地标 → 校准 → 取录音） | 山脊信号装置 → 禁区回应 → 解锁雾林道路 |

两种读法被判定为**前后两章**，不是互斥的两版：守林员录音里那句
「别再往雾里走，除非你带着三处地标的方向来」正好把垂直切片的收尾
接成完整版的前置条件。游戏内文本本来就铺好了这条线。

机器校验 `tools/check_mainline_alignment.py` 会拦住两类回退：
文档里又冒出垂直切片不该有的道具（山脊信号装置 / 燃料 / 无线电频率记录），
以及代码里的主线目标指向不存在的物品或场景对象。

**音轨来源**待裁决（[`docs/audio.md`](./docs/audio.md) §1）：自制 / 素材库 / AI 生成。
本轮按「程序化合成先顶上 + 音源接口可替换」实现——那是默认推进，不是裁决结论。
换成别的来源按 `docs/audio.md` §10 的四步走，脚本与分区资源都不用改。

除这一条外没有其它设计裁决待办（M2 的实测计时与「最低配置」档位是验收条件，不是设计裁决）。
