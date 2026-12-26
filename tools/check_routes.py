"""路线表自检。

背景
----
``docs/open-world-design.md`` §2 要求「每个区至少两条连接相邻区域的路线」，
而雾林一直只有岭隘口一条——那一格从设计稿写下起就是空的。

这一轮补上第二条：**西坡的碎石沟**。路线表是
``game/resources/routes/routes.json``（单一事实源），
``game/tools/build_routes.gd`` 读它生成 ``res://resources/routes/*.tres``，
本脚本读**同一份**文件做一致性校验——两边读同一份表，
路线不会「表里一份、运行时另一份」。

检查项
------
1. **表本身合法**：schema、路线 id 合法且唯一、显示名非空、
   中线至少两个点、宽与清林半径为正、挖深不为负、世界坐标在图内。
2. **外键闭环**：``region_id`` 必须指向区表里真实存在的区；
   而且路线的中线**必须穿过那个区的边界**（区内有���、区外有点）——
   不穿过的路连着谁？它会静静待在一个不属于它的位置上。
3. **每个区至少两条路线**：把 ``open-world-design.md`` §2 那条设计要求
   变成机器检查。少一条就报错，而不是等人想起来。
4. **门槛闭环**：路线的门槛旗标必须有装置能置上；
   装置置上的旗标必须真被某个区或某条路线当门槛用。
5. **生成结果与表一致**：每条路线都有 ``.tres``，逐字段相同（含中线）；
   目录里没有表外的残留资源。

跑法
----
    python tools/check_routes.py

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

ROUTE_DIR = REPO_ROOT / "game" / "resources" / "routes"
TABLE_PATH = ROUTE_DIR / "routes.json"
REGION_TABLE_PATH = REPO_ROOT / "game" / "resources" / "regions" / "regions.json"
SCENE_DIR = REPO_ROOT / "game" / "scenes"

EXPECTED_SCHEMA = "world-routes/1"

# 世界边长（米）。取自 TerrainField.DEFAULT_SIZE（1 km × 1 km 的世界）。
WORLD_HALF_SIZE = 512.0

# 路线 id 合法形态。
ROUTE_ID_RE = re.compile(r"^[a-z][a-z0-9_]*$")

# 世界旗标合法形态。
FLAG_RE = re.compile(r"^[a-z][a-z0-9_]*$")

# 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
# 留一点余量是为了不因浮点表示差异误报。
EPSILON = 1e-6

# 每个区至少几条路线（docs/open-world-design.md §2）。
MIN_ROUTES_PER_REGION = 2

# RouteDefinition 的导出字段默认值。
#
# **这条表是闸门的一部分**：Godot 的 ResourceSaver 不写「等于脚本默认值」的字段，
# 所以「资源里少了一行」本身不是错——只有当表里的值与脚本默认值不同时才是错。
# 少了一行 → 加载出来的是脚本默认值 → 必须与表一致。
ROUTE_DEFAULTS: dict[str, object] = {
    "id": "",
    "display_name": "",
    "region_id": "",
    "gate_flag": "",
    "gate_message": "",
    "width": 9.0,
    "clear_radius": 4.2,
    "carve_depth": 0.0,
    "carve_width": 6.0,
    "region_z_min": 0.0,
    "region_z_max": 0.0,
}


# --- 表 ----------------------------------------------------------------------


def load_table(path: Path | None = None) -> tuple[dict | None, list[str]]:
    """读路线表。返回 (表, 错误列表)。表为 None 表示读不了。

    路径默认在**调用时**从模块变量上取：写成默认参数的话值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效。
    """
    path = path if path is not None else TABLE_PATH
    if not path.exists():
        return None, [f"路线表不存在：{path}"]

    try:
        raw = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        return None, [f"路线表不是合法的 UTF-8：{path}（{error}）"]

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as error:
        return None, [f"路线表不是合法的 JSON：{path}（{error}）"]

    if not isinstance(parsed, dict):
        return None, [f"路线表顶层不是对象：{path}"]

    schema = parsed.get("schema")
    if schema != EXPECTED_SCHEMA:
        return None, [f"路线表 schema 是 {schema!r}，期望 {EXPECTED_SCHEMA!r}"]

    routes = parsed.get("routes")
    if not isinstance(routes, list):
        return None, ["路线表里没有 routes 数组"]
    if not routes:
        return None, ["路线表是空的：一条路线都没有"]

    return parsed, []


def check_table(table: dict) -> list[str]:
    """表本身的合法性。"""
    errors: list[str] = []
    seen: set[str] = set()

    for index, route in enumerate(table.get("routes", [])):
        label = f"routes[{index}]"
        if not isinstance(route, dict):
            errors.append(f"{label}: 不是对象")
            continue

        route_id = route.get("id")
        if not isinstance(route_id, str) or not route_id:
            errors.append(f"{label}: id 缺失或不是字符串")
            continue
        label = f"路线 {route_id}"

        if not ROUTE_ID_RE.match(route_id):
            errors.append(f"{label}: id 不合法（只允许小写字母、数字与下划线，且以字母开头）")
        if route_id in seen:
            errors.append(f"{label}: id 重复")
        seen.add(route_id)

        if not str(route.get("display_name", "")).strip():
            errors.append(f"{label}: display_name 为空")

        region_id = route.get("region_id")
        if not isinstance(region_id, str) or not region_id:
            errors.append(f"{label}: region_id 缺失或不是字符串")

        errors.extend(_check_gate(label, route))
        errors.extend(_check_numbers(label, route))
        errors.extend(_check_points(label, route))

    return errors


def _check_gate(label: str, route: dict) -> list[str]:
    """门槛旗标与提示必须同时有或同时没有。

    有旗标没提示 = 玩家撞上一条关着的路却不知道为什么
    （open-world-design §8：临时边界必须有世界内反馈）。
    """
    errors: list[str] = []
    gate_flag = route.get("gate_flag", "")
    gate_message = route.get("gate_message", "")

    if not isinstance(gate_flag, str):
        errors.append(f"{label}: gate_flag 必须是字符串")
        gate_flag = ""
    if not isinstance(gate_message, str):
        errors.append(f"{label}: gate_message 必须是字符串")
        gate_message = ""

    if bool(gate_flag) != bool(gate_message.strip()):
        errors.append(
            f"{label}: gate_flag 与 gate_message 必须同时填写或同时留空"
            "（门槛没有世界内反馈，等于一堵透明墙）"
        )
    if gate_flag and not FLAG_RE.match(gate_flag):
        errors.append(f"{label}: gate_flag {gate_flag!r} 不合法（只允许小写字母、数字与下划线）")
    return errors


def _check_numbers(label: str, route: dict) -> list[str]:
    errors: list[str] = []
    for name in ("width", "clear_radius"):
        value = route.get(name)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            errors.append(f"{label}: {name} 必须是数字（现在是 {value!r}）")
            continue
        if float(value) <= 0.0:
            errors.append(f"{label}: {name} 是 {value}，必须大于 0")
    carve_depth = route.get("carve_depth", 0.0)
    if isinstance(carve_depth, bool) or not isinstance(carve_depth, (int, float)):
        errors.append(f"{label}: carve_depth 必须是数字（现在是 {carve_depth!r}）")
    elif float(carve_depth) < 0.0:
        errors.append(f"{label}: carve_depth 是 {carve_depth}，不能是负的（负的会把地面抬起来）")
    # carve_width 只在真的要挖的时候才有意义：
    # 不挖的路（走的是现成的隘口）宽度写 0 是声明，不是错。
    carve_width = route.get("carve_width", 0.0)
    if isinstance(carve_width, bool) or not isinstance(carve_width, (int, float)):
        errors.append(f"{label}: carve_width 必须是数字（现在是 {carve_width!r}）")
    elif float(carve_depth) > 0.0 and float(carve_width) <= 0.0:
        errors.append(
            f"{label}: carve_depth 是 {carve_depth}（要挖），"
            f"carve_width 却是非正数（挖多宽？）"
        )
    return errors


def _check_points(label: str, route: dict) -> list[str]:
    """中线：至少两个点，每个点是一对数字，且在图内。"""
    errors: list[str] = []
    points = route.get("points")
    if not isinstance(points, list):
        errors.append(f"{label}: points 必须是数组")
        return errors
    if len(points) < 2:
        errors.append(f"{label}: points 至少要有两个点（一条线要有头有尾）")
        return errors
    for index, point in enumerate(points):
        point_label = f"{label} 的第 {index + 1} 个点"
        if not isinstance(point, list) or len(point) < 2:
            errors.append(f"{point_label}: 必须是 [x, z] 两个数字")
            continue
        for axis, value in zip(("x", "z"), point[:2]):
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                errors.append(f"{point_label}: {axis} 必须是数字（现在是 {value!r}）")
                continue
            if abs(float(value)) > WORLD_HALF_SIZE + EPSILON:
                errors.append(
                    f"{point_label}: {axis} 是 {value}，超出了世界范围"
                    f"（-{WORLD_HALF_SIZE}..{WORLD_HALF_SIZE}）"
                )
    return errors


# --- 外键 --------------------------------------------------------------------


def load_regions(path: Path | None = None) -> dict[str, dict]:
    """区表 → {region_id: 区}。读不到就返回空字典。"""
    path = path if path is not None else REGION_TABLE_PATH
    if not path.exists():
        return {}
    try:
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return {}
    regions: dict[str, dict] = {}
    for region in parsed.get("regions", []):
        if isinstance(region, dict) and isinstance(region.get("id"), str):
            regions[region["id"]] = region
    return regions


def _region_bounds(region: dict) -> tuple[float, float]:
    return float(region.get("z_min", 0.0)), float(region.get("z_max", 0.0))


def check_foreign_keys(table: dict, regions: dict[str, dict] | None = None) -> list[str]:
    """区表的外键，以及「路线必须真的穿过那个区的边界」。

    这一条抓的是最阴的一类错：**路线写在一个区的名下，却连着别的区**。
    程序不会报错，路线就静静地待在错的地方——
    玩家在雾林里找不到第二条路，而它明明「属于雾林」。
    """
    errors: list[str] = []
    if regions is None:
        regions = load_regions()

    for index, route in enumerate(table.get("routes", [])):
        if not isinstance(route, dict):
            continue
        route_id = route.get("id")
        label = f"路线 {route_id}" if isinstance(route_id, str) else f"routes[{index}]"

        region_id = route.get("region_id")
        if not isinstance(region_id, str) or not region_id:
            continue
        region = regions.get(region_id)
        if region is None:
            errors.append(
                f"{label}: region_id 指向 {region_id!r}，区表里没有这个区"
                "（路线会挂在一个不存在的区上，永远没人认领）"
            )
            continue

        points = route.get("points")
        if not isinstance(points, list) or len(points) < 2:
            continue
        z_min, z_max = _region_bounds(region)
        inside = 0
        outside = 0
        for point in points:
            if not isinstance(point, list) or len(point) < 2:
                continue
            z = point[1]
            if isinstance(z, bool) or not isinstance(z, (int, float)):
                continue
            if z_min - EPSILON <= float(z) < z_max:
                inside += 1
            else:
                outside += 1
        if inside == 0 or outside == 0:
            errors.append(
                f"{label}: 中线没有穿过区 {region_id} 的边界"
                f"（区内 {inside} 个点、区外 {outside} 个点）"
                "——一条连着相邻区的路，两头都得在边界那一侧"
            )

    return errors


def check_route_count(table: dict, regions: dict[str, dict] | None = None) -> list[str]:
    """每个区至少两条路线（docs/open-world-design.md §2）。

    **这条设计要求由机器守着**：少一条就报错，而不是等人想起来。

    数的是「穿过这个区边界的路线」：路线写在它通向的区名下，
    但从相邻区那边看，它同样是通进这个区的路——
    玩家站在松木林里能走进雾林，走的是同一条路。
    """
    errors: list[str] = []
    if regions is None:
        regions = load_regions()

    counts: dict[str, int] = {region_id: 0 for region_id in regions}
    for route in table.get("routes", []):
        if not isinstance(route, dict):
            continue
        points = route.get("points")
        if not isinstance(points, list) or len(points) < 2:
            continue
        zs = [
            float(point[1])
            for point in points
            if isinstance(point, list)
            and len(point) >= 2
            and isinstance(point[1], (int, float))
            and not isinstance(point[1], bool)
        ]
        if not zs:
            continue
        for region_id, region in regions.items():
            z_min, z_max = _region_bounds(region)
            inside = any(z_min - EPSILON <= z < z_max for z in zs)
            outside = any(z < z_min - EPSILON or z >= z_max for z in zs)
            if inside and outside:
                counts[region_id] += 1

    for region_id, count in sorted(counts.items()):
        if count < MIN_ROUTES_PER_REGION:
            errors.append(
                f"区 {region_id} 只有 {count} 条路线，"
                f"少于 {MIN_ROUTES_PER_REGION} 条"
                "（docs/open-world-design.md §2：每个区至少两条连接相邻区域的路线）"
            )
    return errors


# --- 门槛闭环 ----------------------------------------------------------------


def collect_device_flags(scene_dir: Path | None = None) -> dict[str, list[str]]:
    """扫场景里装置会置上的世界旗标：旗标 → 装置 id 列表。"""
    scene_dir = scene_dir if scene_dir is not None else SCENE_DIR
    found: dict[str, list[str]] = {}
    pattern = re.compile(r'^\s*sets_world_flag\s*=\s*&"([^"]+)"', re.M)
    device_pattern = re.compile(r'^\s*device_id\s*=\s*&"([^"]+)"', re.M)
    if not scene_dir.exists():
        return found
    for path in sorted(scene_dir.rglob("*.tscn")):
        text = path.read_text(encoding="utf-8")
        flags = pattern.findall(text)
        if not flags:
            continue
        devices = device_pattern.findall(text)
        for flag in flags:
            found.setdefault(flag, []).extend(devices or [path.stem])
    return found


def check_gates_closed(
    table: dict,
    scene_dir: Path | None = None,
    region_table: dict | None = None,
    script_dirs: tuple[Path, ...] | None = None,
) -> list[str]:
    """路线门槛旗标必须有装置能置上；装置置的旗标必须真被用着。

    **区的旗标不在这里管**（那是 ``tools/check_world_regions.py`` 的事），
    但「装置置了旗标却没人用」这一条两边都要管：
    多出来一个没人用的旗标，多半是有人写了个装置却忘了接上。

    **「用着」有两种**：当区/路线的门槛，或者**有代码读它**
    （世界事实，例如守林人的灯油倒进灯桩之后灯链常亮）。
    """
    errors: list[str] = []
    route_flags = {
        str(route.get("gate_flag", ""))
        for route in table.get("routes", [])
        if isinstance(route, dict) and route.get("gate_flag")
    }
    device_flags = collect_device_flags(scene_dir)

    for flag in sorted(route_flags):
        if flag not in device_flags:
            errors.append(
                f"路线门槛旗标 `{flag}` 没有任何装置会置上"
                "（这条路永远走不通——旗标只能被绞盘这类东西打开）"
            )

    region_flags: set[str] = set()
    if region_table:
        for region in region_table.get("regions", []):
            if isinstance(region, dict) and region.get("gate_flag"):
                region_flags.add(str(region["gate_flag"]))

    for flag in sorted(device_flags):
        if flag in route_flags or flag in region_flags:
            continue
        if flag in collect_flag_reads(script_dirs):
            continue
        errors.append(
            f"装置会置上旗标 `{flag}`，但没有区或路线把它当门槛用，"
            "也没有任何代码读它"
            "（要么在路线表里给它派上用场，要么在代码里读它，要么把它删掉）"
        )

    return errors


# --- 生成的资源 --------------------------------------------------------------


def parse_route_tres(path: Path) -> dict:
    """读一个路线 .tres，返回 {字段: 值}。没写出来的字段不会出现在结果里。"""
    text = path.read_text(encoding="utf-8")
    section = text.split("[resource]", 1)[-1]

    fields: dict[str, object] = {}
    for line in section.splitlines():
        line = line.strip()
        match = re.match(r"^([a-z_]+)\s*=\s*(.+)$", line)
        if not match:
            continue
        key, raw = match.group(1), match.group(2).strip()
        if key == "points":
            continue
        fields.setdefault(key, _parse_value(raw))

    points_match = re.search(r"points\s*=\s*PackedVector2Array\(([^)]*)\)", section)
    if points_match:
        fields["points"] = _parse_points(points_match.group(1))
    return fields


def _parse_points(raw: str) -> list[tuple[float, float]]:
    """``PackedVector2Array(-196, -352, -205, -378)`` → [(-196.0, -352.0), ...]。

    **Godot 写出来的是扁平的数字序列**：两个数一个点。
    """
    numbers: list[float] = []
    for piece in raw.split(","):
        piece = piece.strip()
        if not piece:
            continue
        try:
            numbers.append(float(piece))
        except ValueError:
            continue
    return [(numbers[i], numbers[i + 1]) for i in range(0, len(numbers) - 1, 2)]


def _parse_value(raw: str):
    if raw.startswith('&"') and raw.endswith('"'):
        return raw[2:-1]
    if raw.startswith('"') and raw.endswith('"'):
        return raw[1:-1]
    try:
        return float(raw)
    except ValueError:
        return raw


def check_generated(table: dict, route_dir: Path | None = None) -> list[str]:
    """生成的资源必须与表逐字段一致，且没有表外的残留。"""
    route_dir = route_dir if route_dir is not None else ROUTE_DIR
    errors: list[str] = []
    expected: list[str] = []

    for route in table.get("routes", []):
        if not isinstance(route, dict):
            continue
        route_id = route.get("id")
        if not isinstance(route_id, str) or not route_id:
            continue
        expected.append(route_id)

        path = route_dir / f"{route_id}.tres"
        if not path.exists():
            errors.append(f"路线 {route_id} 缺少资源：{path}（跑一次生成器）")
            continue

        fields = parse_route_tres(path)
        for key, table_value in (
            ("id", route_id),
            ("display_name", route.get("display_name", "")),
            ("region_id", route.get("region_id", "")),
            ("gate_flag", route.get("gate_flag", "")),
            ("gate_message", route.get("gate_message", "")),
            ("width", route.get("width", 9.0)),
            ("clear_radius", route.get("clear_radius", 4.2)),
            ("carve_depth", route.get("carve_depth", 0.0)),
            ("carve_width", route.get("carve_width", 6.0)),
        ):
            # 资源里没写的字段 = 脚本默认值（Godot 不写等于默认值的字段）。
            got = fields.get(key, ROUTE_DEFAULTS.get(key))
            if isinstance(table_value, (int, float)) and not isinstance(table_value, bool):
                if got is None or abs(float(got) - float(table_value)) > 1e-4:
                    errors.append(
                        f"路线 {route_id}: 资源里的 {key} 是 {got!r}，"
                        f"与表的 {table_value!r} 不一致（改了表却忘了重跑生成器）"
                    )
            else:
                got_text = "" if got is None else str(got)
                if got_text != str(table_value):
                    errors.append(
                        f"路线 {route_id}: 资源里的 {key} 是 {got_text!r}，"
                        f"与表的 {table_value!r} 不一致（改了表却忘了重跑生成器）"
                    )

        # 中线单独比：它是一个点列，逐字段那套比不了。
        table_points = [
            (float(point[0]), float(point[1]))
            for point in route.get("points", [])
            if isinstance(point, list) and len(point) >= 2
        ]
        got_points = fields.get("points") or []
        if len(got_points) != len(table_points) or any(
            abs(got[0] - want[0]) > 1e-4 or abs(got[1] - want[1]) > 1e-4
            for got, want in zip(got_points, table_points)
        ):
            errors.append(
                f"路线 {route_id}: 资源里的中线是 {got_points!r}，"
                f"与表的 {table_points!r} 不一致（改了表却忘了重跑生成器）"
            )

    if route_dir.exists():
        for tres in sorted(route_dir.glob("*.tres")):
            if tres.stem not in expected:
                errors.append(
                    f"多余的路线资源 {tres.name}：路线表里没有它"
                    "（留着它 = 运行时照样会加载，而表里已经没人知道它的存在）"
                )

    return errors


# --- 入口 --------------------------------------------------------------------


def run_all(
    table_path: Path | None = None,
    route_dir: Path | None = None,
    region_table_path: Path | None = None,
    scene_dir: Path | None = None,
) -> list[str]:
    """跑全部检查。返回错误列表（空 = 全过）。

    参数默认在**调用时**从模块变量上取，不写进函数签名：
    写成默认参数的话，值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效（退出码那类用例会假通过）。
    """
    table_path = table_path if table_path is not None else TABLE_PATH
    route_dir = route_dir if route_dir is not None else ROUTE_DIR
    region_table_path = (
        region_table_path if region_table_path is not None else REGION_TABLE_PATH
    )
    scene_dir = scene_dir if scene_dir is not None else SCENE_DIR

    table, errors = load_table(table_path)
    if table is None:
        return errors

    regions = load_regions(region_table_path)
    region_table = None
    if region_table_path.exists():
        try:
            region_table = json.loads(region_table_path.read_text(encoding="utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            region_table = None

    errors.extend(check_table(table))
    errors.extend(check_foreign_keys(table, regions))
    errors.extend(check_route_count(table, regions))
    errors.extend(check_gates_closed(table, scene_dir, region_table))
    errors.extend(check_generated(table, route_dir))
    return errors


def main(argv: list[str]) -> int:
    errors = run_all()
    if not errors:
        print("路线表检查：全部通过")
        return 0
    print(f"路线表检查：发现 {len(errors)} 处问题")
    for error in errors:
        print(f"  {error}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
