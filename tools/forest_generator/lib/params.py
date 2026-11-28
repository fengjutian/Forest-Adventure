"""资产形态参数派生，对应 docs/forest-pipeline-spec.md §5.3。

Blender 的随机数不参与资产形态生成：形态种子在这里定死，
Blender 只负责把确定下来的参数变成网格。

随机数发生器刻意不用标准库 ``random``：它的实现细节可能随版本变化，
而这里是跨工具、跨版本的长期契约。xorshift32 的算法完全写死在这个文件里。

**每个变体按 ``kind`` 走各自的派生路线**：针叶（松）、阔叶（桦）、枯立木、
倒木、树桩、岩石、灌木、草丛的结构完全不同，
硬塞进一套通用参数只会得到一堆「什么都有一点、什么都不像」的中间态。
分路线派生的好处是每个 builder 拿到的参数表都是为它自己准备的。

**松树（conifer）的派生路线一字不改**：M3-2 已经把 pine_0 的三个 LOD 装进
``game/assets/generated/``，manifest 里记着它们的 sha256。
派生只要动一个字节，GLB 就会变、sha256 就会对不上，
导入检查器会报「manifest 与文件不一致」。
所以 conifer 的分支保持原样，新增的 kind 走新代码。
"""

from __future__ import annotations

import math

from .seed import derive_seed
from . import prop_specs

#: xorshift32 的掩码
_MASK32 = 0xFFFFFFFF

#: 退化状态时使用的黄金比例常数（避免 seed 为 0 时序列全零）
_FALLBACK_STATE = 0x9E3779B9


class Rng:
    """确定性伪随机序列（xorshift32）。"""

    def __init__(self, seed: int) -> None:
        self._state = (seed & _MASK32) or _FALLBACK_STATE

    def next_u32(self) -> int:
        """下一个 32 位无符号随机数。"""
        x = self._state
        x ^= (x << 13) & _MASK32
        x ^= x >> 17
        x ^= (x << 5) & _MASK32
        self._state = x & _MASK32
        return self._state

    def unit(self) -> float:
        """[0, 1) 区间的浮点数。"""
        return self.next_u32() / 4294967296.0

    def uniform(self, low: float, high: float) -> float:
        """[low, high) 区间的浮点数。"""
        return low + (high - low) * self.unit()

    def jitter(self, amount: float) -> float:
        """[-amount, amount] 区间的对称扰动。"""
        return (self.unit() * 2.0 - 1.0) * amount


#: 形态种类：决定走哪条派生路线、交给哪个建模函数。
KIND_CONIFER = "conifer"
KIND_BROADLEAF = "broadleaf"
KIND_SNAG = "snag"
KIND_LOG = "log"
KIND_STUMP = "stump"
KIND_ROCK = "rock"
KIND_SHRUB = "shrub"
KIND_GRASS = "grass"
KIND_PROP = "prop"

#: 道具的 LOD 棱数收缩比例。LOD 越高，图元的棱数越少。
#:
#: 比例是照着「LOD1 的三角面预算（300）要装得下最大的道具」定的：
#: 营火石圈 LOD0 有 540 个三角面，丢掉一半石块再把棱数从 6 收到 4，
#: 才落到 200 上下。
_LOD_SEGMENT_SCALE: dict[int, float] = {0: 1.0, 1: 0.7, 2: 0.5, 3: 0.4}

#: 棱数下限——低于 4 边形就认不出是什么了。
_LOD_MIN_SEGMENTS = 4


