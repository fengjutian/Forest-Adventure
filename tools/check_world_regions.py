"""生态区表自检。

背景
----
生态区原先不存在：整张图只有一种林子，雾林只是文档里的一句话。
现在区表是 ``game/resources/regions/regions.json``（单一事实源），
``game/tools/build_world_regions.gd`` 读它生成 ``res://resources/regions/*.tres``，
本脚本读**同一份**文件做一致性校验——两边读同一份表，
区规则不会「表里一份、运行时另一份」。

检查项
------
1. **表本身合法**：schema、区 id 合法且唯一、区间合法、比例与取值范围正确、
   门槛旗标与门槛提示要么都填要么都空。
2. **区表必须铺满世界**：区是按 z 轴切开的带，**必须无缝无叠**，
   而且要盖住整个世界（-512..512）。表有洞 = 玩家走进洞里，
   运行时只能默默用一份兜底定义顶上——那等于又冒出第二个事实源。
3. **生成结果与表一致**：每个区都有 ``.tres``，逐字段相同；
   目录里没有表外的残留资源。
4. **代码里的默认值与表一致**：``RegionDefinition`` 的导出默认值必须等于
   「默认区」（松木林）的表值，``TerrainField.DEFAULT_VEGETATION_DENSITY``
   也必须等于默认区的植被密度上限。
   **为什么这条重要**：Godot 的 ``ResourceSaver`` 不写「等于脚本默认值」的字段——
   改表里的一个值却忘了重新生成，资源里那一行就不存在，
   加载出来还是旧值。这条把「表改了、资源没跟上」当场抓出来。
5. **管线 preset 与默认区一致**：生成资产用的 preset 里的世界参数，
   必须等于区表里松木林那一套——否则「松木林」在两处是两种松木林。
6. **门槛闭环**：每个区门槛用的世界旗标，都必须有一个装置会把它置上；
   反过来，装置置上的每个旗标都必须真的被某个区当门槛用。
   **抓的是「雾林永远进不去」**：旗标没人置，门槛就成了一堵死墙。
7. **区与音频分区对得上**：区表的 ``audio_zone`` 必须指向音频分区表里
   真实存在的分区；反过来，音频分区表里的每个分区都必须有主
   （某个区的 ``audio_zone`` 或某个 ``location trigger``）。
   **抓的是「雾林永远是静音的」**：区表写了一个不存在的分区 id，
   或者做了一份声景却没人激活——两种都不会有任何报错。

跑法
----
    python tools/check_world_regions.py

退出码：0 = 全过；1 = 有问题（逐条打印）。也可用
``python -m pytest tools/tests -q`` 跑同一套断言。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from world_flags import collect_flag_reads  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[1]

REGION_DIR = REPO_ROOT / "game" / "resources" / "regions"
TABLE_PATH = REGION_DIR / "regions.json"
DEFINITION_PATH = REPO_ROOT / "game" / "scripts" / "world" / "region_definition.gd"
TERRAIN_PATH = REPO_ROOT / "game" / "scripts" / "world" / "terrain_field.gd"
PRESET_PATH = REPO_ROOT / "tools" / "forest_generator" / "presets" / "pine_valley.json"
SCENE_DIR = REPO_ROOT / "game" / "scenes"
#: 音频分区表。区表的 audio_zone 指到这里的某个分区。
ZONE_TABLE_PATH = REPO_ROOT / "game" / "resources" / "audio" / "zones" / "zones.json"
#: 路线表。路线也有自己的门槛旗标（那条路自己还要满足的条件）。
ROUTE_TABLE_PATH = REPO_ROOT / "game" / "resources" / "routes" / "routes.json"

EXPECTED_SCHEMA = "world-regions/1"

# 世界边长（米）。区表必须盖住整个世界。
# 取自 TerrainField.DEFAULT_SIZE（1 km × 1 km 的世界）。
WORLD_HALF_SIZE = 512.0

# 「默认区」：区表有洞时运行时用的是 RegionDefinition 的导出默认值，
# 那份默认值必须等于松木林这一套，否则兜底区与松木林是两种林子。
DEFAULT_REGION_ID = "pine_valley"

# 区 id 合法形态。
REGION_ID_RE = re.compile(r"^[a-z][a-z0-9_]*$")

# 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
# 留一点余量是为了不因浮点表示差异误报。
EPSILON = 1e-6

# 区表里的数值字段 → 合理范围。None 表示不限。
FIELD_RANGES: dict[str, tuple[float | None, float | None]] = {
    "visibility_cap": (0.0, None),
    "vegetation_density": (0.0, 1.0),
    "birch_ratio": (0.0, 1.0),
    "snag_ratio": (0.0, 1.0),
    "deadwood_ratio": (0.0, 1.0),
    "ground_tint_amount": (0.0, 1.0),
    "threat_multiplier": (0.0, None),
}

# 区表里必须出现的字段。
REQUIRED_FIELDS = (
    "id",
    "display_name",
    "z_min",
    "z_max",
    "visibility_cap",
    "vegetation_density",
    "birch_ratio",
    "snag_ratio",
    "deadwood_ratio",
    "ground_tint",
    "ground_tint_amount",
    "threat_multiplier",
    "gate_flag",
    "gate_message",
    "audio_zone",
)

# RegionDefinition 的导出字段 → 默认值所在的那一行。
#
# **这条表是闸门的一部分**：Godot 的 ResourceSaver 不写「等于脚本默认值」的字段，
# 所以「资源里少了一行」本身不是错——只有当表里的值与脚本默认值不同时才是错。
# 少了一行 → 加载出来的是脚本默认值 → 必须与表一致。


# --- 表 ----------------------------------------------------------------------


def load_table(path: Path = TABLE_PATH) -> tuple[dict | None, list[str]]:
    """读区表。返回 (表, 错误列表)。表为 None 表示读不了。"""
    if not path.exists():
        return None, [f"区表不存在：{path}"]

    try:
        raw = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        return None, [f"区表不是合法的 UTF-8：{path}（{error}）"]

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as error:
        return None, [f"区表不是合法的 JSON：{path}（{error}）"]

    if not isinstance(parsed, dict):
        return None, [f"区表顶层不是对象：{path}"]

    schema = parsed.get("schema")
    if schema != EXPECTED_SCHEMA:
        return None, [f"区表 schema 是 {schema!r}，期望 {EXPECTED_SCHEMA!r}"]

    regions = parsed.get("regions")
    if not isinstance(regions, list):
        return None, ["区表里没有 regions 数组"]
    if not regions:
        return None, ["区表是空的：一个生态区都没有"]

    return parsed, []


def check_table(table: dict) -> list[str]:
    """表本身的合法性。"""
    errors: list[str] = []
    seen: set[str] = set()

    for index, region in enumerate(table.get("regions", [])):
        label = f"regions[{index}]"
        if not isinstance(region, dict):
            errors.append(f"{label}: 不是对象")
            continue

        region_id = region.get("id")
        if not isinstance(region_id, str) or not region_id:
            errors.append(f"{label}: id 缺失或不是字符串")
            continue
        label = f"区 {region_id}"

        if not REGION_ID_RE.match(region_id):
            errors.append(f"{label}: id 不合法（只允许小写字母、数字与下划线，且以字母开头）")
        if region_id in seen:
            errors.append(f"{label}: id 重复")
        seen.add(region_id)

        if not str(region.get("display_name", "")).strip():
            errors.append(f"{label}: display_name 为空")

        for field in REQUIRED_FIELDS:
            if field not in region:
                errors.append(f"{label}: 少了字段 {field}")

        errors.extend(_check_interval(label, region))
        errors.extend(_check_numbers(label, region))
        errors.extend(_check_tint(label, region))
        errors.extend(_check_gate(label, region))

    return errors


def _check_interval(label: str, region: dict) -> list[str]:
    errors: list[str] = []
    z_min = region.get("z_min")
    z_max = region.get("z_max")
    for name, value in (("z_min", z_min), ("z_max", z_max)):
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            errors.append(f"{label}: {name} 必须是数字（现在是 {value!r}）")
    if isinstance(z_min, (int, float)) and isinstance(z_max, (int, float)):
        if z_min >= z_max:
            errors.append(f"{label}: z_min ({z_min}) 必须小于 z_max ({z_max})")
        if z_min < -WORLD_HALF_SIZE - EPSILON:
            errors.append(f"{label}: z_min ({z_min}) 超出了世界北界 (-{WORLD_HALF_SIZE})")
        if z_max > WORLD_HALF_SIZE + EPSILON:
            errors.append(f"{label}: z_max ({z_max}) 超出了世界南界 ({WORLD_HALF_SIZE})")
    return errors


def _check_numbers(label: str, region: dict) -> list[str]:
    errors: list[str] = []
    for field, (low, high) in FIELD_RANGES.items():
        value = region.get(field)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            errors.append(f"{label}: {field} 必须是数字（现在是 {value!r}）")
            continue
        if low is not None and value < low - EPSILON:
            errors.append(f"{label}: {field} 是 {value}，不能小于 {low}")
        if high is not None and value > high + EPSILON:
            errors.append(f"{label}: {field} 是 {value}，不能大于 {high}")

    # 树种比例不能加起来超过 1：超了的话「抽到什么」就有一段永远抽不到。
    total = 0.0
    ok = True
    for field in ("birch_ratio", "snag_ratio", "deadwood_ratio"):
        value = region.get(field)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            ok = False
            break
        total += float(value)
    if ok and total > 1.0 + EPSILON:
        errors.append(f"{label}: 树种比例加起来是 {total:.3f}，超过 1")

    return errors


def _check_tint(label: str, region: dict) -> list[str]:
    errors: list[str] = []
    tint = region.get("ground_tint")
    if not isinstance(tint, list) or len(tint) != 3:
        errors.append(f"{label}: ground_tint 必须是三个分量的数组（现在是 {tint!r}）")
        return errors
    for index, component in enumerate(tint):
        if isinstance(component, bool) or not isinstance(component, (int, float)):
            errors.append(f"{label}: ground_tint[{index}] 必须是数字")
        elif not 0.0 <= float(component) <= 1.0:
            errors.append(f"{label}: ground_tint[{index}] 是 {component}，不在 0..1 之间")
    return errors


def _check_gate(label: str, region: dict) -> list[str]:
    errors: list[str] = []
    gate_flag = region.get("gate_flag", "")
    gate_message = region.get("gate_message", "")
    if not isinstance(gate_flag, str):
        errors.append(f"{label}: gate_flag 必须是字符串")
        gate_flag = ""
    if not isinstance(gate_message, str):
        errors.append(f"{label}: gate_message 必须是字符串")
        gate_message = ""
    # 门槛旗标与提示必须同时有或同时没有：
    # 有旗标没提示 = 玩家撞上隐形墙却不知道为什么（open-world-design §8）。
    if bool(gate_flag) != bool(gate_message.strip()):
        errors.append(
            f"{label}: gate_flag 与 gate_message 必须同时填写或同时留空"
            "（门槛没有世界内反馈，等于一堵透明墙）"
        )
    if gate_flag and not REGION_ID_RE.match(gate_flag):
        errors.append(f"{label}: gate_flag {gate_flag!r} 不合法（只允许小写字母、数字与下划线）")
    return errors


# --- 铺满世界 ----------------------------------------------------------------


def check_coverage(table: dict) -> list[str]:
    """区表必须无缝无叠地盖住整个世界。"""
    errors: list[str] = []
    regions = [r for r in table.get("regions", []) if isinstance(r, dict) and "z_min" in r]
    if not regions:
        return ["区表里没有可以排序的区"]

    ordered = sorted(regions, key=lambda r: float(r["z_min"]))

    if abs(float(ordered[0]["z_min"]) + WORLD_HALF_SIZE) > EPSILON:
        errors.append(
            f"区表没盖住世界北界：最北的区从 z={ordered[0]['z_min']} 开始，"
            f"应当从 z=-{WORLD_HALF_SIZE} 开始"
        )

    for previous, current in zip(ordered, ordered[1:]):
        previous_max = float(previous["z_max"])
        current_min = float(current["z_min"])
        if abs(previous_max - current_min) > EPSILON:
            if previous_max < current_min:
                errors.append(
                    f"区表有缝：{previous.get('id')} 结束于 z={previous_max}，"
                    f"{current.get('id')} 开始于 z={current_min}，"
                    f"中间 {current_min - previous_max} m 没有任何区"
                    "（玩家走进这段只能靠兜底定义，区的规则会各说各话）"
                )
            else:
                errors.append(
                    f"区表有重叠：{previous.get('id')} 结束于 z={previous_max}，"
                    f"{current.get('id')} 开始于 z={current_min}"
                )

    last_max = float(ordered[-1]["z_max"])
    if abs(last_max - WORLD_HALF_SIZE) > EPSILON:
        errors.append(
            f"区表没盖住世界南界：最南的区结束于 z={last_max}，"
            f"应当结束于 z={WORLD_HALF_SIZE}"
        )

    return errors


# --- 生成的资源 --------------------------------------------------------------


def parse_region_tres(path: Path) -> dict:
    """读一个区 .tres，返回 {字段: 值}。没写出来的字段不会出现在结果里。"""
    text = path.read_text(encoding="utf-8")
    section = text.split("[resource]", 1)[-1]

    fields: dict[str, object] = {}
    for line in section.splitlines():
        line = line.strip()
        match = re.match(r"^([a-z_]+)\s*=\s*(.+)$", line)
        if not match:
            continue
        key, raw = match.group(1), match.group(2).strip()
        fields.setdefault(key, _parse_value(raw))
    return fields


def _parse_value(raw: str):
    if raw.startswith('&"') and raw.endswith('"'):
        return raw[2:-1]
    if raw.startswith('"') and raw.endswith('"'):
        return raw[1:-1]
    color = re.match(r"^Color\(([^)]*)\)$", raw)
    if color:
        parts = [p.strip() for p in color.group(1).split(",")]
        numbers = [float(p) for p in parts[:3]]
        return tuple(numbers)
    try:
        return float(raw)
    except ValueError:
        return raw


def check_generated(
    table: dict,
    region_dir: Path = REGION_DIR,
    definition_path: Path = DEFINITION_PATH,
) -> list[str]:
    """生成的 .tres 必须与表逐字段一致，且目录里没有表外的残留。"""
    errors: list[str] = []
    expected_ids = {r["id"] for r in table.get("regions", []) if isinstance(r, dict) and "id" in r}
    defaults = parse_script_defaults(definition_path)

    for region in table.get("regions", []):
        if not isinstance(region, dict) or "id" not in region:
            continue
        region_id = region["id"]
        path = region_dir / f"{region_id}.tres"
        if not path.exists():
            errors.append(f"区 {region_id}: 缺少生成的资源 {path.name}（跑一次生成器）")
            continue
        errors.extend(_compare_region_tres(region_id, region, parse_region_tres(path), defaults))

    if region_dir.exists():
        for path in sorted(region_dir.glob("*.tres")):
            if path.stem not in expected_ids:
                errors.append(
                    f"多余的区资源 {path.name}：区表里没有它"
                    "（留着它 = 运行时照样会加载，而区表里没人知道它的存在）"
                )

    return errors


def _compare_region_tres(
    region_id: str, region: dict, actual: dict, defaults: dict
) -> list[str]:
    """一个区的 .tres 与表逐字段比对。"""
    errors: list[str] = []

    for field in REQUIRED_FIELDS:
        if field not in region:
            continue
        expected = region[field]
        if field == "ground_tint":
            expected = tuple(float(c) for c in expected)
        if field in actual:
            got = actual[field]
            if not _values_equal(expected, got):
                errors.append(
                    f"区 {region_id}: {field} 是 {got!r}，与表的 {expected!r} 不一致"
                )
            continue
        # 资源里没有这一行 = 它等于脚本默认值。
        # 只有当表里的值也等于默认值时才没事。
        if field not in defaults:
            continue
        if not _values_equal(expected, defaults[field]):
            errors.append(
                f"区 {region_id}: {field} 在资源里不存在（加载出来是脚本默认值 "
                f"{defaults[field]!r}），但表里写的是 {expected!r}"
                "（改了表却没重跑生成器）"
            )

    return errors


def _values_equal(expected, got) -> bool:
    if isinstance(expected, bool) or isinstance(got, bool):
        return bool(expected) == bool(got)
    if isinstance(expected, (int, float)) and isinstance(got, (int, float)):
        return abs(float(expected) - float(got)) <= EPSILON
    if isinstance(expected, (list, tuple)) and isinstance(got, (list, tuple)):
        if len(expected) != len(got):
            return False
        return all(_values_equal(a, b) for a, b in zip(expected, got))
    return str(expected) == str(got)


# --- 代码与表 ----------------------------------------------------------------


_EXPORT_RE = re.compile(r"@export var (\w+)\s*:\s*(\w+)\s*=\s*(.+?)\s*$")


def parse_script_defaults(path: Path = DEFINITION_PATH) -> dict:
    """从 RegionDefinition 的导出变量里读默认值。"""
    if not path.exists():
        return {}
    defaults: dict[str, object] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        match = _EXPORT_RE.match(line.strip())
        if not match:
            continue
        name, _type_name, raw = match.groups()
        defaults[name] = _parse_value(raw)
    return defaults


# 「规则字段」：区的玩法参数。
#
# **只有这些字段要等于脚本默认值**：
# id / 显示名 / 区间是「这个区是谁、在哪」，没法有默认值——
# 默认值只能是「一套通用规则」，而区表有洞时用的正是那套通用规则。
RULE_FIELDS = (
    "visibility_cap",
    "vegetation_density",
    "birch_ratio",
    "snag_ratio",
    "deadwood_ratio",
    "ground_tint",
    "ground_tint_amount",
    "threat_multiplier",
    "audio_zone",
)


def _default_region(table: dict) -> dict | None:
    for region in table.get("regions", []):
        if isinstance(region, dict) and region.get("id") == DEFAULT_REGION_ID:
            return region
    return None


def check_code_defaults(
    table: dict,
    definition_path: Path = DEFINITION_PATH,
    terrain_path: Path = TERRAIN_PATH,
) -> list[str]:
    """脚本默认值、兜底密度必须与「默认区」一致。"""
    errors: list[str] = []
    region = _default_region(table)
    if region is None:
        return [
            f"区表里没有默认区 `{DEFAULT_REGION_ID}`"
            "（区表有洞时运行时用的是脚本默认值，两者必须是同一套规则）"
        ]

    defaults = parse_script_defaults(definition_path)
    if not defaults:
        return [f"读不出 RegionDefinition 的默认值：{definition_path}"]

    for field in RULE_FIELDS:
        if field not in defaults or field not in region:
            continue
        expected = region[field]
        if field == "ground_tint":
            expected = tuple(float(c) for c in expected)
        if not _values_equal(expected, defaults[field]):
            errors.append(
                f"RegionDefinition.{field} 的默认值是 {defaults[field]!r}，"
                f"与默认区 `{DEFAULT_REGION_ID}` 的 {expected!r} 不一致"
                "（区表有洞时兜底用的那套规则，必须就是松木林那套）"
            )

    # TerrainField 的兜底植被密度也要等于默认区的密度上限。
    terrain_text = terrain_path.read_text(encoding="utf-8") if terrain_path.exists() else ""
    match = re.search(r"const DEFAULT_VEGETATION_DENSITY\s*:=\s*([-\d.]+)", terrain_text)
    if match is None:
        errors.append(f"读不出 TerrainField.DEFAULT_VEGETATION_DENSITY：{terrain_path}")
    elif not _values_equal(region.get("vegetation_density"), float(match.group(1))):
        errors.append(
            f"TerrainField.DEFAULT_VEGETATION_DENSITY 是 {match.group(1)}，"
            f"与默认区 `{DEFAULT_REGION_ID}` 的植被密度上限 "
            f"{region.get('vegetation_density')} 不一致"
        )

    return errors


def check_preset_alignment(table: dict, preset_path: Path = PRESET_PATH) -> list[str]:
    """管线 preset 的世界参数必须等于默认区那一套。"""
    errors: list[str] = []
    region = _default_region(table)
    if region is None:
        return [f"区表里没有默认区 `{DEFAULT_REGION_ID}`"]

    if not preset_path.exists():
        return [f"管线 preset 不存在：{preset_path}"]

    try:
        preset = json.loads(preset_path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError) as error:
        return [f"管线 preset 读不了：{preset_path}（{error}）"]

    vegetation = preset.get("world", {}).get("vegetation", {})
    pairs = (
        ("max_density", "vegetation_density"),
        ("birch_ratio", "birch_ratio"),
        ("snag_ratio", "snag_ratio"),
        ("deadwood_ratio", "deadwood_ratio"),
    )
    for preset_key, region_key in pairs:
        if preset_key not in vegetation:
            errors.append(f"管线 preset 少了 world.vegetation.{preset_key}")
            continue
        if region_key not in region:
            continue
        if not _values_equal(region[region_key], vegetation[preset_key]):
            errors.append(
                f"管线 preset 的 world.vegetation.{preset_key} 是 {vegetation[preset_key]}，"
                f"与默认区 `{DEFAULT_REGION_ID}` 的 {region_key}={region[region_key]} 不一致"
                "（同一个「松木林」在两处是两种松木林）"
            )

    return errors


# --- 门槛闭环 ----------------------------------------------------------------


def collect_device_flags(scene_dir: Path = SCENE_DIR) -> dict[str, list[str]]:
    """扫场景里装置会置上的世界旗标：旗标 → 装置 id 列表。"""
    found: dict[str, list[str]] = {}
    pattern = re.compile(r'^\s*sets_world_flag\s*=\s*&"([^"]+)"', re.M)
    device_pattern = re.compile(r'^\s*device_id\s*=\s*&"([^"]+)"', re.M)
    for path in sorted(scene_dir.rglob("*.tscn")):
        text = path.read_text(encoding="utf-8")
        flags = pattern.findall(text)
        if not flags:
            continue
        devices = device_pattern.findall(text)
        for flag in flags:
            found.setdefault(flag, []).extend(devices or [path.stem])
    return found


def collect_route_flags(route_table_path: Path = ROUTE_TABLE_PATH) -> set[str]:
    """路线表里的门槛旗标。

    **路线也有自己的门槛**（`docs/open-world-design.md` §2）：
    区开着不代表每条路都开着。所以「装置置上了旗标却没人用」这条检查，
    认的是「区或路线」两边。
    """
    flags: set[str] = set()
    if not route_table_path.exists():
        return flags
    try:
        parsed = json.loads(route_table_path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return flags
    for route in parsed.get("routes", []):
        if isinstance(route, dict) and route.get("gate_flag"):
            flags.add(str(route["gate_flag"]))
    return flags


def check_gates_closed(
    table: dict,
    scene_dir: Path = SCENE_DIR,
    route_table_path: Path = ROUTE_TABLE_PATH,
    script_dirs: tuple[Path, ...] | None = None,
) -> list[str]:
    """门槛旗标必须有装置能置上；装置置的旗标必须真被用着。

    **「用着」有两种**：当区/路线的门槛，或者**有代码读它**
    （世界事实，例如守林人的灯油倒进灯桩之后灯链常亮）。
    两种都不是的话，这个旗标是死的：写进去了，没人读，
    而那段代码看上去全对。
    """
    errors: list[str] = []
    gate_flags = {
        str(r.get("gate_flag", ""))
        for r in table.get("regions", [])
        if isinstance(r, dict) and r.get("gate_flag")
    }
    known_flags = gate_flags | collect_route_flags(route_table_path)
    known_flags |= collect_flag_reads(script_dirs)
    device_flags = collect_device_flags(scene_dir)

    for flag in sorted(gate_flags):
        if flag not in device_flags:
            errors.append(
                f"门槛旗标 `{flag}` 没有任何装置会置上"
                "（这个区永远进不去——旗标只能被装置修复这类事件打开）"
            )

    for flag in sorted(device_flags):
        if flag not in known_flags:
            errors.append(
                f"装置会置上旗标 `{flag}`，但没有区或路线把它当门槛用，"
                "也没有任何代码读它"
                "（要么在区表里给它派上用场，要么在代码里读它，要么把它删掉）"
            )

    return errors


# --- 区 ↔ 音频分区 -----------------------------------------------------------

#: 场景里的 location_id。分区靠它被激活（LocationTrigger）。
_LOCATION_ID_RE = re.compile(r'^\s*location_id\s*=\s*&"([^"]+)"', re.M)


def load_zone_table(path: Path = ZONE_TABLE_PATH) -> tuple[dict | None, list[str]]:
    """读音频分区表。返回 (表, 错误列表)。表为 None 表示读不了。"""
    if not path.exists():
        return None, [f"音频分区表不存在：{path}"]
    try:
        raw = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        return None, [f"音频分区表不是合法的 UTF-8：{path}（{error}）"]
    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as error:
        return None, [f"音频分区表不是合法的 JSON：{path}（{error}）"]
    if not isinstance(parsed, dict):
        return None, [f"音频分区表顶层不是对象：{path}"]
    if not isinstance(parsed.get("zones"), list):
        return None, [f"音频分区表里没有 zones 数组：{path}"]
    return parsed, []


def collect_location_ids(scene_dir: Path = SCENE_DIR) -> set[str]:
    """扫场景里 LocationTrigger 声明的 location_id。"""
    found: set[str] = set()
    if not scene_dir.exists():
        return found
    for path in sorted(scene_dir.rglob("*.tscn")):
        found.update(_LOCATION_ID_RE.findall(path.read_text(encoding="utf-8")))
    return found


def check_audio_zones(
    table: dict,
    zone_table_path: Path = ZONE_TABLE_PATH,
    scene_dir: Path = SCENE_DIR,
) -> list[str]:
    """区表与音频分区表要对得上。

    抓的是这两种**静默失效**——两种都不会让任何程序报错：

    1. **区指向的分区不存在**：区表写了一个分区表里没有的 id，
       这一区的专属声景就永远是静音的（运行时只能默默跳过）。
    2. **分区没人认领**：做了一份声景，却没有任何区的 ``audio_zone``
       指过来、也没有 ``location trigger`` 会激活它——白做一份功。

    另外两条细则：

    - ``audio_zone`` 不能指向全局分区：全局层任何时候都在，
      它不是一个区的专属声景。
    - 生态区分区里不能有**没有定位来源**的空间音源：
      位置分区有 ``location trigger`` 当锚点，生态区分区没有——
      声音会钉在世界原点。
    """
    errors: list[str] = []
    zone_table, zone_errors = load_zone_table(zone_table_path)
    if zone_table is None:
        return zone_errors

    zone_ids: dict[str, dict] = {}
    for zone in zone_table.get("zones", []):
        if not isinstance(zone, dict):
            continue
        zone_id = str(zone.get("zone_id", ""))
        if zone_id:
            zone_ids[zone_id] = zone
    global_zone_id = str(zone_table.get("global_zone_id", "global"))

    claimed: set[str] = set()
    for region in table.get("regions", []):
        if not isinstance(region, dict):
            continue
        label = f"区 {region.get('id', '?')}"
        audio_zone = region.get("audio_zone", "")
        if not isinstance(audio_zone, str):
            errors.append(f"{label}: audio_zone 必须是字符串")
            continue
        if not audio_zone:
            continue
        claimed.add(audio_zone)
        if audio_zone not in zone_ids:
            errors.append(
                f"{label}: audio_zone 指向 {audio_zone}，但音频分区表里没有这个分区"
                "（这一区的专属声景会一直是静音的）"
            )
            continue
        if audio_zone == global_zone_id:
            errors.append(
                f"{label}: audio_zone 不能指向全局分区 {global_zone_id}"
                "（全局层任何时候都在，它不是一个区的专属声景）"
            )
        for layer in zone_ids[audio_zone].get("layers", []):
            if not isinstance(layer, dict):
                continue
            if layer.get("spatial") and not layer.get("position_from_group"):
                errors.append(
                    f"{label}: 生态区分区 {audio_zone} 里的空间音源 {layer.get('id', '?')} "
                    "没有定位来源——生态区分区没有触发器可当锚点，声音会钉在原点"
                )

    location_ids = collect_location_ids(scene_dir)
    for zone_id in sorted(zone_ids):
        if zone_id == global_zone_id:
            continue
        if zone_id in claimed or zone_id in location_ids:
            continue
        errors.append(
            f"音频分区 {zone_id} 没有任何地方认领它"
            "（既没有区的 audio_zone 指过来，也没有 location trigger）——它永远不会被激活"
        )
    return errors


# --- 汇总 --------------------------------------------------------------------


def run_all(
    table_path: Path = TABLE_PATH,
    region_dir: Path = REGION_DIR,
    scene_dir: Path = SCENE_DIR,
    definition_path: Path = DEFINITION_PATH,
    terrain_path: Path = TERRAIN_PATH,
    preset_path: Path = PRESET_PATH,
    zone_table_path: Path = ZONE_TABLE_PATH,
    script_dirs: tuple[Path, ...] | None = None,
) -> list[str]:
    """跑完所有检查，返回问题列表（空 = 全过）。"""
    table, errors = load_table(table_path)
    if table is None:
        return errors

    errors.extend(check_table(table))
    errors.extend(check_coverage(table))
    errors.extend(check_generated(table, region_dir, definition_path))
    errors.extend(check_code_defaults(table, definition_path, terrain_path))
    errors.extend(check_preset_alignment(table, preset_path))
    errors.extend(check_gates_closed(table, scene_dir, script_dirs=script_dirs))
    errors.extend(check_audio_zones(table, zone_table_path, scene_dir))
    return errors


def main() -> int:
    errors = run_all()
    if errors:
        print(f"生态区表自检：{len(errors)} 个问题")
        for index, error in enumerate(errors, 1):
            print(f"  {index}. {error}")
        return 1
    print("生态区表自检：通过")
    print("  · 区表本身合法（区间、比例、取值范围、门槛配对）")
    print("  · 区表无缝无叠地铺满整个世界")
    print("  · 生成的资源与表逐字段一致，目录里没有残留")
    print("  · 脚本默认值、兜底密度与默认区一致")
    print("  · 管线 preset 的世界参数与默认区一致")
    print("  · 门槛旗标都有装置能置上，装置置的旗标都被区用着")
    print("  · 区指向的音频分区存在，音频分区也都有人认领")
    return 0


if __name__ == "__main__":
    sys.exit(main())
