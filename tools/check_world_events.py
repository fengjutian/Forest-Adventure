"""世界事件表自检。

背景
----
世界事件原先是**手写**的 ``.tres``：条件是一串嵌套的 Dictionary，
引号、类型后缀（``1260.0`` / ``&"id"``）错一个地方，Godot 只会报一句
「资源找不到」，排查起来很费劲；而且表散在资源文件里，
「表里有哪些事件」这件事没有单一答案。

现在事件表是 ``game/resources/events/events.json``（单一事实源），
``game/tools/build_world_events.gd`` 读它生成 ``.tres``，
本脚本读**同一份**文件做一致性校验——两边读同一份表，
事件定义不会「生成器里一份、校验器里另一份」。

检查项
------
1. **表本身合法**：schema、事件 id 合法且唯一、条件类型在白名单内、
   参数类型与取值范围正确。
2. **生成结果与表一致**：每个事件都有 ``.tres``，且逐字段相同；
   目录里没有表外的残留资源。
3. **代码与表不漂移**：``WorldEventManager.EVENT_DEFINITIONS`` 的清单
   必须与表里的事件集合一致（往表里加了事件却忘了登记，门禁当场报出来）。
4. **每个事件都有表现**：表里的每个事件都要有表现节点声明它，
   表现节点声明的事件也都要在表里（防「改了名、旧节点还挂着」的死代码）。

跑法
----
    python tools/check_world_events.py

退出码：0 = 全过；1 = 有问题（逐条打印）。也可用
``python -m pytest tools/tests -q`` 跑同一套断言。
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

EVENT_DIR = REPO_ROOT / "game" / "resources" / "events"
TABLE_PATH = EVENT_DIR / "events.json"
MANAGER_PATH = REPO_ROOT / "game" / "scripts" / "world" / "world_event_manager.gd"
SCRIPT_DIR = REPO_ROOT / "game" / "scripts"
SCENE_DIR = REPO_ROOT / "game" / "scenes"

EXPECTED_SCHEMA = "world-events/1"

# 条件类型白名单。与 WorldEventManager._check_condition 一一对应。
# 加了新条件类型，这里必须一起加——否则新条件会被判成「未知类型」。
KNOWN_CONDITION_TYPES = {
    "time_window",
    "weather",
    "weather_duration",
    "player_in_region",
    "region",
    "quest",
    "world_flag",
}

# 天气 id。取自 WeatherController 的四种天气。
KNOWN_WEATHER = {"clear", "cloudy", "rain", "fog"}

# 任务状态。取自 WorldEventManager._check_quest_condition。
KNOWN_QUEST_STATES = {"in_progress", "completed", "not_started"}

EVENT_ID_RE = re.compile(r"^[a-z][a-z0-9_]*$")

# Godot 的 Dictionary 字面量在 .tres 里是 JSON 兼容的：
# {"type": "time_window", "from": 1260.0}。条件数组因此可以直接 json.loads。
_ARRAY_RE = re.compile(r"Array\[Dictionary\]\(")


# --- 表 ----------------------------------------------------------------------


def load_table(path: Path = TABLE_PATH) -> tuple[dict | None, list[str]]:
    """读事件表。返回 (表, 错误列表)。表为 None 表示读不了。"""
    if not path.exists():
        return None, [f"事件表不存在：{path}"]

    try:
        raw = path.read_text(encoding="utf-8")
    except UnicodeDecodeError as error:
        return None, [f"事件表不是合法的 UTF-8：{path}（{error}）"]

    try:
        parsed = json.loads(raw)
    except json.JSONDecodeError as error:
        return None, [f"事件表不是合法的 JSON：{path}（{error}）"]

    if not isinstance(parsed, dict):
        return None, [f"事件表顶层不是对象：{path}"]

    schema = parsed.get("schema")
    if schema != EXPECTED_SCHEMA:
        return None, [f"事件表 schema 是 {schema!r}，期望 {EXPECTED_SCHEMA!r}"]

    events = parsed.get("events")
    if not isinstance(events, list):
        return None, ["事件表里没有 events 数组"]
    if not events:
        return None, ["事件表是空的：一个世界事件都没有"]

    return parsed, []


def check_table(table: dict) -> list[str]:
    """表本身的合法性。"""
    errors: list[str] = []
    seen: set[str] = set()

    for index, event in enumerate(table.get("events", [])):
        label = f"events[{index}]"
        if not isinstance(event, dict):
            errors.append(f"{label}: 不是对象")
            continue

        event_id = event.get("event_id")
        if not isinstance(event_id, str) or not event_id:
            errors.append(f"{label}: event_id 缺失或不是字符串")
            continue
        label = f"事件 {event_id}"

        if not EVENT_ID_RE.match(event_id):
            errors.append(
                f"{label}: id 不合法（只允许小写字母、数字与下划线，且以字母开头）"
            )
        if event_id in seen:
            errors.append(f"{label}: id 重复")
        seen.add(event_id)

        if not str(event.get("display_name", "")).strip():
            errors.append(f"{label}: display_name 为空")

        errors.extend(_check_numbers(label, event))
        errors.extend(_check_conditions(label, event))

    return errors


def _check_numbers(label: str, event: dict) -> list[str]:
    errors: list[str] = []
    for field in ("linger_minutes", "cooldown_minutes"):
        value = event.get(field, 0.0)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            errors.append(f"{label}: {field} 必须是数字（现在是 {value!r}）")
        elif value < 0:
            errors.append(f"{label}: {field} 不能是负数（现在是 {value}）")

    one_shot = event.get("one_shot", False)
    if not isinstance(one_shot, bool):
        errors.append(f"{label}: one_shot 必须是布尔（现在是 {one_shot!r}）")
    return errors


def _check_conditions(label: str, event: dict) -> list[str]:
    errors: list[str] = []
    conditions = event.get("conditions")
    if not isinstance(conditions, list) or not conditions:
        errors.append(f"{label}: conditions 必须是非空数组")
        return errors

    for index, condition in enumerate(conditions):
        where = f"{label} 的 conditions[{index}]"
        if not isinstance(condition, dict):
            errors.append(f"{where}: 不是对象")
            continue

        kind = condition.get("type")
        if kind not in KNOWN_CONDITION_TYPES:
            errors.append(
                f"{where}: 未知条件类型 {kind!r}"
                f"（已知：{', '.join(sorted(KNOWN_CONDITION_TYPES))}）"
            )
            continue

        if kind == "time_window":
            for field in ("from", "to"):
                value = condition.get(field)
                if isinstance(value, bool) or not isinstance(value, (int, float)):
                    errors.append(f"{where}: {field} 必须是数字")
                elif not 0.0 <= float(value) <= 1440.0:
                    errors.append(f"{where}: {field} 必须在 0..1440 之间（现在是 {value}）")
        elif kind == "weather":
            allow = condition.get("allow")
            if not isinstance(allow, list) or not allow:
                errors.append(f"{where}: allow 必须是非空数组")
            else:
                for item in allow:
                    if item not in KNOWN_WEATHER:
                        errors.append(
                            f"{where}: 未知天气 {item!r}"
                            f"（已知：{', '.join(sorted(KNOWN_WEATHER))}）"
                        )
        elif kind == "weather_duration":
            weather = condition.get("weather")
            if weather not in KNOWN_WEATHER:
                errors.append(f"{where}: 未知天气 {weather!r}")
            minutes = condition.get("minutes")
            if isinstance(minutes, bool) or not isinstance(minutes, (int, float)):
                errors.append(f"{where}: minutes 必须是数字")
            elif minutes < 0:
                errors.append(f"{where}: minutes 不能是负数")
        elif kind == "player_in_region":
            if not str(condition.get("region", "")).strip():
                errors.append(f"{where}: region 为空")
        elif kind == "region":
            # 生态区（「片」），不是地点触发器（「点」）。参数是一个区 id。
            if not str(condition.get("region", "")).strip():
                errors.append(f"{where}: region 为空")
        elif kind == "quest":
            if not str(condition.get("quest_id", "")).strip():
                errors.append(f"{where}: quest_id 为空")
            state = condition.get("state", "in_progress")
            if state not in KNOWN_QUEST_STATES:
                errors.append(
                    f"{where}: 未知任务状态 {state!r}"
                    f"（已知：{', '.join(sorted(KNOWN_QUEST_STATES))}）"
                )
        elif kind == "world_flag":
            if not str(condition.get("flag", "")).strip():
                errors.append(f"{where}: flag 为空")

    return errors


# --- 生成的资源 --------------------------------------------------------------


def parse_event_tres(path: Path) -> dict:
    """读一个事件 .tres，返回 {event_id, display_name, conditions, ...}。"""
    text = path.read_text(encoding="utf-8")
    section = text.split("[resource]", 1)[-1]

    fields: dict[str, str] = {}
    for line in section.splitlines():
        line = line.strip()
        match = re.match(r"^([a-z_]+)\s*=\s*(.+)$", line)
        if match:
            fields.setdefault(match.group(1), match.group(2).strip())

    conditions = _parse_conditions(section)

    def _string(name: str) -> str:
        value = fields.get(name, "")
        if value.startswith('&"') and value.endswith('"'):
            return value[2:-1]
        if value.startswith('"') and value.endswith('"'):
            return value[1:-1]
        return value

    def _float(name: str, default: float = 0.0) -> float:
        try:
            return float(fields.get(name, default))
        except ValueError:
            return default

    one_shot_raw = fields.get("one_shot", "false")
    return {
        "event_id": _string("event_id"),
        "display_name": _string("display_name"),
        "conditions": conditions,
        "linger_minutes": _float("linger_minutes"),
        "cooldown_minutes": _float("cooldown_minutes"),
        # Godot 不写默认值：one_shot 为 false 时这一行整个不存在。
        "one_shot": one_shot_raw == "true",
    }


def _parse_conditions(section: str) -> list:
    """抠出条件数组并解析。

    Godot 会在数组较长时把它拆成多行，所以不能按单行正则取；
    这里按括号配平取出整段，再交给 json.loads。
    """
    match = _ARRAY_RE.search(section)
    if match is None:
        return []
    start = section.index("[", match.end() - 1)
    depth = 0
    for index in range(start, len(section)):
        char = section[index]
        if char == "[":
            depth += 1
        elif char == "]":
            depth -= 1
            if depth == 0:
                raw = section[start : index + 1]
                try:
                    parsed = json.loads(raw)
                except json.JSONDecodeError:
                    return []
                return parsed if isinstance(parsed, list) else []
    return []


def _conditions_equal(expected, actual) -> bool:
    """两组条件是否等价（数字按值比，键序无关）。"""
    if not isinstance(expected, list) or not isinstance(actual, list):
        return False
    if len(expected) != len(actual):
        return False
    for left, right in zip(expected, actual):
        if not isinstance(left, dict) or not isinstance(right, dict):
            return False
        if set(left.keys()) != set(right.keys()):
            return False
        for key, value in left.items():
            other = right[key]
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                if not isinstance(other, (int, float)) or isinstance(other, bool):
                    return False
                if abs(float(value) - float(other)) > 1e-6:
                    return False
            elif value != other:
                return False
    return True


def check_generated(table: dict, event_dir: Path = EVENT_DIR) -> list[str]:
    """生成的 .tres 必须与表逐字段一致，且目录里没有表外的残留。"""
    errors: list[str] = []
    expected_ids = {event["event_id"] for event in table.get("events", []) if "event_id" in event}

    for event in table.get("events", []):
        if not isinstance(event, dict) or "event_id" not in event:
            continue
        event_id = event["event_id"]
        path = event_dir / f"{event_id}.tres"
        if not path.exists():
            errors.append(f"事件 {event_id}: 缺少生成的资源 {path.name}（跑一次生成器）")
            continue

        actual = parse_event_tres(path)
        if actual["event_id"] != event_id:
            errors.append(
                f"事件 {event_id}: 资源里的 event_id 是 {actual['event_id']!r}，与表不一致"
            )
        if actual["display_name"] != event.get("display_name", ""):
            errors.append(
                f"事件 {event_id}: display_name 是 {actual['display_name']!r}，"
                f"与表的 {event.get('display_name', '')!r} 不一致"
            )
        for field in ("linger_minutes", "cooldown_minutes"):
            if abs(actual[field] - float(event.get(field, 0.0))) > 1e-6:
                errors.append(
                    f"事件 {event_id}: {field} 是 {actual[field]}，"
                    f"与表的 {event.get(field)} 不一致"
                )
        if actual["one_shot"] != bool(event.get("one_shot", False)):
            errors.append(
                f"事件 {event_id}: one_shot 是 {actual['one_shot']}，"
                f"与表的 {event.get('one_shot', False)} 不一致"
            )
        if not _conditions_equal(event.get("conditions", []), actual["conditions"]):
            errors.append(
                f"事件 {event_id}: 条件与表不一致\n"
                f"    表   {event.get('conditions', [])}\n"
                f"    资源 {actual['conditions']}"
            )

    if event_dir.exists():
        for path in sorted(event_dir.glob("*.tres")):
            if path.stem not in expected_ids:
                errors.append(
                    f"多余的事件资源 {path.name}：事件表里没有它"
                    "（留着它 = 运行时照样会加载，而表里没人知道它的存在）"
                )

    return errors


# --- 代码与表 ----------------------------------------------------------------


def load_code_event_ids(manager_path: Path = MANAGER_PATH) -> set[str]:
    """从 WorldEventManager.EVENT_DEFINITIONS 里读出事件 id 集合。"""
    if not manager_path.exists():
        return set()
    text = manager_path.read_text(encoding="utf-8")
    match = re.search(r"EVENT_DEFINITIONS\s*:?=\s*\[(.*?)\]", text, re.S)
    if match is None:
        return set()
    return {Path(item).stem for item in re.findall(r'"([^"]+)"', match.group(1))}


def check_code_list(table: dict, manager_path: Path = MANAGER_PATH) -> list[str]:
    """代码里的事件清单必须与表一致。"""
    errors: list[str] = []
    expected = {event["event_id"] for event in table.get("events", []) if "event_id" in event}
    actual = load_code_event_ids(manager_path)

    for missing in sorted(expected - actual):
        errors.append(
            f"事件 {missing} 在表里，但 WorldEventManager.EVENT_DEFINITIONS 里没有登记"
            "（运行时不会加载它）"
        )
    for extra in sorted(actual - expected):
        errors.append(
            f"WorldEventManager.EVENT_DEFINITIONS 里登记了 {extra}，但事件表里没有它"
            "（要么补进表，要么从代码里删掉）"
        )
    return errors


# --- 表现节点 ----------------------------------------------------------------

_GD_EVENT_ID_RE = re.compile(r'event_id\s*:\s*StringName\s*=\s*&"([a-z0-9_]+)"')
_TSCN_EVENT_ID_RE = re.compile(r'event_id\s*=\s*&"([a-z0-9_]+)"')


def collect_effect_event_ids(
    script_dir: Path = SCRIPT_DIR, scene_dir: Path = SCENE_DIR
) -> set[str]:
    """场景与脚本里声明的事件 id。

    表现节点自己声明它响应哪个事件（``@export var event_id``），
    管理器按这个 id 找它们。这里把两处都扫一遍：
    脚本里的默认值、场景里的显式覆盖。
    """
    found: set[str] = set()
    for path in script_dir.rglob("*.gd"):
        for match in _GD_EVENT_ID_RE.finditer(path.read_text(encoding="utf-8")):
            found.add(match.group(1))
    for path in scene_dir.rglob("*.tscn"):
        for match in _TSCN_EVENT_ID_RE.finditer(path.read_text(encoding="utf-8")):
            found.add(match.group(1))
    return found


def check_effects(
    table: dict,
    script_dir: Path = SCRIPT_DIR,
    scene_dir: Path = SCENE_DIR,
) -> list[str]:
    """每个事件都要有表现节点；表现节点的事件也都要在表里。"""
    errors: list[str] = []
    expected = {event["event_id"] for event in table.get("events", []) if "event_id" in event}
    effects = collect_effect_event_ids(script_dir, scene_dir)

    for missing in sorted(expected - effects):
        errors.append(
            f"事件 {missing} 没有任何表现节点声明它"
            "（事件会触发，但世界里看不到任何变化）"
        )
    for extra in sorted(effects - expected):
        errors.append(
            f"有表现节点声明了事件 {extra}，但事件表里没有它"
            "（改名后忘了改表的话，这个节点会一直白等）"
        )
    return errors


# --- 汇总 --------------------------------------------------------------------


def run_all(
    table_path: Path = TABLE_PATH,
    event_dir: Path = EVENT_DIR,
    manager_path: Path = MANAGER_PATH,
    script_dir: Path = SCRIPT_DIR,
    scene_dir: Path = SCENE_DIR,
) -> list[str]:
    """跑完所有检查，返回问题列表（空 = 全过）。"""
    table, errors = load_table(table_path)
    if table is None:
        return errors

    errors.extend(check_table(table))
    errors.extend(check_generated(table, event_dir))
    errors.extend(check_code_list(table, manager_path))
    errors.extend(check_effects(table, script_dir, scene_dir))
    return errors


def main() -> int:
    errors = run_all()
    if errors:
        print(f"世界事件表自检：{len(errors)} 个问题")
        for index, error in enumerate(errors, 1):
            print(f"  {index}. {error}")
        return 1
    print("世界事件表自检：通过")
    print("  · 事件表本身合法（条件类型与参数都在白名单内）")
    print("  · 生成的资源与表逐字段一致，目录里没有残留")
    print("  · 代码里的事件清单与表一致")
    print("  · 每个事件都有表现节点，表现节点的事件都在表里")
    return 0


if __name__ == "__main__":
    sys.exit(main())
