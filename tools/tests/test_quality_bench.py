"""``tools/quality_bench.py`` 的行为测试。

跟其它闸门一样，重点是**它该失败的时候确实会失败**：
一个永远绿的闸门等于没有闸门。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import quality_bench as qb  # noqa: E402
from perf_baseline import required_regions, summarize  # noqa: E402


def _payload(quality: str, coverage: dict | None) -> dict:
    payload = {
        "schema": "perf-soak/1",
        "mode": "windowed",
        "quality": quality,
        "vsync_enabled": False,
        "sample_interval_seconds": 10.0,
        "duration_seconds": 180.0,
        "samples": [
            {
                "t": float(i * 10),
                "static_mem_mb": 100.0,
                "avg_frame_ms": 3.0,
                "worst_frame_ms": 20.0,
                "frames": 60,
                "orphan_node_count": 0,
                "loaded_chunks": 100,
            }
            for i in range(18)
        ],
    }
    if coverage is not None:
        payload["coverage"] = coverage
    return payload


def _run(quality: str, coverage: dict | None, name: str = "soak.json") -> dict:
    return {
        "path": Path(name),
        "tier": quality,
        "mode": "windowed",
        "vsync": False,
        "summary": summarize(_payload(quality, coverage)),
    }


def _full_coverage() -> dict:
    """覆盖到区表里的每一个区。

    清单来自**区表本身**，不写死 id：区表变了用例也不该失效。
    """
    required = required_regions()
    assert required is not None and required
    return {
        "regions": {
            region_id: {"seconds": 100.0, "visits": 3} for region_id in required
        },
        "waypoints": [],
    }


def _coverage_without(region_id: str) -> dict:
    coverage = _full_coverage()
    coverage["regions"].pop(region_id, None)
    return coverage


# --- 覆盖：三档必须是在同一段内容上比的 ---------------------------------------


def test_runs_with_the_same_coverage_are_comparable() -> None:
    runs = [
        _run("low", _full_coverage(), "soak_windowed_low.json"),
        _run("high", _full_coverage(), "soak_windowed_high.json"),
    ]
    assert qb.check_comparable(runs) == []


def test_run_that_missed_a_region_is_rejected() -> None:
    """**负例**：某一档没跑到某个区 → 必须报错。

    它测的不是同一段内容，帧时间不是「这一档的开销」，
    而是「这一档 + 少跑了的那些内容」的开销——比出来的结论是假的。
    """
    required = required_regions()
    assert required is not None and required
    missing = sorted(required)[0]
    runs = [
        _run("low", _full_coverage(), "soak_windowed_low.json"),
        _run("high", _coverage_without(missing), "soak_windowed_high.json"),
    ]
    problems = qb.check_comparable(runs)
    assert any(missing in problem for problem in problems), problems


def test_legacy_run_without_coverage_is_rejected() -> None:
    """老结果没有覆盖段 → 必须报错，不能当成「覆盖齐了」。

    **查不到就不能当成通过**：闸门静默失效比没有闸门更糟。
    """
    runs = [
        _run("low", _full_coverage(), "soak_windowed_low.json"),
        _run("high", None, "soak_windowed_high.json"),
    ]
    problems = qb.check_comparable(runs)
    assert any("覆盖" in problem for problem in problems), problems


def test_unreadable_region_table_fails_loudly(monkeypatch) -> None:
    """区表读不到 → 覆盖闸门不能静默失效，必须报错。"""
    monkeypatch.setattr(qb, "required_regions", lambda: None)
    runs = [_run("low", _full_coverage(), "soak_windowed_low.json")]
    problems = qb.check_comparable(runs)
    assert any("区表" in problem for problem in problems), problems


# --- 既有口径：模式与垂直同步 -----------------------------------------------


def test_mixed_modes_are_rejected() -> None:
    """无头模式的帧时间不含渲染开销，和带窗口的数字不能放一起比。"""
    runs = [
        _run("low", _full_coverage(), "soak_windowed_low.json"),
        _run("high", _full_coverage(), "soak_headless_high.json"),
    ]
    runs[1]["mode"] = "headless"
    problems = qb.check_comparable(runs)
    assert any("渲染模式不一致" in problem for problem in problems), problems


def test_vsync_locked_runs_are_rejected() -> None:
    """同步开着 → 帧时间被刷新率钉死，三档看起来一模一样。"""
    runs = [
        _run("low", _full_coverage(), "soak_windowed_low.json"),
        _run("high", _full_coverage(), "soak_windowed_high.json"),
    ]
    runs[1]["vsync"] = True
    problems = qb.check_comparable(runs)
    assert any("垂直同步" in problem for problem in problems), problems
