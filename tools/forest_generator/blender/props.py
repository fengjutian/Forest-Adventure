"""道具建模：按零件表把 §4.1 的 16 个道具键建出来。

**这里不设计道具，只复刻它们**

运行时这 16 个键由 ``PropKit`` 的程序化网格生产。管线接管生产时几何必须
一模一样——营地的木屋是手工调过的，管线一接管就走形，等于把画面改坏。
所以道具的形状、尺寸、颜色全部来自 ``lib/prop_specs/`` 的零件表，
那里面是 ``PropKit`` 构造函数的逐零件转录。

Blender 只做一件事：把零件表里的图元摆到该在的位置。

**变换顺序与 Godot 一致**

``PropKit._xform()`` 是 ``Transform3D(Basis.from_euler(rot).scaled(scale), pos)``：
Godot 的欧拉角默认顺序是 **YXZ**，而 ``Basis.scaled()`` 作用在**全局轴**上。
所以一个零件的完整变换是「先旋转、再缩放、最后平移」。

这两条都不是猜的，是拿 Godot 真机导出的矩阵量出来的
（``game/tests/capture_euler_basis.gd`` → ``game/tests/fixtures/euler_reference.json``）：

- 旋转：``Basis.from_euler()`` 的默认顺序 YXZ 等价于 ``Ry·Rx·Rz``，
  对应 Blender 的 ``Euler(..., 'ZXY')``。
  （Blender 的 ``'YXZ'`` 差 3.35e-01——名字一样，组合方式不一样。）
- 缩放：``Basis.scaled(scale)`` 等价于 ``S·R``，即**先旋转再沿世界轴缩放**，
  不是 ``R·S``。差 5.92e-01，不是浮点噪声，是实打实差一截。

**LOD 的削减在 Python 侧做**（``lib/params.py``）：零件按 ``lod_max`` 逐级丢弃，
图元棱数随 LOD 收缩。Blender 拿到的零件表已经是该 LOD 的最终形态，
它只负责摆——确定性的契约在 Python 侧（§5.3）。
"""

from __future__ import annotations

import math

import bmesh
import bpy
from mathutils import Euler, Matrix

import godot_primitives
from vegetation import _clear_scene, _finish, _new_mesh

__all__ = ["build_prop"]


def build_prop(params: dict) -> bpy.types.Object:
    """按零件表建一个道具。"""
    _clear_scene()
    bm = bmesh.new()
    colors: dict = {}
    default_color = (0.8, 0.8, 0.8)

    for part in params.get("parts", []):
        _add_part(bm, colors, part)

    # 整张网格统一从 Godot 的 Y-up 转成 Blender 的 Z-up
    godot_primitives.to_blender_frame(bm)

    mesh = _new_mesh(params)
    return _finish(bm, mesh, colors, default_color)


def _add_part(bm: bmesh.types.BMesh, colors: dict, part: dict) -> None:
    """摆一个零件：建图元 → 上变换。"""
    shape = str(part.get("shape", ""))
    base = part.get("color", (0.8, 0.8, 0.8))
    tint = part.get("tint", (1.0, 1.0, 1.0))
    color = (
        float(base[0]) * float(tint[0]),
        float(base[1]) * float(tint[1]),
        float(base[2]) * float(tint[2]),
    )

    before = set(bm.verts)
    segments = int(part.get("segments", 8))

    if shape == "box":
        godot_primitives.add_box(bm, colors, part["size"], color)
    elif shape == "cylinder":
        godot_primitives.add_cylinder(
            bm, colors, float(part["radius"]), float(part["height"]), segments, color,
            rings=int(part.get("rings", 1)),
        )
    elif shape == "cone":
        godot_primitives.add_cone(
            bm, colors, float(part["radius"]), float(part["height"]), segments, color,
        )
    elif shape == "sphere":
        godot_primitives.add_sphere(
            bm, colors, float(part["radius"]), segments, color,
            rings=int(part.get("rings", max(4, segments // 2))),
        )
    elif shape == "prism":
        godot_primitives.add_prism(bm, colors, part["size"], color)
    else:
        raise ValueError(f"未知的零件图元：{shape}")

    new_verts = [v for v in bm.verts if v not in before]
    if new_verts:
        bmesh.ops.transform(bm, matrix=_part_matrix(part), verts=new_verts)


def _part_matrix(part: dict) -> Matrix:
    """零件的完整变换：旋转（ZXY）→ 缩放（全局轴）→ 平移。

    与 ``PropKit._xform()`` 同序：``Transform3D(Basis.from_euler(rot).scaled(scale), pos)``。

    - ``Basis.from_euler()`` 默认 YXZ = ``Ry·Rx·Rz`` → Blender 的 ``Euler(..., 'ZXY')``。
    - ``Basis.scaled()`` = ``S·R`` → **先旋转再缩放**，缩放矩阵在旋转的左边。

    所以整体是 ``T · S · R``。写成 ``T · R · S`` 会把「Y 方向压扁」的柴堆
    压到零件自己的轴上，柴堆在地面上就歪了。
    """
    pos = part.get("pos", (0.0, 0.0, 0.0))
    rot = part.get("rot", (0.0, 0.0, 0.0))
    scale = part.get("scale", (1.0, 1.0, 1.0))

    translation = Matrix.Translation((float(pos[0]), float(pos[1]), float(pos[2])))
    rotation = Euler(
        (math.radians(float(rot[0])), math.radians(float(rot[1])), math.radians(float(rot[2]))),
        "ZXY",
    ).to_matrix().to_4x4()
    scaling = Matrix.Diagonal(
        (float(scale[0]), float(scale[1]), float(scale[2]), 1.0)
    )
    return translation @ scaling @ rotation
