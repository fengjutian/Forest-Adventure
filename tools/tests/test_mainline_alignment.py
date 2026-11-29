"""``tools/check_mainline_alignment.py`` 的行为测试。

重点不是「现在通过」，而是**它在该失败的时候确实会失败**——
一个永远绿的检查等于没有检查。所以下面每条负例都先造一个坏现场，
再断言检查器确实抓到了。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import shutil
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_mainline_alignment as check  # noqa: E402


@pytest.fixture()
def doc_copy(tmp_path: Path) -> Path:
    """把两份被检查的文档复制到临时目录，供负例就地改坏。"""
    target = tmp_path / "docs"
    target.mkdir()
    for name in ("game-design.md", "first-scene-design.md"):
        shutil.copy(check.DOC_DIR / name, target / name)
    return target


def _game_design(doc_dir: Path) -> str:
    return (doc_dir / "game-design.md").read_text(encoding="utf-8")


# --- 真实仓库 ---------------------------------------------------------------


def test_repo_passes() -> None:
    """当前仓库必须全过。"""
    assert check.run_all() == []


# --- 文档回退 ---------------------------------------------------------------


def test_full_version_item_in_slice_doc_is_detected(doc_copy: Path) -> None:
    """§10 里又冒出「山脊信号装置」→ 必须报错。"""
    text = _game_design(doc_copy)
    text = text.replace(
        "## 10. 垂直切片验收场景",
        "## 10. 垂直切片验收场景\n\n修复**山脊信号装置**并收到神秘回应。",
    )
    (doc_copy / "game-design.md").write_text(text, encoding="utf-8")

    errors = check.check_docs(doc_copy)
    assert any("山脊信号装置" in e for e in errors), errors


def test_fuel_in_slice_doc_is_detected(doc_copy: Path) -> None:
    """§10 里又冒出「燃料」→ 必须报错（这是完整版的道具）。"""
    text = _game_design(doc_copy)
    text = text.replace(
        "## 10. 垂直切片验收场景",
        "## 10. 垂直切片验收场景\n\n收集保险丝、燃料和无线电频率记录。",
    )
    (doc_copy / "game-design.md").write_text(text, encoding="utf-8")

    errors = check.check_docs(doc_copy)
    assert any("燃料" in e for e in errors), errors


def test_missing_beat_in_slice_doc_is_detected(doc_copy: Path) -> None:
    """§10 少写了已实现的主线节拍 → 必须报错。"""
    text = _game_design(doc_copy)
    text = text.replace("营地无线电", "那台旧机器")
    (doc_copy / "game-design.md").write_text(text, encoding="utf-8")

    errors = check.check_docs(doc_copy)
    assert any("营地无线电" in e for e in errors), errors


def test_deleted_decision_section_is_detected(doc_copy: Path) -> None:
    """§11 决策记录被删 → 必须报错（裁决不许凭空消失）。"""
    text = _game_design(doc_copy)
    cut = text.find("## 11. 决策记录")
    assert cut > 0, "测试前提：仓库里应当有 §11"
    (doc_copy / "game-design.md").write_text(text[:cut], encoding="utf-8")

    errors = check.check_docs(doc_copy)
    assert any("§11" in e for e in errors), errors


def test_first_scene_doc_regression_is_detected(doc_copy: Path) -> None:
    """first-scene-design.md §4.6 回退到山脊读法 → 必须报错。"""
    path = doc_copy / "first-scene-design.md"
    text = path.read_text(encoding="utf-8")
    text = text.replace(
        "### 4.6 无线电：开启主任务",
        "### 4.6 无线电：开启主任务\n\n然后去修**山脊信号装置**。",
    )
    path.write_text(text, encoding="utf-8")

    errors = check.check_docs(doc_copy)
    assert any("山脊信号装置" in e for e in errors), errors


# --- 代码跑偏 ---------------------------------------------------------------


def _real_quests() -> dict[str, dict]:
    quests: dict[str, dict] = {}
    for path in sorted(check.QUEST_DIR.glob("*.tres")):
        quest = check.load_quest(path)
        quests[quest["id"]] = quest
    return quests


def test_shape_drift_is_detected() -> None:
    """auto_start 被翻掉（守林站任务会一直挂在 HUD 上）→ 必须报错。"""
    quests = _real_quests()
    quests["ranger_station_signal"]["auto_start"] = True

    errors = check.check_quest_shape(quests)
    assert any("auto_start" in e for e in errors), errors


def test_stage_order_drift_is_detected() -> None:
    """阶段顺序被改动 → 必须报错。"""
    quests = _real_quests()
    quests["camp_comm_radio"]["stages"] = list(
        reversed(quests["camp_comm_radio"]["stages"])
    )

    errors = check.check_quest_shape(quests)
    assert any("阶段顺序" in e for e in errors), errors


def test_unknown_target_is_detected() -> None:
    """目标指向不存在的物品 → 必须报错。"""
    quests = _real_quests()
    quests["camp_comm_radio"]["stages"][0]["objectives"][0] = (
        "collect_fuse",
        "item.collected",
        "no_such_fuse",
    )

    errors = check.check_targets_resolvable(quests)
    assert any("no_such_fuse" in e for e in errors), errors


def test_unknown_scene_target_is_detected() -> None:
    """目标指向场景里不存在的对象 → 必须报错。"""
    quests = _real_quests()
    quests["ranger_station_signal"]["stages"][1]["objectives"][0] = (
        "calibrate_radio",
        "device.repaired",
        "no_such_radio",
    )

    errors = check.check_targets_resolvable(quests)
    assert any("no_such_radio" in e for e in errors), errors


def test_extra_quest_is_reported() -> None:
    """多出一条不在清单里的任务资源 → 必须报错。"""
    quests = _real_quests()
    quests["fog_forest_radio"] = _real_quests()["camp_comm_radio"]

    errors = check.check_quest_shape(quests)
    assert any("fog_forest_radio" in e for e in errors), errors


# --- 解析器 -----------------------------------------------------------------


def test_extract_section_keeps_subsections() -> None:
    """§11 的正文包含它的 ### 子节（按标题层级截取，不是按第一个子标题截）。"""
    text = (check.DOC_DIR / "game-design.md").read_text(encoding="utf-8")
    body = check.extract_section(text, "11. 决策记录")
    assert body is not None
    assert "垂直切片收在守林站" in body
    assert "被否决" in body


def test_extract_section_missing_returns_none() -> None:
    assert check.extract_section("# 空文档\n", "10. 不存在") is None


def test_parse_tres_reads_stringname_and_refs() -> None:
    """极简解析器要认得 &"字符串"、普通字符串和 SubResource 引用。"""
    sections = check.parse_tres(
        '[sub_resource type="Resource" id="Obj_a"]\n'
        'id = &"alpha"\n'
        'event_type = &"item.collected"\n'
        'target = &"fuse"\n'
        '\n'
        '[resource]\n'
        'title = "一个标题"\n'
        'auto_start = true\n'
        'stages = [SubResource("Obj_a")]\n'
    )
    sub = sections[0]
    main = sections[1]
    assert sub.fields["id"] == "alpha"
    assert sub.fields["event_type"] == "item.collected"
    assert sub.fields["target"] == "fuse"
    assert main.fields["title"] == "一个标题"
    assert main.fields["auto_start"] == "true"
    assert main.refs == ["Obj_a"]
