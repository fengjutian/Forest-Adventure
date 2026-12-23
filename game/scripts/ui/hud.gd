class_name HUD
extends CanvasLayer
## 抬头显示：交互提示、生命与体力、当前目标、调试信息。
##
## HUD 只在需要时显示信息，避免持续遮挡画面（docs/combat-and-progression.md §3）。

@onready var interaction_prompt: Label = $InteractionPrompt
@onready var health_bar: ProgressBar = $HealthBar
@onready var stamina_bar: ProgressBar = $StaminaBar
@onready var status_label: Label = $StatusLabel
@onready var quest_label: Label = $QuestLabel
@onready var debug_overlay: Label = $DebugOverlay
@onready var resume_hint: Label = $ResumeHint
@onready var crosshair: Crosshair = $Crosshair
@onready var ammo_label: Label = $AmmoLabel
@onready var charge_bar: ProgressBar = $ChargeBar
@onready var hit_marker: Label = $HitMarker
@onready var enemy_name: Label = $EnemyName
@onready var enemy_bar: ProgressBar = $EnemyBar

var _player: Player
var _quest_manager: QuestManager
var _bow: Bow
var _hit_marker_timer: float = 0.0
var _threat_timer: float = 0.0

## 文本类 HUD 的刷新间隔（秒）。
##
## 这些内容每帧重建字符串没有任何意义：位置/FPS 一秒刷 4 次、
## 敌人血条一秒刷 10 次，玩家看不出差别，
## 却要每帧做数组分配（get_nodes_in_group）和字符串格式化。
const SLOW_UPDATE_INTERVAL := 0.25
const THREAT_UPDATE_INTERVAL := 0.1
var _slow_timer: float = 0.0
var _threat_update_timer: float = 0.0
## 焦点提示的当前文本，用来避免每帧重复赋值。
var _focus_text: String = ""

## 按键提示：进游戏先自动显示几秒，之后按 H 开关。
const CONTROLS_HINT_SECONDS := 9.0
const TOGGLE_HELP_ACTION := &"toggle_help"
var _controls_panel: PanelContainer = null
var _controls_toggle: Label = null
var _controls_auto_timer: float = 0.0
## 玩家用 H 手动打开后，就不再自动收起。
var _controls_pinned: bool = false

## ---------------------------------------------------------------- 背包
const INVENTORY_ACTION := &"inventory"
## 背包里的前 N 格可以直接按数字键使用。
const HOTBAR_SLOTS := 9
var _inventory: Inventory
var _inventory_panel: PanelContainer
var _inventory_text: Label
var _inventory_open: bool = false

## ---------------------------------------------------------------- 制作
##
## 制作面板和背包面板是两回事：背包是「用掉手上的东西」，
## 制作是「把手上的材料换成别的东西」。两者都要数字键，
## 所以不能叠在一起——同一个数字键在两个面板里指向不同的东西。
const CRAFT_ACTION := &"craft"
## 制作面板里的前 N 条配方可以直接按数字键制作。
const CRAFT_SLOTS := 9
var _crafting: CraftingManager
var _craft_panel: PanelContainer
var _craft_text: Label
var _craft_open: bool = false

## ---------------------------------------------------------------- 死亡界面
##
## HUD 只管显示与按键，真正「重生 / 读档 / 退出」由 Main 接信号执行——
## HUD 不该知道 SpawnManager 和 SaveManager 怎么用。
signal respawn_requested()
signal load_requested()
signal quit_requested()
var _death_panel: Control
var _death_open: bool = false

## ---------------------------------------------------------------- 地图与指南针
##
## 设计约束：地图不显示实时位置，指南针不给目标箭头（docs/game-design.md §4.2）。
## 所以这里没有「玩家图标」也没有「任务指引线」，只有方位与已发现的地标。
const MAP_ACTION := &"map"
const COMPASS_ACTION := &"compass"
## 地图上永远画出的地标（其余靠 GameState.discovered_locations）。
const FIXED_LANDMARKS := {
	&"camp": {"name": "林间营地", "kind": "safe"},
	&"creek": {"name": "溪谷", "kind": "terrain"},
	&"ridge": {"name": "北侧山脊", "kind": "terrain"},
}
var _compass_bar: CompassBar
var _map_panel: MapPanel
var _map_open: bool = false
## 按住 C 才显示；抓图与测试用强制开关绕过输入。
var _compass_forced: bool = false

## ---------------------------------------------------------------- 快速旅行
##
## **菜单挂在地图上**：M 打开地图，按数字键选落脚点。
## 不另开一个面板——地图上本来就有"去过哪些地方"的信息，
## 落脚点就是那些地方的传送版。
##
## 解锁条件是「去过」（`FastTravelPoint.is_unlocked`），不是剧情解锁。
const FAST_TRAVEL_SLOTS := 9

## ---------------------------------------------------------------- 暂停与设置
##
## 暂停用 `SceneTree.paused`，HUD 自己设为 PROCESS_MODE_ALWAYS，
## 否则一暂停连菜单都点不动。面板只发请求，「保存 / 退出」由 Main 执行。
signal save_requested()
var _pause_panel: Control
var _pause_menu_box: Control
var _pause_open: bool = false
var _settings_panel: Control
var _settings_open: bool = false
## 设置控件：切页时要用 SettingsManager 的当前值回填
var _sensitivity_slider: HSlider
var _fov_slider: HSlider
var _volume_slider: HSlider
var _invert_check: CheckButton
var _third_person_check: CheckButton
var _quality_option: OptionButton
var _quality_hint: Label
## 最近一次任务完成的提示。挂在任务栏第一行，
## 直到下一条任务开始为止。
var _completion_note: String = ""
## 顶部的一次性提示（区域名、门槛反馈）。几秒后自己消失。
var _notice_note: String = ""
var _notice_expires_at: float = 0.0

## ---------------------------------------------------------------- 阅读界面
##
## 线索 / 日志 / 录音的文字由交互物或背包通过 EventBus.document_opened 送来，
## HUD 只负责显示。只有 Esc 能关：交互键是打开它的同一个键，用它关会「开了立刻关」。
var _document_panel: Control
var _document_title: Label
var _document_body: Label
var _document_open: bool = false


