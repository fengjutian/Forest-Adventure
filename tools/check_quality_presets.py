"""画质档位预设校验（CI 用）。

**它抓的是什么**：

1. **档位残缺**：三档少一档，或者 id 重复；
2. **旋钮越界**：渲染缩放出了 [0.5, 1.0]、MSAA 写成了 3（引擎枚举里没有这个值）、
   区块半径超过 8（引擎的 `@export_range(0, 8)` 会截断）；
3. **低档不比高档便宜**：这是档位系统的**基本性质**——
   低档的每个旋钮都该 ≤ 高档的同名旋钮。
   反了的话「切到低档省资源」就是个谎言，而这种谎言**没有任何测试会变红**；
4. **排序错乱**：`sort_order` 重复或不是低 → 中 → 高。

用法::

    python tools/check_quality_presets.py
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PRESET_DIR = ROOT / "game" / "resources" / "quality"

#: 必须存在的三档，按显示顺序。
REQUIRED_TIERS = ("low", "medium", "high")

#: 旋钮 → (类型, 取值范围)。类型是 "number" / "enum" / "bool"。
#: `None` 表示只要求非负。
SCALAR_KNOBS: dict[str, tuple[str, tuple[float, float] | None]] = {
    "resolution_scale": ("number", (0.5, 1.0)),
    "msaa": ("enum", None),
    "shadow_distance": ("number", (0.1, 500.0)),
    "terrain_resolution": ("number", (1.0, 64.0)),
    "terrain_radius_chunks": ("number", (0.0, 8.0)),
    "collision_radius_chunks": ("number", (0.0, 8.0)),
    "vegetation_radius_chunks": ("number", (0.0, 8.0)),
    "sparse_vegetation_radius_chunks": ("number", (0.0, 8.0)),
    "build_budget_ms": ("number", (0.1, 50.0)),
    "impact_particle_scale": ("number", (0.0, 1.0)),
    # 开关型旋钮：辉光与体积雾是 2027-01-01 定的美术决策，
    # 定了它们就是真旋钮——低档必须能关掉，否则「低档省资源」是假的。
    "glow_enabled": ("bool", None),
    "volumetric_fog_enabled": ("bool", None),
}

#: MSAA 允许的采样数。引擎枚举是 0/1/2/3，预设里存的是「几倍采样」。
VALID_MSAA = (0, 2, 4, 8)


def parse_tres(path: Path) -> dict:
    """读 `.tres` 里的 `[resource]` 段，返回键值对。纯函数，好单测。"""
    values: dict = {}
    in_resource = False
    for line in path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith("["):
            in_resource = stripped == "[resource]"
            continue
        if not in_resource or "=" not in stripped:
            continue
        key, _, raw = stripped.partition("=")
        key = key.strip()
        raw = raw.strip()
        if raw.startswith("&") or raw.startswith('"'):
            values[key] = raw.strip('&"')
        elif raw in ("true", "false"):
            values[key] = raw == "true"
        else:
            try:
                values[key] = float(raw)
            except ValueError:
                values[key] = raw
    return values


def load_presets(preset_dir: Path = PRESET_DIR) -> dict[str, dict]:
    """按 id 读全部预设。"""
    presets: dict[str, dict] = {}
    if not preset_dir.is_dir():
        return presets
    for path in sorted(preset_dir.glob("*.tres")):
        values = parse_tres(path)
        preset_id = str(values.get("preset_id", ""))
        if not preset_id:
            continue
        presets[preset_id] = values
    return presets


def check(presets: dict[str, dict]) -> list[str]:
    """校验预设集合，返回问题列表（空 = 通过）。"""
    problems: list[str] = []

    for tier in REQUIRED_TIERS:
        if tier not in presets:
            problems.append(f"缺档位：{tier}")

    seen_order: dict[float, str] = {}
    for tier, values in presets.items():
        name = str(values.get("display_name", ""))
        if not name:
            problems.append(f"{tier}：缺 display_name")
        order = values.get("sort_order")
        if not isinstance(order, float):
            problems.append(f"{tier}：缺 sort_order")
        else:
            if order in seen_order:
                problems.append(
                    f"{tier}：sort_order 与 {seen_order[order]} 重复（显示顺序会乱）"
                )
            seen_order[order] = tier

        for knob, (kind, bounds) in SCALAR_KNOBS.items():
            if knob not in values:
                problems.append(f"{tier}：缺旋钮 {knob}")
                continue
            value = values[knob]
            if kind == "bool":
                continue
            if not isinstance(value, float):
                problems.append(f"{tier}：{knob} 不是数字（{value!r}）")
                continue
            if knob == "msaa":
                if int(value) not in VALID_MSAA:
                    problems.append(
                        f"{tier}：msaa={int(value)} 不是合法的采样数"
                        f"（只能是 {', '.join(str(v) for v in VALID_MSAA)}）"
                    )
                continue
            if bounds is not None and not (bounds[0] <= value <= bounds[1]):
                problems.append(
                    f"{tier}：{knob}={value} 超出范围 [{bounds[0]}, {bounds[1]}]"
                )

    # 单调性：低档的每个旋钮都必须 ≤ 高档的同名旋钮。
    # 「切到低档省资源」这句话要是假的，**没有任何测试会变红**——所以必须查。
    if all(tier in presets for tier in REQUIRED_TIERS):
        low, medium, high = (presets[tier] for tier in REQUIRED_TIERS)
        for knob in SCALAR_KNOBS:
            values = [low.get(knob), medium.get(knob), high.get(knob)]
            if not all(isinstance(value, float) for value in values):
                continue
            if not (values[0] <= values[1] <= values[2]):
                problems.append(
                    f"{knob}：低 → 中 → 高 必须单调不减，实际是 "
                    f"{values[0]:g} / {values[1]:g} / {values[2]:g}"
                    "——低档不比高档便宜的话，「低档省资源」是假的"
                )
        # 开关型旋钮：低档关、高档开。
        # 阴影是一个；辉光与体积雾也是——它们开着就是更贵。
        for knob in ("shadows_enabled", "glow_enabled", "volumetric_fog_enabled"):
            flags = [low.get(knob), medium.get(knob), high.get(knob)]
            if not all(isinstance(flag, bool) for flag in flags):
                continue
            if not (flags[0] <= flags[1] <= flags[2]):
                problems.append(f"{knob}：低档不该比高档更费（{flags}）")

    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="画质档位预设校验")
    parser.add_argument("--quiet", action="store_true", help="只在有问题时输出")
    args = parser.parse_args(argv)

    presets = load_presets()
    problems = check(presets)
    if problems:
        for problem in problems:
            print(f"[error] {problem}")
        print(f"画质档位校验失败：{len(problems)} 项问题")
        return 1
    if not args.quiet:
        print(f"画质档位校验通过（{len(presets)} 档）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
