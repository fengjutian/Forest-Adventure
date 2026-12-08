# 环境声与音频

- 文档版本：V1.3
- 适用阶段：M4 内容替换与打磨
- 覆盖：环境声层与交互音效层的结构、音源来源、分区表、运行时行为、校验手段
- 对应的计划项：`development-plan.md` §7 第 12 项（B1 音频内容落地）
- 依据：`first-scene-design.md` §9.2（各场景的声音）、§12（声音帮助导航）；`technical-design.md` §4.1
- V1.1 变化：新增**交互音效层**（§2.2、§3.2、§5）——弓箭、命中分级、狼与守护者的叫声已落地；
  一次性音按**峰值**补偿，与分区表的 RMS 补偿是两条规则（§3.2）
- V1.2 变化：补上**脚步与落地**（§5.5）——先有脚步事件系统，再有按材质的脚步音；
  表面材质改成箭与脚步**共用一份事实源**（§5.5）
- V1.3 变化：补上**生态区专属声景**（§4.1、§6.1）——雾林有自己的底噪与异常声响，
  并把全局层压低；分区多了一条进入方式：**区表带过来的**（§4.1）

---

## 1. 现在是什么状态

一句话：**环境声层与交互音效层都已经能跑了；音轨的来源还没裁决。**

| 部分 | 状态 |
|---|---|
| 环境声播放器与接线（分区、天气、昼夜、交叉淡化、空间音源） | 已实现 |
| 环境声音轨素材（13 层程序化合成） | 已产出，可直接听 |
| 生态区专属声景（雾林：底噪 + 异常声响） | 已实现 |
| 交互音效运行时（声音池、循环通道、材质 → 音效映射） | 已实现 |
| 交互音效素材（21 条：弓 4 / 箭 1 / 命中 6 / 狼 3 / 守护者 2 / 脚步 5 / 落地 1） | 已产出，可直接听 |
| 脚步事件系统（步幅、落地、脚下材质） | 已实现 |
| 音源可替换的接口 | 已实现（换素材库不用改脚本） |
| 角色语音、音乐 | **没做**（见 §9） |
| 音轨来源（自制 / 素材库 / AI 生成） | **待裁决**（见 §10） |

环境声这一层此前是空转的：`world_audio.gd` 是个 22 行的空壳（硬切两个分区、没有子播放器、
没有任何调用方），音频框架整个没接上。先把环境声那条链路从头接通，再补上交互音效层。

---

## 2. 两套结构

仓库里现在有**两套**音频。它们的触发方式与生命周期完全不同，所以从根上分开——
混在一起迟早会出「一次性音开了循环，每 0.35 秒重播一次」这类事故。

| | 环境声 | 交互音效（一次性音） |
|---|---|---|
| 什么时候响 | 世界的状态：在哪、什么天气、什么时辰 | 发生的事：拉弦、松手、命中、狼嚎 |
| 响多久 | 循环，直到条件不成立 | 一次，响完就停 |
| 分区 | 有（`zones.json`） | 没有 |
| 混音表 | `game/resources/audio/zones/zones.json` | `game/resources/audio/sfx/sfx.json` |
| 资源类型 | `AudioLayer` / `AudioZone` | `AudioSfx` |
| 导入预设 | PCM + 开循环 | PCM；两条循环音开循环，其余**必须关掉** |
| 总线 | `Ambient` | `Sfx` |
| 运行时 | `game/scripts/world/world_audio.gd` | `game/autoload/sfx_player.gd`（autoload 名 `Sfx`） |
| 素材目录 | `game/assets/generated/audio/` | `game/assets/generated/audio/sfx/` |

### 2.1 环境声：三层结构

音频这件事拆成三层，每层都可以单独替换：

```text
音源层（文件）        分区层（声明）        运行时层（行为）
─────────────        ──────────────        ──────────────
game/assets/          game/resources/       game/scripts/
  generated/audio/      audio/zones/          audio/*.gd
  third_party/audio/      zones.json         scripts/world/world_audio.gd
       │                    │                      │
   manifest.json  ──指向──→  .tres  ──加载──→   AudioStreamPlayer3D
```

| 层 | 职责 | 换掉它要动什么 |
|---|---|---|
| **音源层** | 声音本身。13 个 WAV + `manifest.json`（响度、峰值、sha256） | 换文件 + 改 manifest 的一行 |
| **分区层** | 「哪一层在什么时候响、响多大」。`zones.json` 是唯一事实源，`.tres` 由脚本生成 | 改 `zones.json`，重跑生成器 |
| **运行时层** | 分区切换、条件求值、交叉淡化、空间音源定位 | 一般不动 |

**代码只管「哪层该响、响多大」，具体文件由资源指向。** 这就是「音源是可替换的一层」的意思——
换成素材库或 AI 生成的音轨时，替换文件与 manifest 里的 `file` 字段即可，脚本一行都不用改。

分区直接复用世界的 `LocationTrigger`（`location_id`），**不另加音频触发器**：
营地 / 溪谷上游 / 守林站 / 猎人营地遗址 各有一套 zone 资源，
玩家进没进这个区域，判定逻辑只有一份。

