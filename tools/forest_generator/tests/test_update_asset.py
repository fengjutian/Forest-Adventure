"""局部重生成（§9 ``update_asset``）的隔离性测试。

§9 的第一条规则：**重生成单个资产只影响该 key**，其他资产的文件与 sha256 必须保持不变。

这条规则最容易在实现里破：一旦有人把「局部重生成」写成
「拿只含一个键的 manifest 覆盖旧 manifest」，其余资产就全没了——
而且**不会报任何错**：manifest 少了条目，运行时那些资产直接「不存在」。

所以这里对着磁盘上的真实文件与 manifest 条目逐一核对，
而不是只看「跑完了」「没抛异常」。
"""

from __future__ import annotations

import json
import shutil
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import build as build_lib  # noqa: E402
from lib import update as update_lib  # noqa: E402
from lib.manifest import sha256_file  # noqa: E402
from lib.seed import derive_seed  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[3]
PRESET = REPO_ROOT / "tools" / "forest_generator" / "presets" / "pine_valley.json"

#: 测试用的资产键：一个多 LOD 的植被、一个两档 LOD 的植被、一个道具。
#: 三个键足够验出「动了别人」，又不至于让每次跑测试都等太久。
TEST_KEYS = ["pine_0", "rock", "crate"]

#: 局部重生成用的改动（pine_0 换高度区间）
HEIGHT_CHANGE = [16.0, 20.0]


def _blender_or_skip():
    try:
        return build_lib.find_blender()
    except build_lib.BuildError as exc:
        pytest.skip(f"找不到 Blender：{exc}")


@pytest.fixture(scope="module")
def built(tmp_path_factory):
    """建一小批资产到临时目录，返回 (根目录, Blender 可执行文件)。"""
    blender = _blender_or_skip()
    root = tmp_path_factory.mktemp("update_asset")
    spec_path = root / "scene_spec.json"
    shutil.copyfile(PRESET, spec_path)
    spec = json.loads(spec_path.read_text(encoding="utf-8"))

    build_lib.build_assets(
        spec=spec,
        keys=TEST_KEYS,
        blender=blender,
        staging=root / "staging",
        target=root / "generated",
        generated_at="2026-01-01T00:00:00Z",
    )
    return root, blender


def _clone(built, tmp_path):
    """把已建好的产物复制一份，供会改动它的测试使用。

    模块级的构建只做一次；会改动产物的测试各自拿一份副本，
    免得测试之间互相踩（一个测试改了 pine_0，另一个测试就拿不到原始状态了）。
    """
    root, blender = built
    spec_path = tmp_path / "scene_spec.json"
    shutil.copyfile(root / "scene_spec.json", spec_path)
    target = tmp_path / "generated"
    shutil.copytree(root / "generated", target)
    return spec_path, target, blender


def _manifest(target: Path) -> dict:
    return json.loads((target / "manifest.json").read_text(encoding="utf-8"))


def _entries(target: Path) -> dict:
    return {entry["key"]: entry for entry in _manifest(target)["assets"]}


def _mesh_hashes(target: Path) -> dict:
    """meshes/ 下每个 GLB 的 sha256，键是相对 manifest 的路径。"""
    result = {}
    for path in sorted((target / "meshes").glob("*.glb")):
        result[f"meshes/{path.name}"] = sha256_file(path)
    return result


def _spec_entry(spec: dict, key: str) -> dict:
    for group in ("vegetation", "props"):
        for entry in spec["assets"][group]:
            if entry["key"] == key:
                return entry
    raise KeyError(key)


def _operation(key: str, changes: dict) -> dict:
    return {
        "operation": "update_asset",
        "region_id": "pine_valley",
        "key": key,
        "changes": changes,
    }


