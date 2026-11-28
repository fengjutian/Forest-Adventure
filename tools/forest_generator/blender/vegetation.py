"""Blender 侧的网格构建与导出，对应 docs/forest-pipeline-spec.md §4.2 / §4.3 / §4.4 / §5.3。

**这里是纯函数**：同样的参数必然建出同样的网格、导出同样的字节。
Blender 的随机数不参与形态生成——形态种子在 Python 侧（``lib/params.py``）已经定死，
Blender 只负责把确定下来的参数变成网格（§5.3）。

**轴序约定（Blender 是 Z-up）**：坐标的**第三个分量是竖直轴**。
``_ring`` / ``_frustum`` / ``_blob`` / ``_tube`` 都按这个约定解释参数，
每个 ``build_*`` 函数也必须按这个约定摆放几何。

这条约定以前只有 ``build_pine`` 和 ``build_log`` 遵守，其余六个 builder
把竖直偏移写进了第二个分量——树冠、枯枝、根部、灌木、草叶全都躺倒了，
包围盒的下界也就跟着跑到地面以下。运行时的树会半截插进土里。
所以：**新增 builder 时，竖直分量一律放第三个位置。**
"""

from __future__ import annotations

import math

import bmesh
import bpy
from mathutils import Matrix, Vector

__all__ = [
    "build_pine",
    "build_birch",
    "build_snag",
    "build_log",
    "build_stump",
    "build_rock",
    "build_shrub",
    "build_grass",
    "mesh_stats",
]


def _ring(bm: bmesh.types.BMesh, radius: float, z: float, sides: int,
          color: tuple, colors: dict) -> list:
    """在高度 z 处放一圈顶点。"""
    verts = []
    for i in range(sides):
        angle = 2.0 * math.pi * i / sides
        vert = bm.verts.new((radius * math.cos(angle), radius * math.sin(angle), z))
        colors[vert] = color
        verts.append(vert)
    return verts


def _frustum(bm: bmesh.types.BMesh, z0: float, z1: float, r0: float, r1: float,
             sides: int, color: tuple, colors: dict) -> tuple:
    """建一个圆台。

    ``r1 == 0`` 时收成锥尖（只用一个顶点，避免退化三角形）。
    """
    lower = _ring(bm, r0, z0, sides, color, colors)
    if r1 <= 0.0:
        apex = bm.verts.new((0.0, 0.0, z1))
        colors[apex] = color
        for i in range(sides):
            j = (i + 1) % sides
            bm.faces.new((lower[i], lower[j], apex))
        return lower, [apex]
    upper = _ring(bm, r1, z1, sides, color, colors)
    for i in range(sides):
        j = (i + 1) % sides
        bm.faces.new((lower[i], lower[j], upper[j]))
        bm.faces.new((lower[i], upper[j], upper[i]))
    return lower, upper


def _canopy_layout(params: dict) -> list:
    """算出每一层的 (z0, z1, r0, r1, color)。

    规则（唯一约定，Python 侧不参与）：

    - 树冠底 ``canopy_base = trunk_height * 0.55``，与树干下半段重叠；
    - 树梢正好落在 ``height_m``；
    - 层距 ``pitch = canopy_span / (tier_count + canopy_overlap)``，
      每层高 ``pitch * (1 + canopy_overlap)``——
      层高大于层距，相邻层因此**重叠** ``canopy_overlap``，轮廓连续无缝；
    - 半径系数从最下层的 1.0 线性递减到最上层的 0.5；
    - 每层顶部收到本层底半径的 0.24；**最顶层收到 0**，形成树梢。
    """
    height = float(params["height_m"])
    trunk_height = float(params["trunk_height"])
    tier_count = int(params["tier_count"])
    canopy_radius = float(params["canopy_radius"])
    overlap = float(params["canopy_overlap"])
    jitter = list(params.get("tier_jitter") or [])
    needle = tuple(params["needle_color"])
    needle_top = tuple(params["needle_color_top"])

    canopy_base = trunk_height * 0.55
    canopy_span = height - canopy_base
    if canopy_span <= 0.0:
        raise ValueError(
            f"height_m({height}) 必须大于 trunk_height*0.55({canopy_base})，树冠没有空间"
        )
    pitch = canopy_span / (tier_count + overlap)
    tier_height = pitch * (1.0 + overlap)

    layers = []
    for i in range(tier_count):
        z0 = canopy_base + i * pitch
        z1 = z0 + tier_height
        factor = 1.0 if tier_count == 1 else 1.0 - 0.5 * (i / (tier_count - 1))
        local_jitter = float(jitter[i]) if i < len(jitter) else 0.0
        r0 = canopy_radius * factor * (1.0 + local_jitter)
        is_top = i == tier_count - 1
        r1 = 0.0 if is_top else r0 * 0.24
        color = needle_top if is_top else needle
        layers.append((z0, z1, r0, r1, color))
    return layers