func _ready() -> void:
	# 暂停菜单要能在 SceneTree 暂停时继续跑：否则 Esc 之后再无响应
	process_mode = Node.PROCESS_MODE_ALWAYS
	# 生态区系统靠这个组找到 HUD（它不在别的节点下面）
	add_to_group(&"hud")
	EventBus.interaction_target_changed.connect(_on_target_changed)
	EventBus.health_changed.connect(_on_health_changed)
	EventBus.stamina_changed.connect(_on_stamina_changed)
	EventBus.player_state_changed.connect(_on_player_state_changed)
	EventBus.quest_started.connect(_on_quest_started)
	EventBus.quest_stage_changed.connect(_on_quest_stage_changed)
	EventBus.quest_completed.connect(_on_quest_completed)
	EventBus.bow_charge_changed.connect(_on_bow_charge_changed)
	EventBus.hit_confirmed.connect(_on_hit_confirmed)
	EventBus.enemy_health_changed.connect(_on_enemy_health_changed)
	EventBus.player_view_changed.connect(_on_player_view_changed)
	EventBus.document_opened.connect(show_document)
	EventBus.location_discovered.connect(_on_location_discovered)

	_player = get_tree().get_first_node_in_group(&"player") as Player
	_quest_manager = get_tree().get_first_node_in_group(&"quest_manager") as QuestManager
	if _player != null:
		_bow = _player.get_node_or_null("Bow") as Bow
		# 玩家先于 HUD 就绪，视角信号在 HUD 连上之前就发过了，这里主动同步一次
		crosshair.visible = not _player.is_third_person()

	# 箭矢无限供应（docs/archery-and-realism.md §2）：
	# 不再广播弹药数量，这里直接显示无限。
	ammo_label.text = "箭矢 ∞"

	interaction_prompt.text = ""
	resume_hint.visible = false
	charge_bar.visible = false
	hit_marker.modulate.a = 0.0
	enemy_name.visible = false
	enemy_bar.visible = false

	_build_controls_hint()
	_show_controls_hint(true)
	_controls_auto_timer = CONTROLS_HINT_SECONDS

	_inventory = get_tree().get_first_node_in_group(&"inventory") as Inventory
	_crafting = get_tree().get_first_node_in_group(&"crafting") as CraftingManager
	_build_inventory_panel()
	_build_craft_panel()
	_build_death_screen()
	_build_compass()
	_build_map()
	_build_pause_menu()
	_build_document_panel()
	if _inventory != null:
		_inventory.changed.connect(_refresh_inventory)
		# 制作会增减背包里的材料，配方面板的「够不够」必须跟着变
		_inventory.changed.connect(_refresh_crafting)

	# Player 的 _ready 可能早于 HUD，首帧不会收到 health/stamina 广播，这里主动同步一次
	_sync_from_player()


func _sync_from_player() -> void:
	if _player == null:
		return
	health_bar.max_value = _player.tuning.max_health
	health_bar.value = _player.health
	stamina_bar.max_value = _player.tuning.max_stamina
	stamina_bar.value = _player.stamina
	status_label.text = "状态：%s" % _player.state_machine.state_name(_player.state_machine.current_state)


func _process(delta: float) -> void:
	_update_hit_marker(delta)   # 命中标记的淡出要逐帧
	_update_focus_hint()        # 内部只在文本变化时才赋值
	_update_bow_state()
	_update_controls_hint(delta)
	update_compass()

	_slow_timer -= delta
	if _slow_timer <= 0.0:
		_slow_timer += SLOW_UPDATE_INTERVAL
		_update_quest_line()
		_update_debug_overlay()

	_threat_update_timer -= delta
	if _threat_update_timer <= 0.0:
		_threat_update_timer += THREAT_UPDATE_INTERVAL
		_update_threat(THREAT_UPDATE_INTERVAL)


func _update_bow_state() -> void:
	if _bow == null:
		return
	crosshair.set_aiming(_bow.is_aiming())
	crosshair.set_charge(_bow.get_charge())
	# 手臂疲劳 / 连射手抖 → 准星张开。
	# 准星的开合与箭实际的散布用的是同一个稳定度数值（见 Bow.get_stability）。
	crosshair.set_stability(_bow.get_stability())


## 命中标记短暂显示。
func _update_hit_marker(delta: float) -> void:
	if _hit_marker_timer <= 0.0:
		return
	_hit_marker_timer = maxf(0.0, _hit_marker_timer - delta)
	var alpha := clampf(_hit_marker_timer / 0.25, 0.0, 1.0)
	hit_marker.modulate.a = alpha


## 敌人威胁提示：只显示正在威胁玩家的那一只。
func _update_threat(delta: float) -> void:
	if _player == null:
		return
	var worst: EnemyBase = null
	for node in get_tree().get_nodes_in_group(&"enemy"):
		var enemy := node as EnemyBase
		if enemy == null or not enemy.is_threatening():
			continue
		if worst == null or enemy.global_position.distance_to(_player.global_position) \
				< worst.global_position.distance_to(_player.global_position):
			worst = enemy

	if worst == null:
		if _threat_timer > 0.0:
			_threat_timer = maxf(0.0, _threat_timer - delta)
		if _threat_timer <= 0.0:
			enemy_name.visible = false
			enemy_bar.visible = false
		return

	_threat_timer = 2.5
	enemy_name.visible = true
	enemy_bar.visible = true
	enemy_name.text = "%s · 生命 %.0f" % [worst.display_name, worst.get_health()]
	enemy_bar.max_value = worst.max_health
	enemy_bar.value = worst.get_health()


func _unhandled_input(event: InputEvent) -> void:
	# 死亡界面优先吃掉按键：此时玩家已经被禁用操作，只剩三个选择
	if _death_open:
		_handle_death_input(event)
		return

	# 阅读界面只吃 Esc：交互键 E 是打开它的键，用它关会开了立刻关
	if _document_open:
		if event.is_action_pressed("pause"):
			close_document()
			get_viewport().set_input_as_handled()
		return

	if event.is_action_pressed(TOGGLE_HELP_ACTION):
		toggle_controls_hint()
		return
	if event.is_action_pressed("pause"):
		# Esc 逐层：暂停菜单 → 地图 → 制作 → 背包 → 打开暂停菜单
		if _pause_open:
			close_pause_menu()
		elif _map_open:
			toggle_map()
		elif _craft_open:
			toggle_crafting()
		elif _inventory_open:
			toggle_inventory()
		else:
			open_pause_menu()
		return
	if event.is_action_pressed(MAP_ACTION):
		toggle_map()
		return
	if event.is_action_pressed(CRAFT_ACTION):
		toggle_crafting()
		return
	if event.is_action_pressed(INVENTORY_ACTION):
		toggle_inventory()
		return
	if _craft_open and event is InputEventKey and event.is_pressed() \
			and not (event as InputEventKey).is_echo():
		var craft_index := _craft_index_for_key(event as InputEventKey)
		if craft_index >= 0:
			craft_slot(craft_index)
			return
	if _inventory_open and event is InputEventKey and event.is_pressed() \
			and not (event as InputEventKey).is_echo():
		var index := _slot_index_for_key(event as InputEventKey)
		if index >= 0:
			use_slot(index)
			return
	# 地图打开时数字键选快速旅行落脚点。
	# 地图与背包、制作互斥（上面关掉了那两个），所以数字键在这里是空着的。
	if _map_open and event is InputEventKey and event.is_pressed() \
			and not (event as InputEventKey).is_echo():
		var travel_index := _slot_index_for_key(event as InputEventKey)
		if travel_index >= 0:
			_fast_travel_to(travel_index)
			return


# ------------------------------------------------------------------ 按键提示

## 打开/关闭按键提示面板。手动打开后不再自动收起。
func toggle_controls_hint() -> void:
	if _controls_panel == null:
		return
	var next := not _controls_panel.visible
	_controls_pinned = next
	_controls_auto_timer = 0.0
	_show_controls_hint(next)


## 直接收起按键提示（截图、过场等场景用），不改变「玩家手动打开」状态。
func close_controls_hint() -> void:
	_controls_auto_timer = 0.0
	_show_controls_hint(false)


