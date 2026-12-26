"""``tools/check_exploration_tools.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查
和「检查器有效」看起来一模一样。所以每条检查都配一条负例：
把该坏的东西弄坏，断言它**确实**被报出来。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_exploration_tools as checker  # noqa: E402


# --- 夹具 ---------------------------------------------------------------------


def _doc(*tools: str) -> str:
    """造一份 §4.2 里有指定工具的设计文档。"""
    lines = ["# Forest Adventure 游戏设计文档", "", "### 4.2 探索工具", ""]
    for tool in tools:
        lines.append(f"- {tool}：说明。")
    lines += ["", "## 5. 世界结构", "", "后面的小节。", ""]
    return "\n".join(lines)


def _project(*actions: str) -> str:
    """造一份有指定输入动作的工程设置。"""
    lines = ["[input]", ""]
    for action in actions:
        lines += [
            f"{action}={{",
            '"deadzone": 0.5,',
            '"events": [Object(InputEventKey,"physical_keycode":90)]',
            "}",
            "",
        ]
    lines += ["[layer_names]", ""]
    return "\n".join(lines)


def _root(tmp_path: Path, doc: str, project: str, implementations: dict[str, str]) -> Path:
    """造一个临时仓库：设计文档 + 工程设置 + 实现文件。"""
    (tmp_path / "docs").mkdir(parents=True, exist_ok=True)
    (tmp_path / "docs" / "game-design.md").write_text(doc, encoding="utf-8")
    (tmp_path / "game").mkdir(parents=True, exist_ok=True)
    (tmp_path / "game" / "project.godot").write_text(project, encoding="utf-8")
    for relative, content in implementations.items():
        path = tmp_path / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    return tmp_path


def _full_implementations() -> dict[str, str]:
    """按对照表造出「每件工具都有实现」的代码。"""
    return {relative: needle for entries in checker.TOOL_EVIDENCE.values() for relative, needle in entries}


ALL_TOOLS = tuple(checker.TOOL_EVIDENCE.keys())
ALL_ACTIONS = tuple(checker.TOOL_ACTIONS.values())


# --- 仓库自身 -----------------------------------------------------------------


def test_repository_has_no_exploration_tool_problems() -> None:
    """仓库里的探索工具必须自洽。"""
    design = checker.read_text(checker.DESIGN_PATH)
    project = checker.read_text(checker.PROJECT_PATH)
    errors = checker.check_tools(design) + checker.check_actions(design, project)
    assert errors == [], "探索工具契约自检应该通过，但报了：%s" % errors


def test_design_doc_lists_the_six_tools() -> None:
    """设计文档 §4.2 里那六件工具都要能解析出来。"""
    design = checker.read_text(checker.DESIGN_PATH)
    names, errors = checker.parse_tool_names(design)
    assert errors == []
    assert set(names) == set(ALL_TOOLS)
    assert len(names) == 6


# --- 负例：每条检查都要能被触发 ------------------------------------------------


def test_missing_section_is_reported(tmp_path: Path) -> None:
    """文档里没有 §4.2 这一节 → 必须报错。

    **为什么要有这条**：小节标题改了名字，解析就会读到零件工具。
    零件工具既可能是「文档被删了」，也可能是「解析器坏了」——
    两种情况在输出上长得一模一样，所以必须显式报错，不能安静地通过。
    """
    root = _root(tmp_path, "# 标题\n\n没有探索工具这一节。\n", _project(), {})
    errors = checker.check_tools((root / "docs" / "game-design.md").read_text(encoding="utf-8"))
    assert errors, "缺少 §4.2 时必须报错"


def test_unparsable_bullet_is_reported(tmp_path: Path) -> None:
    """条目格式不对（没有「工具名：说明」）→ 必须报错。"""
    doc = "# 标题\n\n### 4.2 探索工具\n\n- 这一条没有冒号\n\n## 5. 别的\n"
    root = _root(tmp_path, doc, _project(), {})
    errors = checker.check_tools((root / "docs" / "game-design.md").read_text(encoding="utf-8"))
    assert errors, "条目解析不出工具名时必须报错"


def test_tool_without_evidence_is_reported(tmp_path: Path) -> None:
    """文档里多了一件没登记证据的工具 → 必须报错。"""
    doc = _doc(*ALL_TOOLS, "望远镜副镜")
    root = _root(tmp_path, doc, _project(*ALL_ACTIONS), _full_implementations())
    errors = checker.check_tools((root / "docs" / "game-design.md").read_text(encoding="utf-8"))
    assert any("望远镜副镜" in error for error in errors), errors


def test_missing_implementation_file_is_reported(tmp_path: Path) -> None:
    """实现文件不见了 → 必须报错。"""
    implementations = _full_implementations()
    del implementations["game/scripts/gameplay/binoculars.gd"]
    root = _root(tmp_path, _doc(*ALL_TOOLS), _project(*ALL_ACTIONS), implementations)
    design = (root / "docs" / "game-design.md").read_text(encoding="utf-8")
    errors = checker.check_tools(design, root)
    assert any("binoculars.gd" in error for error in errors), errors


def test_emptied_implementation_is_reported(tmp_path: Path) -> None:
    """文件在、内容没了 → 必须报错。

    **只看文件存在是不够的**：文件被清空了，闸门照样过，
    而游戏里那件工具已经没了。
    """
    implementations = _full_implementations()
    # **夹具里不能出现那个字符串**：注释里写「这里原来有 class_name Binoculars」
    # 就等于把要找的东西又塞回去了，闸门当然查不出来——
    # 负例自己坏掉的样子，和闸门坏掉的样子一模一样。
    implementations["game/scripts/gameplay/binoculars.gd"] = "# 望远镜\n# 这里原来有类名与实现，现在被清空了\n"
    root = _root(tmp_path, _doc(*ALL_TOOLS), _project(*ALL_ACTIONS), implementations)
    design = (root / "docs" / "game-design.md").read_text(encoding="utf-8")
    errors = checker.check_tools(design, root)
    assert any("Binoculars" in error for error in errors), errors


def test_extra_tool_not_in_doc_is_reported(tmp_path: Path) -> None:
    """代码里有工具、文档里没写 → 必须报错（要么补文档，要么删实现）。"""
    doc = _doc(*[name for name in ALL_TOOLS if name != "相机"])
    root = _root(tmp_path, doc, _project(*ALL_ACTIONS), _full_implementations())
    errors = checker.check_tools((root / "docs" / "game-design.md").read_text(encoding="utf-8"))
    assert any("相机" in error for error in errors), errors


def test_missing_input_action_is_reported(tmp_path: Path) -> None:
    """望远镜没绑键 → 必须报错。

    **代码里有类不等于玩家按得出来**：没有输入映射里的动作，
    这件工具在游戏里根本不存在。
    """
    project = _project(*[action for action in ALL_ACTIONS if action != "binocular"])
    root = _root(tmp_path, _doc(*ALL_TOOLS), project, _full_implementations())
    design = (root / "docs" / "game-design.md").read_text(encoding="utf-8")
    errors = checker.check_actions(design, project)
    assert any("binocular" in error for error in errors), errors


def test_missing_input_section_is_reported(tmp_path: Path) -> None:
    """工程设置里没有 [input] 段 → 必须报错（不能当成「一个动作都没有」）。"""
    project = "[application]\n\nconfig/name=\"Forest Adventure\"\n"
    root = _root(tmp_path, _doc(*ALL_TOOLS), project, _full_implementations())
    design = (root / "docs" / "game-design.md").read_text(encoding="utf-8")
    errors = checker.check_actions(design, project)
    assert errors, "读不出 [input] 段时必须报错"


# --- 正例 ---------------------------------------------------------------------


def test_consistent_repository_passes(tmp_path: Path) -> None:
    """文档、代码、输入映射三者一致时必须通过。"""
    root = _root(tmp_path, _doc(*ALL_TOOLS), _project(*ALL_ACTIONS), _full_implementations())
    design = (root / "docs" / "game-design.md").read_text(encoding="utf-8")
    project = (root / "game" / "project.godot").read_text(encoding="utf-8")
    errors = checker.check_tools(design, root) + checker.check_actions(design, project)
    assert errors == [], errors


def test_parse_input_actions_reads_the_section() -> None:
    """[input] 段里的动作名要能读出来，且不把后面的小节算进来。"""
    project = _project("move_forward", "binocular")
    project += "\n[layer_names]\n\n2d_physics/layer_1=\"World\"\n"
    actions = checker.parse_input_actions(project)
    assert "move_forward" in actions
    assert "binocular" in actions
    assert "layer_1" not in actions