#: 各变体的形态模板。字段含义：
#: - ``kind``             形态种类（决定派生路线与建模函数）
#: - ``height_range``     高度区间（米）；SceneSpec 的 ``height_m`` 优先
#: - ``trunk_height_ratio`` / ``trunk_radius_ratio`` 树干尺寸 / 高度
#: - ``canopy_radius_ratio`` 树冠最大半径 / 高度
#: - ``canopy_overlap``   相邻树冠层的竖直重叠比例
#: - ``color_variation``  颜色乘系数的浮动幅度（乘系数，不往白色混）
#: - ``top_lighten``      最顶层的颜色乘系数
#:
#: 颜色一律取自运行时的程序化版本（``PropKit`` / ``chunked_world.gd``），
#: 这样管线产物换上去之后画面不变——M3-3 的验收标准是「色系一致」。
_VARIANT_TEMPLATES: dict[str, dict] = {
    "pine": {
        "kind": KIND_CONIFER,
        "sides": 8,
        "tier_count": 3,
        "height_range": (7.5, 12.0),
        "canopy_radius_ratio": 0.235,
        "canopy_overlap": 0.18,
        "trunk_height_ratio": 0.44,
        "trunk_radius_ratio": 0.0215,
        "trunk_color": (0.27, 0.19, 0.14),
        "needle_color": (0.15, 0.29, 0.17),
        "top_lighten": 1.18,
        "color_variation": 0.22,
    },
    # 白桦：浅色树干 + 几团圆润树冠。与松林混交能拉开树种层次。
    #
    # 比例是按「几何高度 = height_m」反推的：主冠顶落在 height_m 上，
    # 树干伸进树冠里。所以 trunk_height_ratio 必须大于
    # 1 - crown_radius_ratio * 0.78，否则树干够不到树冠，树会散架。
    "birch": {
        "kind": KIND_BROADLEAF,
        "sides": 6,
        "height_range": (8.0, 13.0),
        "trunk_height_ratio": 0.72,
        "trunk_radius_ratio": 0.0185,
        "crown_radius_ratio": 0.19,
        "crown_blobs": 4,
        "bark_marks": 3,
        "bark_color": (0.76, 0.73, 0.66),
        "bark_mark_factor": 0.66,
        "leaf_color": (0.21, 0.32, 0.15),
        "leaf_lighten": 1.10,
        "leaf_darken": 0.92,
        "top_lighten": 1.0,
        "color_variation": 0.14,
    },
    # 枯立木：只剩树干和光秃的枝条，森林里的死亡气息。
    #
    # trunk_height_ratio = 1.0：树干就是 height_m 本身，
    # 枯枝只长在树干的中上段（branch[1] 上限 0.80，够不到树顶），
    # 所以几何高度正好等于声明的 height_m，落在 SceneSpec 声明的区间内。
    "snag": {
        "kind": KIND_SNAG,
        "sides": 6,
        "height_range": (5.0, 9.0),
        "trunk_height_ratio": 1.0,
        "trunk_radius_ratio": 0.046,
        "branch_count": 4,
        "branch_length_ratio": 0.26,
        "branch_radius_ratio": 0.009,
        "trunk_color": (0.34, 0.28, 0.22),
        "top_lighten": 1.08,
        "color_variation": 0.18,
    },
    # 倒木：横卧在林地里的枯木。**高度指的是直径**（SceneSpec 的 height_m 区间 0.4~0.9）。
    "log": {
        "kind": KIND_LOG,
        "sides": 10,
        "height_range": (0.4, 0.9),
        "length_range": (4.6, 7.2),
        "stubs": 2,
        "stub_radius_ratio": 0.12,
        "bark_color": (0.29, 0.21, 0.15),
        "cut_color": (0.55, 0.46, 0.33),
        "top_lighten": 1.0,
        "color_variation": 0.16,
    },
    # 树桩：被砍断留下的断面与根部。
    "stump": {
        "kind": KIND_STUMP,
        "sides": 8,
        "height_range": (0.5, 1.2),
        "radius_ratio": 0.62,
        "roots": 3,
        "bark_color": (0.31, 0.23, 0.16),
        "cut_color": (0.55, 0.45, 0.32),
        "top_lighten": 1.0,
        "color_variation": 0.16,
    },
    # 岩石：低面数球体加不规则缩放。
    #
    # lump_ratio 0.82：块体半径 ≈ 0.82 × height_m，
    # 加上竖直压扁系数，几何高度正好落在 height_m 附近，
    # 与运行时 ``PropKit.make_rock()`` 的比例（半径/高度 ≈ 0.71）一致。
    "rock": {
        "kind": KIND_ROCK,
        "sides": 6,
        "height_range": (0.6, 1.8),
        "lump_ratio": 0.82,
        "lumps": 3,
        "color_low": (0.42, 0.41, 0.39),
        "color_high": (0.50, 0.47, 0.42),
        "top_lighten": 1.0,
        "color_variation": 0.0,
    },
    # 阔叶灌木 / 蕨丛：几团压扁的球体。
    #
    # blob_ratio 0.83 与运行时 ``PropKit.make_shrub()`` 同比例
    # （球半径 / 整株高度 ≈ 0.81），两版灌木在林子里一样大。
    "shrub": {
        "kind": KIND_SHRUB,
        "sides": 7,
        "height_range": (0.5, 1.2),
        "blob_ratio": 0.83,
        "blobs": 3,
        "leaf_color": (0.20, 0.32, 0.17),
        "leaf_lighten": 1.08,
        "leaf_darken": 0.95,
        "top_lighten": 1.0,
        "color_variation": 0.14,
    },
    # 草丛：几片细长锥形叶片，低多边形风格，用作地被层。
    "grass": {
        "kind": KIND_GRASS,
        "sides": 4,
        "height_range": (0.15, 0.45),
        "blades": 4,
        "blade_radius_ratio": 0.17,
        "tilt_degrees": (8.0, 26.0),
        "leaf_color": (0.19, 0.28, 0.12),
        "leaf_lighten": 1.06,
        "leaf_darken": 0.94,
        "top_lighten": 1.0,
        "color_variation": 0.16,
    },
}


