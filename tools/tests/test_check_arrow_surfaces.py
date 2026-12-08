"""``tools/check_arrow_surfaces.py`` 的行为测试。

这个闸门抓的是一类**静默失效**：箭的命中面材质靠碰撞体上的 ``arrow_surface``
元数据声明，**没标的按泥土算**。于是新加一张木工作台却忘了标材质时，
箭就会斜插进去——没有测试会变红，玩家只会觉得「这游戏做得真糙」。

**负例是这里的主角**：只测「仓库是干净的」的话，
一个因为写错正则而永远返回空的检查器也能通过。
下面每一条都在验证「该失败的时候确实失败」。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_arrow_surfaces as checker  # noqa: E402

LAYERS = {1, 8, 16}


def _write(path: Path, body: str) -> Path:
    path.write_text(body, encoding="utf-8")
    return path


# --- 仓库自身 ---------------------------------------------------------------


def test_repository_has_no_missing_surface_declarations() -> None:
    """仓库里所有箭打得到的碰撞体都必须声明材质。"""
    problems = checker.check_repository()
    assert problems == [], problems


def test_arrow_layers_come_from_the_project() -> None:
    """箭打得到哪些层，是从箭自己的射线掩码读的，不是写死的。

    箭改了掩码，这个检查必须跟着变——否则它守的是一个过期的性质。
    """
    layers = checker.parse_arrow_layers()
    assert layers == {1, 8, 16}, layers


def test_arrow_layers_resolve_through_a_constant(tmp_path: Path) -> None:
    """掩码收成常量后，闸门照样读得出。

    **这是踩过的坑**：箭把掩码从字面量 ``1 | 8 | 16`` 改成
    ``const COLLISION_MASK := 1 | 8 | 16`` 之后，
    按字面量正则匹配的闸门读到的是**空集**——
    于是它什么都不查，还报「全部通过」。
    比没有闸门更坏：它让人以为这里一直有人看着。
    """
    path = _write(
        tmp_path / "arrow.gd",
        """extends Node3D

const COLLISION_MASK := 1 | 8 | 16

func _shoot() -> void:
	var query := PhysicsRayQueryParameters3D.create(a, b)
	query.collision_mask = COLLISION_MASK
""",
    )
    assert checker.parse_arrow_layers(path) == {1, 8, 16}


def test_arrow_layers_still_read_from_a_literal(tmp_path: Path) -> None:
    """掩码写成字面量时也要认（别为了认常量把字面量弄丢了）。"""
    path = _write(
        tmp_path / "arrow.gd",
        """extends Node3D

func _shoot() -> void:
	var query := PhysicsRayQueryParameters3D.create(a, b)
	query.collision_mask = 1 | 8 | 16
""",
    )
    assert checker.parse_arrow_layers(path) == {1, 8, 16}


def test_arrow_layers_fail_loudly_when_mask_cannot_be_read(tmp_path: Path) -> None:
    """掩码读不出来 → 抛错，**不能**返回空集。

    空集会让这道闸门变成「什么都不查还报全部通过」。
    """
    path = _write(
        tmp_path / "arrow.gd",
        """extends Node3D

func _shoot() -> void:
	var query := PhysicsRayQueryParameters3D.create(a, b)
	query.collision_mask = _build_mask()
""",
    )
    with pytest.raises(ValueError):
        checker.parse_arrow_layers(path)


def test_arrow_layers_ignore_unrelated_collision_mask(tmp_path: Path) -> None:
    """箭自己身上的 ``body.collision_mask`` 不算箭的探测掩码。

    「箭不跟谁碰撞」和「箭能打中谁」是两回事，混进来会查错层。
    """
    path = _write(
        tmp_path / "arrow.gd",
        """extends Node3D

func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0

func _shoot() -> void:
	var query := PhysicsRayQueryParameters3D.create(a, b)
	query.collision_mask = 1 | 8 | 16
""",
    )
    assert checker.parse_arrow_layers(path) == {1, 8, 16}


def test_main_reports_failure_when_arrow_mask_cannot_be_read(
    tmp_path: Path, monkeypatch
) -> None:
    """闸门自己失效时退出码必须是 1 —— 不能报「全部通过」。"""
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    scenes = tmp_path / "scenes"
    scenes.mkdir()
    arrow = _write(
        tmp_path / "arrow.gd",
        """extends Node3D

func _shoot() -> void:
	var query := PhysicsRayQueryParameters3D.create(a, b)
	query.collision_mask = _build_mask()
""",
    )
    monkeypatch.setattr(checker, "SCRIPTS_DIR", scripts)
    monkeypatch.setattr(checker, "SCENES_DIR", scenes)
    monkeypatch.setattr(checker, "ARROW_SCRIPT", arrow)
    assert checker.main(["check_arrow_surfaces.py"]) == 1


# --- .gd 里的碰撞体 ---------------------------------------------------------


def test_missing_meta_is_flagged(tmp_path: Path) -> None:
    """第 1 层的碰撞体不声明材质 → 必须报出来。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
""",
    )
    problems = checker.scan_script(path, LAYERS, {})
    assert len(problems) == 1
    assert "arrow_surface" in problems[0]["why"]


def test_declared_meta_passes(tmp_path: Path) -> None:
    """声明了材质 → 没事。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.set_meta("arrow_surface", &"wood")