func _show_controls_hint(show: bool) -> void:
	if _controls_panel == null:
		return
	_controls_panel.visible = show
	if _controls_toggle != null:
		_controls_toggle.visible = not show


func _update_controls_hint(delta: float) -> void:
	if _controls_auto_timer <= 0.0:
		return
	_controls_auto_timer = maxf(0.0, _controls_auto_timer - delta)
	if _controls_auto_timer <= 0.0 and not _controls_pinned:
		_show_controls_hint(false)


## 把动作绑定的第一个按键转成可读文本；鼠标动作直接给中文。
func _binding_text(action: StringName) -> String:
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			var key := event as InputEventKey
			var code: int = key.physical_keycode if key.physical_keycode != 0 else key.keycode
			var text := OS.get_keycode_string(code)
			if text == "Escape":
				text = "Esc"
			return text
		if event is InputEventMouseButton:
			var button := (event as InputEventMouseButton).button_index
			if button == MOUSE_BUTTON_LEFT:
				return "鼠标左键"
			if button == MOUSE_BUTTON_RIGHT:
				return "鼠标右键"
	return "?"


## 按键提示的内容：左列按键、右列动作，凑四列排成一张小表。
func _controls_entries() -> Array:
	var move := "%s %s %s %s" % [
		_binding_text(&"move_forward"), _binding_text(&"move_left"),
		_binding_text(&"move_back"), _binding_text(&"move_right"),
	]
	return [
		[move, "移动"],
		["鼠标", "转动视角"],
		[_binding_text(&"sprint"), "冲刺"],
		[_binding_text(&"crouch"), "下蹲"],
		[_binding_text(&"jump"), "跳跃"],
		[_binding_text(&"interact"), "交互 / 拾取"],
		[_binding_text(&"fire"), "按住蓄力射击"],
		[_binding_text(&"aim"), "按住举弓瞄准"],
		[_binding_text(&"flashlight"), "手电筒"],
		[_binding_text(&"inventory"), "背包"],
		[_binding_text(&"craft"), "制作"],
		["1–9", "使用物品 / 制作（面板打开时）"],
		[_binding_text(&"map"), "纸地图"],
		["按住 " + _binding_text(&"compass"), "指南针方位"],
		["按住 " + _binding_text(&"binocular"), "望远镜（看得更远）"],
		[_binding_text(&"record"), "记录地标（举着望远镜时）"],
		[_binding_text(&"toggle_view"), "切换第一 / 第三人称"],
		["%s / %s" % [_binding_text(&"quick_save"), _binding_text(&"quick_load")], "快速存档 / 读档"],
		[_binding_text(&"pause"), "暂停菜单 / 归还鼠标"],
	]


## 按键提示面板完全由代码搭建：内容来自输入映射，改键后不用同步改 UI。
func _build_controls_hint() -> void:
	var root := Control.new()
	root.name = "ControlsHint"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.06, 0.07, 0.72)
	style.border_color = Color(1.0, 1.0, 1.0, 0.12)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)

	var panel := PanelContainer.new()
	panel.name = "ControlsPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", style)
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.anchor_top = 0.5
	panel.anchor_bottom = 0.5
	panel.offset_left = -24.0
	panel.offset_right = -24.0
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	root.add_child(panel)
	_controls_panel = panel

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 10)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "按键提示"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(0.92, 0.95, 0.9))
	box.add_child(title)

	var grid := GridContainer.new()
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 16)
	grid.add_theme_constant_override("v_separation", 5)
	box.add_child(grid)

	for entry in _controls_entries():
		var key := Label.new()
		key.text = String(entry[0])
		key.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		key.custom_minimum_size = Vector2(78.0, 0.0)
		key.add_theme_font_size_override("font_size", 13)
		key.add_theme_color_override("font_color", Color(0.96, 0.84, 0.58))
		grid.add_child(key)

		var action := Label.new()
		action.text = String(entry[1])
		action.add_theme_font_size_override("font_size", 13)
		action.add_theme_color_override("font_color", Color(0.86, 0.89, 0.86))
		grid.add_child(action)

	var footer := Label.new()
	footer.text = "%s 收起提示" % _binding_text(TOGGLE_HELP_ACTION)
	footer.add_theme_font_size_override("font_size", 11)
	footer.add_theme_color_override("font_color", Color(0.7, 0.73, 0.7))
	box.add_child(footer)

	var toggle := Label.new()
	toggle.name = "ToggleHint"
	toggle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	toggle.text = "%s 按键提示" % _binding_text(TOGGLE_HELP_ACTION)
	toggle.anchor_left = 1.0
	toggle.anchor_right = 1.0
	toggle.anchor_top = 0.0
	toggle.anchor_bottom = 0.0
	toggle.offset_left = -260.0
	toggle.offset_right = -24.0
	toggle.offset_top = 16.0
	toggle.offset_bottom = 40.0
	toggle.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	toggle.add_theme_font_size_override("font_size", 13)
	toggle.modulate = Color(1.0, 1.0, 1.0, 0.55)
	root.add_child(toggle)
	_controls_toggle = toggle


## 鼠标未被捕获时提示玩家点击画面；窗口失焦时直接说明原因。
##
## 窗口失焦时 WASD 会被系统送到别的窗口，玩家只会看到「人不会动」，
## 所以这里把「窗口未聚焦」说清楚，而不是只提示点击鼠标。
func _update_focus_hint() -> void:
	# 暂停时整个画面是菜单，底下再飘一行「点击画面控制视角」只会添乱
	if _pause_open:
		if resume_hint.visible:
			resume_hint.visible = false
			_focus_text = ""
		return
	var focused := DisplayServer.window_is_focused()
	var captured := Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	var text := ""
	if not focused:
		text = "窗口未聚焦 — 点击游戏窗口继续"
	elif not captured:
		text = "点击画面控制视角　·　Esc 释放鼠标"
	# 每帧都给 Label 赋同一个字符串会触发重排，这里只在真正变的时候写
	if text == _focus_text:
		return
	_focus_text = text
	resume_hint.visible = not text.is_empty()
	resume_hint.text = text


func release_mouse_hint() -> void:
	_focus_text = "点击画面控制视角　·　Esc 释放鼠标"
	resume_hint.visible = true
	resume_hint.text = _focus_text


func _on_target_changed(target: Node) -> void:
	if target == null:
		interaction_prompt.text = ""
		return

	var actor := _player
	var prompt := "交互"
	if target.has_method("get_prompt"):
		prompt = String(target.get_prompt(actor))
	# 交互提示带上当前绑定键，改键后自动跟着变
	interaction_prompt.text = "[%s] %s" % [_binding_text(&"interact"), prompt]


func _on_health_changed(current: float, maximum: float) -> void:
	health_bar.max_value = maximum
	health_bar.value = current


func _on_stamina_changed(current: float, maximum: float) -> void:
	stamina_bar.max_value = maximum
	stamina_bar.value = current


func _on_player_state_changed(state_name: StringName) -> void:
	status_label.text = "状态：%s" % state_name


func _on_quest_started(_quest_id: StringName) -> void:
	# 新的任务开始了，上一条的完成提示就该让位。
	_completion_note = ""
	_update_quest_line()