def build_pine(params: dict) -> bpy.types.Object:
    """按参数建一棵松树，返回场景里的 Object。

    网格原点位于**树根**（y = 0 是地面），这是 §4.2 的原点约定：
    运行时的风摆着色器用 ``VERTEX.y / sway_height`` 做高度加权，
    原点错了会导致整棵树以腰为轴摆动，或者根部摆动而树冠不动。
    """
    for obj in list(bpy.data.objects):
        bpy.data.objects.remove(obj, do_unlink=True)

    sides = max(3, int(params["sides"]))
    trunk_color = tuple(params["trunk_color"])
    trunk_radius = float(params["trunk_radius"])
    trunk_height = float(params["trunk_height"])

    mesh = bpy.data.meshes.new(params.get("key", "pine"))
    colors: dict = {}

    bm = bmesh.new()
    # 树干：底半径大、顶半径小，底部封口
    lower, _ = _frustum(
        bm, 0.0, trunk_height, trunk_radius, trunk_radius * 0.62, sides, trunk_color, colors
    )
    bm.faces.new(tuple(reversed(lower)))
    for z0, z1, r0, r1, color in _canopy_layout(params):
        _frustum(bm, z0, z1, r0, r1, sides, color, colors)

    bm.normal_update()
    bm.verts.ensure_lookup_table()
    vertex_colors = [colors.get(v, trunk_color) for v in bm.verts]
    bm.to_mesh(mesh)
    bm.free()

    # 顶点色（GLB 里的 COLOR_0）。domain=POINT，一个颜色对应一个顶点。
    color_attr = mesh.color_attributes.new(name="Col", type="BYTE_COLOR", domain="POINT")
    for index, color in enumerate(vertex_colors):
        color_attr.data[index].color = (color[0], color[1], color[2], 1.0)

    obj = bpy.data.objects.new(mesh.name, mesh)
    bpy.context.collection.objects.link(obj)
    return obj


def mesh_stats(mesh: bpy.types.Mesh) -> dict:
    """网格统计：顶点数、面数、包围盒（Blender 本地 Z-up 坐标系）。"""
    coords = [v.co for v in mesh.vertices]
    if not coords:
        return {"verts": 0, "polys": 0, "tris": 0, "bbox_min": [0, 0, 0], "bbox_max": [0, 0, 0]}
    return {
        "verts": len(mesh.vertices),
        "polys": len(mesh.polygons),
        "tris": sum(max(0, len(poly.vertices) - 2) for poly in mesh.polygons),
        "bbox_min": [min(c[i] for c in coords) for i in range(3)],
        "bbox_max": [max(c[i] for c in coords) for i in range(3)],
    }


# ---------------------------------------------------------------- 通用零件


def _clear_scene() -> None:
    """清空场景里的对象。

    后台模式下不调 ``bpy.ops.wm.read_homefile()``——它会弹启动画面，
    直接删对象更干净。
    """
    for obj in list(bpy.data.objects):
        bpy.data.objects.remove(obj, do_unlink=True)


