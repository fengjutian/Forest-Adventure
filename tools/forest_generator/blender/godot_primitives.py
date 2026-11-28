"""Godot 图元复刻：在 Blender 里建出与 Godot PrimitiveMesh 一致的网格。

**为什么需要这个模块**

§4.1 的 16 个道具键在运行时由 ``PropKit`` 的程序化网格生产。管线接管后，
几何必须一模一样——营地的木屋是手工调过的，管线一接管就走形，
等于把用户调好的画面改坏。

``PropKit`` 用的是 Godot 的五种图元：``BoxMesh`` / ``CylinderMesh`` /
``SphereMesh`` / ``PrismMesh``。Blender 的图元与它们**不等价**：
Godot 的柱体有 ``rings + 2`` 圈顶点（侧面 ``rings + 1`` 段），
球体的纬度是 ``rings + 2`` 圈均匀分布，棱柱是直角三角柱。
所以这里按 Godot 的实际布局手写。

**坐标：Godot 的 Y-up，不是 Blender 的 Z-up**

Blender 是 Z-up，但道具零件表是照着 ``PropKit`` 转录的（Godot 坐标），
转录时不做任何换算，免得抄错。整张网格建完之后由
:func:`to_blender_frame` 统一转成 Blender 的 Z-up。

**顶点布局的实测依据**

``game/tests/fixtures/prop_reference.json`` 里有 Godot 侧导出的
五种图元的真实顶点数据（``capture_prop_meshes.gd`` 生成）。
本模块的每一条布局都对着那份数据校过：

==================  =========================  ========================
图元                 顶点数（S = 棱数 / 经线数）   三角面数
==================  =========================  ========================
BoxMesh              24（按面复制）              12
CylinderMesh         5S + 7                     6S
ConeMesh              5S − 1                     5S
SphereMesh            2·(R+2)·(S+1)             2·(R+1)·S
PrismMesh             20（按面复制）              8
==================  =========================  ========================
"""

from __future__ import annotations

import math

import bmesh
from mathutils import Matrix

__all__ = [
    "add_box",
    "add_cylinder",
    "add_cone",
    "add_sphere",
    "add_prism",
    "to_blender_frame",
]


def _v(bm: bmesh.types.BMesh, co: tuple, colors: dict, color: tuple) -> bmesh.types.BMVert:
    """建一个顶点并记下它的颜色。"""
    vert = bm.verts.new(co)
    colors[vert] = color
    return vert


def add_box(bm: bmesh.types.BMesh, colors: dict, size: tuple, color: tuple) -> None:
    """Godot ``BoxMesh``：8 个角点按面复制成 24 个顶点，12 个三角面，平面法线。

    ``size`` 是 Godot 的 ``Vector3(size.x, size.y, size.z)``，盒子以原点为中心。
    """
    hx, hy, hz = float(size[0]) * 0.5, float(size[1]) * 0.5, float(size[2]) * 0.5

    # 六个面，各自 4 个角（逆时针，从外侧看）。每个面用自己的顶点副本，
    # 法线才是平的——共角就变成圆角了。
    faces = [
        # +Z / -Z
        [(-hx, -hy, hz), (hx, -hy, hz), (hx, hy, hz), (-hx, hy, hz)],
        [(hx, -hy, -hz), (-hx, -hy, -hz), (-hx, hy, -hz), (hx, hy, -hz)],
        # +X / -X
        [(hx, -hy, hz), (hx, -hy, -hz), (hx, hy, -hz), (hx, hy, hz)],
        [(-hx, -hy, -hz), (-hx, -hy, hz), (-hx, hy, hz), (-hx, hy, -hz)],
        # +Y / -Y
        [(-hx, hy, hz), (hx, hy, hz), (hx, hy, -hz), (-hx, hy, -hz)],
        [(-hx, -hy, -hz), (hx, -hy, -hz), (hx, -hy, hz), (-hx, -hy, hz)],
    ]
    for corners in faces:
        verts = [_v(bm, co, colors, color) for co in corners]
        bm.faces.new((verts[0], verts[1], verts[2]))
        bm.faces.new((verts[0], verts[2], verts[3]))


