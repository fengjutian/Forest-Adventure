extends Node
## 设置管理：鼠标灵敏度、视野、体积等玩家设置，持久化到 user://settings.cfg。
##
## 存档只记录游戏进度；设置独立保存，不随游戏存档版本迁移。

const SETTINGS_PATH := "user://settings.cfg"
const SECTION := "settings"

const DEFAULT_MOUSE_SENSITIVITY := 0.002
const DEFAULT_FIELD_OF_VIEW := 75.0
const DEFAULT_MASTER_VOLUME := 0.8
## 默认第三人称：玩家看得见自己的角色（docs/game-design.md §4.1 的视角约定）。
const DEFAULT_THIRD_PERSON := true
## 默认画质档位。**「高」= 引入档位系统之前的默认设置**，
## 所以老玩家的观感与帧时间不变。
const DEFAULT_QUALITY_PRESET := &"high"

signal settings_changed()

var mouse_sensitivity: float = DEFAULT_MOUSE_SENSITIVITY
var field_of_view: float = DEFAULT_FIELD_OF_VIEW
var master_volume: float = DEFAULT_MASTER_VOLUME
var invert_y: bool = false
var third_person: bool = DEFAULT_THIRD_PERSON
## 画质档位 id（docs/quality-tiers.md）。落在 `QualityManager` 的预设里。
var quality_preset: StringName = DEFAULT_QUALITY_PRESET


func _ready() -> void:
	load_settings()


func load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) != OK:
		GameLog.warn("设置文件不存在，使用默认值", {"path": SETTINGS_PATH})
		_apply_master_volume()
		save_settings()
		return

	mouse_sensitivity = float(config.get_value(SECTION, "mouse_sensitivity", DEFAULT_MOUSE_SENSITIVITY))
	field_of_view = float(config.get_value(SECTION, "field_of_view", DEFAULT_FIELD_OF_VIEW))
	master_volume = float(config.get_value(SECTION, "master_volume", DEFAULT_MASTER_VOLUME))
	invert_y = bool(config.get_value(SECTION, "invert_y", false))
	third_person = bool(config.get_value(SECTION, "third_person", DEFAULT_THIRD_PERSON))
	quality_preset = StringName(
		str(config.get_value(SECTION, "quality_preset", String(DEFAULT_QUALITY_PRESET)))
	)
	# **读出来就得用上**：只读不应用的话，存档里的音量在启动时会被忽略，
	# 玩家改完音量重启，游戏又变回引擎默认的满音量。
	_apply_master_volume()
	settings_changed.emit()


func save_settings() -> bool:
	var config := ConfigFile.new()
	config.set_value(SECTION, "mouse_sensitivity", mouse_sensitivity)
	config.set_value(SECTION, "field_of_view", field_of_view)
	config.set_value(SECTION, "master_volume", master_volume)
	config.set_value(SECTION, "invert_y", invert_y)
	config.set_value(SECTION, "third_person", third_person)
	config.set_value(SECTION, "quality_preset", String(quality_preset))

	var err := config.save(SETTINGS_PATH)
	if err != OK:
		GameLog.error("设置保存失败", {"path": SETTINGS_PATH, "error": err})
		return false
	return true


func set_mouse_sensitivity(value: float) -> void:
	mouse_sensitivity = clampf(value, 0.0002, 0.01)
	save_settings()
	settings_changed.emit()


func set_field_of_view(value: float) -> void:
	field_of_view = clampf(value, 50.0, 110.0)
	save_settings()
	settings_changed.emit()


func set_master_volume(value: float) -> void:
	master_volume = clampf(value, 0.0, 1.0)
	_apply_master_volume()
	save_settings()
	settings_changed.emit()


## 把主音量写到总线 0（Master）。
##
## 音量 0 时不能写成 -inf（`linear_to_db(0)`），总线会变成静音且不可恢复；
## 用一个极小的下限代替，实际听感一样，但总线始终可用。
func _apply_master_volume() -> void:
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(master_volume, 0.0001)))


func set_invert_y(value: bool) -> void:
	invert_y = value
	save_settings()
	settings_changed.emit()


func set_third_person(value: bool) -> void:
	third_person = value
	save_settings()
	settings_changed.emit()


## 切画质档位。**只管落盘**，实际生效由 `QualityManager` 做——
## 它才知道每个旋钮该落到引擎的哪里。
func set_quality_preset(value: StringName) -> void:
	quality_preset = value
	save_settings()
	settings_changed.emit()


func to_dict() -> Dictionary:
	return {
		"mouse_sensitivity": mouse_sensitivity,
		"field_of_view": field_of_view,
		"master_volume": master_volume,
		"invert_y": invert_y,
		"third_person": third_person,
		"quality_preset": String(quality_preset),
	}