def _box(bm: bmesh.types.BMesh, center: tuple, size: tuple,
         rot_degrees: tuple, color: tuple, colors: dict) -> None:
    """建一个可旋转的方盒。"""
    matrix = (
        Matrix.Translation(Vector(center))
        @ Matrix.Rotation(math.radians(rot_degrees[2]), 4, "Z")
        @ Matrix.Rotation(math.radians(rot_degrees[1]), 4, "Y")
        @ Matrix.Rotation(math.radians(rot_degrees[0]), 4, "X")
    )
    half = Vector((size[0] * 0.5, size[1] * 0.5, size[2] * 0.5))
    corners = []
    for sx in (-1.0, 1.0):
        for sy in (-1.0, 1.0):
            for sz in (-1.0, 1.0):
                local = Vector((sx * half.x, sy * half.y, sz * half.z))
                corners.append(bm.verts.new(matrix @ local))
                colors[corners[-1]] = color
    # 索引顺序：按 (sx, sy, sz) 展开是 0..7
    quads = (
        (0, 1, 3, 2),  # -X
        (4, 6, 7, 5),  # +X
        (0, 4, 5, 1),  # -Y
        (2, 3, 7, 6),  # +Y
        (0, 2, 6, 4),  # -Z
        (1, 5, 7, 3),  # +Z
    )
    for quad in quads:
        bm.faces.new(tuple(corners[i] for i in quad))


def _blob(bm: bmesh.types.BMesh, center: tuple, radius: float, scale: tuple,
          segments: int, bands: int, color: tuple, colors: dict) -> None:
    """建一个低面数球体（压扁的「叶团」）。

    ``bands`` 是赤道附近的环数：``bands = 1`` 时形状是两个极点夹一个赤道环
    （一个双锥），从下往上看就是一个硬邦邦的「屋顶」，不像叶团。

    运行时的 ``PropKit._sphere()`` 用 ``rings = max(4, segments / 2)``，
    所以叶团要用 ``bands = 3`` 才和运行时是同一套语汇——M3-3 的验收标准是
    「色系一致、画面不变」，形状也得跟上。
    """
    cx, cy, cz = center
    sx, sy, sz = scale
    top = bm.verts.new((cx, cy, cz + radius * sz))
    colors[top] = color
    bottom = bm.verts.new((cx, cy, cz - radius * sz))
    colors[bottom] = color

    rings = []
    for band in range(1, bands + 1):
        latitude = -math.pi / 2.0 + math.pi * band / (bands + 1)
        ring_radius = math.cos(latitude) * radius
        z = cz + math.sin(latitude) * radius * sz
        ring = []
        for i in range(segments):
            angle = 2.0 * math.pi * i / segments
            vert = bm.verts.new(
                (cx + ring_radius * math.cos(angle) * sx,
                 cy + ring_radius * math.sin(angle) * sy,
                 z)
            )
            colors[vert] = color
            ring.append(vert)
        rings.append(ring)

    for i in range(segments):
        j = (i + 1) % segments
        bm.faces.new((top, rings[0][j], rings[0][i]))
        bm.faces.new((bottom, rings[-1][i], rings[-1][j]))
    for upper, lower in zip(rings[:-1], rings[1:]):
        for i in range(segments):
            j = (i + 1) % segments
            bm.faces.new((upper[i], upper[j], lower[j]))
            bm.faces.new((upper[i], lower[j], lower[i]))