func _on_quest_stage_changed(_quest_id: StringName, stage_index: int, _stage_id: StringName) -> void:
	_update_quest_line()


func _on_quest_completed(quest_id: StringName) -> void:
	_completion_note = "任务完成：%s" % _quest_title(quest_id)
	_update_quest_line()


func _on_bow_charge_changed(charge: float) -> void:
	charge_bar.visible = charge > 0.0
	charge_bar.value = charge * 100.0


func _on_hit_confirmed(weakpoint: bool) -> void:
	_hit_marker_timer = 0.25
	hit_marker.modulate = Color(1.0, 0.45, 0.35) if weakpoint else Color(1.0, 1.0, 1.0)
	hit_marker.modulate.a = 1.0


func _on_enemy_health_changed(_enemy_name: String, _current: float, _maximum: float) -> void:
	pass


## 准星只在第一人称有意义：第三人称下它正好压在角色后脑勺上。
func _on_player_view_changed(third_person: bool) -> void:
	crosshair.visible = not third_person


## 任务栏：列出所有进行中的任务。
##
## 以前只显示「最近开始的那一条」——那是**只有一条主线**时的做法。
## 有了支线任务之后那会出问题：玩家同时挂着几条支线，
## 只能看见最后开始的那条，其余几条像是凭空消失了。
func _update_quest_line() -> void:
	# 标签还没建好时（初始化早期）不要碰它——空引用会变成一条脚本报错，
	# 而不是一条检查结果。
	if quest_label == null:
		return
	var lines: Array[String] = []
	_notice_expired()
	if not _notice_note.is_empty():
		lines.append(_notice_note)
	if not _completion_note.is_empty():
		lines.append(_completion_note)
	if _quest_manager != null:
		for quest_id in _quest_manager.get_active_quests():
			var objective := _quest_manager.get_current_objective_text(quest_id)
			if objective.is_empty():
				continue
			lines.append("目标：%s — %s" % [_quest_title(quest_id), objective])
	var text := "\n".join(lines)
	if text == quest_label.text:
		return
	quest_label.text = text


## 顶部提示。text 为空表示清掉。
##
## 区域名与门槛反馈走这里：它是一闪而过的信息，
## 不该像任务目标那样一直挂在屏幕上（docs/open-world-design.md §7：
## 环境引导优先于常驻 UI）。
##
## ``force`` 为 false 时**不覆盖还没过期的提示**：
## 区域名是低优先级信息（玩家知道自己到了哪儿），
## 而「刚传送完」「门槛挡住了」这类提示更该被看见。
func show_notice(text: String, seconds: float = 4.0, force: bool = true) -> void:
	if not force and not _notice_note.is_empty():
		_notice_expired()
		if not _notice_note.is_empty():
			return
	_notice_note = text
	_notice_expires_at = 0.0 if text.is_empty() else Time.get_ticks_msec() / 1000.0 + seconds
	_update_quest_line()


## 当前顶部提示的文本。测试用。
func get_notice_text() -> String:
	return _notice_note


## 提示到期就清掉。
func _notice_expired() -> void:
	if _notice_note.is_empty():
		return
	if Time.get_ticks_msec() / 1000.0 < _notice_expires_at:
		return
	_notice_note = ""
	_notice_expires_at = 0.0


## 任务标题。拿不到定义时退回任务 id。
func _quest_title(quest_id: StringName) -> String:
	if _quest_manager != null:
		var definition := _quest_manager.get_definition(quest_id)
		if definition != null and definition.title != "":
			return definition.title
	return String(quest_id)


func _update_debug_overlay() -> void:
	var lines: Array[String] = []
	lines.append("FPS %d" % Engine.get_frames_per_second())

	if _player != null:
		var position := _player.global_position
		lines.append("位置 %.1f / %.1f / %.1f" % [position.x, position.y, position.z])
		lines.append("速度 %.2f" % _player.velocity.length())

	lines.append("时间 %s" % GameState.get_time_string())
	lines.append("天气 %s" % GameState.weather_id)

	debug_overlay.text = "\n".join(lines)


# ------------------------------------------------------------------ 背包面板
#
# 面板完全由代码搭建，和按键提示一样：内容读背包与输入映射，改键 / 换物品不用改场景。


func _panel_style(alpha: float = 0.82) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.06, 0.07, alpha)
	style.border_color = Color(1.0, 1.0, 1.0, 0.14)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	return style


func _build_inventory_panel() -> void:
	var root := Control.new()
	root.name = "InventoryRoot"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	var panel := PanelContainer.new()
	panel.name = "InventoryPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", _panel_style(0.86))
	panel.anchor_left = 0.0
	panel.anchor_right = 0.0
	panel.anchor_top = 0.5
	panel.anchor_bottom = 0.5
	panel.offset_left = 24.0
	panel.grow_horizontal = Control.GROW_DIRECTION_END
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.visible = false
	root.add_child(panel)
	_inventory_panel = panel

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "背包"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(0.92, 0.95, 0.9))
	box.add_child(title)

	_inventory_text = Label.new()
	_inventory_text.name = "InventoryText"
	_inventory_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_inventory_text.custom_minimum_size = Vector2(260.0, 0.0)
	_inventory_text.add_theme_font_size_override("font_size", 13)
	_inventory_text.add_theme_color_override("font_color", Color(0.86, 0.89, 0.86))
	box.add_child(_inventory_text)

	var footer := Label.new()
	footer.text = "数字键 1–%d 使用　·　%s 制作　·　%s 收起" % [
		HOTBAR_SLOTS, _binding_text(CRAFT_ACTION), _binding_text(INVENTORY_ACTION),
	]
	footer.add_theme_font_size_override("font_size", 11)
	footer.add_theme_color_override("font_color", Color(0.7, 0.73, 0.7))
	box.add_child(footer)

	_refresh_inventory()


func toggle_inventory() -> void:
	if _death_open or _pause_open:
		return
	_inventory_open = not _inventory_open
	if _inventory_panel != null:
		if _inventory_open:
			_refresh_inventory()
		_inventory_panel.visible = _inventory_open


func is_inventory_open() -> bool:
	return _inventory_open


## 使用背包第 index 格（0 起）。返回是否真的用掉了一件。
func use_slot(index: int) -> bool:
	if _inventory == null or index < 0 or index >= HOTBAR_SLOTS or _pause_open:
		return false
	var slots: Array = _inventory.get_slots()
	if index >= slots.size():
		return false
	var item_id: StringName = slots[index]["id"]
	if not _inventory.use_item(item_id):
		return false
	_refresh_inventory()
	return true


func _slot_index_for_key(key: InputEventKey) -> int:
	var code := key.physical_keycode if key.physical_keycode != 0 else key.keycode
	if code >= KEY_1 and code <= KEY_9:
		return code - KEY_1
	return -1