def test_update_asset_only_touches_the_target_key(built, tmp_path):
    """§9 第一条：重生成只影响该 key，其余资产的条目与文件一个字节都不变。"""
    spec_path, target, blender = _clone(built, tmp_path)

    before_entries = _entries(target)
    before_hashes = _mesh_hashes(target)

    update_lib.update_asset(
        spec_path=spec_path,
        target=target,
        operation=_operation("pine_0", {"height_m": HEIGHT_CHANGE}),
        blender=blender,
        staging=tmp_path / "staging",
        generated_at="2026-02-02T00:00:00Z",
    )

    after_entries = _entries(target)
    after_hashes = _mesh_hashes(target)

    # --- 键集合不变
    assert set(before_entries) == set(after_entries), "manifest 的键集合变了"

    # --- 其余键的条目原样保留
    for key, entry in before_entries.items():
        if key == "pine_0":
            continue
        assert after_entries[key] == entry, f"'{key}' 的 manifest 条目被改了"

    # --- 磁盘上的文件：只有 pine_0 的能变
    allowed = {
        file_entry["path"]
        for key in ("pine_0",)
        for file_entry in before_entries[key]["files"] + after_entries[key]["files"]
    }
    changed = {
        path
        for path in set(before_hashes) | set(after_hashes)
        if before_hashes.get(path) != after_hashes.get(path)
    }
    assert changed, "pine_0 的文件居然没变，改动没生效？"
    assert changed <= allowed, f"动了别的资产的文件：{sorted(changed - allowed)}"


def test_update_asset_updates_scene_spec(built, tmp_path):
    """SceneSpec 必须跟着改。

    不改的话，下次全量构建会把这次改动冲掉——
    manifest 说 pine_0 是 16~20 m，SceneSpec 还写着 7.5~12 m，
    检查项 10 会立刻报出来。
    """
    spec_path, target, blender = _clone(built, tmp_path)

    update_lib.update_asset(
        spec_path=spec_path,
        target=target,
        operation=_operation("pine_0", {"height_m": HEIGHT_CHANGE}),
        blender=blender,
        staging=tmp_path / "staging",
        generated_at="2026-02-02T00:00:00Z",
    )

    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    assert _spec_entry(spec, "pine_0")["height_m"] == HEIGHT_CHANGE
    # 别的键不受影响
    assert _spec_entry(spec, "rock")["height_m"] == [0.6, 1.8]


def test_update_asset_recomputes_seed(built, tmp_path):
    """派生种子重算，且只动这一个键的。"""
    spec_path, target, blender = _clone(built, tmp_path)

    before = {
        entry["key"]: entry
        for entry in json.loads((target / "seed_report.json").read_text(encoding="utf-8"))["assets"]
    }

    update_lib.update_asset(
        spec_path=spec_path,
        target=target,
        operation=_operation("pine_0", {"height_m": HEIGHT_CHANGE}),
        blender=blender,
        staging=tmp_path / "staging",
        generated_at="2026-02-02T00:00:00Z",
    )

    after = {
        entry["key"]: entry
        for entry in json.loads((target / "seed_report.json").read_text(encoding="utf-8"))["assets"]
    }

    base_seed = json.loads(spec_path.read_text(encoding="utf-8"))["seed"]
    assert after["pine_0"]["seed"] == derive_seed(base_seed, "pine_0")
    for key, entry in before.items():
        if key == "pine_0":
            continue
        assert after[key] == entry, f"'{key}' 的种子条目被改了"


def test_update_asset_removes_stale_lod_files(built, tmp_path):
    """LOD 变少时，该键不再需要的旧文件要删掉。

    不删的话仓库里会留一堆没人引用的孤儿 GLB——
    而且下次有人按目录扫文件重建 manifest 时，它们会冒出来。
    """
    spec_path, target, blender = _clone(built, tmp_path)

    before = {file_entry["path"] for file_entry in _entries(target)["rock"]["files"]}
    assert len(before) > 1, "rock 本来就只有一个 LOD，这条测不了"

    update_lib.update_asset(
        spec_path=spec_path,
        target=target,
        operation=_operation("rock", {"lods": [0]}),
        blender=blender,
        staging=tmp_path / "staging",
        generated_at="2026-02-02T00:00:00Z",
    )

    after = {file_entry["path"] for file_entry in _entries(target)["rock"]["files"]}
    assert len(after) < len(before)
    for relative in before - after:
        assert not (target / relative).exists(), f"旧文件没删：{relative}"