**但位置触发器只管「点」。** 雾林是一片林子，不是一个点——
它那套声景由**生态区**带过来（区表的 `audio_zone` 字段），
判定逻辑同样只有一份：`RegionSystem` 按玩家位置判断进区，
再通过 `EventBus.region_changed` 告诉音频层（§4.1）。

### 2.2 一次性音：三层结构

同样三层，只是中间的「分区层」换成了「混音表层」——一次性音没有分区，
它要声明的是「这条音效响多大、是不是从某个位置传来」：

```text
音源层（文件）        混音表层（声明）      运行时层（行为）
─────────────        ──────────────        ──────────────
game/assets/          game/resources/       game/autoload/
  generated/audio/      audio/sfx/            sfx_player.gd
       sfx/*.wav          sfx.json                │
       │                    │                    │
   manifest.json  ──指向──→  .tres  ──加载──→   Sfx.play(...)
   （oneshots 段）        （唯一的混音事实源）
```

| 层 | 职责 | 换掉它要动什么 |
|---|---|---|
| **音源层** | 声音本身。15 个 WAV + `manifest.json` 的 `oneshots` 段 | 换文件 + 改 manifest 的一行 |
| **混音表层** | 「这条音效响多大、是不是空间音源」。`sfx.json` 是唯一事实源，`.tres` 由脚本生成 | 改 `sfx.json`，重跑生成器 |
| **运行时层** | 声音池、循环通道、材质 → 音效映射 | 一般不动 |

---

## 3. 音轨从哪来

「音轨从哪来」还没裁决（自制 / 素材库 / AI 生成），所以先用**程序化合成**顶上。
理由是它确定性强、可复现、能进 CI，而且不占「素材库」这个还没决定的口子。

工具是 `tools/audio_synth.py`，产出在 `game/assets/generated/audio/`：

| 层 id | 合成内容 | 分区 | 条件 | 听感目标 |
|---|---|---|---|---|
| `wind_forest` | 林间风：低频轰鸣 + 阵风起伏 | 全局 | 常驻 | −18 dB |
| `pines` | 松针摩擦的沙沙声 | 全局 | 常驻 | −23 dB |
| `birds` | 稀疏的鸟啁啾 | 全局 | 白天 | −26 dB |
| `night_insects` | 高频虫鸣 | 全局 | 夜晚 | −24 dB |
| `rain` | 宽频雨声 + 雨滴 | 全局 | 下雨 | −16 dB |
| `creek` | 营地旁那条溪 | 全局 | 常驻，**空间音源** | −15 dB |
| `campfire` | 低频轰 + 噼啪 | 营地 | 常驻 | −20 dB |
| `generator` | 60 Hz 基频 + 谐波 | 营地 | 常驻 | −27 dB |
| `drips` | 雨檐滴水 | 营地 | 下雨 | −22 dB |
| `creek_upper` | 溪谷上游那段溪（音色与营地那条不同） | 溪谷上游 | 常驻，**空间音源** | −15 dB |
| `station_creak` | 守林站木结构吱呀 | 守林站 | 常驻 | −24 dB |
| `fog_drone` | 雾林底噪：厚重的低频涌动（95% 能量在 400 Hz 以下） | 雾林 | 常驻 | −19 dB |
| `fog_call` | 雾林里的异常声响：稀疏、闷住、听不出是什么的低频呼唤 | 雾林 | 常驻 | −26 dB |

「听感目标」是这一层**在混音里应该占的位置**（dB RMS）。素材本身响度差别很大
（营火 −31.45 dB、发电机 −8.56 dB，差了 23 dB），所以写进资源的 `volume_db`
会扣掉素材自身的响度：

```text
volume_db = artistic_db − manifest.rms_db
```

**响度补偿跟着 manifest 走**：换素材时只要更新 manifest 里的 `rms_db`，混音不用重调。
生成器（`build_audio_zones.gd`）算这个补偿，校验器（`validate_audio.gd`）核对这个补偿。

### 3.1 循环必须首尾相接

环境声是循环播的，循环点「咔」一下就会被玩家听见。两个地方保证它：

1. **合成时**：所有滤波都按**环形**做（频域相乘 = 周期卷积），调制频率取循环长度的整数分之一，
   随机瞬态允许跨过循环边界回绕。这样生成的波形在数学上就是周期的。
2. **校验时**：`check_audio_assets.py` 量接缝处的跳变，不得大于普通采样点之间跳变的 3 倍。

还有一条容易被忽略的：**导入预设必须是无损 PCM 且开循环**。
压成 QOA 之后实际播出来的波形就不是被检查过的那条，「接缝不咔」的结论就不成立了。
`check_audio_assets.py` 会挡住 `compress/mode != 0` 与 `edit/loop_mode = 1`。
运行时还有一层兜底（`world_audio.gd` 的 `_ensure_looping`），
换素材库的音轨时它的导入预设未必带循环标记。

### 3.2 一次性音的素材

同一条命令产出，落在 `manifest.json` 的 `oneshots` 段（清单 schema 升到 `audio-manifest/3`），
文件放在 `game/assets/generated/audio/sfx/`：

