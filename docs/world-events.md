# 世界事件与支线任务

- 文档版本：V1.2
- 适用阶段：M4 内容替换与打磨
- 覆盖：世界事件的「一份事实源」工具链、四个现有事件、支线世界任务（松木林三条 + 雾林三条）
- 对应的计划项：`development-plan.md` §7 第 16、22 项

---

## 1. 现在是什么状态

一句话：**事件表有了唯一事实源，支线任务有了六条，世界任务这件事从「文档里的要求」变成了「跑得起来的东西」。**

| 部分 | 状态 |
|---|---|
| 世界事件表（`events.json`，唯一事实源） | 已落地，4 个事件 |
| 事件资源生成器（`build_world_events.gd`） | 已落地，重跑逐字节稳定 |
| 文件级校验（`tools/check_world_events.py`） | 已落地，10 项检查 + 22 条负例 |
| 资源级校验（`game/tools/validate_world_events.gd`） | 已落地 |
| 运行时接线（管理器加载 / 表现节点 / 存档） | 已落地 |
| 四个世界事件 | `night_bloom` / `creek_surge` / `fog_creep` / `fog_lanterns` |
| 支线世界任务 | 6 条（松木林 3 条：`camp_herbalist` / `hunter_legacy` / `guardian_crystal`；雾林 3 条：`fog_birch_wood` / `fog_warden_kit` / `fog_deadfall_trail`） |
| 任务奖励 | 已实现（任务完成时一次性发放） |
| 任务栏显示多条目标 | 已实现（以前只显示最近开始的那一条） |

---

## 2. 为什么事件表要有一份事实源

世界事件原先是**手写**的 `.tres`。事件条件是一串嵌套的 Dictionary：

```gdscript
conditions = Array[Dictionary]([{"type": "time_window", "from": 1260.0, "to": 240.0}, {"type": "weather", "allow": ["clear", "cloudy", "fog"]}, {"type": "player_in_region", "region": "creek_upper"}])
```

手写这种东西有三个具体的坏处：

1. **引号、类型后缀错一个地方，Godot 只会报一句「资源找不到」**，
   排查起来很费劲（`1260` 与 `1260.0` 的行为不一样，`&"id"` 与 `"id"` 也不一样）。
2. **「表里有哪些事件」没有单一答案**：条件写在资源里，事件清单写在
   `WorldEventManager` 的常量里，表现节点写在各自的脚本里。
   三处各说各话时，只有运行起来才发现。
3. **改一处容易忘另一处**：改了条件忘了改清单，那个事件就静默不触发了。

现在事件表在 `game/resources/events/events.json`，
生成器与校验器**读同一份文件**：

```text
events.json（唯一事实源）
     │
     ├── build_world_events.gd ──→ resources/events/*.tres（运行时加载）
     │
     ├── check_world_events.py（文件级：表 ↔ 资源 ↔ 代码清单 ↔ 表现节点）
     │
     └── validate_world_events.gd（资源级：真的把 .tres 加载起来逐字段读）
```

---

## 3. 事件表长什么样

```json
{
  "schema": "world-events/1",
  "events": [
    {
      "event_id": "night_bloom",
      "display_name": "夜间发光",
      "conditions": [
        {"type": "time_window", "from": 1260.0, "to": 240.0},
        {"type": "weather", "allow": ["clear", "cloudy", "fog"]},
        {"type": "player_in_region", "region": "creek_upper"}
      ],
      "linger_minutes": 1.0,
      "cooldown_minutes": 480.0,
      "one_shot": false
    }
  ]
}
```

| 字段 | 含义 |
|---|---|
| `event_id` | 事件 ID，存档键。稳定 ID，不能用运行时实例 ID |
| `display_name` | 显示名 |
| `conditions` | 触发条件，**全部满足**才触发 |
| `linger_minutes` | 条件失效后再撑多久才结束。涨水事件靠它实现「雨停后 3 分钟才退水」 |
| `cooldown_minutes` | 触发后的冷却 |
| `one_shot` | 一次性事件：结束后进入 COMPLETED 终态 |

### 3.1 条件类型

类型与参数含义见 `WorldEventManager._check_condition`。
**加新条件类型时，`check_world_events.py` 的白名单必须一起加**——
否则新条件会被判成「未知类型」。

