"""主线与文档对齐自检。

背景
----
主线收尾曾有两种互斥读法：

- ``docs/game-design.md`` 原 §7/§10：修**山脊信号装置** → 回应 → 解锁雾林道路
- ``docs/first-scene-design.md`` §4.6：在**营地无线电**装保险丝 → 收到信号

已由 ``docs/game-design.md`` §11 决策 D2 裁决为**垂直切片收在守林站**，
山脊信号装置属完整版的雾林章节。裁决在文档里被悄悄回退、
或者代码里的主线目标指向了不存在的东西，这个脚本都会失败。

**裁决 D2 仍然成立**：垂直切片的验收场景还是收在守林站，
``docs/game-design.md`` §10 与 ``docs/first-scene-design.md`` §4.6 里
仍然不许出现完整版专属的道具。
**M5 第一章（山脊信号装置）是在切片之后另起的一章**，
它作为已实现的主线登记在 ``EXPECTED_QUESTS`` 里，
但它不属于切片——所以切片文档的检查一条也没放松。

检查项
------
1. 主线任务链的**形状**：任务资源、阶段顺序、目标 ID、``auto_start``
   必须与下面的 ``EXPECTED_QUESTS`` 逐项一致。
2. 支线任务链的**形状**：支线不在裁决 D2 的范围里（那是主线的事），
   但它们同样不该悄悄跑偏，所以另有一份 ``SIDE_QUESTS`` 清单管着。
3. 任务目标**可解析**：每个 objective 的 target 必须能落到真实的
   物品资源、场景对象（stable_id / device_id）、区域（location_id）
   或**地点表里的地点 id**上（雾林那批地点是运行时造出来的，
   不在任何 .tscn 里，只扫场景会误判「找不到」）。
   目标**数量**也要与清单一致——「采 20 份草药」的任务永远做不完。
4. 任务**真的被注册**：每一条任务都必须在 ``main.gd`` 的
   ``QUEST_DEFINITIONS`` 里注册过。**资源存在 ≠ 任务被加载**——
   忘了注册的话那一章永远不会出现，而别的检查全是绿的。
5. 文档**不许回退**：垂直切片的两段正文里不得再出现完整版专属的道具，
   并且必须提到垂直切片实际发生的事。
6. 裁决记录**不许被删**：``docs/game-design.md`` 必须留着 §11 决策记录。

跑法
----
    python tools/check_mainline_alignment.py

退出码：0 = 全过；1 = 有问题（逐条打印）。也可用
``python -m pytest tools/tests -q`` 跑同一套断言。
"""

from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

QUEST_DIR = REPO_ROOT / "game" / "resources" / "quests"
ITEM_DIR = REPO_ROOT / "game" / "resources" / "items"
SCENE_DIR = REPO_ROOT / "game" / "scenes"
DOC_DIR = REPO_ROOT / "docs"
# 地点表（唯一事实源）。雾林那批地点是**运行时造出来的**，
# 它们的 id 不出现在任何 .tscn 里。
SITE_TABLE_PATH = REPO_ROOT / "game" / "resources" / "sites" / "sites.json"

# 主场景控制器：任务资源必须在这里注册过才会被加载。
MAIN_SCRIPT_PATH = REPO_ROOT / "game" / "scripts" / "main.gd"

# --- 裁决 D2 的机器可读形态 -------------------------------------------------
#
# **已实现的主线任务链**。改了这里等于改主线，必须同步改文档。
#
# 前两条是垂直切片（裁决 D2）：营地无线电 → 守林站无线电。
# 第三条是 M5 第一章：山脊信号装置——**切片之后**另起的一章，
# 不是切片的一部分（切片的验收场景仍然收在守林站）。
# 第四条是雾林那一章「别把灯关掉」：灯链续油。
# 它是**雾林自己的主线**，与山脊那一章同级，不是支线——
# 支线清单（SIDE_QUESTS）管的是「玩家去了某个地方才有的小事」。
#
# **耦合提醒**：改动主线任务链（加阶段、改目标、改任务资源）时，
# 本文件的 ``EXPECTED_QUESTS`` 必须一起改，否则这个检查会失败——
# 那是故意的。它就是防止「代码悄悄跑偏、文档悄悄回退」的那道闸。
#
# 目标写成四元组：``(目标 id, 事件类型, 目标, 数量)``。
# **数量也在里面**：它决定这条任务差多少材料——
# 写成 20 份的任务永远做不完，写成 1 份则白送一步。

