"""负例夹具：手写最小 glTF 2.0 二进制，造「故意做坏」的 GLB。

导入检查器（docs/forest-pipeline-spec.md §8）必须能对着一份坏资产报错，
否则「检查器永远通过」和「检查器有效」无法区分。
但「坏」得坏在检查器**真正看得出来的维度**上，而不只是 manifest 里的一行字——
manifest 说自己有多少三角面不算数，磁盘上那个 GLB 到底长什么样才算数。

所以这里造四种坏法，每一种对应一类检查项：

===========================  ==============================  ================
夹具文件                      缺陷                            触发的检查项
===========================  ==============================  ================
``broken_asset_lod0.glb``    没有 COLOR_0；原点没贴地        7、8
``env_tree_pine_a_lod1.glb`` 8 个三角面（比 LOD0 还多）       5
``env_tree_birch_a_lod0.glb`` 4 个三角面；高 30 m；顶点色全白  4、7、10
``env_tree_birch_a_lod1.glb`` 2 个三角面                     —（对照组）
===========================  ==============================  ================

**为什么手写二进制而不用 Blender 导出**：夹具必须能在任何机器上原样重建。
Blender 的版本、导出参数、顶点色设置都会让字节飘，夹具就不可复现了。
这里只依赖标准库，字节完全确定（``tests/test_fixture_glb.py`` 断言这一点）。
"""

from __future__ import annotations

import json
import struct
from pathlib import Path

#: glTF 的两个 chunk 类型
_CHUNK_JSON = 0x4E4F534A
_CHUNK_BIN = 0x004E4942

#: 夹具目录（相对仓库根）
FIXTURE_DIR = Path("game") / "tests" / "fixtures" / "asset_check_bad"


def _vertices(triangles: int, y_min: float, y_max: float, half_width: float) -> list[tuple[float, float, float]]:
    """造一条锯齿三角带：N 个三角面，高度从 y_min 铺到 y_max。

    顶点数必须正好是 3N：glTF 的非索引三角形网格要求顶点数是 3 的倍数，
    否则 Godot 的导入器直接判无效（"vertex array with a size that is a
    multiple of 3"）。用锯齿而不是实心块，是因为实心块要多一倍顶点；
    夹具只关心「有几个三角面」和「包围盒多大」，不关心形状好不好看。
    """
    points: list[tuple[float, float, float]] = []
    step = (y_max - y_min) / triangles if triangles > 0 else 0.0
    for index in range(triangles):
        base = y_min + step * index
        points.append((-half_width, base, 0.0))
        points.append((half_width, base + step * 0.5, 0.0))
        points.append((-half_width, base + step, 0.0))
    return points


def build(
    triangles: int,
    y_min: float = 0.0,
    y_max: float = 1.0,
    half_width: float = 0.5,
    with_colors: bool = True,
) -> bytes:
    """造一个 GLB。

    `triangles` 个三角面，高度从 `y_min` 到 `y_max`；
    `with_colors` 为假时**不写 COLOR_0**——那正是检查项 7 要抓的缺陷。
    """
    points = _vertices(triangles, y_min, y_max, half_width)

    position_bytes = b"".join(struct.pack("<3f", *point) for point in points)
    buffer_views = [{"buffer": 0, "byteOffset": 0, "byteLength": len(position_bytes)}]
    accessors = [
        {
            "bufferView": 0,
            "componentType": 5126,
            "count": len(points),
            "type": "VEC3",
            "min": [min(p[i] for p in points) for i in range(3)],
            "max": [max(p[i] for p in points) for i in range(3)],
        }
    ]
    attributes = {"POSITION": 0}
    binary = position_bytes

    if with_colors:
        color_bytes = b"".join(struct.pack("<4f", 1.0, 1.0, 1.0, 1.0) for _ in points)
        buffer_views.append(
            {
                "buffer": 0,
                "byteOffset": len(position_bytes),
                "byteLength": len(color_bytes),
            }
        )
        accessors.append(
            {
                "bufferView": len(buffer_views) - 1,
                "componentType": 5126,
                "count": len(points),
                "type": "VEC4",
            }
        )
        attributes["COLOR_0"] = len(accessors) - 1
        binary += color_bytes

    document = {
        "asset": {"version": "2.0", "generator": "forest-adventure negative fixture"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": attributes}]}],
        "accessors": accessors,
        "bufferViews": buffer_views,
        "buffers": [{"byteLength": len(binary)}],
    }

    json_bytes = json.dumps(document, separators=(",", ":")).encode("utf-8")
    json_bytes += b" " * ((4 - len(json_bytes) % 4) % 4)
    bin_bytes = binary + b"\x00" * ((4 - len(binary) % 4) % 4)

    total = 12 + 8 + len(json_bytes) + 8 + len(bin_bytes)
    out = bytearray()
    out += struct.pack("<III", 0x46546C67, 2, total)
    out += struct.pack("<II", len(json_bytes), _CHUNK_JSON)
    out += json_bytes
    out += struct.pack("<II", len(bin_bytes), _CHUNK_BIN)
    out += bin_bytes
    return bytes(out)


## 四份坏资产：文件名 → 造网格的参数。
## 用关键字传给 build()，免得参数顺序写错还悄悄生成出「正常」的网格。
SPECS: dict[str, dict] = {
    # 没有 COLOR_0，且原点没贴地（min.y = -0.5）
    "broken_asset_lod0.glb": {
        "triangles": 1, "y_min": -0.5, "y_max": 0.5, "with_colors": False,
    },
    # 8 个三角面：比 pine_0 的 LOD0 还多，用来触发「三角面没有随 LOD 递减」
    "env_tree_pine_a_lod1.glb": {
        "triangles": 8, "y_min": 0.0, "y_max": 2.0, "with_colors": True,
    },
    # 高 30 m：触发「几何高度不在声明区间内」；顶点色全白：触发顶点色那一支
    "env_tree_birch_a_lod0.glb": {
        "triangles": 4, "y_min": 0.0, "y_max": 30.0, "with_colors": True,
    },
    # 对照组：三角面递减、高度一致，不额外制造问题
    "env_tree_birch_a_lod1.glb": {
        "triangles": 2, "y_min": 0.0, "y_max": 30.0, "with_colors": True,
    },
}


def build_all() -> dict[str, bytes]:
    """四份坏资产的字节。"""
    return {name: build(**spec) for name, spec in SPECS.items()}


def write_all(directory: Path) -> list[Path]:
    """把四份坏资产写到目录里（覆盖已有文件）。返回写入的路径。"""
    directory.mkdir(parents=True, exist_ok=True)
    written: list[Path] = []
    for name, payload in build_all().items():
        target = directory / name
        target.write_bytes(payload)
        written.append(target)
    return written


if __name__ == "__main__":  # pragma: no cover - 手动重新生成夹具时用
    import sys

    repo_root = Path(__file__).resolve().parents[3]
    target_dir = repo_root / FIXTURE_DIR
    for path in write_all(target_dir):
        print(f"已写出 {path}")
    sys.exit(0)
