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
    assert any(i.level == "FAIL" and "泄漏" in i.message for i in issues)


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
    assert any(i.level == "FAIL" and "泄漏" in i.message for i in issues)


def test_cycle_drift_of_linear_ramp_equals_slope() -> None:
    """纯线性增长时，「逐周期峰值漂移」必须等于真实斜率。

    这条守的是**时间归一化**：早先按整段跨度归一化，
    首尾三分之一的中位数其实落在各自那段的中点——
    两个中点之间的距离只有跨度的三分之二，
    于是真实斜率被系统性低估约三分之一，阈值也跟着被放宽。
    """
    rate = 2.0  # MB/分钟
    samples = [
        _sample(float(i * 10), 100.0 + rate * (float(i) * 10.0 / 60.0)) for i in range(120)
    ]
    summary = perf.summarize(_payload(samples, mode="headless"))
    assert summary.cycle_count >= 2
    assert summary.cycle_drift_mb_per_min == pytest.approx(rate, rel=0.05)


def test_natural_trigger_missing_fails_when_conditions_were_met() -> None:
    """条件成立过却一次自然触发都没有 → 必须判 FAIL。

    只看「自然触发 0 次」没法下结论——条件可能压根没凑齐。
    有了「条件成立过多少帧」这个对照项，才能把两种情况分开。
    """
    samples = _flat_samples(30)
    payload = _payload(samples, mode="headless")
    payload["summary"]["events_forced"] = 0
    payload["summary"]["natural_event_starts"] = 0
    payload["summary"]["condition_met_frames"] = 120
    summary = perf.summarize(payload)
    issues = perf.judge(summary, perf.Thresholds())
    assert any(i.level == "FAIL" and "自然触发" in i.message for i in issues)


def test_forced_run_reports_masked_natural_trigger_as_info() -> None:
    """强制开关会把自然触发盖住——这种情况只报 INFO，不该当失败。"""
    samples = _flat_samples(30)
    payload = _payload(samples, mode="headless")
    payload["summary"]["events_forced"] = 40
    payload["summary"]["natural_event_starts"] = 0
    payload["summary"]["condition_met_frames"] = 120
    summary = perf.summarize(payload)
    issues = perf.judge(summary, perf.Thresholds())
    assert [i for i in issues if i.level == "FAIL"] == []
    assert any(i.level == "INFO" and "盖住" in i.message for i in issues)


def test_natural_mode_without_met_conditions_is_only_info() -> None:
    """条件一次都没成立过 → 只是覆盖不足，不能当成故障。"""
    samples = _flat_samples(30)
    payload = _payload(samples, mode="headless")
    payload["summary"]["events_forced"] = 0
    payload["summary"]["natural_event_starts"] = 0
    payload["summary"]["condition_met_frames"] = 0
    summary = perf.summarize(payload)
    issues = perf.judge(summary, perf.Thresholds())
    assert [i for i in issues if i.level == "FAIL"] == []
    assert any(i.level == "INFO" for i in issues)


# --- 机器状态（GPU 争用）----------------------------------------------------


def test_parse_gpu_state_marks_busy_gpu_as_contended() -> None:
    """GPU 被别的程序占满时必须被认出来。

    实测：同一台机器、同一份脚本，GPU 空闲 16.6 ms、被占满 31 ms。
    不认出来的话，被污染的数字会被当成基线钉住。
    """
    state = perf.parse_gpu_state("100, 7448, 8188")
    assert state is not None
    assert state["utilization_pct"] == 100
    assert state["memory_used_mb"] == 7448
    assert state["contended"] is True


def test_parse_gpu_state_marks_idle_gpu_as_clean() -> None:
    state = perf.parse_gpu_state("3, 410, 8188")
    assert state is not None
    assert state["contended"] is False


def test_parse_gpu_state_handles_garbage() -> None:
    """读不到显卡信息时不能当成「干净」以外的任何东西，也不能崩。"""
    assert perf.parse_gpu_state("") is None
    assert perf.parse_gpu_state("N/A, N/A, N/A") is None
    assert perf.parse_gpu_state("无法识别的输出") is None


def test_baseline_records_machine_state() -> None:
    """基线里要带上机器状态——否则后来的人不知道这数字是在什么条件下拍的。"""
    baseline = perf.build_baseline(
        perf.summarize(_payload(_flat_samples(10), mode="windowed")),
        machine={"utilization_pct": 0, "contended": False},
    )
    assert baseline["machine"]["utilization_pct"] == 0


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


def test_main_record_writes_baseline(tmp_path: Path, monkeypatch) -> None:
    # 机器状态要可控：测试不能依赖宿主机此刻有没有别的程序在占 GPU。
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(_payload(_flat_samples(10))), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 0
    assert baseline.is_file()
    assert json.loads(baseline.read_text(encoding="utf-8"))["schema"] == "perf-baseline/1"


def test_main_refuses_to_record_baseline_when_gpu_is_busy(tmp_path: Path, monkeypatch) -> None:
    """GPU 被占着的时候**不许**记录基线。

    被污染的帧时间一旦钉成基线，后面的每次跑都会被它判成「劣化」。
    """
    monkeypatch.setattr(
        perf,
        "gpu_state",
        lambda: {
            "utilization_pct": 100,
            "memory_used_mb": 7448,
            "memory_total_mb": 8188,
            "memory_ratio": 0.91,
            "contended": True,
        },
    )
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(_payload(_flat_samples(10), mode="windowed")), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 2
    assert not baseline.is_file()
