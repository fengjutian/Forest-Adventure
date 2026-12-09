"""``tools/check_region_sites.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查
和「检查器有效」看起来一模一样。所以每条检查都配一条负例：
把该坏的东西弄坏，断言它**确实**被报出来。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_region_sites as checker  # noqa: E402


# 区表夹具：雾林是 z ∈ [-512, -400] 的那条带，松木林是其余部分。
def _regions() -> dict[str, dict]:
    return {
        "pine_valley": {"id": "pine_valley", "z_min": -400.0, "z_max": 512.0},
        "fog_forest": {"id": "fog_forest", "z_min": -512.0, "z_max": -400.0},
    }


def _landmark(**overrides) -> dict:
    site = {
        "id": "fog_birch_grove",
        "region_id": "fog_forest",
        "kind": "landmark",
        "display_name": "白桦林",
        "x": -180.0,
        "z": -435.0,
        "radius": 9.0,
        "discovery_text": "雾里唯一亮起来的地方。",
        "reward_items": [],
    }
    site.update(overrides)
    return site


def _resource(**overrides) -> dict:
    site = {
        "id": "fog_herb_patch",
        "region_id": "fog_forest",
        "kind": "resource",
        "display_name": "雾里的药草",
        "x": -132.0,
        "z": -418.0,
        "radius": 2.0,
        "item_id": "herb",
        "amount": 2,
        "prompt": "采下这丛雾草",
    }
    site.update(overrides)
    return site


def _camp(**overrides) -> dict:
    site = {
        "id": "fog_wood_shed",
        "region_id": "fog_forest",
        "kind": "camp",
        "display_name": "林中的旧柴棚",
        "x": 185.0,
        "z": -498.0,
        "radius": 7.0,
        "discovery_text": "柴棚的檐下堆着劈好的柴，火塘还是温的。",
        "rest_prompt": "在火塘边歇一会儿",
    }
    site.update(overrides)
    return site


def _table(*sites: dict) -> dict:
    return {"schema": "region-sites/1", "sites": list(sites)}


# --- 仓库自身 ---------------------------------------------------------------


def test_repository_has_no_site_problems() -> None:
    """仓库里的地点表必须干净。"""
    errors = checker.run_all()
    assert errors == [], errors


# --- 表本身 -----------------------------------------------------------------


def test_table_schema_must_match(tmp_path: Path) -> None:
    """schema 不对 → 报错（读的是别处的表也要挡下来）。"""
    path = tmp_path / "sites.json"
    path.write_text(
        json.dumps({"schema": "别处的表/1", "sites": [_landmark()]}, ensure_ascii=False),
        encoding="utf-8",
    )
    table, errors = checker.load_table(path)
    assert table is None
    assert any("schema" in error for error in errors), errors


def test_duplicate_site_id_is_flagged() -> None:
    """id 重复 → 报错（两处同名会让存档与日志认错地方）。"""
    errors = checker.check_table(_table(_landmark(), _landmark(x=-100.0)))
    assert any("id 重复" in error for error in errors), errors


def test_illegal_site_id_is_flagged() -> None:
    """id 不合法 → 报错。"""
    errors = checker.check_table(_table(_landmark(id="白桦林")))
    assert any("id 不合法" in error for error in errors), errors


def test_empty_display_name_is_flagged() -> None:
    """显示名为空 → 报错（地图上会出现一个没名字的点）。"""
    errors = checker.check_table(_table(_landmark(display_name="  ")))
    assert any("display_name 为空" in error for error in errors), errors


def test_unknown_kind_is_flagged() -> None:
    """种类不认识 → 报错。"""
    errors = checker.check_table(_table(_landmark(kind="landmarkt")))
    assert any("kind 是" in error for error in errors), errors


def test_non_numeric_coordinate_is_flagged() -> None:
    """坐标不是数字 → 报错。"""
    errors = checker.check_table(_table(_landmark(x="偏西一点")))
    assert any("x 必须是数字" in error for error in errors), errors


def test_coordinate_outside_world_is_flagged() -> None:
    """坐标跑出世界 → 报错。"""
    errors = checker.check_table(_table(_landmark(x=-900.0)))
    assert any("超出了世界范围" in error for error in errors), errors


def test_non_positive_radius_is_flagged() -> None:
    """半径不大于 0 → 报错（触发器等于没有）。"""
    errors = checker.check_table(_table(_landmark(radius=0.0)))
    assert any("radius" in error for error in errors), errors


# --- 三种地点的字段 ---------------------------------------------------------


def test_landmark_without_discovery_text_is_flagged() -> None:
    """地标没有发现文案 → 报错（发现了没话说）。"""
    errors = checker.check_table(_table(_landmark(discovery_text="")))
    assert any("discovery_text 为空" in error for error in errors), errors


def test_resource_without_item_is_flagged() -> None:
    """资源点没有 item_id → 报错（采了没东西）。"""
    errors = checker.check_table(_table(_resource(item_id="")))
    assert any("item_id 为空" in error for error in errors), errors


def test_resource_with_non_positive_amount_is_flagged() -> None:
    """资源点数量不是正整数 → 报错。"""
    errors = checker.check_table(_table(_resource(amount=0)))
    assert any("amount 必须是正整数" in error for error in errors), errors


def test_landmark_carrying_item_id_is_flagged() -> None:
    """地标带 item_id → 报错（字段互斥）。"""
    errors = checker.check_table(_table(_landmark(item_id="herb")))
    assert any("不该有的字段" in error for error in errors), errors


def test_resource_carrying_discovery_text_is_flagged() -> None:
    """资源点带 discovery_text → 报错（字段互斥）。"""
    errors = checker.check_table(_table(_resource(discovery_text="这里有草")))
    assert any("不该有的字段" in error for error in errors), errors


def test_camp_without_rest_prompt_is_flagged() -> None:
    """据点没有 rest_prompt → 报错（歇脚时没话说）。"""
    errors = checker.check_table(_table(_camp(rest_prompt="")))
    assert any("rest_prompt 为空" in error for error in errors), errors


def test_camp_without_discovery_text_is_flagged() -> None:
    """据点没有 discovery_text → 报错（发现了没话说）。"""
    errors = checker.check_table(_table(_camp(discovery_text="")))
    assert any("discovery_text 为空" in error for error in errors), errors


def test_camp_carrying_item_id_is_flagged() -> None:
    """据点带 item_id → 报错（字段互斥）。

    **据点不是资源点**：它不产出材料，只产出「能歇脚」。
    混进 item_id 会让「这一条属于哪类」变得没法判。
    """
    errors = checker.check_table(_table(_camp(item_id="herb")))
    assert any("不该有的字段" in error for error in errors), errors


def test_landmark_carrying_rest_prompt_is_flagged() -> None:
    """地标带 rest_prompt → 报错（字段互斥）。"""
    errors = checker.check_table(_table(_landmark(rest_prompt="歇会儿")))
    assert any("不该有的字段" in error for error in errors), errors


def test_resource_carrying_rest_prompt_is_flagged() -> None:
    """资源点带 rest_prompt → 报错（字段互斥）。"""
    errors = checker.check_table(_table(_resource(rest_prompt="歇会儿")))
    assert any("不该有的字段" in error for error in errors), errors


def test_valid_camp_passes_table_checks() -> None:
    """合法的据点不该被误报（负例之外的正例）。

    没有这一条的话，「据点永远被当成非法」也能让闸门一直绿着。
    """
    errors = checker.check_table(_table(_camp()))
    assert errors == [], errors


# --- 发现奖励 ---------------------------------------------------------------


def test_reward_with_unknown_item_is_flagged() -> None:
    """奖励里的物品不存在 → 报错。

    发出去的是一样没有定义的东西：玩家背包里多出它，
    捡起来什么也做不了，而任务目标还在等它。
    """
    errors = checker.check_rewards(
        _table(_landmark(reward_items=[{"id": "moon_moss", "amount": 2}])),
        {"herb", "wood"},
    )
    assert any("没有这个物品" in error or "不存在" in error for error in errors), errors


def test_reward_without_id_is_flagged() -> None:
    """奖励缺 id → 报错。"""
    errors = checker.check_rewards(
        _table(_landmark(reward_items=[{"amount": 2}])), {"herb", "wood"}
    )
    assert any("缺 id" in error for error in errors), errors


def test_reward_with_non_positive_amount_is_flagged() -> None:
    """奖励数量不是正整数 → 报错。"""
    errors = checker.check_rewards(
        _table(_landmark(reward_items=[{"id": "wood", "amount": 0}])), {"herb", "wood"}
    )
    assert any("amount 必须是正整数" in error for error in errors), errors


def test_reward_must_be_a_list() -> None:
    """reward_items 不是数组 → 报错。"""
    errors = checker.check_rewards(
        _table(_landmark(reward_items={"id": "wood"})), {"herb", "wood"}
    )
    assert any("必须是数组" in error for error in errors), errors


def test_camp_carrying_reward_items_is_flagged() -> None:
    """据点带发现奖励 → 报错。

    **只有地标会在发现时发东西**：运行时 `_build_camp` 压根不读这个字段。
    表里写了不会有人发——「声明了但没实现」是最难自己发现的一类错。
    """
    errors = checker.check_table(
        _table(_camp(reward_items=[{"id": "wood", "amount": 2}]))
    )
    assert any("不该有的字段" in error for error in errors), errors


def test_resource_carrying_reward_items_is_flagged() -> None:
    """资源点带发现奖励 → 报错（同上：资源点没有发现流程）。"""
    errors = checker.check_table(
        _table(_resource(reward_items=[{"id": "wood", "amount": 2}]))
    )
    assert any("不该有的字段" in error for error in errors), errors


def test_valid_reward_passes_checks() -> None:
    """合法的发现奖励不该被误报（负例之外的正例）。"""
    site = _landmark(reward_items=[{"id": "wood", "amount": 2}])
    assert checker.check_table(_table(site)) == []
    assert checker.check_rewards(_table(site), {"herb", "wood"}) == []


def test_tres_reward_parsing_reads_id_and_amount() -> None:
    """读 .tres 里的奖励数组：键是带引号的，正则不能按「id = xxx」匹配。"""
    raw = 'Array[Dictionary]([{"id": &"wood", "amount": 2}])'
    assert checker.parse_tres_rewards(raw) == [("wood", 2)]


def test_tres_reward_parsing_reads_godot_format() -> None:
    """照 Godot 实际写出来的样子读：跨行、数量是浮点、字符串不带 & 前缀。"""
    raw = (
        'Array[Dictionary]([{\n'
        '"amount": 2.0,\n'
        '"id": "herb"\n'
        '}, {\n'
        '"amount": 3.0,\n'
        '"id": "wood"\n'
        '}])'
    )
    assert checker.parse_tres_rewards(raw) == [("herb", 2), ("wood", 3)]


def test_tres_reward_parsing_of_empty_value() -> None:
    """资源里没有这一行 → 空的奖励列表（不是报错）。"""
    assert checker.parse_tres_rewards(None) == []
    assert checker.normalize_rewards(None) == []


# --- 外键 -------------------------------------------------------------------


def test_region_id_must_exist() -> None:
    """region_id 指向不存在的区 → 报错。"""
    errors = checker.check_foreign_keys(
        _table(_landmark(region_id="misty_marsh")), _regions(), {"herb"}
    )
    assert any("区表里没有这个区" in error for error in errors), errors


def test_site_must_sit_inside_its_own_region() -> None:
    """地点摆在别的区的地里 → 报错。

    **这是最阴的一类错**：写着雾林名下的地点其实摆在松木林里，
    程序不会报错，玩家在雾林里就是找不到它。
    """
    errors = checker.check_foreign_keys(
        _table(_landmark(z=-100.0)), _regions(), {"herb"}
    )
    assert any("不在区 fog_forest 的区间" in error for error in errors), errors


def test_resource_item_must_exist() -> None:
    """资源点的 item_id 指向不存在的物品 → 报错。"""
    errors = checker.check_foreign_keys(
        _table(_resource(item_id="moon_moss")), _regions(), {"herb", "wood"}
    )
    assert any("没有这个物品" in error for error in errors), errors


def test_valid_site_passes_foreign_keys() -> None:
    """合法的地点不该被误报（负例之外的正例）。"""
    errors = checker.check_foreign_keys(
        _table(_landmark(), _resource(), _camp()), _regions(), {"herb", "wood"}
    )
    assert errors == [], errors


def test_camp_outside_its_region_is_flagged() -> None:
    """据点摆在别的区的地里 → 报错。

    据点比地标更容易摆错：它是「落脚点」，摆在松木林里的话，
    玩家在雾林里倒下后重生会被送到一个雾林之外的地方——
    看起来像重生坏了，其实是据点摆错了。
    """
    errors = checker.check_foreign_keys(
        _table(_camp(z=-100.0)), _regions(), {"herb", "wood"}
    )
    assert any("不在区 fog_forest 的区间" in error for error in errors), errors


# --- 生成的资源 -------------------------------------------------------------


def test_missing_generated_resource_is_flagged(tmp_path: Path) -> None:
    """表里有地点但没生成资源 → 报错。"""
    errors = checker.check_generated(_table(_landmark()), tmp_path)
    assert any("缺少资源" in error for error in errors), errors


def test_stale_generated_resource_is_flagged(tmp_path: Path) -> None:
    """目录里有表外的残留 → 报错。"""
    (tmp_path / "fog_old_thing.tres").write_text(
        '[gd_resource type="Resource" script_class="RegionSite" format=3]\n\n[resource]\nid = &"fog_old_thing"\n',
        encoding="utf-8",
    )
    errors = checker.check_generated(_table(), tmp_path)
    assert any("多余的地点资源" in error for error in errors), errors


def test_changed_table_without_regeneration_is_flagged(tmp_path: Path) -> None:
    """改了表却忘了重跑生成器 → 报错。

    Godot 不写「等于脚本默认值」的字段，所以比对时要把缺失的字段
    当成脚本默认值——否则这条检查会对每一个资源误报。
    """
    (tmp_path / "fog_birch_grove.tres").write_text(
        '[gd_resource type="Resource" script_class="RegionSite" format=3]\n\n'
        "[resource]\n"
        'id = &"fog_birch_grove"\n'
        'region_id = &"fog_forest"\n'
        'kind = &"landmark"\n'
        'display_name = "白桦林"\n'
        "x = -180.0\n"
        "z = -435.0\n"
        "radius = 9.0\n"
        'discovery_text = "雾里唯一亮起来的地方。"\n',
        encoding="utf-8",
    )
    # 表里的 z 改成了别的值，资源没跟上。
    errors = checker.check_generated(_table(_landmark(z=-450.0)), tmp_path)
    assert any("z" in error and "不一致" in error for error in errors), errors


def test_generated_resource_missing_field_defaults_to_script_value(tmp_path: Path) -> None:
    """资源里没写的字段按脚本默认值算，不该误报。"""
    (tmp_path / "fog_birch_grove.tres").write_text(
        '[gd_resource type="Resource" script_class="RegionSite" format=3]\n\n'
        "[resource]\n"
        'id = &"fog_birch_grove"\n'
        'region_id = &"fog_forest"\n'
        'kind = &"landmark"\n'
        'display_name = "白桦林"\n'
        "x = -180.0\n"
        "z = -435.0\n"
        "radius = 9.0\n"
        'discovery_text = "雾里唯一亮起来的地方。"\n',
        encoding="utf-8",
    )
    # 表里的 amount 是默认值 1、prompt 是默认值「采集」——资源里没写这两行。
    errors = checker.check_generated(_table(_landmark()), tmp_path)
    assert errors == [], errors


def _tres_with_reward(amount: int) -> str:
    """一份带发现奖励的地点资源。

    **照着 Godot 实际写出来的样子写**：奖励跨多行、数量是浮点、
    字典里的字符串不带 & 前缀。按想当然的格式写，
    这条比对就会一直读不出奖励——闸门会一直报「与表不一致」。
    """
    return (
        '[gd_resource type="Resource" script_class="RegionSite" format=3]\n\n'
        "[resource]\n"
        'id = &"fog_birch_grove"\n'
        'region_id = &"fog_forest"\n'
        'kind = &"landmark"\n'
        'display_name = "白桦林"\n'
        "x = -180.0\n"
        "z = -435.0\n"
        "radius = 9.0\n"
        'discovery_text = "雾里唯一亮起来的地方。"\n'
        "reward_items = Array[Dictionary]([{\n"
        f'"amount": {amount}.0,\n'
        '"id": "wood"\n'
        "}])\n"
    )


def test_changed_reward_without_regeneration_is_flagged(tmp_path: Path) -> None:
    """改了奖励却忘了重跑生成器 → 报错。

    奖励是「表里写了、运行时才发」的东西：改表不重跑，
    玩家走到地标上什么也没拿到，而支线任务还在等那份材料。
    """
    (tmp_path / "fog_birch_grove.tres").write_text(_tres_with_reward(2), encoding="utf-8")
    errors = checker.check_generated(
        _table(_landmark(reward_items=[{"id": "wood", "amount": 3}])), tmp_path
    )
    assert any("奖励" in error and "不一致" in error for error in errors), errors


def test_generated_reward_matching_table_passes(tmp_path: Path) -> None:
    """资源里的奖励与表一致 → 不该报错（负例之外的正例）。"""
    (tmp_path / "fog_birch_grove.tres").write_text(_tres_with_reward(2), encoding="utf-8")
    errors = checker.check_generated(
        _table(_landmark(reward_items=[{"id": "wood", "amount": 2}])), tmp_path
    )
    assert errors == [], errors


def test_generated_multiple_rewards_matching_table_passes(tmp_path: Path) -> None:
    """一条地点发两样东西 → 也要读得出来（多行、多条目）。"""
    (tmp_path / "fog_warden_camp.tres").write_text(
        '[gd_resource type="Resource" script_class="RegionSite" format=3]\n\n'
        "[resource]\n"
        'id = &"fog_warden_camp"\n'
        'region_id = &"fog_forest"\n'
        'kind = &"landmark"\n'
        'display_name = "守林人的旧窝棚"\n'
        "x = -64.0\n"
        "z = -487.0\n"
        "radius = 8.0\n"
        'discovery_text = "一间用新木搭的窝棚。"\n'
        "reward_items = Array[Dictionary]([{\n"
        '"amount": 2.0,\n'
        '"id": "herb"\n'
        "}, {\n"
        '"amount": 2.0,\n'
        '"id": "wood"\n'
        "}])\n",
        encoding="utf-8",
    )
    errors = checker.check_generated(
        _table(
            _landmark(
                id="fog_warden_camp",
                display_name="守林人的旧窝棚",
                x=-64.0,
                z=-487.0,
                radius=8.0,
                discovery_text="一间用新木搭的窝棚。",
                reward_items=[{"id": "herb", "amount": 2}, {"id": "wood", "amount": 2}],
            )
        ),
        tmp_path,
    )
    assert errors == [], errors


# --- 入口 -------------------------------------------------------------------


def test_main_exit_code_is_one_when_problems_found(tmp_path: Path, monkeypatch) -> None:
    """有问题时退出码必须是 1。"""
    table_path = tmp_path / "sites.json"
    table_path.write_text(
        json.dumps(_table(_landmark(region_id="nowhere")), ensure_ascii=False),
        encoding="utf-8",
    )
    monkeypatch.setattr(checker, "TABLE_PATH", table_path)
    monkeypatch.setattr(checker, "SITE_DIR", tmp_path)
    monkeypatch.setattr(checker, "REGION_TABLE_PATH", tmp_path / "missing.json")
    monkeypatch.setattr(checker, "ITEM_DIR", tmp_path / "missing")
    assert checker.main(["check_region_sites.py"]) == 1