| id | 合成内容 | 触发 | 循环 | 空间 |
|---|---|---|---|---|
| `bow_draw` | 拉弓时弦的张力 | 蓄力中，音高随蓄力 0.8 → 1.3 | 是 | 否 |
| `bow_release` | 松手 | 发射瞬间 | 否 | 否 |
| `bow_drop` | 脱手 | 举弓超时脱手 | 否 | 否 |
| `arrow_whoosh` | 箭矢破空 | 飞行中，音高随速度 0.75 → 1.35，位置跟着箭走 | 是 | 是 |
| `hit_soil` | 命中泥土 | 箭命中 | 否 | 是 |
| `hit_wood` | 命中木头 | 箭命中 | 否 | 是 |
| `hit_stone` | 命中石头 | 箭命中 | 否 | 是 |
| `hit_metal` | 命中金属 | 箭命中 | 否 | 是 |
| `hit_water` | 命中水面 | 箭命中 | 否 | 是 |
| `hit_enemy` | 命中敌人 | 箭命中 | 否 | 是 |
| `wolf_howl` | 狼嚎 | 狼察觉玩家 | 否 | 是 |
| `wolf_hurt` | 狼受击 | 受伤 | 否 | 是 |
| `wolf_death` | 狼死亡 | 死亡 | 否 | 是 |
| `guardian_hurt` | 守护者受击 | 受伤 | 否 | 是 |
| `guardian_death` | 守护者死亡 | 死亡 | 否 | 是 |
| `step_soil` | 踩在泥土/草地上 | 走路，脚步 | 否 | 否 |
| `step_wood` | 踩在木板上 | 走路，脚步 | 否 | 否 |
| `step_stone` | 踩在石头上 | 走路，脚步 | 否 | 否 |
| `step_metal` | 踩在金属上 | 走路，脚步 | 否 | 否 |
| `step_water` | 踩进水里 | 走路，脚步 | 否 | 否 |
| `land_thud` | 落地 | 从半空落下来 | 否 | 否 |

**一次性音按峰值补偿，不按 RMS**——这是它与环境声最要紧的一条区别：

```text
volume_db = artistic_db − 20·log10(manifest.peak)
```

理由：短促音效的响度是**按峰值**听的。按 RMS 补偿的话，一条咔嗒声（RMS 很低）
会被推到削顶，那一下就是「咔」。峰值补偿自带纠正性质（峰值就是 0 dBFS 的那一下），
不会过冲。

**两条规则并存不是自相矛盾**：分区表管的是持续性的环境声（该按 RMS 量），
音效表管的是短促的事件声（该按峰值量）。两份表各自声明自己的规则，
生成器与校验器分别按各自的规则核对（§8）。

一次性音里只有 `bow_draw` 与 `arrow_whoosh` 是循环的，**其余的必须关掉循环**——
「弓松手」每 0.35 秒重播一次听着就是机关枪。校验器会挡住这件事（§8）。

---

## 4. 分区表

> 本节只管**环境声**。一次性音没有分区，它的混音表见 §5.1。

`game/resources/audio/zones/zones.json` 是**唯一事实源**：
生成器读它写 `.tres`，校验器读它做一致性校验。两边读同一份文件，混音表不会各说各话。

```json
{
  "zone_id": "camp",
  "global_gain_db": -4.0,
  "layers": [
    {"id": "campfire", "artistic_db": -20.0},
    {"id": "generator", "artistic_db": -27.0},
    {"id": "drips", "artistic_db": -22.0, "condition": "rain"}
  ]
}
```

| 字段 | 含义 |
|---|---|
| `zone_id` | 分区 id。两种进入方式都靠它当键（见 §4.1） |
| `global_gain_db` | 本区对**全局层**的压低量（dB）。多个区域同时生效时取压得最狠的那个 |
| `layers[].id` | 层 id，必须在音频 manifest 里有同名素材 |
| `layers[].artistic_db` | 这一层在混音里的目标响度（dB RMS） |
| `layers[].condition` | `""` 常驻 / `rain` / `night` / `day` / `fog` |
| `layers[].spatial` | 空间音源（用 `AudioStreamPlayer3D` 播，随距离衰减） |
| `layers[].position_from_group` | 空间音源的位置从哪个分组解析（取第一个节点的世界坐标） |
| `layers[].max_distance` / `unit_size` | 空间音源的可听距离与衰减尺度 |

**全局层**（风、松针、林鸟、夜虫、雨、溪水）任何时候都在，
具体区域用 `global_gain_db` 把它们压低——营地里风声该小一点（人造声音多），
森林里该大一点。这是 `first-scene-design.md` §9.2 的要求。

| 分区 | `global_gain_db` | 理由 |
|---|---|---|
| `global` | 0 | 基准 |
| `camp` | −4 | 营地里风声小一点 |
| `creek_upper` | −2 | 溪谷里水声大一点，风小一点 |
| `ranger_station` | −3 | 木结构里风声闷一点 |
| `ranger_camp` | −2 | 遗址空旷，风声略收 |
| `fog_forest` | −6 | 雾林里风声该闷一点——雾把高频吃掉，只剩低频在动 |