def _add_frustum(
    bm: bmesh.types.BMesh,
    colors: dict,
    radius_bottom: float,
    radius_top: float,
    height: float,
    segments: int,
    color: tuple,
    rings: int,
    cap_bottom: bool,
    cap_top: bool,
) -> None:
    """柱体 / 锥体的公共部分。

    Godot 的 ``CylinderMesh``：``rings + 2`` 圈顶点，侧面 ``rings + 1`` 段，
    半径在两圈之间线性过渡。``rings = 1`` 时是三圈（顶、中、底）两段侧面。
    """
    segments = max(3, int(segments))
    rings = max(1, int(rings))
    band_count = rings + 1

    # 每一圈：segments + 1 个顶点（首尾重合，Godot 就是这么放的）
    #
    # **相位很要紧**：Godot 的圆周是 ``(x, z) = (sin θ, cos θ)``，
    # 也就是第 0 个顶点在 **+Z** 方向；用 (cos, sin) 会整体转 90°，
    # 包围盒的 X / Z 就对不上了（实测：木桶的 X / Z 互换了位置）。
    circles: list[list[bmesh.types.BMVert]] = []
    for step in range(band_count + 1):
        ratio = step / band_count
        y = height * 0.5 - height * ratio
        radius = radius_top + (radius_bottom - radius_top) * ratio
        circle: list[bmesh.types.BMVert] = []
        for index in range(segments + 1):
            angle = 2.0 * math.pi * index / segments
            circle.append(
                _v(bm, (radius * math.sin(angle), y, radius * math.cos(angle)), colors, color)
            )
        circles.append(circle)

    # 侧面：相邻两圈之间铺四边形
    for step in range(band_count):
        lower = circles[step]
        upper = circles[step + 1]
        for index in range(segments):
            bm.faces.new((lower[index], lower[index + 1], upper[index + 1]))
            bm.faces.new((lower[index], upper[index + 1], upper[index]))

    # 端面：从中心点向一圈顶点铺三角扇
    if cap_top:
        center = _v(bm, (0.0, height * 0.5, 0.0), colors, color)
        ring = circles[0]
        for index in range(segments):
            bm.faces.new((center, ring[index + 1], ring[index]))
    if cap_bottom:
        center = _v(bm, (0.0, -height * 0.5, 0.0), colors, color)
        ring = circles[-1]
        for index in range(segments):
            bm.faces.new((center, ring[index], ring[index + 1]))


def add_cylinder(
    bm: bmesh.types.BMesh,
    colors: dict,
    radius: float,
    height: float,
    segments: int,
    color: tuple,
    rings: int = 1,
) -> None:
    """Godot ``CylinderMesh``（上下半径相同）。"""
    _add_frustum(
        bm, colors, radius, radius, height, segments, color, rings,
        cap_bottom=True, cap_top=True,
    )


def add_cone(
    bm: bmesh.types.BMesh,
    colors: dict,
    radius: float,
    height: float,
    segments: int,
    color: tuple,
) -> None:
    """Godot ``CylinderMesh``（``top_radius = 0``）——锥体只有底盖。"""
    _add_frustum(
        bm, colors, radius, 0.0, height, segments, color, 1,
        cap_bottom=True, cap_top=False,
    )