| type | 参数 | 含义 |
|---|---|---|
| `time_window` | `from` / `to`（分钟，0..1440，可跨零点） | 当前时间在窗口内 |
| `weather` | `allow: [StringName]` | 当前天气在允许列表内 |
| `weather_duration` | `weather` / `minutes` | 某种天气已持续够久 |
| `player_in_region` | `region: StringName` | 玩家在指定**地点触发器**里（营地、溪谷上游、守林站这些「点」） |
| `region` | `region: StringName` | 玩家在指定**生态区**里（雾林这种「片」，读 `RegionSystem`） |
| `quest` | `quest_id` / `state` | 任务处于指定状态 |
| `world_flag` | `flag` / `value` | 世界标记为指定值 |

**`player_in_region` 与 `region` 是两回事，名字像但不是一回事**：
前者读的是地点触发器（`EventBus.location_entered` 攒出来的「点」），
后者读的是 `RegionSystem` 判出来的当前生态区（「片」）。
雾林整片林子没有、也不该有一个覆盖全区的触发器——
拿 `player_in_region` 写「雾林里的事件」，那个事件永远不会发生，
而表里看起来一切正常（条件那一行写得有理有据）。

---

## 4. 怎么改一个事件

```powershell
# 1. 改表
#    game/resources/events/events.json

# 2. 重跑生成器（生成 .tres）
& $env:GODOT_EXE --headless --path game --script res://tools/build_world_events.gd

# 3. 跑两道校验
python tools/check_world_events.py
& $env:GODOT_EXE --headless --path game --script res://tools/validate_world_events.gd
```

**直接改 `.tres` 会被下次重跑覆盖回去**——资源是生成物，不是源。

### 4.1 新加一个事件要动四处

| 位置 | 改什么 |
|---|---|
| `events.json` | 加一条事件定义 |
| `WorldEventManager.EVENT_DEFINITIONS` | 加它的资源路径 |
| 表现节点 | 写一个 `apply_world_event(event_id, active)` 的节点，加进 `world_event_effect` 分组 |
| 场景 | 把表现节点挂进去 |

**忘了任何一处，门禁都会报出来**：
表里加了却没登记 → 「在表里，但 `EVENT_DEFINITIONS` 里没有登记」；
表现节点声明了表里没有的事件 → 「事件表里没有它」；
事件没有任何表现 → 「没有任何表现节点声明它」。

### 4.2 生成结果逐字节稳定

Godot 每次保存资源都会给 `ext_resource` 分配一个随机 id（`1_2rbk4` 这种）。
不处理的话，**「重跑一次生成器」会凭空产生一整片 git 噪音**——
看 diff 的人分不清哪一行是**真的改了**。

生成器在写完之后把 id 归一化成 `1_event`，于是重跑是逐字节稳定的：
diff 里出现的每一行，都是设计真的变了
（这与 `forest-pipeline-spec.md` §2 的「逐字节稳定」是同一条原则）。

---

## 5. 四个世界事件

| 事件 | 条件 | 表现 | 冷却 |
|---|---|---|---|
| `night_bloom` 夜间发光 | 21:00–04:00 + 晴/阴/雾 + 玩家在溪谷上游 | 溪谷上游沿岸长出发光植物带，顺着溪水指向涌泉 | 8 小时 |
| `creek_surge` 雨后涨水 | 连续下雨 ≥ 3 分钟 | 水位从 −1.0 抬到 +0.15，踩石过河点被挡住（**靠碰撞体挡路，不是靠水面**） | 2 小时 |
| `fog_creep` 雾提前 | 21:00–04:00 + 雨/雾 | 能见距离往近处拉（默认 420 m → 55 m），结束时放回天气的基准值 | 6 小时 |
| `fog_lanterns` 雾里的灯 | 19:00–05:00 + **玩家在雾林这一区** | 从岭隘口往北亮起一串灯（22 盏），一路排到北界灯龛前 | 无（入夜就亮，出区才灭） |

`fog_creep` 对应的是世界观里那句「**雾提前了六周**」：
夜里的雨或雾把林子里的雾逼出来，玩家只能靠溪水声与地标辨方向
（`open-world-design.md` §8：环境引导优先于 UI 箭头）。

