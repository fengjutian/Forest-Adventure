extends Node
## 全局领域事件总线。
##
## 模块之间通过信号或 EventBus 传递领域事件，避免节点路径硬编码
## （docs/technical-design.md §4.1）。
##
## 事件命名与载荷遵循 docs/technical-design.md §4.4 的约定：
##   item.collected / location.entered / object.inspected / device.repaired / camp.returned

# ---------------------------------------------------------------- 物品
signal item_collected(item_id: StringName, amount: int)
signal item_consumed(item_id: StringName, amount: int)
## 物品被使用。``effect`` 是 ItemDefinition.use_effect（heal / stamina / battery），
## 背包不认识玩家：它只扣物品、发事件，谁来接由订阅方决定。
signal item_used(item_id: StringName, effect: StringName, amount: float)
## 打开一段可读文本（线索、日志、录音）。HUD 负责显示，不消耗物品。
signal document_opened(title: String, body: String)
signal inventory_changed()
## 制作完成。`recipe_id` 是配方，`output_item_id` / `amount` 是产物。
## 背包不认识玩家，制作系统也不认识：谁想对「做出一件急救包」有反应，自己订阅。
signal item_crafted(recipe_id: StringName, output_item_id: StringName, amount: int)

# ---------------------------------------------------------------- 交互
signal object_interacted(object_id: StringName)
signal object_inspected(object_id: StringName)
signal interaction_target_changed(target: Node)

# ---------------------------------------------------------------- 世界
signal location_entered(location_id: StringName)
signal location_exited(location_id: StringName)
signal device_repaired(device_id: StringName)
signal camp_returned(camp_id: StringName)
## 天气切换。世界事件的条件依赖它，所以走全局总线而不是只在控制器上发。
signal weather_changed(new_weather: StringName)
## 玩家进了另一个生态区。参数：区 id、显示名。
##
## **由 `RegionSystem` 转发**：它按玩家位置判断自己在哪一区，
## 别处想知道「现在在哪一区」就听这一条，不要各自去查坐标。
## 音频层靠它切换**生态区专属的声景**（雾林有自己的底噪与异常声响，
## 并把全局层压低）。
signal region_changed(region_id: StringName, display_name: String)

# ---------------------------------------------------------------- 任务
signal quest_started(quest_id: StringName)
signal quest_stage_changed(quest_id: StringName, stage_index: int, stage_id: StringName)
signal quest_objective_completed(quest_id: StringName, objective_id: StringName)
signal quest_completed(quest_id: StringName)

# ---------------------------------------------------------------- 玩家状态
signal player_state_changed(state_name: StringName)
## 视角模式变化：true = 第三人称。准星等只在第一人称可见的元素靠它同步。
signal player_view_changed(third_person: bool)
signal health_changed(current: float, maximum: float)
signal stamina_changed(current: float, maximum: float)
signal flashlight_toggled(is_on: bool)
signal player_died()
## 玩家踩了一步。参数：脚下表面材质、位置、力度（0~1）。
##
## **「什么时候算一步」由玩家决定，不由音频层决定**：
## 玩家按走过的距离累积，跨过一个步幅就发一次。
## 音频层只管「这一步听起来该是什么声音」。
##
## 材质到音效的映射放在音频层（`SfxPlayer.FOOTSTEP_SFX`），
## 游戏逻辑只管「踩在了木头上」。
signal player_footstep(surface: StringName, position: Vector3, intensity: float)
## 玩家落地。参数：脚下表面材质、位置、冲击强度（0~1）。
##
## 落地和走步是**两回事**：落地是整个身体砸下去，声音比脚步闷得多，
## 所以是独立的一条信号、独立的音效。
signal player_landed(surface: StringName, position: Vector3, impact: float)

# ---------------------------------------------------------------- 战斗
## 蓄力进度 0~1，0 表示未在蓄力。
signal bow_charge_changed(charge: float)
## 箭命中某个表面。参数是材质（soil / wood / stone / metal / water / enemy）与命中点。
##
## **音频层订阅它就能按材质播不同的声音**（docs/archery-and-realism.md §4 P1-1 / P1-2）：
## 材质到音效的映射放在音频层（`SfxPlayer.SURFACE_SFX`），
## 游戏逻辑只管「打中了木头」。
##
## **命中点要一起带过来**：命中音该从命中点传来，
## 不是从玩家耳边——隔着二十米打在树上，声音就该在树那边。
signal arrow_impact(surface: StringName, position: Vector3)
## 命中反馈，weakpoint 为真表示打在弱点。
signal hit_confirmed(weakpoint: bool)
signal enemy_health_changed(enemy_name: String, current: float, maximum: float)
## 弱点被观察到。守卫型敌人的弱点需要先看清才生效。
signal weak_point_discovered(enemy_name: String)
## 威胁等级 0~1，用于 HUD 的敌人提示。
signal enemy_threat_changed(threat_level: float)

# ---------------------------------------------------------------- 世界事件
signal world_event_started(event_id: StringName)
signal world_event_ended(event_id: StringName, reason: StringName)

# ---------------------------------------------------------------- 隐藏地点
## 发现一处地方。参数：地点 id、显示名、发现时读到的一段话。
##
## **发现文案跟着信号一起走**：就地点的「发现」而言，
## 「发现了什么」与「那儿是什么样子」是同一件事的两半。
## 让 UI 自己去场景里找触发器读文案，等于让 UI 认识场景结构——
## 而 HUD 只该认识事件。
signal location_discovered(location_id: StringName, display_name: String, discovery_text: String)
signal location_reward_claimed(location_id: StringName, item_id: StringName)

# ---------------------------------------------------------------- 记录
## 望远镜/相机记下了一个远处的地标。
##
## **它不是「发现」**：发现是走到跟前才有的事（进地点表、发奖励、解锁快速旅行）；
## 记录只是把「我在这儿看见过那个」写进地图与存档。
## 两件事各有各的信号，免得有人把「记下来」当成「到过了」。
signal landmark_recorded(record_id: StringName, display_name: String)

# ---------------------------------------------------------------- 存档
signal game_saved(slot: int)
signal game_loaded(slot: int)
signal save_failed(reason: String)
