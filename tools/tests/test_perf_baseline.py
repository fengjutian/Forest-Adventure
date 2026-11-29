"""``tools/perf_baseline.py`` 的行为测试。

跟主线对齐校验一样，重点是**它该失败的时候确实会失败**：
一个永远绿的闸门等于没有闸门。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import perf_baseline as perf  # noqa: E402


def _sample(t: float, mem: float, **extra) -> dict:
    sample = {
        "t": t,
        "static_mem_mb": mem,
        "static_max_mb": mem + 1.0,
        "object_count": 1000,
        "node_count": 200,
        "orphan_node_count": 0,
        "render_objects": 50,
        "render_primitives": 500,
        "video_mem_mb": 100.0,
        "avg_frame_ms": 10.0,
        "worst_frame_ms": 20.0,
        "frames": 60,
        "loaded_chunks": 9,
    }
    sample.update(extra)
    return sample


def _payload(samples: list[dict], mode: str = "windowed") -> dict:
    return {
        "schema": "perf-soak/1",
        "mode": mode,
        "duration_seconds": float(samples[-1]["t"]) if samples else 0.0,
        "sample_interval_seconds": 10.0,
        "samples": samples,
        "summary": {"teleports": 12, "events_forced": 24, "sample_count": len(samples)},
    }


def _flat_samples(count: int = 10) -> list[dict]:
    """内存**恒定**的样本。

    注意「看起来差不多平」不行：0.05 MB/10 秒就是 0.3 MB/分钟，
    照样会被增长阈值判 FAIL。这里的基准必须是真正平的。
    """
    return [_sample(float(i * 10), 100.0) for i in range(count)]


# --- 斜率 --------------------------------------------------------------------


def test_slope_of_flat_data_is_zero() -> None:
    samples = [_sample(float(i * 10), 100.0) for i in range(10)]
    assert perf.slope_mb_per_min(samples) == pytest.approx(0.0)


def test_slope_of_linear_data() -> None:
    """内存每分钟涨 0.5 MB，斜率就该是 0.5。"""
    samples = [_sample(float(i * 60), 100.0 + 0.5 * i) for i in range(10)]
    assert perf.slope_mb_per_min(samples) == pytest.approx(0.5, abs=1e-6)


def test_slope_needs_two_points() -> None:
    assert perf.slope_mb_per_min([_sample(0.0, 100.0)]) == 0.0


# --- 汇总 --------------------------------------------------------------------


def test_summarize_reads_frames_and_memory() -> None:
    samples = _flat_samples(10)
    samples[3]["avg_frame_ms"] = 30.0
    samples[3]["worst_frame_ms"] = 55.0
    samples[5]["orphan_node_count"] = 7
    summary = perf.summarize(_payload(samples))

    assert summary.samples == 10
    assert summary.mode == "windowed"
    assert summary.worst_frame_ms == pytest.approx(55.0)
    assert summary.orphan_node_max == 7
    assert summary.teleports == 12
    assert summary.events_forced == 24
    assert summary.static_mem_start_mb == pytest.approx(100.0)
    assert summary.static_mem_end_mb == pytest.approx(100.0)
    # 帧率按帧数加权，不是简单平均。
    assert summary.avg_frame_ms == pytest.approx((9 * 10.0 + 30.0) / 10.0)


def test_summarize_of_empty_payload() -> None:
    summary = perf.summarize(_payload([]))
    assert summary.samples == 0
    assert summary.avg_frame_ms == 0.0


def test_warmup_is_excluded_from_steady_growth() -> None:
    """开头的预热不该被算成泄漏。"""
    samples = [_sample(float(i * 10), 100.0 + i * 5.0) for i in range(4)]
    samples += [_sample(float(i * 10), 120.0) for i in range(4, 20)]
    summary = perf.summarize(_payload(samples))
    assert summary.growth_mb_per_min > summary.growth_steady_mb_per_min
    assert summary.growth_steady_mb_per_min == pytest.approx(0.0, abs=1e-6)


# --- 判定 --------------------------------------------------------------------


def test_clean_run_passes() -> None:
    summary = perf.summarize(_payload(_flat_samples(10)))
    issues = perf.judge(summary, perf.Thresholds())
    assert [i for i in issues if i.level == "FAIL"] == []


def test_memory_leak_fails() -> None:
    """稳态每分钟涨 2 MB → 必须判 FAIL。"""
    samples = [_sample(float(i * 10), 100.0 + 2.0 * i) for i in range(20)]
    summary = perf.summarize(_payload(samples))
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "内存增长" in i.message for i in issues)


def test_orphan_node_spike_fails() -> None:
    samples = _flat_samples(10)
    samples[4]["orphan_node_count"] = 500
    summary = perf.summarize(_payload(samples))
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "孤儿节点" in i.message for i in issues)


def test_headless_mode_does_not_judge_frame_rate() -> None:
    """无头模式的帧时间不代表渲染性能，不能据此判 FAIL。"""
    samples = _flat_samples(10)
    for sample in samples:
        sample["avg_frame_ms"] = 999.0
    summary = perf.summarize(_payload(samples, mode="headless"))
    issues = perf.judge(summary, perf.Thresholds())
    assert [i for i in issues if i.level == "FAIL"] == []
    assert any(i.level == "INFO" for i in issues)


def test_windowed_mode_judges_frame_rate() -> None:
    samples = _flat_samples(10)
    for sample in samples:
        sample["avg_frame_ms"] = 999.0
    summary = perf.summarize(_payload(samples, mode="windowed"))
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "平均帧时间" in i.message for i in issues)


def test_windowed_mode_judges_regression_against_baseline() -> None:
    """比基线慢 2 倍 → 必须判 FAIL。"""
    samples = _flat_samples(10)
    for sample in samples:
        sample["avg_frame_ms"] = 24.0
    summary = perf.summarize(_payload(samples, mode="windowed"))
    baseline = {"schema": "perf-baseline/1", "summary": {"avg_frame_ms": 10.0}}
    issues = perf.judge(summary, perf.Thresholds(), baseline)
    assert any(i.level == "FAIL" and "劣化" in i.message for i in issues)


def test_too_few_samples_fails() -> None:
    summary = perf.summarize(_payload(_flat_samples(3)))
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "样本" in i.message for i in issues)


# --- 真实尺度的合成数据 -------------------------------------------------------


def _cyclic_samples(minutes: float = 56.0, drift_mb_per_min: float = 0.0) -> list[dict]:
    """按实测形状造一串样本：内存随区块装卸**周期性起伏** + 线性漂移。

    实测形状：60 分钟里内存 102～125 MB 之间摆动（区块装卸），
    摆动幅度 ±11 MB，远大于泄漏信号。所以泄漏指标必须是**斜率**，
    用峰谷差会被振荡完全淹没。
    """
    samples = []
    steps = int(minutes * 6)
    for index in range(steps):
        t = index * 10.0
        swing = 11.0 * _triangle_wave(t, 120.0)
        mem = 113.0 + swing + drift_mb_per_min * (t / 60.0)
        samples.append(_sample(t, mem))
    return samples


def _triangle_wave(t: float, period: float) -> float:
    phase = (t % period) / period
    return 1.0 - 2.0 * phase if phase < 0.5 else 2.0 * phase - 1.0


def test_realistic_healthy_run_passes() -> None:
    """真实尺度下健康的长跑应当通过（含 ±11 MB 的周期性起伏）。"""
    samples = _cyclic_samples(drift_mb_per_min=0.05)
    summary = perf.summarize(_payload(samples, mode="headless"))
    issues = perf.judge(summary, perf.Thresholds())
    assert [i for i in issues if i.level == "FAIL"] == [], issues


def test_realistic_leak_fails() -> None:
    """同样的形状加上 1.5 MB/分钟的漂移 → 必须判 FAIL。"""
    samples = _cyclic_samples(drift_mb_per_min=1.5)
    summary = perf.summarize(_payload(samples, mode="headless"))
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "内存增长" in i.message for i in issues)


def test_swing_alone_is_not_treated_as_leak() -> None:
    """只有振荡、没有漂移时，斜率必须接近 0。"""
    samples = _cyclic_samples(drift_mb_per_min=0.0)
    summary = perf.summarize(_payload(samples, mode="headless"))
    assert abs(summary.growth_steady_mb_per_min) < 0.05
    # 峰谷差很大（振荡），但泄漏指标不该跟着大。
    values = [float(s["static_mem_mb"]) for s in samples]
    assert max(values) - min(values) > 5.0


# --- 读写 --------------------------------------------------------------------


def test_load_payload_rejects_missing_file(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        perf.load_payload(tmp_path / "nope.json")


def test_load_payload_rejects_wrong_schema(tmp_path: Path) -> None:
    path = tmp_path / "soak.json"
    path.write_text(json.dumps({"schema": "other/9", "samples": []}), encoding="utf-8")
    with pytest.raises(ValueError):
        perf.load_payload(path)


def test_load_payload_rejects_broken_json(tmp_path: Path) -> None:
    path = tmp_path / "soak.json"
    path.write_text("{ not json", encoding="utf-8")
    with pytest.raises(ValueError):
        perf.load_payload(path)


def test_load_baseline_returns_none_when_absent(tmp_path: Path) -> None:
    assert perf.load_baseline(tmp_path / "baseline.json") is None


def test_load_baseline_rejects_wrong_schema(tmp_path: Path) -> None:
    path = tmp_path / "baseline.json"
    path.write_text(json.dumps({"schema": "nope/1"}), encoding="utf-8")
    assert perf.load_baseline(path) is None


def test_load_baseline_rejects_mode_mismatch(tmp_path: Path) -> None:
    """无头基线不能拿去比带窗口的帧时间。"""
    path = tmp_path / "baseline.json"
    path.write_text(
        json.dumps({"schema": "perf-baseline/1", "mode": "headless"}), encoding="utf-8"
    )
    assert perf.load_baseline(path, "windowed") is None
    assert perf.load_baseline(path, "headless") is not None


def test_resolve_baseline_path_prefers_mode_specific(tmp_path: Path) -> None:
    (tmp_path / "baseline.json").write_text("{}", encoding="utf-8")
    assert perf.resolve_baseline_path(tmp_path, "headless").name == "baseline.json"

    (tmp_path / "baseline-windowed.json").write_text("{}", encoding="utf-8")
    assert perf.resolve_baseline_path(tmp_path, "windowed").name == "baseline-windowed.json"
    assert perf.resolve_baseline_path(tmp_path, "headless").name == "baseline.json"


def test_build_baseline_round_trip(tmp_path: Path) -> None:
    summary = perf.summarize(_payload(_flat_samples(10)))
    path = tmp_path / "baseline.json"
    path.write_text(json.dumps(perf.build_baseline(summary)), encoding="utf-8")
    loaded = perf.load_baseline(path)
    assert loaded is not None
    assert loaded["schema"] == "perf-baseline/1"
    assert loaded["summary"]["samples"] == 10


# --- 命令行 ------------------------------------------------------------------


def test_main_exit_codes(tmp_path: Path, capsys) -> None:
    current = tmp_path / "soak.json"

    # 数据不可用 → 2
    current.write_text(json.dumps(_payload(_flat_samples(10))), encoding="utf-8")
    current.write_text(json.dumps({"schema": "bad/1"}), encoding="utf-8")
    assert perf.main(["--current", str(current)]) == 2

    # 干净 → 0
    current.write_text(json.dumps(_payload(_flat_samples(10))), encoding="utf-8")
    assert perf.main(["--current", str(current)]) == 0

    # 泄漏 → 1
    leaking = [_sample(float(i * 10), 100.0 + 2.0 * i) for i in range(20)]
    current.write_text(json.dumps(_payload(leaking)), encoding="utf-8")
    assert perf.main(["--current", str(current)]) == 1


def test_main_record_writes_baseline(tmp_path: Path) -> None:
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(_payload(_flat_samples(10))), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 0
    assert baseline.is_file()
    assert json.loads(baseline.read_text(encoding="utf-8"))["schema"] == "perf-baseline/1"