func _refresh_inventory() -> void:
	if _inventory_text == null:
		return
	if _inventory == null:
		_inventory_text.text = "背包未就绪"
		return

	var lines: Array[String] = []
	var slots: Array = _inventory.get_slots()
	for i in slots.size():
		var item_id: StringName = slots[i]["id"]
		var amount := int(slots[i]["amount"])
		var definition := _inventory.get_definition(item_id)
		var label := definition.display_name if definition != null else String(item_id)
		var suffix := "" if _inventory.can_use(item_id) else "（不可使用）"
		lines.append("%d  %s ×%d%s" % [i + 1, label, amount, suffix])

	var quests: Array = _inventory.get_quest_slots()
	if not quests.is_empty():
		lines.append("")
		lines.append("任务物品")
		for slot in quests:
			var item_id: StringName = slot["id"]
			var definition := _inventory.get_definition(item_id)
			var label := definition.display_name if definition != null else String(item_id)
			lines.append("·  %s ×%d" % [label, int(slot["amount"])])

	_inventory_text.text = "\n".join(lines) if not lines.is_empty() else "背包是空的"


# ------------------------------------------------------------------ 制作面板
#
# 与背包面板同样的做法：面板完全由代码搭建，内容读配方表与背包。
# 数字键 1–9 对应第 1–9 条配方，和背包的数字键同一套肌肉记忆。

func _build_craft_panel() -> void:
	var root := Control.new()
	root.name = "CraftRoot"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	var panel := PanelContainer.new()
	panel.name = "CraftPanel"
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", _panel_style(0.86))
	panel.anchor_left = 0.0
	panel.anchor_right = 0.0
	panel.anchor_top = 0.5
	panel.anchor_bottom = 0.5
	panel.offset_left = 24.0
	panel.grow_horizontal = Control.GROW_DIRECTION_END
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	panel.visible = false
	root.add_child(panel)
	_craft_panel = panel

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "制作"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(0.92, 0.95, 0.9))
	box.add_child(title)

	_craft_text = Label.new()
	_craft_text.name = "CraftText"
	_craft_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_craft_text.custom_minimum_size = Vector2(300.0, 0.0)
	_craft_text.add_theme_font_size_override("font_size", 13)
	_craft_text.add_theme_color_override("font_color", Color(0.86, 0.89, 0.86))
	box.add_child(_craft_text)

	var footer := Label.new()
	footer.text = "数字键 1–%d 制作　·　%s 收起" % [
		CRAFT_SLOTS, _binding_text(CRAFT_ACTION),
	]
	footer.add_theme_font_size_override("font_size", 11)
	footer.add_theme_color_override("font_color", Color(0.7, 0.73, 0.7))
	box.add_child(footer)

	_refresh_crafting()


func toggle_crafting() -> void:
	if _death_open or _pause_open:
		return
	_craft_open = not _craft_open
	if _craft_panel != null:
		if _craft_open:
			# 制作与背包、地图互斥：三个面板都用数字键，叠在一起会指错东西
			_inventory_open = false
			if _inventory_panel != null:
				_inventory_panel.visible = false
			_map_open = false
			if _map_panel != null:
				_map_panel.visible = false
			_refresh_crafting()
		_craft_panel.visible = _craft_open


func is_crafting_open() -> bool:
	return _craft_open


## 制作第 index 条配方（0 起）。返回是否真的做出来了。
func craft_slot(index: int) -> bool:
	if _crafting == null or _inventory == null or index < 0 or index >= CRAFT_SLOTS:
		return false
	var recipes: Array = _crafting.get_recipes()
	if index >= recipes.size():
		return false
	var recipe := recipes[index] as RecipeDefinition
	if recipe == null:
		return false
	if not _crafting.craft(recipe.id, _inventory):
		GameLog.info("材料不足，未制作", {"recipe": recipe.id})
	_refresh_crafting()
	return true


func _craft_index_for_key(key: InputEventKey) -> int:
	var code := key.physical_keycode if key.physical_keycode != 0 else key.keycode
	if code >= KEY_1 and code <= KEY_9:
		return code - KEY_1
	return -1


func _refresh_crafting() -> void:
	if _craft_text == null:
		return
	if _crafting == null:
		_craft_text.text = "制作系统未就绪"
		return

	var recipes: Array = _crafting.get_recipes()
	if recipes.is_empty():
		_craft_text.text = "还没有可用的配方"
		return

	var lines: Array[String] = []
	for i in mini(recipes.size(), CRAFT_SLOTS):
		var recipe := recipes[i] as RecipeDefinition
		if recipe == null:
			continue
		var summary := _crafting.describe(recipe.id, _inventory)
		var can_craft := bool(summary.get("can_craft", false))

		# 材料清单：已有的写数量，缺的写「还差几个」
		var parts: Array[String] = []
		for entry in recipe.inputs:
			var item_id := StringName(entry.get("id", &""))
			var need := int(entry.get("amount", 0))
			var have := _inventory.count_item(item_id) if _inventory != null else 0
			var definition := _inventory.get_definition(item_id) if _inventory != null else null
			var label := definition.display_name if definition != null else String(item_id)
			if have >= need:
				parts.append("%s×%d" % [label, need])
			else:
				parts.append("%s×%d（缺 %d）" % [label, need, need - have])

		var output_def := _inventory.get_definition(recipe.output_item_id) if _inventory != null else null
		var output_label := output_def.display_name if output_def != null else String(recipe.output_item_id)
		var mark := "✔" if can_craft else "·"
		lines.append("%d %s %s → %s×%d" % [i + 1, mark, recipe.display_name, output_label, recipe.output_amount])
		lines.append("    材料：%s" % ", ".join(parts))

	_craft_text.text = "\n".join(lines)


# ------------------------------------------------------------------ 死亡界面


func _build_death_screen() -> void:
	var root := Control.new()
	root.name = "DeathRoot"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.visible = false
	add_child(root)
	_death_panel = root

	var dim := ColorRect.new()
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.color = Color(0.02, 0.01, 0.01, 0.72)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_child(dim)

	var panel := PanelContainer.new()
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_theme_stylebox_override("panel", _panel_style(0.92))
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_top = 0.5
	panel.anchor_bottom = 0.5
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	root.add_child(panel)

	var margin := MarginContainer.new()
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	margin.add_theme_constant_override("margin_left", 28)
	margin.add_theme_constant_override("margin_right", 28)
	margin.add_theme_constant_override("margin_top", 22)
	margin.add_theme_constant_override("margin_bottom", 22)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = "你倒下了"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 24)
	title.add_theme_color_override("font_color", Color(0.92, 0.55, 0.45))
	box.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "深林没有放过你。"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.add_theme_font_size_override("font_size", 13)
	subtitle.add_theme_color_override("font_color", Color(0.78, 0.8, 0.78))
	box.add_child(subtitle)

	var hint := Label.new()
	hint.text = "R 重生　·　L 读取存档　·　Q 退出"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 13)
	hint.add_theme_color_override("font_color", Color(0.96, 0.84, 0.58))
	box.add_child(hint)


func show_death_screen() -> void:
	if _pause_open:
		close_pause_menu()
	close_document()
	_death_open = true
	# 死亡时收起所有其它面板，避免叠在死亡界面上
	_inventory_open = false
	if _inventory_panel != null:
		_inventory_panel.visible = false
	_craft_open = false
	if _craft_panel != null:
		_craft_panel.visible = false
	_map_open = false
	if _map_panel != null:
		_map_panel.visible = false
	_show_controls_hint(false)
	update_compass()
	if _death_panel != null:
		_death_panel.visible = true