它只改**雾的远端**（`fog_depth_end`）：天气决定基准能见度，
表现节点在事件期间把远端往近处拉，事件结束再放回天气的基准值。
**天气写它的基准，本节点写它的目标**，两者不会互相覆盖。

`fog_lanterns` 是**雾林自己的事件**：它读的是生态区（`region` 条件），
所以只在雾林里发生——夜里站在松木林里条件不成立。
灯是一串**小石头**（昼夜都在），发光只在事件里亮；路的尽头是
**北界灯龛**那盏一直亮着的长明灯（`world-regions.md` §10.8）。
灯链每一盏都贴着地形、都落在雾林那条 z 带里，末盏收在灯龛前——
这三条性质由冒烟测试钉着：一串灯指的不是「那边」，是「那儿」。

---

## 5.1 事件之间不互相抢写权

能见度有三个人想说话：天气给基准、区域压上限、事件往下拉。
写权收归 `WeatherController` 一处（三者取最小），
所以 `fog_creep` 与 `fog_lanterns` 同时发生时也不会互相拉回去。
这条是踩出来的（见 `world-regions.md` §5）。

---

## 6. 支线世界任务

`open-world-design.md` §4 要求「三到五个世界任务」。
松木林那边三条，雾林那边三条——**每一片林子都得有事可做**：

| 任务 | 区域 | 标题 | 阶段 | 目标 | 奖励 |
|---|---|---|---|---|---|
| `camp_herbalist` | 松木林 | 营地的药草 | gather → craft → deliver | 采草药 ×2 → 搓绳索 ×1 + 做急救包 ×1 → 交回营火 | 急救包 ×1 |
| `hunter_legacy` | 松木林 | 猎人的遗物 | relic → return | 取护身符 + 猎人笔记 → 带回营地 | 口粮 ×2 |
| `guardian_crystal` | 松木林 | 涌泉的结晶 | crystal → return | 取回异常结晶 → 带回营地 | 急救包 ×1 |
| `fog_birch_wood` | 雾林 | 白桦林里的柴 | gather → craft → deliver | 掰干木 ×2 → 搓绳索 ×1 → 交回柴棚 | 电池 ×1 |
| `fog_warden_kit` | 雾林 | 守林人的旧窝棚 | take → craft → deliver | 拿草药 ×2 → 包急救包 ×1 → 交回柴棚 | 口粮 ×1 |
| `fog_deadfall_trail` | 雾林 | 倒木的新断口 | take → stack → report | 掰干木 ×3 → 堆到柴棚 → 回主营地 | 急救包 ×1 |

雾林那三条的设计细节见 [`world-regions.md`](./world-regions.md) §10.7。

### 6.1 支线不自动开始

支线**走到那个地方才启动**（`Main.SIDE_QUESTS_BY_LOCATION`）：

- 营地 → 营地的药草；猎人营地遗址 → 猎人的遗物；溪谷上游 → 涌泉的结晶；
- 白桦林 → 白桦林里的柴；守林人的旧窝棚 → 守林人的旧窝棚；倒木 → 倒木的新断口。

**地点 id 就是地点表里的 id**（`res://resources/sites/sites.json`）：
雾林那三个地标是运行时造出来的，id 不在任何场景文件里，
但它们和营地、遗址、溪谷一样，都是「一个地方」的稳定名字。

理由是任务栏：以前只显示「最近开始的那一条」，
那是**只有一条主线**时的做法。有了支线之后那会出问题——
玩家同时挂着几条支线，只能看见最后开始的那条，其余几条像是凭空消失了。

现在任务栏**列出所有进行中的任务**，一行一条；
任务完成时在最上面留一行「任务完成：<标题>」，
直到下一条任务开始为止。

### 6.2 「拾取某物」目标按背包现状补齐

任务开始时，`item.collected` 类目标会**按背包里的现有数量补齐**。

为什么需要这一步：有些东西只会被发放一次（隐藏地点的奖励）。
支线任务可能是在那件事**早就发生之后**才启动的——
这时东西已经在背包里，但「拾取」事件不会再来第二次，
目标就会永远等着，**任务卡死，而且看起来一切正常**：
物品在背包里，任务也在，就是推不动。

