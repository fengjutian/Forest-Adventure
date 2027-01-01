"""长跑稳定性与性能基线的判定工具。

长跑脚本（``game/tests/soak_world.gd``）只负责**测量并写 JSON**，
判定在这里做——阈值、基线和单测都在 Python 侧，改阈值不用重新编译 Godot。

判定分两类，区别很重要：

- **机器无关的绝对阈值**：内存漂移（逐周期峰值漂移）、孤儿节点数、最差帧 P99。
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
import math
import subprocess
import sys
from dataclasses import dataclass, field
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CURRENT = ROOT / "build" / "perf" / "soak.json"
DEFAULT_BASELINE = ROOT / "tools" / "baselines" / "perf" / "baseline.json"

#: 区表（单一事实源）。长跑要覆盖到表里的每一个区——
#: 「60 分钟没问题」这句话只对它**走过的地方**成立。
REGIONS_TABLE = ROOT / "game" / "resources" / "regions" / "regions.json"

SOAK_SCHEMA = "perf-soak/1"
BASELINE_SCHEMA = "perf-baseline/1"

#: 稳态窗口：跳过开头这一段再拟合斜率。
#:
#: 开头的十几秒里区块正在批量加载，内存本来就会往上冲，
#: 把它算进斜率会把「预热」误判成「泄漏」。
WARMUP_RATIO = 0.2

#: GPU 占用超过这个百分比就算「被别的程序占着」。
GPU_BUSY_UTILIZATION_PCT = 50

#: 显存占用超过这个比例也算「被占着」。
GPU_BUSY_MEMORY_RATIO = 0.85


@dataclass
class Thresholds:
    """绝对阈值。与机器无关的那几条可以当闸门。"""

    #: 内存漂移上限（MB/分钟）。
    #:
    #: 实测 56 分钟健康长跑是 **0.009 MB/分钟**（内存 123.6 → 124.3 MB），
    #: 阈值取 0.1，留 11 倍余量：既能抓住真实泄漏（通常 ≥ 0.5 MB/分钟），
    #: 又不会被测量噪声误伤。
    max_growth_mb_per_min: float = 0.1
    #: 线性斜率判定时要求的统计显著性（几倍标准误）。
    #: 短跑的噪声能到 ±0.5 MB/分钟，不要求显著性就会天天误报。
    min_significance_sigma: float = 2.0
    #: 孤儿节点数上限。孤儿节点只增不减，是泄漏的冒烟枪。
    max_orphan_nodes: int = 64
    #: 最差帧的 P99 上限（毫秒）。
    #:
    #: 瞬移会让落点区块**同步**重建，天然产生几百毫秒的尖峰——那是代价不是缺陷。
    #: 用 P99 而不是最大值：一次外部进程抢占造成的 9 秒卡顿不该把指标带偏，
    #: 但系统性尖峰（P99 也很高）必须被抓住。
    max_systematic_spike_ms: float = 1500.0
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
    #: 画质档位 id（low / medium / high）。空 = 这次跑没记录档位。
    quality: str = ""
    #: 垂直同步是不是开着。None = 这次跑没记录（老结果）。
    #: **开着的话帧时间没有意义**：它被刷新率钉死（60 Hz 屏上恒定 16.6 ms），
    #: 三档测出来一模一样，真实渲染开销的差别全被同步吞掉。
    vsync_enabled: bool | None = None
    avg_frame_ms: float = 0.0
    worst_frame_ms: float = 0.0
    p95_frame_ms: float = 0.0
    p99_worst_frame_ms: float = 0.0
    median_worst_frame_ms: float = 0.0
    growth_mb_per_min: float = 0.0
    growth_steady_mb_per_min: float = 0.0
    growth_steady_se_mb_per_min: float = 0.0
    cycle_drift_mb_per_min: float = 0.0
    cycle_seconds: float = 0.0
    cycle_count: int = 0
    static_mem_start_mb: float = 0.0
    static_mem_end_mb: float = 0.0
    static_mem_peak_mb: float = 0.0
    orphan_node_max: int = 0
    orphan_node_end: int = 0
    loaded_chunks_max: int = 0
    teleports: int = 0
    events_forced: int = 0
    forced_event_starts: int = 0
    natural_event_starts: int = 0
    condition_met_frames: int = 0
    #: 覆盖证据（区 → 待了多久）。原样存进基线，
    #: 这样看基线的人知道它覆盖了哪些区。
    coverage: dict = field(default_factory=dict)
    extra: dict = field(default_factory=dict)

    def to_dict(self) -> dict:
        data = {
            "samples": self.samples,
            "duration_seconds": round(self.duration_seconds, 2),
            "mode": self.mode,
            "quality": self.quality,
            "vsync_enabled": self.vsync_enabled,
            "avg_frame_ms": round(self.avg_frame_ms, 3),
            "worst_frame_ms": round(self.worst_frame_ms, 3),
            "p95_frame_ms": round(self.p95_frame_ms, 3),
            "p99_worst_frame_ms": round(self.p99_worst_frame_ms, 3),
            "median_worst_frame_ms": round(self.median_worst_frame_ms, 3),
            "growth_mb_per_min": round(self.growth_mb_per_min, 4),
            "growth_steady_mb_per_min": round(self.growth_steady_mb_per_min, 4),
            "growth_steady_se_mb_per_min": round(self.growth_steady_se_mb_per_min, 4),
            "cycle_drift_mb_per_min": round(self.cycle_drift_mb_per_min, 4),
            "cycle_seconds": round(self.cycle_seconds, 1),
            "cycle_count": self.cycle_count,
            "static_mem_start_mb": round(self.static_mem_start_mb, 2),
            "static_mem_end_mb": round(self.static_mem_end_mb, 2),
            "static_mem_peak_mb": round(self.static_mem_peak_mb, 2),
            "orphan_node_max": self.orphan_node_max,
            "orphan_node_end": self.orphan_node_end,
            "loaded_chunks_max": self.loaded_chunks_max,
            "teleports": self.teleports,
            "events_forced": self.events_forced,
            "forced_event_starts": self.forced_event_starts,
            "natural_event_starts": self.natural_event_starts,
            "condition_met_frames": self.condition_met_frames,
            "coverage": self.coverage,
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


def detect_cycle_seconds(samples: list[dict], sample_interval: float) -> float:
    """用自相关估计内存序列的**周期**（秒）。估不出来就返回 0。

    为什么需要它：内存随区块装卸**周期性**起伏（实测一轮 120 秒）。
    对周期信号做最小二乘线性回归，斜率取决于**窗口与周期的相位对齐**——
    同样健康的系统，窗口切在哪儿能算出 +1.0 MB/分钟。
    所以泄漏指标必须**相位无关**：按周期切块，比较每块的峰值。
    """
    values = [float(s["static_mem_mb"]) for s in samples if "static_mem_mb" in s]
    n = len(values)
    if n < 8:
        return 0.0
    mean = sum(values) / n
    dev = [v - mean for v in values]
    denom = sum(d * d for d in dev)
    if denom <= 0.0:
        return 0.0
    mean_sq = denom / n
    if mean_sq <= 0.0:
        return 0.0
    best_lag = 0
    best_corr = 0.0
    for lag in range(2, max(3, n // 2 + 1)):
        num = sum(dev[i] * dev[i + lag] for i in range(n - lag))
        # **无偏**估计：除以重叠窗口的平均平方，而不是全部样本的平方和。
        # 有偏估计在真实周期处只能到 0.5（周期信号两两配对只覆盖一半样本），
        # 正好卡在阈值边界上——这是个很难查的 off-by-one。
        corr = num / (n - lag) / mean_sq
        if corr > best_corr:
            best_corr = corr
            best_lag = lag
    if best_lag == 0 or best_corr < 0.5:
        return 0.0
    # 取**基本周期**：最强相关可能在整数倍周期上（周期信号在 720 秒处也能到 0.99），
    # 但泄漏指标要按最短的完整一轮来切，否则一轮里的多个波峰会被当成「多个周期」。
    for lag in range(2, best_lag + 1):
        num = sum(dev[i] * dev[i + lag] for i in range(n - lag))
        corr = num / (n - lag) / mean_sq
        if corr >= max(0.8, 0.9 * best_corr):
            return lag * sample_interval
    return best_lag * sample_interval


def cycle_peak_drift_mb_per_min(
    samples: list[dict], cycle_seconds: float, sample_interval: float = 0.0
) -> tuple[float, int]:
    """按周期切块比较内存峰值，返回 (每分钟漂移, 完整周期数)。

    **每轮峰值之间的抬升就是泄漏**——与窗口相位无关。
    首尾各取三分之一的周期峰值做中位数，避免端点那个不完整周期的干扰。

    **不完整的周期必须丢掉**：分桶边界跟周期没对齐时，
    末尾那个只装了几个样本的桶，其「峰值」根本不是一轮的峰值——
    实测 4 分钟那次就是这样算出了 −0.63 MB/分钟的假漂移。

    **时间归一化必须按「中位数到中位数」的距离算**，不能按整段跨度算：
    首尾三分之一的中位数落在各自那段的中点，两个中点之间才是差值对应的真实时间。
    早先按整段跨度归一化，线性增长的真实斜率会被系统性低估约三分之一
    （中位数之间的距离只有跨度的 2/3），阈值也跟着被放宽——
    这是个「看着没事、实际漏判」的错，必须按中点到中点算。
    """
    if cycle_seconds <= 0.0 or not samples:
        return 0.0, 0
    buckets: dict[int, list[float]] = {}
    for sample in samples:
        index = int(float(sample.get("t", 0.0)) // cycle_seconds)
        buckets.setdefault(index, []).append(float(sample.get("static_mem_mb", 0.0)))
    expected = 1
    if sample_interval > 0.0:
        expected = max(1, int(round(cycle_seconds / sample_interval)))
    peaks = [
        (index, max(values))
        for index, values in sorted(buckets.items())
        if len(values) >= expected * 0.6
    ]
    if len(peaks) < 2:
        return 0.0, len(peaks)
    third = max(1, len(peaks) // 3)
    early = peaks[:third]
    late = peaks[-third:]
    early_median = _median([value for _, value in early])
    early_index = _median([float(index) for index, _ in early])
    late_median = _median([value for _, value in late])
    late_index = _median([float(index) for index, _ in late])
    minutes = (late_index - early_index) * cycle_seconds / 60.0
    if minutes <= 0.0:
        return 0.0, len(peaks)
    return (late_median - early_median) / minutes, len(peaks)


def slope_with_error(samples: list[dict]) -> tuple[float, float]:
    """返回 (斜率 MB/分钟, 斜率的标准误)。

    标准误用来判断「这个斜率是不是真的」——短跑的噪声能到 ±0.5 MB/分钟，
    拿固定阈值去卡短跑必然误报。
    """
    points = [
        (float(s["t"]) / 60.0, float(s["static_mem_mb"]))
        for s in samples
        if "t" in s and "static_mem_mb" in s
    ]
    n = len(points)
    if n < 3:
        return 0.0, 0.0
    mean_x = sum(p[0] for p in points) / n
    mean_y = sum(p[1] for p in points) / n
    sxx = sum((p[0] - mean_x) ** 2 for p in points)
    if sxx <= 0.0:
        return 0.0, 0.0
    slope = sum((p[0] - mean_x) * (p[1] - mean_y) for p in points) / sxx
    intercept = mean_y - slope * mean_x
    sse = sum((y - (intercept + slope * x)) ** 2 for x, y in points)
    variance = sse / (n - 2)
    return slope, math.sqrt(max(variance, 0.0) / sxx)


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


def _median(values: list[float]) -> float:
    """中位数。偶数个时取中间两个的平均值。"""
    if not values:
        return 0.0
    ordered = sorted(values)
    mid = len(ordered) // 2
    if len(ordered) % 2 == 1:
        return float(ordered[mid])
    return (ordered[mid - 1] + ordered[mid]) / 2.0


def _read_vsync(payload: dict) -> bool | None:
    """读结果里的垂直同步状态。老结果没有这个字段 → None（不知道）。"""
    if "vsync_enabled" not in payload:
        return None
    value = payload.get("vsync_enabled")
    if isinstance(value, bool):
        return value
    if isinstance(value, str) and value.lower() in ("true", "false"):
        return value.lower() == "true"
    return None


def summarize(payload: dict) -> Summary:
    """把样本汇总成一份可比较的摘要。"""
    samples: list[dict] = payload.get("samples", [])
    summary = Summary(
        samples=len(samples),
        duration_seconds=float(payload.get("duration_seconds", 0.0)),
        mode=str(payload.get("mode", "unknown")),
        quality=str(payload.get("quality", "") or ""),
        vsync_enabled=_read_vsync(payload),
    )
    coverage = payload.get("coverage")
    if isinstance(coverage, dict):
        summary.coverage = coverage
    if not samples:
        return summary

    weighted_usec = 0.0
    weighted_frames = 0
    frame_avgs: list[float] = []
    worst_frames: list[float] = []
    for sample in samples:
        frames = int(sample.get("frames", 0))
        avg_ms = float(sample.get("avg_frame_ms", 0.0))
        worst_ms = float(sample.get("worst_frame_ms", 0.0))
        weighted_usec += avg_ms * 1000.0 * frames
        weighted_frames += frames
        frame_avgs.append(avg_ms)
        worst_frames.append(worst_ms)
        summary.worst_frame_ms = max(summary.worst_frame_ms, worst_ms)
        summary.orphan_node_max = max(summary.orphan_node_max, int(sample.get("orphan_node_count", 0)))
        summary.loaded_chunks_max = max(
            summary.loaded_chunks_max, int(sample.get("loaded_chunks", 0))
        )

    if weighted_frames > 0:
        summary.avg_frame_ms = weighted_usec / weighted_frames / 1000.0
    summary.p95_frame_ms = _percentile(frame_avgs, 0.95)
    # 最差帧的 P99 与中位数：用来区分「系统性尖峰」和「一次性离群点」。
    # 实测 56 分钟里出现过**一个** 9.1 秒的孤立卡顿（很可能是外部进程抢占），
    # 只报最大值会让指标被这一个点带偏。
    summary.p99_worst_frame_ms = _percentile(worst_frames, 0.99)
    summary.median_worst_frame_ms = _percentile(worst_frames, 0.50)

    summary.static_mem_start_mb = float(samples[0].get("static_mem_mb", 0.0))
    summary.static_mem_end_mb = float(samples[-1].get("static_mem_mb", 0.0))
    summary.static_mem_peak_mb = max(
        float(s.get("static_mem_mb", 0.0)) for s in samples
    )
    summary.orphan_node_end = int(samples[-1].get("orphan_node_count", 0))

    summary.growth_mb_per_min = slope_mb_per_min(samples)
    warmup = int(len(samples) * WARMUP_RATIO)
    steady = samples[warmup:] if warmup > 0 else samples
    summary.growth_steady_mb_per_min, summary.growth_steady_se_mb_per_min = slope_with_error(steady)

    # **泄漏的主指标**：逐周期峰值漂移。相位无关，不受窗口对齐影响。
    sample_interval = float(payload.get("sample_interval_seconds", 0.0)) or 0.0
    if sample_interval <= 0.0 and len(samples) >= 2:
        span = float(samples[-1].get("t", 0.0)) - float(samples[0].get("t", 0.0))
        sample_interval = span / (len(samples) - 1)
    summary.cycle_seconds = detect_cycle_seconds(samples, sample_interval)
    summary.cycle_drift_mb_per_min, summary.cycle_count = cycle_peak_drift_mb_per_min(
        samples, summary.cycle_seconds, sample_interval
    )

    raw_summary = payload.get("summary", {})
    if isinstance(raw_summary, dict):
        summary.teleports = int(raw_summary.get("teleports", 0))
        summary.events_forced = int(raw_summary.get("events_forced", 0))
        summary.forced_event_starts = int(raw_summary.get("forced_event_starts", 0))
        summary.natural_event_starts = int(raw_summary.get("natural_event_starts", 0))
        summary.condition_met_frames = int(raw_summary.get("condition_met_frames", 0))
    return summary


# --- 覆盖闸门 ----------------------------------------------------------------


def required_regions() -> set[str] | None:
    """区表里声明的每一个生态区 id。

    **读的是区表本身，不是某份手抄的清单**：手抄的清单会漏——
    新增一个区而忘了把它加进去，覆盖闸门就会对那个区睁一只眼闭一只眼。

    **读不到就返回 None**（而不是空集）：空集会让这道闸门**静默失效**，
    看上去像「全都覆盖到了」——那恰恰是它要防的事。
    """
    try:
        data = json.loads(REGIONS_TABLE.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    regions = data.get("regions")
    if not isinstance(regions, list):
        return None
    return {str(item.get("id")) for item in regions if isinstance(item, dict) and item.get("id")}


def coverage_seconds(entry: object) -> float:
    """从覆盖证据里取「待了多少秒」。取不到就是 0。

    **报告与闸门用同一个取值口径**：一边判失败、一边打印，
    两边读法不一样的话，报告里会出现「没跑到」却没被判失败的怪事。
    """
    if not isinstance(entry, dict):
        return 0.0
    try:
        return float(entry.get("seconds", 0.0))
    except (TypeError, ValueError):
        return 0.0


def coverage_issues(payload: dict) -> list[Issue]:
    """这一轮长跑到底覆盖到了哪些内容。缺了就判失败。

    **为什么这道闸门必须存在**：长跑报告说「60 分钟没有内存增长」，
    而这句话**只对它走过的地方成立**。
    原来的长跑路线六个路点 z 全部 ≥ −300，而雾林在 z ≤ −400——
    雾林的内容是 2026-12 之后才有的，于是那份「没问题」
    **从来没覆盖过雾林**，而报告里没有任何地方能看出这一点
    （docs/performance-and-stability.md §7.5）。

    判两件事：

    1. **区**：区表里的每一个区，这一轮都得待过（秒数 > 0）；
    2. **路点**：路线上的每一个路点，这一轮都得被走到过。

    第 2 条更细：区被覆盖不等于这一区的内容都被压到了——
    雾林有 5 个路点（灯链起点、灯链中段、灯龛、狼窝、旧柴棚），只走到 1 个
    也算「覆盖了雾林」，但那显然不是「压过雾林」。
    """
    issues: list[Issue] = []
    coverage = payload.get("coverage")
    if not isinstance(coverage, dict):
        # 老结果没有这一段。**不能当成失败**：老结果是过去拍的，
        # 拿今天的标准去否定它没有意义。但也不能当成通过——
        # 所以报 INFO，把「这一轮没法验覆盖」这件事说出来。
        issues.append(
            Issue(
                "INFO",
                "这次结果没有覆盖信息（老版本长跑脚本）——"
                "没法验它有没有跑到每一个生态区",
            )
        )
        return issues

    required = required_regions()
    if required is None:
        issues.append(
            Issue(
                "FAIL",
                f"读不到区表（{REGIONS_TABLE}），覆盖闸门没法用——"
                "不能因为查不到就当全都覆盖到了",
            )
        )
        return issues

    regions = coverage.get("regions")
    if not isinstance(regions, dict):
        regions = {}

    missing: list[str] = []
    for region_id in sorted(required):
        if coverage_seconds(regions.get(region_id)) <= 0.0:
            missing.append(region_id)
    if missing:
        issues.append(
            Issue(
                "FAIL",
                f"这一轮长跑没跑到这些生态区：{'、'.join(missing)}"
                "——「60 分钟没问题」只覆盖了它走过的地方",
            )
        )

    # 路点：区覆盖了不代表这一区的内容都被压到了。
    waypoints = coverage.get("waypoints")
    if isinstance(waypoints, list):
        unvisited: list[str] = []
        for point in waypoints:
            if not isinstance(point, dict):
                continue
            label = str(point.get("label") or point.get("index") or "?")
            try:
                visits = int(point.get("visits", 0))
            except (TypeError, ValueError):
                visits = 0
            if visits <= 0:
                unvisited.append(label)
        if unvisited:
            issues.append(
                Issue(
                    "FAIL",
                    f"这一轮长跑没走到这些路点：{'、'.join(unvisited)}"
                    "——路线没走完，那块内容一次都没被加载过",
                )
            )

    return issues


def _coverage_parts(coverage: object) -> tuple[set[str], set[tuple[float, float]]] | None:
    """把覆盖证据拆成「真的待过的区」与「真的走到的路点」。

    返回 ``None`` 表示**没有覆盖段**——比不了就别硬比。
    """
    if not isinstance(coverage, dict):
        return None
    regions = coverage.get("regions")
    if not isinstance(regions, dict):
        return None

    region_ids = {
        str(region_id)
        for region_id, entry in regions.items()
        if coverage_seconds(entry) > 0.0
    }

    points: set[tuple[float, float]] = set()
    waypoints = coverage.get("waypoints")
    if isinstance(waypoints, list):
        for point in waypoints:
            if not isinstance(point, dict):
                continue
            try:
                visits = int(point.get("visits", 0))
            except (TypeError, ValueError):
                visits = 0
            if visits <= 0:
                continue
            try:
                points.add(
                    (
                        round(float(point.get("x", 0.0)), 1),
                        round(float(point.get("z", 0.0)), 1),
                    )
                )
            except (TypeError, ValueError):
                continue
    return region_ids, points


def coverage_mismatch(base_coverage: object, current_coverage: object) -> str | None:
    """基线与这一轮覆盖的是不是**同一段内容**。

    返回不一致的说明；一致（或没法比）时返回 ``None``。

    **为什么帧时间必须过这一关**：帧时间说的是「这一轮花了多少渲染开销」。
    拿一份只测了半张图的基线去比，结论是假的——
    基线少测了内容，它的帧时间天然偏低，于是每一轮都被判成「劣化」；
    基线多测了内容，反过来每一轮都显得「变快了」。
    两种都是假的，而且**报告里看不出有什么区别**。

    判据读的是**覆盖证据本身**（区 + 路点），不是手抄的清单。
    路点按坐标去重：换顺序不算换了路线，挪位置才算。
    """
    base = _coverage_parts(base_coverage)
    current = _coverage_parts(current_coverage)
    if base is None or current is None:
        # 没有覆盖段就比不了。老基线是过去拍的，不该因此被判成坏——
        # 但也**不能当成可比**（由调用方决定跳过还是提示）。
        return None

    base_regions, base_points = base
    current_regions, current_points = current

    if base_regions != current_regions:
        return "基线覆盖了 %s，这一轮覆盖了 %s" % (
            "、".join(sorted(base_regions)) or "（没有）",
            "、".join(sorted(current_regions)) or "（没有）",
        )

    if base_points != current_points:
        only_base = sorted(base_points - current_points)
        only_current = sorted(current_points - base_points)
        return (
            "基线走了 %d 个路点，这一轮走了 %d 个"
            "（基线独有：%s；这一轮独有：%s）"
            % (
                len(base_points),
                len(current_points),
                "、".join("%g,%g" % point for point in only_base) or "无",
                "、".join("%g,%g" % point for point in only_current) or "无",
            )
        )

    return None


def recordable_coverage_problem(payload: dict) -> str | None:
    """这份结果能不能当基线记下来。返回拒收理由；能记则返回 ``None``。

    **基线是「上一次正常的样子」**——把一份只测了半张图的结果钉进去，
    后面每一轮都会拿它当「正常值」比，而那份数字根本不是正常的。
    2026-11-29 那份基线就是这么来的：它躺在库里一个多月没人发现，
    因为**没有任何东西会检查一份基线覆盖了哪些内容**。

    与「拒绝记 vsync 锁住的结果」是同一个形状：
    **别把不可信的数字钉成正常值。**
    """
    coverage = payload.get("coverage")
    if not isinstance(coverage, dict):
        return "没有覆盖证据：不知道这一轮测到了什么，不能记成基线"
    failures = [i for i in coverage_issues(payload) if i.level == "FAIL"]
    if failures:
        return "覆盖不全：%s" % "；".join(i.message for i in failures)
    return None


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
    # 泄漏的主指标是**逐周期峰值漂移**（相位无关）。
    # 线性斜率只作参考：它对周期信号的取值取决于窗口与周期的相位对齐，
    # 同样健康的系统能算出 ±1 MB/分钟的假斜率。
    if summary.cycle_count >= 2:
        if summary.cycle_drift_mb_per_min > thresholds.max_growth_mb_per_min:
            issues.append(
                Issue(
                    "FAIL",
                    f"逐周期峰值漂移 {summary.cycle_drift_mb_per_min:.3f} MB/分钟"
                    f"（{summary.cycle_count} 个周期，周期 {summary.cycle_seconds:.0f} 秒），"
                    f"超过阈值 {thresholds.max_growth_mb_per_min:.3f}（泄漏？）",
                )
            )
    else:
        # 没有可识别的周期（跑得太短或信号不规则）→ 退回线性斜率，
        # 但要求斜率**统计显著**（超过两倍标准误），否则只是噪声。
        threshold = max(
            thresholds.max_growth_mb_per_min,
            thresholds.min_significance_sigma * summary.growth_steady_se_mb_per_min,
        )
        if summary.growth_steady_mb_per_min > threshold:
            issues.append(
                Issue(
                    "FAIL",
                    f"内存增长 {summary.growth_steady_mb_per_min:.3f} MB/分钟"
                    f"（标准误 {summary.growth_steady_se_mb_per_min:.3f}），"
                    f"超过判定线 {threshold:.3f}（泄漏？）",
                )
            )
        else:
            issues.append(
                Issue(
                    "INFO",
                    f"周期不足（{summary.cycle_count} 个），"
                    f"内存增长指标按线性斜率判，标准误 ±{summary.growth_steady_se_mb_per_min:.3f} MB/分钟"
                    "——跑长一点这个指标才可信",
                )
            )
    if summary.orphan_node_max > thresholds.max_orphan_nodes:
        issues.append(
            Issue(
                "FAIL",
                f"孤儿节点峰值 {summary.orphan_node_max}，超过阈值 {thresholds.max_orphan_nodes}",
            )
        )

    # 自然触发路径到底有没有被测到。
    #
    # 「自然触发 0 次」本身**不能**当成结论：条件可能压根没凑齐。
    # 所以长跑脚本会另外记一个「条件成立过多少帧」，
    # 两者一对照就能分清「没机会触发」和「触发了但没成」。
    if summary.natural_event_starts == 0 and summary.condition_met_frames > 0:
        if summary.events_forced == 0:
            issues.append(
                Issue(
                    "FAIL",
                    f"条件成立过（{summary.condition_met_frames} 帧），却一次自然触发都没有"
                    "——自然触发路径坏了",
                )
            )
        else:
            issues.append(
                Issue(
                    "INFO",
                    f"条件成立过（{summary.condition_met_frames} 帧）但自然触发 0 次："
                    "强制开关把自然触发盖住了，这一轮没验到自然触发路径"
                    "（要验它请用 --event-seconds 0 另跑一轮）",
                )
            )
    elif summary.events_forced == 0 and summary.natural_event_starts == 0:
        issues.append(
            Issue(
                "INFO",
                "自然触发模式下没有触发过任何事件：条件在这段时间里没凑齐",
            )
        )

    # 尖峰：区分「系统性」与「一次性离群点」。
    # 瞬移会让落点区块同步重建，天然产生几百毫秒的尖峰，那是代价不是缺陷；
    # 但如果 P99 也很大，说明是系统性问题。
    if summary.p99_worst_frame_ms > thresholds.max_systematic_spike_ms:
        issues.append(
            Issue(
                "FAIL",
                f"最差帧的 P99 达 {summary.p99_worst_frame_ms:.0f}ms，"
                f"超过阈值 {thresholds.max_systematic_spike_ms:.0f}ms（系统性尖峰，不是个别离群点）",
            )
        )
    if (
        summary.worst_frame_ms > 3.0 * max(summary.p99_worst_frame_ms, 1.0)
        and summary.worst_frame_ms > 1000.0
    ):
        issues.append(
            Issue(
                "INFO",
                f"最差帧 {summary.worst_frame_ms:.0f}ms 是孤立离群点"
                f"（P99 只有 {summary.p99_worst_frame_ms:.0f}ms）——"
                "多半是外部进程抢占，不像游戏自身的问题",
            )
        )

    # --- 机器相关：帧时间 ---
    # 无头模式没有真实渲染，帧时间只反映逻辑开销，不能拿来判 30 FPS。
    #
    # **带窗口但开着垂直同步也一样不能判**：帧时间被刷新率钉死
    # （60 Hz 屏上恒定 16.6 ms），不管这一档实际多慢，
    # 量出来的都是「60 FPS」。拿它判 30 FPS 是个**假通过**——
    # 实测低档与中档不开同步时平均帧时间完全一样，差别全被同步吞了。
    if summary.mode == "windowed":
        if summary.vsync_enabled:
            issues.append(
                Issue(
                    "INFO",
                    "垂直同步开着：帧时间被刷新率压平（60 Hz 屏上恒定约 16.6 ms），"
                    "量的是「跟不跟得上刷新率」，不是渲染开销——本次不判帧率。"
                    "要量真实开销请加 --disable-vsync 重跑。",
                )
            )
        else:
            if summary.avg_frame_ms > thresholds.max_avg_frame_ms:
                issues.append(
                    Issue(
                        "FAIL",
                        f"平均帧时间 {summary.avg_frame_ms:.2f}ms 超过 "
                        f"{thresholds.max_avg_frame_ms:.2f}ms（≈{1000.0 / max(thresholds.max_avg_frame_ms, 0.001):.0f} FPS）",
                    )
                )
            if baseline:
                base_coverage = baseline.get("summary", {}).get("coverage")
                current_coverage = summary.coverage
                base_parts = _coverage_parts(base_coverage)
                current_parts = _coverage_parts(current_coverage)
                if base_parts is None or current_parts is None:
                    # **有一边没有覆盖证据 → 比不了 → 不下结论。**
                    # 这跟「模式/档位对不上就不用它比帧时间」是同一个理由：
                    # 不能验证可比性的数字，不该拿来下结论。
                    # 老基线（没有 coverage 段的那种）恰好属于这一类——
                    # 2026-11-29 那份就从来没覆盖过雾林，拿它比帧时间必然是假的。
                    issues.append(
                        Issue(
                            "INFO",
                            "有一边没有覆盖证据（%s），无法确认它与另一方覆盖的是"
                            "同一段内容——本次不比较帧时间"
                            % ("基线" if base_parts is None else "这一轮的结果"),
                        )
                    )
                else:
                    mismatch = coverage_mismatch(base_coverage, current_coverage)
                    if mismatch:
                        # 基线与这一轮测的不是同一段内容 → 帧时间不是「这一档的开销」，
                        # 比出来的结论是假的（基线少测了内容显得快，多测了内容显得慢）。
                        issues.append(
                            Issue(
                                "FAIL",
                                "基线与这一轮覆盖的不是同一段内容（%s）——"
                                "帧时间不可比，本次不判劣化；基线该重录了" % mismatch,
                            )
                        )
                    else:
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


def parse_gpu_state(output: str) -> dict | None:
    """解析 ``nvidia-smi`` 的输出。纯函数，好单测。

    输出形如 ``"100, 7448, 8188"``（利用率 %, 显存占用 MB, 显存总量 MB）。
    """
    for line in output.strip().splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) != 3:
            continue
        try:
            utilization = int(parts[0])
            used = int(parts[1])
            total = int(parts[2])
        except ValueError:
            continue
        ratio = (used / total) if total > 0 else 0.0
        return {
            "utilization_pct": utilization,
            "memory_used_mb": used,
            "memory_total_mb": total,
            "memory_ratio": round(ratio, 3),
            "contended": utilization >= GPU_BUSY_UTILIZATION_PCT or ratio >= GPU_BUSY_MEMORY_RATIO,
        }
    return None


def gpu_state() -> dict | None:
    """读当前 GPU 的占用状态。读不到就返回 None（不拦任何东西）。

    **为什么需要它**：帧时间基线只有在 **GPU 独占**时才有意义。
    实测同一台机器、同一份脚本，GPU 空闲时平均 16.6 ms（60 FPS），
    而同一时刻有别的程序占着 GPU（利用率 100%、显存 7.4/8.2 GB）时测出 31 ms——
    差的那一倍全是**争用**，不是游戏自己的性能。
    不检查机器状态就记基线，等于把污染过的数字钉成「正常」。

    只认 nvidia-smi（NVIDIA 卡）。读不到就当没有这项检查，
    不能因为查不到显卡就把闸门全关了。
    """
    try:
        proc = subprocess.run(
            [
                "nvidia-smi",
                "--query-gpu=utilization.gpu,memory.used,memory.total",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if proc.returncode != 0:
        return None
    return parse_gpu_state(proc.stdout)


def load_baseline(
    path: Path,
    mode: str | None = None,
    quality: str | None = None,
    vsync: bool | None = None,
) -> dict | None:
    """读入库基线。

    没有基线不算错——只是少了帧时间的相对比较。
    **模式必须对上**：无头基线的帧时间（只有逻辑开销）跟带窗口的
    帧时间（真实渲染）没有可比性，拿错模式去比会得出毫无意义的结论。

    **档位也必须对上**：低档的帧时间天然比高档长（它就是省资源的），
    拿高档基线去卡低档会把「省资源」判成「劣化」。
    基线没记档位（老基线）时按通用基线处理，仍然可用。

    **垂直同步状态也必须对上**：开着同步跑出来的帧时间被刷新率钉死
    （60 Hz 屏上恒定 16.6 ms），拿它当「渲染性能基线」去比毫无意义。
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
    base_quality = str(data.get("quality", "") or "")
    if quality and base_quality and base_quality != quality:
        return None
    base_vsync = data.get("vsync_enabled")
    if isinstance(base_vsync, bool) and vsync is not None and base_vsync != vsync:
        return None
    return data


