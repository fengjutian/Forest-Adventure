"""``tools/scan_scene_parents.py`` 的行为测试。

这个扫描器抓的是一类**静默失效**：Godot 的 .tscn 里 ``parent="X"``
只解析「场景根的直接子节点 X」，X 是孙节点时解析失败，
子节点（比如碰撞体）就变成孤儿，触发器从此再也不触发——
而且不会有任何测试变红。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import scan_scene_parents as scanner  # noqa: E402


def _write(path: Path, body: str) -> Path:
    path.write_text(body, encoding="utf-8")
    return path


def test_repository_has_no_bad_parent_paths() -> None:
    """仓库里不许再有这种写法（2026-11 修掉了 creek_upper 那一处）。"""
    problems = []
    for path in sorted(scanner.DEFAULT_SCAN_DIR.rglob("*.tscn")):
        problems.extend(scanner.scan(path))
    assert problems == [], problems


def test_grandchild_short_path_is_flagged(tmp_path: Path) -> None:
    """父路径指向孙节点 → 必须报出来。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Middle" type="Node3D" parent="."]

[node name="Leaf" type="Area3D" parent="Middle"]

[node name="CollisionShape3D" type="CollisionShape3D" parent="Leaf"]
""",
    )
    problems = scanner.scan(path)
    assert len(problems) == 1
    assert problems[0]["node"] == "CollisionShape3D"
    assert problems[0]["parent"] == "Leaf"


def test_full_path_is_not_flagged(tmp_path: Path) -> None:
    """写了完整路径就没事。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Middle" type="Node3D" parent="."]

[node name="Leaf" type="Area3D" parent="Middle"]

[node name="CollisionShape3D" type="CollisionShape3D" parent="Middle/Leaf"]
""",
    )
    assert scanner.scan(path) == []


def test_dot_parent_is_not_flagged(tmp_path: Path) -> None:
    """parent="." 是场景根，正确写法。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Child" type="Node3D" parent="."]
""",
    )
    assert scanner.scan(path) == []


def test_direct_child_parent_is_not_flagged(tmp_path: Path) -> None:
    """父路径是根的直接子节点 → 没事。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Middle" type="Node3D" parent="."]

[node name="Leaf" type="Node3D" parent="Middle"]
""",
    )
    assert scanner.scan(path) == []


def test_parent_attribute_is_found_regardless_of_order(tmp_path: Path) -> None:
    """``parent=`` 排在 ``type=`` 后面也必须被抓到。

    这一条是被扫描器自己的 bug 逼出来的：早先用「可选组」匹配整个节点头，
    正则会优先走「不匹配可选组」的分支，把后面真正存在的 parent 漏掉——
    结果真正的目标反而没报出来。
    """
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Middle" type="Node3D" parent="."]

[node name="Leaf" type="Area3D" parent="Middle"]

[node name="CollisionShape3D" type="CollisionShape3D" parent="Leaf"]
""",
    )
    assert len(scanner.scan(path)) == 1


def test_main_exit_code_is_one_when_problems_found(tmp_path: Path, capsys) -> None:
    _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Middle" type="Node3D" parent="."]

[node name="Leaf" type="Area3D" parent="Middle"]

[node name="CollisionShape3D" type="CollisionShape3D" parent="Leaf"]
""",
    )
    assert scanner.main(["scan_scene_parents.py", str(tmp_path)]) == 1


def test_main_exit_code_is_zero_when_clean(tmp_path: Path) -> None:
    _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Child" type="Node3D" parent="."]
""",
    )
    assert scanner.main(["scan_scene_parents.py", str(tmp_path)]) == 0