func hide_death_screen() -> void:
	_death_open = false
	if _death_panel != null:
		_death_panel.visible = false


func is_death_screen_open() -> bool:
	return _death_open


func _handle_death_input(event: InputEvent) -> void:
	if not (event is InputEventKey) or not event.is_pressed():
		return
	var key := event as InputEventKey
	if key.is_echo():
		return
	var code := key.physical_keycode if key.physical_keycode != 0 else key.keycode
	match code:
		KEY_R:
			respawn_requested.emit()
		KEY_L:
			load_requested.emit()
		KEY_Q:
			quit_requested.emit()


# ------------------------------------------------------------------ 地图与指南针


func _build_compass() -> void:
	var bar := CompassBar.new()
	bar.name = "CompassBar"
	bar.anchor_left = 0.5
	bar.anchor_right = 0.5
	# 放在任务目标行下面：顶正中是 QuestLabel 的位置，叠上去两边都看不清
	bar.offset_left = -190.0
	bar.offset_right = 190.0
	bar.offset_top = 62.0
	bar.offset_bottom = 114.0
	bar.visible = false
	add_child(bar)
	_compass_bar = bar


func _build_map() -> void:
	var panel := MapPanel.new()
	panel.name = "MapPanel"
	panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	panel.visible = false
	add_child(panel)
	_map_panel = panel


## 逐帧更新方位与可见性。按住 C 显示，松开即收起。
##
## 方位**始终**更新，与可见性无关：隐藏时不更新的话，下次按 C 会先看到上一帧的旧读数。
func update_compass() -> void:
	if _compass_bar == null:
		return
	_compass_bar.set_bearing(_player_bearing())
	var held := Input.is_action_pressed(COMPASS_ACTION)
	_compass_bar.visible = (held or _compass_forced) and not _map_open \
		and not _death_open and not _inventory_open and not _pause_open and not _document_open


## 玩家朝向 → 方位角（0 = 北，顺时针）。
##
## Godot 里玩家面向 -Z（北），鼠标右转使 yaw 变负；所以方位是 -yaw。
## 取反这一步很容易写错，测试里用「面向东 = 90°」钉住。
func _player_bearing() -> float:
	if _player == null:
		return 0.0
	return fposmod(-rad_to_deg(_player.global_rotation.y), 360.0)


func get_compass_bearing() -> float:
	return _compass_bar.get_bearing() if _compass_bar != null else 0.0


func is_compass_visible() -> bool:
	return _compass_bar != null and _compass_bar.visible


## 抓图与测试用：绕过「按住 C」直接控制显示。
func set_compass_forced(value: bool) -> void:
	_compass_forced = value
	update_compass()


func toggle_map() -> void:
	if _death_open or _pause_open:
		return
	_map_open = not _map_open
	if _map_open:
		# 地图与背包互斥：两个全屏/半屏面板叠在一起谁也看不清
		_inventory_open = false
		if _inventory_panel != null:
			_inventory_panel.visible = false
		_craft_open = false
		if _craft_panel != null:
			_craft_panel.visible = false
		if _map_panel != null:
			_map_panel.set_landmarks(_map_landmarks())
			_map_panel.set_fast_travel_points(_fast_travel_menu_entries(_fast_travel_points()))
	if _map_panel != null:
		_map_panel.visible = _map_open
	update_compass()


func is_map_open() -> bool:
	return _map_open


func get_map_landmark_names() -> Array[String]:
	if _map_panel == null:
		return []
	return _map_panel.get_landmark_names()


## 地图上的全部地标条目（{id, name, pos, kind}）。测试用。
func get_map_landmark_entries() -> Array:
	if _map_panel == null:
		return []
	return _map_panel.get_landmark_entries()


## 地图上的地标。
##
## 溪谷与山脊的坐标直接取自 TerrainField，而不是抄一份常量——
## 地形参数一改，地图跟着变，不会出现「地图上写着溪谷、游戏里却是山」。
func _map_landmarks() -> Array:
	var landmarks: Array = []
	var world := get_tree().get_first_node_in_group(&"chunked_world") as ChunkedWorld

	var creek_x := 11.0
	var ridge_z := -340.0
	if world != null and world.field != null:
		creek_x = world.field.creek_center_x
		ridge_z = world.field.ridge_center_z

	landmarks.append({
		"id": &"camp", "name": String(FIXED_LANDMARKS[&"camp"]["name"]),
		"pos": Vector2.ZERO, "kind": "safe",
	})
	landmarks.append({
		"id": &"creek", "name": String(FIXED_LANDMARKS[&"creek"]["name"]),
		"pos": Vector2(creek_x, 60.0), "kind": "terrain",
	})
	landmarks.append({
		"id": &"ridge", "name": String(FIXED_LANDMARKS[&"ridge"]["name"]),
		"pos": Vector2(0.0, ridge_z), "kind": "terrain",
	})

	# 隐藏地点只有真被发现后才画上纸面（位置与 ranger_camp.tscn 一致）
	if GameState.is_location_discovered(&"ranger_camp"):
		landmarks.append({
			"id": &"ranger_camp", "name": "猎人营地遗址",
			"pos": Vector2(142.0, -168.0), "kind": "discovery",
		})

	# 守林站是主区域，但同样要走过一次才上图（地图随探索绘制）
	if GameState.is_location_discovered(&"ranger_station"):
		landmarks.append({
			"id": &"ranger_station", "name": "废弃守林站",
			"pos": Vector2(40.0, -240.0), "kind": "discovery",
		})

	# 雾林里那处隐藏地点（北界灯龛）：和猎人营地遗址一个规矩——
	# 只有真被发现后才画上纸面。**位置从节点读**，不抄一份坐标：
	# 抄的那份迟早会跟场景里摆的对不上，而地图上会出现一个不存在的地方。
	var niche := _find_location_trigger(&"fog_lamp_niche")
	if niche != null and GameState.is_location_discovered(&"fog_lamp_niche"):
		landmarks.append({
			"id": &"fog_lamp_niche",
			"name": niche.display_name if niche.display_name != "" else "北界灯龛",
			"pos": Vector2(niche.global_position.x, niche.global_position.z),
			"kind": "discovery",
		})

	# 生态区里的地点（雾林的地标）：位置**从地点节点读**，不抄一份坐标——
	# 抄的那份迟早会跟表对不上，而地图上会出现一个不存在的地标。
	landmarks.append_array(_region_site_landmarks())

	# 望远镜记下的地标：位置同样从节点读。
	landmarks.append_array(_recorded_landmarks())
	return landmarks


## 用望远镜记下的地标。
##
## **它与「发现」是两种东西**：发现是走到跟前才有的事
## （进地点表、发奖励、解锁快速旅行）；记下只是「我在这儿看见过那个」。
## 所以画法不一样、颜色不一样——图上分得出「到过的」与「看见过的」。
func _recorded_landmarks() -> Array:
	var result: Array = []
	for node in get_tree().get_nodes_in_group(FieldRecordable.GROUP):
		var recordable := node as FieldRecordable
		if recordable == null or not recordable.is_recorded():
			continue
		result.append({
			"id": recordable.record_id,
			"name": recordable.landmark_name(),
			"pos": Vector2(recordable.global_position.x, recordable.global_position.z),
			"kind": "recorded",
		})
	return result