#: LOD 精简规则：第 n 级 LOD 的边数与层数怎么减。
#: 规则写在 Python 侧（确定性契约在这里），Blender 只按给定参数建网格。
#:
#: **这一张表只服务针叶类**（松树）：边数与树冠层数。
#: 其余种类用下面的 ``_LOD_PARTS``（零件个数）。
_LOD_RULES: dict[int, dict] = {
    0: {"sides_delta": 0, "tier_delta": 0},
    1: {"sides_delta": -3, "tier_delta": 0},
    2: {"sides_delta": -4, "tier_delta": -1},
    3: {"sides_delta": -5, "tier_delta": -2},
}

#: 其余种类的 LOD 精简规则：第 n 级 LOD 保留几个零件。
#:
#: 体积最大的零件先砍（树冠球团、断枝），细碎的零件最后砍。
_LOD_PARTS: dict[str, dict[int, int]] = {
    KIND_BROADLEAF: {0: 4, 1: 3, 2: 2, 3: 2},
    KIND_SNAG: {0: 4, 1: 3, 2: 2, 3: 2},
    KIND_LOG: {0: 2, 1: 0, 2: 0, 3: 0},
    KIND_STUMP: {0: 3, 1: 2, 2: 2, 3: 2},
    KIND_ROCK: {0: 3, 1: 2, 2: 2, 3: 2},
    KIND_SHRUB: {0: 3, 1: 2, 2: 2, 3: 2},
    KIND_GRASS: {0: 4, 1: 3, 2: 3, 3: 3},
}


def _multiply(color: tuple[float, float, float], factor: float) -> list[float]:
    """颜色乘系数。

    一律用乘法而不是往白色插值：``lightened`` 会把饱和度冲掉，
    深棕经一次插值就变成灰砖，渲染出来像塑料。
    """
    return [min(1.0, max(0.0, c * factor)) for c in color]


def variant_of(key: str, asset_info: dict) -> str:
    """取资产的形态模板名。"""
    variant = str(asset_info.get("variant", ""))
    if variant in _VARIANT_TEMPLATES:
        return variant
    # 模板按变体名找；找不到就用键的词干（pine_0 → pine）
    stem = key.rsplit("_", 1)[0] if key.rsplit("_", 1)[-1].isdigit() else key
    if stem in _VARIANT_TEMPLATES:
        return stem
    raise ValueError(f"资产 '{key}' 没有形态模板（已知：{', '.join(sorted(_VARIANT_TEMPLATES))}）")


