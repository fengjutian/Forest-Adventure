extends SceneTree
## 生成资产的导入检查器命令行入口（docs/forest-pipeline-spec.md §8）。
##
## 用法：
##
## ~~~
## godot --headless --path game --script res://tests/asset_check.gd
## godot --headless --path game --script res://tests/asset_check.gd -- --manifest <path> --spec <path>
## ~~~
##
## 退出码：0 = 没有 P0/P1；1 = 有 P0 或 P1；2 = 用法错误；3 = 执行超时。
##
## 检查逻辑在 `game/scripts/world/asset_validator.gd`，
## 这里只做参数解析与结果打印——逻辑要能被冒烟测试直接调用。

const DEFAULT_MANIFEST := "res://assets/generated/pine_valley/manifest.json"
const DEFAULT_SPEC := "res://../tools/forest_generator/presets/pine_valley.json"

## 看门狗超时（秒）。
##
## **这一段是被一次真实挂死逼出来的**：`_initialize()` 里只要有一处脚本报错，
## GDScript 会当场中断整个函数，后面的 `quit()` 永远轮不到执行——
## SceneTree 照常进入主循环，进程就一直转下去，CI 上表现为「卡住了」而不是「失败了」。
## 挂一个定时器兜底，保证无论怎么出错进程都会退出，并给出非零退出码。
const WATCHDOG_SECONDS := 60.0

var _finished := false


func _initialize() -> void:
	# 看门狗先挂上：后面任何一步出错中断了 _initialize，它也能把进程带出来。
	var timer := create_timer(WATCHDOG_SECONDS)
	timer.timeout.connect(_on_watchdog)
	_run()


func _on_watchdog() -> void:
	if _finished:
		return
	print("[error] 检查器执行超过 %d 秒仍未完成，强制退出" % int(WATCHDOG_SECONDS))
	quit(3)


func _run() -> void:
	var args := _parse_args(OS.get_cmdline_user_args())
	if args.has("help"):
		print("用法：godot --headless --path game --script res://tests/asset_check.gd -- [--manifest <路径>] [--spec <路径>] [--verbose]")
		_finished = true
		quit(0)
		return

	var manifest_path := str(args.get("manifest", DEFAULT_MANIFEST))
	var spec_path := str(args.get("spec", DEFAULT_SPEC))
	var verbose := args.has("verbose")

	print("=== 生成资产导入检查 ===")
	print("manifest：%s" % manifest_path)
	print("SceneSpec：%s" % spec_path)

	var result := AssetValidator.validate(manifest_path, spec_path, verbose)
	var issues: Array = result.get("issues", [])
	var summary: Dictionary = result.get("summary", {})

	for issue: Dictionary in issues:
		print("  [%s] 检查项 %d：%s" % [
			str(issue.get("level", "")), int(issue.get("check", 0)), str(issue.get("message", "")),
		])

	print("--- 结果 ---")
	print("检查项 %d 条，P0 %d / P1 %d / P2 %d" % [
		int(result.get("checks_run", 0)),
		int(summary.get("P0", 0)), int(summary.get("P1", 0)), int(summary.get("P2", 0)),
	])
	_finished = true
	if bool(result.get("ok", false)):
		print("通过")
		quit(0)
	else:
		print("未通过：有 P0 或 P1")
		quit(1)


## 解析 `--key value` 形式的参数。
static func _parse_args(args: PackedStringArray) -> Dictionary:
	var result: Dictionary = {}
	var index := 0
	while index < args.size():
		var token := args[index]
		if token == "--help" or token == "-h":
			result["help"] = true
			index += 1
			continue
		if token == "--verbose":
			result["verbose"] = true
			index += 1
			continue
		if token.begins_with("--") and index + 1 < args.size():
			result[token.substr(2)] = args[index + 1]
			index += 2
			continue
		index += 1
	return result
