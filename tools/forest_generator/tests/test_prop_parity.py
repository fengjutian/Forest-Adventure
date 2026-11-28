"""道具保真度：管线产出的 GLB 必须与 ``PropKit`` 的程序化网格**几何一致**。

**为什么这道闸门必须存在**

§4.1 的 16 个道具键在运行时由 ``PropKit`` 的程序化网格生产。管线接管生产时，
几何必须一模一样——营地的木屋是手工调过的，管线一接管就走形，
等于把用户调好的画面改坏。这种改坏**不会让程序崩**，也不会让任何单测变红，
只有把两版网格放在一起比才看得出来。

基准是 ``game/tests/fixtures/prop_reference.json``：
Godot 侧把 ``PropKit`` 的网格导出来的真实顶点（``game/tests/capture_prop_meshes.gd`` 生成）。

比对的是**顶点位置集合**（去重后），不是顶点数量：
Godot 的图元在接缝处复制顶点，Blender 导出时又会按法线拆点，
数量天然对不上，但**位置集合必须完全一致**。

**去重与判据都按容差走**，不是按小数位分桶：
按第 4 位小数分桶有两个毛病——同一个顶点只要落在舍入边界两侧（差 1e-7）
就会被判成"少一个多一个"，而且桶的粒度本身就成了判据，容差形同虚设。
这里改成：每个基准点都要能在产物里找到一个距离 ≤ 容差的点，反之亦然。
"""

from __future__ import annotations

import copy
import json
import math
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import asset_keys, build as build_lib  # noqa: E402
from lib.glb import read_positions  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[3]
PRESET = REPO_ROOT / "tools" / "forest_generator" / "presets" / "pine_valley.json"
REFERENCE = REPO_ROOT / "game" / "tests" / "fixtures" / "prop_reference.json"

#: 位置比对的容差（米）。两边的浮点精度不同（Godot float32 / Blender float32），
#: 同一个坐标最后一位可能差一两个 ulp。
TOLERANCE = 1e-4


def _blender_or_skip() -> Path:
    try:
        blender = build_lib.find_blender()
    except build_lib.BuildError as exc:
        pytest.skip(f"找不到 Blender：{exc}")
    if not build_lib._BUILD_SCRIPT.exists():
        pytest.skip(f"Blender 构建脚本不在：{build_lib._BUILD_SCRIPT}")
    return blender


@pytest.fixture(scope="module")
def reference() -> dict:
    if not REFERENCE.exists():
        pytest.skip(f"道具基准缺失：{REFERENCE}")
    return json.loads(REFERENCE.read_text(encoding="utf-8"))


@pytest.fixture(scope="module")
def built(tmp_path_factory):
    """把 16 个道具各建一档 LOD0。"""
    blender = _blender_or_skip()
    spec = json.loads(PRESET.read_text(encoding="utf-8"))

    # 建**全档 LOD**，不是只建 LOD0。
    # LOD 递减与预算那两条断言要拿真实构建出来的三角面数说话，
    # 只建 LOD0 的话构建出的 LOD 数量（1）跟 SceneSpec 声明的（3~4）对不上，
    # 断言从一开始就不可能成立。
    # 16 个道具共 47 档 LOD = 47 次 Blender 调用，跑一次要几分钟。
    spec = copy.deepcopy(spec)

    staging = tmp_path_factory.mktemp("staging")
    target = tmp_path_factory.mktemp("target")
    manifest = build_lib.build_assets(
        spec=spec,
        keys=list(asset_keys.PROP_KEYS),
        blender=blender,
        staging=staging,
        target=target,
        generated_at="2026-01-01T00:00:00Z",
    )
    return manifest, target


def _dist(a, b) -> float:
    return math.sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def _cell(point, cell: float):
    return (
        math.floor(point[0] / cell),
        math.floor(point[1] / cell),
        math.floor(point[2] / cell),
    )


def _canonical(points, tolerance: float):
    """按容差去重，返回代表点。

    Godot 的图元在接缝处复制顶点，Blender 导出又按法线拆点，
    两边的「顶点个数」天然对不上，但**位置**必须一一对上。
    """
    grid: dict = {}
    reps: list = []
    for point in points:
        base = _cell(point, tolerance)
        hit = False
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for dz in (-1, 0, 1):
                    for index in grid.get((base[0] + dx, base[1] + dy, base[2] + dz), ()):
                        if _dist(point, reps[index]) <= tolerance:
                            hit = True
                            break
                    if hit:
                        break
                if hit:
                    break
            if hit:
                break
        if not hit:
            reps.append(point)
            grid.setdefault(base, []).append(len(reps) - 1)
    return reps


def _index(points, cell: float) -> dict:
    grid: dict = {}
    for point in points:
        grid.setdefault(_cell(point, cell), []).append(point)
    return grid


def _nearest(point, grid: dict, cell: float):
    """在空间哈希里找最近点，返回距离。"""
    base = _cell(point, cell)
    best = float("inf")
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dz in (-1, 0, 1):
                for candidate in grid.get((base[0] + dx, base[1] + dy, base[2] + dz), ()):
                    distance = _dist(point, candidate)
                    if distance < best:
                        best = distance
    return best