EXPECTED_QUESTS: dict[str, dict] = {
    "camp_comm_radio": {
        "title": "恢复营地通信",
        "auto_start": True,
        "stages": ["collect_fuse", "repair_radio", "return_camp"],
        "objectives": [
            ("collect_fuse", "item.collected", "fuse", 1),
            ("repair_radio", "device.repaired", "camp_radio", 1),
            ("return_camp", "camp.returned", "camp", 1),
        ],
    },
    "ranger_station_signal": {
        "title": "守林站的静默",
        "auto_start": False,
        "stages": ["survey", "calibrate", "recover"],
        "objectives": [
            ("survey_north", "object.inspected", "survey_north", 1),
            ("survey_east", "object.inspected", "survey_east", 1),
            ("survey_south", "object.inspected", "survey_south", 1),
            ("calibrate_radio", "device.repaired", "ranger_station_radio", 1),
            ("recover_recording", "item.collected", "ranger_recording", 1),
        ],
    },
    "ridge_signal_device": {
        "title": "岭上的信号装置",
        "auto_start": False,
        "stages": ["retrieve_plate", "install_device", "return_camp"],
        "objectives": [
            ("take_reflector_plate", "item.collected", "reflector_plate", 1),
            ("install_reflector_plate", "device.repaired", "ridge_signal_device", 1),
            ("report_to_camp", "camp.returned", "camp", 1),
        ],
    },
    # 雾林那一章：取灯油 → 续灯桩 → 回柴棚歇脚。
    #
    # **第一步的材料由灯龛的发现奖励给**（`lamp_ember`），
    # 中间那一步是**要消耗**它的（倒进灯桩），末了交回柴棚。
    # 交回用的是 camp.returned——只有营火会发这个事件，
    # 而柴棚是雾林里唯一能歇脚的地方。
    "fog_never_out": {
        "title": "别把灯关掉",
        "auto_start": False,
        "stages": ["find_lamp_oil", "fill_the_stake", "rest_at_shed"],
        "objectives": [
            ("take_lamp_oil", "item.collected", "lamp_ember", 1),
            ("fill_lantern_stake", "device.repaired", "fog_lantern_stake", 1),
            ("rest_at_shed", "camp.returned", "fog_wood_shed", 1),
        ],
    },
}

# 支线任务：不在裁决 D2 的范围里（那是主线的事），
# 但同样受形状与可解析校验。
#
# **为什么另立一份清单，而不是放宽「多出任务资源」那条规则**：
# 放宽了的话，任何人加一条任务都能过闸——闸门就废了。
# 支线的形状写在这里，改阶段、改目标都要连着改这里（这是故意的）：
# 它提醒「这条支线是设计过的，不是顺手加的」。
SIDE_QUESTS: dict[str, dict] = {
    "camp_herbalist": {
        "title": "营地的药草",
        "auto_start": False,
        "stages": ["gather", "craft", "deliver"],
        "objectives": [
            ("gather_herb", "item.collected", "herb", 2),
            ("craft_cord", "item.crafted", "cord", 1),
            ("craft_first_aid", "item.crafted", "first_aid", 1),
            ("deliver_to_camp", "camp.returned", "camp", 1),
        ],
    },
    "hunter_legacy": {
        "title": "猎人的遗物",
        "auto_start": False,
        "stages": ["relic", "return"],
        "objectives": [
            ("take_ward", "item.collected", "charm_ward", 1),
            ("take_note", "item.collected", "ranger_note", 1),
            ("return_to_camp", "camp.returned", "camp", 1),
        ],
    },
    "guardian_crystal": {
        "title": "涌泉的结晶",
        "auto_start": False,
        "stages": ["crystal", "return"],
        "objectives": [
            ("take_core", "item.collected", "anomaly_core", 1),
            ("return_to_camp", "camp.returned", "camp", 1),
        ],
    },
    # 雾林那三条（docs/open-world-design.md §2.2：三到五个世界任务）。
    #
    # **形状是这么定的**：材料由「任务起步那个地标的发现奖励」给
    # （白桦林给干木、窝棚给草药与干木、倒木给干木），
    # 中间做一次制作，末了交回雾林深处的柴棚。
    # 「交回」用的是 camp.returned ——**只有营火会发这个事件**，
    # 而柴棚是雾林里唯一能歇脚的地方。
    "fog_birch_wood": {
        "title": "白桦林里的柴",
        "auto_start": False,
        "stages": ["gather", "craft", "deliver"],
        "objectives": [
            ("gather_birch_wood", "item.collected", "wood", 2),
            ("twist_cord", "item.crafted", "cord", 1),
            ("leave_cord_at_shed", "camp.returned", "fog_wood_shed", 1),
        ],
    },
    "fog_warden_kit": {
        "title": "守林人的旧窝棚",
        "auto_start": False,
        "stages": ["take", "craft", "deliver"],
        "objectives": [
            ("take_herbs", "item.collected", "herb", 2),
            ("make_first_aid", "item.crafted", "first_aid", 1),
            ("deliver_kit_to_shed", "camp.returned", "fog_wood_shed", 1),
        ],
    },
    "fog_deadfall_trail": {
        "title": "倒木的新断口",
        "auto_start": False,
        "stages": ["take", "stack", "report"],
        "objectives": [
            ("take_deadfall_wood", "item.collected", "wood", 3),
            ("stack_at_shed", "camp.returned", "fog_wood_shed", 1),
            ("report_to_camp", "camp.returned", "camp", 1),
        ],
    },
}

