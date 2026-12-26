class_name Main
extends Node3D
## 主场景控制器（docs/technical-design.md §4.1）。
##
## 负责装配存档提供者、加载任务定义，并把 M0/M1 的灰盒链路串起来。

const QUEST_DEFINITIONS := [
	"res://resources/quests/camp_comm_radio.tres",
	"res://resources/quests/ranger_station_signal.tres",
	"res://resources/quests/ridge_signal_device.tres",
	"res://resources/quests/fog_never_out.tres",
	"res://resources/quests/camp_herbalist.tres",
	"res://resources/quests/hunter_legacy.tres",
	"res://resources/quests/guardian_crystal.tres",
	"res://resources/quests/fog_birch_wood.tres",
	"res://resources/quests/fog_warden_kit.tres",
	"res://resources/quests/fog_deadfall_trail.tres",
]

## 支线任务：走到那个地方才启动。
##
## 支线**不自动开始**。任务栏里同时挂着好几条时，
## 玩家只该看见「眼下该做的事」——世界任务该在玩家到了地方、
## 看到那里有件事可做的时候才出现（docs/open-world-design.md §4
## 「三到五个世界任务」）。
##
## **地点 id 就是地点表里的 id**（`res://resources/sites/sites.json`）：
## 雾林那三条支线挂在三个地标上，玩家走进那个地方，任务才出现。
## 柴棚（`fog_wood_shed`）不挂任务——它是那三条支线的**交货点**，
## 交回柴棚就是在那儿的火塘边歇一脚。
const SIDE_QUESTS_BY_LOCATION := {
	&"camp": &"camp_herbalist",
	&"ranger_camp": &"hunter_legacy",
	&"creek_upper": &"guardian_crystal",
	&"fog_birch_grove": &"fog_birch_wood",
	&"fog_warden_camp": &"fog_warden_kit",
	&"fog_deadfall": &"fog_deadfall_trail",
}

## 物品定义（docs/game-design.md §6.2：工具 / 消耗品 / 资源 / 线索）。
const ITEM_DEFINITIONS := [
	"res://resources/items/map.tres",
	"res://resources/items/compass.tres",
	"res://resources/items/flashlight.tres",
	"res://resources/items/bow.tres",
	"res://resources/items/fuse.tres",
	"res://resources/items/arrow.tres",
	"res://resources/items/first_aid.tres",
	"res://resources/items/ration.tres",
	"res://resources/items/battery.tres",
	"res://resources/items/anomaly_core.tres",
	"res://resources/items/ranger_note.tres",
	"res://resources/items/ranger_recording.tres",
	"res://resources/items/reflector_plate.tres",
	"res://resources/items/charm_ward.tres",
	"res://resources/items/lamp_tablet.tres",
	"res://resources/items/lamp_ember.tres",
	"res://resources/items/wolf_fang.tres",
	"res://resources/items/wood.tres",
	"res://resources/items/herb.tres",
	"res://resources/items/cord.tres",
]

## 制作配方（docs/combat-and-progression.md §6「掉落与制作」）。
const RECIPE_DEFINITIONS := [
	"res://resources/recipes/cord.tres",
	"res://resources/recipes/first_aid.tres",
]

## 出发时携带的装备：一张弓、若干补给。
##
## 不带箭矢：箭无限供应（docs/archery-and-realism.md §2）。
const STARTING_GEAR := {
	&"bow": 1,
	&"flashlight": 1,
	&"ration": 2,
	&"first_aid": 1,
	&"battery": 1,
}

@onready var player: Player = $Player as Player
@onready var inventory: Inventory = $Player/Inventory as Inventory
@onready var crafting: CraftingManager = $Player/CraftingManager as CraftingManager
@onready var quest_manager: QuestManager = $QuestManager as QuestManager
@onready var world_manager: WorldManager = $WorldManager as WorldManager
@onready var spawn_manager: SpawnManager = $SpawnManager as SpawnManager
@onready var hud: HUD = $UI as HUD


func _ready() -> void:
	_grab_window_focus()
	_register_save_handlers()
	_load_items()
	_load_recipes()
	_grant_starting_gear()
	_load_quests()
	_place_player_at_spawn()
	_wire_death_loop()
	# 守林站的任务在玩家第一次进入站点时才启动（auto_start = false）
	EventBus.location_entered.connect(_on_location_entered)
	# 雾林那一章也一样：不自动开始，等玩家真的走进雾林。
	# **触发的是「区」不是「点」**——雾林是一片林子，不是一个地标。
	EventBus.region_changed.connect(_on_region_changed)
	# 画质档位的场景级旋钮（阴影）要等场景建好才能落——
	# 自动加载比场景先就绪，那一刻太阳还不存在。
	QualityManager.apply_scene()
	GameLog.info("Main 就绪", {
		"scene": get_tree().current_scene.scene_file_path if get_tree().current_scene else "",
		"player": player.global_position if player else Vector3.ZERO,
		"quality": String(QualityManager.current_preset().preset_id)
			if QualityManager.current_preset() != null else "",
	})


