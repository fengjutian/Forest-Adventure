"""``tools/perf_baseline.py`` 的行为测试。

跟主线对齐校验一样，重点是**它该失败的时候确实会失败**：
一个永远绿的闸门等于没有闸门。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import json
import sys
from datetime import date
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
    """比基线慢 2 倍 → 必须判 FAIL。

    现在比帧时间之前要先确认**基线与这一轮测的是同一段内容**，
    所以这份夹具两边都带覆盖证据——真实的长跑结果本来就带。
    """
    samples = _flat_samples(10)
    for sample in samples:
        sample["avg_frame_ms"] = 24.0
    coverage = _coverage({"pine_valley": 100.0, "fog_forest": 100.0})
    summary = perf.summarize(_payload(samples, mode="windowed"))
    summary.coverage = coverage
    baseline = {
        "schema": "perf-baseline/1",
        "summary": {"avg_frame_ms": 10.0, "coverage": coverage},
    }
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


def test_build_baseline_stamps_todays_date() -> None:
    """时间戳必须是**记录当天**，不能是写死的某个历史日期。

    写死的话以后每次 --record 都会盖上同一个假日期，
    后来的人根本不知道这份基线是新是旧。
    """
    summary = perf.summarize(_payload(_flat_samples(10)))
    baseline = perf.build_baseline(summary)
    assert baseline["recorded_at"] == date.today().isoformat()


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
    payload = _payload(_flat_samples(10))
    # 现在 `--record` 只收**覆盖齐了**的结果（见下面的负例），
    # 所以这份夹具得带上覆盖证据——真实的长跑结果本来就带。
    payload["coverage"] = _full_coverage()
    current.write_text(json.dumps(payload), encoding="utf-8")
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


# --- 画质档位：基线必须按档位分开 ----------------------------------------------

def test_summarize_reads_quality_tier() -> None:
    payload = _payload(_flat_samples(10))
    payload["quality"] = "low"
    assert perf.summarize(payload).quality == "low"


def test_build_baseline_records_quality_tier() -> None:
    payload = _payload(_flat_samples(10))
    payload["quality"] = "medium"
    baseline = perf.build_baseline(perf.summarize(payload))
    assert baseline["quality"] == "medium"
    assert baseline["summary"]["quality"] == "medium"


def test_load_baseline_rejects_quality_mismatch(tmp_path: Path) -> None:
    """**不同档位的帧时间没有可比性**：低档天生比高档慢。

    拿高档基线去卡低档，等于把「省资源」判成「劣化」。
    """
    path = tmp_path / "baseline-windowed-high.json"
    path.write_text(
        json.dumps(
            {"schema": "perf-baseline/1", "mode": "windowed", "quality": "high"},
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )
    assert perf.load_baseline(path, "windowed", "high") is not None
    assert perf.load_baseline(path, "windowed", "low") is None


def test_load_baseline_accepts_legacy_baseline_without_quality(tmp_path: Path) -> None:
    """老基线没记档位 → 当通用基线，仍然可用（不能因此让历史基线全部失效）。"""
    path = tmp_path / "baseline-windowed.json"
    path.write_text(
        json.dumps({"schema": "perf-baseline/1", "mode": "windowed"}), encoding="utf-8"
    )
    assert perf.load_baseline(path, "windowed", "low") is not None


def test_resolve_baseline_path_prefers_quality_specific(tmp_path: Path) -> None:
    (tmp_path / "baseline-windowed.json").write_text("{}", encoding="utf-8")
    assert perf.resolve_baseline_path(tmp_path, "windowed", "low").name == "baseline-windowed.json"

    (tmp_path / "baseline-windowed-low.json").write_text("{}", encoding="utf-8")
    assert perf.resolve_baseline_path(tmp_path, "windowed", "low").name == "baseline-windowed-low.json"
    # 没有低档专属基线时，回落到通用基线
    assert perf.resolve_baseline_path(tmp_path, "windowed", "high").name == "baseline-windowed.json"


def test_low_tier_run_is_not_judged_as_regression_against_high_baseline(
    tmp_path: Path, monkeypatch
) -> None:
    """**负例**：低档 25ms vs 高档基线 16.6ms，比例 1.5 倍（超过 1.25 容差）。

    没有按档位分基线时，这会被判成「相对基线劣化 1.5 倍」直接 FAIL——
    但它其实是低档的正常表现。按档位分开之后，低档跑出来的数字
    不该被高档基线卡住。

    数值取 25ms 是有讲究的：它必须**低于**绝对阈值 33.4ms（≈30 FPS），
    否则先撞上的是「这档自己就没到 30 FPS」，那跟基线比对的逻辑无关。
    """
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    baseline_dir = tmp_path / "perf"
    baseline_dir.mkdir(parents=True, exist_ok=True)
    (baseline_dir / "baseline-windowed-high.json").write_text(
        json.dumps(
            {
                "schema": "perf-baseline/1",
                "mode": "windowed",
                "quality": "high",
                "summary": {"avg_frame_ms": 16.6},
            },
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )

    slow_samples = [_sample(float(i * 10), 100.0, avg_frame_ms=25.0) for i in range(10)]
    payload = _payload(slow_samples, mode="windowed")
    payload["quality"] = "low"
    current = tmp_path / "soak_low.json"
    current.write_text(json.dumps(payload), encoding="utf-8")

    # 显式指向高档基线时，它仍然会被拒用（档位不匹配）→ 不判劣化。
    code = perf.main(
        ["--current", str(current), "--baseline", str(baseline_dir / "baseline-windowed-high.json")]
    )
    assert code == 0


# --- 垂直同步：开着的话帧时间没有意义 ------------------------------------------


def test_summarize_reads_vsync_state() -> None:
    payload = _payload(_flat_samples(10))
    assert perf.summarize(payload).vsync_enabled is None  # 老结果没这个字段

    payload["vsync_enabled"] = False
    assert perf.summarize(payload).vsync_enabled is False
    payload["vsync_enabled"] = True
    assert perf.summarize(payload).vsync_enabled is True


def test_vsync_locked_windowed_run_is_not_judged_on_frame_time() -> None:
    """**假通过**要挡住：同步开着时帧时间被刷新率钉死。

    40ms 的平均帧时间在 33.4ms 阈值之下吗？不，40 > 33.4，
    所以这里用 20ms：它低于阈值，判定会「通过」——
    但真实情况是这一档根本没跟上刷新率，数字全是同步压出来的。
    """
    payload = _payload(_flat_samples(10), mode="windowed")
    payload["vsync_enabled"] = True
    samples = [_sample(float(i * 10), 100.0, avg_frame_ms=20.0) for i in range(10)]
    payload["samples"] = samples
    summary = perf.summarize(payload)
    issues = perf.judge(summary, perf.Thresholds(), None)
    assert not [i for i in issues if i.level == "FAIL"], issues
    assert any("垂直同步" in i.message for i in issues)


def test_main_refuses_to_record_vsync_locked_baseline(tmp_path: Path, monkeypatch) -> None:
    """同步开着时钉基线 = 把「永远 60 FPS」钉成正常值。

    以后每次真降档都会被它判成劣化。
    """
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    payload = _payload(_flat_samples(10), mode="windowed")
    payload["vsync_enabled"] = True
    current = tmp_path / "soak.json"
    current.write_text(json.dumps(payload), encoding="utf-8")
    baseline = tmp_path / "perf" / "baseline.json"
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 2
    assert not baseline.is_file()


def test_load_baseline_rejects_vsync_mismatch(tmp_path: Path) -> None:
    """锁住同步拍的基线不能拿去比关掉同步的跑法。

    基线是同步锁住的（vsync_enabled=true）：
    - 同样锁着同步的跑法 → 状态一致，可以用；
    - 关掉同步的跑法 → 状态不一致，拒绝使用（否则会把「更慢」误判成劣化）。
    """
    path = tmp_path / "baseline-windowed.json"
    path.write_text(
        json.dumps(
            {"schema": "perf-baseline/1", "mode": "windowed", "vsync_enabled": True},
            ensure_ascii=False,
        ),
        encoding="utf-8",
    )
    assert perf.load_baseline(path, "windowed", "", True) is not None
    assert perf.load_baseline(path, "windowed", "", False) is None


# --- 覆盖闸门：这一轮到底测到了什么 ------------------------------------------


def _coverage(regions: dict[str, float], waypoints: list[dict] | None = None) -> dict:
    """造一段覆盖证据（形状与长跑脚本写出来的 `coverage` 一致）。"""
    return {
        "regions": {
            region_id: {"seconds": seconds, "visits": 1}
            for region_id, seconds in regions.items()
        },
        "waypoints": waypoints if waypoints is not None else [],
        "unvisited_regions": [],
    }


def _full_coverage() -> dict:
    """覆盖到区表里的每一个区。

    清单读**区表本身**：区表变了用例也不该失效。
    """
    required = perf.required_regions()
    assert required is not None and required
    return _coverage({region_id: 100.0 for region_id in required})


def _waypoint(index: int, x: float, z: float, visits: int = 1) -> dict:
    """造一个路点条目（形状与长跑脚本写出来的一致）。"""
    return {
        "index": index,
        "label": "路点%d" % index,
        "x": x,
        "z": z,
        "region": "",
        "visits": visits,
    }


def test_required_regions_comes_from_the_region_table() -> None:
    """要求覆盖的区必须来自**区表本身**，不能是手抄的清单。

    手抄的清单会漏：新增一个区而忘了加进去，
    覆盖闸门就会对那个区睁一只眼闭一只眼。
    """
    required = perf.required_regions()
    assert required is not None
    assert "pine_valley" in required
    assert "fog_forest" in required


def test_coverage_gate_passes_when_every_region_was_visited() -> None:
    required = perf.required_regions()
    assert required is not None and required
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage({region_id: 100.0 for region_id in required})
    issues = perf.coverage_issues(payload)
    assert [i for i in issues if i.level == "FAIL"] == []


def test_coverage_gate_fails_when_a_region_was_never_visited() -> None:
    """**负例**：漏掉任意一个区都必须判 FAIL。"""
    required = perf.required_regions()
    assert required is not None and required
    missing = sorted(required)[0]
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage(
        {region_id: 100.0 for region_id in required if region_id != missing}
    )
    issues = perf.coverage_issues(payload)
    assert any(i.level == "FAIL" and missing in i.message for i in issues)


def test_coverage_gate_catches_the_fog_forest_gap() -> None:
    """§7.5 那个坑：路线没到过雾林，报告却像覆盖了全世界。

    原来的长跑路线六个路点 z 全部 ≥ −300，雾林在 z ≤ −400——
    于是那份「60 分钟内存几乎不涨」的结论从来没覆盖过雾林内容，
    而报告里没有任何地方能看出这一点。
    """
    required = perf.required_regions()
    assert required is not None
    assert "fog_forest" in required, "区表里没有雾林了——这个用例针对的就是它"
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage(
        {region_id: 100.0 for region_id in required if region_id != "fog_forest"}
    )
    issues = perf.coverage_issues(payload)
    assert any(i.level == "FAIL" and "fog_forest" in i.message for i in issues)


def test_coverage_gate_fails_when_a_waypoint_was_never_visited() -> None:
    """**负例**：区覆盖了，但这一区里某个路点没走到 → 也要判 FAIL。

    雾林有 5 个路点（灯链起点、灯链中段、灯龛、狼窝、旧柴棚），
    只走到 1 个也算「覆盖了雾林」，但那显然不是「压过雾林」。
    """
    required = perf.required_regions()
    assert required is not None
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage(
        {region_id: 100.0 for region_id in required},
        [
            {"index": 0, "label": "营地", "visits": 3},
            {"index": 1, "label": "灯龛", "visits": 0},
        ],
    )
    issues = perf.coverage_issues(payload)
    assert any(i.level == "FAIL" and "灯龛" in i.message for i in issues)


def test_coverage_gate_reports_legacy_results_as_info_not_failure() -> None:
    """老结果没有覆盖段 → 只报 INFO，不能当成失败。

    老结果是过去拍的，拿今天的标准去否定它没有意义；
    但也不能当成通过——所以要把「这一轮没法验覆盖」说出来。
    """
    payload = _payload(_flat_samples(10), mode="headless")
    issues = perf.coverage_issues(payload)
    assert [i for i in issues if i.level == "FAIL"] == []
    assert any(i.level == "INFO" and "覆盖" in i.message for i in issues)


def test_coverage_gate_fails_when_the_region_table_is_unreadable(monkeypatch) -> None:
    """**查不到就不能当成通过**：闸门静默失效比没有闸门更糟。"""
    monkeypatch.setattr(perf, "REGIONS_TABLE", Path("不存在的/regions.json"))
    required = {"pine_valley", "fog_forest"}
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage({region_id: 100.0 for region_id in required})
    issues = perf.coverage_issues(payload)
    assert any(i.level == "FAIL" and "区表" in i.message for i in issues)


def test_main_fails_when_a_region_was_never_visited(tmp_path: Path, monkeypatch) -> None:
    """端到端：退出码必须是 1（这条是真正的闸门，不只是报告里的一句话）。"""
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    required = perf.required_regions()
    assert required is not None and required
    missing = sorted(required)[0]
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage(
        {region_id: 100.0 for region_id in required if region_id != missing}
    )
    current = tmp_path / "soak.json"
    current.write_text(json.dumps(payload), encoding="utf-8")
    assert perf.main(["--current", str(current)]) == 1


def test_baseline_records_which_regions_it_covered() -> None:
    """基线要记下它覆盖了哪些区。

    后来的人看到一份「内存几乎不涨」的基线，
    得知道这个结论是在什么范围里测出来的。
    """
    required = perf.required_regions()
    assert required is not None
    payload = _payload(_flat_samples(10), mode="headless")
    payload["coverage"] = _coverage({region_id: 80.0 for region_id in required})
    baseline = perf.build_baseline(perf.summarize(payload))
    covered = baseline["summary"]["coverage"]["regions"]
    assert set(covered) == set(required)
    assert covered["fog_forest"]["seconds"] == 80.0


# --- 基线本身也要经得起问：它覆盖了哪些内容 -------------------------------
#
# 基线是「上一次正常的样子」。可 2026-11-29 那份基线**从来没覆盖过雾林**，
# 却一直躺在库里当「正常值」比——报告里没有任何地方能看出这一点。
# 这一组用例钉住两件事：
#   ① 覆盖不全的结果**不许**被记成基线（P0）；
#   ② 拿基线比帧时间之前，先确认**基线与这一轮测的是同一段内容**（P1）。


def test_record_refuses_a_result_that_missed_a_region(
    tmp_path: Path, monkeypatch
) -> None:
    """**负例**：漏了一个区的结果**不许**被记成基线。

    基线是「上一次正常的样子」——把一份只测了半张图的结果钉进去，
    后面每一轮都会拿它当「正常值」比，而那份数字根本不是正常的。
    2026-11-29 那份基线就是这么来的。
    """
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    required = perf.required_regions()
    assert required is not None and required
    missing = sorted(required)[0]
    payload = _payload(_flat_samples(10))
    payload["coverage"] = _coverage(
        {region_id: 100.0 for region_id in required if region_id != missing}
    )
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(payload), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 2
    # 关键：**不能写出来**。退出码红不红是次要的，写出去才是真的坏事。
    assert not baseline.is_file()


def test_record_refuses_a_result_without_coverage_evidence(
    tmp_path: Path, monkeypatch
) -> None:
    """**负例**：没有覆盖证据 → 不知道它测到了什么 → 不许记成基线。

    **查不到就不能当成通过**：闸门静默失效比没有闸门更糟。
    """
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    payload = _payload(_flat_samples(10))
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(payload), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 2
    assert not baseline.is_file()


def test_record_accepts_a_fully_covered_result(tmp_path: Path, monkeypatch) -> None:
    """正例：覆盖齐了就能记（并且记下来的那份带着覆盖证据）。"""
    monkeypatch.setattr(perf, "gpu_state", lambda: None)
    payload = _payload(_flat_samples(10))
    payload["coverage"] = _full_coverage()
    current = tmp_path / "soak.json"
    baseline = tmp_path / "perf" / "baseline.json"
    current.write_text(json.dumps(payload), encoding="utf-8")
    assert perf.main(["--current", str(current), "--baseline", str(baseline), "--record"]) == 0
    assert baseline.is_file()
    recorded = json.loads(baseline.read_text(encoding="utf-8"))
    assert set(recorded["summary"]["coverage"]["regions"]) == set(perf.required_regions())


def test_coverage_mismatch_detects_different_regions() -> None:
    """基线只覆盖了松木林、这一轮连雾林也跑了 → 不是同一段内容。"""
    base = _coverage({"pine_valley": 100.0})
    current = _coverage({"pine_valley": 100.0, "fog_forest": 100.0})
    assert perf.coverage_mismatch(base, current) is not None


def test_coverage_mismatch_detects_a_changed_route() -> None:
    """区一样、但路点变了 → 也不是同一段内容。

    「区覆盖了」不等于「这一区的内容都被压到了」——
    雾林有 5 个路点，只走到 1 个也算法「覆盖了雾林」。
    """
    base = _coverage(
        {"pine_valley": 100.0, "fog_forest": 100.0}, [_waypoint(0, 0.0, 0.0)]
    )
    current = _coverage(
        {"pine_valley": 100.0, "fog_forest": 100.0}, [_waypoint(0, 0.0, -400.0)]
    )
    assert perf.coverage_mismatch(base, current) is not None


def test_same_coverage_is_not_a_mismatch() -> None:
    """正例：覆盖一致 → 没有问题。"""
    coverage = _coverage(
        {"pine_valley": 100.0, "fog_forest": 100.0}, [_waypoint(0, 0.0, 0.0)]
    )
    assert perf.coverage_mismatch(coverage, coverage) is None


def test_legacy_coverage_is_not_comparable() -> None:
    """老基线没有覆盖段 → **比不了**，不是「一致」。

    返回 None 表示「没法比」，调用方据此跳过帧时间比较。
    """
    assert perf.coverage_mismatch({}, _coverage({"pine_valley": 1.0})) is None
    assert perf.coverage_mismatch(_coverage({"pine_valley": 1.0}), {}) is None


def test_frame_time_verdict_is_withheld_when_coverage_differs() -> None:
    """**负例**：基线与这一轮测的不是同一段内容 → 不下帧时间结论。

    基线少测了内容，它的帧时间天然偏低，于是每一轮都被判成「劣化」；
    基线多测了内容，反过来每一轮都显得「变快了」。两种都是假的。
    """
    summary = perf.summarize(_payload(_flat_samples(10), mode="windowed"))
    summary.coverage = _coverage({"pine_valley": 100.0, "fog_forest": 100.0})
    baseline = {
        "summary": {
            "avg_frame_ms": 1.0,
            "coverage": _coverage({"pine_valley": 100.0}),
        }
    }
    issues = perf.judge(summary, perf.Thresholds(), baseline)
    assert any(i.level == "FAIL" and "同一段内容" in i.message for i in issues)


def test_frame_time_is_compared_when_coverage_matches() -> None:
    """正例：覆盖一致 → 照常比帧时间。"""
    coverage = _coverage({"pine_valley": 100.0, "fog_forest": 100.0})
    summary = perf.summarize(_payload(_flat_samples(10), mode="windowed"))
    summary.coverage = coverage
    baseline = {"summary": {"avg_frame_ms": 1.0, "coverage": coverage}}
    issues = perf.judge(summary, perf.Thresholds(), baseline)
    assert not any(i.level == "FAIL" and "同一段内容" in i.message for i in issues)


def test_legacy_baseline_means_no_frame_time_verdict() -> None:
    """老基线没有覆盖证据 → 不比较帧时间，但要说出来（不是静默跳过）。

    不能验证可比性的数字，不该拿来下结论——
    这跟「模式/档位对不上就不用它比帧时间」是同一个理由。
    """
    summary = perf.summarize(_payload(_flat_samples(10), mode="windowed"))
    summary.coverage = _full_coverage()
    baseline = {"summary": {"avg_frame_ms": 1.0}}
    issues = perf.judge(summary, perf.Thresholds(), baseline)
    assert any(i.level == "INFO" and "覆盖证据" in i.message for i in issues)
    assert not any(i.level == "FAIL" and "劣化" in i.message for i in issues)
