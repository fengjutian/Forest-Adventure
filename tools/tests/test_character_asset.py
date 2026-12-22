"""``tools/check_character_asset.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查
和「检查器有效」看起来一模一样。所以每条检查都配一条负例：
把该坏的东西弄坏，断言它**确实**被报出来。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_character_asset as checker  # noqa: E402

#: 一份「烘焙得很好」的顶点色：高度渐变 + 磨损，明暗跨度远大于阈值。
GOOD_COLORS = [
    (0.10, 0.11, 0.07, 1.0),
    (0.14, 0.15, 0.10, 1.0),
    (0.22, 0.24, 0.16, 1.0),
    (0.30, 0.33, 0.22, 1.0),
]

#: 退化成「每材质一个常量」的顶点色。
CONSTANT_COLORS = [(0.14, 0.15, 0.10, 1.0)] * 4

#: 有变化但跨度小到可以忽略（比阈值还小）。
FLAT_COLORS = [
    (0.140, 0.150, 0.100, 1.0),
    (0.141, 0.151, 0.101, 1.0),
    (0.142, 0.152, 0.102, 1.0),
    (0.143, 0.153, 0.103, 1.0),
]


def _build_gltf(
    colors: list[tuple],
    *,
    material_names: list[str] | None = None,
    with_color: bool = True,
    vertex_count: int | None = None,
) -> tuple[dict, bytes]:
    """造一份最小 GLB：一个 mesh、一个 primitive、若干顶点。

    返回 (gltf JSON, BIN chunk)。测试直接喂给闸门的各个 ``check_*``，
    不用真去写一个二进制 GLB 文件。
    """
    count = vertex_count if vertex_count is not None else len(colors)
    names = (
        material_names
        if material_names is not None
        else list(checker.EXPECTED_MATERIALS)
    )

    position_bytes = b"".join(
        struct.pack("<3f", 0.0, 0.0, float(index)) for index in range(count)
    )
    color_bytes = b"".join(
        struct.pack("<4H", *(int(value * 65535) for value in row))
        for row in colors
    ) if with_color else b""
    index_bytes = b"".join(
        struct.pack("<H", index) for index in range(count)
    )

    views = []
    payload = b""
    for blob in (position_bytes, color_bytes, index_bytes):
        if not blob:
            continue
        padding = (-len(payload)) % 4
        payload += b"\x00" * padding
        views.append(
            {
                "buffer": 0,
                "byteOffset": len(payload),
                "byteLength": len(blob),
            }
        )
        payload += blob

    accessors = [
        {"bufferView": 0, "componentType": 5126, "count": count, "type": "VEC3"},
    ]
    attributes = {"POSITION": 0}
    if with_color:
        accessors.append(
            {
                "bufferView": 1,
                "componentType": 5123,
                "count": count,
                "type": "VEC4",
                "normalized": True,
            }
        )
        attributes["COLOR_0"] = len(accessors) - 1
    accessors.append(
        {
            "bufferView": 2 if with_color else 1,
            "componentType": 5123,
            "count": count,
            "type": "SCALAR",
        }
    )
    indices = len(accessors) - 1

    gltf = {
        "materials": [{"name": name} for name in names],
        "meshes": [
            {
                "name": "RangerMesh",
                "primitives": [
                    {
                        "attributes": attributes,
                        "indices": indices,
                        "material": 0,
                    }
                ],
            }
        ],
        "accessors": accessors,
        "bufferViews": views,
        "buffers": [{"byteLength": len(payload)}],
        "animations": [{"name": "idle"}, {"name": "walk"}],
        "skins": [{"joints": list(range(18))}],
    }
    return gltf, payload


def _manifest(gltf: dict) -> dict:
    """一份与 gltf 自洽的 manifest。"""
    triangles = 0
    for mesh in gltf["meshes"]:
        for primitive in mesh["primitives"]:
            triangles += gltf["accessors"][primitive["indices"]]["count"] // 3
    return {
        "materials": [material["name"] for material in gltf["materials"]],
        "animations": [animation["name"] for animation in gltf["animations"]],
        "tris": triangles,
        "bones": 18,
        "animation_speeds": {"walk": 0.961},
    }


@pytest.fixture()
def runtime_script(tmp_path: Path) -> Path:
    """一份「每个材质都有实现」的运行时脚本。"""
    path = tmp_path / "third_person_body.gd"
    path.write_text(
        "func _ready() -> void:\n"
        "\t_surface_materials = {\n"
        '\t\t&"cloth": _make_surface_material(CLOTH_ROUGHNESS, 0.12, "char_cloth.png", 0.7),\n'
        '\t\t&"leather": _make_surface_material(LEATHER_ROUGHNESS, 0.45, "char_leather.png", 1.6),\n'
        '\t\t&"skin": _make_surface_material(SKIN_ROUGHNESS, 0.3, "char_skin.png", 3.0),\n'
        '\t\t&"metal": _make_surface_material(METAL_ROUGHNESS, 0.7, "char_metal.png", 2.4),\n'
        "\t}\n",
        encoding="utf-8",
    )
    return path


@pytest.fixture()
def char_dir(tmp_path: Path) -> Path:
    """一份四张贴图齐全的目录。"""
    directory = tmp_path / "character"
    directory.mkdir()
    for kind in ("cloth", "leather", "skin", "metal"):
        (directory / f"char_{kind}.png").write_bytes(b"\x89PNG\r\n\x1a\n")
    return directory


# ---------------------------------------------------------------- 正例


def test_repository_character_asset_passes() -> None:
    """仓库里的角色资产必须通过。"""
    problems = checker.run()
    assert problems == [], problems


def test_valid_fixture_passes(runtime_script: Path, char_dir: Path) -> None:
    """自洽的夹具不该被报出问题（否则负例说明不了任何事）。"""
    gltf, payload = _build_gltf(GOOD_COLORS)
    assert checker.check_materials(gltf) == []
    assert checker.check_primitives(gltf, payload) == []
    assert checker.check_manifest(_manifest(gltf), gltf) == []
    assert checker.check_runtime_materials(gltf, runtime_script) == []
    assert checker.check_textures(gltf, char_dir) == []


# ---------------------------------------------------------------- 负例


def test_wrong_material_order_is_reported() -> None:
    """材质槽顺序错了 → 必须报出来（皮革和皮肤会互换）。"""
    gltf, _ = _build_gltf(
        GOOD_COLORS, material_names=["char_cloth", "char_skin", "char_leather"]
    )
    problems = checker.check_materials(gltf)
    assert any("材质槽顺序" in problem for problem in problems), problems


def test_constant_vertex_colors_are_reported() -> None:
    """顶点色退化成每材质一个常量 → 必须报出来（角色会变成平涂）。"""
    gltf, payload = _build_gltf(CONSTANT_COLORS)
    problems = checker.check_primitives(gltf, payload)
    assert any("每材质一个常量" in problem for problem in problems), problems


def test_flat_vertex_colors_are_reported() -> None:
    """顶点色有差异但跨度可忽略 → 必须报出来（烘焙基本没生效）。"""
    gltf, payload = _build_gltf(FLAT_COLORS)
    problems = checker.check_primitives(gltf, payload)
    assert any("明暗跨度" in problem for problem in problems), problems


def test_missing_vertex_colors_are_reported() -> None:
    """primitive 没有 COLOR_0 → 必须报出来。"""
    gltf, payload = _build_gltf(GOOD_COLORS, with_color=False)
    problems = checker.check_primitives(gltf, payload)
    assert any("没有顶点色" in problem for problem in problems), problems


def test_manifest_material_order_mismatch_is_reported() -> None:
    """manifest 的材质顺序与 GLB 对不上 → 必须报出来。"""
    gltf, _ = _build_gltf(GOOD_COLORS)
    manifest = _manifest(gltf)
    manifest["materials"] = ["char_cloth", "char_skin"]
    problems = checker.check_manifest(manifest, gltf)
    assert any("manifest 记的材质顺序" in problem for problem in problems), problems


def test_manifest_triangle_count_mismatch_is_reported() -> None:
    """manifest 的面数与 GLB 对不上 → 必须报出来。"""
    gltf, _ = _build_gltf(GOOD_COLORS)
    manifest = _manifest(gltf)
    manifest["tris"] = 999
    problems = checker.check_manifest(manifest, gltf)
    assert any("面数" in problem for problem in problems), problems


def test_manifest_animation_mismatch_is_reported() -> None:
    """manifest 的动画列表与 GLB 对不上 → 必须报出来。"""
    gltf, _ = _build_gltf(GOOD_COLORS)
    manifest = _manifest(gltf)
    manifest["animations"] = ["idle"]
    problems = checker.check_manifest(manifest, gltf)
    assert any("动画" in problem for problem in problems), problems


def test_missing_animation_speeds_is_reported() -> None:
    """manifest 缺 animation_speeds → 必须报出来（脚会在地上滑）。"""
    gltf, _ = _build_gltf(GOOD_COLORS)
    manifest = _manifest(gltf)
    del manifest["animation_speeds"]
    problems = checker.check_manifest(manifest, gltf)
    assert any("animation_speeds" in problem for problem in problems), problems


def test_runtime_without_material_is_reported(tmp_path: Path) -> None:
    """运行时少了一种材质 → 必须报出来（那一槽会退回默认材质）。"""
    gltf, _ = _build_gltf(
        GOOD_COLORS,
        material_names=["char_cloth", "char_metal"],
    )
    script = tmp_path / "third_person_body.gd"
    script.write_text(
        'func _ready() -> void:\n\t_surface_materials = {\n\t\t&"cloth": null,\n\t}\n',
        encoding="utf-8",
    )
    problems = checker.check_runtime_materials(gltf, script)
    assert any("metal" in problem for problem in problems), problems


def test_missing_texture_is_reported(tmp_path: Path) -> None:
    """缺了一张贴图 → 必须报出来（画面上完全看不出少了什么）。"""
    gltf, _ = _build_gltf(GOOD_COLORS, material_names=["char_cloth", "char_metal"])
    directory = tmp_path / "character"
    directory.mkdir()
    (directory / "char_cloth.png").write_bytes(b"\x89PNG\r\n\x1a\n")
    problems = checker.check_textures(gltf, directory)
    assert any("char_metal.png" in problem for problem in problems), problems


def test_broken_glb_is_reported(tmp_path: Path) -> None:
    """GLB 读不出来 → 必须报出来，而不是抛异常。"""
    path = tmp_path / "ranger.glb"
    path.write_bytes(b"not a glb at all")
    problems = checker.run(glb_path=path, manifest_path=path)
    assert problems, problems


def test_missing_glb_is_reported(tmp_path: Path) -> None:
    """GLB 不在 → 必须报出来。"""
    missing = tmp_path / "nope.glb"
    problems = checker.run(glb_path=missing, manifest_path=missing)
    assert any("不存在" in problem for problem in problems), problems