def _height_range(template: dict, entry: dict | None) -> tuple[float, float]:
    """高度区间：SceneSpec 声明的 ``height_m`` 优先，回落到模板。

    SceneSpec 是输入，模板是兜底。两处都写同一份区间迟早会写歪，
    所以规格给了就以规格为准。
    """
    declared = (entry or {}).get("height_m")
    if isinstance(declared, (list, tuple)) and len(declared) == 2:
        low, high = float(declared[0]), float(declared[1])
        if low > 0.0 and high > low:
            return low, high
    return template["height_range"]


def derive_params(
    base_seed: int,
    key: str,
    asset_info: dict,
    lod: int = 0,
    entry: dict | None = None,
) -> dict:
    """从种子派生某个资产在某个 LOD 上的形态参数。

    返回的字典就是交给 Blender 的 build spec——它不含任何随机性，
    Blender 拿到同样的字典必然建出同样的网格。
    """
    seed = derive_seed(base_seed, key)

    # 道具走自己的路线：形状由零件表定死，不派生随机形态。
    #
    # 道具是**手工资产**——营地里的木屋长什么样是调出来的，不是随种子长的。
    # 所以这里没有随机数参与，几何完全由 ``lib/prop_specs/`` 的零件表决定。
    if str(asset_info.get("seam", "")) == "make_prop":
        return _derive_prop_params(key, seed, lod)

    variant = variant_of(key, asset_info)
    template = _VARIANT_TEMPLATES[variant]
    rng = Rng(seed)

    if lod not in _LOD_RULES:
        raise ValueError(f"未知 LOD：{lod}")

    kind = str(template["kind"])
    height_low, height_high = _height_range(template, entry)
    height = rng.uniform(height_low, height_high)

    common = {
        "key": key,
        "variant": variant,
        "kind": kind,
        "lod": lod,
        "seed": seed,
        "height_m": round(height, 4),
    }
    if kind == KIND_CONIFER:
        return {**common, **_derive_conifer(template, rng, lod, height)}
    if kind == KIND_BROADLEAF:
        return {**common, **_derive_broadleaf(template, rng, lod, height)}
    if kind == KIND_SNAG:
        return {**common, **_derive_snag(template, rng, lod, height)}
    if kind == KIND_LOG:
        return {**common, **_derive_log(template, rng, lod, height)}
    if kind == KIND_STUMP:
        return {**common, **_derive_stump(template, rng, lod, height)}
    if kind == KIND_ROCK:
        return {**common, **_derive_rock(template, rng, lod, height)}
    if kind == KIND_SHRUB:
        return {**common, **_derive_shrub(template, rng, lod, height)}
    if kind == KIND_GRASS:
        return {**common, **_derive_grass(template, rng, lod, height)}
    raise ValueError(f"未知的形态种类：{kind}")


def _derive_prop_params(key: str, seed: int, lod: int) -> dict:
    """道具：按零件表摆件，随 LOD 丢零件、收棱数。

    道具是**手工资产**，形状定死，所以这里没有随机数参与——
    ``seed`` 只是记进 manifest，方便追溯。

    LOD 的削减有两条：
    1. 零件按 ``lod_max`` 丢弃（承载轮廓的零件留到最后，装饰件先走）；
    2. 图元棱数按 ``_LOD_SEGMENT_SCALE`` 收缩（10 棱 → 7 → 5 → 4）。

    削减必须在这里做而不是在 Blender 里做：确定性的契约在 Python 侧（§5.3）。
    """
    spec = prop_specs.PROP_SPECS.get(key)
    if spec is None:
        known = ", ".join(sorted(prop_specs.PROP_SPECS.keys()))
        raise ValueError(f"道具 '{key}' 没有零件表（已知：{known}）")

    parts: list[dict] = []
    for part in spec.get("parts", []):
        if int(part.get("lod_max", 99)) < lod:
            continue
        parts.append(_shrink_segments(part, lod))

    return {
        "key": key,
        # 道具的「变体」就是它自己：SceneSpec 里道具的 variant 字段是类别
        # （building / prop / effect），不是形态名。
        "variant": key,
        "kind": KIND_PROP,
        "lod": lod,
        "seed": seed,
        # 道具的真实高度由几何决定，构建完之后由 build.py 用实测包围盒回填。
        "height_m": 0.0,
        "parts": parts,
    }


