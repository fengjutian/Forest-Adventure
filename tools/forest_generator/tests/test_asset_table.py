"""键表契约的漂移守卫。

§4.1 的键表定义在 `lib/asset_keys.py`，Godot 侧的导入检查器读的是
`game/tests/fixtures/asset_table.json`。这两份必须永远一致——
Godot 侧不再自己抄一份，抄了就会写歪（那份副本已经漏过 `grass_tuft`）。

所以这里断言：**磁盘上的契约文件 == Python 侧当前状态**。
改了 `asset_keys.py` 却忘了跑 `main.py --emit-asset-table`，这里就红。

同样覆盖 `generator_version.json`：管线的版本号也是跨语言契约，
Godot 侧的检查项 13 要拿它跟 manifest 比对。
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import asset_keys, asset_table, build as build_lib  # noqa: E402


def test_asset_table_contract_matches_source() -> None:
    """磁盘上的键表契约文件与 asset_keys.py 一致。"""
    problems = asset_table.check_table()
    assert problems == [], "键表契约漂移：\n" + "\n".join(problems)


def test_asset_table_key_counts() -> None:
    """29 个键 = 13 植被 + 16 道具。"""
    table = asset_table.build_table()
    assert len(table["keys"]) == 29
    assert len(table["vegetation_keys"]) == 13
    assert len(table["prop_keys"]) == 16
    assert set(table["vegetation_keys"]) & set(table["prop_keys"]) == set()


def test_asset_table_glb_prefix_matches_filenames() -> None:
    """契约里的文件名前缀拼出的文件名，与 asset_keys.glb_filename 完全一致。

    这是最容易抄错的一段：`pine_3` 的变体字母是 `d` 不是 `c`，
    没有序号后缀的键（`rock` / `cabin`）字母一律是 `a`。
    """
    table = asset_table.build_table()
    for entry in table["assets"]:
        key = entry["key"]
        for lod in (0, 1, 2, 3):
            want = f"{entry['glb_prefix']}_lod{lod}.glb"
            got = asset_keys.glb_filename(key, lod)
            assert got == want, f"{key} 的 LOD{lod} 文件名不一致：{got} vs {want}"


def test_asset_table_write_is_deterministic() -> None:
    """写两次得到同样的字节——契约文件进版本库，不能每次生成都变。"""
    assert asset_table.table_bytes() == asset_table.table_bytes()


def test_generator_version_contract_matches_pipeline() -> None:
    """版本契约文件里的版本号 == 管线实际使用的版本号。"""
    path = asset_table.GENERATOR_VERSION_PATH
    assert path.exists(), "版本契约文件缺失：%s" % path
    data = json.loads(path.read_text(encoding="utf-8"))
    assert data["generator_version"] == build_lib.GENERATOR_VERSION