> `ranger_camp` 没有专属层——这一条也写进表里，是为了让「这个区域只有压低、没有自己的声音」成为**声明**，
> 而不是「忘了配」。

### 4.1 分区有两条进入方式

分区不是只有一种激活途径。一条层只要满足**任意一条**就在响：

| 途径 | 谁告诉它 | 例子 |
|---|---|---|
| **位置触发器** | `EventBus.location_entered` / `location_exited`（`location_id` 与 `zone_id` 同名） | 营地、溪谷上游、守林站、猎人营地遗址 |
| **生态区带来的** | `EventBus.region_changed` → 区表的 `audio_zone` 字段 | 雾林 |

第二条是给**整片区域**用的：雾林有一片林子那么大，它不是一个「点」，
没有触发器可以挂。所以由生态区系统（`RegionSystem`）按玩家位置判断进区，
再把这一区带的 `audio_zone` 交给音频层。

```json
// game/resources/regions/regions.json
{
  "id": "fog_forest",
  "display_name": "雾林",
  "audio_zone": "fog_forest"   // ← 外键：指向 zones.json 里的某个分区
}
```

**绑定关系由区表那个字段决定，不是「区 id 与 zone id 同名」。**
两者同名只是当前恰好一致；区表写什么就绑什么。

这条绑定有两道闸门守着（§8）：

- 区指向的分区**必须存在**（`tools/check_world_regions.py`）——
  否则这一区的声景永远是静音的，而区表看起来一切正常；
- 音频分区表里的每个分区**都必须有主**（某个区的 `audio_zone`
  或某个 `location trigger`）——否则做了一份声景却没人激活它。

还有一条细则：**生态区分区里不能有「没有定位来源」的空间音源**。
位置分区有触发器当锚点，生态区分区没有——那种声音会钉在世界原点。

---

## 5. 一次性音与 Sfx 运行时

### 5.1 音效表

`game/resources/audio/sfx/sfx.json` 是交互音效的**唯一事实源**，
和分区表一个套路：生成器读它写 `.tres`，校验器读它做一致性校验。

```json
{
  "id": "hit_wood",
  "artistic_db": -12.0,
  "spatial": true,
  "max_distance": 45.0,
  "pitch_variation": 0.08
}
```

| 字段 | 含义 |
|---|---|
| `id` | 音效 id，必须在 manifest 的 `oneshots` 段里有同名素材 |
| `artistic_db` | 这条音效在混音里的目标电平（dB，按峰值） |
| `spatial` | 空间音源：声音从命中/发声的位置传来。玩家自己的声音（拉弦、松手）不该是空间的 |
| `max_distance` | 空间音源的可听距离（米） |
| `pitch_variation` | 随机音高浮动（比例）。0.08 = ±8%——连打十箭音色一模一样听着像机关枪 |
| `volume_variation` | 随机音量浮动（比例） |

### 5.2 资源与峰值补偿

`game/tools/build_audio_sfx.gd` 读 `sfx.json` + manifest 的 `oneshots` 段，
生成 `game/resources/audio/sfx/*.tres`（`AudioSfx` 资源）。

**资源不手写**：typed array 的写法很挑，写错了 Godot 只报一句「资源找不到」。
所以资源由脚本生成再入库，直接改 `.tres` 会被下次重跑覆盖回去。
表里没有的旧资源会被脚本删掉——留着它等于运行时照样加载，而表里已经没人知道它的存在。

补偿按 §3.2 的公式算（`artistic_db − 20·log10(peak)`），算完写进 `AudioSfx.volume_db`。
`validate_audio.gd` 会核对这个补偿跟 manifest 里的峰值对不对得上。

### 5.3 运行时：`Sfx`

触发音效的地方到处都是：弓（拉弦、松弦）、箭（破空、命中）、
狼（嚎叫、受击、死亡）。它们互相不认识，也不该互相认识。
所以音效服务做成 **autoload**（`game/autoload/sfx_player.gd`，autoload 名 `Sfx`），
任何脚本一句 `Sfx.play(...)` 就能发声，不用到处找节点、也不用判空。

| 能力 | API | 说明 |
|---|---|---|
| 播一条 | `Sfx.play(sfx_id, volume_scale, pitch)` | 贴着耳朵播（玩家自己的声音） |
| 从某处播 | `Sfx.play_at(sfx_id, position, ...)` | 空间音源：命中音从命中点传来，不是从玩家耳边 |
| 起循环通道 | `Sfx.start_loop(channel, sfx_id)` / `start_loop_at(...)` | 通道**带名字** |
| 改循环 | `Sfx.set_loop_pitch(channel, pitch)` / `set_loop_position(channel, pos)` | 拉弦升调、箭飞时位置跟着动 |
| 停循环 | `Sfx.stop_loop(channel)` | |
| 查询 | `Sfx.has(id)` / `get_sfx(id)` / `bank_size()` / `is_looping(channel)` / `last_played_id()` | 后两个是给测试断言用的 |

**循环通道为什么带名字**：同一时刻可能有好几支箭在飞，每支箭都要有自己的破空声，
共用一个循环播放器的话后一支会把前一支顶掉。弓弦声与每支箭各占一个通道。