def resolve_baseline_path(directory: Path, mode: str, quality: str = "") -> Path:
    """按模式与档位找基线文件。

    优先级：``baseline-<模式>-<档位>.json`` → ``baseline-<模式>.json`` → ``baseline.json``。
    档位专属基线优先，是因为**不同档位的帧时间没有可比性**。
    """
    if quality:
        specific_tier = directory / f"baseline-{mode}-{quality}.json"
        if specific_tier.is_file():
            return specific_tier
    specific = directory / f"baseline-{mode}.json"
    if specific.is_file():
        return specific
    return directory / "baseline.json"


def build_baseline(summary: Summary, note: str = "", machine: dict | None = None) -> dict:
    """把一次跑的结果整理成基线。"""
    data = {
        "schema": BASELINE_SCHEMA,
        # 时间戳必须是**记录当天**。写死一个日期的话，
        # 以后每次 --record 都会盖上同一个假日期，后来的人根本不知道基线是新是旧。
        "recorded_at": note or date.today().isoformat(),
        "mode": summary.mode,
        "summary": summary.to_dict(),
    }
    if summary.quality:
        # 记下档位：否则基线文件自己说不清是哪一档拍的，
        # 而「低档的帧时间比高档长」是设计，不是劣化。
        data["quality"] = summary.quality
    if summary.vsync_enabled is not None:
        # 记下垂直同步状态：开着同步拍出来的帧时间被刷新率钉死，
        # 拿它当渲染性能基线会得出「永远 60 FPS」这种没意义的结论。
        data["vsync_enabled"] = summary.vsync_enabled
    if machine:
        # 把**机器状态**也记进去：帧时间只有在 GPU 独占时才有意义，
        # 不记下来，后来的人根本不知道这个基线是在什么条件下拍的。
        data["machine"] = machine
    return data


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
    parser.add_argument(
        "--max-growth",
        type=float,
        default=None,
        help="内存漂移上限 MB/分钟（逐周期峰值漂移；周期不足时退回线性斜率）",
    )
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

    # 机器状态（GPU 占用）。帧时间只在 GPU 独占时才有意义。
    gpu = gpu_state()
    if gpu is not None and gpu.get("contended") and summary.mode == "windowed":
        print(
            "[warn] GPU 正被别的程序占用：利用率 %d%%，显存 %d/%d MB——"
            "下面的帧时间数字是被污染的，不能当作基线"
            % (
                gpu["utilization_pct"],
                gpu["memory_used_mb"],
                gpu["memory_total_mb"],
            ),
            file=sys.stderr,
        )
        if args.record:
            print(
                "[error] GPU 被占用时不记录基线：会把争用造成的帧时间钉成「正常」。"
                "等 GPU 空闲了再跑一次。",
                file=sys.stderr,
            )
            return 2

    # 垂直同步开着的时候，帧时间被刷新率钉死——
    # 拿它当基线等于把「永远 60 FPS」钉成正常值，后面每次真降档都会被判成劣化。
    if summary.mode == "windowed" and summary.vsync_enabled:
        print(
            "[warn] 垂直同步开着：帧时间被刷新率压平，量的是「跟不跟得上刷新率」"
            "而不是渲染开销。",
            file=sys.stderr,
        )
        if args.record:
            print(
                "[error] 垂直同步开着时不记录基线：这样的帧时间恒定在刷新率上，"
                "钉成基线会让所有真实降档都被判成劣化。"
                "加 --disable-vsync 重跑一次。",
                file=sys.stderr,
            )
            return 2

    # 基线按模式分开：无头基线的帧时间跟带窗口的没有可比性，
    # 拿错模式去比会得出毫无意义的结论。**档位也分开**：
    # 低档的帧时间天然更长（它就是省资源的），跟高档基线比会把设计判成劣化。
    if args.baseline:
        baseline_path = Path(args.baseline)
    elif args.record:
        # 记录时一律用「模式 + 档位」专属文件名，
        # 免得把另一种模式的基线覆盖掉，也不让不同档位互相覆盖。
        suffix = f"-{summary.quality}" if summary.quality else ""
        baseline_path = DEFAULT_BASELINE.parent / f"baseline-{summary.mode}{suffix}.json"
    else:
        baseline_path = resolve_baseline_path(
            DEFAULT_BASELINE.parent, summary.mode, summary.quality
        )
    baseline = load_baseline(
        baseline_path, summary.mode, summary.quality, summary.vsync_enabled
    )

    if args.record:
        # **覆盖不全的结果不许记成基线。**
        #
        # 基线是「上一次正常的样子」——把一份只测了半张图的结果钉进去，
        # 后面每一轮都会拿它当「正常值」比，而那份数字根本不是正常的。
        # 2026-11-29 那份基线就是这么来的，而且它躺在库里一个多月没人发现，
        # 因为**没有任何东西会检查一份基线覆盖了哪些内容**。
        #
        # 与「拒绝记 vsync 锁住 / GPU 被占的结果」是同一个形状：
        # **别把不可信的数字钉成正常值。**
        problem = recordable_coverage_problem(payload)
        if problem:
            print("[error] 不记录基线：%s" % problem, file=sys.stderr)
            print(
                "[error] 基线要能回答「它覆盖了哪些内容」——"
                "覆盖不全的结果记进去，后面每一轮都会拿它当正常值比。",
                file=sys.stderr,
            )
            return 2
        baseline_path.parent.mkdir(parents=True, exist_ok=True)
        baseline_path.write_text(
            json.dumps(build_baseline(summary, machine=gpu), ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(f"基线已写入：{baseline_path}")
    elif baseline is None:
        print(
            "（没有 %s 模式%s的基线，本次不比较帧时间）"
            % (summary.mode, f"「{summary.quality}」档" if summary.quality else "")
        )

    issues = judge(summary, thresholds, baseline)
    # 覆盖闸门单独算：它是「这一轮到底测到了什么」的问题，
    # 与「测出来的数字达不达标」是两回事。
    issues.extend(coverage_issues(payload))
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
            "模式 %s｜画质档位 %s｜时长 %.0f 秒｜样本 %d｜瞬移 %d 次｜强制事件 %d 次"
            % (
                summary.mode,
                summary.quality or "（未记录）",
                summary.duration_seconds,
                summary.samples,
                summary.teleports,
                summary.events_forced,
            )
        )
        print(
            "  事件开始 自然 %d 次｜强制 %d 次｜条件成立 %d 帧"
            % (
                summary.natural_event_starts,
                summary.forced_event_starts,
                summary.condition_met_frames,
            )
        )
        print(
            "  内存 %.1f → %.1f MB（峰值 %.1f）｜周期漂移 %.3f MB/分钟（%d 个周期 × %.0f 秒）"
            % (
                summary.static_mem_start_mb,
                summary.static_mem_end_mb,
                summary.static_mem_peak_mb,
                summary.cycle_drift_mb_per_min,
                summary.cycle_count,
                summary.cycle_seconds,
            )
        )
        print(
            "  线性斜率 %.3f MB/分钟（稳态 %.3f ± %.3f）"
            % (
                summary.growth_mb_per_min,
                summary.growth_steady_mb_per_min,
                summary.growth_steady_se_mb_per_min,
            )
        )
        print(
            "  帧时间 平均 %.2fms｜P95 %.2fms｜最差 %.2fms（P99 %.2fms｜中位 %.2fms）｜孤儿节点峰值 %d"
            % (
                summary.avg_frame_ms,
                summary.p95_frame_ms,
                summary.worst_frame_ms,
                summary.p99_worst_frame_ms,
                summary.median_worst_frame_ms,
                summary.orphan_node_max,
            )
        )
        # 覆盖：**「没问题」只对它走过的地方成立**，所以这一段必须打在报告上。
        coverage_regions = summary.coverage.get("regions")
        if isinstance(coverage_regions, dict) and coverage_regions:
            print("  覆盖")
            for region_id, entry in sorted(coverage_regions.items()):
                seconds = coverage_seconds(entry)
                visits = 0
                if isinstance(entry, dict):
                    try:
                        visits = int(entry.get("visits", 0))
                    except (TypeError, ValueError):
                        visits = 0
                print("    %s：%.0f 秒，进入 %d 次" % (region_id, seconds, visits))
            wolves = summary.coverage.get("spawned_wolves_max")
            if wolves is not None:
                print(
                    "    刷出来的狼（峰值）%s 只｜玩家死亡 %s 次"
                    % (wolves, summary.coverage.get("player_deaths", 0))
                )
        for issue in issues:
            print(f"  {issue}")

    if failures:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