def add_sphere(
    bm: bmesh.types.BMesh,
    colors: dict,
    radius: float,
    segments: int,
    color: tuple,
    rings: int = 4,
) -> None:
    """Godot ``SphereMesh``。

    纬度是 ``rings + 2`` 圈，均匀分布在 0°~180°：第 v 圈的纬度角是
    ``v · 180° / (rings + 1)``。Godot 在两极也放满一圈重合顶点，
    这里照做（渲染结果一样，但顶点布局一致，便于逐点比对）。
    """
    segments = max(3, int(segments))
    rings = max(2, int(rings))
    band_count = rings + 1

    circles: list[list[bmesh.types.BMVert]] = []
    for step in range(band_count + 1):
        angle = math.pi * step / band_count
        y = radius * math.cos(angle)
        ring_radius = radius * math.sin(angle)
        circle: list[bmesh.types.BMVert] = []
        for index in range(segments + 1):
            theta = 2.0 * math.pi * index / segments
            # 相位与 Godot 一致：(x, z) = (sin θ, cos θ)
            circle.append(
                _v(bm, (ring_radius * math.sin(theta), y, ring_radius * math.cos(theta)), colors, color)
            )
        circles.append(circle)

    for step in range(band_count):
        lower = circles[step]
        upper = circles[step + 1]
        for index in range(segments):
            # 两极那一圈顶点重合，四边形退化成三角形——只铺不重复的那一半。
            if step == 0:
                bm.faces.new((lower[index], lower[index + 1], upper[index]))
            elif step == band_count - 1:
                bm.faces.new((lower[index], upper[index + 1], upper[index]))
            else:
                bm.faces.new((lower[index], lower[index + 1], upper[index + 1]))
                bm.faces.new((lower[index], upper[index + 1], upper[index]))


def add_prism(bm: bmesh.types.BMesh, colors: dict, size: tuple, color: tuple) -> None:
    """Godot ``PrismMesh``：**顶角居中的等腰三角柱**。

    三角形的三个角是 ``(0, +y/2)``（顶角）与 ``(±x/2, -y/2)``（底角），
    沿 Z 挤出 ``±z/2``。实测自 ``game/tests/fixtures/prop_reference.json``：
    6 个不同位置、8 个三角面。

    不是直角三角形——帐篷要的是对称的等腰截面。
    """
    hx, hy, hz = float(size[0]) * 0.5, float(size[1]) * 0.5, float(size[2]) * 0.5

    # 顶点：前面三个、后面三个
    apex_front = (0.0, hy, hz)
    left_front = (-hx, -hy, hz)
    right_front = (hx, -hy, hz)
    apex_back = (0.0, hy, -hz)
    left_back = (-hx, -hy, -hz)
    right_back = (hx, -hy, -hz)

    # 两个三角端面
    for corners in (
        (apex_front, left_front, right_front),   # +Z
        (apex_back, right_back, left_back),      # -Z
    ):
        verts = [_v(bm, co, colors, color) for co in corners]
        bm.faces.new(verts)

    # 三条侧面：左斜面、右斜面、底面。绕序保证法线朝外。
    quads = (
        (left_front, apex_front, apex_back, left_back),    # 左斜面
        (apex_front, right_front, right_back, apex_back),   # 右斜面
        (right_front, left_front, left_back, right_back),  # 底面
    )
    for corners in quads:
        verts = [_v(bm, co, colors, color) for co in corners]
        bm.faces.new((verts[0], verts[1], verts[2]))
        bm.faces.new((verts[0], verts[2], verts[3]))


def to_blender_frame(bm: bmesh.types.BMesh) -> None:
    """把整张网格从 Godot 的 Y-up 转成 Blender 的 Z-up。

    转换是绕 X 轴 +90°：``(x, y, z) → (x, -z, y)``。
    行列式为 +1，是纯旋转，法线方向不需要额外翻转。

    为什么放在最后统一转：零件表是照着 ``PropKit`` 转录的（Godot 坐标），
    转录时不做任何换算，免得抄错；Blender 侧只在这里换一次。
    """
    matrix = Matrix((
        (1.0, 0.0, 0.0, 0.0),
        (0.0, 0.0, -1.0, 0.0),
        (0.0, 1.0, 0.0, 0.0),
        (0.0, 0.0, 0.0, 1.0),
    ))
    bmesh.ops.rotate(bm, verts=bm.verts, cent=(0.0, 0.0, 0.0), matrix=matrix)
    bmesh.ops.recalc_face_normals(bm, faces=bm.faces)