""",
    )
    assert checker.scan_script(path, LAYERS, {}) == []


def test_member_variable_body_is_checked(tmp_path: Path) -> None:
    """成员变量写法（``_body = StaticBody3D.new()``）也要查。

    world_chunk.gd 的地形碰撞体就是这种写法。
    只认 ``var `` 开头的话，那处会被漏掉——**假阴性比误报更坏**：
    漏掉的东西会让这个闸门看上去一直在干活，其实从没看过它。
    """
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D

var _body: StaticBody3D = null


func _build() -> void:
	_body = StaticBody3D.new()
	_body.collision_layer = 1
""",
    )
    problems = checker.scan_script(path, LAYERS, {})
    assert len(problems) == 1


def test_non_hittable_layer_is_not_flagged(tmp_path: Path) -> None:
    """第 4 层（interactable）箭打不到 → 不归它管。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 4
""",
    )
    assert checker.scan_script(path, LAYERS, {}) == []


def test_enemy_layer_is_not_flagged(tmp_path: Path) -> None:
    """第 8 层是敌人：按类型判定材质，不需要元数据。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 8
""",
    )
    assert checker.scan_script(path, LAYERS, {}) == []


def test_area_is_not_flagged(tmp_path: Path) -> None:
    """Area3D 不算：箭的射线不查 Area（collide_with_areas = false）。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var area := Area3D.new()
	area.collision_layer = 1
""",
    )
    assert checker.scan_script(path, LAYERS, {}) == []


def test_constant_layer_is_resolved(tmp_path: Path) -> None:
    """``collision_layer = SOME_CONST`` 要能解析出层号。

    树（相机遮挡层）就是这么写的：常量在另一个文件里。
    解析不出来就当问题报出来，而不是默默跳过——
    默默跳过的话，这条检查对树就等于没跑。
    """
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = CAMERA_BLOCKER_LAYER
""",
    )
    constants = {"CAMERA_BLOCKER_LAYER": 16}
    # 解析出来了 → 第 16 层箭打得到 → 没声明材质就得报出来
    problems = checker.scan_script(path, LAYERS, constants)
    assert len(problems) == 1
    assert "arrow_surface" in problems[0]["why"]
    # 常量解析不出来 → 也要报出来，不能默默跳过
    problems = checker.scan_script(path, LAYERS, {})
    assert len(problems) == 1
    assert "解析不出" in problems[0]["why"]


def test_meta_on_another_variable_does_not_count(tmp_path: Path) -> None:
    """别的变量声明了材质不算数——要的是**这个**碰撞体的。"""
    path = _write(
        tmp_path / "a.gd",
        """extends Node3D


func _build() -> void:
	var other := StaticBody3D.new()
	other.set_meta("arrow_surface", &"wood")
	var body := StaticBody3D.new()
	body.collision_layer = 1
""",
    )
    problems = checker.scan_script(path, LAYERS, {})
    assert len(problems) == 1


# --- .tscn 里的碰撞体 -------------------------------------------------------


def test_scene_node_missing_metadata_is_flagged(tmp_path: Path) -> None:
    """场景里第 1 层的静态体不声明材质 → 必须报出来。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Body" type="StaticBody3D" parent="."]
collision_layer = 1
collision_mask = 0
""",
    )
    problems = checker.scan_scene(path, LAYERS)
    assert len(problems) == 1
    assert "arrow_surface" in problems[0]["why"]


def test_scene_node_with_metadata_passes(tmp_path: Path) -> None:
    """声明了 metadata/arrow_surface → 没事。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Body" type="StaticBody3D" parent="."]
metadata/arrow_surface = &"metal"
collision_layer = 1
collision_mask = 0
""",
    )
    assert checker.scan_scene(path, LAYERS) == []


def test_scene_node_on_interactable_layer_is_not_flagged(tmp_path: Path) -> None:
    """第 4 层（interactable）箭打不到 → 不归它管。"""
    path = _write(
        tmp_path / "a.tscn",
        """[gd_scene format=3]

[node name="Root" type="Node3D"]

[node name="Body" type="StaticBody3D" parent="."]
collision_layer = 4
collision_mask = 0
""",
    )
    assert checker.scan_scene(path, LAYERS) == []


# --- 退出码 -----------------------------------------------------------------


def test_main_exit_code_is_one_when_problems_found(tmp_path: Path, monkeypatch) -> None:
    """有问题时退出码必须是 1。"""
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    _write(
        scripts / "a.gd",
        """extends Node3D


func _build() -> void:
	var body := StaticBody3D.new()
	body.collision_layer = 1
""",
    )
    scenes = tmp_path / "scenes"
    scenes.mkdir()
    monkeypatch.setattr(checker, "SCRIPTS_DIR", scripts)
    monkeypatch.setattr(checker, "SCENES_DIR", scenes)
    assert checker.main(["check_arrow_surfaces.py"]) == 1


def test_main_exit_code_is_zero_when_clean(tmp_path: Path, monkeypatch) -> None:
    """没问题时退出码是 0。"""
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    scenes = tmp_path / "scenes"
    scenes.mkdir()
    monkeypatch.setattr(checker, "SCRIPTS_DIR", scripts)
    monkeypatch.setattr(checker, "SCENES_DIR", scenes)
    assert checker.main(["check_arrow_surfaces.py"]) == 0