## 按 id 找场景里的地点触发器。地图要读它的位置与名字——
## 「地图上的坐标」与「世界里的那处地方」必须是同一个数。
func _find_location_trigger(location_id: StringName) -> LocationTrigger:
	for node in get_tree().get_nodes_in_group(&"location_trigger"):
		var trigger := node as LocationTrigger
		if trigger != null and trigger.location_id == location_id:
			return trigger
	return null


## 已经发现的生态区地点。资源点不上图（采过就没了，不是地标）。
##
## **据点画成「safe」**：它和主营地是同一种东西——
## 玩家歇过脚、倒下会回来的地方。图上换个颜色才分得清「地标」与「落脚点」。
func _region_site_landmarks() -> Array:
	var result: Array = []
	var sites := get_tree().get_first_node_in_group(&"region_sites") as RegionSites
	if sites == null:
		return result
	for site in sites.all_sites():
		if site.is_resource():
			continue
		if not GameState.is_location_discovered(site.id):
			continue
		result.append({
			"id": site.id, "name": site.display_name,
			"pos": Vector2(site.x, site.z),
			"kind": "safe" if site.is_camp() else "discovery",
		})
	return result


# ------------------------------------------------------------------ 快速旅行


## 当前可用的快速旅行落脚点。
func _fast_travel_points() -> Array[FastTravelPoint]:
	var fast_travel := _find_fast_travel()
	if fast_travel == null:
		return []
	return fast_travel.available_points()


func _find_fast_travel() -> FastTravel:
	for node in get_tree().get_nodes_in_group(&"fast_travel"):
		var fast_travel := node as FastTravel
		if fast_travel != null:
			return fast_travel
	return null


## 传送到第 index 个落脚点（0 起）。返回是否真的去了。
##
## 传送完把地图关上：玩家接着要走路了，地图挡着路。
func _fast_travel_to(index: int) -> bool:
	var points := _fast_travel_points()
	if index < 0 or index >= points.size():
		return false
	var fast_travel := _find_fast_travel()
	if fast_travel == null:
		return false
	if not fast_travel.travel_to(points[index]):
		return false
	if _map_open:
		toggle_map()
	show_notice("已到达%s" % points[index].display_name, 3.0)
	return true


## 地图上画的快速旅行落脚点。每项 {id, name, pos: Vector2（世界 XZ）}。
##
## 位置直接取自场景里的落脚点标记，**不抄一份坐标**——
## 抄的那份迟早会跟场景对不上。
func _fast_travel_menu_entries(points: Array[FastTravelPoint]) -> Array:
	var entries: Array = []
	for point in points:
		entries.append({
			"id": point.fast_travel_id,
			"name": point.display_name,
			"pos": Vector2(point.global_position.x, point.global_position.z),
		})
	return entries


# ------------------------------------------------------------------ 暂停与设置


func _make_center_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", _panel_style(0.94))
	panel.anchor_left = 0.5
	panel.anchor_right = 0.5
	panel.anchor_top = 0.5
	panel.anchor_bottom = 0.5
	panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	return panel


func _make_panel_box(panel: PanelContainer) -> VBoxContainer:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 26)
	margin.add_theme_constant_override("margin_right", 26)
	margin.add_theme_constant_override("margin_top", 20)
	margin.add_theme_constant_override("margin_bottom", 20)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)
	return box


func _make_button(text: String, callback: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(230.0, 34.0)
	button.add_theme_font_size_override("font_size", 14)
	button.pressed.connect(callback)
	return button


func _make_slider(minimum: float, maximum: float, step: float, value: float) -> HSlider:
	var slider := HSlider.new()
	slider.min_value = minimum
	slider.max_value = maximum
	slider.step = step
	slider.value = value
	slider.custom_minimum_size = Vector2(180.0, 20.0)
	return slider


func _labeled_row(text: String, control: Control) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	var label := Label.new()
	label.text = text
	label.custom_minimum_size = Vector2(108.0, 0.0)
	label.add_theme_font_size_override("font_size", 13)
	row.add_child(label)
	row.add_child(control)
	return row


func _build_pause_menu() -> void:
	var root := Control.new()
	root.name = "PauseRoot"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_STOP
	root.visible = false
	add_child(root)
	_pause_panel = root

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.02, 0.03, 0.6)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(dim)

	# 主菜单
	var menu := _make_center_panel()
	root.add_child(menu)
	_pause_menu_box = menu
	var box := _make_panel_box(menu)

	var title := Label.new()
	title.text = "暂停"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 22)
	title.add_theme_color_override("font_color", Color(0.92, 0.95, 0.9))
	box.add_child(title)

	box.add_child(_make_button("继续游戏", close_pause_menu))
	box.add_child(_make_button("设置", open_settings))
	box.add_child(_make_button("保存进度", _on_save_pressed))
	box.add_child(_make_button("退出游戏", _on_quit_pressed))

	var hint := Label.new()
	hint.text = "%s 继续游戏" % _binding_text(&"pause")
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.7, 0.73, 0.7))
	box.add_child(hint)

	# 设置页（覆盖在主菜单上）
	var settings := _make_center_panel()
	settings.visible = false
	root.add_child(settings)
	_settings_panel = settings
	var sbox := _make_panel_box(settings)

	var stitle := Label.new()
	stitle.text = "设置"
	stitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	stitle.add_theme_font_size_override("font_size", 22)
	stitle.add_theme_color_override("font_color", Color(0.92, 0.95, 0.9))
	sbox.add_child(stitle)

	_sensitivity_slider = _make_slider(
		0.0005, 0.006, 0.0001, SettingsManager.mouse_sensitivity)
	sbox.add_child(_labeled_row("鼠标灵敏度", _sensitivity_slider))
	_sensitivity_slider.value_changed.connect(
		func(value: float) -> void: SettingsManager.set_mouse_sensitivity(value))

	_fov_slider = _make_slider(60.0, 100.0, 1.0, SettingsManager.field_of_view)
	sbox.add_child(_labeled_row("视野", _fov_slider))
	_fov_slider.value_changed.connect(
		func(value: float) -> void: SettingsManager.set_field_of_view(value))

	_volume_slider = _make_slider(0.0, 1.0, 0.05, SettingsManager.master_volume)
	sbox.add_child(_labeled_row("主音量", _volume_slider))
	_volume_slider.value_changed.connect(
		func(value: float) -> void: SettingsManager.set_master_volume(value))

	# 画质档位。低 → 高，切换即时生效（地形密度除外，见提示）。
	_quality_option = OptionButton.new()
	_quality_option.custom_minimum_size = Vector2(180.0, 28.0)
	for preset_id in QualityManager.preset_ids():
		var preset := QualityManager.preset_by_id(preset_id)
		if preset == null:
			continue
		_quality_option.add_item(preset.display_name)
		_quality_option.set_item_metadata(_quality_option.item_count - 1, preset_id)
	_quality_option.item_selected.connect(_on_quality_selected)
	sbox.add_child(_labeled_row("画质", _quality_option))

	_quality_hint = Label.new()
	_quality_hint.add_theme_font_size_override("font_size", 11)
	_quality_hint.add_theme_color_override("font_color", Color(0.72, 0.76, 0.72))
	_quality_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sbox.add_child(_quality_hint)
	_refresh_quality_hint()

	_invert_check = CheckButton.new()
	_invert_check.text = "反转 Y 轴"
	_invert_check.button_pressed = SettingsManager.invert_y
	sbox.add_child(_invert_check)
	_invert_check.toggled.connect(
		func(value: bool) -> void: SettingsManager.set_invert_y(value))

	_third_person_check = CheckButton.new()
	_third_person_check.text = "第三人称视角"
	_third_person_check.button_pressed = SettingsManager.third_person
	sbox.add_child(_third_person_check)
	_third_person_check.toggled.connect(
		func(value: bool) -> void: SettingsManager.set_third_person(value))

	sbox.add_child(_make_button("返回", close_settings))


