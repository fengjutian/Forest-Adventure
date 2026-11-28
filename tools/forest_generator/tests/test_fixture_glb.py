"""负例夹具的可重建性。

`lib/fixture_glb.py` 手写最小 glTF 二进制，造四份「故意做坏」的 GLB，
给 Godot 侧的导入检查器当靶子（docs/forest-pipeline-spec.md §8）。

这些夹具进了版本库，所以必须**在任何机器上都能原样重建**：
字节飘了就等于夹具换了，测试的结论也跟着变。这里断言磁盘上的文件
与生成器的输出逐字节一致。
"""

from __future__ import annotations

import json
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import fixture_glb  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[3]
FIXTURE_DIR = REPO_ROOT / fixture_glb.FIXTURE_DIR


def test_committed_fixtures_match_generator() -> None:
    """夹具文件与生成器输出逐字节一致。"""
    for name, payload in fixture_glb.build_all().items():
        path = FIXTURE_DIR / name
        assert path.exists(), "夹具缺失：%s" % path
        assert path.read_bytes() == payload, "夹具 %s 与生成器输出不一致" % name


def test_fixtures_are_valid_gltf() -> None:
    """夹具是结构合法的 glTF 2.0，能被 Godot 的导入器接受。

    关键的一条：非索引三角形网格的顶点数必须是 3 的倍数，
    否则 Godot 导入直接判无效（这个问题真的踩过一次）。
    """
    for name in fixture_glb.SPECS:
        path = FIXTURE_DIR / name
        raw = path.read_bytes()
        magic, version, total = struct.unpack("<III", raw[:12])
        assert magic == 0x46546C67, "%s 不是 GLB" % name
        assert version == 2, "%s 不是 glTF 2.0" % name
        assert total == len(raw), "%s 的长度字段与实际字节数不符" % name

        json_len, json_type = struct.unpack("<II", raw[12:20])
        assert json_type == fixture_glb._CHUNK_JSON
        document = json.loads(raw[20:20 + json_len].decode("utf-8"))

        attributes = document["meshes"][0]["primitives"][0]["attributes"]
        assert "POSITION" in attributes
        position = document["accessors"][attributes["POSITION"]]
        assert position["count"] % 3 == 0, "%s 的顶点数不是 3 的倍数" % name


def test_broken_fixture_has_no_vertex_colors() -> None:
    """「没有 COLOR_0」是检查项 7 的靶子，别在维护中把它改没了。"""
    raw = (FIXTURE_DIR / "broken_asset_lod0.glb").read_bytes()
    json_len, _ = struct.unpack("<II", raw[12:20])
    document = json.loads(raw[20:20 + json_len].decode("utf-8"))
    attributes = document["meshes"][0]["primitives"][0]["attributes"]
    assert "COLOR_0" not in attributes

    accessors = document["accessors"]
    position = accessors[attributes["POSITION"]]
    assert position["min"][1] < -0.05, "夹具的原点必须是没贴地的（检查项 8 的靶子）"
