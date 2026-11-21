"""Blender 侧的程序化角色：低模人形 + 骨架 + 动作，导出 GLB。

设计约束（与运行时一致）：

- **朝 +Y**。glTF 导出把 Blender 的 Z-up 转成 Y-up：``(x, y, z) → (x, z, -y)``，
  所以 Blender 的 +Y 才是 Godot 的 -Z（角色正面）。鼻子、靴尖、弓都朝 +Y，
  箭袋和斗篷在 -Y（背后）。
- **刚性权重**：每个部件整体绑到一根骨骼（weight 1.0）。灰盒风格不需要平滑蒙皮，
  刚性权重确定、可复现，也不会出现自动权重在盒体上「热扩散失败」的问题。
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


def _argv() -> list[str]:
    if "--" in sys.argv:
        return sys.argv[sys.argv.index("--") + 1 :]
    return []


def _clear_scene() -> None:
    """后台模式不用 read_homefile（会弹启动画面），直接删对象。"""
    for obj in list(bpy.data.objects):
        bpy.data.objects.remove(obj, do_unlink=True)
    for mesh in list(bpy.data.meshes):
        bpy.data.meshes.remove(mesh)


def _material_slots() -> list[bpy.types.Material]:
    """三个材质槽。颜色给个中性值，实际配色由 Godot 侧的顶点色/材质决定。"""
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


# (名称, 尺寸 XYZ, 中心 XYZ, 材质槽, 骨骼)
PARTS = [
    # 躯干：胯 → 腰 → 胸，三段
    ("hips", (0.32, 0.22, 0.16), (0.0, 0.0, 0.99), CLOTH, "hips"),
    ("waist", (0.29, 0.20, 0.12), (0.0, 0.0, 1.11), CLOTH, "spine"),
    ("chest_low", (0.36, 0.23, 0.13), (0.0, 0.0, 1.20), CLOTH, "chest"),
    ("chest_high", (0.32, 0.215, 0.10), (0.0, 0.0, 1.315), CLOTH, "chest"),
    ("shoulders", (0.42, 0.21, 0.09), (0.0, 0.0, 1.40), CLOTH, "chest"),
    ("belt", (0.335, 0.235, 0.05), (0.0, 0.0, 1.045), LEATHER, "hips"),
    ("pouch", (0.09, 0.07, 0.10), (0.13, 0.12, 1.01), LEATHER, "hips"),
    # 头 + 兜帽
    ("head", (0.19, 0.19, 0.21), (0.0, 0.01, 1.53), SKIN, "head"),
    ("neck", (0.06, 0.05, 0.10), (0.0, 0.05, 1.44), SKIN, "neck"),
    ("hood", (0.25, 0.20, 0.22), (0.0, -0.07, 1.555), CLOTH, "head"),
    ("hood_brim", (0.24, 0.12, 0.06), (0.0, 0.10, 1.63), CLOTH, "head"),
    # 肩甲 / 斜挎带
    ("pauldron", (0.15, 0.21, 0.09), (-0.23, 0.0, 1.425), LEATHER, "upper_arm.L"),
    ("strap", (0.06, 0.02, 0.35), (-0.05, 0.117, 1.205), LEATHER, "chest"),
    # 斗篷（背后 -Y），整体绑到胸，跟着躯干动
    ("cloak_a", (0.36, 0.035, 0.20), (0.0, -0.13, 1.32), CLOTH, "chest"),
    ("cloak_b", (0.42, 0.035, 0.32), (0.0, -0.19, 1.06), CLOTH, "chest"),
    ("cloak_c", (0.48, 0.035, 0.36), (0.0, -0.28, 0.76), CLOTH, "chest"),
    # 箭袋 + 三支箭（背后）
    ("quiver", (0.15, 0.15, 0.46), (0.17, -0.17, 1.18), LEATHER, "chest"),
    ("arrow_0", (0.018, 0.018, 0.32), (0.12, -0.185, 1.44), LEATHER, "chest"),
    ("arrow_1", (0.018, 0.018, 0.32), (0.165, -0.185, 1.44), LEATHER, "chest"),
    ("arrow_2", (0.018, 0.018, 0.32), (0.21, -0.185, 1.44), LEATHER, "chest"),
    # 手臂（沿 Z 向下，绑到对应骨骼）
    ("upper_arm_l", (0.09, 0.11, 0.28), (-0.25, 0.0, 1.24), CLOTH, "upper_arm.L"),
    ("forearm_l", (0.08, 0.095, 0.26), (-0.25, 0.01, 0.97), CLOTH, "forearm.L"),
    ("bracer_l", (0.095, 0.105, 0.13), (-0.25, 0.01, 1.02), LEATHER, "forearm.L"),
    ("hand_l", (0.075, 0.085, 0.09), (-0.25, 0.02, 0.80), SKIN, "hand.L"),
    ("upper_arm_r", (0.09, 0.11, 0.28), (0.25, 0.0, 1.24), CLOTH, "upper_arm.R"),
    ("forearm_r", (0.08, 0.095, 0.26), (0.25, 0.01, 0.97), CLOTH, "forearm.R"),
    ("bracer_r", (0.095, 0.105, 0.13), (0.25, 0.01, 1.02), LEATHER, "forearm.R"),
    ("hand_r", (0.075, 0.085, 0.09), (0.25, 0.02, 0.80), SKIN, "hand.R"),
    # 腿
    ("thigh_l", (0.155, 0.19, 0.42), (-0.085, 0.0, 0.74), CLOTH, "thigh.L"),
    ("shin_l", (0.13, 0.17, 0.36), (-0.085, 0.02, 0.35), CLOTH, "shin.L"),
    ("boot_cuff_l", (0.185, 0.21, 0.08), (-0.085, 0.03, 0.20), LEATHER, "shin.L"),
    ("boot_l", (0.15, 0.24, 0.14), (-0.085, 0.06, 0.07), LEATHER, "foot.L"),
    ("thigh_r", (0.155, 0.19, 0.42), (0.085, 0.0, 0.74), CLOTH, "thigh.R"),
    ("shin_r", (0.13, 0.17, 0.36), (0.085, 0.02, 0.35), CLOTH, "shin.R"),
    ("boot_cuff_r", (0.185, 0.21, 0.08), (0.085, 0.03, 0.20), LEATHER, "shin.R"),
    ("boot_r", (0.15, 0.24, 0.14), (0.085, 0.06, 0.07), LEATHER, "foot.R"),
]

# (名称, 头, 尾, 父骨骼)
BONES = [
    ("root", (0.0, 0.0, 0.0), (0.0, 0.0, 0.1), None),
    ("hips", (0.0, 0.0, 0.95), (0.0, 0.0, 1.05), "root"),
    ("spine", (0.0, 0.0, 1.05), (0.0, 0.0, 1.28), "hips"),
    ("chest", (0.0, 0.0, 1.28), (0.0, 0.0, 1.45), "spine"),
    ("neck", (0.0, 0.0, 1.45), (0.0, 0.0, 1.52), "chest"),
    ("head", (0.0, 0.0, 1.52), (0.0, 0.0, 1.74), "neck"),
    ("upper_arm.L", (-0.23, 0.0, 1.38), (-0.25, 0.0, 1.11), "chest"),
    ("forearm.L", (-0.25, 0.0, 1.11), (-0.25, 0.01, 0.85), "upper_arm.L"),
    ("hand.L", (-0.25, 0.01, 0.85), (-0.25, 0.02, 0.75), "forearm.L"),
    ("upper_arm.R", (0.23, 0.0, 1.38), (0.25, 0.0, 1.11), "chest"),
    ("forearm.R", (0.25, 0.0, 1.11), (0.25, 0.01, 0.85), "upper_arm.R"),
    ("hand.R", (0.25, 0.01, 0.85), (0.25, 0.02, 0.75), "forearm.R"),
    ("thigh.L", (-0.085, 0.0, 0.95), (-0.085, 0.0, 0.53), "hips"),
    ("shin.L", (-0.085, 0.0, 0.53), (-0.085, 0.02, 0.16), "thigh.L"),
    ("foot.L", (-0.085, 0.02, 0.16), (-0.085, 0.20, 0.05), "shin.L"),
    ("thigh.R", (0.085, 0.0, 0.95), (0.085, 0.0, 0.53), "hips"),
    ("shin.R", (0.085, 0.0, 0.53), (0.085, 0.02, 0.16), "thigh.R"),
    ("foot.R", (0.085, 0.02, 0.16), (0.085, 0.20, 0.05), "shin.R"),
]


#: 每个材质槽的顶点色（运行时 albedo 仍然由顶点色决定）
VERTEX_COLORS = {
    CLOTH: (0.185, 0.205, 0.135, 1.0),
    LEATHER: (0.115, 0.082, 0.055, 1.0),
    SKIN: (0.58, 0.45, 0.35, 1.0),
}


def _add_part(name: str, size: tuple, center: tuple, material_index: int,
              bone: str, materials: list) -> bpy.types.Object:
    """一个盒体部件：单独建对象、整体绑一根骨骼，最后再 join。"""
    mesh = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    for vert in bm.verts:
        vert.co.x *= size[0]
        vert.co.y *= size[1]
        vert.co.z *= size[2]
        vert.co += Vector(center)
    bm.to_mesh(mesh)
    bm.free()

    # 顶点色：glTF 导出成 COLOR_0，运行时材质用它当 albedo
    colors = mesh.color_attributes.new(name="Col", type="BYTE_COLOR", domain="CORNER")
    rgba = VERTEX_COLORS[material_index]
    for loop in mesh.loops:
        colors.data[loop.index].color = rgba

    obj = bpy.data.objects.new(name, mesh)
    bpy.context.collection.objects.link(obj)
    obj.data.materials.append(materials[material_index])
    for poly in mesh.polygons:
        poly.material_index = 0  # 每个对象只有一个槽，join 后按槽合并

    group = obj.vertex_groups.new(name=bone)
    group.add(list(range(len(mesh.vertices))), 1.0, "REPLACE")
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
                poses: dict, loop: bool = True) -> None:
    """给 rig 建一个 action。

    ``poses`` 形如 ``{bone: [(frame, (rx, ry, rz)), ...]}``，角度是度。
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

    action.frame_range = (1, frames) if loop else action.frame_range


