"""Blender 构建入口：读 build spec JSON → 建网格 → 导 GLB → 打印统计。

用法::

    blender.exe --background --factory-startup \
        --python tools/forest_generator/blender/build_asset.py -- <build_spec.json> <输出.glb>

stdout 会打印一行 ``BUILD_JSON:`` 开头的 JSON，供 Python 侧解析。

**不用** ``bpy.ops.wm.read_homefile()``：后台模式下它会弹启动画面，
直接删场景对象更干净。**不用** ``bpy.ops.mesh.primitive_*``：启动脚本里它不可靠，
一律用 bmesh。
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import bpy

# 让同目录的模块可导入（脚本是以 __main__ 跑的）
sys.path.insert(0, str(Path(__file__).resolve().parent))

from exporter import export_glb  # noqa: E402
from props import build_prop  # noqa: E402
from vegetation import (  # noqa: E402
    build_birch,
    build_grass,
    build_log,
    build_pine,
    build_rock,
    build_shrub,
    build_snag,
    build_stump,
    mesh_stats,
)

#: 形态种类 → 建模函数。**这是唯一的分发点**：
#: Python 侧（lib/params.py）决定 kind，这里按 kind 找函数。
#: 键与函数的对应关系写在 spec §4.1 的资产键表里。
_BUILDERS = {
    "conifer": build_pine,
    "broadleaf": build_birch,
    "snag": build_snag,
    "log": build_log,
    "stump": build_stump,
    "rock": build_rock,
    "shrub": build_shrub,
    "grass": build_grass,
    "prop": build_prop,
}


def _argv() -> list:
    if "--" in sys.argv:
        index = sys.argv.index("--")
        return sys.argv[index + 1 :]
    return []


def main() -> int:
    args = _argv()
    if len(args) < 2:
        print("用法：build_asset.py -- <build_spec.json> <输出.glb>", file=sys.stderr)
        return 2

    spec_path = Path(args[0])
    out_path = Path(args[1])
    params = json.loads(spec_path.read_text(encoding="utf-8"))

    kind = str(params.get("kind", "conifer"))
    builder = _BUILDERS.get(kind)
    if builder is None:
        print(f"未知的形态种类：{kind}（已知：{', '.join(sorted(_BUILDERS))}）", file=sys.stderr)
        return 3

    obj = builder(params)
    # Blender 5.x 的 Object 没有 .mesh 便捷属性，网格从 .data 取
    mesh = obj.data
    stats = mesh_stats(mesh)
    export_glb(obj, out_path)

    report = {
        "key": params.get("key"),
        "kind": kind,
        "lod": params.get("lod"),
        "filename": params.get("filename"),
        "path": str(out_path),
        "verts": stats["verts"],
        "polys": stats["polys"],
        "tris": stats["tris"],
        "bbox_min": [round(float(v), 6) for v in stats["bbox_min"]],
        "bbox_max": [round(float(v), 6) for v in stats["bbox_max"]],
        "has_vertex_color": len(mesh.color_attributes) > 0,
        "bytes": out_path.stat().st_size if out_path.exists() else 0,
    }
    print("BUILD_JSON:" + json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