**运行时纠正循环标志**：换素材库的音轨时，它的导入预设未必带对循环标记。
所以播放前 `_prepare()` 会按 `AudioSfx.loop` 再纠正一次——
循环音确保真的循环，一次性音确保真的不循环（否则「弓松手」会一直重复）。

**混音**：一次性音走独立的 `Sfx` 总线（运行时建，与环境声的 `Ambient` 分开），
主音量照旧走总线 0。将来要压低交互音时有地方下手。

### 5.4 谁在触发它

| 触发点 | 行为 |
|---|---|
| `game/scripts/gameplay/bow.gd` | 拉弓起 `bow_draw` 循环（音高随蓄力 0.8 → 1.3），松手播 `bow_release`，脱手播 `bow_drop`，三者都停掉循环通道 |
| `game/scripts/combat/arrow_projectile.gd` | 每支箭一个循环通道 `arrow_<serial>`，破空音高随速度（0.75 → 1.35）、位置跟随箭；命中或入水时停声 |
| `game/scripts/combat/enemy_base.gd` | `_set_state` 进 SUSPICIOUS 时叫一声；`apply_damage` 受伤叫；`_die` 死叫。三个 id 都是**可覆盖的钩子**（`alert_sfx_id()` / `hurt_sfx_id()` / `death_sfx_id()`） |
| `game/scripts/combat/wolf_enemy.gd` | 覆盖成 `wolf_howl` / `wolf_hurt` / `wolf_death` |
| `game/scripts/combat/guardian_enemy.gd` | 覆盖成（无嚎叫）/ `guardian_hurt` / `guardian_death` |
| `game/scripts/gameplay/player.gd` | 走够一个步幅发一次脚步；落地发一次落地。材质由脚下的射线读出（见 §5.5） |

**狼嚎绑在「察觉玩家」那一刻**（进入 SUSPICIOUS）：嚎叫是给玩家的信号，
比头顶冒一个感叹号有用。

**守护者不嚎叫**：`alert_sfx_id()` 显式返回空并写明理由（「它是晶体」），
让「为什么不叫」成为**明示的决定**，而不是「忘了加」。

**命中音按材质分级**：`EventBus.arrow_impact(surface, position)` 带命中点发出来，
音频层的 `SURFACE_SFX` 表把材质映射到音效 id（`soil/wood/stone/metal/water/enemy`）。
映射放在**音频层**而不是游戏逻辑里——游戏逻辑只知道「箭打中了木头」，
「木头该响什么声音」是混音的事。

### 5.5 脚步与落地

脚步这一层之前是**没有事件源**的：`Player.footstep_detector`（RayCast3D）接了线，
但仓库里没有任何东西发「踩了一步」——没有事件就没有订阅者，
「按地表材质」也就无从谈起。所以这一步是先补事件系统，再补音效。

#### 谁在发事件

| 事件 | 参数 | 什么时候发 |
|---|---|---|
| `EventBus.player_footstep` | 表面材质、位置、力度 0~1 | 走够一个步幅 |
| `EventBus.player_landed` | 表面材质、位置、冲击 0~1 | 从半空落到地上 |

**「什么时候算一步」由玩家决定，不由音频层决定**：
玩家按**走过的距离**累积，跨过一个步幅（2.0 m）就发一次。
音频层只管「这一步听起来该是什么声音」。

**为什么按距离而不是按时间**：按时间的话，蹲行和冲刺的步频一样，
听着像滑步。按距离则步长固定、步频跟着速度走——

| 状态 | 速度 | 步频 |
|---|---|---|
| 蹲行 | 2.2 m/s | 1.1 步/秒 |
| 走路 | 4.5 m/s | 2.25 步/秒 |
| 冲刺 | 7.0 m/s | 3.5 步/秒 |

（**步幅不是按真人 0.7 m 定的**：本项目的走路速度是真人步行的三倍多，
照搬真人步幅的话脚步会变成机关枪。这里定的是**节奏**，不是步长。）

**力度跟着速度走**：按冲刺速度归一，走路 0.64、冲刺 1.0、蹲行 0.31——
蹲着走自然就比走着轻，不用额外的特判。

**传送与重生不算走路**：一次移动超过 4 m 就当传送，
凭空一声「咔」只会让人以为踩到了什么。

#### 脚下是什么材质

`FootstepDetector` 那条向下的射线打到碰撞体，读它的 `arrow_surface` 元数据。

**箭与脚步共用这一份事实源**（`game/scripts/world/surface_type.gd`）：
地面上是什么材质只声明一次。两边各写一套判定的话，
「木头」迟早在一边是 `wood`、另一边是 `timber`。

> 元数据键名沿用 `arrow_surface`：它已经入库，闸门
> （`tools/check_arrow_surfaces.py`）也在读它。改名要连带动那个闸门和一堆场景，
> 而改名并不带来任何功能上的好处——**这是个已知的命名 wart，不是设计**。

射线打不到东西时按泥土算（地形就是泥土）。

#### 声音

