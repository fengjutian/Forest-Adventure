extends Node
## 冒烟测试的看门狗：把「挂死」变成「失败」。
##
## **为什么需要它**：GDScript 编译失败时，Godot 会把错误打进日志，
## 但**场景照常加载、照常运行**——测试一条都没跑，
## 而场景里没有任何退出逻辑，进程就一直转到超时才被发现。
##
## 表现是「挂死」而不是「失败」：2026-12-22 就踩过一次——
## `_test_skeletal_character` 里同一个函数写了两遍 `var roughness`，
## GDScript 不允许同作用域重复声明，整个脚本编译不过；
## 冒烟场景照常加载，测试一条没跑，进程本地挂了十五分钟才被发现
## （CI 那边靠 `timeout 900` 兜底，但那也要等十五分钟才知道出事了）。
##
## 看门狗自己是**另一个脚本**：主脚本编译失败时它照样编译得过、照样跑。
##
## 坐标靠两个 meta 标记（打在冒烟场景的根节点上）：
## - `smoke_started`：主脚本 `_ready()` 开头打。**没打 = 主脚本编译失败。**
## - `smoke_finished`：主脚本跑完打。没打 = 跑到一半卡住了。
##
## 跑法：
##     godot --headless --path game res://tests/test_smoke.tscn
##
## 调时限（测看门狗本身时用，省得干等）：
##     godot --headless --path game res://tests/test_smoke.tscn -- --watchdog-seconds=15

## 时限上限。冒烟测试正常 21 秒跑完（1120 项），
## 300 秒足够宽松，又不至于让人干等太久。
const TIMEOUT_SECONDS := 300.0

const START_META := "smoke_started"
const FINISH_META := "smoke_finished"


func _ready() -> void:
	# 先让一帧过去：子节点的 `_ready()` 排在父节点之前，
	# 主脚本的标记要等它的 `_ready()` 跑完才有。
	await get_tree().process_frame
	var root := get_parent()
	if root == null:
		return

	var limit := _timeout_seconds()
	var deadline := Time.get_ticks_msec() + int(limit * 1000.0)

	while not root.has_meta(START_META):
		if Time.get_ticks_msec() >= deadline:
			push_error("冒烟测试脚本没跑起来（缺 %s 标记）——多半是编译失败" % START_META)
			get_tree().quit(1)
			return
		await get_tree().process_frame

	while not root.has_meta(FINISH_META):
		if Time.get_ticks_msec() >= deadline:
			push_error("冒烟测试超过 %.0f 秒还没跑完" % limit)
			get_tree().quit(1)
			return
		await get_tree().process_frame


## 时限：默认 300 秒，可用命令行覆盖。
func _timeout_seconds() -> float:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--watchdog-seconds="):
			var raw := arg.substr(len("--watchdog-seconds="))
			if raw.is_valid_int():
				return float(raw.to_int())
			if "." in raw:
				return raw.to_float()
	return TIMEOUT_SECONDS
