"""``tools/check_quality_presets.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
最要紧的一条是「低档不比高档便宜」——那种错误**没有任何运行时测试会变红**
（切到低档确实会生效，只是并不省资源），所以只能靠静态校验盯着。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_quality_presets as checker  # noqa: E402

BASE: dict[str, object] = {
    "preset_id": "low",
    "sort_order": 0.0,
    "display_name": "低",
    "resolution_scale": 0.7,
    "msaa": 0.0,
    "shadows_enabled": False,
    "shadow_distance": 30.0,
    "terrain_resolution": 24.0,
    "terrain_radius_chunks": 4.0,
    "collision_radius_chunks": 2.0,
    "vegetation_radius_chunks": 1.0,
    "sparse_vegetation_radius_chunks": 2.0,
    "build_budget_ms": 2.0,
    # 开关型旋钮也要在夹具里写全：**夹具缺一条，正例就会变成
    # 「缺旋钮」的假失败**，真正的失败反而被淹没（闸门自己失灵了）。
    "glow_enabled": False,
    "volumetric_fog_enabled": False,
    "impact_particle_scale": 1.0,
}


def _write_preset(directory: Path, name: str, values: dict) -> Path:
    path = directory / f"{name}.tres"
    lines = [
        '[gd_resource type="Resource" script_class="QualityPreset" format=3]',
        "",
        '[ext_resource type="Script" path="res://scripts/settings/quality_preset.gd" id="1_preset"]',
        "",
        "[resource]",
        'script = ExtResource("1_preset")',
    ]
    for key, value in values.items():
        if isinstance(value, bool):
            rendered = "true" if value else "false"
        elif isinstance(value, str):
            rendered = f'"{value}"'
        elif isinstance(value, float) and value.is_integer():
            rendered = str(int(value))
        else:
            rendered = str(value)
        lines.append(f"{key} = {rendered}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


def _write_tiers(directory: Path, overrides: dict[str, dict] | None = None) -> None:
    """写一套自洽的三档。`overrides` 按档位 id 覆盖字段。"""
    overrides = overrides or {}
    tiers = {
        "low": {
            **BASE,
            "impact_particle_scale": 0.35,
        },
        "medium": {
            **BASE,
            "preset_id": "medium",
            "sort_order": 1.0,
            "display_name": "中",
            "resolution_scale": 0.85,
            "msaa": 4.0,
            "shadows_enabled": True,
            "shadow_distance": 45.0,
            "terrain_resolution": 32.0,
            "terrain_radius_chunks": 6.0,
            "vegetation_radius_chunks": 2.0,
            "sparse_vegetation_radius_chunks": 4.0,
            "build_budget_ms": 2.5,
            "glow_enabled": True,
            "volumetric_fog_enabled": False,
            "impact_particle_scale": 0.7,
        },
        "high": {
            **BASE,
            "preset_id": "high",
            "sort_order": 2.0,
            "display_name": "高",
            "resolution_scale": 1.0,
            "msaa": 8.0,
            "shadows_enabled": True,
            "shadow_distance": 60.0,
            "terrain_resolution": 40.0,
            "terrain_radius_chunks": 7.0,
            "vegetation_radius_chunks": 2.0,
            "sparse_vegetation_radius_chunks": 5.0,
            "build_budget_ms": 3.0,
            "glow_enabled": True,
            "volumetric_fog_enabled": True,
            "impact_particle_scale": 1.0,
        },
    }
    for tier, values in tiers.items():
        values.update(overrides.get(tier, {}))
        _write_preset(directory, tier, values)


@pytest.fixture()
def preset_dir(tmp_path: Path) -> Path:
    directory = tmp_path / "quality"
    directory.mkdir()
    _write_tiers(directory)
    return directory


# ---------------------------------------------------------------- 正例


def test_repository_presets_pass() -> None:
    """仓库里的预设必须通过。"""
    assert checker.check(checker.load_presets()) == []


def test_valid_fixture_passes(preset_dir: Path) -> None:
    """自洽的夹具不该被报出问题（否则负例说明不了任何事）。"""
    assert checker.check(checker.load_presets(preset_dir)) == []


# ---------------------------------------------------------------- 负例


def test_missing_tier_is_reported(preset_dir: Path) -> None:
    """少一档 → 必须报出来。"""
    (preset_dir / "medium.tres").unlink()
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("medium" in problem for problem in problems), problems


def test_out_of_range_scale_is_reported(preset_dir: Path) -> None:
    """渲染缩放越界 → 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"resolution_scale": 1.5}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("resolution_scale" in problem for problem in problems), problems