# 这些词属于**完整版**（山脊信号装置那一支），垂直切片的正文里不该出现。
FULL_VERSION_ONLY_TERMS = ("山脊信号装置", "无线电频率记录", "燃料")

# 垂直切片正文必须提到的内容——它们是已实现的主线节拍，漏了就是文档跑偏。
REQUIRED_IN_SLICE_DOCS: dict[str, tuple[str, ...]] = {
    "game-design.md::§10": ("营地无线电", "守林站", "守林员的录音"),
    "first-scene-design.md::§4.6": ("营地无线电", "守林站"),
}


# --- 极简 .tres / .tscn 解析 ------------------------------------------------
#
# Godot 的资源文本是行式的，字段形如 ``id = &"fuse"``，
# 引用形如 ``SubResource("QuestObjective_fuse")``。不需要完整的 Godot 解析器，
# 只需要把这几种行认出来。


@dataclass
class Section:
    """一个 ``[resource]`` 或 ``[sub_resource ...]`` 段。"""

    header_id: str
    kind: str
    fields: dict[str, str] = field(default_factory=dict)
    refs: list[str] = field(default_factory=list)


_FIELD_RE = re.compile(r"^([a-z_]+)\s*=\s*(.+)$")
_SUBRES_RE = re.compile(r'SubResource\("([^"]+)"\)')


def parse_tres(text: str) -> list[Section]:
    """把 .tres 文本切成若干段。"""
    sections: list[Section] = []
    current: Section | None = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith(";"):
            continue
        if line.startswith("["):
            kind = "sub" if line.startswith("[sub_resource") else "resource"
            match = re.search(r'id="([^"]+)"', line)
            current = Section(header_id=match.group(1) if match else "", kind=kind)
            sections.append(current)
            continue
        if current is None:
            continue
        match = _FIELD_RE.match(line)
        if not match:
            continue
        key, value = match.group(1), match.group(2).strip()
        refs = _SUBRES_RE.findall(value)
        if refs:
            current.refs.extend(refs)
            current.fields.setdefault(key, value)
            continue
        if value.startswith('&"') and value.endswith('"'):
            current.fields[key] = value[2:-1]
        elif value.startswith('"') and value.endswith('"'):
            current.fields[key] = value[1:-1]
        else:
            current.fields[key] = value
    return sections


