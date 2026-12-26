"""``tools/check_routes.py`` 的行为测试。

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

import check_routes as checker  # noqa: E402


# 区表夹具：雾林是 z ∈ [-512, -400] 的那条带，松木林是其余部分。
def _regions() -> dict[str, dict]:
    return {
        "pine_valley": {"id": "pine_valley", "z_min": -400.0, "z_max": 512.0},
        "fog_forest": {"id": "fog_forest", "z_min": -512.0, "z_max": -400.0},
    }


def _route(**overrides) -> dict:
    route = {
        "id": "west_gully",
        "display_name": "西坡的碎石沟",
        "region_id": "fog_forest",
        "gate_flag": "west_gully_open",
        "gate_message": "沟口的倒木太粗，徒手拖不动。",
        "points": [[-196.0, -352.0], [-211.0, -400.0], [-225.0, -448.0]],
        "width": 9.0,
        "clear_radius": 4.2,
        "carve_depth": 2.6,
        "carve_width": 6.0,
    }
    route.update(overrides)
    return route


def _ridge_pass(**overrides) -> dict:
    route = {
        "id": "ridge_pass",
        "display_name": "岭隘口",
        "region_id": "fog_forest",
        "gate_flag": "",
        "gate_message": "",
        "points": [[-30.0, -356.0], [-30.0, -400.0], [-33.0, -420.0]],
        "width": 14.0,
        "clear_radius": 5.0,
        "carve_depth": 0.0,
        "carve_width": 0.0,
    }
    route.update(overrides)
    return route


def _table(*routes: dict) -> dict:
    return {"schema": "world-routes/1", "routes": list(routes)}


def _write_table(tmp_path: Path, table: dict) -> Path:
    path = tmp_path / "routes.json"
    path.write_text(json.dumps(table, ensure_ascii=False), encoding="utf-8")
    return path


# --- 仓库自身 ---------------------------------------------------------------


def test_repository_has_no_route_problems() -> None:
    """仓库里的路线表必须干净。"""
    errors = checker.run_all()
    assert errors == [], errors


# --- 表本身 -----------------------------------------------------------------


def test_table_schema_must_match(tmp_path: Path) -> None:
    """schema 不对 → 报错（读的是别处的表也要挡下来）。"""
    path = _write_table(tmp_path, {"schema": "别处的表/1", "routes": [_route()]})
    table, errors = checker.load_table(path)
    assert table is None
    assert any("schema" in error for error in errors), errors


def test_empty_route_table_is_rejected(tmp_path: Path) -> None:
    """一条路线都没有 → 报错（表空了等于把设计要求整个丢掉）。"""
    path = _write_table(tmp_path, _table())
    table, errors = checker.load_table(path)
    assert table is None
    assert errors, errors


def test_duplicate_route_id_is_flagged() -> None:
    """id 重复 → 报错（两处同名会让存档与日志认错地方）。"""
    errors = checker.check_table(_table(_route(), _route()))
    assert any("id 重复" in error for error in errors), errors


def test_illegal_route_id_is_flagged() -> None:
    """id 不合法 → 报错。"""
    errors = checker.check_table(_table(_route(id="West Gully")))
    assert any("id 不合法" in error for error in errors), errors


def test_empty_display_name_is_flagged() -> None:
    """显示名为空 → 报错（提示里会写一个空名字）。"""
    errors = checker.check_table(_table(_route(display_name="  ")))
    assert any("display_name" in error for error in errors), errors


def test_gate_flag_without_message_is_flagged() -> None:
    """有旗标没提示 → 报错（玩家撞上关着的路却不知道为什么）。"""
    errors = checker.check_table(_table(_route(gate_message="")))
    assert any("gate_flag 与 gate_message" in error for error in errors), errors


def test_message_without_gate_flag_is_flagged() -> None:
    """有提示没旗标 → 报错（写了个理由却没人会触发它）。"""
    errors = checker.check_table(_table(_route(gate_flag="")))
    assert any("gate_flag 与 gate_message" in error for error in errors), errors


def test_illegal_gate_flag_is_flagged() -> None:
    """旗标名不合法 → 报错。"""
    errors = checker.check_table(_table(_route(gate_flag="West Gully Open")))
    assert any("gate_flag" in error for error in errors), errors


def test_non_positive_width_is_flagged() -> None:
    """走廊宽 ≤ 0 → 报错（走廊宽为 0 时玩家永远算不出自己在路上）。"""
    errors = checker.check_table(_table(_route(width=0.0)))
    assert any("width" in error for error in errors), errors


def test_negative_carve_depth_is_flagged() -> None:
    """挖深为负 → 报错（负的会把地面抬起来）。"""
    errors = checker.check_table(_table(_route(carve_depth=-1.0)))
    assert any("carve_depth" in error for error in errors), errors


def test_carve_without_width_is_flagged() -> None:
    """要挖却没写挖多宽 → 报错。"""
    errors = checker.check_table(_table(_route(carve_depth=2.6, carve_width=0.0)))
    assert any("carve_width" in error for error in errors), errors


def test_carve_width_zero_is_allowed_without_carving() -> None:
    """不挖的路宽度写 0 是声明，不是错。"""
    errors = checker.check_table(_table(_ridge_pass()))
    assert errors == [], errors


def test_points_need_at_least_two() -> None:
    """中线只有一个点 → 报错（一条线要有头有尾）。"""
    errors = checker.check_table(_table(_route(points=[[-196.0, -352.0]])))
    assert any("points 至少要有两个点" in error for error in errors), errors


def test_point_must_be_a_pair() -> None:
    """点不是 [x, z] → 报错。"""
    errors = checker.check_table(_table(_route(points=[[-196.0], [-211.0, -400.0]])))
    assert any("两个数字" in error for error in errors), errors


def test_point_outside_world_is_flagged() -> None:
    """坐标出图 → 报错。"""
    errors = checker.check_table(_table(_route(points=[[-196.0, -352.0], [-900.0, -400.0]])))
    assert any("超出了世界范围" in error for error in errors), errors


# --- 外键 -------------------------------------------------------------------


def test_unknown_region_is_flagged() -> None:
    """region_id 指向不存在的区 → 报错。"""
    errors = checker.check_foreign_keys(_table(_route(region_id="nope")), _regions())
    assert any("区表里没有这个区" in error for error in errors), errors


def test_route_must_cross_the_region_boundary() -> None:
    """路线不穿过区的边界 → 报错（它连着谁？）。

    这条负例摆的是「整条路都在雾林里」——它通不到松木林去，
    于是对松木林来说这条路不存在。
    """
    inside_only = _route(points=[[-211.0, -430.0], [-225.0, -448.0]])
    errors = checker.check_foreign_keys(_table(inside_only), _regions())
    assert any("没有穿过区" in error for error in errors), errors


# --- 至少两条路线 -----------------------------------------------------------


def test_region_with_one_route_is_flagged() -> None:
    """某个区只剩一条路线 → 报错（open-world-design §2 的要求）。"""
    errors = checker.check_route_count(_table(_ridge_pass()), _regions())
    assert any("只有 1 条路线" in error for error in errors), errors


def test_two_routes_satisfy_the_requirement() -> None:
    """两条路线 → 松木林与雾林都算数（数的是穿过边界的路线）。"""
    errors = checker.check_route_count(_table(_ridge_pass(), _route()), _regions())
    assert errors == [], errors


# --- 门槛闭环 ---------------------------------------------------------------


def test_route_gate_flag_without_device_is_flagged(tmp_path: Path) -> None:
    """路线的门槛旗标没人能置上 → 报错（这条路永远走不通）。"""
    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir()
    (scene_dir / "empty.tscn").write_text("[gd_scene format=3]\n", encoding="utf-8")
    errors = checker.check_gates_closed(_table(_route()), scene_dir, None)
    assert any("没有任何装置会置上" in error for error in errors), errors


def test_device_flag_without_user_is_flagged(tmp_path: Path) -> None:
    """装置置了旗标却没人用 → 报错。"""
    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir()
    (scene_dir / "device.tscn").write_text(
        '[node name="D" type="Node3D"]\n'
        'sets_world_flag = &"orphan_flag"\n'
        'device_id = &"orphan_device"\n',
        encoding="utf-8",
    )
    errors = checker.check_gates_closed(_table(_route()), scene_dir, None)
    assert any("没有区或路线把它当门槛用" in error for error in errors), errors


def test_device_flag_used_by_region_is_accepted(tmp_path: Path) -> None:
    """区的旗标由装置置上 → 不报（那是区表那道闸门的事）。"""
    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir()
    (scene_dir / "device.tscn").write_text(
        '[node name="D" type="Node3D"]\n'
        'sets_world_flag = &"fog_forest_open"\n'
        'device_id = &"ridge_signal_device"\n',
        encoding="utf-8",
    )
    region_table = {
        "regions": [{"id": "fog_forest", "gate_flag": "fog_forest_open"}],
    }
    # 路线自己没有门槛，区的旗标由装置置上 → 这道闸门不该管它。
    errors = checker.check_gates_closed(_table(_ridge_pass()), scene_dir, region_table)
    assert errors == [], errors


# --- 世界事实旗标：有代码读它也是正当用途 ----------------------------------


def _device_scene(tmp_path: Path, flag: str, device_id: str) -> Path:
    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir(exist_ok=True)
    (scene_dir / "device.tscn").write_text(
        '[node name="D" type="Node3D"]\n'
        f'sets_world_flag = &"{flag}"\n'
        f'device_id = &"{device_id}"\n',
        encoding="utf-8",
    )
    return scene_dir


def _script_dir(tmp_path: Path, flag: str) -> Path:
    """一个只读某个旗标的脚本目录。"""
    scripts = tmp_path / "scripts"
    scripts.mkdir(exist_ok=True)
    (scripts / "reader.gd").write_text(
        'const LAMP_FLAG := &"%s"\n'
        "\n"
        "func is_filled() -> bool:\n"
        "\treturn GameState.get_flag(LAMP_FLAG, false)\n" % flag,
        encoding="utf-8",
    )
    return scripts


def test_device_flag_read_by_code_is_accepted(tmp_path: Path) -> None:
    """装置置的旗标有代码读它 → 不报。

    **世界事实旗标也是正当用途**：守林人的灯油倒进灯桩之后，
    雾林那串灯从此常亮——那个旗标不挡任何路，但有代码读它。

    **常量也要顺着解一遍**：代码里写的是 ``get_flag(LAMP_FLAG, false)``，
    字面量在同文件的 ``const`` 里。只认字面量的话，
    这处读取会被漏掉，旗标会被误判成没人用。
    """
    scene_dir = _device_scene(tmp_path, "fog_lamps_lit", "fog_lantern_stake")
    scripts = _script_dir(tmp_path, "fog_lamps_lit")

    errors = checker.check_gates_closed(
        _table(_route()), scene_dir, None, script_dirs=(scripts,)
    )
    assert not any("fog_lamps_lit" in error for error in errors), errors


def test_device_flag_read_by_other_flag_is_still_flagged(tmp_path: Path) -> None:
    """脚本读的是**别的**旗标 → 这个旗标仍然没人用 → 必须报错。

    **不能因为「脚本目录里有代码读了某个旗标」就放过所有旗标**：
    那等于把这条检查废掉。
    """
    scene_dir = _device_scene(tmp_path, "orphan_flag", "orphan_device")
    scripts = _script_dir(tmp_path, "some_other_flag")

    errors = checker.check_gates_closed(
        _table(_route()), scene_dir, None, script_dirs=(scripts,)
    )
    assert any("orphan_flag" in error for error in errors), errors


# --- 生成的资源 -------------------------------------------------------------


def _write_tres(tmp_path: Path, route_id: str, **overrides) -> Path:
    """造一份路线 .tres（只写生成器会写的那些字段）。"""
    fields = {
        "id": route_id,
        "display_name": "西坡的碎石沟",
        "region_id": "fog_forest",
        "gate_flag": "west_gully_open",
        "gate_message": "沟口的倒木太粗，徒手拖不动。",
        "width": 9.0,
        "clear_radius": 4.2,
        "carve_depth": 2.6,
        "carve_width": 6.0,
        "points": "PackedVector2Array(-196, -352, -211, -400, -225, -448)",
    }
    fields.update(overrides)
    lines = [
        "[gd_resource type=\"Resource\" script_class=\"RouteDefinition\" format=3]",
        "",
        "[resource]",
    ]
    for key, value in fields.items():
        if key == "id":
            lines.append(f'id = &"{value}"')
        elif key in ("display_name", "gate_message"):
            lines.append(f'{key} = "{value}"')
        elif key in ("region_id", "gate_flag"):
            lines.append(f'{key} = &"{value}"')
        elif key == "points":
            lines.append(f"points = {value}")
        else:
            lines.append(f"{key} = {value}")
    path = tmp_path / f"{route_id}.tres"
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


def test_missing_generated_resource_is_flagged(tmp_path: Path) -> None:
    """表里有、资源没有 → 报错（改了表却忘了重跑生成器）。"""
    errors = checker.check_generated(_table(_route()), tmp_path)
    assert any("缺少资源" in error for error in errors), errors


def test_stale_generated_resource_is_flagged(tmp_path: Path) -> None:
    """表外残留的 .tres → 报错（运行时照样会加载它）。"""
    _write_tres(tmp_path, "west_gully")
    _write_tres(tmp_path, "old_route")
    errors = checker.check_generated(_table(_route()), tmp_path)
    assert any("多余的路线资源" in error for error in errors), errors


def test_stale_table_mismatch_is_flagged(tmp_path: Path) -> None:
    """资源与表不一致 → 报错。"""
    _write_tres(tmp_path, "west_gully", width=12.0)
    errors = checker.check_generated(_table(_route()), tmp_path)
    assert any("与表的" in error for error in errors), errors


def test_stale_table_points_mismatch_is_flagged(tmp_path: Path) -> None:
    """中线与表不一致 → 报错（摆件与地形都会跟着资源走）。"""
    _write_tres(
        tmp_path,
        "west_gully",
        points="PackedVector2Array(-196, -352, -211, -390, -225, -448)",
    )
    errors = checker.check_generated(_table(_route()), tmp_path)
    assert any("中线" in error for error in errors), errors


def test_matching_generated_resource_passes(tmp_path: Path) -> None:
    """资源与表一致 → 不报。"""
    _write_tres(tmp_path, "west_gully")
    errors = checker.check_generated(_table(_route()), tmp_path)
    assert errors == [], errors


# --- 入口 -------------------------------------------------------------------


def test_main_returns_nonzero_on_problems(tmp_path: Path, monkeypatch) -> None:
    """有问题时退出码非 0（「跑过了」和「检查通过」不能长得一样）。"""
    path = _write_table(tmp_path, _table(_route(width=0.0)))
    monkeypatch.setattr(checker, "TABLE_PATH", path)
    monkeypatch.setattr(checker, "ROUTE_DIR", tmp_path)
    monkeypatch.setattr(checker, "SCENE_DIR", tmp_path)
    assert checker.main([]) == 1


def test_main_returns_zero_when_clean(tmp_path: Path, monkeypatch) -> None:
    """全过时退出码 0。"""
    path = _write_table(tmp_path, _table(_ridge_pass(), _route()))
    monkeypatch.setattr(checker, "TABLE_PATH", path)
    monkeypatch.setattr(checker, "ROUTE_DIR", tmp_path)
    monkeypatch.setattr(checker, "SCENE_DIR", tmp_path)
    # 生成资源与门槛旗标都对得上，才可能全过。
    _write_tres(tmp_path, "west_gully")
    (tmp_path / "ridge_pass.tres").write_text(
        "[gd_resource type=\"Resource\" format=3]\n\n[resource]\n"
        'id = &"ridge_pass"\ndisplay_name = "岭隘口"\nregion_id = &"fog_forest"\n'
        "width = 14.0\nclear_radius = 5.0\ncarve_width = 0.0\n"
        "points = PackedVector2Array(-30, -356, -30, -400, -33, -420)\n",
        encoding="utf-8",
    )
    # 绞盘：把路线的门槛旗标置上。
    (tmp_path / "device.tscn").write_text(
        '[node name="D" type="Node3D"]\n'
        'sets_world_flag = &"west_gully_open"\n'
        'device_id = &"west_gully_winch"\n',
        encoding="utf-8",
    )
    errors = checker.run_all()
    assert errors == [], errors