def _shrink_segments(part: dict, lod: int) -> dict:
    """LOD 越高，图元棱数越少（球体的纬线带也跟着收）。"""
    scale = _LOD_SEGMENT_SCALE.get(lod, 1.0)
    if scale >= 1.0 or "segments" not in part:
        return dict(part)
    reduced = dict(part)
    reduced["segments"] = max(_LOD_MIN_SEGMENTS, int(int(part["segments"]) * scale))
    if str(part.get("shape", "")) == "sphere" and "rings" in part:
        reduced["rings"] = max(3, int(int(part["rings"]) * scale))
    return reduced


def _derive_conifer(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """松树。**这条路线保持 M3-2 的原样**，动了 manifest 里的 sha256 就会对不上。"""
    rule = _LOD_RULES[lod]
    sides = max(3, int(template["sides"]) + int(rule["sides_delta"]))
    tier_count = max(1, int(template["tier_count"]) + int(rule["tier_delta"]))

    # 每层的半径微扰先按最大层数派生，再按实际层数截取——层数变化时微扰保持稳定
    base_tiers = int(template["tier_count"])
    jitter = [round(rng.jitter(0.08), 6) for _ in range(base_tiers)]
    tier_jitter = jitter[:tier_count]

    variation = float(template["color_variation"])
    trunk_factor = 1.0 + rng.jitter(variation * 0.5)
    needle_factor = 1.0 + rng.jitter(variation * 0.5)

    trunk_color = _multiply(template["trunk_color"], trunk_factor)
    needle_color = _multiply(template["needle_color"], needle_factor)
    needle_color_top = _multiply(template["needle_color"], needle_factor * float(template["top_lighten"]))

    return {
        "trunk_radius": round(height * float(template["trunk_radius_ratio"]), 4),
        "trunk_height": round(height * float(template["trunk_height_ratio"]), 4),
        "sides": sides,
        "tier_count": tier_count,
        "canopy_radius": round(height * float(template["canopy_radius_ratio"]), 4),
        "canopy_overlap": float(template["canopy_overlap"]),
        "tier_jitter": tier_jitter,
        "trunk_color": trunk_color,
        "needle_color": needle_color,
        "needle_color_top": needle_color_top,
    }


def _derive_broadleaf(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """白桦：浅色树干 + 几团圆润的树冠球团。"""
    parts = _LOD_PARTS[KIND_BROADLEAF][lod]
    variation = float(template["color_variation"])
    leaf_factor = 1.0 + rng.jitter(variation * 0.5)
    bark_factor = 1.0 + rng.jitter(variation * 0.4)

    crown_radius = height * float(template["crown_radius_ratio"])
    # 球团的位置按固定的方位角排开，再各自抖一点——
    # 全随机会挤成一团，固定方位角才读得出「一团主冠 + 几个副冠」。
    # 第 0 团是主冠：坐在树顶正中，尺寸最大。
    offsets = []
    for i in range(parts):
        if i == 0:
            offsets.append([0.0, 0.0, 0.0, round(crown_radius, 4)])
            continue
        angle = 0.6 + i * 2.1 + rng.jitter(0.35)
        offsets.append(
            [
                round(crown_radius * 0.55 * math.cos(angle), 4),
                round(-crown_radius * 0.26 + rng.jitter(crown_radius * 0.12), 4),
                round(crown_radius * 0.55 * math.sin(angle), 4),
                round(crown_radius * 0.72, 4),
            ]
        )

    return {
        "sides": int(template["sides"]),
        "trunk_radius": round(height * float(template["trunk_radius_ratio"]), 4),
        "trunk_height": round(height * float(template["trunk_height_ratio"]), 4),
        "crown_radius": round(crown_radius, 4),
        "crown_blobs": parts,
        "crown_offsets": offsets,
        "bark_marks": int(template["bark_marks"]) if lod == 0 else 0,
        "bark_color": _multiply(template["bark_color"], bark_factor),
        "bark_mark_color": _multiply(template["bark_color"], float(template["bark_mark_factor"])),
        "leaf_color": _multiply(template["leaf_color"], leaf_factor),
        "leaf_color_light": _multiply(
            template["leaf_color"], leaf_factor * float(template["leaf_lighten"])
        ),
        "leaf_color_dark": _multiply(
            template["leaf_color"], leaf_factor * float(template["leaf_darken"])
        ),
    }


def _derive_snag(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """枯立木：树干 + 向上伸的枯枝。"""
    parts = _LOD_PARTS[KIND_SNAG][lod]
    variation = float(template["color_variation"])
    trunk_factor = 1.0 + rng.jitter(variation * 0.5)

    branches = []
    for i in range(parts):
        angle = 2.0 * i + rng.jitter(0.5)
        branches.append(
            [
                round(angle, 6),
                # 枯枝的生长高度：上限 0.80，枝梢够不到树顶，
                # 几何高度因此由树干决定（= height_m）。
                round(rng.uniform(0.42, 0.80), 6),
                round(rng.uniform(0.55, 1.0), 6),
            ]
        )

    trunk_radius = height * float(template["trunk_radius_ratio"])
    return {
        "sides": int(template["sides"]),
        "trunk_radius": round(trunk_radius, 4),
        "trunk_height": round(height * float(template["trunk_height_ratio"]), 4),
        "branch_count": parts,
        "branches": branches,
        "branch_length": round(height * float(template["branch_length_ratio"]), 4),
        "branch_radius": round(max(0.03, trunk_radius * float(template["branch_radius_ratio"])), 4),
        "trunk_color": _multiply(template["trunk_color"], trunk_factor),
        "branch_color": _multiply(template["trunk_color"], trunk_factor * float(template["top_lighten"])),
    }


def _derive_log(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """倒木：横卧的圆柱。``height_m`` 指的是**直径**，长度另算。"""
    parts = _LOD_PARTS[KIND_LOG][lod]
    variation = float(template["color_variation"])
    bark_factor = 1.0 + rng.jitter(variation * 0.5)
    length_low, length_high = template["length_range"]
    length = rng.uniform(length_low, length_high)

    stubs = []
    for _ in range(parts):
        stubs.append(
            [
                round(rng.uniform(-0.3, 0.3), 6),
                round(rng.uniform(0.8, 1.3), 6),
                round(rng.uniform(40.0, 75.0), 4),
            ]
        )

    radius = height * 0.5
    return {
        "sides": int(template["sides"]),
        "radius": round(radius, 4),
        "length": round(length, 4),
        "stub_count": parts,
        "stubs": stubs,
        "stub_radius": round(radius * float(template["stub_radius_ratio"]), 4),
        "bark_color": _multiply(template["bark_color"], bark_factor),
        "cut_color": _multiply(template["cut_color"], 1.0 + rng.jitter(variation * 0.3)),
    }


def _derive_stump(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """树桩：断面 + 根部隆起。"""
    parts = _LOD_PARTS[KIND_STUMP][lod]
    variation = float(template["color_variation"])
    bark_factor = 1.0 + rng.jitter(variation * 0.5)

    roots = []
    for i in range(parts):
        angle = 2.094 * i + rng.jitter(0.4)
        roots.append([round(angle, 6), round(rng.uniform(0.8, 1.15), 6)])

    return {
        "sides": int(template["sides"]),
        "radius": round(height * float(template["radius_ratio"]), 4),
        "root_count": parts,
        "roots": roots,
        "bark_color": _multiply(template["bark_color"], bark_factor),
        "cut_color": _multiply(template["cut_color"], 1.0 + rng.jitter(variation * 0.3)),
    }


def _derive_rock(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """岩石：几块压扁的低面数球体。"""
    parts = _LOD_PARTS[KIND_ROCK][lod]
    lumps = []
    for _ in range(parts):
        lumps.append(
            [
                round(rng.uniform(-0.35, 0.35), 6),
                round(rng.uniform(-0.1, 0.18), 6),
                round(rng.uniform(-0.35, 0.35), 6),
                round(rng.uniform(0.55, 0.85), 6),
                round(rng.uniform(0.0, 1.0), 6),
            ]
        )
    low = template["color_low"]
    high = template["color_high"]
    color = [round(low[i] + (high[i] - low[i]) * lumps[0][4], 6) for i in range(3)]
    return {
        "sides": int(template["sides"]),
        "lump_count": parts,
        "lumps": lumps,
        "lump_radius": round(height * float(template["lump_ratio"]), 4),
        "rock_color": color,
    }


def _derive_shrub(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """灌木：几团压扁的叶球。"""
    parts = _LOD_PARTS[KIND_SHRUB][lod]
    variation = float(template["color_variation"])
    leaf_factor = 1.0 + rng.jitter(variation * 0.5)
    blobs = []
    for i in range(parts):
        blobs.append(
            [
                round(rng.uniform(-0.32, 0.32), 6),
                round(rng.uniform(0.22, 0.32), 6),
                round(rng.uniform(-0.2, 0.2), 6),
                round(rng.uniform(0.85, 1.0), 6),
            ]
        )
    return {
        "sides": int(template["sides"]),
        "blob_count": parts,
        "blobs": blobs,
        "blob_radius": round(height * float(template["blob_ratio"]), 4),
        "leaf_color": _multiply(template["leaf_color"], leaf_factor),
        "leaf_color_light": _multiply(
            template["leaf_color"], leaf_factor * float(template["leaf_lighten"])
        ),
        "leaf_color_dark": _multiply(
            template["leaf_color"], leaf_factor * float(template["leaf_darken"])
        ),
    }


def _derive_grass(template: dict, rng: Rng, lod: int, height: float) -> dict:
    """草丛：几片细长锥形叶片，各向不同方向倾斜。"""
    parts = _LOD_PARTS[KIND_GRASS][lod]
    variation = float(template["color_variation"])
    leaf_factor = 1.0 + rng.jitter(variation * 0.5)
    tilt_low, tilt_high = template["tilt_degrees"]
    blades = []
    for i in range(parts):
        angle = 1.361 + i * 1.379 + rng.jitter(0.25)
        blades.append(
            [
                round(angle, 6),
                round(rng.uniform(tilt_low, tilt_high), 6),
                round(height * (0.78 + 0.34 * (i % 2)), 6),
            ]
        )
    return {
        "sides": int(template["sides"]),
        "blade_count": parts,
        "blades": blades,
        "blade_radius": round(height * float(template["blade_radius_ratio"]), 4),
        "leaf_color": _multiply(template["leaf_color"], leaf_factor),
        "leaf_color_light": _multiply(
            template["leaf_color"], leaf_factor * float(template["leaf_lighten"])
        ),
    }


def collision_from_params(params: dict, collision_type: str) -> dict:
    """由形态参数推出碰撞代理的尺寸。

    胶囊的半径取树干半径——树冠不需要碰撞，撞上去的应该是树干。
    """
    if collision_type == "none":
        return {"type": "none"}
    if collision_type == "capsule":
        radius = float(params.get("trunk_radius", params.get("radius", 0.0)))
        return {
            "type": "capsule",
            "radius": round(radius, 4),
            "height": round(float(params["height_m"]), 4),
        }
    if collision_type == "box":
        # 道具用实测包围盒：它们是手工资产，尺寸不来自派生。
        # （植被的 box 碰撞仍然走下面的派生半径。）
        bbox = params.get("bbox_size")
        if isinstance(bbox, (list, tuple)) and len(bbox) == 3:
            return {
                "type": "box",
                "size": [round(float(value), 4) for value in bbox],
            }
        radius = float(params.get("canopy_radius", params.get("lump_radius", 0.0)))
        return {
            "type": "box",
            "size": [
                round(radius * 2.0, 4),
                round(float(params["height_m"]), 4),
                round(radius * 2.0, 4),
            ],
        }
    raise ValueError(f"未知碰撞类型：{collision_type}")
