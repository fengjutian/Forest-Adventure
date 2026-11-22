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
- 三个材质槽（布料 / 皮革 / 皮肤），顺序固定；运行时按槽位换上自己的材质。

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

# 三个材质槽的固定顺序
MATERIALS = ("cloth", "leather", "skin")
CLOTH, LEATHER, SKIN = 0, 1, 2

#: 动作按 24 fps 烘焙，支撑期时长要按它换算
FPS = 24

#: 每个材质槽的顶点色（运行时 albedo 仍然由顶点色决定）
VERTEX_COLORS = {
    CLOTH: (0.185, 0.205, 0.135, 1.0),
    LEATHER: (0.115, 0.082, 0.055, 1.0),
    SKIN: (0.58, 0.45, 0.35, 1.0),
}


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
    colors = {
        "cloth": (0.19, 0.21, 0.14, 1.0),
        "leather": (0.12, 0.08, 0.05, 1.0),
        "skin": (0.58, 0.45, 0.35, 1.0),
    }
    roughness = {"cloth": 0.95, "leather": 0.55, "skin": 0.72}
    materials = []
    for name in MATERIALS:
        material = bpy.data.materials.new(name=f"char_{name}")
        material.use_nodes = True
        bsdf = material.node_tree.nodes.get("Principled BSDF")
        if bsdf is not None:
            bsdf.inputs["Base Color"].default_value = colors[name]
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
    for lower, upper in zip(layers, layers[1:]):
        for i in range(segments):
            j = (i + 1) % segments
            bm.faces.new((lower[i], lower[j], upper[j], upper[i]))
    if cap_bottom:
        bm.faces.new(list(reversed(layers[0])))
    if cap_top:
        bm.faces.new(layers[-1])
    _recalc(bm)


def _beveled_box(bm: bmesh.types.BMesh, size: tuple, center: tuple,
                 bevel: float = 0.012, segments: int = 2) -> None:
    """倒角盒：肩甲、靴子、口袋这类「方但边缘要软」的部件。"""
    result = bmesh.ops.create_cube(bm, size=1.0)
    verts = result["verts"]
    for vert in verts:
        vert.co.x *= size[0]
        vert.co.y *= size[1]
        vert.co.z *= size[2]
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
    _ico_sphere(bm, 1.0, (0.0, 0.02, 1.57), (0.095, 0.10, 0.112), subdivisions=1)


def build_hood(bm: bmesh.types.BMesh) -> None:
    """兜帽：一级细分的球壳切掉前脸，用两个倒角盒近似帽檐与后兜。"""
    _beveled_box(bm, (0.22, 0.19, 0.20), (0.0, -0.055, 1.575), 0.04, 2)
    _beveled_box(bm, (0.20, 0.10, 0.055), (0.0, 0.095, 1.645), 0.02, 2)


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


def build_pouch(bm: bmesh.types.BMesh) -> None:
    _beveled_box(bm, (0.085, 0.065, 0.095), (0.135, 0.115, 1.005), 0.018, 2)


def build_strap(bm: bmesh.types.BMesh) -> None:
    _beveled_box(bm, (0.055, 0.018, 0.34), (-0.05, 0.112, 1.20), 0.008, 1)


def build_cloak(bm: bmesh.types.BMesh) -> None:
    """斗篷：7×6 网格面 + 手动做厚度。

    不用 ``bmesh.ops.solidify``：它内部的顶点顺序不稳定，同一份输入重跑
    会得到不同的二进制（JSON 相同、buffer 不同），破坏管线的逐字节复现。
    这里显式建内外两层并封边，顺序完全由循环决定。
    """
    cols, rows = 7, 6
    thickness = 0.022
    outer = []
    inner = []
    for row in range(rows):
        t = row / (rows - 1)
        z = 1.38 - t * 0.64
        half = 0.165 + 0.060 * t
        back = 0.10 + 0.16 * t * t
        for col in range(cols):
            u = col / (cols - 1) - 0.5
            x = u * 2.0 * half
            # 侧边再往 -Y 包一点，避免从斜后方看像一块平板
            y = -(back + 0.22 * u * u)
            outer.append(bm.verts.new((x, y, z)))
            inner.append(bm.verts.new((x, y + thickness, z)))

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
    ("hood", CLOTH, "head", build_hood, None),
    ("pauldron", LEATHER, "upper_arm.L", build_pauldron, None),
    ("belt", LEATHER, "hips", build_belt, None),
    ("pouch", LEATHER, "hips", build_pouch, None),
    ("strap", LEATHER, "chest", build_strap, None),
    ("cloak", CLOTH, "chest", build_cloak, None),
    ("quiver", LEATHER, "chest", build_quiver, None),
    ("fletching", LEATHER, "chest", build_fletching, None),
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
    bm.to_mesh(mesh)
    bm.free()

    colors = mesh.color_attributes.new(name="Col", type="BYTE_COLOR", domain="CORNER")
    rgba = VERTEX_COLORS[material_index]
    for loop in mesh.loops:
        colors.data[loop.index].color = rgba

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
        "animations": actions,
        "animation_speeds": speeds,
    }
    print("BUILD_JSON:" + json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
