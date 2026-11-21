"""GLB 材质 / 纹理统计的测试。

预算里的 materials / textures 必须是**从产物算出来的**数字。
这些用例把「解析 GLB JSON chunk」的边界情况钉住，不依赖 Blender。
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib.glb import read_resource_counts  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[3]
REAL_GLB = (
    REPO_ROOT / "game" / "assets" / "generated" / "pine_valley" / "meshes"
    / "env_tree_pine_a_lod0.glb"
)


def _glb(document: dict) -> bytes:
    """按 GLB 规范拼一个只带 JSON chunk 的最小文件。

    chunk 长度按 4 字节对齐（真实导出器会补空格），这样解析器不能只在
    恰好对齐的输入上碰巧工作。
    """
    payload = json.dumps(document).encode("utf-8")
    payload += b" " * ((4 - len(payload) % 4) % 4)
    total = 12 + 8 + len(payload)
    return (
        b"glTF"
        + (2).to_bytes(4, "little")
        + total.to_bytes(4, "little")
        + len(payload).to_bytes(4, "little")
        + b"JSON"
        + payload
    )


def test_counts_named_materials_and_textures(tmp_path: Path) -> None:
    path = tmp_path / "asset.glb"
    path.write_bytes(
        _glb(
            {
                "materials": [{"name": "mat_bark"}, {"name": "mat_leaf"}],
                "textures": [{"name": "tex_bark"}],
            }
        )
    )
    materials, textures = read_resource_counts(path)
    assert materials == {"mat_bark", "mat_leaf"}
    assert textures == {"tex_bark"}


def test_anonymous_entries_are_not_merged(tmp_path: Path) -> None:
    """没有名字的材质按 ``#下标`` 区分，不能被合并成一个。"""
    path = tmp_path / "asset.glb"
    path.write_bytes(_glb({"materials": [{}, {}], "textures": [{}]}))
    materials, textures = read_resource_counts(path)
    assert materials == {"#0", "#1"}
    assert textures == {"#0"}


def test_same_material_name_counts_once(tmp_path: Path) -> None:
    """同名材质只算一个——多档 LOD 共用材质时不能按档累加。"""
    path = tmp_path / "asset.glb"
    path.write_bytes(_glb({"materials": [{"name": "mat_shared"}, {"name": "mat_shared"}]}))
    materials, _ = read_resource_counts(path)
    assert materials == {"mat_shared"}


def test_document_without_materials_is_zero(tmp_path: Path) -> None:
    path = tmp_path / "asset.glb"
    path.write_bytes(_glb({"meshes": []}))
    assert read_resource_counts(path) == (set(), set())


@pytest.mark.parametrize("payload", [b"", b"glTF", b"not a glb at all"])
def test_non_glb_returns_empty(tmp_path: Path, payload: bytes) -> None:
    """坏文件不在这里报错（交给存在性 / sha256 / 导入检查），只返回空统计。"""
    path = tmp_path / "asset.glb"
    path.write_bytes(payload)
    assert read_resource_counts(path) == (set(), set())


def test_binary_chunk_first_is_not_json(tmp_path: Path) -> None:
    """第一个 chunk 不是 JSON 时不能瞎解析。"""
    path = tmp_path / "asset.glb"
    body = b"\x00\x00\x00\x00"
    path.write_bytes(
        b"glTF" + (2).to_bytes(4, "little") + (20 + len(body)).to_bytes(4, "little")
        + len(body).to_bytes(4, "little") + b"BIN\x00" + body
    )
    assert read_resource_counts(path) == (set(), set())


def test_real_asset_has_no_materials_by_design() -> None:
    """锁住导出契约：GLB 不带材质（顶点色 + 运行时共享材质）。

    这条不是「功能缺失」，是 `exporter.py` 里 `export_materials="NONE"` 的
    有意选择。哪天接上材料库，这个用例会红——那时该改的是它，不是悄悄放过。
    """
    if not REAL_GLB.exists():
        pytest.skip(f"仓库里没有生成资产：{REAL_GLB}")
    assert read_resource_counts(REAL_GLB) == (set(), set())