| 材质 | 音效 | 备注 |
|---|---|---|
| `soil` | `step_soil` | 闷闷的沙沙 |
| `wood` | `step_wood` | 空心的咚 |
| `stone` | `step_stone` | 硬而脆的嗒 |
| `metal` | `step_metal` | 带余响的金属响 |
| `water` | `step_water` | 溅水 |
| 落地（不分材质） | `land_thud` | 身体砸下去的一声闷响 |

**脚步与落地都不走空间音源**：它们是玩家**自己**的声音。
空间音源会让脚步声随离玩家的距离衰减，而它本来就来自脚下。

**落地不分材质**：落地是整个身体砸下去，材质那点差别被冲击声盖住了，
硬要分只会多出一堆没人听得出的音效。

---

## 6. 环境声的运行时行为

`game/scripts/world/world_audio.gd` 的职责只有一句话：**决定哪一层该响、响多大、什么时候交叉淡化**。

### 6.1 谁在驱动它

| 驱动 | 来源 | 说明 |
|---|---|---|
| 分区（位置） | `EventBus.location_entered` / `location_exited` | 直接复用世界的区域触发器 |
| 分区（生态区） | `EventBus.region_changed` | 由 `RegionSystem` 转发；区表的 `audio_zone` 指到哪个分区就换哪一套（§4.1） |
| 天气 | `EventBus.weather_changed` | `clear` / `cloudy` / `rain` / `fog` |
| 昼夜 | `GameState.time_of_day_minutes` | 夜晚 = 21:00 → 04:00（跨零点） |
| 主音量 | `SettingsManager` → 总线 0 | 存档里的音量，启动时就生效 |

### 6.2 交叉淡化

- 速度：8 dB/秒。太小心听得出「切」的那一下，太大会糊在一起。
- 静音门限：−60 dB（线性域 0.001，耳朵听不见）。淡到那儿就停掉播放器，不空转。
- 起停与渐变**分开判**：渐变结束的那一帧也要管起停，否则「音量恰好等于目标」的时刻会漏掉启停。

### 6.3 空间音源

溪水声是空间音源，它同时是**导航线索**——玩家靠水声判断哪边是溪流
（`first-scene-design.md` §12：「理解溪水声、道路和地标可以帮助导航」）。

位置**不写死坐标**：

- `creek` 从 `creek_water` 分组解析（溪流水面自己登记进这个分组）；
- `creek_upper` 用本区的 `LocationTrigger` 位置。

场景挪位置，声音跟着走。

解析时机是「**第一次真正要响的时候**」——那时世界场景一定已经加载完了
（启动早期解析会拿到空场景）。

### 6.4 总线

运行时建一条 `Ambient` 总线（给环境声专用），一条 `Sfx` 总线（给交互音效专用）。
将来要压低环境声（对话、无线电）时有地方下手。主音量走总线 0。

---

## 7. 怎么跑

```powershell
# 合成音轨（改了合成函数才需要重跑；结果逐字节可复现）
python tools\audio_synth.py

# 只重建清单（音轨没变、只是改了 manifest 结构时用）
python tools\audio_synth.py --manifest-only

# 校验清单与文件（sha256 + 循环接缝）
python tools\audio_synth.py --check

# **先导入一次**：新合成的 wav 还没有 .import 文件，
# 预设修正脚本改的就是 .import 里的 [params]
& $env:GODOT_EXE --headless --path game --import

# 修正导入预设（PCM 无损；循环音开循环、一次性音关循环）
python tools\fix_audio_import_presets.py

# **再导入一次**：.sample 要按改过的预设重新生成
& $env:GODOT_EXE --headless --path game --import

# 生成 / 重建分区资源
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_zones.gd

# 生成 / 重建音效资源
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_sfx.gd

# 两道音频校验
python tools\check_audio_assets.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_audio.gd

# 冒烟测试（音频接线在里头）
& $env:GODOT_EXE --headless --path game res://tests/test_smoke.tscn
```

> **顺序不能颠倒**：预设修正脚本改的是 `.import` 文件里的 `[params]`，
> 没有 `.import` 它就报「先跑一次 godot --import」；
> 而改完预设必须**再导入一次**，`.sample` 才会按新预设生成。
> 少了第二次导入，播出来的波形就不是校验器量过的那条。

---

## 8. 三道校验

每一道抓的是**不同的失败模式**，缺一道就有一类问题会静悄悄过去。