def _compare_positions(points, reference_points, tolerance: float):
    """容差匹配两组位置。

    返回 ``(缺失, 多余, 最大配对偏差)``。
    判据是双向的：每个基准点都要有产物点配上，每个产物点也要有基准点配上。
    """
    mine = _canonical(list(points), tolerance)
    theirs = _canonical(list(reference_points), tolerance)

    mine_grid = _index(mine, tolerance)
    theirs_grid = _index(theirs, tolerance)

    missing = [
        point for point in theirs
        if _nearest(point, mine_grid, tolerance) > tolerance
    ]
    extra = [
        point for point in mine
        if _nearest(point, theirs_grid, tolerance) > tolerance
    ]

    worst = 0.0
    for point in theirs:
        distance = _nearest(point, mine_grid, tolerance)
        if distance <= tolerance:
            worst = max(worst, distance)

    return missing, extra, worst


def test_every_prop_key_has_a_reference(built, reference):
    """16 个道具键都要有基准数据。"""
    _, target = built
    produced = {
        entry["key"]
        for entry in json.loads((target / "manifest.json").read_text(encoding="utf-8"))["assets"]
    }
    assert produced == set(asset_keys.PROP_KEYS)


def test_prop_geometry_matches_propkit(built, reference):
    """管线产出的道具与 PropKit 的网格**顶点位置集合完全一致**。"""
    manifest, target = built
    props = reference["props"]

    failures = []
    worst_overall = 0.0
    for entry in manifest["assets"]:
        key = entry["key"]
        lod0 = next(f for f in entry["files"] if f["lod"] == 0)
        points = read_positions(target / lod0["path"])
        if not points:
            failures.append(f"{key}: GLB 里读不到顶点")
            continue

        missing, extra, worst = _compare_positions(
            points, props[key]["verts"], TOLERANCE
        )
        worst_overall = max(worst_overall, worst)
        if missing or extra:
            failures.append(
                f"{key}: 少了 {len(missing)} 个位置，多了 {len(extra)} 个位置"
                + (f"（例：少 {missing[:2]}）" if missing else "")
                + (f"（例：多 {extra[:2]}）" if extra else "")
            )

    assert not failures, "道具几何与 PropKit 不一致：\n" + "\n".join(failures)
    # 容差留得够宽，但不能宽到把几何差异糊过去：
    # 实测同一顶点的最大偏差在 1e-6 量级（float32 尾数），超过 1e-5 就是真差异。
    assert worst_overall <= 1e-5, (
        f"道具顶点偏差过大：{worst_overall:.2e}（容差 {TOLERANCE:.0e}）"
    )


def test_prop_aabb_matches_propkit(built, reference):
    """包围盒也要一致——它同时盯住了尺寸与位置。"""
    manifest, target = built
    props = reference["props"]

    failures = []
    for entry in manifest["assets"]:
        key = entry["key"]
        lod0 = next(f for f in entry["files"] if f["lod"] == 0)
        points = read_positions(target / lod0["path"])
        if not points:
            continue
        mine_min = [min(p[axis] for p in points) for axis in range(3)]
        mine_max = [max(p[axis] for p in points) for axis in range(3)]
        their_min = props[key]["aabb_min"]
        their_max = props[key]["aabb_max"]
        for axis in range(3):
            if abs(mine_min[axis] - their_min[axis]) > TOLERANCE:
                failures.append(
                    f"{key}: 轴 {axis} 的下界 {mine_min[axis]:.4f} ≠ {their_min[axis]:.4f}"
                )
            if abs(mine_max[axis] - their_max[axis]) > TOLERANCE:
                failures.append(
                    f"{key}: 轴 {axis} 的上界 {mine_max[axis]:.4f} ≠ {their_max[axis]:.4f}"
                )

    assert not failures, "道具包围盒与 PropKit 不一致：\n" + "\n".join(failures)


def test_prop_lods_decrease(built):
    """道具的三角面必须随 LOD 递减，且不超过预算。"""
    manifest, _ = built
    spec = json.loads(PRESET.read_text(encoding="utf-8"))
    budget = spec["budget"]
    declared = {}
    for group in ("vegetation", "props"):
        for entry in spec["assets"].get(group, []):
            declared[entry["key"]] = entry

    for entry in manifest["assets"]:
        key = entry["key"]
        tris = entry["tris"]
        ordered = [tris[name] for name in sorted(tris, key=lambda k: int(k[3:]))]
        assert ordered == sorted(ordered, reverse=True), f"{key} 的三角面没有随 LOD 递减：{tris}"
        assert all(count > 0 for count in ordered), f"{key} 有空档 LOD：{tris}"
        assert ordered[0] <= budget["max_tris_lod0_per_asset"], (
            f"{key} 的 LOD0 三角面 {ordered[0]} 超过预算 {budget['max_tris_lod0_per_asset']}"
        )
        assert len(ordered) == len(declared[key]["lods"]), (
            f"{key} 的 LOD 数量 {len(ordered)} 与 SceneSpec 声明的 "
            f"{len(declared[key]['lods'])} 不一致"
        )
