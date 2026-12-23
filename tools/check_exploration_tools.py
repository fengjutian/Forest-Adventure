"""探索工具的契约自检。

背景
----
``docs/game-design.md`` §4.2「探索工具」列了六件工具：
纸质地图、指南针、手电筒、望远镜、相机、营火工具。
代码里曾经只有其中四件——**望远镜与相机一件都没有**，
而 ``docs/open-world-design.md`` §7「地图通过探索逐步绘制」这条设计要求，
恰恰要靠相机把「远处看见的地标」记到地图上：
在相机出现之前，地图上的地标只有「走到跟前才发现」这一条途径，
远处认出来的东西带不回任何信息。

这一轮补上那两件，并加这道闸门：
**文档里写着的每一件探索工具，代码里都得有对应实现**。

检查项
------
1. **文档清单能读出来**：§4.2 的每一条都要解析出工具名
   （格式是「- 工具名：说明」）；
2. **每件工具都有实现**：按一张「工具 → 代码证据」的对照表，
   证据是「某个文件里必须出现的那段文字」（类名或方法名）；
3. **需要按键的工具在输入映射里有动作**：望远镜与相机各绑一个键；
4. **对照表里没有文档之外的工具**：多出来的那一件说明表和文档对不上，
   要么补文档，要么删实现。

跑法
----
    python tools/check_exploration_tools.py

退出码：0 = 全过；1 = 有问题（逐条打印）。也可用
``python -m pytest tools/tests -q`` 跑同一套断言。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

DESIGN_PATH = REPO_ROOT / "docs" / "game-design.md"
PROJECT_PATH = REPO_ROOT / "game" / "project.godot"

# §4.2 的小节标题。
SECTION_HEADING = "### 4.2 探索工具"

# 工具 → 代码证据。
#
# **证据是「某个文件里必须出现的那段文字」**，不是文件名：
# 文件名会被人改名，类名不会。
# 每一件都要有证据——只写文件名的话，文件在、内容被删了照样通过。
TOOL_EVIDENCE: dict[str, list[tuple[str, str]]] = {
    "纸质地图": [("game/scripts/ui/map_panel.gd", "class_name MapPanel")],
    "指南针": [("game/scripts/ui/compass_bar.gd", "class_name CompassBar")],
    "手电筒": [("game/scripts/gameplay/player.gd", "func toggle_flashlight")],
    "望远镜": [("game/scripts/gameplay/binoculars.gd", "class_name Binoculars")],
    "相机": [("game/scripts/gameplay/field_recorder.gd", "class_name FieldRecorder")],
    "营火工具": [
        ("game/scripts/interaction/campfire_interactable.gd", "class_name CampfireInteractable")
    ],
}

# 工具 → 输入映射里的动作名。
#
# **望远镜与相机是按下去才有用的东西**，没有键就等于没有。
# 这两条独立于「代码里有类」：类在、键没绑，玩家按不出来。
TOOL_ACTIONS: dict[str, str] = {
    "望远镜": "binocular",
    "相机": "record",
}

# §4.2 里的条目格式：「- 工具名：说明」。
_BULLET_RE = re.compile(r"^-\s*([^：:]+)[：:]\s*\S")


def read_text(path: Path) -> str:
    """读文件。读不了返回空串（由调用方报「读不到」）。"""
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return ""


def parse_tool_names(design_text: str) -> tuple[list[str], list[str]]:
    """从 §4.2 里解析出工具名。返回 (工具名列表, 错误列表)。

    **按小节标题定位，而不是按行号**：文档改版时行号会漂，
    按标题找才不会莫名其妙地失效。
    """
    errors: list[str] = []
    if SECTION_HEADING not in design_text:
        return [], [f"设计文档里找不到小节「{SECTION_HEADING}」"]

    section = design_text.split(SECTION_HEADING, 1)[1]
    # 小节到下一个标题为止。
    lines: list[str] = []
    for line in section.splitlines():
        if line.startswith("#"):
            break
        lines.append(line)

    names: list[str] = []
    for line in lines:
        stripped = line.strip()
        if not stripped.startswith("-"):
            continue
        match = _BULLET_RE.match(stripped)
        if not match:
            errors.append(
                f"§4.2 里的条目解析不出工具名：「{stripped}」"
                "（格式应该是「- 工具名：说明」）"
            )
            continue
        names.append(match.group(1).strip())
    if not names:
        errors.append("§4.2 里一条工具都没解析出来")
    return names, errors


def parse_input_actions(project_text: str) -> set[str]:
    """从 project.godot 的 [input] 段里读出动作名。"""
    actions: set[str] = set()
    if "[input]" not in project_text:
        return actions
    section = project_text.split("[input]", 1)[1]
    for line in section.splitlines():
        if line.startswith("["):
            break
        match = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)=", line)
        if match:
            actions.add(match.group(1))
    return actions


def check_tools(design_text: str, root: Path | None = None) -> list[str]:
    """文档里写的每一件工具，代码里都得有对应实现。

    ``root`` 默认在**调用时**从模块变量上取：写成默认参数的话值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效。
    """
    errors: list[str] = []
    root = root if root is not None else REPO_ROOT
    names, parse_errors = parse_tool_names(design_text)
    errors.extend(parse_errors)
    if not names:
        return errors

    for name in names:
        evidence = TOOL_EVIDENCE.get(name)
        if evidence is None:
            errors.append(
                f"工具「{name}」没有登记代码证据"
                "（在 TOOL_EVIDENCE 里补上，或者从文档里去掉）"
            )
            continue
        for relative, needle in evidence:
            path = root / relative
            if not path.exists():
                errors.append(f"工具「{name}」的实现文件不存在：{relative}")
                continue
            if needle not in read_text(path):
                errors.append(
                    f"工具「{name}」的实现里找不到「{needle}」"
                    f"（{relative}）——文件在、内容没了"
                )

    # 反向：表里有、文档里没有。
    for name in TOOL_EVIDENCE:
        if name not in names:
            errors.append(
                f"代码里有工具「{name}」，但设计文档 §4.2 里没写"
                "（要么补文档，要么删实现）"
            )
    return errors


def check_actions(design_text: str, project_text: str) -> list[str]:
    """需要按键的工具，输入映射里得有那个动作。"""
    errors: list[str] = []
    names, _ = parse_tool_names(design_text)
    if not names:
        return errors
    actions = parse_input_actions(project_text)
    if not actions:
        errors.append("project.godot 里读不出 [input] 段")
        return errors
    for name, action in TOOL_ACTIONS.items():
        if name not in names:
            continue
        if action not in actions:
            errors.append(
                f"工具「{name}」在输入映射里没有动作「{action}」"
                "（玩家按不出手）"
            )
    return errors


def main() -> int:
    design_text = read_text(DESIGN_PATH)
    project_text = read_text(PROJECT_PATH)
    if not design_text:
        print(f"读不到设计文档：{DESIGN_PATH}")
        return 1
    if not project_text:
        print(f"读不到工程设置：{PROJECT_PATH}")
        return 1

    errors = check_tools(design_text) + check_actions(design_text, project_text)
    if errors:
        print("探索工具契约自检未通过：")
        for error in errors:
            print(f"  - {error}")
        return 1
    print("探索工具契约自检通过：文档 §4.2 的每一件工具在代码里都有实现。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