| 校验 | 位置 | 抓什么 | 何时跑 |
|---|---|---|---|
| 文件级 | `tools/check_audio_assets.py` | 素材不在了 / 被换过 / 接缝会咔 / 循环被关了 / 用了有损压缩 / 分区引用了不存在的层 / 素材没人用 / 同一个层 id 被两个分区声明 / **一次性音缺素材 / 音效表引用不存在的素材 / 一次性音没关循环 / 音效资源缺失或多余** | CI（python job） |
| 文件级（区域） | `tools/check_world_regions.py` | **区指向的音频分区不存在 / 音频分区没人认领 / 区把全局分区当专属声景 / 生态区分区里有没锚点的空间音源**（§4.1） | CI（python job） |
| 资源级 | `game/tools/validate_audio.gd` | 分区表与生成的 `.tres` 对不上 / 响度补偿没跟上素材 / 素材的循环区间不对 / 目录里有表外的残留 `.tres` / **音效表与音效资源对不上 / 一次性音的峰值补偿算错** | CI（verify job，导入之后） |
| 资源级（区域） | `game/tools/validate_world_regions.gd` | **区的专属声景分区加载不出来 / 一层都没有 / 某层没有音源 / 层的 zone_id 不是这个分区** | CI（verify job） |
| 运行时 | `game/tests/test_smoke.gd` 的 `_test_audio` / `_test_sfx` / `_test_footsteps` / `_test_fog_forest_soundscape` | 每一层有没有素材 / 在不在循环 / 分区切换 / 天气 / 昼夜 / 空间音源定位 / 交叉淡化 / 主音量 / **音效库完整 / 命中按材质发音 / 循环通道起停 / 弓与敌人的接线 / 走起来有脚步声且按材质发音 / 落地有声 / 脚步数与步幅对得上 / 走进雾林会换成雾林那套声景并压低全局层** | CI（verify job） |

三道都配了**负例**：把该坏的东西弄坏，断言它确实被报出来。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查和「检查器有效」看起来一模一样。

`check_audio_assets.py` 的负例在 `tools/tests/test_check_audio_assets.py`，
**每条检查都有对应的负例**（新增检查时必须同时加负例，否则那条检查等于没写）。

### 8.1 区域这一段为什么走真实检测路径

冒烟测试里，音频的区域用例**不伪造 `EventBus.location_entered.emit(...)`**，
而是靠把玩家挪进 / 挪出触发器，让 `Area3D` 自己报事件。

理由是上轮查出来的那个坑：`creek_upper` 的碰撞体曾经就没挂上，
那个区域**从来没生效过**，而伪造信号的用例一直是绿的——
伪造输入绕过了一半系统（`docs/performance-and-stability.md` §7.1）。

所以现在的做法是：

- 玩家出生就在营地的触发器里 → 「进了营地」这件事本身就是真的检测出来的；
- 把玩家挪到触发器盒子外面 → 「出了营地」也是真的；
- 另外逐个检查**每个区域触发器都挂了可用的碰撞体**（没有碰撞体的 `Area3D` 永远不会触发）。

**生态区带来的声景也是走真实路径**：把玩家挪进雾林，
让区域系统自己判断进区、自己转发 `EventBus.region_changed`，
音频层自己换分区（`_test_fog_forest_soundscape`）。

伪造信号测出来的是「我发个信号，监听者会不会动」，
不是「玩家走进雾林，雾林的声音真的会响起来」——后者才是玩家遇到的事。

> 那段测试里把区域系统的**能见度过渡速度**临时拉满了：
> 420 m → 70 m 要走将近 4 秒，那段动画与声景无关，
> 却会把「上限还没退干净」的状态漏给后面的断言。

### 8.2 一次性音的接缝只查循环的那两条

`bow_draw` 与 `arrow_whoosh` 是循环的，接缝会「咔」，必须查。
其余一次性音**本来就要停**，首尾硬切是它正常结束的样子——查它只会制造误报。
校验器按清单里的 `loop` 标记决定查不查，这条性质也有负例守着。

---

## 9. 已知限制

按重要性排：

1. **音轨来源未裁决。** 程序化合成是「先顶上」，不是结论。
   换素材库时按 §10 走，接口是通的。
2. **脚步只认「脚下那块碰撞体」。** 溪流平时**没有碰撞体**（箭打过去也是落在河床上），
   只有涨水的涉水点才有，所以水声脚步实际上很少触发；
   草地与泥土也是同一条音——地形统一按泥土算。
   材质表是手写的（`SfxPlayer.FOOTSTEP_SFX`），新增材质必须同时改表。
3. **一次性音的响度补偿依赖 manifest 的 `peak` 字段。**
   峰值补偿比 RMS 安全（不会推爆），但也意味着**不同素材之间的响度一致性更弱**——
   换素材库音轨时必须重跑 `--add` 让它重算峰值，否则补偿还按旧峰值算。
4. **循环只有 8 秒**（环境声）。鸟叫和雨声每 8 秒重复一次，仔细听能听出来。
   换成素材库音轨时建议 30 秒以上（代价是仓库体积）。
5. **空间音源没有遮挡。** 隔着树林听水声不会变闷，只有距离衰减。
6. **响度用的不是 LUFS。** 环境声按 RMS 补偿、一次性音按**峰值**补偿——
   两者都不是 LUFS。对持续性的环境声 RMS 够用；对短促的音效，按峰值比按 RMS 更贴近听感（§3.2）。
7. **命中与踩踏的材质映射都是手写表**（`SfxPlayer.SURFACE_SFX` / `FOOTSTEP_SFX`）。
   新增一种可命中的材质时，**必须同时改表**，否则命中没有声音。
   这是刻意的：不想靠字符串猜测音效该是什么。
8. **表面材质的元数据键名还叫 `arrow_surface`**，尽管箭与脚步都在用（§5.5）。
   这是个**已知的命名 wart**，不是设计；改名要连带动那个闸门和一堆场景。
