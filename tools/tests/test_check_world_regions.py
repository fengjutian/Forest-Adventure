"""``tools/check_world_regions.py`` 的行为测试。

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

import check_world_regions as checker  # noqa: E402


# RegionDefinition 的导出默认值。必须与默认区（松木林）那一套一致。
_DEFAULTS = {
    "id": '&""',
    "display_name": '""',
    "z_min": "0.0",
    "z_max": "0.0",
    "visibility_cap": "0.0",
    "vegetation_density": "0.72",
    "birch_ratio": "0.22",
    "snag_ratio": "0.07",
    "deadwood_ratio": "0.012",
    "ground_tint": "Color(0.19, 0.29, 0.15)",
    "ground_tint_amount": "0.0",
    "threat_multiplier": "1.0",
    "gate_flag": '&""',
    "gate_message": '""',
    "audio_zone": '&""',
}


def _pine_valley(**overrides) -> dict:
    region = {
        "id": "pine_valley",
        "display_name": "松木林",
        "z_min": -400.0,
        "z_max": 512.0,
        "visibility_cap": 0.0,
        "vegetation_density": 0.72,
        "birch_ratio": 0.22,
        "snag_ratio": 0.07,
        "deadwood_ratio": 0.012,
        "ground_tint": [0.19, 0.29, 0.15],
        "ground_tint_amount": 0.0,
        "threat_multiplier": 1.0,
        "gate_flag": "",
        "gate_message": "",
        "audio_zone": "",
    }
    region.update(overrides)
    return region


def _fog_forest(**overrides) -> dict:
    region = {
        "id": "fog_forest",
        "display_name": "雾林",
        "z_min": -512.0,
        "z_max": -400.0,
        "visibility_cap": 70.0,
        "vegetation_density": 0.88,
        "birch_ratio": 0.42,
        "snag_ratio": 0.16,
        "deadwood_ratio": 0.05,
        "ground_tint": [0.17, 0.22, 0.2],
        "ground_tint_amount": 0.35,
        "threat_multiplier": 1.8,
        "gate_flag": "fog_forest_open",
        "gate_message": "岭上的装置还没响，北面的雾进不去。",
        "audio_zone": "fog_forest",
    }
    region.update(overrides)
    return region


def _zone_table(zones: list | None = None) -> dict:
    """音频分区表。

    默认只有全局分区与雾林分区：雾林那个被雾林区的 ``audio_zone`` 认领，
    全局分区是表里写明「任何时候都在」的那一个——两者都不算孤儿分区。
    """
    if zones is None:
        zones = [
            {"zone_id": "global", "global_gain_db": 0.0, "layers": []},
            {
                "zone_id": "fog_forest",
                "global_gain_db": -6.0,
                "layers": [{"id": "fog_drone", "artistic_db": -19.0}],
            },
        ]
    return {"global_zone_id": "global", "zones": zones}


def _tres(region: dict, omit: set[str] | None = None) -> str:
    """写出一份与生成器同构的 .tres 文本。

    Godot 不写「等于脚本默认值」的字段（松木林那份就只剩四行），
    这里照着那个形状写：``omit`` 里的字段整行不写。
    """
    omit = omit or set()
    lines = [
        '[gd_resource type="Resource" script_class="RegionDefinition" format=3]',
        "",
        '[ext_resource type="Script" path="res://scripts/world/region_definition.gd" id="1_region"]',
        "",
        "[resource]",
        'script = ExtResource("1_region")',
    ]
    for key, value in region.items():
        if key in omit:
            continue
        if key == "ground_tint":
            components = list(value) + ["0.0"] * (3 - len(value))
            lines.append(
                "ground_tint = Color(%s, %s, %s, 1)" % tuple(components[:3])
            )
        elif key in ("id", "gate_flag", "audio_zone"):
            lines.append(f'{key} = &"{value}"')
        elif key == "display_name" or key == "gate_message":
            lines.append(f'{key} = "{value}"')
        else:
            lines.append(f"{key} = {value}")
    return "\n".join(lines) + "\n"


def _layout(
    tmp_path: Path,
    regions: list | None = None,
    tres_omit: dict | None = None,
    extra_tres: str | None = None,
    schema: str = "world-regions/1",
    defaults: dict | None = None,
    terrain_density: float = 0.72,
    preset_vegetation: dict | None = None,
    device_flags: dict | None = None,
    zones: list | None = None,
    location_ids: list[str] | None = None,
) -> dict:
    """搭一套「本该全过」的仓库布局，返回各部分的路径。"""
    regions = regions if regions is not None else [_pine_valley(), _fog_forest()]

    region_dir = tmp_path / "regions"
    region_dir.mkdir(parents=True, exist_ok=True)
    table = {"schema": schema, "regions": regions}
    (region_dir / "regions.json").write_text(
        json.dumps(table, ensure_ascii=False, indent=2), encoding="utf-8"
    )

    tres_omit = tres_omit or {}
    for region in regions:
        region_id = region["id"]
        # 默认区那份要跟 Godot 一样省掉「等于脚本默认值」的字段。
        omit = tres_omit.get(region_id, set())
        (region_dir / f"{region_id}.tres").write_text(
            _tres(region, omit=omit), encoding="utf-8"
        )
    if extra_tres is not None:
        (region_dir / f"{extra_tres}.tres").write_text(
            _tres(_pine_valley(id=extra_tres)), encoding="utf-8"
        )

    script_dir = tmp_path / "scripts"
    script_dir.mkdir(parents=True, exist_ok=True)
    defaults = defaults if defaults is not None else _DEFAULTS
    definition_lines = ["extends Resource"]
    for key, value in defaults.items():
        if key in ("id", "gate_flag", "audio_zone"):
            type_name = "StringName"
        elif key in ("display_name", "gate_message"):
            type_name = "String"
        elif key == "ground_tint":
            type_name = "Color"
        else:
            type_name = "float"
        definition_lines.append(f"@export var {key}: {type_name} = {value}")
    definition_path = script_dir / "region_definition.gd"
    definition_path.write_text("\n".join(definition_lines) + "\n", encoding="utf-8")

    terrain_path = script_dir / "terrain_field.gd"
    terrain_path.write_text(
        "extends RefCounted\nconst DEFAULT_VEGETATION_DENSITY := %s\n" % terrain_density,
        encoding="utf-8",
    )

    preset_dir = tmp_path / "presets"
    preset_dir.mkdir(parents=True, exist_ok=True)
    vegetation = preset_vegetation
    if vegetation is None:
        vegetation = {
            "max_density": 0.72,
            "birch_ratio": 0.22,
            "snag_ratio": 0.07,
            "deadwood_ratio": 0.012,
        }
    preset_path = preset_dir / "pine_valley.json"
    preset_path.write_text(
        json.dumps({"world": {"vegetation": vegetation}}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )

    scene_dir = tmp_path / "scenes"
    scene_dir.mkdir(parents=True, exist_ok=True)
    device_flags = device_flags if device_flags is not None else {"fog_forest_open": "ridge_signal_device"}
    for flag, device_id in device_flags.items():
        (scene_dir / "ridge_signal.tscn").write_text(
            '[gd_scene format=3]\n'
            "[node name=\"SignalDevice\" type=\"Node3D\"]\n"
            f'device_id = &"{device_id}"\n'
            f'sets_world_flag = &"{flag}"\n',
            encoding="utf-8",
        )
    # 位置触发器：分区靠 location_id 被激活。
    location_ids = location_ids if location_ids is not None else []
    if location_ids:
        trigger_lines = ['[gd_scene format=3]', '[node name="Trigger" type="Area3D"]']
        trigger_lines.extend(f'location_id = &"{value}"' for value in location_ids)
        (scene_dir / "trigger.tscn").write_text(
            "\n".join(trigger_lines) + "\n", encoding="utf-8"
        )

    # 音频分区表：区表的 audio_zone 指到这里的分区。
    zone_dir = tmp_path / "zones"
    zone_dir.mkdir(parents=True, exist_ok=True)
    zone_table_path = zone_dir / "zones.json"
    zone_table_path.write_text(
        json.dumps(_zone_table(zones), ensure_ascii=False, indent=2), encoding="utf-8"
    )

    return {
        "table": region_dir / "regions.json",
        "region_dir": region_dir,
        "definition": definition_path,
        "terrain": terrain_path,
        "preset": preset_path,
        "scene_dir": scene_dir,
        "zone_table": zone_table_path,
    }


def _errors(layout: dict, **extra) -> list[str]:
    return checker.run_all(
        table_path=layout["table"],
        region_dir=layout["region_dir"],
        scene_dir=layout["scene_dir"],
        definition_path=layout["definition"],
        terrain_path=layout["terrain"],
        preset_path=layout["preset"],
        zone_table_path=layout["zone_table"],
        **extra,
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
    assert any("区表不存在" in error for error in errors)


def test_bad_schema_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, schema="world-regions/99")
    errors = _errors(layout)
    assert any("schema" in error for error in errors)


def test_empty_regions_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    layout["table"].write_text(
        json.dumps({"schema": "world-regions/1", "regions": []}), encoding="utf-8"
    )
    errors = _errors(layout)
    assert any("空" in error for error in errors)


def test_duplicate_region_id_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(id="pine_valley")])
    errors = _errors(layout)
    assert any("id 重复" in error for error in errors)


def test_illegal_region_id_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(id="Fog Forest")])
    errors = _errors(layout)
    assert any("id 不合法" in error for error in errors)


def test_missing_field_is_reported(tmp_path: Path) -> None:
    region = _fog_forest()
    del region["visibility_cap"]
    layout = _layout(tmp_path, regions=[_pine_valley(), region])
    errors = _errors(layout)
    assert any("少了字段 visibility_cap" in error for error in errors)


def test_inverted_interval_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, regions=[_pine_valley(), _fog_forest(z_min=-400.0, z_max=-512.0)]
    )
    errors = _errors(layout)
    assert any("z_min" in error and "必须小于" in error for error in errors)


def test_out_of_range_ratio_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(birch_ratio=1.5)])
    errors = _errors(layout)
    assert any("birch_ratio" in error and "不能大于" in error for error in errors)


def test_ratio_sum_over_one_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path,
        regions=[_pine_valley(), _fog_forest(birch_ratio=0.8, snag_ratio=0.5)],
    )
    errors = _errors(layout)
    assert any("树种比例加起来" in error for error in errors)


def test_bad_tint_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(ground_tint=[0.1, 0.2])])
    errors = _errors(layout)
    assert any("ground_tint" in error and "三个分量" in error for error in errors)


def test_gate_without_message_is_reported(tmp_path: Path) -> None:
    """有门槛旗标却没有提示：玩家撞上隐形墙却不知道为什么。"""
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(gate_message="")])
    errors = _errors(layout)
    assert any("gate_flag 与 gate_message" in error for error in errors)


def test_coverage_gap_is_reported(tmp_path: Path) -> None:
    """区表中间有一段没有区：玩家走进那段只能靠兜底定义。"""
    layout = _layout(
        tmp_path, regions=[_pine_valley(), _fog_forest(z_max=-450.0)]
    )
    errors = _errors(layout)
    assert any("区表有缝" in error for error in errors)


def test_coverage_overlap_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, regions=[_pine_valley(), _fog_forest(z_min=-420.0, z_max=-380.0)]
    )
    errors = _errors(layout)
    assert any("区表有重叠" in error for error in errors)


def test_coverage_missing_north_edge_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path, regions=[_pine_valley(), _fog_forest(z_min=-500.0, z_max=-400.0)]
    )
    errors = _errors(layout)
    assert any("没盖住世界北界" in error for error in errors)


def test_missing_generated_resource_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path)
    (layout["region_dir"] / "fog_forest.tres").unlink()
    errors = _errors(layout)
    assert any("缺少生成的资源" in error for error in errors)


def test_stale_generated_resource_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, extra_tres="old_region")
    errors = _errors(layout)
    assert any("多余的区资源" in error for error in errors)


def test_generated_mismatch_is_reported(tmp_path: Path) -> None:
    """资源里的值与表不一致：改表忘了重跑生成器。"""
    layout = _layout(tmp_path)
    path = layout["region_dir"] / "fog_forest.tres"
    path.write_text(
        path.read_text(encoding="utf-8").replace("visibility_cap = 70.0", "visibility_cap = 60.0"),
        encoding="utf-8",
    )
    errors = _errors(layout)
    assert any("visibility_cap" in error and "不一致" in error for error in errors)


def test_omitted_field_differing_from_default_is_reported(tmp_path: Path) -> None:
    """资源里少了一行，而表里的值与脚本默认值不同——加载出来会是旧值。

    这是 Godot 的 ``ResourceSaver`` 不写默认值造成的：
    改了表却没重跑生成器，那一行根本不存在。
    """
    layout = _layout(tmp_path, tres_omit={"fog_forest": {"visibility_cap"}})
    errors = _errors(layout)
    assert any("visibility_cap 在资源里不存在" in error for error in errors)


def test_omitted_field_equal_to_default_is_fine(tmp_path: Path) -> None:
    """少了一行，但它本来就等于脚本默认值——那不是错。"""
    layout = _layout(tmp_path, tres_omit={"fog_forest": {"visibility_cap"}})
    # 把表里的值也改成默认值（0.0），此时「缺这一行」就与表一致了。
    table = json.loads(layout["table"].read_text(encoding="utf-8"))
    table["regions"][1]["visibility_cap"] = 0.0
    layout["table"].write_text(
        json.dumps(table, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    errors = _errors(layout)
    assert not any("visibility_cap 在资源里不存在" in error for error in errors)


def test_script_default_drifts_from_default_region_is_reported(tmp_path: Path) -> None:
    """脚本默认值与默认区不一致：兜底区与松木林是两种林子。"""
    defaults = dict(_DEFAULTS)
    defaults["vegetation_density"] = "0.5"
    layout = _layout(tmp_path, defaults=defaults)
    errors = _errors(layout)
    assert any("RegionDefinition.vegetation_density" in error for error in errors)


def test_terrain_fallback_density_drifts_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, terrain_density=0.5)
    errors = _errors(layout)
    assert any("DEFAULT_VEGETATION_DENSITY" in error for error in errors)


def test_preset_drifts_from_default_region_is_reported(tmp_path: Path) -> None:
    layout = _layout(
        tmp_path,
        preset_vegetation={
            "max_density": 0.5,
            "birch_ratio": 0.22,
            "snag_ratio": 0.07,
            "deadwood_ratio": 0.012,
        },
    )
    errors = _errors(layout)
    assert any("管线 preset" in error for error in errors)


def test_gate_flag_without_device_is_reported(tmp_path: Path) -> None:
    """门槛旗标没有装置能置上：这个区永远进不去。"""
    layout = _layout(tmp_path, device_flags={})
    errors = _errors(layout)
    assert any("永远进不去" in error for error in errors)


def test_device_flag_without_region_is_reported(tmp_path: Path) -> None:
    """装置置了没人用的旗标：要么给区派上用场，要么删掉。"""
    layout = _layout(tmp_path, device_flags={"fog_forest_open": "ridge_signal_device", "unused_flag": "other_device"})
    errors = _errors(layout)
    assert any("unused_flag" in error for error in errors)


# --- 世界事实旗标：有代码读它也是正当用途 ----------------------------------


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
    layout = _layout(tmp_path, device_flags={"fog_lamps_lit": "fog_lantern_stake"})
    scripts = _script_dir(tmp_path, "fog_lamps_lit")

    errors = _errors(layout, script_dirs=(scripts,))
    assert not any("fog_lamps_lit" in error for error in errors), errors


def test_device_flag_read_by_other_flag_is_still_reported(tmp_path: Path) -> None:
    """脚本读的是**别的**旗标 → 这个旗标仍然没人用 → 必须报错。

    **不能因为「脚本目录里有代码读了某个旗标」就放过所有旗标**：
    那等于把这条检查废掉。
    """
    layout = _layout(tmp_path, device_flags={"orphan_flag": "orphan_device"})
    scripts = _script_dir(tmp_path, "some_other_flag")

    errors = _errors(layout, script_dirs=(scripts,))
    assert any("orphan_flag" in error for error in errors), errors


def test_missing_default_region_is_reported(tmp_path: Path) -> None:
    layout = _layout(tmp_path, regions=[_fog_forest()])
    errors = _errors(layout)
    assert any("没有默认区" in error for error in errors)


# --- 区 ↔ 音频分区 -----------------------------------------------------------


def test_audio_zone_pointing_at_missing_zone_is_reported(tmp_path: Path) -> None:
    """区指向一个不存在的分区：这一区的专属声景永远是静音的。"""
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(audio_zone="nowhere")])
    errors = _errors(layout)
    assert any("音频分区表里没有这个分区" in error for error in errors)


def test_orphan_audio_zone_is_reported(tmp_path: Path) -> None:
    """没人认领的分区：做了一份声景，却永远不会响。"""
    zones = [
        {"zone_id": "global", "global_gain_db": 0.0, "layers": []},
        {
            "zone_id": "fog_forest",
            "global_gain_db": -6.0,
            "layers": [{"id": "fog_drone", "artistic_db": -19.0}],
        },
        {"zone_id": "ghost_woods", "global_gain_db": -3.0, "layers": []},
    ]
    layout = _layout(tmp_path, zones=zones)
    errors = _errors(layout)
    assert any("ghost_woods" in error and "没有任何地方认领" in error for error in errors)


def test_audio_zone_claimed_by_location_trigger_is_fine(tmp_path: Path) -> None:
    """位置触发器认领的分区不是孤儿：营地那一套就是这么活的。"""
    zones = [
        {"zone_id": "global", "global_gain_db": 0.0, "layers": []},
        {"zone_id": "camp", "global_gain_db": -4.0, "layers": []},
    ]
    layout = _layout(tmp_path, zones=zones, location_ids=["camp"])
    errors = _errors(layout)
    assert not any("没有任何地方认领" in error for error in errors)


def test_audio_zone_cannot_be_the_global_zone(tmp_path: Path) -> None:
    """把全局分区当成某个区的专属声景：语义不对（它任何时候都在）。"""
    layout = _layout(tmp_path, regions=[_pine_valley(), _fog_forest(audio_zone="global")])
    errors = _errors(layout)
    assert any("不能指向全局分区" in error for error in errors)


def test_spatial_layer_without_anchor_in_region_zone_is_reported(tmp_path: Path) -> None:
    """生态区分区里的空间音源没有锚点：声音会钉在世界原点。"""
    zones = [
        {"zone_id": "global", "global_gain_db": 0.0, "layers": []},
        {
            "zone_id": "fog_forest",
            "global_gain_db": -6.0,
            "layers": [{"id": "fog_drone", "artistic_db": -19.0, "spatial": True}],
        },
    ]
    layout = _layout(tmp_path, zones=zones)
    errors = _errors(layout)
    assert any("没有定位来源" in error for error in errors)


def test_missing_audio_zone_field_is_reported(tmp_path: Path) -> None:
    region = _fog_forest()
    del region["audio_zone"]
    layout = _layout(tmp_path, regions=[_pine_valley(), region])
    errors = _errors(layout)
    assert any("少了字段 audio_zone" in error for error in errors)


def test_missing_zone_table_is_reported(tmp_path: Path) -> None:
    """分区表读不到：区的声景接线无从校验，不能当成没事。"""
    layout = _layout(tmp_path)
    layout["zone_table"].unlink()
    errors = _errors(layout)
    assert any("音频分区表不存在" in error for error in errors)


# --- 解析器本身 --------------------------------------------------------------


def test_parse_region_tres_reads_fields(tmp_path: Path) -> None:
    path = tmp_path / "region.tres"
    path.write_text(_tres(_fog_forest()), encoding="utf-8")
    parsed = checker.parse_region_tres(path)
    assert parsed["id"] == "fog_forest"
    assert parsed["display_name"] == "雾林"
    assert parsed["visibility_cap"] == 70.0
    assert parsed["ground_tint"] == (0.17, 0.22, 0.2)
    assert parsed["gate_flag"] == "fog_forest_open"


def test_parse_region_tres_omits_absent_fields(tmp_path: Path) -> None:
    """Godot 不写默认值：那一行不存在时就不该出现在解析结果里。"""
    path = tmp_path / "region.tres"
    path.write_text(_tres(_pine_valley(), omit={"visibility_cap"}), encoding="utf-8")
    parsed = checker.parse_region_tres(path)
    assert "visibility_cap" not in parsed
    assert parsed["id"] == "pine_valley"


def test_parse_script_defaults_reads_exports(tmp_path: Path) -> None:
    path = tmp_path / "region_definition.gd"
    path.write_text(
        "extends Resource\n"
        "@export var id: StringName = &\"\"\n"
        "@export var vegetation_density: float = 0.72\n"
        "@export var ground_tint: Color = Color(0.19, 0.29, 0.15)\n",
        encoding="utf-8",
    )
    defaults = checker.parse_script_defaults(path)
    assert defaults["id"] == ""
    assert defaults["vegetation_density"] == 0.72
    assert defaults["ground_tint"] == (0.19, 0.29, 0.15)