func open_pause_menu() -> void:
	if _death_open or _pause_open:
		return
	close_document()
	_pause_open = true
	# 其它面板一律收起，避免叠在菜单上
	_inventory_open = false
	if _inventory_panel != null:
		_inventory_panel.visible = false
	_craft_open = false
	if _craft_panel != null:
		_craft_panel.visible = false
	_map_open = false
	if _map_panel != null:
		_map_panel.visible = false
	_show_controls_hint(false)
	_settings_open = false
	_refresh_settings_fields()
	_pause_menu_box.visible = true
	_settings_panel.visible = false
	_pause_panel.visible = true
	get_tree().paused = true
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	update_compass()


func close_pause_menu() -> void:
	if not _pause_open:
		return
	_pause_open = false
	_settings_open = false
	_pause_panel.visible = false
	_settings_panel.visible = false
	get_tree().paused = false
	_focus_text = ""


func is_pause_open() -> bool:
	return _pause_open


func open_settings() -> void:
	if not _pause_open:
		return
	_settings_open = true
	_refresh_settings_fields()
	_pause_menu_box.visible = false
	_settings_panel.visible = true


func close_settings() -> void:
	_settings_open = false
	_settings_panel.visible = false
	_pause_menu_box.visible = true


func is_settings_open() -> bool:
	return _settings_open


## 用 SettingsManager 的当前值回填控件。
##
## 用 set_value_no_signal 而不是直接赋 value：后者会触发 value_changed，
## 把「打开面板」变成一次设置写入（还会反复写 settings.cfg）。
func _refresh_settings_fields() -> void:
	if _sensitivity_slider != null:
		_sensitivity_slider.set_value_no_signal(SettingsManager.mouse_sensitivity)
	if _fov_slider != null:
		_fov_slider.set_value_no_signal(SettingsManager.field_of_view)
	if _volume_slider != null:
		_volume_slider.set_value_no_signal(SettingsManager.master_volume)
	if _invert_check != null:
		_invert_check.set_pressed_no_signal(SettingsManager.invert_y)
	if _third_person_check != null:
		_third_person_check.set_pressed_no_signal(SettingsManager.third_person)
	if _quality_option != null:
		_select_quality(SettingsManager.quality_preset)
	_refresh_quality_hint()


## 切画质档位。
##
## **落盘与生效分开**：生效由 `QualityManager` 做（它才知道每个旋钮该落到引擎哪里），
## 这里只负责存档与提示。
func _on_quality_selected(index: int) -> void:
	var preset_id: StringName = _quality_option.get_item_metadata(index)
	if not QualityManager.apply_preset_id(preset_id):
		return
	SettingsManager.set_quality_preset(preset_id)
	_refresh_quality_hint()


## 回填当前档位。`OptionButton.select()` **不发** `item_selected`，
## 所以这里不会把「打开面板」变成一次切档。
func _select_quality(preset_id: StringName) -> void:
	for index in _quality_option.item_count:
		if StringName(_quality_option.get_item_metadata(index)) == preset_id:
			_quality_option.select(index)
			return


## 地形密度这一项是**下次启动才生效**的（改了要重建全部区块）。
## 不说清楚，玩家会以为设置没生效。
func _refresh_quality_hint() -> void:
	if _quality_hint == null:
		return
	if QualityManager.is_terrain_pending():
		_quality_hint.text = "地形密度与远景树下次启动生效（其余立即生效）"
	else:
		_quality_hint.text = ""


func _on_save_pressed() -> void:
	save_requested.emit()


func _on_quit_pressed() -> void:
	quit_requested.emit()


# ------------------------------------------------------------------ 阅读界面


func _build_document_panel() -> void:
	var root := Control.new()
	root.name = "DocumentRoot"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.visible = false
	add_child(root)
	_document_panel = root

	var dim := ColorRect.new()
	dim.color = Color(0.02, 0.02, 0.03, 0.62)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(dim)

	var panel := _make_center_panel()
	panel.custom_minimum_size = Vector2(540.0, 0.0)
	root.add_child(panel)
	var box := _make_panel_box(panel)

	_document_title = Label.new()
	_document_title.name = "DocumentTitle"
	_document_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	_document_title.add_theme_font_size_override("font_size", 19)
	_document_title.add_theme_color_override("font_color", Color(0.95, 0.88, 0.72))
	box.add_child(_document_title)

	_document_body = Label.new()
	_document_body.name = "DocumentBody"
	_document_body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_document_body.custom_minimum_size = Vector2(480.0, 0.0)
	_document_body.add_theme_font_size_override("font_size", 13)
	_document_body.add_theme_color_override("font_color", Color(0.88, 0.9, 0.86))
	box.add_child(_document_body)

	var hint := Label.new()
	hint.text = "%s 收起" % _binding_text(&"pause")
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.7, 0.73, 0.7))
	box.add_child(hint)


## 发现一处地方：把那段话打开给玩家读。
##
## **发现文案以前是死的**：触发器一直带着 `discovery_text`，
## 地点闸门也要求地标必须有它，但全仓库没有任何一处订阅 `location_discovered`——
## 玩家走到地方只会看到一行区域名，那段话从来没出现过。
## 「声明了但没接上」是最难自己发现的一类错：它看起来和「已经有了」一模一样。
func _on_location_discovered(
		_location_id: StringName, display_name: String, discovery_text: String) -> void:
	show_notice("发现：%s" % display_name, 4.0)
	if discovery_text.strip_edges() != "":
		show_document(display_name, discovery_text)


## 显示一段文本。交互物与背包都通过 EventBus.document_opened 调到这里。
func show_document(title: String, body: String) -> void:
	_document_open = true
	if _document_title != null:
		_document_title.text = title
	if _document_body != null:
		_document_body.text = body
	# 阅读时收起其它面板，避免叠字
	_inventory_open = false
	if _inventory_panel != null:
		_inventory_panel.visible = false
	_craft_open = false
	if _craft_panel != null:
		_craft_panel.visible = false
	_map_open = false
	if _map_panel != null:
		_map_panel.visible = false
	if _document_panel != null:
		_document_panel.visible = true
	update_compass()


func close_document() -> void:
	_document_open = false
	if _document_panel != null:
		_document_panel.visible = false


func is_document_open() -> bool:
	return _document_open


func get_document_title() -> String:
	return _document_title.text if _document_title != null else ""


func get_document_body() -> String:
	return _document_body.text if _document_body != null else ""