def load_quest(path: Path) -> dict:
    """读一条任务资源，返回 id / title / auto_start / 阶段与目标。"""
    sections = parse_tres(path.read_text(encoding="utf-8"))
    subs = {s.header_id: s for s in sections if s.kind == "sub"}
    mains = [s for s in sections if s.kind == "resource"]
    if not mains:
        raise ValueError(f"{path.name}: 没有 [resource] 段")
    main = mains[-1]

    stages: list[dict] = []
    for stage_ref in main.refs:
        stage = subs.get(stage_ref)
        if stage is None:
            raise ValueError(f"{path.name}: 阶段引用 {stage_ref} 找不到")
        objectives = []
        for obj_ref in stage.refs:
            obj = subs.get(obj_ref)
            if obj is None:
                raise ValueError(f"{path.name}: 目标引用 {obj_ref} 找不到")
            objectives.append(
                (
                    obj.fields.get("id", ""),
                    obj.fields.get("event_type", ""),
                    obj.fields.get("target", ""),
                    _parse_amount(obj.fields.get("amount", "")),
                )
            )
        stages.append({"id": stage.fields.get("id", ""), "objectives": objectives})

    return {
        "id": main.fields.get("id", ""),
        "title": main.fields.get("title", ""),
        "auto_start": main.fields.get("auto_start", "false") == "true",
        "stages": stages,
    }


def _parse_amount(raw: str) -> int:
    """目标数量。读不出来就当 1——形状检查会把它报出来。

    **数量也是形状的一部分**：「采 2 份草药」写成「采 20 份」，
    任务就永远差材料；写成「采 1 份」则白送一步。
    """
    try:
        return int(str(raw).strip())
    except (TypeError, ValueError):
        return 1


def load_item_ids() -> set[str]:
    """所有物品资源的 id。"""
    ids: set[str] = set()
    for path in sorted(ITEM_DIR.glob("*.tres")):
        sections = parse_tres(path.read_text(encoding="utf-8"))
        mains = [s for s in sections if s.kind == "resource"]
        if mains:
            ids.add(mains[-1].fields.get("id", ""))
    return {i for i in ids if i}