隐藏地点的奖励以前还漏发 `item.collected`
（只有拾取与设备奖励会发），于是「拿到护身符」这类目标
在任务系统眼里从来没发生过。现在补上了。

### 6.3 任务奖励

`QuestDefinition.reward_items` 声明奖励，任务管理器在**任务出栈之后**发放：

- 放在出栈之后，是为了让发放触发的 `item.collected` 不会推进这条任务自己；
- 背包放不下时**不吞掉**：任务照样算完成，物品留在世界里等玩家清包再来拿。

---

## 7. 三道校验

每一道抓的是**不同的失败模式**，缺一道就有一类问题会静悄悄过去。

| 校验 | 位置 | 抓什么 | 何时跑 |
|---|---|---|---|
| 文件级 | `tools/check_world_events.py` | 表本身非法（条件类型不在白名单、参数越界、id 重复、`region` 条件缺 `region` 参数）、生成的资源与表不一致、目录里有残留、**代码里的事件清单与表不一致**、**事件没有表现节点**、**表现节点指向表外的事件** | CI（python job） |
| 资源级 | `game/tools/validate_world_events.gd` | 资源真的加载得起来、逐字段与表一致（条件数组逐条比）、目录里没有多余资源 | CI（verify job） |
| 运行时 | `game/tests/test_smoke.gd` 的 `_test_world_event_table` / `_test_fog_lanterns` | 管理器加载了几个事件、每个事件都能找到、`fog_creep` 的条件求值与表现开关；**`fog_lanterns` 的条件读的是生态区**（夜里在雾林成立、白天与松木林不成立）、**灯链的每一盏都在雾林且贴着地形、末盏收在灯龛前** | CI（verify job） |

**每道都有负例**：`tools/tests/test_check_world_events.py` 里 21 条用例，
大半是负例——把该坏的东西弄坏，断言它**确实**被报出来。
只断言「仓库里通过」是不够的：
那和「检查器有效」看起来一模一样。

---

## 8. 支线任务也在机器校验里

`tools/check_mainline_alignment.py` 原本写死了「任务资源只有两条」——
加支线会被它判红。

现在的做法是**分开登记**，而不是放宽规则：

- `EXPECTED_QUESTS`：**主线**，形状由裁决 D2 锁死，不动；
- `SIDE_QUESTS`：**支线**，形状另有一份清单管着（阶段顺序、目标 ID、`auto_start`）。

**不能因为「现在有支线了」就放宽「多出任务资源」那条**：
放宽了的话，加一条任务就能过闸，闸门等于没写。
没登记过的任务资源会被报成「既不在主线清单里，也没登记为支线」。

支线的目标同样要**可解析**：物品目标必须真的有那件物品，
场景目标必须真的在场景里。「做出某物」的目标写错了物品 id 时，
任务会永远差一件做不出来的东西——这类卡死必须提前挡住。

---

## 9. 顺带修掉的三个真缺陷

| 缺陷 | 后果 | 修法 |
|---|---|---|
| 隐藏地点奖励不发 `item.collected` | 任何以「拾取某物」为目标的支线都看不见它 | `location_trigger.gd` 发放后补发事件 |
| 冒烟测试不清理存档 | 同一份代码两次运行结果可能不同（实测：主仓的冒烟测试因为读到了另一个工作树留下的存档，两条战斗断言变红，看起来像「代码回退了」） | 冒烟测试起跑时清掉自己会用的 0/1/2 号槽 |
| **发现文案从来没显示过** | 地标与隐藏地点的 `discovery_text` 是**死数据**：触发器带着它、地点闸门要求它，但全仓库没有一处订阅 `location_discovered`。玩家走到地方只看到一行区域名，那段话从来没出现过——「声明了但没接上」在文件里和「已经有了」长得一模一样 | 信号带上 `discovery_text`，HUD 收到后当阅读界面打开；冒烟里钉住「发现遗址 / 灯龛时那段话真的被打开」 |

第二条尤其值得记一笔：**存档是跨目录共享的**（`user://` 按项目名而不是路径分目录），
所以「在另一个工作树跑一遍」会污染这边的测试。
