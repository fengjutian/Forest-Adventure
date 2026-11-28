"""快速保真度探针：只重建指定的道具键，跟 PropKit 基准逐点比对。

用途是改一处就验一处，不必每次都跑全量 16 键 × 47 档 LOD 的 pytest。

**比对方式**：容差邻域匹配，而不是按第 4 位小数分桶。
分桶比对有两个毛病：
1. 同一个顶点只要落在舍入边界两侧（差 1e-7），就会被判成"少一个多一个"；
2. 桶的粒度就是判据，容差形同虚设。
这里改成：每个基准点都要能在产物里找到一个距离 ≤ 容差的点，反之亦然。

用法::

    # 先只重建这几个道具（产物落在 build/props_probe）
    python tools/forest_generator/main.py --build \\
        --build-keys campfire_logs,grass_tuft --out build/props_probe

    # 再逐点比对
    python tools/forest_generator/tests/probe_prop_parity.py campfire_logs grass_tuft
"""

from __future__ import annotations

import json
import math
import sys
from pathlib import Path

#: 仓库根目录（tools/forest_generator/tests/probe_prop_parity.py → 上溯三级）
REPO_ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(REPO_ROOT / "tools" / "forest_generator"))

from lib.glb import read_positions  # noqa: E402

REFERENCE = REPO_ROOT / "game" / "tests" / "fixtures" / "prop_reference.json"
TARGET = REPO_ROOT / "build" / "props_probe"

#: 位置比对的容差（米）。两边都是 float32，同一个坐标最后一位可能差一两个 ulp。
TOLERANCE = 1e-4


def _dist(a, b) -> float:
    return math.sqrt((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2)


def _cell(point, cell: float):
    return (
        math.floor(point[0] / cell),
        math.floor(point[1] / cell),
        math.floor(point[2] / cell),
    )


def _canonical(points, tolerance: float):
    """按容差去重，返回代表点（顺序稳定）。"""
    cell = tolerance
    grid: dict = {}
    reps: list = []
    for point in points:
        base = _cell(point, cell)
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


def _nearest(point, candidates, tolerance: float):
    """返回 (最近距离, 最近点)，超出容差则返回 (距离, None)。"""
    cell = tolerance
    base = _cell(point, cell)
    best = float("inf")
    best_point = None
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            for dz in (-1, 0, 1):
                for candidate in _bucket(candidates, cell, base, dx, dy, dz):
                    distance = _dist(point, candidate)
                    if distance < best:
                        best = distance
                        best_point = candidate
    if best > tolerance:
        return best, None
    return best, best_point


def _bucket(candidates, cell, base, dx, dy, dz):
    key = (base[0] + dx, base[1] + dy, base[2] + dz)
    return _BUCKETS.get(key, ())


#: 供 _nearest 使用的空间哈希，由 _index 填充。
_BUCKETS: dict = {}


def _index(candidates, cell: float) -> None:
    _BUCKETS.clear()
    for candidate in candidates:
        _BUCKETS.setdefault(_cell(candidate, cell), []).append(candidate)


def compare(key: str, points, reference: dict) -> tuple:
    """返回 (缺失点, 多余点, 最大配对偏差)。"""
    mine = _canonical(list(points), TOLERANCE)
    theirs = _canonical(list(reference["verts"]), TOLERANCE)

    _index(mine, TOLERANCE)
    missing = []
    worst = 0.0
    for point in theirs:
        distance, _ = _nearest(point, mine, TOLERANCE)
        if distance > TOLERANCE:
            missing.append((point, distance))
        else:
            worst = max(worst, distance)

    _index(theirs, TOLERANCE)
    extra = []
    for point in mine:
        distance, _ = _nearest(point, theirs, TOLERANCE)
        if distance > TOLERANCE:
            extra.append((point, distance))

    return missing, extra, worst


def main() -> None:
    keys = sys.argv[1:]
    if not keys:
        print("用法：python build\\probe_prop_parity.py <key> [key...]")
        raise SystemExit(2)

    reference = json.loads(REFERENCE.read_text(encoding="utf-8"))["props"]
    manifest = json.loads((TARGET / "manifest.json").read_text(encoding="utf-8"))

    failed = False
    for entry in manifest["assets"]:
        key = entry["key"]
        lod0 = next(f for f in entry["files"] if f["lod"] == 0)
        points = read_positions(TARGET / lod0["path"])
        missing, extra, worst = compare(key, points, reference[key])
        if missing or extra:
            failed = True
            print(f"✗ {key}: 少 {len(missing)} 多 {len(extra)}")
            for point, distance in missing[:3]:
                print(f"    少 {point} 偏差 {distance:.2e}")
            for point, distance in extra[:3]:
                print(f"    多 {point} 偏差 {distance:.2e}")
        else:
            print(f"✓ {key}: 位置集合一致，最大配对偏差 {worst:.2e}")

    raise SystemExit(1 if failed else 0)


if __name__ == "__main__":
    main()