def test_invalid_msaa_is_reported(preset_dir: Path) -> None:
    """MSAA 写成了 3（引擎枚举里没有「3 倍」）→ 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"msaa": 3.0}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("msaa" in problem for problem in problems), problems


def test_low_not_cheaper_than_high_is_reported(preset_dir: Path) -> None:
    """低档不比高档便宜 → 必须报出来。

    这条最要紧：切到低档**确实会生效**，只是并不省资源，
    运行时测试一条都不会红。
    """
    _write_tiers(preset_dir, {"low": {"resolution_scale": 1.0}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("低档不比高档便宜" in problem for problem in problems), problems


def test_msaa_not_monotonic_is_reported(preset_dir: Path) -> None:
    """MSAA 反了 → 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"msaa": 8.0}, "high": {"msaa": 0.0}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("msaa" in problem for problem in problems), problems


def test_shadow_flag_reversed_is_reported(preset_dir: Path) -> None:
    """低档开着阴影、高档关掉 → 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"shadows_enabled": True}, "high": {"shadows_enabled": False}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("shadows_enabled" in problem for problem in problems), problems


def test_glow_flag_reversed_is_reported(preset_dir: Path) -> None:
    """低档开着辉光、高档关掉 → 必须报出来。

    辉光是 2027-01-01 才定的美术决策，定了之后它就是**真旋钮**：
    低档必须能关掉它，否则「低档省资源」在这条上只是半句真话。
    """
    _write_tiers(preset_dir, {"low": {"glow_enabled": True}, "high": {"glow_enabled": False}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("glow_enabled" in problem for problem in problems), problems


def test_volumetric_fog_flag_reversed_is_reported(preset_dir: Path) -> None:
    """低档开着体积雾、高档关掉 → 必须报出来。

    体积雾是最贵的那一档效果（多一遍 froxel 与一遍合成），
    它反了的话低档反而比高档贵。
    """
    _write_tiers(
        preset_dir,
        {"low": {"volumetric_fog_enabled": True}, "high": {"volumetric_fog_enabled": False}},
    )
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("volumetric_fog_enabled" in problem for problem in problems), problems


def test_duplicate_sort_order_is_reported(preset_dir: Path) -> None:
    """sort_order 重复 → 必须报出来（显示顺序会乱）。"""
    _write_tiers(preset_dir, {"medium": {"sort_order": 0.0}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("sort_order" in problem for problem in problems), problems


def test_missing_knob_is_reported(preset_dir: Path) -> None:
    """缺旋钮 → 必须报出来。"""
    values = checker.load_presets(preset_dir)
    values["low"].pop("terrain_radius_chunks")
    problems = checker.check(values)
    assert any("terrain_radius_chunks" in problem for problem in problems), problems


def test_missing_display_name_is_reported(preset_dir: Path) -> None:
    """缺 display_name → 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"display_name": ""}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("display_name" in problem for problem in problems), problems


def test_radius_out_of_range_is_reported(preset_dir: Path) -> None:
    """区块半径超过 8（引擎的 @export_range 会截断）→ 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"vegetation_radius_chunks": 20.0}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("vegetation_radius_chunks" in problem for problem in problems), problems


def test_particle_scale_not_monotonic_is_reported(preset_dir: Path) -> None:
    """低档的命中粒子比例比高档高 → 必须报出来。

    这条旋钮是低档省资源的**新**来源：不接它的话，
    低档的命中效果和高档一样重，「低档省资源」就只是半句真话。
    """
    _write_tiers(
        preset_dir,
        {"low": {"impact_particle_scale": 1.0}, "high": {"impact_particle_scale": 0.35}},
    )
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("impact_particle_scale" in problem for problem in problems), problems


def test_particle_scale_out_of_range_is_reported(preset_dir: Path) -> None:
    """粒子比例写出 [0, 1] 之外 → 必须报出来。"""
    _write_tiers(preset_dir, {"low": {"impact_particle_scale": 1.5}})
    problems = checker.check(checker.load_presets(preset_dir))
    assert any("impact_particle_scale" in problem for problem in problems), problems
