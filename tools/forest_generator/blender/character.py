"""Blender 侧的程序化角色：低模人形 + 骨架 + 动作，导出 GLB。

建模约定（与运行时一致）：

- **朝 +Y**。glTF 导出把 Blender 的 Z-up 转成 Y-up：``(x, y, z) → (x, z, -y)``，
  所以 Blender 的 +Y 才是 Godot 的 -Z（角色正面）。鼻子、靴尖、弓都朝 +Y，
  箭袋和斗篷在 -Y（背后）。
- **低模而不是盒子**：四肢与躯干用椭圆截面**放样**（逐段收窄），
  头用一级细分二十面体，肩甲/靴子/口袋用**倒角盒**，斗篷是一张带弧度的
  网格面（侧边向前包、下摆向后飘）。目标是 1–2k 三角面。
- **刚性权重**：每个部件整体绑一根骨骼（weight 1.0）。灰盒风格不需要平滑蒙皮，
  刚性权重确定、可复现，也不会出现自动权重在薄部件上「热扩散失败」。
- **不使用 Blender 随机数**：形态完全由本文件的常量决定，同版本重跑逐字节一致。
- 四个材质槽（布料 / 皮革 / 皮肤 / 金属），顺序固定；运行时按槽位换上自己的材质。

顶点色
------
顶点色在运行时是 **albedo**（``vertex_color_use_as_albedo``），不是光照。
所以逐顶点烘焙的只有「跟太阳无关」的东西：高度渐变、部位微调、凹陷、朝向、磨损。
**不能**把方向光烘进去——游戏里太阳会走，烘死的方向光换个时辰就是错的。

用法：
    blender --background --factory-startup --python character.py -- <输出.glb>
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

import bmesh
import bpy
from mathutils import Euler, Vector

# 四个材质槽的固定顺序（运行时按槽位换上自己的材质）
MATERIALS = ("cloth", "leather", "skin", "metal")
CLOTH, LEATHER, SKIN, METAL = 0, 1, 2, 3

#: 动作按 24 fps 烘焙，支撑期时长要按它换算
FPS = 24

#: 每个材质槽的**基础**色。逐顶点还会再乘一层（见 `_shade`）。
#:
#: 布料压得比直觉深：角色在阳光下正面会被主光打亮，基色太浅就会白掉，
#: 斗篷从后面看是橄榄绿、从前面看却是一片灰白——那是打光，不是布的颜色。
BASE_COLORS = {
    CLOTH: (0.140, 0.158, 0.102),
    LEATHER: (0.115, 0.082, 0.055),
    SKIN: (0.38, 0.29, 0.24),
    METAL: (0.34, 0.32, 0.29),
}

#: 假 AO 的高度区间（米）：脚踝 → 胸口。
AO_BOTTOM = 0.05
AO_TOP = 1.45
#: 高度渐变对明暗的影响：脚踝处压到 62%，胸口以上提到 106%。
AO_LOW = 0.62
AO_HIGH = 1.06

#: 朝上的面（接天光、沾浮尘）比侧向的面亮多少。
FACING_GAIN = 0.10

#: 部件级微调：同样的布料，兜帽待在头的阴影里要压暗，靴子沾泥要发灰。
#: 键是去掉 `_l` / `_r` 后缀后的部件名。
PART_TINT = {
    "hood": (0.84, 0.86, 0.82),
    "cloak": (0.90, 0.92, 0.88),
    "boot": (0.66, 0.64, 0.62),
    "boot_cuff": (0.74, 0.72, 0.68),
    "pauldron": (1.06, 1.02, 0.96),
    "belt": (0.88, 0.86, 0.84),
    "quiver": (0.92, 0.90, 0.86),
    "fletching": (1.55, 1.44, 1.12),
    "head": (0.94, 0.92, 0.90),
    "hand": (0.96, 0.93, 0.91),
    # 眼睛：几乎全黑。没有它，脸就是一块贴着兜帽的粉色多边形。
    "eyes": (0.16, 0.15, 0.15),
}

#: 凹陷区（球心、半径、压暗强度）：藏在里面的地方要暗，不能跟外表面一样亮。
#:
#: 只对列在这里的部件生效——头也在同一个球里，不点名的话脸会被一起压黑。
PART_CAVITIES = {
    "hood": (((0.0, 0.03, 1.565), 0.125, 0.40),),
    # 脸在兜帽的阴影里：不然太阳一照，脸就是全角色最亮的一块。
    "head": (((0.0, 0.03, 1.565), 0.135, 0.50),),
}

#: 磨损点（球心、半径）：皮革与金属在磨得到的地方会发白。
WEAR_POINTS = (
    ((-0.205, 0.0, 1.452), 0.080),    # 左肩甲上缘
    ((0.085, 0.150, 0.100), 0.080),    # 左靴尖
    ((-0.085, 0.150, 0.100), 0.080),   # 右靴尖
    ((0.0, 0.120, 1.030), 0.060),      # 腰带扣
    ((0.185, -0.150, 1.395), 0.060),   # 箭袋口
)


def _argv() -> list[str]:
    if "--" in sys.argv:
        return sys.argv[sys.argv.index("--") + 1 :]
    return []


def _clear_scene() -> None:
    for obj in list(bpy.data.objects):
        bpy.data.objects.remove(obj, do_unlink=True)
    for mesh in list(bpy.data.meshes):
        bpy.data.meshes.remove(mesh)


def _material_slots() -> list[bpy.types.Material]:
    """四个材质槽。基础色直接取 ``BASE_COLORS``，避免两处各写一份。"""
    roughness = {"cloth": 0.95, "leather": 0.55, "skin": 0.72, "metal": 0.35}
    materials = []
    for name in MATERIALS:
        material = bpy.data.materials.new(name=f"char_{name}")
        material.use_nodes = True
        bsdf = material.node_tree.nodes.get("Principled BSDF")
        if bsdf is not None:
            r, g, b = BASE_COLORS[MATERIALS.index(name)]
            bsdf.inputs["Base Color"].default_value = (r, g, b, 1.0)
            bsdf.inputs["Roughness"].default_value = roughness[name]
        materials.append(material)
    return materials


# ------------------------------------------------------------------ 几何工具


def _recalc(bm: bmesh.types.BMesh) -> None:
    bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))


def _limb_weights(self_bone: str, parent: str | None, child: str | None,
                  z_top: float, z_bottom: float, blend: float = 0.055):
    """给沿 Z 轴延伸的肢体算「两骨混合」权重。

    靠近上端（肩 / 髋）混入 parent，靠近下端（肘 / 踝）混入 child，
    中间段完全属于自己。混合上限 0.45——留一半以上给本骨，
    否则整条上臂会跟着前臂一起甩。

    这是软蒙皮的最小实现：没有自动权重、没有热扩散，
    权重只由顶点高度决定，确定且可复现。
    """
    span = max(z_top - z_bottom, 1e-5)

    def weights(co: Vector3) -> dict:
        if parent is not None and co.z > z_top - blend:
            k = 0.45 * min(1.0, (co.z - (z_top - blend)) / blend)
            result = {self_bone: 1.0 - k, parent: k}
        elif child is not None and co.z < z_bottom + blend:
            k = 0.45 * min(1.0, ((z_bottom + blend) - co.z) / blend)
            result = {self_bone: 1.0 - k, child: k}
        else:
            result = {self_bone: 1.0}
        total = sum(result.values())
        return {name: weight / total for name, weight in result.items() if weight > 1e-4}

    _ = span
    return weights


def _ring(bm: bmesh.types.BMesh, z: float, rx: float, ry: float,
          cx: float, cy: float, segments: int) -> list:
    """椭圆截面的一圈顶点。"""
    verts = []
    for i in range(segments):
        angle = 2.0 * math.pi * i / segments
        verts.append(bm.verts.new((
            cx + rx * math.cos(angle),
            cy + ry * math.sin(angle),
            z,
        )))
    return verts


def _loft(bm: bmesh.types.BMesh, rings: list, segments: int,
          cap_bottom: bool = True, cap_top: bool = True) -> None:
    """把若干 (z, rx, ry, cx, cy) 截面放样成实体。

    四肢、脖颈、箭袋都用这个：每段截面可以单独收窄 / 偏移，
    于是肩膀到手腕、髋到脚踝是渐进过渡，而不是一截一截的方块。
    """
    layers = [_ring(bm, *ring, segments) for ring in rings]
    _loft_rings(bm, layers, cap_bottom, cap_top)


def _loft_rings(bm: bmesh.types.BMesh, layers: list,
                cap_bottom: bool = True, cap_top: bool = True) -> None:
    """把**已经算好的**截面环放样成实体。

    截面形状不受 (z, rx, ry) 限制时用它：兜帽的每圈形状都不一样
    （前脸内收的深度随高度变化），没法用统一的椭圆参数表达。
    """
    for lower, upper in zip(layers, layers[1:]):
        for i in range(len(lower)):
            j = (i + 1) % len(lower)
            bm.faces.new((lower[i], lower[j], upper[j], upper[i]))
    if cap_bottom:
        bm.faces.new(list(reversed(layers[0])))
    if cap_top:
        bm.faces.new(layers[-1])
    _recalc(bm)


def _beveled_box(bm: bmesh.types.BMesh, size: tuple, center: tuple,
                 bevel: float = 0.012, segments: int = 2,
                 rotation: tuple | None = None) -> None:
    """倒角盒：肩甲、靴子、口袋这类「方但边缘要软」的部件。

    ``rotation`` 是绕自身中心的欧拉角（弧度），用来摆斜着的部件。
    """
    result = bmesh.ops.create_cube(bm, size=1.0)
    verts = result["verts"]
    for vert in verts:
        vert.co.x *= size[0]
        vert.co.y *= size[1]
        vert.co.z *= size[2]
    if rotation is not None:
        matrix = Euler(rotation, "XYZ").to_matrix()
        for vert in verts:
            vert.co = matrix @ vert.co
    bmesh.ops.translate(bm, verts=verts, vec=Vector(center))

    if bevel > 0.0:
        edges = [edge for edge in bm.edges if all(vert in verts for vert in edge.verts)]
        bmesh.ops.bevel(
            bm, geom=edges, offset=bevel, segments=segments, affect="EDGES",
        )
    _recalc(bm)


def _ico_sphere(bm: bmesh.types.BMesh, radius: float, center: tuple,
                scale: tuple = (1.0, 1.0, 1.0), subdivisions: int = 1) -> None:
    result = bmesh.ops.create_icosphere(bm, subdivisions=subdivisions, radius=radius)
    verts = result["verts"]
    for vert in verts:
        vert.co.x *= scale[0]
        vert.co.y *= scale[1]
        vert.co.z *= scale[2]
    bmesh.ops.translate(bm, verts=verts, vec=Vector(center))
    _recalc(bm)


def _torus(bm: bmesh.types.BMesh, major_radius: float, minor_radius: float,
           center: tuple, major_segments: int = 12,
           minor_segments: int = 6) -> None:
    """圆环：箭袋口的金属箍、皮带环这类「圈」。

    环面朝上（法线沿 +Z），中心在 ``center``。
    """
    cx, cy, cz = center
    grid = []
    for i in range(major_segments):
        angle = 2.0 * math.pi * i / major_segments
        ring = []
        for j in range(minor_segments):
            tube = 2.0 * math.pi * j / minor_segments
            radius = major_radius + minor_radius * math.cos(tube)
            ring.append(bm.verts.new((
                cx + radius * math.cos(angle),
                cy + radius * math.sin(angle),
                cz + minor_radius * math.sin(tube),
            )))
        grid.append(ring)

    for i in range(major_segments):
        nxt = (i + 1) % major_segments
        for j in range(minor_segments):
            k = (j + 1) % minor_segments
            bm.faces.new((grid[i][j], grid[i][k], grid[nxt][k], grid[nxt][j]))
    _recalc(bm)


def _ribbon(bm: bmesh.types.BMesh, frames: list, width: float, thickness: float) -> None:
    """沿一串 (位置, 外法线) 铺一条带子（肩带 / 斜挎带）。

    带宽方向取「外法线 × 切线」，厚度沿外法线偏移，所以带子是**贴着**
    身体表面走的，不会一头穿进身体、一头飘在外面。

    显式建上下两层与两条侧边，不用 ``solidify``：它内部的顶点顺序不稳定，
    同一份输入重跑会得到不同的二进制。
    """
    outer_left: list = []
    outer_right: list = []
    inner_left: list = []
    inner_right: list = []

    points = [Vector(point) for point, _ in frames]
    for index, (_, normal) in enumerate(frames):
        if index == 0:
            tangent = points[1] - points[0]
        elif index == len(frames) - 1:
            tangent = points[-1] - points[-2]
        else:
            tangent = points[index + 1] - points[index - 1]
        tangent = tangent.normalized()
        outward = Vector(normal).normalized()
        side = outward.cross(tangent)
        if side.length < 1e-5:
            side = Vector((1.0, 0.0, 0.0))
        side.normalize()

        center = points[index]
        left = center - side * (width * 0.5)
        right = center + side * (width * 0.5)
        inner_left.append(bm.verts.new(left))
        inner_right.append(bm.verts.new(right))
        outer_left.append(bm.verts.new(left + outward * thickness))
        outer_right.append(bm.verts.new(right + outward * thickness))

    for index in range(len(frames) - 1):
        bm.faces.new((outer_left[index], outer_right[index],
                      outer_right[index + 1], outer_left[index + 1]))
        bm.faces.new((inner_left[index], inner_left[index + 1],
                      inner_right[index + 1], inner_right[index]))
        bm.faces.new((outer_left[index], outer_left[index + 1],
                      inner_left[index + 1], inner_left[index]))
        bm.faces.new((outer_right[index], inner_right[index],
                      inner_right[index + 1], outer_right[index + 1]))
    _recalc(bm)


# ------------------------------------------------------------------ 顶点色

def _part_tint(part: str) -> tuple:
    """部件微调：去掉 `_l` / `_r` 后缀后查表，查不到就是中性。"""
    key = part
    if key.endswith("_l") or key.endswith("_r"):
        key = key[:-2]
    return PART_TINT.get(key, (1.0, 1.0, 1.0))


def _wear_amount(co: Vector, normal: Vector) -> float:
    """顶点离磨损点越近、朝上越多，就越「磨得亮」。"""
    amount = 0.0
    for center, radius in WEAR_POINTS:
        distance = (co - Vector(center)).length
        if distance < radius:
            falloff = 1.0 - distance / radius
            amount = max(amount, falloff * falloff)
    # 侧向的面也磨得到，只是比朝上的面轻
    return amount * (0.35 + 0.65 * max(0.0, normal.z))


def _cavity_amount(part: str, co: Vector) -> float:
    """顶点落进凹陷区时该压暗多少（0 = 不压）。"""
    amount = 0.0
    for center, radius, strength in PART_CAVITIES.get(part, ()):
        distance = (co - Vector(center)).length
        if distance < radius:
            falloff = 1.0 - distance / radius
            amount = max(amount, falloff * strength)
    return amount


def _shade(co: Vector, normal: Vector, material_index: int, part: str) -> tuple:
    """算一个顶点的 albedo。

    五层叠加，每层都有理由：

    1. **高度渐变**（假 AO）：脚踝附近压暗、胸口以上提亮。低模角色没有
       自阴影，全靠这一层把体积读出来。
    2. **部位微调**：兜帽在头的阴影里、靴子沾泥、箭羽偏亮。
    3. **凹陷**：藏进兜帽开口里的面要暗。
    4. **朝上提亮**：朝上的面接天光、沾浮尘。
    5. **磨损**：皮革 / 金属在磨得到的地方发白。

    **不能**在这里烘方向光：游戏里太阳会走，烘死的方向光换个时辰就是错的。
    """
    base = BASE_COLORS[material_index]
    tint = _part_tint(part)
    r = base[0] * tint[0]
    g = base[1] * tint[1]
    b = base[2] * tint[2]

    height = (co.z - AO_BOTTOM) / (AO_TOP - AO_BOTTOM)
    height = max(0.0, min(1.0, height))
    smooth = height * height * (3.0 - 2.0 * height)
    ao = AO_LOW + (AO_HIGH - AO_LOW) * smooth
    r *= ao
    g *= ao
    b *= ao

    facing = 1.0 + FACING_GAIN * normal.z
    r *= facing
    g *= facing
    b *= facing

    cavity = _cavity_amount(part, co)
    if cavity > 0.0:
        r *= 1.0 - cavity
        g *= 1.0 - cavity
        b *= 1.0 - cavity

    if material_index in (LEATHER, METAL):
        wear = _wear_amount(co, normal)
        if wear > 0.0:
            r = min(1.0, r + 0.18 * wear)
            g = min(1.0, g + 0.17 * wear)
            b = min(1.0, b + 0.14 * wear)

    return (r, g, b, 1.0)


# ------------------------------------------------------------------ 部件


def build_hips(bm: bmesh.types.BMesh) -> None:
    _loft(bm, [
        (0.86, 0.145, 0.100, 0.0, 0.0),
        (0.95, 0.160, 0.110, 0.0, 0.0),
        (1.06, 0.150, 0.102, 0.0, 0.0),
    ], 8)


def build_spine(bm: bmesh.types.BMesh) -> None:
    _loft(bm, [
        (1.04, 0.148, 0.100, 0.0, 0.0),
        (1.16, 0.152, 0.098, 0.0, 0.0),
        (1.29, 0.175, 0.108, 0.0, 0.0),
    ], 8)


def build_chest(bm: bmesh.types.BMesh) -> None:
    """胸 + 肩：上宽下窄，肩部用一个椭圆截面收圆，而不是一块横板。"""
    _loft(bm, [
        (1.26, 0.175, 0.108, 0.0, 0.0),
        (1.34, 0.195, 0.115, 0.0, 0.0),
        (1.40, 0.205, 0.110, 0.0, 0.0),
        (1.44, 0.150, 0.092, 0.0, 0.0),
    ], 8)


def build_neck(bm: bmesh.types.BMesh) -> None:
    _loft(bm, [
        (1.42, 0.052, 0.050, 0.0, 0.02),
        (1.50, 0.058, 0.055, 0.0, 0.02),
    ], 6)


def build_head(bm: bmesh.types.BMesh) -> None:
    """头：二级细分二十面体 + 一个鼻子 + 一对眼睛。

    头缩到 17.6 × 18.8 × 21 cm（原来 19 × 20 × 22.4），不然兜帽套不上，
    头从布壳里鼓出来像塞了个球。

    **二级细分是必须的**：一级细分的面有 9 cm 大，从兜帽口露出来的那一小块
    脸就是**一整块平面**——看着像有人把一张粉色的纸片贴在兜帽上。

    鼻子也不能省：没有鼻子，脸从侧面看就是一颗蛋。
    """
    _ico_sphere(bm, 1.0, (0.0, 0.022, 1.565), (0.088, 0.094, 0.105), subdivisions=2)
    _beveled_box(bm, (0.020, 0.028, 0.024), (0.0, 0.104, 1.548), 0.007, 1)


def build_eyes(bm: bmesh.types.BMesh) -> None:
    """两只眼睛：深色的小方块，贴在脸正面。

    眼睛不是装饰，是**让脸读得出来**的东西。脸若只是球面露出来，
    看过去就是一团肉色；两点深色一落，才知道那是张脸。
    """
    for side in (-1.0, 1.0):
        _beveled_box(bm, (0.020, 0.018, 0.013), (side * 0.031, 0.098, 1.586), 0.004, 1)


#: 兜帽的截面：(z, 横向半径, 纵向半径, 中心 y, 前脸内收深度)。
#:
#: 兜帽是一个**封闭实体**，前脸靠「内收」挖开：正前方的顶点往 -Y 退，
#: 头就从开口里探出来。比「挖洞 + 封边」省事得多，也不会出现看穿兜帽的情况
#: （封闭实体没有背面，穿过去只会看到背面被剔除后的空洞）。
#:
#: 内收深度是调出来的：内收不够，头埋在里面看不见；内收过头，兜帽的
#: 边缘会滑到脸颊下面把嘴也盖住。现在的值让开口落在鼻梁到额头之间，
#: 大约 10 cm 高——再宽就变成「一块贴着兜帽的粉色多边形」了。
HOOD_SECTIONS = (
    (1.415, 0.090, 0.086, 0.004, 0.000),
    (1.470, 0.112, 0.106, 0.004, 0.000),
    (1.525, 0.122, 0.114, 0.008, 0.006),
    (1.580, 0.124, 0.116, 0.008, 0.030),
    (1.635, 0.116, 0.110, 0.006, 0.030),
    (1.680, 0.086, 0.082, 0.004, 0.010),
)


def build_hood(bm: bmesh.types.BMesh) -> None:
    """兜帽：前脸内收的球壳。

    之前是两个倒角盒——从背后看过去，头上顶着一个立方体。
    """
    segments = 12
    layers = []
    for z, rx, ry, cy, pull in HOOD_SECTIONS:
        ring = []
        for i in range(segments):
            angle = 2.0 * math.pi * i / segments
            x = rx * math.sin(angle)
            front = max(0.0, math.cos(angle))
            y = cy + ry * math.cos(angle) - pull * (front ** 1.6)
            ring.append(bm.verts.new((x, y, z)))
        layers.append(ring)
    _loft_rings(bm, layers)


def build_pauldron(bm: bmesh.types.BMesh) -> None:
    """左肩甲：半个压扁的球壳，罩在肩关节上。"""
    _ico_sphere(bm, 1.0, (-0.205, 0.0, 1.405), (0.085, 0.10, 0.075), subdivisions=1)


def build_upper_arm(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.245
    _loft(bm, [
        (1.38, 0.050, 0.058, x, 0.0),
        (1.30, 0.048, 0.055, x, 0.0),
        (1.20, 0.045, 0.052, x, 0.0),
        (1.11, 0.040, 0.046, x, 0.0),
    ], 6)


def build_forearm(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.245
    _loft(bm, [
        (1.11, 0.042, 0.047, x, 0.005),
        (1.04, 0.040, 0.044, x, 0.008),
        (0.95, 0.036, 0.041, x, 0.01),
        (0.86, 0.032, 0.036, x, 0.012),
    ], 6)


def build_bracer(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.245
    _loft(bm, [
        (1.03, 0.050, 0.055, x, 0.008),
        (0.90, 0.046, 0.051, x, 0.012),
    ], 6)


def build_hand(bm: bmesh.types.BMesh, side: float) -> None:
    _beveled_box(bm, (0.070, 0.085, 0.085), (side * 0.245, 0.02, 0.80), 0.02, 2)


def build_thigh(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.085
    _loft(bm, [
        (0.95, 0.082, 0.095, x, 0.0),
        (0.82, 0.076, 0.088, x, 0.0),
        (0.68, 0.066, 0.078, x, 0.005),
        (0.53, 0.058, 0.068, x, 0.01),
    ], 6)


def build_shin(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.085
    _loft(bm, [
        (0.53, 0.058, 0.068, x, 0.01),
        (0.44, 0.054, 0.063, x, 0.015),
        (0.32, 0.048, 0.056, x, 0.02),
        (0.18, 0.043, 0.050, x, 0.025),
    ], 6)


def build_boot_cuff(bm: bmesh.types.BMesh, side: float) -> None:
    x = side * 0.085
    _loft(bm, [
        (0.26, 0.072, 0.080, x, 0.02),
        (0.18, 0.068, 0.076, x, 0.025),
    ], 6)


def build_boot(bm: bmesh.types.BMesh, side: float) -> None:
    """靴子：后跟窄、前掌长，用一个带倒角的扁盒表现鞋头朝 +Y。"""
    _beveled_box(bm, (0.135, 0.245, 0.115), (side * 0.085, 0.055, 0.07), 0.025, 2)


def build_belt(bm: bmesh.types.BMesh) -> None:
    _loft(bm, [
        (1.005, 0.158, 0.108, 0.0, 0.0),
        (1.055, 0.160, 0.110, 0.0, 0.0),
    ], 8, cap_bottom=False, cap_top=False)


def build_buckle(bm: bmesh.types.BMesh) -> None:
    """腰带扣：正面一个金属方扣。

    金属槽存在的理由之一：皮革和布料在高光上分不开，
    身上得有一处真正反光的东西，轮廓才立得住。
    """
    _beveled_box(bm, (0.046, 0.020, 0.038), (0.0, 0.112, 1.030), 0.006, 1)


def build_pouch(bm: bmesh.types.BMesh) -> None:
    """腰侧小袋：袋身 + 一片盖住袋口的翻盖。"""
    _beveled_box(bm, (0.085, 0.065, 0.095), (0.135, 0.115, 1.005), 0.018, 2)
    _beveled_box(bm, (0.089, 0.070, 0.030), (0.135, 0.112, 1.062), 0.010, 1)


def build_strap(bm: bmesh.types.BMesh) -> None:
    """箭袋肩带：从箭袋上口翻过右肩，斜到胸前。

    肩带是从背后唯一看得见的装饰件，箭袋本身在斗篷右边探出来一截，
    没有带子的话它像是浮在背上的。
    """
    frames = [
        ((0.183, -0.120, 1.370), (0.12, -0.20, 0.97)),
        ((0.212, -0.055, 1.428), (0.40, -0.12, 0.91)),
        ((0.205, 0.040, 1.402), (0.42, 0.34, 0.84)),
        ((0.160, 0.092, 1.290), (0.22, 0.86, 0.46)),
        ((0.115, 0.104, 1.135), (0.10, 0.96, 0.26)),
    ]
    _ribbon(bm, frames, 0.052, 0.011)


#: 斗篷的竖褶数量，以及每一列下摆的高度差（米）。
#:
#: 褶子数取 4，配合 9 列的采样刚好在峰和谷上各落一个点（余弦每周期采 3 点）。
CLOAK_FOLDS = 4
CLOAK_HEM_RAG = (0.000, 0.034, 0.010, 0.046, 0.018, 0.038, 0.006, 0.028, 0.000)


def build_cloak(bm: bmesh.types.BMesh) -> None:
    """斗篷：带竖褶和参差下摆的斗篷。

    之前是一张平板：从背后看过去是一块挡板，把整个身体都遮住了，
    正面看过去也没有任何布料的下垂感。现在上身收窄（贴着肩），
    下摆张开，竖褶越往下越深，下摆边缘还参差不齐。

    不用 ``bmesh.ops.solidify``：它内部的顶点顺序不稳定，同一份输入重跑
    会得到不同的二进制（JSON 相同、buffer 不同），破坏管线的逐字节复现。
    这里显式建内外两层并封边，顺序完全由循环决定。
    """
    cols, rows = 9, 7
    thickness = 0.020
    outer = []
    inner = []
    for row in range(rows):
        t = row / (rows - 1)
        z = 1.42 - t * 0.72
        # 上身贴着肩（半宽 0.185 ≈ 肩宽的一半），下摆只张开到 0.28。
        # 张得更开就成了「铃铛」：手臂全被遮住，剪影也读不出人。
        half = 0.185 + 0.095 * t
        back = 0.130 + 0.075 * t * t
        for col in range(cols):
            u = col / (cols - 1) - 0.5
            # 竖褶：上身几乎是平的，越往下越深
            fold = math.cos(2.0 * math.pi * CLOAK_FOLDS * (col / (cols - 1)))
            amp = 0.042 * t * t
            x = u * 2.0 * half * (1.0 + 0.05 * fold)
            # 侧边再往 -Y 包一点，避免从斜后方看像一块平板
            y = -(back + 0.20 * u * u) + amp * fold
            # 下摆参差：只有靠近下摆的地方才生效
            z_col = z + CLOAK_HEM_RAG[col] * (t ** 4)
            outer.append(bm.verts.new((x, y, z_col)))
            inner.append(bm.verts.new((x, y + thickness, z_col)))

    def idx(row: int, col: int) -> int:
        return row * cols + col

    for row in range(rows - 1):
        for col in range(cols - 1):
            a, b = idx(row, col), idx(row, col + 1)
            c, d = idx(row + 1, col + 1), idx(row + 1, col)
            bm.faces.new((outer[a], outer[b], outer[c], outer[d]))
            bm.faces.new((inner[a], inner[b], inner[c], inner[d]))

    # 四条边封口
    last_row = rows - 1
    last_col = cols - 1
    for col in range(cols - 1):
        bm.faces.new((outer[idx(0, col)], outer[idx(0, col + 1)],
                      inner[idx(0, col + 1)], inner[idx(0, col)]))
        bm.faces.new((outer[idx(last_row, col)], outer[idx(last_row, col + 1)],
                      inner[idx(last_row, col + 1)], inner[idx(last_row, col)]))
    for row in range(rows - 1):
        bm.faces.new((outer[idx(row, 0)], outer[idx(row + 1, 0)],
                      inner[idx(row + 1, 0)], inner[idx(row, 0)]))
        bm.faces.new((outer[idx(row, last_col)], outer[idx(row + 1, last_col)],
                      inner[idx(row + 1, last_col)], inner[idx(row, last_col)]))

    _recalc(bm)


def build_quiver(bm: bmesh.types.BMesh) -> None:
    """箭袋：斜挂在背后（-Y），用放样出的锥筒 + 三支细箭。"""
    rings = [
        (1.00, 0.052, 0.052, 0.16, -0.16),
        (1.20, 0.058, 0.058, 0.17, -0.17),
        (1.40, 0.062, 0.062, 0.185, -0.18),
    ]
    _loft(bm, rings, 8)

    for index in range(3):
        x = 0.12 + index * 0.045
        _loft(bm, [
            (1.38, 0.009, 0.009, x, -0.185),
            (1.64, 0.009, 0.009, x + 0.02, -0.185),
        ], 5)


def build_quiver_ring(bm: bmesh.types.BMesh) -> None:
    """箭袋口的金属箍：箭袋唯一的硬边，正好是金属该出现的地方。"""
    _torus(bm, 0.063, 0.008, (0.185, -0.18, 1.402))


def build_fletching(bm: bmesh.types.BMesh) -> None:
    for index in range(3):
        x = 0.12 + index * 0.045
        _beveled_box(bm, (0.045, 0.012, 0.07), (x + 0.02, -0.185, 1.66), 0.004, 1)


# (部件名, 材质槽, 骨骼, 构建函数, 软权重函数；None = 刚性绑定)
PARTS = [
    ("hips", CLOTH, "hips", build_hips, None),
    ("spine", CLOTH, "spine", build_spine, None),
    ("chest", CLOTH, "chest", build_chest, None),
    ("neck", SKIN, "neck", build_neck, None),
    ("head", SKIN, "head", build_head, None),
    ("eyes", LEATHER, "head", build_eyes, None),
    ("hood", CLOTH, "head", build_hood, None),
    ("pauldron", LEATHER, "upper_arm.L", build_pauldron, None),
    ("belt", LEATHER, "hips", build_belt, None),
    ("buckle", METAL, "hips", build_buckle, None),
    ("pouch", LEATHER, "hips", build_pouch, None),
    ("strap", LEATHER, "chest", build_strap, None),
    ("cloak", CLOTH, "chest", build_cloak, None),
    ("quiver", LEATHER, "chest", build_quiver, None),
    ("quiver_ring", METAL, "chest", build_quiver_ring, None),
    ("fletching", CLOTH, "chest", build_fletching, None),
    ("upper_arm_l", CLOTH, "upper_arm.L", lambda bm: build_upper_arm(bm, -1.0),
     _limb_weights("upper_arm.L", "chest", "forearm.L", 1.38, 1.11)),
    ("upper_arm_r", CLOTH, "upper_arm.R", lambda bm: build_upper_arm(bm, 1.0),
     _limb_weights("upper_arm.R", "chest", "forearm.R", 1.38, 1.11)),
    ("forearm_l", CLOTH, "forearm.L", lambda bm: build_forearm(bm, -1.0),
     _limb_weights("forearm.L", "upper_arm.L", "hand.L", 1.11, 0.86)),
    ("forearm_r", CLOTH, "forearm.R", lambda bm: build_forearm(bm, 1.0),
     _limb_weights("forearm.R", "upper_arm.R", "hand.R", 1.11, 0.86)),
    ("bracer_l", LEATHER, "forearm.L", lambda bm: build_bracer(bm, -1.0), None),
    ("bracer_r", LEATHER, "forearm.R", lambda bm: build_bracer(bm, 1.0), None),
    ("hand_l", SKIN, "hand.L", lambda bm: build_hand(bm, -1.0),
     _limb_weights("hand.L", "forearm.L", None, 0.85, 0.75, 0.03)),
    ("hand_r", SKIN, "hand.R", lambda bm: build_hand(bm, 1.0),
     _limb_weights("hand.R", "forearm.R", None, 0.85, 0.75, 0.03)),
    ("thigh_l", CLOTH, "thigh.L", lambda bm: build_thigh(bm, -1.0),
     _limb_weights("thigh.L", "hips", "shin.L", 0.95, 0.53)),
    ("thigh_r", CLOTH, "thigh.R", lambda bm: build_thigh(bm, 1.0),
     _limb_weights("thigh.R", "hips", "shin.R", 0.95, 0.53)),
    ("shin_l", CLOTH, "shin.L", lambda bm: build_shin(bm, -1.0),
     _limb_weights("shin.L", "thigh.L", "foot.L", 0.53, 0.18)),
    ("shin_r", CLOTH, "shin.R", lambda bm: build_shin(bm, 1.0),
     _limb_weights("shin.R", "thigh.R", "foot.R", 0.53, 0.18)),
    ("boot_cuff_l", LEATHER, "shin.L", lambda bm: build_boot_cuff(bm, -1.0), None),
    ("boot_cuff_r", LEATHER, "shin.R", lambda bm: build_boot_cuff(bm, 1.0), None),
    ("boot_l", LEATHER, "foot.L", lambda bm: build_boot(bm, -1.0), None),
    ("boot_r", LEATHER, "foot.R", lambda bm: build_boot(bm, 1.0), None),
]

# (名称, 头, 尾, 父骨骼)
BONES = [
    ("root", (0.0, 0.0, 0.0), (0.0, 0.0, 0.1), None),
    ("hips", (0.0, 0.0, 0.95), (0.0, 0.0, 1.05), "root"),
    ("spine", (0.0, 0.0, 1.05), (0.0, 0.0, 1.28), "hips"),
    ("chest", (0.0, 0.0, 1.28), (0.0, 0.0, 1.45), "spine"),
    ("neck", (0.0, 0.0, 1.45), (0.0, 0.0, 1.52), "chest"),
    ("head", (0.0, 0.0, 1.52), (0.0, 0.0, 1.74), "neck"),
    ("upper_arm.L", (-0.23, 0.0, 1.38), (-0.245, 0.0, 1.11), "chest"),
    ("forearm.L", (-0.245, 0.0, 1.11), (-0.245, 0.01, 0.85), "upper_arm.L"),
    ("hand.L", (-0.245, 0.01, 0.85), (-0.245, 0.02, 0.75), "forearm.L"),
    ("upper_arm.R", (0.23, 0.0, 1.38), (0.245, 0.0, 1.11), "chest"),
    ("forearm.R", (0.245, 0.0, 1.11), (0.245, 0.01, 0.85), "upper_arm.R"),
    ("hand.R", (0.245, 0.01, 0.85), (0.245, 0.02, 0.75), "forearm.R"),
    ("thigh.L", (-0.085, 0.0, 0.95), (-0.085, 0.0, 0.53), "hips"),
    ("shin.L", (-0.085, 0.0, 0.53), (-0.085, 0.02, 0.16), "thigh.L"),
    ("foot.L", (-0.085, 0.02, 0.16), (-0.085, 0.20, 0.05), "shin.L"),
    ("thigh.R", (0.085, 0.0, 0.95), (0.085, 0.0, 0.53), "hips"),
    ("shin.R", (0.085, 0.0, 0.53), (0.085, 0.02, 0.16), "thigh.R"),
    ("foot.R", (0.085, 0.02, 0.16), (0.085, 0.20, 0.05), "shin.R"),
]


def _add_part(name: str, material_index: int, bone: str,
              builder, materials: list,
              weight_fn=None) -> bpy.types.Object:
    """一个部件：单独建 bmesh、绑骨骼，最后 join。

    ``weight_fn`` 为空时整体绑一根骨骼（刚性）；否则逐顶点算混合权重，
    关节附近就会出现「上臂末端带一点前臂、前臂顶端带一点上臂」的过渡。
    """
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    builder(bm)
    # 顶点色在 bmesh 阶段算：法线要跟顶点一一对应，而 bm.to_mesh 保持
    # 顶点顺序，所以 bm.verts 的下标就是 mesh.vertices 的下标。
    bm.normal_update()
    shades: list = [None] * len(bm.verts)
    for vert in bm.verts:
        shades[vert.index] = _shade(
            vert.co.copy(), vert.normal.copy(), material_index, name,
        )
    bm.to_mesh(mesh)
    bm.free()

    colors = mesh.color_attributes.new(name="Col", type="BYTE_COLOR", domain="CORNER")
    for loop in mesh.loops:
        colors.data[loop.index].color = shades[loop.vertex_index]

    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    obj.data.materials.append(materials[material_index])
    for poly in mesh.polygons:
        poly.material_index = 0

    if weight_fn is None:
        group = obj.vertex_groups.new(name=bone)
        group.add(list(range(len(mesh.vertices))), 1.0, "REPLACE")
    else:
        groups: dict[str, bpy.types.VertexGroup] = {}
        for vert in mesh.vertices:
            for group_bone, weight in weight_fn(vert.co).items():
                if group_bone not in groups:
                    groups[group_bone] = obj.vertex_groups.new(name=group_bone)
                groups[group_bone].add([vert.index], weight, "REPLACE")
    return obj


def _reorder_material_slots(mesh: bpy.types.Object) -> list[str]:
    """把材质槽排成 ``MATERIALS`` 的固定顺序，返回排好的材质名。

    ``join`` 合并材质槽的顺序取决于「哪个部件先出现」：部件表里皮肤排
    在皮革前面，合出来的槽位就成了 cloth / skin / leather。运行时若按
    固定下标查表，皮革和皮肤会**互换**——脸上的材质变成皮革的粗糙度，
    身上的皮件变成皮肤的粗糙度。

    所以这里按材质名显式重排：槽位顺序只由 ``MATERIALS`` 决定，
    跟部件表的顺序解耦。
    """
    slots = list(mesh.data.materials)
    ordered: list[bpy.types.Material] = []
    for name in MATERIALS:
        for material in slots:
            if material is not None and material.name == f"char_{name}":
                ordered.append(material)
                break
        else:
            raise RuntimeError(f"材质槽缺少 {name}")

    # 旧槽位下标 → 新槽位下标
    remap = {slots.index(material): index for index, material in enumerate(ordered)}
    # **先记下多边形现在用哪个槽位**：materials.clear() 会把槽位清空，
    # 清空之后所有多边形的 material_index 都被压成 0，重排就全错了
    # （导出时会发现只有一个材质被用到，GLB 里只剩一张皮）。
    old_indices = [poly.material_index for poly in mesh.data.polygons]

    mesh.data.materials.clear()
    for material in ordered:
        mesh.data.materials.append(material)
    for poly, old_index in zip(mesh.data.polygons, old_indices):
        poly.material_index = remap.get(old_index, 0)
    return [material.name for material in ordered]


def _join_parts(parts: list[bpy.types.Object]) -> bpy.types.Object:
    bpy.ops.object.select_all(action="DESELECT")
    for obj in parts:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    bpy.ops.object.join()
    joined = bpy.context.view_layer.objects.active
    joined.name = "RangerMesh"
    return joined


def _build_armature() -> bpy.types.Object:
    armature = bpy.data.armatures.new("RangerArmature")
    rig = bpy.data.objects.new("RangerRig", armature)
    bpy.context.collection.objects.link(rig)
    bpy.context.view_layer.objects.active = rig

    bpy.ops.object.mode_set(mode="EDIT")
    created = {}
    for name, head, tail, parent in BONES:
        bone = armature.edit_bones.new(name)
        bone.head = Vector(head)
        bone.tail = Vector(tail)
        if parent is not None:
            bone.parent = created[parent]
            bone.use_connect = False
        created[name] = bone
    bpy.ops.object.mode_set(mode="OBJECT")
    return rig


def _key_action(rig: bpy.types.Object, name: str, frames: int,
                poses: dict, locations: dict | None = None,
                loop: bool = True) -> None:
    """给 rig 建一个 action。

    ``poses`` 形如 ``{bone: [(frame, (rx, ry, rz)), ...]}``，角度是度；
    ``locations`` 形如 ``{bone: [(frame, (x, y, z)), ...]}``，单位米、
    在骨骼局部空间里（骨骼局部 Y 沿骨骼方向）。
    首尾帧姿态相同即可循环。
    """
    rig.animation_data_create()
    action = bpy.data.actions.new(name)
    rig.animation_data.action = action

    for pose_bone in rig.pose.bones:
        pose_bone.rotation_mode = "XYZ"

    for bone_name, keys in poses.items():
        pose_bone = rig.pose.bones.get(bone_name)
        if pose_bone is None:
            continue
        for frame, angles in keys:
            pose_bone.rotation_euler = Euler(
                (math.radians(angles[0]), math.radians(angles[1]), math.radians(angles[2])),
                "XYZ",
            )
            pose_bone.keyframe_insert("rotation_euler", frame=frame)

    for bone_name, keys in (locations or {}).items():
        pose_bone = rig.pose.bones.get(bone_name)
        if pose_bone is None:
            continue
        for frame, offset in keys:
            pose_bone.location = Vector(offset)
            pose_bone.keyframe_insert("location", frame=frame)

    action.frame_range = (1, frames) if loop else action.frame_range


def _build_actions(rig: bpy.types.Object) -> list[str]:
    """五段动作：idle / walk / run / crouch / aim。"""
    names = []

    _key_action(rig, "idle", 48, {
        "chest": [(1, (0, 0, 0)), (24, (1.5, 0, 0)), (48, (0, 0, 0))],
        "head": [(1, (0, 0, 0)), (24, (-1.0, 0, 1.5)), (48, (0, 0, 0))],
        "upper_arm.L": [(1, (0, 0, 0)), (24, (2, 0, 0)), (48, (0, 0, 0))],
        "upper_arm.R": [(1, (0, 0, 0)), (24, (-2, 0, 0)), (48, (0, 0, 0))],
    })
    names.append("idle")

    _key_action(rig, "walk", 24, {
        "thigh.L": [(1, (32, 0, 0)), (12, (-32, 0, 0)), (24, (32, 0, 0))],
        "thigh.R": [(1, (-32, 0, 0)), (12, (32, 0, 0)), (24, (-32, 0, 0))],
        "shin.L": [(1, (-10, 0, 0)), (12, (14, 0, 0)), (24, (-10, 0, 0))],
        "shin.R": [(1, (14, 0, 0)), (12, (-10, 0, 0)), (24, (14, 0, 0))],
        "upper_arm.L": [(1, (-24, 0, 0)), (12, (24, 0, 0)), (24, (-24, 0, 0))],
        "upper_arm.R": [(1, (24, 0, 0)), (12, (-24, 0, 0)), (24, (24, 0, 0))],
        "hips": [(1, (0, 0, 0)), (6, (0, 0, 1.5)), (12, (0, 0, 0)), (18, (0, 0, -1.5)), (24, (0, 0, 0))],
    })
    names.append("walk")

    _key_action(rig, "run", 12, {
        "thigh.L": [(1, (60, 0, 0)), (6, (-60, 0, 0)), (12, (60, 0, 0))],
        "thigh.R": [(1, (-60, 0, 0)), (6, (60, 0, 0)), (12, (-60, 0, 0))],
        "shin.L": [(1, (-26, 0, 0)), (6, (30, 0, 0)), (12, (-26, 0, 0))],
        "shin.R": [(1, (30, 0, 0)), (6, (-26, 0, 0)), (12, (30, 0, 0))],
        "upper_arm.L": [(1, (-42, 0, 0)), (6, (42, 0, 0)), (12, (-42, 0, 0))],
        "upper_arm.R": [(1, (42, 0, 0)), (6, (-42, 0, 0)), (12, (42, 0, 0))],
        "chest": [(1, (12, 0, 0)), (12, (12, 0, 0))],
    })
    names.append("run")

    _key_action(rig, "sprint", 10, {
        "thigh.L": [(1, (72, 0, 0)), (5, (-72, 0, 0)), (10, (72, 0, 0))],
        "thigh.R": [(1, (-72, 0, 0)), (5, (72, 0, 0)), (10, (-72, 0, 0))],
        "shin.L": [(1, (-28, 0, 0)), (5, (34, 0, 0)), (10, (-28, 0, 0))],
        "shin.R": [(1, (34, 0, 0)), (5, (-28, 0, 0)), (10, (34, 0, 0))],
        "upper_arm.L": [(1, (-58, 0, 0)), (5, (58, 0, 0)), (10, (-58, 0, 0))],
        "upper_arm.R": [(1, (58, 0, 0)), (5, (-58, 0, 0)), (10, (58, 0, 0))],
        "chest": [(1, (18, 0, 0)), (10, (18, 0, 0))],
    })
    names.append("sprint")

    _key_action(rig, "crouch_walk", 8, {
        "hips": [(1, (14, 0, 0)), (8, (14, 0, 0))],
        "thigh.L": [(1, (66, 0, 0)), (4, (30, 0, 0)), (8, (66, 0, 0))],
        "thigh.R": [(1, (30, 0, 0)), (4, (66, 0, 0)), (8, (30, 0, 0))],
        "shin.L": [(1, (-58, 0, 0)), (4, (-86, 0, 0)), (8, (-58, 0, 0))],
        "shin.R": [(1, (-86, 0, 0)), (4, (-58, 0, 0)), (8, (-86, 0, 0))],
        "upper_arm.L": [(1, (-16, 0, 0)), (4, (12, 0, 0)), (8, (-16, 0, 0))],
        "upper_arm.R": [(1, (12, 0, 0)), (4, (-16, 0, 0)), (8, (12, 0, 0))],
        "chest": [(1, (14, 0, 0)), (8, (14, 0, 0))],
    }, locations={"hips": [(1, (0, -0.16, 0)), (8, (0, -0.16, 0))]})
    names.append("crouch_walk")

    _key_action(rig, "crouch", 32, {
        "hips": [(1, (0, 0, 0)), (16, (14, 0, 0)), (32, (0, 0, 0))],
        # 角度按腿长解算，保证脚踝落回地面：
        #   0.95 - 0.16 - 0.42*cos45° - 0.37*cos(45°-70°) ≈ 0.16（静息踝高）
        # 之前用 62°/-84°，脚踝算出来在 0.25 m，蹲下会离地悬空。
        "thigh.L": [(1, (24, 0, 0)), (16, (45, 0, 0)), (32, (24, 0, 0))],
        "thigh.R": [(1, (24, 0, 0)), (16, (45, 0, 0)), (32, (24, 0, 0))],
        "shin.L": [(1, (-34, 0, 0)), (16, (-70, 0, 0)), (32, (-34, 0, 0))],
        "shin.R": [(1, (-34, 0, 0)), (16, (-70, 0, 0)), (32, (-34, 0, 0))],
        "foot.L": [(1, (10, 0, 0)), (16, (25, 0, 0)), (32, (10, 0, 0))],
        "foot.R": [(1, (10, 0, 0)), (16, (25, 0, 0)), (32, (10, 0, 0))],
        "chest": [(1, (12, 0, 0)), (32, (12, 0, 0))],
    }, locations={
        # 骨骼局部 Y 沿骨骼方向（向上），所以 -Y 就是往下压 16 cm。
        # 光转大腿不下沉的话，蹲下看起来只是「原地抬膝」。
        "hips": [(1, (0, 0, 0)), (16, (0, -0.16, 0)), (32, (0, 0, 0))],
    })
    names.append("crouch")

    _key_action(rig, "aim", 32, {
        "upper_arm.L": [(1, (-62, 0, -18)), (24, (-66, 0, -18)), (32, (-62, 0, -18))],
        "forearm.L": [(1, (-16, 0, 0)), (32, (-16, 0, 0))],
        "upper_arm.R": [(1, (-58, 0, 22)), (24, (-62, 0, 22)), (32, (-58, 0, 22))],
        "forearm.R": [(1, (-24, 0, 0)), (32, (-24, 0, 0))],
        "chest": [(1, (4, 0, 0)), (32, (4, 0, 0))],
        "head": [(1, (-3, 0, 0)), (32, (-3, 0, 0))],
    })
    names.append("aim")

    rig.animation_data.action = None
    return names


def _measure_speeds(rig: bpy.types.Object) -> dict:
    """量出每段移动动画的「设计速度」（米/秒）。

    做法：逐帧读 ``foot.L`` 在骨架空间里的位置，取最低的那批帧作为
    **支撑期**（脚贴地），算这段时间里脚相对身体后退的距离。
    动画是原地循环的，后退距离 ÷ 支撑时长 就是剧情里身体该走的速度。

    运行时拿它当分母：``speed_scale = 实际速度 / 设计速度``，
    脚才不会一边播动画一边在地上滑。
    """
    scene = bpy.context.scene
    scene.render.fps = FPS
    speeds: dict[str, float] = {}

    for name in ("walk", "run", "sprint", "crouch_walk"):
        action = bpy.data.actions.get(name)
        if action is None:
            continue
        rig.animation_data.action = action

        samples: list[tuple[float, float]] = []
        start, end = (int(value) for value in action.frame_range)
        for frame in range(start, end + 1):
            scene.frame_set(frame)
            bpy.context.view_layer.update()
            foot = rig.pose.bones.get("foot.L")
            if foot is None:
                break
            samples.append((foot.head.y, foot.head.z))
        if len(samples) < 8:
            continue

        lowest = min(z for _, z in samples)
        stance = [y for y, z in samples if z <= lowest + 0.03]
        if len(stance) < 2:
            continue
        travel = max(stance) - min(stance)
        duration = len(stance) / FPS
        if duration > 0.0:
            speeds[name] = round(travel / duration, 3)

    rig.animation_data.action = None
    scene.frame_set(1)
    return speeds


def main() -> int:
    args = _argv()
    if len(args) < 1:
        print("用法：character.py -- <输出.glb>")
        return 2
    out_path = Path(args[0])

    _clear_scene()
    materials = _material_slots()

    parts = [
        _add_part(name, material_index, bone, builder, materials, weight_fn)
        for name, material_index, bone, builder, weight_fn in PARTS
    ]
    mesh = _join_parts(parts)
    material_names = _reorder_material_slots(mesh)

    blended_vertices = sum(
        1 for vert in mesh.data.vertices
        if sum(1 for group in vert.groups if group.weight > 0.05) >= 2
    )
    rig = _build_armature()

    bpy.ops.object.select_all(action="DESELECT")
    mesh.select_set(True)
    rig.select_set(True)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.parent_set(type="ARMATURE_NAME")

    actions = _build_actions(rig)
    speeds = _measure_speeds(rig)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.export_scene.gltf(
        filepath=str(out_path),
        export_format="GLB",
        export_apply=False,
        export_animations=True,
        export_animation_mode="ACTIONS",
        export_skins=True,
        export_yup=True,
        export_vertex_color="ACTIVE",
        export_all_vertex_colors=False,
        export_materials="EXPORT",
        export_cameras=False,
        export_lights=False,
    )

    triangles = sum(len(poly.vertices) - 2 for poly in mesh.data.polygons)
    report = {
        "action": "character",
        "file": str(out_path),
        "bytes": out_path.stat().st_size if out_path.exists() else 0,
        "bones": len(BONES),
        "vertices": len(mesh.data.vertices),
        "polys": len(mesh.data.polygons),
        "tris": triangles,
        "blended_vertices": blended_vertices,
        "materials": material_names,
        "animations": actions,
        "animation_speeds": speeds,
    }
    print("BUILD_JSON:" + json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
