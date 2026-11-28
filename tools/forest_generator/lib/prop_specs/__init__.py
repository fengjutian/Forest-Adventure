"""道具零件表：§4.1 的 16 个道具键的**声明式**几何描述。

**为什么要用零件表而不是直接写 Blender 建模函数**

运行时的道具网格来自 `game/scripts/world/prop_kit.gd` 的程序化构造
（`make_cabin()` / `make_tent()` / …）。管线接管生产时，**几何必须一模一样**——
营地的木屋是手工调过的，管线一接管就走形，等于把用户调好的画面改坏。

所以这里不重新设计道具，而是把 `PropKit` 的构造**逐零件转录**成数据：
每个零件是什么图元、多大、放在哪、什么颜色。Blender 侧照着摆一遍，
得到的网格与 `PropKit` 的逐顶点一致（见 `tests/test_prop_parity.py`）。

**零件的字段**

============  ==========================================================
字段           含义
============  ==========================================================
``shape``     ``box`` / ``cylinder`` / ``cone`` / ``sphere`` / ``prism``
``size``      ``box`` / ``prism`` 的尺寸 (x, y, z)，对应 Godot 的 ``Vector3``
``radius``    ``cylinder`` / ``cone`` 的半径
``height``    ``cylinder`` / ``cone`` 的高
``segments``  ``cylinder`` / ``cone`` 的棱数；``sphere`` 的经线数
``rings``     ``sphere`` 的纬线带数（Godot 的 ``rings``）
``pos``       位置 (x, y, z)，**Godot 坐标系（Y 向上）**
``rot``       欧拉角 (rx, ry, rz)，单位度，Godot 的旋转顺序
``scale``     缩放 (x, y, z)
``color``     基色 (r, g, b)
``tint``      乘系数 (r, g, b)，默认 (1, 1, 1)
``lod_max``   保留到第几级 LOD；默认该道具的最大 LOD
============  ==========================================================

**两条约定**

1. **坐标用 Godot 的 Y-up**，跟 `PropKit` 一致，转录时不用换算；
   Blender 侧在最后统一转成 Z-up（`blender/props.py` 里的 `_to_blender_frame`）。
2. **颜色用乘系数**，不用 ``Color.lightened()``——``lightened()`` 是往白色混，
   混完饱和度被冲掉。`PropKit` 里那些 ``lightened()`` / ``darkened()``
   在这里被**预先折算成逐通道乘系数**，结果与原版逐位相同。

**LOD 怎么减**

零件表按 LOD 递减：``lod_max`` 小的零件在更高级的 LOD 里消失，
图元的棱数也随 LOD 收缩（见 ``blender/props.py`` 的 ``_LOD_SEGMENT_SCALE``）。
"""

from __future__ import annotations

from typing import Any

#: 零件表注册表：道具键 → 道具描述。
#: 由本包的三个子模块填充（buildings / campsite / utility）。
PROP_SPECS: dict[str, dict[str, Any]] = {}


def prop(
    key: str,
    height_range: tuple[float, float],
    parts: list[dict[str, Any]],
    max_lod: int = 1,
    note: str = "",
) -> dict[str, Any]:
    """登记一个道具。

    ``max_lod`` 是这个道具**最多**有几级 LOD——SceneSpec 的 ``lods`` 段说了算，
    这里只是给零件表的 ``lod_max`` 兜底。
    """
    spec = {
        "key": key,
        "height_range": height_range,
        "max_lod": max_lod,
        "parts": parts,
    }
    if note:
        spec["note"] = note
    PROP_SPECS[key] = spec
    return spec


def load_all() -> dict[str, dict[str, Any]]:
    """返回完整注册表（子模块在导入时已把自己登记进来）。"""
    return PROP_SPECS


# 导入三个子模块即完成登记。放在文件末尾：子模块要 `from . import prop`，
# 那些名字必须已经定义好。
from . import buildings, campsite, utility  # noqa: E402,F401  （导入即注册）

__all__ = ["PROP_SPECS", "prop", "load_all"]
