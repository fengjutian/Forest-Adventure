class_name FieldRecordable
extends Node3D
## 一个「可以从远处看见、并用相机记录下来」的地标。
##
## **它和地点触发器不是一回事**：
## `LocationTrigger` 管的是「走到跟前才发现」（进存档、发发现奖励、解锁快速旅行）；
## 本组件管的是「远远看见就记一笔」（只写一个世界旗标，只在纸地图上多一个点）。
## 两件事刻意不合并——**记下来不等于到过**。
##
## **位置只有这一份**：本节点挂在哪儿，地标就在哪儿。
## 地图上那个点、相机对焦的那个点，都从这里读。
## 抄一份坐标的话，地图上迟早会出现一个不存在的地标——
## 而那时没有任何报错会响。
##
## **「能看见」与「够得着」是两回事**：站在它面前当然看得见，
## 但那时候记它没有意义（走过去就发现了）。所以相机有距离下限。

## 分组。相机靠它找目标。
const GROUP := &"field_recordable"

## 稳定 ID。记录旗标的键由它拼出来（`recorded_<id>`）。
@export var record_id: StringName = &""
## 显示名。地图上那个点旁边写的就是它。
@export var display_name: String = ""
## 相机该瞄准的高度（离地多少米）。
##
## **不是随便定的**：瞄的是地标的上半截，不是它的脚。
## 瞄脚的话，远处那个点会被地面和灌木挡住，
## 于是「明明看得见却记不下来」。
@export var focus_height: float = 5.0
## 能不能被记录。关掉它 = 这个地标只当摆设，不进相机的取景范围。
@export var recordable: bool = true


func _ready() -> void:
	add_to_group(GROUP)
	if record_id == &"":
		GameLog.error("可记录地标缺 record_id", {"node": name})
		return
	if display_name == "":
		# 显示名可以留空——名字是给人看的，好记就行。
		# 但留空会让地图上出现一个没有字的光点。
		GameLog.warn("可记录地标没有显示名", {"record_id": record_id})


## 相机对焦的那个点（世界坐标）。
func focus_point() -> Vector3:
	return global_position + Vector3(0.0, focus_height, 0.0)


## 记录之后置上的世界旗标。
##
## **旗标进存档**（`GameState.world_flags`），所以读档回来这个点还在图上。
func flag_key() -> StringName:
	return StringName("recorded_%s" % record_id)


## 这个地标是不是已经记下来了。
func is_recorded() -> bool:
	return GameState.get_flag(flag_key(), false)


## 地图上写的名字。
func landmark_name() -> String:
	if display_name != "":
		return display_name
	return String(record_id)


## 记下来。返回 true = 这次真的记上了。
func record() -> bool:
	if record_id == &"" or is_recorded():
		return false
	GameState.set_flag(flag_key(), true)
	GameLog.info("记下地标", {"record_id": record_id, "name": landmark_name()})
	EventBus.landmark_recorded.emit(record_id, landmark_name())
	return true