def load_site_ids() -> set[str]:
    """地点表里的地点 id。

    **为什么这里也要读地点表**：雾林那批地点（地标、资源点、据点）
    是运行时造出来的——`RegionSites` 读 `sites.json` 生成资源，
    再把资源摆进世界。它们不在任何 .tscn 里，
    只扫场景文件的话，「交回柴棚」这种目标会被判成「在场景里找不到」，
    而柴棚明明在那儿。
    """
    if not SITE_TABLE_PATH.exists():
        return set()
    try:
        parsed = json.loads(SITE_TABLE_PATH.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return set()
    if not isinstance(parsed, dict):
        return set()
    ids: set[str] = set()
    for site in parsed.get("sites", []):
        if isinstance(site, dict) and isinstance(site.get("id"), str) and site["id"]:
            ids.add(site["id"])
    return ids


def load_scene_ids() -> set[str]:
    """场景里出现过的稳定 ID：stable_id / device_id / location_id，
    外加地点表里的地点 id。"""
    ids: set[str] = set()
    pattern = re.compile(r'^\s*(stable_id|device_id|location_id)\s*=\s*&"([^"]+)"', re.M)
    for path in sorted(SCENE_DIR.rglob("*.tscn")):
        ids.update(match.group(2) for match in pattern.finditer(path.read_text(encoding="utf-8")))
    ids.update(load_site_ids())
    return ids


# ``main.gd`` 里 ``QUEST_DEFINITIONS`` 数组中的任务资源路径。
_REGISTERED_QUEST_RE = re.compile(r'"res://resources/quests/([^"]+)\.tres"')


def load_registered_quest_ids(main_path: Path | None = None) -> set[str]:
    """``main.gd`` 的 ``QUEST_DEFINITIONS`` 里注册了哪些任务。

    **为什么要单独读一份**：任务资源存在 ≠ 任务被加载。
    资源文件摆在那里、形状也对，但 ``main.gd`` 忘了注册它时，
    那一章永远不会出现在任务栏里——而别的检查全都照样是绿的。

    文件名就是任务 id（``camp_comm_radio.tres`` → ``camp_comm_radio``），
    这一份约定由本检查自己兜住：注册了没登记过的任务会报错。
    """
    if main_path is None:
        main_path = MAIN_SCRIPT_PATH
    if not main_path.exists():
        return set()
    text = main_path.read_text(encoding="utf-8")
    start = text.find("QUEST_DEFINITIONS")
    if start < 0:
        return set()
    end = text.find("]", start)
    block = text[start:end] if end > 0 else text[start:]
    return set(_REGISTERED_QUEST_RE.findall(block))


def check_quests_registered(registered: set[str] | None = None) -> list[str]:
    """每一条任务都必须真的被 ``main.gd`` 注册，而且只注册登记过的那些。

    资源在、形状对，却忘了注册——这类问题**从画面上看不出来**：
    任务栏里就是没有那一章，而所有别的检查都是绿的。
    """
    errors: list[str] = []
    if registered is None:
        registered = load_registered_quest_ids()
    known = set(EXPECTED_QUESTS) | set(SIDE_QUESTS)
    for quest_id in sorted(known - registered):
        errors.append(
            f"任务没有在 main.gd 的 QUEST_DEFINITIONS 里注册：{quest_id}"
            "（资源在也不会被加载，这一章永远不会出现）"
        )
    for quest_id in sorted(registered - known):
        errors.append(
            f"main.gd 注册了没登记过的任务：{quest_id}"
            "——它既不在主线清单里，也没登记为支线"
        )
    return errors


# --- 检查项 -----------------------------------------------------------------


def check_quest_shape(quests: dict[str, dict]) -> list[str]:
    """主线与支线的任务链形状必须与清单一致。"""
    errors: list[str] = []

    actual_ids = set(quests)
    expected_ids = set(EXPECTED_QUESTS)
    side_ids = set(SIDE_QUESTS)

    for missing in sorted(expected_ids - actual_ids):
        errors.append(f"缺主线任务资源：{missing}")

    # 多出来的任务：要么登记为支线，要么它就不该存在。
    # **不能直接放宽这条规则**——放宽了的话，加一条任务就能过闸，闸门等于没写。
    for extra in sorted(actual_ids - expected_ids - side_ids):
        errors.append(
            f"多出任务资源：{extra}——它既不在裁决 D2 的主线清单里，也没登记为支线"
        )

    for quest_id, expected in EXPECTED_QUESTS.items():
        actual = quests.get(quest_id)
        if actual is None:
            continue
        errors.extend(_compare_shape(quest_id, expected, actual))

    for quest_id, expected in SIDE_QUESTS.items():
        actual = quests.get(quest_id)
        if actual is None:
            errors.append(f"缺支线任务资源：{quest_id}")
            continue
        errors.extend(_compare_shape(quest_id, expected, actual))

    return errors


def _compare_shape(quest_id: str, expected: dict, actual: dict) -> list[str]:
    """一条任务的形状与清单是否一致。"""
    errors: list[str] = []

    if actual["title"] != expected["title"]:
        errors.append(f"{quest_id}: 标题是「{actual['title']}」，期望「{expected['title']}」")
    if actual["auto_start"] != expected["auto_start"]:
        errors.append(
            f"{quest_id}: auto_start 是 {actual['auto_start']}，期望 {expected['auto_start']}"
            "（支线都在走到那个地方时才启动，不该自动开始）"
        )

    actual_stages = [s["id"] for s in actual["stages"]]
    if actual_stages != expected["stages"]:
        errors.append(f"{quest_id}: 阶段顺序是 {actual_stages}，期望 {expected['stages']}")

    actual_objectives = [obj for s in actual["stages"] for obj in s["objectives"]]
    if actual_objectives != expected["objectives"]:
        errors.append(
            f"{quest_id}: 目标列表不匹配\n"
            f"    实际 {actual_objectives}\n"
            f"    期望 {expected['objectives']}"
        )
    return errors


def check_targets_resolvable(
    quests: dict[str, dict],
    item_ids: set[str] | None = None,
    scene_ids: set[str] | None = None,
) -> list[str]:
    """每个 objective 的 target 必须指向真实存在的东西。"""
    errors: list[str] = []
    if item_ids is None:
        item_ids = load_item_ids()
    if scene_ids is None:
        scene_ids = load_scene_ids()

    for quest_id, quest in quests.items():
        for stage in quest["stages"]:
            for objective in stage["objectives"]:
                # 按位置取，不按元组长度解包：数量是第四项，
                # 而外部喂进来的旧格式（三元组）也该照样能查。
                obj_id, event_type, target = objective[0], objective[1], objective[2]
                if not target:
                    errors.append(f"{quest_id}/{stage['id']}/{obj_id}: target 为空")
                    continue
                if event_type in ("item.collected", "item.crafted"):
                    # 两种事件的目标都是物品 id：
                    # item.collected 是「捡到的」，item.crafted 是「做出来的」。
                    if target not in item_ids:
                        errors.append(
                            f"{quest_id}/{stage['id']}/{obj_id}: 物品 `{target}` 没有对应的 "
                            f"game/resources/items/{target}.tres"
                        )
                elif target not in scene_ids:
                    errors.append(
                        f"{quest_id}/{stage['id']}/{obj_id}: 目标 `{target}` 在场景里找不到"
                        "（stable_id / device_id / location_id 都没有）"
                    )
    return errors


def extract_section(text: str, heading: str) -> str | None:
    """取出一节正文（不含标题行）。找不到标题返回 None。

    结束位置是**下一个同级或更高级**的标题：``## 11. 决策记录`` 下面挂着
    ``### 11.1`` 若干子节，那些子节都属于这一节的内容，不能在第一个 ``###``
    就截断——否则裁决正文会被切空。
    """
    match = re.search(rf"^(#{{2,4}}) {re.escape(heading)}\s*$", text, re.M)
    if not match:
        return None
    level = len(match.group(1))
    rest = text[match.end():]
    nxt = re.search(rf"^#{{1,{level}}} ", rest, re.M)
    return rest[: nxt.start()] if nxt else rest


def check_docs(doc_dir: Path | None = None) -> list[str]:
    """文档不许回退，裁决记录不许被删。"""
    errors: list[str] = []
    if doc_dir is None:
        doc_dir = DOC_DIR

    sections: dict[str, str | None] = {
        "game-design.md::§10": extract_section(
            (doc_dir / "game-design.md").read_text(encoding="utf-8"),
            "10. 垂直切片验收场景",
        ),
        "first-scene-design.md::§4.6": extract_section(
            (doc_dir / "first-scene-design.md").read_text(encoding="utf-8"),
            "4.6 无线电：开启主任务",
        ),
    }

    for key, body in sections.items():
        if body is None:
            errors.append(f"{key}: 找不到这一节")
            continue
        for term in FULL_VERSION_ONLY_TERMS:
            if term in body:
                errors.append(
                    f"{key}: 出现了完整版专属的「{term}」——"
                    "垂直切片不修山脊信号装置（裁决 D2，见 game-design.md §11）"
                )
        for required in REQUIRED_IN_SLICE_DOCS[key]:
            if required not in body:
                errors.append(f"{key}: 少了「{required}」，与已实现的主线对不上")

    # 裁决记录本身不许消失。
    game_design = (doc_dir / "game-design.md").read_text(encoding="utf-8")
    decision = extract_section(game_design, "11. 决策记录")
    if decision is None:
        errors.append("game-design.md: 找不到 §11 决策记录——裁决 D2 不见了")
    else:
        for marker in ("垂直切片收在守林站", "被否决"):
            if marker not in decision:
                errors.append(f"game-design.md §11: 缺少「{marker}」")

    return errors


def run_all() -> list[str]:
    """跑完所有检查，返回问题列表（空 = 全过）。"""
    quests: dict[str, dict] = {}
    for path in sorted(QUEST_DIR.glob("*.tres")):
        quest = load_quest(path)
        quests[quest["id"]] = quest

    errors: list[str] = []
    errors.extend(check_quest_shape(quests))
    errors.extend(check_targets_resolvable(quests))
    errors.extend(check_quests_registered())
    errors.extend(check_docs())
    return errors


def main() -> int:
    errors = run_all()
    if errors:
        print(f"主线对齐自检：{len(errors)} 个问题")
        for index, error in enumerate(errors, 1):
            print(f"  {index}. {error}")
        return 1
    print("主线对齐自检：通过")
    print("  · 主线任务链形状与裁决 D2 一致")
    print("  · 主线目标全部可解析")
    print("  · 每一条任务都在 main.gd 里注册过")
    print("  · 垂直切片文档未回退，裁决记录在位")
    return 0


if __name__ == "__main__":
    sys.exit(main())