## 启动时主动把窗口提到前台。
##
## 从控制台、编辑器或外部脚本启动时，窗口常常没有键盘焦点：
## 玩家按 WASD 会全部打到别的窗口上，看起来就像「角色不能移动」。
## 游戏窗口自己抢一次焦点，和正常双击启动的行为一致。
func _grab_window_focus() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if DisplayServer.window_is_focused():
		return
	DisplayServer.window_move_to_foreground()


## 离树时注销存档回调。
##
## SaveManager 是常驻 autoload，它持有的 Callable 指向本节点。
## 不注销的话，本节点先被释放、autoload 后释放，Godot 关闭阶段
## 解析这些悬空 Callable 会触发访问冲突（测试退出码偶发 0xC0000005）。
func _exit_tree() -> void:
	if SaveManager == null:
		return
	for key in ["current_scene", "player", "inventory", "world"]:
		SaveManager.unregister(key)


## 发放初始装备。读档时会用存档里的背包覆盖，不重复发放。
func _grant_starting_gear() -> void:
	if inventory == null:
		return
	for item_id: StringName in STARTING_GEAR:
		var amount: int = STARTING_GEAR[item_id]
		if amount > 0:
			inventory.add_item(item_id, amount)


## 把玩家放到世界出生点并贴到地面，避免出生时悬空坠落。
## 读档会覆盖该位置（Player.from_dict），因此两者不冲突。
func _place_player_at_spawn() -> void:
	if player == null or spawn_manager == null:
		return
	if spawn_manager.get_spawn() == null:
		GameLog.warn("当前世界没有出生点，玩家保留场景中的初始位置")
		return
	spawn_manager.respawn_player(player)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("quick_save"):
		SaveManager.save_game(SaveManager.DEFAULT_SLOT)
	elif event.is_action_pressed("quick_load"):
		SaveManager.load_game(SaveManager.DEFAULT_SLOT)


# ------------------------------------------------------------------ 死亡闭环
#
# 玩家倒下 → HUD 弹界面（R 重生 / L 读档 / Q 退出）。
# HUD 只发请求，动作在这里执行：它不该知道 SpawnManager 和存档槽位怎么用。


func _wire_death_loop() -> void:
	EventBus.player_died.connect(_on_player_died)
	if hud == null:
		GameLog.warn("主场景没有 HUD，死亡界面不可用")
		return
	hud.respawn_requested.connect(_on_respawn_requested)
	hud.load_requested.connect(_on_load_requested)
	hud.quit_requested.connect(_on_quit_requested)
	hud.save_requested.connect(_on_save_requested)


func _on_player_died() -> void:
	if hud != null:
		hud.show_death_screen()


## 重生：回到**最近歇过的据点**，满血满体力。
##
## 没歇过（检查点为空）时回默认出生点，也就是主营地——
## 这与之前的行为一致。
func _on_respawn_requested() -> void:
	if hud != null:
		hud.hide_death_screen()
	if player == null:
		return
	player.revive()
	if spawn_manager != null:
		spawn_manager.respawn_player(player, GameState.get_last_camp())


## 读档：存档里有血量与体力，所以只清死亡标记，不调用 revive()。
func _on_load_requested() -> void:
	if hud != null:
		hud.hide_death_screen()
	if not SaveManager.load_game(SaveManager.DEFAULT_SLOT):
		GameLog.warn("死亡界面读档失败，保留当前局面")
		if hud != null:
			hud.show_death_screen()
		return
	if player != null and player.is_dead:
		player.clear_death_state()


func _on_quit_requested() -> void:
	GameLog.info("玩家在死亡界面退出游戏")
	get_tree().quit()


## 暂停菜单的「保存进度」。
func _on_save_requested() -> void:
	SaveManager.save_game(SaveManager.DEFAULT_SLOT)


# ------------------------------------------------------------------ 存档装配

func _register_save_handlers() -> void:
	SaveManager.register_provider("current_scene", Callable(self, "_provide_current_scene"))
	SaveManager.register_provider("player", Callable(self, "_provide_player"))
	SaveManager.register_provider("inventory", Callable(self, "_provide_inventory"))
	SaveManager.register_provider("world", Callable(self, "_provide_world"))

	SaveManager.register_loader("player", Callable(self, "_load_player"))
	SaveManager.register_loader("inventory", Callable(self, "_load_inventory"))
	SaveManager.register_loader("world", Callable(self, "_load_world"))


func _provide_current_scene() -> Dictionary:
	var scene_path := ""
	var current := get_tree().current_scene
	if current != null:
		scene_path = current.scene_file_path
	return {"current_scene": scene_path}


func _provide_player() -> Dictionary:
	if player == null:
		return {}
	return player.to_dict()


func _provide_inventory() -> Dictionary:
	if inventory == null:
		return {}
	return {"inventory": inventory.to_dict()}


func _provide_world() -> Dictionary:
	return GameState.to_dict()


func _load_player(data: Dictionary) -> void:
	if player != null:
		player.from_dict(data)


