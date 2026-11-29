# 环境声与音频

- 文档版本：V1.0
- 适用阶段：M4 内容替换与打磨
- 覆盖：环境声层的结构、音源来源、分区表、运行时行为、校验手段
- 对应的计划项：`development-plan.md` §7 第 12 项（B1 音频内容落地）
- 依据：`first-scene-design.md` §9.2（各场景的声音）、§12（声音帮助导航）；`technical-design.md` §4.1

---

## 1. 现在是什么状态

一句话：**环境声层已经能跑了；音轨的来源还没裁决。**

| 部分 | 状态 |
|---|---|
| 播放器与接线（分区、天气、昼夜、交叉淡化、空间音源） | 已实现 |
| 音轨素材（11 层程序化合成） | 已产出，可直接听 |
| 音源可替换的接口 | 已实现（换素材库不用改脚本） |
| 交互音效、角色语音、音乐 | **没做** |
| 音轨来源（自制 / 素材库 / AI 生成） | **待裁决**（见 §8） |

此前仓库里一条音轨都没有，`world_audio.gd` 是个 22 行的空壳（硬切两个分区、没有子播放器、没有任何调用方），
音频框架整个是空转的。本轮把这条链路从头接通了。

---

## 2. 三层结构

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
| **音源层** | 声音本身。11 个 WAV + `manifest.json`（响度、峰值、sha256） | 换文件 + 改 manifest 的一行 |
| **分区层** | 「哪一层在什么时候响、响多大」。`zones.json` 是唯一事实源，`.tres` 由脚本生成 | 改 `zones.json`，重跑生成器 |
| **运行时层** | 分区切换、条件求值、交叉淡化、空间音源定位 | 一般不动 |

**代码只管「哪层该响、响多大」，具体文件由资源指向。** 这就是「音源是可替换的一层」的意思——
换成素材库或 AI 生成的音轨时，替换文件与 manifest 里的 `file` 字段即可，脚本一行都不用改。

分区直接复用世界的 `LocationTrigger`（`location_id`），**不另加音频触发器**：
营地 / 溪谷上游 / 守林站 / 猎人营地遗址 各有一套 zone 资源，
玩家进没进这个区域，判定逻辑只有一份。

---

## 3. 音轨从哪来

「音轨从哪来」还没裁决（自制 / 素材库 / AI 生成），所以本轮先用**程序化合成**顶上。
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

---

## 4. 分区表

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
| `zone_id` | 对应世界的 `location_id` |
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

> `ranger_camp` 没有专属层——这一条也写进表里，是为了让「这个区域只有压低、没有自己的声音」成为**声明**，
> 而不是「忘了配」。

---

## 5. 运行时行为

`game/scripts/world/world_audio.gd` 的职责只有一句话：**决定哪一层该响、响多大、什么时候交叉淡化**。

### 5.1 谁在驱动它

| 驱动 | 来源 | 说明 |
|---|---|---|
| 分区 | `EventBus.location_entered` / `location_exited` | 直接复用世界的区域触发器 |
| 天气 | `EventBus.weather_changed` | `clear` / `cloudy` / `rain` / `fog` |
| 昼夜 | `GameState.time_of_day_minutes` | 夜晚 = 21:00 → 04:00（跨零点） |
| 主音量 | `SettingsManager` → 总线 0 | 存档里的音量，启动时就生效 |

### 5.2 交叉淡化

- 速度：8 dB/秒。太小心听得出「切」的那一下，太大会糊在一起。
- 静音门限：−60 dB（线性域 0.001，耳朵听不见）。淡到那儿就停掉播放器，不空转。
- 起停与渐变**分开判**：渐变结束的那一帧也要管起停，否则「音量恰好等于目标」的时刻会漏掉启停。

### 5.3 空间音源

溪水声是空间音源，它同时是**导航线索**——玩家靠水声判断哪边是溪流
（`first-scene-design.md` §12：「理解溪水声、道路和地标可以帮助导航」）。

位置**不写死坐标**：

- `creek` 从 `creek_water` 分组解析（溪流水面自己登记进这个分组）；
- `creek_upper` 用本区的 `LocationTrigger` 位置。

场景挪位置，声音跟着走。

解析时机是「**第一次真正要响的时候**」——那时世界场景一定已经加载完了
（启动早期解析会拿到空场景）。

### 5.4 总线

运行时建一条 `Ambient` 总线（给环境声专用）。
将来要压低环境声（对话、无线电）时有地方下手。主音量走总线 0。

---

## 6. 怎么跑