def test_update_asset_rejects_unknown_change_field(built, tmp_path):
    """不允许改的字段直接拒绝，且一个文件都不动。"""
    spec_path, target, blender = _clone(built, tmp_path)

    before_hashes = _mesh_hashes(target)
    before_manifest = (target / "manifest.json").read_text(encoding="utf-8")

    with pytest.raises(update_lib.UpdateError):
        update_lib.update_asset(
            spec_path=spec_path,
            target=target,
            operation=_operation("pine_0", {"key": "pine_1"}),
            blender=blender,
            staging=tmp_path / "staging",
            generated_at="2026-02-02T00:00:00Z",
        )

    assert _mesh_hashes(target) == before_hashes
    assert (target / "manifest.json").read_text(encoding="utf-8") == before_manifest


def test_update_asset_rejects_unknown_key(built, tmp_path):
    """表外的键直接拒绝。"""
    spec_path, target, blender = _clone(built, tmp_path)

    with pytest.raises(update_lib.UpdateError):
        update_lib.update_asset(
            spec_path=spec_path,
            target=target,
            operation=_operation("totally_made_up_key", {"height_m": [1.0, 2.0]}),
            blender=blender,
            staging=tmp_path / "staging",
            generated_at="2026-02-02T00:00:00Z",
        )


def test_update_asset_rejects_invalid_spec(built, tmp_path):
    """改动后的 SceneSpec 不合法就整个拒绝——不能改到一半。"""
    spec_path, target, blender = _clone(built, tmp_path)

    before_hashes = _mesh_hashes(target)
    before_manifest = (target / "manifest.json").read_text(encoding="utf-8")
    before_spec = spec_path.read_text(encoding="utf-8")

    with pytest.raises(update_lib.UpdateError):
        update_lib.update_asset(
            spec_path=spec_path,
            target=target,
            # 下界 > 上界：schema 过得去（两个数都 > 0），语义校验过不去
            operation=_operation("pine_0", {"height_m": [20.0, 16.0]}),
            blender=blender,
            staging=tmp_path / "staging",
            generated_at="2026-02-02T00:00:00Z",
        )

    assert _mesh_hashes(target) == before_hashes
    assert (target / "manifest.json").read_text(encoding="utf-8") == before_manifest
    assert spec_path.read_text(encoding="utf-8") == before_spec


def test_update_asset_rejects_wrong_region(built, tmp_path):
    """操作的 region_id 与 SceneSpec 对不上就拒绝。"""
    spec_path, target, blender = _clone(built, tmp_path)

    operation = _operation("pine_0", {"height_m": HEIGHT_CHANGE})
    operation["region_id"] = "some_other_region"

    with pytest.raises(update_lib.UpdateError):
        update_lib.update_asset(
            spec_path=spec_path,
            target=target,
            operation=operation,
            blender=blender,
            staging=tmp_path / "staging",
            generated_at="2026-02-02T00:00:00Z",
        )


def test_parse_operation_rejects_bad_payloads():
    """操作本身的校验：字段缺失、类型不对、操作类型不认识。"""
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation({"operation": "update_layer", "region_id": "r", "key": "pine_0"})
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation({"operation": "update_asset", "key": "pine_0"})
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation({"operation": "update_asset", "region_id": "r"})
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation({"operation": "update_asset", "region_id": "r", "key": "pine_0"})
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation(
            {"operation": "update_asset", "region_id": "r", "key": "nope", "changes": {}}
        )
    with pytest.raises(update_lib.UpdateError):
        update_lib.parse_operation("not an object")