func _load_inventory(data: Dictionary) -> void:
	if inventory == null:
		return
	var payload: Variant = data.get("inventory", {})
	if payload is Dictionary:
		inventory.from_dict(payload)
	elif payload is Array:
		# 兼容早期把槽位直接写成数组的存档
		inventory.from_dict({"slots": payload})
	else:
		GameLog.warn("存档中的背包数据格式无法识别", {"type": typeof(payload)})


func _load_world(data: Dictionary) -> void:
	GameState.from_dict(data)
	_apply_changed_objects(GameState.changed_objects)


## 把存档中的对象状态还原到场景里对应的可交互对象。
##
## **敌人也在这里还原**：作者摆的敌人死了就是死了，读档不复活。
## 读档之后才出现在世界里的敌人（新建的据点节点）由它们自己的 `_ready` 补上。
func _apply_changed_objects(changed: Dictionary) -> void:
	if changed.is_empty():
		return
	for node in get_tree().get_nodes_in_group(&"interactable"):
		var interactable := node as Interactable
		if interactable == null:
			continue
		var object_id := interactable.stable_id
		if object_id != &"" and changed.has(object_id):
			interactable.apply_persistent_state(changed[object_id])
			GameLog.info("对象状态已恢复", {"object": object_id})

	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy == null:
			continue
		if enemy.stable_id != &"" and changed.has(enemy.stable_id):
			enemy.apply_persistent_state(changed[enemy.stable_id])
			GameLog.info("敌人状态已恢复", {"enemy": enemy.stable_id})


# ------------------------------------------------------------------ 物品

func _load_items() -> void:
	if inventory == null:
		return
	var loaded := 0
	for path in ITEM_DEFINITIONS:
		if not ResourceLoader.exists(path):
			GameLog.warn("物品资源不存在", {"path": path})
			continue
		var definition := load(path) as ItemDefinition
		if definition == null:
			GameLog.error("物品资源类型不正确", {"path": path})
			continue
		inventory.register_definition(definition)
		loaded += 1
	GameLog.info("物品定义已加载", {"count": loaded})


# ------------------------------------------------------------------ 制作配方

func _load_recipes() -> void:
	if crafting == null:
		return
	var loaded := 0
	for path in RECIPE_DEFINITIONS:
		if not ResourceLoader.exists(path):
			GameLog.warn("配方资源不存在", {"path": path})
			continue
		var definition := load(path) as RecipeDefinition
		if definition == null:
			GameLog.error("配方资源类型不正确", {"path": path})
			continue
		crafting.register_definition(definition)
		loaded += 1
	GameLog.info("制作配方已加载", {"count": loaded})


# ------------------------------------------------------------------ 任务

func _load_quests() -> void:
	for path in QUEST_DEFINITIONS:
		if not ResourceLoader.exists(path):
			GameLog.error("任务资源不存在", {"path": path})
			continue
		var definition := load(path) as QuestDefinition
		if definition == null:
			GameLog.error("任务资源类型不正确", {"path": path})
			continue
		quest_manager.register_quest(definition)
		GameLog.info("任务已加载", {"quest": definition.id, "stages": definition.stages.size()})


## 进入区域时启动对应的任务链。
##
## 不用 auto_start：营地的任务会一直挂在 HUD 上，
## 守林站的任务该等玩家真的走到那里再开始。
## 支线同理——它们各自属于一个地方，到了才出现。
func _on_location_entered(location_id: StringName) -> void:
	if location_id == &"ranger_station":
		if quest_manager.get_state(&"ranger_station_signal") == null:
			quest_manager.start_quest(&"ranger_station_signal")
		_start_quest_once(&"ridge_signal_device")
		return

	if location_id == &"ridge_signal":
		# 岭上装置这一章在守林站和岭上都会启动：
		# 反射板在守林站里，装置在岭上——先到哪儿都能起头。
		_start_quest_once(&"ridge_signal_device")
		return

	var side_quest: StringName = SIDE_QUESTS_BY_LOCATION.get(location_id, &"")
	if side_quest == &"":
		return
	_start_quest_once(side_quest)


## 任务只启动一次。已经领过的（含读档恢复的）不再重来。
func _start_quest_once(quest_id: StringName) -> void:
	if quest_manager.get_state(quest_id) != null:
		return
	quest_manager.start_quest(quest_id)


## 走进雾林这一区 → 起「别把灯关掉」这一章。
##
## **为什么触发的是区而不是某个地点**：雾林是一片林子，不是一个点。
## 玩家从岭隘口走进来，这一章就该出现在任务栏里——
## 等他走到某个具体地方再开始，就晚了（那时候他可能已经走远了）。
##
## 顺序不用在这里判：雾林要进得去，先得修好岭上那个装置
## （世界旗标 `fog_forest_open`），所以这一章天然排在岭上那一章之后。
func _on_region_changed(region_id: StringName, _display_name: String) -> void:
	if region_id != &"fog_forest":
		return
	_start_quest_once(&"fog_never_out")