def _tube(bm: bmesh.types.BMesh, start: tuple, end: tuple, r0: float, r1: float,
          sides: int, color: tuple, colors: dict) -> None:
    """沿任意方向建一段圆管（枯枝、断枝、草叶用）。

    ``r1 <= 0`` 时收成锥尖（只用一个顶点，避免退化三角形）。
    """
    p0 = Vector(start)
    p1 = Vector(end)
    axis = p1 - p0
    if axis.length < 1e-6:
        return
    z = axis.normalized()
    reference = Vector((0.0, 0.0, 1.0)) if abs(z.z) < 0.9 else Vector((1.0, 0.0, 0.0))
    x = reference.cross(z).normalized()
    y = z.cross(x)

    lower = []
    for i in range(sides):
        angle = 2.0 * math.pi * i / sides
        offset = x * math.cos(angle) + y * math.sin(angle)
        lower.append(bm.verts.new(p0 + offset * r0))
        colors[lower[-1]] = color

    if r1 <= 0.0:
        apex = bm.verts.new(p1)
        colors[apex] = color
        for i in range(sides):
            j = (i + 1) % sides
            bm.faces.new((lower[i], lower[j], apex))
        bm.faces.new(tuple(reversed(lower)))
        return

    upper = []
    for i in range(sides):
        angle = 2.0 * math.pi * i / sides
        offset = x * math.cos(angle) + y * math.sin(angle)
        upper.append(bm.verts.new(p1 + offset * r1))
        colors[upper[-1]] = color
    for i in range(sides):
        j = (i + 1) % sides
        bm.faces.new((lower[i], lower[j], upper[j]))
        bm.faces.new((lower[i], upper[j], upper[i]))
    bm.faces.new(tuple(reversed(lower)))


def _finish(bm: bmesh.types.BMesh, mesh: bpy.types.Mesh, colors: dict,
            default_color: tuple) -> bpy.types.Object:
    """把 bmesh 落成网格、烘顶点色、挂到场景里。"""
    bm.normal_update()
    bm.verts.ensure_lookup_table()
    vertex_colors = [colors.get(v, default_color) for v in bm.verts]
    bm.to_mesh(mesh)
    bm.free()

    color_attr = mesh.color_attributes.new(name="Col", type="BYTE_COLOR", domain="POINT")
    for index, color in enumerate(vertex_colors):
        color_attr.data[index].color = (color[0], color[1], color[2], 1.0)

    obj = bpy.data.objects.new(mesh.name, mesh)
    bpy.context.collection.objects.link(obj)
    return obj


def _new_mesh(params: dict) -> bpy.types.Mesh:
    """按资产键命名一张空网格。"""
    return bpy.data.meshes.new(params.get("key", "asset"))


def _normalize_height(bm: bmesh.types.BMesh, target_height: float) -> None:
    """把网格的**竖直**尺寸缩放到 ``target_height``，并让底面落到 z = 0。

    只缩放 Z，不缩放水平方向：岩石、灌木、草丛的横向尺寸本来就由
    ``height_m`` 按比例派生（横向跟着一起放大也不会走形），但竖直方向
    受随机块体大小影响，包围盒高度会飘。缩放到精确高度之后，
    「几何高度 == 声明的 height_m」就恒成立，导入检查项 10 也才站得住。

    缩放后重新贴地：缩放会把底面一起抬高，不重新贴地资产就浮起来了。
    """
    if len(bm.verts) == 0 or target_height <= 0.0:
        return
    zs = [v.co.z for v in bm.verts]
    span = max(zs) - min(zs)
    if span <= 1e-6:
        return
    factor = target_height / span
    for v in bm.verts:
        v.co.z *= factor
    min_z = min(v.co.z for v in bm.verts)
    for v in bm.verts:
        v.co.z -= min_z


# ---------------------------------------------------------------- 各变体


