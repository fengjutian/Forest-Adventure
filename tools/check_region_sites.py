"""生态区地点表自检。

背景
----
雾林是设计里就有的第二生态区，但原先**只有规则没有内容**：
区表给了它能见度上限、植被构成、地表色调与威胁倍率，
而 ``docs/open-world-design.md`` §2.2 那张表里的
「次级地标」「资源点」「安全据点」全是空的——
玩家走进雾林，除了雾和狼，什么也遇不上。

这一轮补上**地标、资源点与安全据点**。地点表是
``game/resources/sites/sites.json``（单一事实源），
``game/tools/build_region_sites.gd`` 读它生成 ``res://resources/sites/*.tres``，
本脚本读**同一份**文件做一致性校验——两边读同一份表，
地点不会「表里一份、运行时另一份」。

检查项
------
1. **表本身合法**：schema、地点 id 合法且唯一、kind 只有三种、
   坐标与半径是合法数字、世界坐标在图内。
2. **外键闭环**：
   - 每条地点的 ``region_id`` 必须指向区表里真实存在的区；
   - 每条地点的 **z 坐标必须落在它所属区的 z 区间内**。
     这一条抓的是「写在雾林名下的地点其实摆在松木林里」——
     位置错了以后没有任何程序会报错，地点就静静地待错地方；
   - 资源点的 ``item_id`` 必须指向真实存在的物品资源；
   - **发现奖励里的每个物品也必须真实存在**——
     发了不存在的物品，背包里会多出一样没有定义的东西。
3. **三种地点各有必填字段**：地标要 discovery_text（否则发现了没话说），
   资源点要 item_id 与 amount（否则采了没东西），
   据点要 discovery_text 与 rest_prompt（否则歇不了脚）。
   **三种互斥**：地标带 item_id、资源点带 discovery_text、
   据点带 item_id 都是写错了。
4. **发现奖励只属于地标**：资源点与据点带 reward_items 报错。
   运行时只有 ``RegionSites._build_landmark`` 会把奖励挂到发现触发器上，
   据点与资源点那两处压根不读这个字段——表里写了也不会有人发。
   这条抓的是「声明了但没实现」：表看着有奖励，玩家走到那儿什么也没拿到。
5. **生成结果与表一致**：每个地点都有 ``.tres``，逐字段相同；
   目录里没有表外的残留资源。

跑法
----
    python tools/check_region_sites.py

退出码：0 = 全过；1 = 有问题（逐条打印）。也可用
``python -m pytest tools/tests -q`` 跑同一套断言。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

SITE_DIR = REPO_ROOT / "game" / "resources" / "sites"
TABLE_PATH = SITE_DIR / "sites.json"
REGION_TABLE_PATH = REPO_ROOT / "game" / "resources" / "regions" / "regions.json"
ITEM_DIR = REPO_ROOT / "game" / "resources" / "items"

EXPECTED_SCHEMA = "region-sites/1"

# 世界边长（米）。取自 TerrainField.DEFAULT_SIZE（1 km × 1 km 的世界）。
WORLD_HALF_SIZE = 512.0

# 地点 id 合法形态。
SITE_ID_RE = re.compile(r"^[a-z][a-z0-9_]*$")

# 三种地点。
#
# **新增一种 kind 的规矩**（这张表就是规矩的落点）：
# 一要有**确实不同的行为**（不是同一套行为的开关）；
# 二要有**显式的必填字段**，让闸门能查「声明了但没实现」；
# 三要**把互斥关系写进 KIND_FIELDS**。
# 分类本身不是问题——「这一条属于哪类」的判断在两处跑偏才是问题，
# 而那个判断只有一份（在 RegionSite.is_landmark() / is_resource() / is_camp()）。
KINDS = ("landmark", "resource", "camp")

# 每种地点的必填字段与互斥字段。
#
# 地标：发现时读到的一段话，以及发现时可能给的物品（reward_items）。
# 资源点：采出来的东西（item_id 与 amount），以及交互提示语（prompt）。
# 据点：发现文案（同地标——它也要被发现、记存档、上地图）+ 歇脚的提示语（rest_prompt）。
#
# **reward_items 只属于地标**：运行时只有 `_build_landmark` 把它挂到发现触发器上。
# 资源点与据点那两处不读这个字段——表里写了也不会有人发，
# 所以这里把它们列进 forbidden：让「声明了但没实现」在闸门这里就红。
KIND_FIELDS: dict[str, dict[str, tuple[str, ...]]] = {
    "landmark": {
        "required": ("discovery_text",),
        "forbidden": ("item_id", "amount", "prompt", "rest_prompt"),
    },
    "resource": {
        "required": ("item_id", "amount"),
        "forbidden": ("discovery_text", "rest_prompt", "reward_items"),
    },
    "camp": {
        "required": ("discovery_text", "rest_prompt"),
        "forbidden": ("item_id", "amount", "prompt", "reward_items"),
    },
}

# 互斥字段的额外说明（按字段名取）。
#
# 「不该有的字段」这句太笼统，玩家看不懂自己错在哪。
_FORBIDDEN_HINTS: dict[str, str] = {
    "reward_items": (
        "只有地标会在发现时发东西——资源点与据点那两处压根不读这个字段，"
        "表里写了也不会有人发"
    ),
}


# 浮点容差。生成器原样写入，不做取整，所以理论上应当完全相等；
# 留一点余量是为了不因浮点表示差异误报。
EPSILON = 1e-6

# RegionSite 的导出字段默认值。
#
# **这条表是闸门的一部分**：Godot 的 ResourceSaver 不写「等于脚本默认值」的字段，
# 所以「资源里少了一行」本身不是错——只有当表里的值与脚本默认值不同时才是错。
# 少了一行 → 加载出来的是脚本默认值 → 必须与表一致。
# （与 tools/check_world_regions.py 里 RegionDefinition 的那张表同一道理。）
SITE_DEFAULTS: dict[str, object] = {
    "id": "",
    "region_id": "",
    "kind": "",
    "display_name": "",
    "x": 0.0,
    "z": 0.0,
    "radius": 8.0,
    "discovery_text": "",
    "item_id": "",
    "amount": 1,
    "prompt_text": "采集",
    "rest_prompt": "歇一会儿",
    "reward_items": [],
}


# --- 表 ----------------------------------------------------------------------


def load_table(path: Path | None = None) -> tuple[dict | None, list[str]]:
    """读地点表。返回 (表, 错误列表)。表为 None 表示读不了。

    路径默认在**调用时**从模块变量上取：写成默认参数的话值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效。
    """
    path = path if path is not None else TABLE_PATH
    if not path.exists():
        return None, [f"地点表不存在：{path}"]

    try:
        raw = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        return None, [f"地点表不是合法的 UTF-8：{path}（{error}）"]

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as error:
        return None, [f"地点表不是合法的 JSON：{path}（{error}）"]

    if not isinstance(parsed, dict):
        return None, [f"地点表顶层不是对象：{path}"]

    schema = parsed.get("schema")
    if schema != EXPECTED_SCHEMA:
        return None, [f"地点表 schema 是 {schema!r}，期望 {EXPECTED_SCHEMA!r}"]

    sites = parsed.get("sites")
    if not isinstance(sites, list):
        return None, ["地点表里没有 sites 数组"]
    if not sites:
        return None, ["地点表是空的：一个地点都没有"]

    return parsed, []


def check_table(table: dict) -> list[str]:
    """表本身的合法性。"""
    errors: list[str] = []
    seen: set[str] = set()

    for index, site in enumerate(table.get("sites", [])):
        label = f"sites[{index}]"
        if not isinstance(site, dict):
            errors.append(f"{label}: 不是对象")
            continue

        site_id = site.get("id")
        if not isinstance(site_id, str) or not site_id:
            errors.append(f"{label}: id 缺失或不是字符串")
            continue
        label = f"地点 {site_id}"

        if not SITE_ID_RE.match(site_id):
            errors.append(f"{label}: id 不合法（只允许小写字母、数字与下划线，且以字母开头）")
        if site_id in seen:
            errors.append(f"{label}: id 重复")
        seen.add(site_id)

        if not str(site.get("display_name", "")).strip():
            errors.append(f"{label}: display_name 为空")

        kind = site.get("kind")
        if kind not in KINDS:
            errors.append(f"{label}: kind 是 {kind!r}，只允许 {KINDS}")
            # 种类不对，下面按种类查必填字段没有意义。
            continue

        errors.extend(_check_numbers(label, site))
        errors.extend(_check_kind_fields(label, site, kind))

    return errors


def _check_numbers(label: str, site: dict) -> list[str]:
    errors: list[str] = []
    for name in ("x", "z", "radius"):
        value = site.get(name)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            errors.append(f"{label}: {name} 必须是数字（现在是 {value!r}）")
            continue
        if name == "radius" and float(value) <= 0.0:
            errors.append(f"{label}: radius 是 {value}，必须大于 0")
        if name != "radius" and abs(float(value)) > WORLD_HALF_SIZE + EPSILON:
            errors.append(
                f"{label}: {name} 是 {value}，超出了世界范围（-{WORLD_HALF_SIZE}..{WORLD_HALF_SIZE}）"
            )
    return errors


def _check_kind_fields(label: str, site: dict, kind: str) -> list[str]:
    """每种地点各有必填字段，且互斥。"""
    errors: list[str] = []
    spec = KIND_FIELDS[kind]
    required = spec["required"]
    forbidden = spec["forbidden"]

    for field in required:
        value = site.get(field)
        if field == "amount":
            if isinstance(value, bool) or not isinstance(value, int) or value <= 0:
                errors.append(f"{label}: amount 必须是正整数（现在是 {value!r}）")
            continue
        if not str(value or "").strip():
            errors.append(f"{label}: {field} 为空")

    for field in forbidden:
        if field in site and str(site.get(field) or "").strip():
            hint = _FORBIDDEN_HINTS.get(
                field,
                "地标是发现时读到的一段话，资源点是采出来的东西，据点是歇脚时说的话",
            )
            errors.append(
                f"{label}: {field} 是「{kind}」不该有的字段（{hint}）"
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


def load_item_ids(path: Path | None = None) -> set[str]:
    """所有物品资源的 id。"""
    path = path if path is not None else ITEM_DIR
    ids: set[str] = set()
    if not path.exists():
        return ids
    for tres in sorted(path.glob("*.tres")):
        match = re.search(r'^\s*id\s*=\s*&"([^"]+)"', tres.read_text(encoding="utf-8"), re.M)
        if match:
            ids.add(match.group(1))
    return ids


def check_foreign_keys(
    table: dict,
    regions: dict[str, dict] | None = None,
    item_ids: set[str] | None = None,
) -> list[str]:
    """区与物品的外键，以及「位置必须在所属区内」。

    这一条抓的是最阴的一类错：**地点写在一个区的名下，却摆在别的区的地里**。
    程序不会报错，地点就静静地待在错的地方——
    玩家在雾林里找不到它，而它明明「属于雾林」。
    """
    errors: list[str] = []
    if regions is None:
        regions = load_regions()
    if item_ids is None:
        item_ids = load_item_ids()

    for index, site in enumerate(table.get("sites", [])):
        if not isinstance(site, dict):
            continue
        site_id = site.get("id")
        label = f"地点 {site_id}" if isinstance(site_id, str) else f"sites[{index}]"

        region_id = site.get("region_id")
        if not isinstance(region_id, str) or not region_id:
            errors.append(f"{label}: region_id 缺失或不是字符串")
            continue
        region = regions.get(region_id)
        if region is None:
            errors.append(
                f"{label}: region_id 指向 {region_id!r}，区表里没有这个区"
                "（地点会挂在一个不存在的区上，永远没人认领）"
            )
            continue

        z = site.get("z")
        if isinstance(z, (int, float)) and not isinstance(z, bool):
            z_min = float(region.get("z_min", 0.0))
            z_max = float(region.get("z_max", 0.0))
            if not (z_min - EPSILON <= float(z) < z_max - EPSILON):
                errors.append(
                    f"{label}: z={z} 不在区 {region_id} 的区间 [{z_min}, {z_max}) 内"
                    "（地点摆在别的区的地里，程序不会报错但它就是找不到）"
                )

        if site.get("kind") == "resource":
            item_id = site.get("item_id")
            if isinstance(item_id, str) and item_id and item_id not in item_ids:
                errors.append(
                    f"{label}: item_id 指向 {item_id!r}，"
                    f"但 game/resources/items/ 里没有这个物品"
                    "（采一次给不出东西）"
                )

    return errors


def check_rewards(table: dict, item_ids: set[str] | None = None) -> list[str]:
    """发现奖励：形状要对，物品要真的存在。

    **这一条抓的是「发了不存在的物品」**：背包里多出一样没有定义的东西，
    玩家捡到它时游戏什么也做不了，而任务目标还在等它。
    """
    errors: list[str] = []
    if item_ids is None:
        item_ids = load_item_ids()

    for index, site in enumerate(table.get("sites", [])):
        if not isinstance(site, dict):
            continue
        site_id = site.get("id")
        label = f"地点 {site_id}" if isinstance(site_id, str) else f"sites[{index}]"

        raw = site.get("reward_items")
        if raw is None:
            continue
        if not isinstance(raw, list):
            errors.append(f"{label}: reward_items 必须是数组（现在是 {raw!r}）")
            continue

        for entry_index, entry in enumerate(raw):
            entry_label = f"{label} 的第 {entry_index + 1} 条奖励"
            if not isinstance(entry, dict):
                errors.append(f"{entry_label}: 不是对象")
                continue
            item_id = entry.get("id")
            if not isinstance(item_id, str) or not item_id.strip():
                errors.append(f"{entry_label}: 缺 id")
                continue
            amount = entry.get("amount", 1)
            if isinstance(amount, bool) or not isinstance(amount, int) or amount <= 0:
                errors.append(f"{entry_label}: amount 必须是正整数（现在是 {amount!r}）")
                continue
            if item_id not in item_ids:
                errors.append(
                    f"{entry_label}: 物品 {item_id!r} 在 game/resources/items/ 里不存在"
                    "（发出去的是一样没有定义的东西）"
                )

    return errors


# --- 生成的资源 --------------------------------------------------------------


# .tres 里的奖励长这样（**Godot 实际写出来的样子**，跨行、金额是浮点）：
#
#   reward_items = Array[Dictionary]([{
#   "amount": 2.0,
#   "id": "herb"
#   }, {
#   "amount": 2.0,
#   "id": "wood"
#   }])
#
# 三个坑：
# 1. 这个字段**跨多行**，按行解析只能拿到 `Array[Dictionary]([{`；
# 2. 键是带引号的（`"id":`），正则不能按「id = xxx」那种写法去匹配；
# 3. Dictionary 里的字符串**不带 & 前缀**（`"herb"` 而不是 `&"herb"`），
#    而数量写成浮点（`2.0`）。
_TRES_REWARD_BLOCK_RE = re.compile(r"\{([^{}]*)\}")
_TRES_REWARD_ID_RE = re.compile(r'["\']?id["\']?\s*:\s*&?"([^"]+)"')
_TRES_REWARD_AMOUNT_RE = re.compile(r'["\']?amount["\']?\s*:\s*(\d+(?:\.\d+)?)')
# 整个奖励字段（跨行）：取出方括号里的内容。
_TRES_REWARDS_FIELD_RE = re.compile(
    r"reward_items\s*=\s*Array\[Dictionary\]\(\[(.*?)\]\)", re.S
)


def normalize_rewards(raw) -> list[tuple[str, int]] | None:
    """把奖励列表统一成 [(item_id, amount)]，按 id 排序。

    返回 None 表示**这份数据本身是坏的**（不是数组），
    调用方要跳过比对——坏数据由 check_rewards 报，不在这里报第二遍。
    """
    if raw is None:
        return []
    if not isinstance(raw, list):
        return None
    result: list[tuple[str, int]] = []
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        item_id = entry.get("id")
        amount = entry.get("amount", 1)
        if not isinstance(item_id, str) or not item_id:
            continue
        if isinstance(amount, bool) or not isinstance(amount, int):
            continue
        result.append((item_id, amount))
    return sorted(result)


def parse_tres_rewards(raw) -> list[tuple[str, int]]:
    """读 .tres 里的奖励数组。读不出条目就是空的。"""
    if not isinstance(raw, str):
        return []
    result: list[tuple[str, int]] = []
    for block in _TRES_REWARD_BLOCK_RE.findall(raw):
        id_match = _TRES_REWARD_ID_RE.search(block)
        if not id_match:
            continue
        amount_match = _TRES_REWARD_AMOUNT_RE.search(block)
        amount = int(float(amount_match.group(1))) if amount_match else 1
        result.append((id_match.group(1), amount))
    return sorted(result)


def parse_site_tres(path: Path) -> dict:
    """读一个地点 .tres，返回 {字段: 值}。没写出来的字段不会出现在结果里。"""
    text = path.read_text(encoding="utf-8")
    section = text.split("[resource]", 1)[-1]

    fields: dict[str, object] = {}
    for line in section.splitlines():
        line = line.strip()
        match = re.match(r"^([a-z_]+)\s*=\s*(.+)$", line)
        if not match:
            continue
        key, raw = match.group(1), match.group(2).strip()
        # 发现奖励跨多行，按行只能拿到半截——下面单独取整段。
        if key == "reward_items":
            continue
        fields.setdefault(key, _parse_value(raw))

    rewards_match = _TRES_REWARDS_FIELD_RE.search(section)
    if rewards_match:
        fields["reward_items"] = rewards_match.group(1)
    return fields


def _parse_value(raw: str):
    if raw.startswith('&"') and raw.endswith('"'):
        return raw[2:-1]
    if raw.startswith('"') and raw.endswith('"'):
        return raw[1:-1]
    if raw.startswith("Array[Dictionary]"):
        return raw
    try:
        return float(raw)
    except ValueError:
        return raw


def check_generated(table: dict, site_dir: Path | None = None) -> list[str]:
    """生成的资源必须与表逐字段一致，且没有表外的残留。"""
    site_dir = site_dir if site_dir is not None else SITE_DIR
    errors: list[str] = []
    expected: list[str] = []

    for site in table.get("sites", []):
        if not isinstance(site, dict):
            continue
        site_id = site.get("id")
        if not isinstance(site_id, str) or not site_id:
            continue
        expected.append(site_id)

        path = site_dir / f"{site_id}.tres"
        if not path.exists():
            errors.append(f"地点 {site_id} 缺少资源：{path}（跑一次生成器）")
            continue

        fields = parse_site_tres(path)
        for key, table_value in (
            ("id", site_id),
            ("region_id", site.get("region_id", "")),
            ("kind", site.get("kind", "")),
            ("display_name", site.get("display_name", "")),
            ("x", site.get("x", 0.0)),
            ("z", site.get("z", 0.0)),
            ("radius", site.get("radius", 8.0)),
            ("discovery_text", site.get("discovery_text", "")),
            ("item_id", site.get("item_id", "")),
            ("amount", site.get("amount", 1)),
            ("prompt_text", site.get("prompt", "采集")),
            ("rest_prompt", site.get("rest_prompt", "歇一会儿")),
        ):
            # 资源里没写的字段 = 脚本默认值（Godot 不写等于默认值的字段）。
            got = fields.get(key, SITE_DEFAULTS.get(key))
            if isinstance(table_value, (int, float)) and not isinstance(table_value, bool):
                if got is None or abs(float(got) - float(table_value)) > 1e-4:
                    errors.append(
                        f"地点 {site_id}: 资源里的 {key} 是 {got!r}，"
                        f"与表的 {table_value!r} 不一致（改了表却忘了重跑生成器）"
                    )
            else:
                got_text = "" if got is None else str(got)
                if got_text != str(table_value):
                    errors.append(
                        f"地点 {site_id}: 资源里的 {key} 是 {got_text!r}，"
                        f"与表的 {table_value!r} 不一致（改了表却忘了重跑生成器）"
                    )

        # 发现奖励单独比：它是一个数组，逐字段那套比不了。
        expected_rewards = normalize_rewards(site.get("reward_items"))
        if expected_rewards is not None:
            got_rewards = parse_tres_rewards(fields.get("reward_items"))
            if got_rewards != expected_rewards:
                errors.append(
                    f"地点 {site_id}: 资源里的奖励是 {got_rewards!r}，"
                    f"与表的 {expected_rewards!r} 不一致（改了表却忘了重跑生成器）"
                )

    if site_dir.exists():
        for tres in sorted(site_dir.glob("*.tres")):
            if tres.stem not in expected:
                errors.append(
                    f"多余的地点资源 {tres.name}：地点表里没有它"
                    "（留着它 = 运行时照样会加载，而表里已经没人知道它的存在）"
                )

    return errors


# --- 入口 --------------------------------------------------------------------


def run_all(
    table_path: Path | None = None,
    site_dir: Path | None = None,
    region_table_path: Path | None = None,
    item_dir: Path | None = None,
) -> list[str]:
    """跑全部检查。返回错误列表（空 = 全过）。

    参数默认在**调用时**从模块变量上取，不写进函数签名：
    写成默认参数的话，值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效（退出码那类用例会假通过）。
    """
    table_path = table_path if table_path is not None else TABLE_PATH
    site_dir = site_dir if site_dir is not None else SITE_DIR
    region_table_path = region_table_path if region_table_path is not None else REGION_TABLE_PATH
    item_dir = item_dir if item_dir is not None else ITEM_DIR

    table, errors = load_table(table_path)
    if table is None:
        return errors

    errors.extend(check_table(table))
    errors.extend(
        check_foreign_keys(table, load_regions(region_table_path), load_item_ids(item_dir))
    )
    errors.extend(check_rewards(table, load_item_ids(item_dir)))
    errors.extend(check_generated(table, site_dir))
    return errors


def main(argv: list[str]) -> int:
    errors = run_all()
    if not errors:
        print("生态区地点表检查：全部通过")
        return 0
    print(f"生态区地点表检查：发现 {len(errors)} 处问题")
    for error in errors:
        print(f"  {error}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