9. **仓库体积增加约 10.0 MB**（环境声 13 × 8 秒 + 一次性音 21 条，44.1 kHz 单声道 16 bit）。
10. **两条音频总线都是运行时建的**（`Ambient` / `Sfx`），没有落成 `default_bus_layout.tres`。
   好处是不用动总线布局；代价是编辑器里看不到这两条总线。
11. **角色语音与音乐还没有。** 狼嚎与守护者的叫声是**战斗语音**，
   不是对白系统——那需要文本、字幕与说话人调度，是另一件事。
12. **只有雾林有专属声景。** 松木林那一区的 `audio_zone` 是**空**的——
    它用的是全局层（风、松针、林鸟）。这是**声明**，不是「忘了配」：
    松木林是玩家待得最久的地方，它的声音就该是「林子本身」。
    别的区以后要加专属声景，照雾林这一套接线即可
    （区表加 `audio_zone` 字段 + 分区表加一个分区 + 两道闸门会替你盯着）。

---

## 10. 换成素材库的音轨

四步：

```powershell
# 1. 把音轨放进素材库目录（16-bit PCM 单声道）
#    game/assets/third_party/audio/creek_ambience.wav

# 2. 登记进清单：自动算出响度、峰值、时长与 sha256
python tools\audio_synth.py --add game\assets\third_party\audio\creek_ambience.wav --id creek

# 3. 在 game/resources/audio/zones/zones.json 里让某一层指向它
#    （layers[].id 改成新登记的 id）

# 4. 重跑生成器 + 两道校验
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_zones.gd
python tools\check_audio_assets.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_audio.gd
```

`--add` **不替用户改素材**，只把它的「体检数据」记进清单。
换素材库时最常见的两个坑：

- **忘了更新清单** → sha256 对不上，`check_audio_assets.py` 会拦下。
- **换了素材但没重跑生成器** → 响度补偿还按旧素材算，混音会跑偏，
  `validate_audio.gd` 会拦下。

素材文件必须放在 `game/assets/` 下面（清单里的路径是相对它的），
否则 `--add` 会直接报错，而不是写一个指向仓库外的路径进去。

### 10.1 换成一次性音素材

交互音效走同一个登记口，多两个开关：

```powershell
# 一次性音（不进环境声的 layers，进 oneshots 段）
python tools\audio_synth.py --add game\assets\third_party\audio\bow_release.wav \
    --id bow_release --oneshot

# 要循环的一次性音（拉弦、破空这种）
python tools\audio_synth.py --add game\assets\third_party\audio\bow_draw.wav \
    --id bow_draw --oneshot --loop
```

然后**跑一次 `fix_audio_import_presets.py`**——素材库带来的 `.import` 预设未必对：
一次性音必须关掉循环（否则一直重复），要循环的那两条必须开循环，
两者的压缩都必须是 PCM 无损。最后重跑 `build_audio_sfx.gd` 生成资源，
并把新 id 写进 `sfx.json`（不写进去的话校验器会报「清单里有、但音效表里没有」）。

---

## 11. 目录索引

| 路径 | 内容 |
|---|---|
| `tools/audio_synth.py` | 音轨合成、清单维护、`--check`、`--add`、`--oneshot`、`--loop` |
| `tools/fix_audio_import_presets.py` | 按清单修正导入预设（PCM 无损 / 循环音开循环 / 一次性音关循环） |
| `game/assets/generated/audio/` | 13 个环境声音轨 + `manifest.json` |
| `game/assets/generated/audio/sfx/` | 21 个一次性音轨 |
| `game/resources/audio/zones/zones.json` | 分区表（唯一事实源） |
| `game/resources/audio/zones/*.tres` | 生成的分区资源（入库） |
| `game/resources/audio/sfx/sfx.json` | 音效混音表（唯一事实源） |
| `game/resources/audio/sfx/*.tres` | 生成的音效资源（入库） |
| `game/scripts/audio/audio_layer.gd` | 一条环境声层的声明（Resource） |
| `game/scripts/audio/audio_zone.gd` | 一个分区的声明（Resource） |
| `game/scripts/audio/audio_channel.gd` | 一条正在播放的层（运行时状态） |
| `game/scripts/audio/audio_sfx.gd` | 一条交互音效的声明（Resource） |
| `game/scripts/world/world_audio.gd` | 运行时：分区 × 条件 × 交叉淡化 |
| `game/scripts/world/surface_type.gd` | 表面材质的事实源（箭与脚步共用同一份元数据） |
| `game/scripts/gameplay/player.gd` | 脚步事件源：步幅累积、落地、脚下材质 |
| `game/autoload/sfx_player.gd` | 运行时：声音池 × 循环通道 × 材质映射 |
| `game/tools/build_audio_zones.gd` | 分区资源生成器 |
| `game/tools/build_audio_sfx.gd` | 音效资源生成器 |
| `game/tools/validate_audio.gd` | 资源级一致性校验 |
| `tools/check_audio_assets.py` | 文件级一致性校验 |
| `tools/tests/test_check_audio_assets.py` | 校验器的负例测试 |
