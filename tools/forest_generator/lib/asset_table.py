"""跨语言契约：把 §4.1 的键表导出成 JSON，给 Godot 侧读取。

**为什么要有这个文件**

§4.1 的键表是管线与运行时的接缝，定义在 `lib/asset_keys.py`。
Godot 侧的导入检查器（docs/forest-pipeline-spec.md §8）要用同一张表：
检查「manifest 里的键是不是都在键表内」「文件名符不符合 `type_variant_lod` 规范」。

两侧各抄一份必然写歪——那份 GDScript 副本已经漏过 `grass_tuft`，
而「变体字母」的推导规则（`pine_3` → `d`，无序号后缀 → `a`）抄一次就要抄两遍。
所以 Python 侧生成 JSON，GDScript 侧只读不抄，
再由 `tests/test_asset_table.py` 断言磁盘上的 JSON 与 `asset_keys.py` 一致——
漂移由测试拦下，而不是等到某天发现某个键没被检查。

**契约文件放在 `game/tests/fixtures/`**，与 `seed_golden.json` 同目录：
那是本仓库放跨语言契约夹具的地方（Python 生成、GDScript 读）。
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

from . import asset_keys

#: 仓库根目录（tools/forest_generator/lib/asset_table.py → 上溯四级）
REPO_ROOT = Path(__file__).resolve().parents[3]

#: 键表契约文件。Godot 侧读 res://tests/fixtures/asset_table.json。
ASSET_TABLE_PATH = REPO_ROOT / "game" / "tests" / "fixtures" / "asset_table.json"

#: 管线版本契约文件。Godot 侧读 res://tests/fixtures/generator_version.json。
GENERATOR_VERSION_PATH = REPO_ROOT / "game" / "tests" / "fixtures" / "generator_version.json"

#: 契约文件的 schema 版本。结构变了就 +1，Godot 侧据此拒绝不认识的版本。
#: 1.1：每个键新增 ``ground_sink_m``（允许的埋入深度，米）。
SCHEMA_VERSION = "1.1"


def build_table() -> dict[str, Any]:
    """从 `asset_keys.py` 构造键表。

    每个键给出：类别（植被/道具）、运行时接缝、变体、glTF category 段、
    文件名里的 name 段与变体字母，以及拼好的文件名前缀。
    """
    assets: list[dict[str, Any]] = []
    for key in asset_keys.ASSET_KEYS:
        info = asset_keys.KEY_INFO[key]
        name, letter = asset_keys.asset_name(key)
        gltf_category = asset_keys.GLTF_CATEGORY[key]
        assets.append(
            {
                "key": key,
                "group": info["category"],
                "seam": info["seam"],
                "variant": info["variant"],
                "gltf_category": gltf_category,
                "name": name,
                "variant_letter": letter,
                # 该键允许的埋入深度（米）：原点在地面，几何刻意探进土里。
                # 检查项 8 的「原点贴地」按这个值放宽。
                "ground_sink_m": info["ground_sink_m"],
                # content-pipeline.md §4.2：env_<category>_<name>_<letter>_lod<N>.glb
                "glb_prefix": f"env_{gltf_category}_{name}_{letter}",
            }
        )

    return {
        "schema_version": SCHEMA_VERSION,
        "keys": list(asset_keys.ASSET_KEYS),
        "vegetation_keys": list(asset_keys.VEGETATION_KEYS),
        "prop_keys": list(asset_keys.PROP_KEYS),
        "known_collisions": list(asset_keys.KNOWN_COLLISIONS),
        "gltf_category": dict(asset_keys.GLTF_CATEGORY),
        "assets": assets,
    }


def table_bytes() -> bytes:
    """键表 JSON 的字节表示（确定性：字段顺序固定、缩进 2、无尾随空格）。"""
    text = json.dumps(build_table(), ensure_ascii=False, indent=2)
    return (text + "\n").encode("utf-8")


def write_table(path: Path | None = None) -> Path:
    """把键表写到磁盘（原子替换）。返回写入的路径。"""
    target = Path(path) if path is not None else ASSET_TABLE_PATH
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(target.name + ".tmp")
    try:
        with open(tmp, "wb") as handle:
            handle.write(table_bytes())
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, target)
    except BaseException:
        if tmp.exists():
            tmp.unlink()
        raise
    return target


def check_table(path: Path | None = None) -> list[str]:
    """比对磁盘上的键表与 Python 侧的当前状态。

    返回差异描述列表；空列表表示一致。
    """
    target = Path(path) if path is not None else ASSET_TABLE_PATH
    try:
        actual = json.loads(target.read_text(encoding="utf-8"))
    except OSError as exc:
        return [f"读不到键表文件：{target}（{exc}）"]
    except json.JSONDecodeError as exc:
        return [f"键表文件不是合法 JSON：{exc}"]

    expected = build_table()
    problems: list[str] = []
    for field in (
        "schema_version",
        "keys",
        "vegetation_keys",
        "prop_keys",
        "known_collisions",
        "gltf_category",
    ):
        if actual.get(field) != expected.get(field):
            problems.append(f"字段 {field} 不一致（跑一次 main.py --emit-asset-table）")

    actual_assets = actual.get("assets")
    if not isinstance(actual_assets, list):
        problems.append("字段 assets 不是数组")
    else:
        actual_by_key = {
            entry.get("key"): entry for entry in actual_assets if isinstance(entry, dict)
        }
        for entry in expected["assets"]:
            key = entry["key"]
            got = actual_by_key.get(key)
            if got is None:
                problems.append(f"键 {key} 不在 assets 里")
                continue
            for field in (
                "glb_prefix", "name", "variant_letter", "gltf_category", "group",
                "ground_sink_m",
            ):
                if got.get(field) != entry[field]:
                    problems.append(
                        f"键 {key} 的 {field} 不一致：期望 {entry[field]}，实际 {got.get(field)}"
                    )
    return problems