def _build_actions(rig: bpy.types.Object) -> list[str]:
    """五段动作：idle / walk / run / crouch / aim。

    角度是灰盒级别的手感：腿摆 ±26°、手臂反向摆；跑动加大摆幅并前倾；
    蹲下靠 hips 下移 + 大腿前折；瞄准把双臂抬到胸前。
    """
    names = []

    _key_action(rig, "idle", 48, {
        "chest": [(1, (0, 0, 0)), (24, (1.5, 0, 0)), (48, (0, 0, 0))],
        "head": [(1, (0, 0, 0)), (24, (-1.0, 0, 1.5)), (48, (0, 0, 0))],
        "upper_arm.L": [(1, (0, 0, 0)), (24, (2, 0, 0)), (48, (0, 0, 0))],
        "upper_arm.R": [(1, (0, 0, 0)), (24, (-2, 0, 0)), (48, (0, 0, 0))],
    })
    names.append("idle")

    _key_action(rig, "walk", 32, {
        "thigh.L": [(1, (26, 0, 0)), (16, (-26, 0, 0)), (32, (26, 0, 0))],
        "thigh.R": [(1, (-26, 0, 0)), (16, (26, 0, 0)), (32, (-26, 0, 0))],
        "shin.L": [(1, (-8, 0, 0)), (16, (12, 0, 0)), (32, (-8, 0, 0))],
        "shin.R": [(1, (12, 0, 0)), (16, (-8, 0, 0)), (32, (12, 0, 0))],
        "upper_arm.L": [(1, (-20, 0, 0)), (16, (20, 0, 0)), (32, (-20, 0, 0))],
        "upper_arm.R": [(1, (20, 0, 0)), (16, (-20, 0, 0)), (32, (20, 0, 0))],
        "hips": [(1, (0, 0, 0)), (8, (0, 0, 1.5)), (16, (0, 0, 0)), (24, (0, 0, -1.5)), (32, (0, 0, 0))],
    })
    names.append("walk")

    _key_action(rig, "run", 24, {
        "thigh.L": [(1, (40, 0, 0)), (12, (-40, 0, 0)), (24, (40, 0, 0))],
        "thigh.R": [(1, (-40, 0, 0)), (12, (40, 0, 0)), (24, (-40, 0, 0))],
        "shin.L": [(1, (-16, 0, 0)), (12, (24, 0, 0)), (24, (-16, 0, 0))],
        "shin.R": [(1, (24, 0, 0)), (12, (-16, 0, 0)), (24, (24, 0, 0))],
        "upper_arm.L": [(1, (-32, 0, 0)), (12, (32, 0, 0)), (24, (-32, 0, 0))],
        "upper_arm.R": [(1, (32, 0, 0)), (12, (-32, 0, 0)), (24, (32, 0, 0))],
        "chest": [(1, (8, 0, 0)), (24, (8, 0, 0))],
    })
    names.append("run")

    _key_action(rig, "crouch", 32, {
        "hips": [(1, (0, 0, 0)), (16, (14, 0, 0)), (32, (0, 0, 0))],
        "thigh.L": [(1, (36, 0, 0)), (16, (52, 0, 0)), (32, (36, 0, 0))],
        "thigh.R": [(1, (36, 0, 0)), (16, (52, 0, 0)), (32, (36, 0, 0))],
        "shin.L": [(1, (-52, 0, 0)), (16, (-64, 0, 0)), (32, (-52, 0, 0))],
        "shin.R": [(1, (-52, 0, 0)), (16, (-64, 0, 0)), (32, (-52, 0, 0))],
        "chest": [(1, (12, 0, 0)), (32, (12, 0, 0))],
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

    # 导出器按 action 逐个导出；把当前 action 清掉，避免重复导出一份
    rig.animation_data.action = None
    return names


def main() -> int:
    args = _argv()
    if len(args) < 1:
        print("用法：character.py -- <输出.glb>")
        return 2
    out_path = Path(args[0])

    _clear_scene()
    materials = _material_slots()

    parts = [_add_part(*part, materials) for part in PARTS]
    mesh = _join_parts(parts)
    rig = _build_armature()

    # 刚性权重已经在顶点组里，用 ARMATURE_NAME 绑定（不要自动权重）
    bpy.ops.object.select_all(action="DESELECT")
    mesh.select_set(True)
    rig.select_set(True)
    bpy.context.view_layer.objects.active = rig
    bpy.ops.object.parent_set(type="ARMATURE_NAME")

    actions = _build_actions(rig)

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

    report = {
        "action": "character",
        "file": str(out_path),
        "bytes": out_path.stat().st_size if out_path.exists() else 0,
        "bones": len(BONES),
        "vertices": len(mesh.data.vertices),
        "polys": len(mesh.data.polygons),
        "animations": actions,
    }
    print("BUILD_JSON:" + json.dumps(report, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