def build_birch(params: dict) -> bpy.types.Object:
    """白桦：浅色树干 + 几团圆润的树冠球团。

    和松树分开做，是因为白桦的形体语言完全相反：
    松树是「一层层锥体叠出来的尖」，白桦是「几团球堆出来的圆」。
    拿同一套锥体逻辑去做桦树，出来的是一棵瘦长的松树。
    """
    _clear_scene()
    sides = max(3, int(params["sides"]))
    trunk_radius = float(params["trunk_radius"])
    trunk_height = float(params["trunk_height"])
    crown_radius = float(params["crown_radius"])
    bark_color = tuple(params["bark_color"])
    leaf_color = tuple(params["leaf_color"])
    leaf_light = tuple(params["leaf_color_light"])
    leaf_dark = tuple(params["leaf_color_dark"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    # 树干：下粗上细，稍微收一点
    lower, _ = _frustum(
        bm, 0.0, trunk_height, trunk_radius, trunk_radius * 0.82, sides, bark_color, colors
    )
    bm.faces.new(tuple(reversed(lower)))

    # 树皮斑纹：几道深色的横向短条
    #
    # 竖直轴是第三个分量（Blender Z-up）：斑纹贴在树干**侧面**，
    # 高度是 trunk_height 的一段；沿 Z 方向很薄，才像「横条」。
    # （早先写成 (0, y, 0) 时，斑纹被放到了水平方向 1 m 开外，悬在空中。）
    for i in range(int(params.get("bark_marks", 0))):
        z = trunk_height * (0.22 + 0.24 * i)
        _box(
            bm,
            (0.0, 0.0, z),
            (trunk_radius * 2.1, trunk_radius * 2.1, trunk_height * 0.045),
            (0.0, 37.0 * i + 11.0, 0.0),
            tuple(params["bark_mark_color"]),
            colors,
        )

    # 树冠：主冠坐在树顶，副冠斜着散开
    #
    # **轴序**：Blender 是 Z-up，竖直轴是坐标的**第三个**分量
    # （_ring / _frustum / _blob 都是这个约定）。
    # crown_offsets 的结构是 [x, 竖直偏移, z, 半径]，
    # 所以 x → 第一个、z → 第二个（水平）、竖直 → 第三个。
    #
    # 主冠的**顶**落在 height_m 上：几何高度因此等于声明的 height_m，
    # 碰撞胶囊的高度也跟着对得上。树干伸进树冠里，接缝看不见。
    crown_base = float(params["height_m"]) - crown_radius * 0.78
    blob_colors = [leaf_color, leaf_light, leaf_dark, leaf_color]
    for index, offset in enumerate(params["crown_offsets"]):
        radius = float(offset[3])
        _blob(
            bm,
            (float(offset[0]), float(offset[2]), crown_base + float(offset[1])),
            radius,
            (1.0, 1.0, 0.78),
            sides,
            3,
            blob_colors[index % len(blob_colors)],
            colors,
        )

    return _finish(bm, mesh, colors, bark_color)


def build_snag(params: dict) -> bpy.types.Object:
    """枯立木：树干 + 向上伸的光秃枯枝。"""
    _clear_scene()
    sides = max(3, int(params["sides"]))
    trunk_radius = float(params["trunk_radius"])
    trunk_height = float(params["trunk_height"])
    trunk_color = tuple(params["trunk_color"])
    branch_color = tuple(params["branch_color"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    lower, _ = _frustum(
        bm, 0.0, trunk_height, trunk_radius, trunk_radius * 0.4, sides, trunk_color, colors
    )
    bm.faces.new(tuple(reversed(lower)))

    branch_length = float(params["branch_length"])
    branch_radius = float(params["branch_radius"])
    for branch in params["branches"]:
        angle = float(branch[0])
        # 竖直轴是第三个分量（Blender Z-up）：树干上的出发点高度
        y = trunk_height * float(branch[1])
        length = branch_length * float(branch[2])
        # 前两个分量是水平朝向，第三个是向上的分量
        direction = Vector((math.cos(angle), math.sin(angle), 0.55)).normalized()
        start = (0.0, 0.0, y)
        end = (direction.x * length, direction.y * length, y + direction.z * length)
        _tube(bm, start, end, branch_radius, branch_radius * 0.35, 5, branch_color, colors)

    return _finish(bm, mesh, colors, trunk_color)


def build_log(params: dict) -> bpy.types.Object:
    """倒木：横卧在林地里的枯木。

    **横躺的木头底面要贴地**：网格原点约定是「底面 y = 0」，
    所以圆管的轴心放在 ``z = radius`` 处，不是 0。
    放低了一截就沉进土里，放高了一截就浮在空中。
    """
    _clear_scene()
    sides = max(3, int(params["sides"]))
    radius = float(params["radius"])
    length = float(params["length"])
    bark_color = tuple(params["bark_color"])
    cut_color = tuple(params["cut_color"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    # 树身：沿 X 轴横卧
    _tube(
        bm,
        (-length * 0.5, 0.0, radius),
        (length * 0.5, 0.0, radius),
        radius,
        radius * 0.94,
        sides,
        bark_color,
        colors,
    )
    # 断面：一小片浅色的圆盘
    _tube(
        bm,
        (length * 0.5 - 0.001, 0.0, radius),
        (length * 0.5 + 0.06, 0.0, radius),
        radius * 0.82,
        radius * 0.82,
        sides,
        cut_color,
        colors,
    )
    # 断枝：从树身上斜着戳出来
    #
    # 断枝**不往上翘**：倒木的 height_m 指的是直径（SceneSpec §4.1），
    # 枝梢一旦翘过树身，包围盒高度就超过直径了，
    # 几何高度会掉出 SceneSpec 声明的区间。
    stub_radius = float(params["stub_radius"])
    for stub in params["stubs"]:
        offset = float(stub[0]) * length
        length_factor = float(stub[1])
        angle = math.radians(float(stub[2]))
        start = (offset, 0.0, radius)
        end = (
            offset + math.sin(angle) * 0.5 * length_factor,
            math.cos(angle) * length_factor,
            radius,
        )
        _tube(bm, start, end, stub_radius, stub_radius * 0.6, 5, bark_color, colors)

    return _finish(bm, mesh, colors, bark_color)


def build_stump(params: dict) -> bpy.types.Object:
    """树桩：被砍断留下的断面与根部隆起。"""
    _clear_scene()
    sides = max(3, int(params["sides"]))
    radius = float(params["radius"])
    height = float(params["height_m"])
    bark_color = tuple(params["bark_color"])
    cut_color = tuple(params["cut_color"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    lower, _ = _frustum(bm, 0.0, height, radius, radius * 0.92, sides, bark_color, colors)
    bm.faces.new(tuple(reversed(lower)))
    # 浅色断面：压在顶面上的一小截。
    # 断面**不超出**树桩高度——超出的话几何高度就比声明的 height_m 高，
    # 掉出 SceneSpec 声明的区间。
    _frustum(bm, height - 0.06, height, radius * 0.92, radius * 0.9, sides, cut_color, colors)
    # 根部隆起：三根朝外撇的短锥（宽端贴住树桩，尖朝外）
    #
    # 竖直轴是第三个分量。根是**近乎水平**伸出去的（横向 r，竖向几乎不抬），
    # 所以锥体底面近乎垂直、竖直跨度约等于底面半径 r0。
    # 宽端要抬到 r0 才不会沉进土里，而尖端落在地面上——
    # 这样根看着是「从树桩里长出来、压在土上」，不是悬在半空的刺。
    root_radius = radius * 0.45
    for root in params["roots"]:
        angle = float(root[0])
        scale = float(root[1])
        # scale 现在用来控制根伸出去多远——根不再往上抬，长短才有差别
        reach = radius * (1.15 + 0.4 * scale)
        _tube(
            bm,
            (math.cos(angle) * radius * 0.55, math.sin(angle) * radius * 0.55, root_radius),
            (
                math.cos(angle) * reach,
                math.sin(angle) * reach,
                0.0,
            ),
            root_radius,
            0.0,
            5,
            bark_color,
            colors,
        )

    return _finish(bm, mesh, colors, bark_color)


def build_rock(params: dict) -> bpy.types.Object:
    """岩石：几块压扁的低面数球体堆在一起。

    每块的中心高度按压扁系数算，保证**底面贴地**（min.y ≈ 0）。
    """
    _clear_scene()
    sides = max(3, int(params["sides"]))
    lump_radius = float(params["lump_radius"])
    rock_color = tuple(params["rock_color"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    for lump in params["lumps"]:
        squash = float(lump[3])
        radius = lump_radius * (0.62 + 0.5 * float(lump[4]))
        # 竖直轴是第三个分量：块体底面贴地，中心抬到 radius * squash。
        # lump[1] 给一点点额外起伏（最多 4.5 cm），不会把底面压到地下。
        _blob(
            bm,
            (
                float(lump[0]),
                float(lump[2]),
                radius * squash + float(lump[1]) * 0.25,
            ),
            radius,
            (1.0, 1.0, squash),
            sides,
            2,
            rock_color,
            colors,
        )

    _normalize_height(bm, float(params["height_m"]))
    return _finish(bm, mesh, colors, rock_color)


def build_shrub(params: dict) -> bpy.types.Object:
    """灌木 / 蕨丛：几团压扁的叶球。"""
    _clear_scene()
    sides = max(3, int(params["sides"]))
    blob_radius = float(params["blob_radius"])
    leaf_color = tuple(params["leaf_color"])
    leaf_light = tuple(params["leaf_color_light"])
    leaf_dark = tuple(params["leaf_color_dark"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    blob_colors = [leaf_color, leaf_light, leaf_dark]
    for index, blob in enumerate(params["blobs"]):
        radius = blob_radius * float(blob[3])
        # 竖直轴是第三个分量：叶团底面贴地，中心抬 radius * 0.62，
        # 再按 blob[1] 再抬一点（最多 8 cm），免得几团叶球完全同高。
        _blob(
            bm,
            (
                float(blob[0]),
                float(blob[2]),
                radius * 0.62 + float(blob[1]) * 0.25,
            ),
            radius,
            (1.0, 1.0, 0.62),
            sides,
            3,
            blob_colors[index % len(blob_colors)],
            colors,
        )

    _normalize_height(bm, float(params["height_m"]))
    return _finish(bm, mesh, colors, leaf_color)


def build_grass(params: dict) -> bpy.types.Object:
    """草丛：几片细长锥形叶片，各向不同方向倾斜。

    叶片是**锥体**而不是薄片：低多边形风格下，
    薄片在远处会闪成一条线，锥体在任何角度都还有体积。
    """
    _clear_scene()
    sides = max(3, int(params["sides"]))
    blade_radius = float(params["blade_radius"])
    leaf_color = tuple(params["leaf_color"])
    leaf_light = tuple(params["leaf_color_light"])

    mesh = _new_mesh(params)
    colors: dict = {}
    bm = bmesh.new()

    for index, blade in enumerate(params["blades"]):
        angle = float(blade[0])
        tilt = math.radians(float(blade[1]))
        height = float(blade[2])
        # 竖直轴是第三个分量（Blender Z-up）：
        # 叶根贴在地面（z = 0），叶尖朝斜上方倒出去。
        base = Vector((math.cos(angle), math.sin(angle), 0.0)) * (0.09 * height / 0.34)
        tip = base + Vector(
            (
                math.cos(angle) * math.sin(tilt) * height,
                math.sin(angle) * math.sin(tilt) * height,
                math.cos(tilt) * height,
            )
        )
        _tube(
            bm,
            (base.x, base.y, base.z),
            (tip.x, tip.y, tip.z),
            blade_radius,
            0.0,
            sides,
            leaf_light if index % 2 else leaf_color,
            colors,
        )

    _normalize_height(bm, float(params["height_m"]))
    return _finish(bm, mesh, colors, leaf_color)
