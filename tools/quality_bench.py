"""画质档位对比（docs/quality-tiers.md）。

**它回答的问题**：M4 退出条件写着「最低配置达到 30 FPS」，
但「最低配置」这四个字在定下来之前，谁也不知道游戏在弱机器上是什么表现。
这个工具把**同一台机器上各档的长跑结果放在一起比**，
给出「每档离 30 FPS 的预算还有多远」——余量倍数就是这台机器还能慢多少。

**必须同模式比较**：`--headless` 用的是空渲染器，
量到的帧时间只含逻辑与流式加载的开销，**不代表渲染性能**。
把无头数字和带窗口数字放在一起比，是本仓库明确记录过的错误做法
（docs/performance-and-stability.md）。这个工具会直接拒绝。

**必须关掉垂直同步**：开着同步时帧时间被刷新率钉死
（60 Hz 屏上恒定 16.6 ms），三档测出来**一模一样**——
真实渲染开销的差别全被同步吞掉。这个工具同样会直接拒绝。

**必须覆盖同一段内容**：某一档跑到的内容比另一档多，
它的帧时间就不是「这一档的开销」，而是「这一档 + 那些额外内容」的开销——
比出来的结论是假的。覆盖证据由长跑脚本写进结果，
这里拿它对照**区表**（单一事实源）逐档核对，
缺哪个区就报错（docs/performance-and-stability.md §7.5）。

用法::

    python tools/quality_bench.py build/perf/soak_low.json build/perf/soak_medium.json
    python tools/quality_bench.py --dir build/perf --pattern "soak_windowed_*.json"
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from perf_baseline import coverage_seconds, gpu_state, required_regions, summarize  # noqa: E402

#: 30 FPS 的帧时间上限（毫秒）。
BUDGET_30FPS_MS = 1000.0 / 30.0


def load_runs(paths: list[Path]) -> list[dict]:
    """读长跑结果，汇总成一份可比的表。"""
    runs: list[dict] = []
    for path in paths:
        if not path.is_file():
            print(f"[error] 文件不存在：{path}")
            continue
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            print(f"[error] {path.name} 不是合法的 JSON：{error}")
            continue
        summary = summarize(payload)
        runs.append(
            {
                "path": path,
                # 档位 id 来自长跑结果里的 `quality` 字段（summarize 已解析）。
                "tier": summary.quality or "?",
                "mode": summary.mode,
                "vsync": summary.vsync_enabled,
                "summary": summary,
            }
        )
    return runs


def check_comparable(runs: list[dict]) -> list[str]:
    """这批结果能不能放在一起比。"""
    problems: list[str] = []
    modes = {run["mode"] for run in runs}
    if len(modes) > 1:
        problems.append(
            "渲染模式不一致（%s）——无头模式的帧时间不含渲染开销，"
            "和带窗口的数字放在一起比没有意义" % "、".join(sorted(modes))
        )
    # **垂直同步开着的话，这份表没有任何意义**：
    # 帧时间被刷新率钉死（60 Hz 屏上恒定 16.6 ms），
    # 三档测出来一模一样，差别全被同步吞掉。
    # 实测就是踩过这个坑：低档与中档的表完全一样，看不出任何差别。
    if any(run["vsync"] for run in runs):
        problems.append(
            "有结果开着垂直同步：帧时间被刷新率压平，三档看起来一模一样。"
            "加 --disable-vsync 重跑再来比"
        )
    for run in runs:
        if run["tier"] == "?":
            problems.append(f"{run['path'].name}：没有 quality 字段，说不清是哪一档")
        if run["summary"].samples <= 0:
            problems.append(f"{run['path'].name}：没有采样点")
    problems.extend(_coverage_problems(runs))
    return problems


def _coverage_problems(runs: list[dict]) -> list[str]:
    """三档必须是在**同一段内容**上比的。

    某一档跑到的内容比另一档多，它的帧时间就不是「这一档的开销」，
    而是「这一档 + 那些额外内容」的开销——比出来的结论是假的。
    这跟 `perf_baseline.py` 的覆盖闸门是同一个道理
    （docs/performance-and-stability.md §7.5）：
    **「没跑到」和「跑了没事」在报告里长得一模一样。**
    """
    problems: list[str] = []
    required = required_regions()
    if required is None:
        # 查不到区表就没法验覆盖。**不能当成通过**——
        # 闸门静默失效比没有闸门更糟。
        return ["读不到区表（regions.json），覆盖没法验——不能因为查不到就当都测到了"]
    for run in runs:
        coverage = run["summary"].coverage
        regions = coverage.get("regions") if isinstance(coverage, dict) else None
        if not isinstance(regions, dict):
            problems.append(
                f"{run['path'].name}：没有覆盖信息（老版本长跑脚本），"
                "没法确认它测的是同一段内容"
            )
            continue
        missing = [
            region_id
            for region_id in sorted(required)
            if coverage_seconds(regions.get(region_id)) <= 0.0
        ]
        if missing:
            problems.append(
                f"{run['path'].name}：没跑到这些生态区（{'、'.join(missing)}）"
                "——它测的不是同一段内容"
            )
    return problems


def print_table(runs: list[dict]) -> None:
    header = (
        "%-8s %-9s %-6s %10s %9s %10s %8s %11s %10s %7s"
        % ("档位", "模式", "同步", "平均帧", "P95", "P99最差", "FPS", "30FPS余量", "峰值内存", "区块")
    )
    print(header)
    print("-" * len(header))
    for run in sorted(runs, key=lambda item: item["tier"]):
        summary = run["summary"]
        avg = summary.avg_frame_ms
        fps = 1000.0 / avg if avg > 0 else 0.0
        headroom = BUDGET_30FPS_MS / avg if avg > 0 else 0.0
        vsync = "开" if run["vsync"] else "关"
        print(
            "%-8s %-9s %-6s %9.2fms %8.2f %9.2f %8.1f %10.2fx %9.1fMB %7d"
            % (
                run["tier"],
                run["mode"],
                vsync,
                avg,
                summary.p95_frame_ms,
                summary.p99_worst_frame_ms,
                fps,
                headroom,
                summary.static_mem_peak_mb,
                summary.loaded_chunks_max,
            )
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="画质档位对比")
    parser.add_argument("paths", nargs="*", help="长跑结果 JSON")
    parser.add_argument("--dir", help="目录（与 --pattern 一起用）")
    parser.add_argument("--pattern", default="*.json", help="目录里的文件名匹配")
    parser.add_argument(
        "--max-avg-frame",
        type=float,
        default=BUDGET_30FPS_MS,
        help="平均帧时间上限（毫秒），默认 33.4（30 FPS）",
    )
    args = parser.parse_args(argv)

    paths = [Path(p) for p in args.paths]
    if args.dir:
        paths.extend(sorted(Path(args.dir).glob(args.pattern)))
    if not paths:
        print("[error] 没有要比较的结果文件")
        return 2

    runs = load_runs(paths)
    if not runs:
        print("[error] 一份可读的结果都没有")
        return 2

    problems = check_comparable(runs)
    for problem in problems:
        print(f"[error] {problem}")
    if problems:
        return 1

    state = gpu_state()
    if state is not None:
        print(
            "机器状态：GPU 利用率 %.0f%%，显存 %d/%d MB"
            % (state.get("utilization", 0.0), state.get("used_mb", 0), state.get("total_mb", 0))
        )
        if state.get("utilization", 0.0) >= 50.0 or state.get("used_mb", 0) >= 0.85 * max(
            state.get("total_mb", 1), 1
        ):
            print("[warn] GPU 被别的程序占着——这一轮数字只能当参考，不能当基线")

    print("")
    print_table(runs)

    over = [
        run for run in runs if run["summary"].avg_frame_ms > args.max_avg_frame
    ]
    print("")
    if over:
        for run in over:
            print(
                "[error] %s 档平均 %.2f ms，超过上限 %.2f ms"
                % (run["tier"], run["summary"].avg_frame_ms, args.max_avg_frame)
            )
        return 1
    print(
        "各档平均帧时间都在 %.1f ms（30 FPS）以内"
        % args.max_avg_frame
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