```powershell
# 合成音轨（改了合成函数才需要重跑；结果逐字节可复现）
python tools\audio_synth.py

# 只重建清单（音轨没变、只是改了 manifest 结构时用）
python tools\audio_synth.py --manifest-only

# 校验清单与文件（sha256 + 循环接缝）
python tools\audio_synth.py --check

# 生成 / 重建分区资源
& $env:GODOT_EXE --headless --path game --import
& $env:GODOT_EXE --headless --path game --script res://tools/build_audio_zones.gd

# 两道音频校验
python tools\check_audio_assets.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_audio.gd

# 冒烟测试（音频接线在里头）
& $env:GODOT_EXE --headless --path game res://tests/test_smoke.tscn
```

---

## 7. 三道校验

每一道抓的是**不同的失败模式**，缺一道就有一类问题会静悄悄过去。

| 校验 | 位置 | 抓什么 | 何时跑 |
|---|---|---|---|
| 文件级 | `tools/check_audio_assets.py` | 素材不在了 / 被换过 / 接缝会咔 / 循环被关了 / 用了有损压缩 / 分区引用了不存在的层 / 素材没人用 / 同一个层 id 被两个分区声明 | CI（python job） |
| 资源级 | `game/tools/validate_audio.gd` | 分区表与生成的 `.tres` 对不上 / 响度补偿没跟上素材 / 素材的循环区间不对 / 目录里有表外的残留 `.tres` | CI（verify job，导入之后） |
| 运行时 | `game/tests/test_smoke.gd` 的 `_test_audio` | 每一层有没有素材 / 在不在循环 / 分区切换 / 天气 / 昼夜 / 空间音源定位 / 交叉淡化 / 主音量 | CI（verify job） |

三道都配了**负例**：把该坏的东西弄坏，断言它确实被报出来。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查和「检查器有效」看起来一模一样。

`check_audio_assets.py` 的负例在 `tools/tests/test_check_audio_assets.py`（17 条）。

### 7.1 区域这一段为什么走真实检测路径

冒烟测试里，音频的区域用例**不伪造 `EventBus.location_entered.emit(...)`**，
而是靠把玩家挪进 / 挪出触发器，让 `Area3D` 自己报事件。

理由是上轮查出来的那个坑：`creek_upper` 的碰撞体曾经就没挂上，
那个区域**从来没生效过**，而伪造信号的用例一直是绿的——
伪造输入绕过了一半系统（`docs/performance-and-stability.md` §7.1）。

所以现在的做法是：

- 玩家出生就在营地的触发器里 → 「进了营地」这件事本身就是真的检测出来的；
- 把玩家挪到触发器盒子外面 → 「出了营地」也是真的；
- 另外逐个检查**每个区域触发器都挂了可用的碰撞体**（没有碰撞体的 `Area3D` 永远不会触发）。

---

## 8. 已知限制

按重要性排：

1. **音轨来源未裁决。** 程序化合成是「先顶上」，不是结论。
   换素材库时按 §9 走，接口是通的。
2. **循环只有 8 秒。** 鸟叫和雨声每 8 秒重复一次，仔细听能听出来。
   换成素材库音轨时建议 30 秒以上（代价是仓库体积）。
3. **只有环境声。** 交互音效（脚步、开门、物品）、角色语音、音乐都没有。
   仓库里连一条音效都没有，`docs/development-plan.md` §7 里这些还是空的。
4. **空间音源没有遮挡。** 隔着树林听水声不会变闷，只有距离衰减。
5. **响度用的是 RMS，不是 LUFS。** 对持续性的环境声够用，对短促的音效不够。
6. **仓库体积增加约 7.7 MB**（11 × 8 秒 × 44.1 kHz × 单声道 × 16 bit）。
7. **环境声总线 `Ambient` 是运行时建的**，没有落成 `default_bus_layout.tres`。
   好处是不用动总线布局；代价是编辑器里看不到这条总线。

---

## 9. 换成素材库的音轨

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

---

## 10. 目录索引

| 路径 | 内容 |
|---|---|
| `tools/audio_synth.py` | 音轨合成、清单维护、`--check`、`--add` |
| `game/assets/generated/audio/` | 11 个音轨 + `manifest.json` |
| `game/resources/audio/zones/zones.json` | 分区表（唯一事实源） |
| `game/resources/audio/zones/*.tres` | 生成的分区资源（入库） |
| `game/scripts/audio/audio_layer.gd` | 一条环境声层的声明（Resource） |
| `game/scripts/audio/audio_zone.gd` | 一个分区的声明（Resource） |
| `game/scripts/audio/audio_channel.gd` | 一条正在播放的层（运行时状态） |
| `game/scripts/world/world_audio.gd` | 运行时：分区 × 条件 × 交叉淡化 |
| `game/tools/build_audio_zones.gd` | 分区资源生成器 |
| `game/tools/validate_audio.gd` | 资源级一致性校验 |
| `tools/check_audio_assets.py` | 文件级一致性校验 |
| `tools/tests/test_check_audio_assets.py` | 校验器的负例测试（17 条） |
