"""营地实用道具的零件表：generator / barrel / crate / radio。

逐零件转录自 ``game/scripts/world/prop_kit.gd`` 的四个构造函数：

============  ================================  ======
道具键         源函数                            零件数
============  ================================  ======
``generator``  ``make_generator()``                9
``barrel``     ``make_barrel()``                   3
``crate``      ``make_supply_crate()``             6
``radio``      ``make_radio()``                    4
============  ================================  ======

约定见 ``prop_specs/__init__.py``：坐标保持 **Godot Y-up**（不做轴序换算），
颜色用「基色 × 乘系数」。这四个源函数里没有 ``lightened()`` / ``darkened()``，
所以全部零件的 ``tint`` 都是 ``(1.0, 1.0, 1.0)``。

**LOD 分配**：``lod_max`` = 该零件保留到第几级 LOD（LOD 0 最精细）。
越小的 ``lod_max`` 越早从高精度级别里消失。

* ``2``：承载主体轮廓的结构件——机体、底座、桶身、箱体、顶盖板、排气管；
* ``1``：仍读得出结构的次级细节——铁箍、箱角加固条、天线；
* ``0``：极小的表面细节——散热片、旋钮、前面板。
"""

from __future__ import annotations

from typing import Any

from . import PROP_SPECS, prop  # noqa: F401  （PROP_SPECS 供 `utility.PROP_SPECS` 访问）


def _box(
    size: tuple[float, float, float],
    pos: tuple[float, float, float],
    rot: tuple[float, float, float] = (0.0, 0.0, 0.0),
    color: tuple[float, float, float] = (1.0, 1.0, 1.0),
    tint: tuple[float, float, float] = (1.0, 1.0, 1.0),
    lod_max: int = 2,
    scale: tuple[float, float, float] = (1.0, 1.0, 1.0),
) -> dict[str, Any]:
    """一个盒子零件。对应 ``PropKit._box(size, xform, color)``。"""
    return {
        "shape": "box",
        "size": size,
        "pos": pos,
        "rot": rot,
        "scale": scale,
        "color": color,
        "tint": tint,
        "lod_max": lod_max,
    }


def _cylinder(
    radius: float,
    height: float,
    pos: tuple[float, float, float],
    rot: tuple[float, float, float] = (0.0, 0.0, 0.0),
    color: tuple[float, float, float] = (1.0, 1.0, 1.0),
    segments: int = 10,
    tint: tuple[float, float, float] = (1.0, 1.0, 1.0),
    lod_max: int = 2,
    scale: tuple[float, float, float] = (1.0, 1.0, 1.0),
) -> dict[str, Any]:
    """一个圆柱零件。对应 ``PropKit._cylinder(radius, height, xform, color, segments)``。"""
    return {
        "shape": "cylinder",
        "radius": radius,
        "height": height,
        "segments": segments,
        "pos": pos,
        "rot": rot,
        "scale": scale,
        "color": color,
        "tint": tint,
        "lod_max": lod_max,
    }


# ------------------------------------------------------------------ generator

_BODY = (0.32, 0.34, 0.36)
_DARK = (0.2, 0.21, 0.23)
_STACK = (0.3, 0.3, 0.31)

#: 散热片：源函数 ``for i in 5:`` 展开，x = -0.6 + i * 0.14。
_GENERATOR_FINS = (-0.6, -0.46, -0.32, -0.18, -0.04)

_GENERATOR_PARTS: list[dict[str, Any]] = [
    # 机体
    _box((1.5, 0.9, 1.0), (0.0, 0.45, 0.0), color=_BODY, lod_max=2),
    # 侧面的排气管（绕 Z 转 90°，躺平）
    _cylinder(0.34, 1.0, (0.45, 0.9, 0.0), rot=(0.0, 0.0, 90.0), color=_DARK, segments=10, lod_max=2),
    # 竖直烟囱
    _cylinder(0.11, 0.8, (-0.5, 1.25, -0.3), color=_STACK, segments=8, lod_max=2),
    # 散热片 ×5
    *[_box((0.06, 0.6, 1.02), (x, 0.5, 0.0), color=_DARK, lod_max=0) for x in _GENERATOR_FINS],
    # 底座
    _box((1.7, 0.12, 1.2), (0.0, 0.06, 0.0), color=_DARK, lod_max=2),
]

