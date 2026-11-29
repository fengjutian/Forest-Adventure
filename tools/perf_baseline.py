"""长跑稳定性与性能基线的判定工具。

长跑脚本（``game/tests/soak_world.gd``）只负责**测量并写 JSON**，
判定在这里做——阈值、基线和单测都在 Python 侧，改阈值不用重新编译 Godot。

判定分两类，区别很重要：

- **机器无关的绝对阈值**：内存增长斜率、孤儿节点数。
  这些在任何机器上都该成立，可以直接当闸门。
- **机器相关的相对阈值**：平均/最差帧时间。
  它取决于显卡和 CPU，只能跟**同机型的入库基线**比。
  而且**无头模式测不出渲染帧率**（空渲染器，帧时间只有逻辑与流式加载的开销），
  所以帧率闸门只在带窗口的跑法里生效。

用法::

    python tools/perf_baseline.py --current build/perf/soak.json
    python tools/perf_baseline.py --current build/perf/soak.json --json
    python tools/perf_baseline.py --current build/perf/soak.json --record
    python tools/perf_baseline.py --current build/perf/soak.json --max-growth 0.2

退出码：0 全部通过；1 有不达标项；2 数据不可用（缺文件、样本太少、格式不对）。
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CURRENT = ROOT / "build" / "perf" / "soak.json"
DEFAULT_BASELINE = ROOT / "tools" / "baselines" / "perf" / "baseline.json"

SOAK_SCHEMA = "perf-soak/1"
BASELINE_SCHEMA = "perf-baseline/1"

#: 稳态窗口：跳过开头这一段再拟合斜率。
#:
#: 开头的十几秒里区块正在批量加载，内存本来就会往上冲，
#: 把它算进斜率会把「预热」误判成「泄漏」。
WARMUP_RATIO = 0.2


@dataclass
class Thresholds:
    """绝对阈值。与机器无关的那几条可以当闸门。"""

    #: 稳态内存增长斜率上限（MB/分钟）。
    max_growth_mb_per_min: float = 0.2
    #: 孤儿节点数上限。孤儿节点只增不减，是泄漏的冒烟枪。
    max_orphan_nodes: int = 64
    #: 平均帧时间上限（毫秒）。33.4ms ≈ 30 FPS，对应 M4 的「最低配置 30 FPS」。
    max_avg_frame_ms: float = 33.4
    #: 相对基线的帧时间劣化容差（倍数）。
    max_frame_regression_ratio: float = 1.25
    #: 最少样本数。太少的样本拟合出来的斜率没有意义。
    min_samples: int = 6


@dataclass
class Issue:
    level: str
    message: str

    def __str__(self) -> str:
        return f"[{self.level}] {self.message}"


@dataclass
class Summary:
    """从样本里算出来的汇总。"""

    samples: int = 0
    duration_seconds: float = 0.0
    mode: str = "unknown"
    avg_frame_ms: float = 0.0
    worst_frame_ms: float = 0.0
    p95_frame_ms: float = 0.0
    growth_mb_per_min: float = 0.0
    growth_steady_mb_per_min: float = 0.0
    static_mem_start_mb: float = 0.0
    static_mem_end_mb: float = 0.0
    static_mem_peak_mb: float = 0.0
    orphan_node_max: int = 0
    orphan_node_end: int = 0
    loaded_chunks_max: int = 0
    teleports: int = 0
    events_forced: int = 0
    extra: dict = field(default_factory=dict)

    def to_dict(self) -> dict:
        data = {
            "samples": self.samples,
            "duration_seconds": round(self.duration_seconds, 2),
            "mode": self.mode,
            "avg_frame_ms": round(self.avg_frame_ms, 3),
            "worst_frame_ms": round(self.worst_frame_ms, 3),
            "p95_frame_ms": round(self.p95_frame_ms, 3),
            "growth_mb_per_min": round(self.growth_mb_per_min, 4),
            "growth_steady_mb_per_min": round(self.growth_steady_mb_per_min, 4),
            "static_mem_start_mb": round(self.static_mem_start_mb, 2),
            "static_mem_end_mb": round(self.static_mem_end_mb, 2),
            "static_mem_peak_mb": round(self.static_mem_peak_mb, 2),
            "orphan_node_max": self.orphan_node_max,
            "orphan_node_end": self.orphan_node_end,
            "loaded_chunks_max": self.loaded_chunks_max,
            "teleports": self.teleports,
            "events_forced": self.events_forced,
        }
        data.update(self.extra)
        return data


# --- 读取与统计 --------------------------------------------------------------


def load_payload(path: Path) -> dict:
    """读长跑 JSON。文件不存在或格式不对时抛 ValueError。"""
    if not path.is_file():
        raise ValueError(f"找不到长跑结果文件：{path}")
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ValueError(f"长跑结果不是合法 JSON：{exc}") from exc
    if not isinstance(payload, dict):
        raise ValueError("长跑结果顶层不是对象")
    if payload.get("schema") != SOAK_SCHEMA:
        raise ValueError(f"schema 是 {payload.get('schema')!r}，期望 {SOAK_SCHEMA!r}")
    if not isinstance(payload.get("samples"), list):
        raise ValueError("长跑结果缺少 samples 数组")
    return payload


def slope_mb_per_min(samples: list[dict]) -> float:
    """静态内存对时间做最小二乘拟合，返回斜率（MB/分钟）。

    斜率是**机器无关**的：它只看「每分钟涨多少 MB」，
    不看机器上总共有多少内存，所以这条能跨机器当闸门。
    """
    points = [
        (float(s["t"]) / 60.0, float(s["static_mem_mb"]))
        for s in samples
        if "t" in s and "static_mem_mb" in s
    ]
    if len(points) < 2:
        return 0.0
    mean_x = sum(p[0] for p in points) / len(points)
    mean_y = sum(p[1] for p in points) / len(points)
    denom = sum((p[0] - mean_x) ** 2 for p in points)
    if denom <= 0.0:
        return 0.0
    num = sum((p[0] - mean_x) * (p[1] - mean_y) for p in points)
    return num / denom


def _percentile(values: list[float], ratio: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, int(round(ratio * (len(ordered) - 1)))))
    return ordered[index]


def summarize(payload: dict) -> Summary:
    """把样本汇总成一份可比较的摘要。"""
    samples: list[dict] = payload.get("samples", [])
    summary = Summary(
        samples=len(samples),
        duration_seconds=float(payload.get("duration_seconds", 0.0)),
        mode=str(payload.get("mode", "unknown")),
    )
    if not samples:
        return summary

    weighted_usec = 0.0
    weighted_frames = 0
    frame_avgs: list[float] = []
    for sample in samples:
        frames = int(sample.get("frames", 0))
        avg_ms = float(sample.get("avg_frame_ms", 0.0))
        weighted_usec += avg_ms * 1000.0 * frames
        weighted_frames += frames
        frame_avgs.append(avg_ms)
        summary.worst_frame_ms = max(summary.worst_frame_ms, float(sample.get("worst_frame_ms", 0.0)))
        summary.orphan_node_max = max(summary.orphan_node_max, int(sample.get("orphan_node_count", 0)))
        summary.loaded_chunks_max = max(
            summary.loaded_chunks_max, int(sample.get("loaded_chunks", 0))
        )

    if weighted_frames > 0:
        summary.avg_frame_ms = weighted_usec / weighted_frames / 1000.0
    summary.p95_frame_ms = _percentile(frame_avgs, 0.95)

    summary.static_mem_start_mb = float(samples[0].get("static_mem_mb", 0.0))
    summary.static_mem_end_mb = float(samples[-1].get("static_mem_mb", 0.0))
    summary.static_mem_peak_mb = max(
        float(s.get("static_mem_mb", 0.0)) for s in samples
    )
    summary.orphan_node_end = int(samples[-1].get("orphan_node_count", 0))

    summary.growth_mb_per_min = slope_mb_per_min(samples)
    warmup = int(len(samples) * WARMUP_RATIO)
    steady = samples[warmup:] if warmup > 0 else samples
    summary.growth_steady_mb_per_min = slope_mb_per_min(steady)

    raw_summary = payload.get("summary", {})
    if isinstance(raw_summary, dict):
        summary.teleports = int(raw_summary.get("teleports", 0))
        summary.events_forced = int(raw_summary.get("events_forced", 0))
    return summary


# --- 判定 --------------------------------------------------------------------


def judge(
    summary: Summary,
    thresholds: Thresholds,
    baseline: dict | None = None,
) -> list[Issue]:
    """给出不达标项。空列表 = 全过。"""
    issues: list[Issue] = []

    if summary.samples < thresholds.min_samples:
        issues.append(
            Issue("FAIL", f"样本只有 {summary.samples} 个，至少要 {thresholds.min_samples} 个")
        )
        return issues

    # --- 机器无关：可以当闸门 ---
    if summary.growth_steady_mb_per_min > thresholds.max_growth_mb_per_min:
        issues.append(
            Issue(
                "FAIL",
                f"稳态内存增长 {summary.growth_steady_mb_per_min:.3f} MB/分钟，"
                f"超过阈值 {thresholds.max_growth_mb_per_min:.3f}（泄漏？）",
            )
        )
    if summary.orphan_node_max > thresholds.max_orphan_nodes:
        issues.append(
            Issue(
                "FAIL",
                f"孤儿节点峰值 {summary.orphan_node_max}，超过阈值 {thresholds.max_orphan_nodes}",
            )
        )

    # --- 机器相关：帧时间 ---
    # 无头模式没有真实渲染，帧时间只反映逻辑开销，不能拿来判 30 FPS。
    if summary.mode == "windowed":
        if summary.avg_frame_ms > thresholds.max_avg_frame_ms:
            issues.append(
                Issue(
                    "FAIL",
                    f"平均帧时间 {summary.avg_frame_ms:.2f}ms 超过 "
                    f"{thresholds.max_avg_frame_ms:.2f}ms（≈{1000.0 / max(thresholds.max_avg_frame_ms, 0.001):.0f} FPS）",
                )
            )
        if baseline:
            base_avg = float(baseline.get("summary", {}).get("avg_frame_ms", 0.0))
            if base_avg > 0.0:
                ratio = summary.avg_frame_ms / base_avg
                if ratio > thresholds.max_frame_regression_ratio:
                    issues.append(
                        Issue(
                            "FAIL",
                            f"平均帧时间相对基线劣化到 {ratio:.2f} 倍"
                            f"（{summary.avg_frame_ms:.2f}ms vs 基线 {base_avg:.2f}ms），"
                            f"容差 {thresholds.max_frame_regression_ratio:.2f}",
                        )
                    )
    else:
        issues.append(
            Issue(
                "INFO",
                "无头模式：帧时间只反映逻辑与流式加载开销，不作 30 FPS 判定"
                "（要判帧率请用带窗口的跑法）",
            )
        )

    return issues


def load_baseline(path: Path, mode: str | None = None) -> dict | None:
    """读入库基线。

    没有基线不算错——只是少了帧时间的相对比较。
    **模式必须对上**：无头基线的帧时间（只有逻辑开销）跟带窗口的
    帧时间（真实渲染）没有可比性，拿错模式去比会得出毫无意义的结论。
    """
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        return None
    if not isinstance(data, dict) or data.get("schema") != BASELINE_SCHEMA:
        return None
    if mode is not None and str(data.get("mode", "")) != mode:
        return None
    return data


def resolve_baseline_path(directory: Path, mode: str) -> Path:
    """按模式找基线文件：优先 ``baseline-<mode>.json``，否则用通用的 ``baseline.json``。"""
    specific = directory / f"baseline-{mode}.json"
    if specific.is_file():
        return specific
    return directory / "baseline.json"


def build_baseline(summary: Summary, note: str = "") -> dict:
    """把一次跑的结果整理成基线。"""
    return {
        "schema": BASELINE_SCHEMA,
        "recorded_at": note or "2026-11-29",
        "mode": summary.mode,
        "summary": summary.to_dict(),
    }


# --- 命令行 ------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="长跑稳定性与性能基线判定")
    parser.add_argument(
        "--current",
        metavar="FILE",
        default=str(DEFAULT_CURRENT),
        help="长跑脚本写出的 JSON（默认 build/perf/soak.json）",
    )
    parser.add_argument(
        "--baseline",
        metavar="FILE",
        default=None,
        help="入库基线；不给则按模式自动找 tools/baselines/perf/ 下的同名文件",
    )
    parser.add_argument("--max-growth", type=float, default=None, help="稳态内存增长上限 MB/分钟")
    parser.add_argument("--max-avg-frame", type=float, default=None, help="平均帧时间上限 ms")
    parser.add_argument("--max-orphan", type=int, default=None, help="孤儿节点数上限")
    parser.add_argument(
        "--record",
        action="store_true",
        help="把本次结果写成基线（覆盖 --baseline 指向的文件）",
    )
    parser.add_argument("--json", action="store_true", help="以 JSON 输出结果")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    thresholds = Thresholds()
    if args.max_growth is not None:
        thresholds.max_growth_mb_per_min = args.max_growth
    if args.max_avg_frame is not None:
        thresholds.max_avg_frame_ms = args.max_avg_frame
    if args.max_orphan is not None:
        thresholds.max_orphan_nodes = args.max_orphan

    current_path = Path(args.current)

    try:
        payload = load_payload(current_path)
    except ValueError as exc:
        print(f"[error] {exc}", file=sys.stderr)
        return 2

    summary = summarize(payload)

    # 基线按模式分开：无头基线的帧时间跟带窗口的没有可比性，
    # 拿错模式去比会得出毫无意义的结论。
    if args.baseline:
        baseline_path = Path(args.baseline)
    else:
        baseline_path = resolve_baseline_path(DEFAULT_BASELINE.parent, summary.mode)
    baseline = load_baseline(baseline_path, summary.mode)

    if args.record:
        baseline_path.parent.mkdir(parents=True, exist_ok=True)
        baseline_path.write_text(
            json.dumps(build_baseline(summary), ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(f"基线已写入：{baseline_path}")
    elif baseline is None:
        print(f"（没有 {summary.mode} 模式的基线，本次不比较帧时间）")

    issues = judge(summary, thresholds, baseline)
    failures = [i for i in issues if i.level == "FAIL"]

    if args.json:
        print(
            json.dumps(
                {
                    "summary": summary.to_dict(),
                    "issues": [{"level": i.level, "message": i.message} for i in issues],
                    "ok": not failures,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print("=== 长跑稳定性判定 ===")
        print(
            "模式 %s｜时长 %.0f 秒｜样本 %d｜瞬移 %d 次｜强制事件 %d 次"
            % (
                summary.mode,
                summary.duration_seconds,
                summary.samples,
                summary.teleports,
                summary.events_forced,
            )
        )
        print(
            "  内存 %.1f → %.1f MB（峰值 %.1f）｜稳态增长 %.3f MB/分钟（全程 %.3f）"
            % (
                summary.static_mem_start_mb,
                summary.static_mem_end_mb,
                summary.static_mem_peak_mb,
                summary.growth_steady_mb_per_min,
                summary.growth_mb_per_min,
            )
        )
        print(
            "  帧时间 平均 %.2fms｜P95 %.2fms｜最差 %.2fms｜孤儿节点峰值 %d"
            % (
                summary.avg_frame_ms,
                summary.p95_frame_ms,
                summary.worst_frame_ms,
                summary.orphan_node_max,
            )
        )
        for issue in issues:
            print(f"  {issue}")

    if failures:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
