"""``tools/check_world_events.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查
和「检查器有效」看起来一模一样。所以每条检查都配一条负例：
把该坏的东西弄坏，断言它**确实**被报出来。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_world_events as checker  # noqa: E402


def _event(
    event_id: str = "night_bloom",
    display_name: str = "夜间发光",
    conditions: list | None = None,
    linger_minutes: float = 1.0,
    cooldown_minutes: float = 480.0,
    one_shot: bool = False,
) -> dict:
    return {
        "event_id": event_id,
        "display_name": display_name,
        "conditions": conditions
        if conditions is not None
        else [
            {"type": "time_window", "from": 1260.0, "to": 240.0},
            {"type": "player_in_region", "region": "creek_upper"},
        ],
        "linger_minutes": linger_minutes,
        "cooldown_minutes": cooldown_minutes,
        "one_shot": one_shot,
    }


def _tres(
    event_id: str = "night_bloom",
    display_name: str = "夜间发光",
    conditions: list | None = None,
    linger_minutes: float = 1.0,
    cooldown_minutes: float = 480.0,
    one_shot: bool = False,
) -> str:
    """写出一份与生成器同构的 .tres 文本。

    Godot 不写默认值（``one_shot = false`` 那行整个不存在），
    条件数组在较长时会被拆成多行——这里照着那个形状写。
    """
    conditions = (
        conditions
        if conditions is not None
        else [
            {"type": "time_window", "from": 1260.0, "to": 240.0},
            {"type": "player_in_region", "region": "creek_upper"},
        ]
    )
    lines = []
    for condition in conditions:
        body = ", ".join(f'"{key}": {json.dumps(value)}' for key, value in condition.items())
        lines.append("{" + body + "}")
    array = ", ".join(lines)
    one_shot_line = "\none_shot = true" if one_shot else ""
    return (
        '[gd_resource type="Resource" script_class="WorldEventDefinition" format=3]\n'
        "\n"
        '[ext_resource type="Script" path="res://scripts/world/world_event_definition.gd" id="1_event"]\n'
        "\n"
        "[resource]\n"
        'script = ExtResource("1_event")\n'
        f'event_id = &"{event_id}"\n'
        f'display_name = "{display_name}"\n'
        f"conditions = Array[Dictionary]([{array}])\n"
        f"linger_minutes = {linger_minutes}\n"
        f"cooldown_minutes = {cooldown_minutes}"
        f"{one_shot_line}\n"
    )


def _layout(
    tmp_path: Path,
    events: list | None = None,
    tres_overrides: dict | None = None,
    extra_tres: str | None = None,
    code_ids: list | None = None,
    effect_ids: list | None = None,
    schema: str = "world-events/1",
) -> dict:
    """搭一套「本该全过」的仓库布局，返回各部分的路径。"""
    events = events if events is not None else [_event()]
    event_dir = tmp_path / "events"
    event_dir.mkdir(parents=True, exist_ok=True)

    table = {"schema": schema, "events": events}
    (event_dir / "events.json").write_text(
        json.dumps(table, ensure_ascii=False, indent=2), encoding="utf-8"
    )

    tres_overrides = tres_overrides or {}
    for event in events:
        event_id = event["event_id"]
        override = tres_overrides.get(event_id, {})
        text = _tres(
            event_id=event_id,
            display_name=override.get("display_name", event["display_name"]),
            conditions=override.get("conditions", event["conditions"]),
            linger_minutes=override.get("linger_minutes", event["linger_minutes"]),
            cooldown_minutes=override.get("cooldown_minutes", event["cooldown_minutes"]),
            one_shot=override.get("one_shot", event["one_shot"]),
        )
        (event_dir / f"{event_id}.tres").write_text(text, encoding="utf-8")

    if extra_tres is not None:
        (event_dir / f"{extra_tres}.tres").write_text(_tres(event_id=extra_tres), encoding="utf-8")

    code_ids = code_ids if code_ids is not None else [event["event_id"] for event in events]
    manager_path = tmp_path / "world_event_manager.gd"
    entries = "\n".join(f'\t"res://resources/events/{event_id}.tres",' for event_id in code_ids)
    manager_path.write_text(
        "extends Node\nconst EVENT_DEFINITIONS := [\n" + entries + "\n]\n",
        encoding="utf-8",
    )

    script_dir = tmp_path / "scripts"
    script_dir.mkdir(parents=True, exist_ok=True)
    effect_ids = effect_ids if effect_ids is not None else list(code_ids)
    for event_id in effect_ids:
        (script_dir / f"{event_id}.gd").write_text(
            "extends Node\n@export var event_id: StringName = &\"%s\"\n" % event_id,
            encoding="utf-8",
        )

    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir(parents=True, exist_ok=True)

    return {
        "table": event_dir / "events.json",
        "event_dir": event_dir,
        "manager": manager_path,
        "script_dir": script_dir,
        "scene_dir": scene_dir,
    }


def _errors(layout: dict) -> list[str]:
    return checker.run_all(
        table_path=layout["table"],
        event_dir=layout["event_dir"],
        manager_path=layout["manager"],
        script_dir=layout["script_dir"],
        scene_dir=layout["scene_dir"],
    )


# --- 基准：布局是对的时必须全过 ----------------------------------------------


def test_valid_layout_passes(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    assert _errors(layout) == []


def test_repository_passes() -> None:
    """仓库本身必须全过。"""
    assert checker.run_all() == []


# --- 负例：每条检查都要证明自己会失败 ----------------------------------------


def test_missing_table_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    layout["table"].unlink()
    errors = _errors(layout)
    assert any("事件表不存在" in error for error in errors)


def test_bad_schema_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, schema="world-events/99")
    errors = _errors(layout)
    assert any("schema" in error for error in errors)


def test_empty_events_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    layout["table"].write_text(
        json.dumps({"schema": "world-events/1", "events": []}), encoding="utf-8"
    )
    errors = _errors(layout)
    assert any("空" in error for error in errors)


def test_duplicate_event_id_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, events=[_event(), _event(display_name="又一个")])
    errors = _errors(layout)
    assert any("id 重复" in error for error in errors)


def test_illegal_event_id_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, events=[_event(event_id="Night Bloom")])
    errors = _errors(layout)
    assert any("id 不合法" in error for error in errors)


def test_unknown_condition_type_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, events=[_event(conditions=[{"type": "moon_phase", "value": 3}])]
    )
    errors = _errors(layout)
    assert any("未知条件类型" in error for error in errors)


def test_out_of_range_time_window_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, events=[_event(conditions=[{"type": "time_window", "from": 2000.0, "to": 240.0}])]
    )
    errors = _errors(layout)
    assert any("0..1440" in error for error in errors)


def test_unknown_weather_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, events=[_event(conditions=[{"type": "weather", "allow": ["snow"]}])]
    )
    errors = _errors(layout)
    assert any("未知天气" in error for error in errors)


def test_negative_cooldown_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, events=[_event(cooldown_minutes=-5.0)])
    errors = _errors(layout)
    assert any("cooldown_minutes 不能是负数" in error for error in errors)


def test_region_condition_without_region_is_reported(tmp_path: Path) -> None:
    """生态区条件（`region`）与地点条件（`player_in_region`）是两回事。

    前者读 RegionSystem（整片生态区），后者读地点触发器（一个点）。
    少了参数的话，条件会永远求值为假——事件在表里、在世界里从不发生，
    而没有任何报错。所以缺参数必须在这里被拦住。
    """
    layout = _layout(
        tmp_path, events=[_event(conditions=[{"type": "region", "region": ""}])]
    )
    errors = _errors(layout)
    assert any("region 为空" in error for error in errors)


def test_generated_resource_mismatch_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path,
        tres_overrides={"night_bloom": {"linger_minutes": 99.0}},
    )
    errors = _errors(layout)
    assert any("linger_minutes" in error and "不一致" in error for error in errors)


def test_generated_condition_mismatch_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path,
        tres_overrides={
            "night_bloom": {
                "conditions": [{"type": "player_in_region", "region": "somewhere_else"}]
            }
        },
    )
    errors = _errors(layout)
    assert any("条件与表不一致" in error for error in errors)


def test_missing_generated_resource_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    (layout["event_dir"] / "night_bloom.tres").unlink()
    errors = _errors(layout)
    assert any("缺少生成的资源" in error for error in errors)


def test_stale_generated_resource_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, extra_tres="old_event")
    errors = _errors(layout)
    assert any("多余的事件资源" in error for error in errors)


def test_code_list_missing_event_is_reported(tmp_path: Path) -> None:
    """表里加了事件却忘了在代码里登记：运行时不会加载它。"""
    layout = _layout(
        tmp_path,
        events=[_event(), _event(event_id="creek_surge", display_name="雨后涨水")],
        code_ids=["night_bloom"],
    )
    errors = _errors(layout)
    assert any("creek_surge" in error and "没有登记" in error for error in errors)


def test_code_list_extra_event_is_reported(tmp_path: Path) -> None:
    """代码里登记了表里没有的事件：它会加载，但没人知道它为什么存在。"""
    layout = _layout(tmp_path, code_ids=["night_bloom", "creek_surge"])
    errors = _errors(layout)
    assert any("creek_surge" in error and "事件表里没有它" in error for error in errors)


def test_event_without_effect_node_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, effect_ids=[])
    errors = _errors(layout)
    assert any("没有任何表现节点" in error for error in errors)


def test_effect_node_without_event_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, effect_ids=["night_bloom", "ghost_event"])
    errors = _errors(layout)
    assert any("ghost_event" in error for error in errors)


# --- 解析器本身 --------------------------------------------------------------


def test_conditions_parse_multiline(tmp_path: Path) -> None:
    """条件数组被 Godot 拆成多行时也要能读出来。"""
    path = tmp_path / "event.tres"
    path.write_text(
        _tres(
            conditions=[
                {"type": "time_window", "from": 1260.0, "to": 240.0},
                {"type": "weather", "allow": ["clear", "cloudy", "fog"]},
            ]
        ),
        encoding="utf-8",
    )
    parsed = checker.parse_event_tres(path)
    assert parsed["event_id"] == "night_bloom"
    assert len(parsed["conditions"]) == 2
    assert parsed["conditions"][1]["allow"] == ["clear", "cloudy", "fog"]


def test_missing_one_shot_means_false(tmp_path: Path) -> None:
    """Godot 不写默认值：one_shot 那行不存在时应当是 false，而不是「读不出来」。"""
    path = tmp_path / "event.tres"
    path.write_text(_tres(one_shot=False), encoding="utf-8")
    assert checker.parse_event_tres(path)["one_shot"] is False

    path.write_text(_tres(one_shot=True), encoding="utf-8")
    assert checker.parse_event_tres(path)["one_shot"] is True