prop(
    "generator",
    (0.0, 1.65),
    _GENERATOR_PARTS,
    max_lod=2,
    note="发电机：机体 + 侧排气筒 + 竖直烟囱 + 5 片散热片 + 底座",
)


# ------------------------------------------------------------------ barrel

_WOOD = (0.4, 0.3, 0.2)
_BAND = (0.24, 0.23, 0.21)

_BARREL_PARTS: list[dict[str, Any]] = [
    # 桶身
    _cylinder(0.34, 0.88, (0.0, 0.44, 0.0), color=_WOOD, segments=10, lod_max=2),
    # 下铁箍
    _cylinder(0.36, 0.07, (0.0, 0.2, 0.0), color=_BAND, segments=10, lod_max=1),
    # 上铁箍
    _cylinder(0.36, 0.07, (0.0, 0.68, 0.0), color=_BAND, segments=10, lod_max=1),
]

prop(
    "barrel",
    (0.0, 0.9),
    _BARREL_PARTS,
    max_lod=2,
    note="木桶：桶身 + 两道铁箍",
)


# ------------------------------------------------------------------ crate

_CRATE_WOOD = (0.45, 0.34, 0.22)
_CRATE_EDGE = (0.33, 0.24, 0.16)

#: 四条竖向加固条：源函数 ``for sx in [-1, 1]: for sz in [-1, 1]:`` 展开。
_CRATE_STRAPS = (
    (-0.36, 0.31, -0.36),
    (-0.36, 0.31, 0.36),
    (0.36, 0.31, -0.36),
    (0.36, 0.31, 0.36),
)

_CRATE_PARTS: list[dict[str, Any]] = [
    # 箱体
    _box((0.78, 0.62, 0.78), (0.0, 0.31, 0.0), color=_CRATE_WOOD, lod_max=2),
    # 四条竖向加固条
    *[_box((0.1, 0.66, 0.1), pos, color=_CRATE_EDGE, lod_max=1) for pos in _CRATE_STRAPS],
    # 顶盖板
    _box((0.84, 0.08, 0.84), (0.0, 0.63, 0.0), color=_CRATE_EDGE, lod_max=2),
]

prop(
    "crate",
    (0.0, 0.7),
    _CRATE_PARTS,
    max_lod=2,
    note="物资箱：木条拼接箱体 + 4 条竖向加固条 + 顶盖板",
)


# ------------------------------------------------------------------ radio

_SHELL = (0.3, 0.28, 0.24)
_METAL = (0.5, 0.48, 0.42)
_KNOB = (0.6, 0.5, 0.3)
_PANEL = (0.14, 0.16, 0.15)

_RADIO_PARTS: list[dict[str, Any]] = [
    # 机体
    _box((0.58, 0.38, 0.4), (0.0, 0.19, 0.0), color=_SHELL, lod_max=2),
    # 天线（绕 Z 倾 14°）
    _cylinder(0.015, 0.8, (0.24, 0.74, -0.1), rot=(0.0, 0.0, 14.0), color=_METAL, segments=5, lod_max=1),
    # 旋钮（绕 X 转 90°，贴在前面）
    _cylinder(0.07, 0.04, (-0.16, 0.2, 0.21), rot=(90.0, 0.0, 0.0), color=_KNOB, segments=10, lod_max=0),
    # 前面板
    _box((0.3, 0.16, 0.03), (0.08, 0.24, 0.21), color=_PANEL, lod_max=0),
]

prop(
    "radio",
    (0.0, 1.15),
    _RADIO_PARTS,
    max_lod=2,
    note="营地无线电：机体 + 倾斜天线 + 旋钮 + 前面板",
)
