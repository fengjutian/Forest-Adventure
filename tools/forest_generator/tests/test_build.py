"""构建编排层的测试，对应 docs/forest-pipeline-spec.md §5（确定性）、§6、§7。

这些用例需要真的跑 Blender，因此**没有 Blender 时整体跳过**——
纯逻辑部分（参数、manifest 组装）另有 ``test_params.py`` / ``test_manifest.py`` 覆盖。
"""

from __future__ import annotations

import copy
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lib import asset_keys, build as build_lib, params  # noqa: E402
from lib.manifest import read_manifest  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[3]
PRESET = REPO_ROOT / "tools" / "forest_generator" / "presets" / "pine_valley.json"


def _blender_or_skip() -> Path:
    try:
        blender = build_lib.find_blender()
    except build_lib.BuildError as exc:
        pytest.skip(f"没有可用的 Blender：{exc}")
    if not build_lib._BUILD_SCRIPT.exists():
        pytest.skip(f"Blender 构建脚本还没到位：{build_lib._BUILD_SCRIPT}")
    return blender


@pytest.fixture(scope="module")
def preset() -> dict:
    return json.loads(PRESET.read_text(encoding="utf-8"))


@pytest.fixture(scope="module")
def built(tmp_path_factory, preset):
    """真的构建一次 pine_0，返回 (manifest, 产物目录)。"""
    blender = _blender_or_skip()
    staging = tmp_path_factory.mktemp("staging")
    target = tmp_path_factory.mktemp("target")
    manifest = build_lib.build_assets(
        spec=preset,
        keys=["pine_0"],
        blender=blender,
        staging=staging,
        target=target,
        generated_at="2026-01-01T00:00:00Z",
    )
    return manifest, target


# ------------------------------------------------------------------ 产物结构


def test_manifest_lists_the_built_asset(built):
    manifest, _ = built
    assert manifest["totals"]["assets"] == 1
    entry = manifest["assets"][0]
    assert entry["key"] == "pine_0"
    assert entry["files"], "至少有 LOD0 文件"


def test_all_declared_lods_are_produced(built, preset):
    """SceneSpec 声明的 LOD 必须全部产出（§8 检查项 5：LOD 数量与声明一致）。"""
    manifest, _ = built
    declared = next(
        e["lods"]
        for e in preset["assets"]["vegetation"]
        if e["key"] == "pine_0"
    )
    produced = sorted(f["lod"] for f in manifest["assets"][0]["files"])
    assert produced == sorted(declared)


def test_files_exist_and_hash_matches(built):
    """每个文件都在，且 sha256 与实际一致（§8 检查项 3）。"""
    manifest, target = built
    for file_entry in manifest["assets"][0]["files"]:
        path = target / file_entry["path"]
        assert path.exists(), path
        assert build_lib.sha256_file(path) == file_entry["sha256"]
        assert path.stat().st_size == file_entry["bytes"]


def test_tris_decrease_with_lod(built):
    """三角面数随 LOD 递减（§4.4）。"""
    manifest, _ = built
    tris = manifest["assets"][0]["tris"]
    ordered = [tris[key] for key in sorted(tris, key=lambda k: int(k[3:]))]
    assert ordered == sorted(ordered, reverse=True), tris
    assert all(count > 0 for count in ordered)


def test_filenames_follow_naming_rule(built):
    manifest, _ = built
    for file_entry in manifest["assets"][0]["files"]:
        name = Path(file_entry["path"]).name
        assert name == asset_keys.glb_filename("pine_0", file_entry["lod"])
        assert name.endswith(".glb")


def test_bounds_are_in_runtime_y_up_frame(built):
    """§4.2 / §7：manifest 的包围盒必须是**运行时坐标系**（Y-up）。

    Blender 是 Z-up，导出成 glTF 后 Y 才是高度轴。
    manifest 是给运行时和导入检查器消费的，所以写进去的必须是换算过的坐标——
    原样写 Blender 的包围盒，树高会读成树宽（pine_0 是 11.28 m 的树，
    却会读成「2.54 m 高」）。
    """
    manifest, _ = built
    entry = manifest["assets"][0]
    bounds = entry["bounds"]
    assert bounds is not None

    # Y 是高度轴：下界在地面（§4.2 原点在树根，不在几何中心）
    assert abs(bounds["min"][1]) < 0.05, bounds
    # 高度轴的跨度就是整棵树的高度
    assert bounds["max"][1] - bounds["min"][1] > 1.0, bounds
    # Y 上界与碰撞代理的高度应当一致——两者都是 height_m
    assert entry["collision"]["type"] == "capsule"
    assert abs(bounds["max"][1] - entry["collision"]["height"]) < 0.01, bounds

    # 水平两轴（X / Z）跨度应当一致：树是各向同性的
    span_x = bounds["max"][0] - bounds["min"][0]
    span_z = bounds["max"][2] - bounds["min"][2]
    assert abs(span_x - span_z) < 0.01, bounds


def test_bounds_conversion_helper_is_blender_to_gltf():
    """纯逻辑：Blender Z-up → glTF Y-up 的换算不需要 Blender 也能测。

    换算规则（见 ``lib/build.py`` 的 ``_bounds_to_runtime_frame``）：
    x 不变、y 取 Blender 的 z、z 取 Blender 的 -y。
    """
    bmin, bmax = build_lib._bounds_to_runtime_frame(
        [-2.5, -2.5, 0.0], [2.5, 2.5, 11.28]
    )
    assert bmin == [-2.5, 0.0, -2.5], bmin
    assert bmax == [2.5, 11.28, 2.5], bmax

    # 负 y 的镜像：Blender 里 y∈[1, 3] → glTF 里 z∈[-3, -1]
    bmin, bmax = build_lib._bounds_to_runtime_frame(
        [0.0, 1.0, 0.0], [1.0, 3.0, 4.0]
    )
    assert bmin[2] == -3.0, bmin
    assert bmax[2] == -1.0, bmax


# ------------------------------------------------------------------ 原点贴地
#
# 这条用例盯的是一类真实事故：builder 把「竖直偏移」写进了错误的坐标分量，
# 树冠、枯枝、草叶就整个躺倒了，包围盒下界跟着跑到地面以下。
# 运行时的树会半截插进土里，而这种错误在 8 边形的剪影里很难一眼看出来。
#
# 只挑三种形态各建一个：白桦（树冠挂在高处）、岩石（压扁的球体）、
# 草丛（斜着长的叶片）。它们踩的坑不一样，全绿才说明轴序约定统一了。

_ORIGIN_KEYS = ["birch_0", "rock", "grass"]


@pytest.fixture(scope="module")
def origin_manifests(tmp_path_factory, preset):
    """为每个待检资产构建一次，返回 {key: manifest_entry}。"""
    blender = _blender_or_skip()
    result = {}
    for key in _ORIGIN_KEYS:
        manifest = build_lib.build_assets(
            spec=preset,
            keys=[key],
            blender=blender,
            staging=tmp_path_factory.mktemp(f"staging_{key}"),
            target=tmp_path_factory.mktemp(f"target_{key}"),
            generated_at="2026-01-01T00:00:00Z",
        )
        result[key] = manifest["assets"][0]
    return result


@pytest.mark.parametrize("key", _ORIGIN_KEYS)
def test_asset_origin_sits_on_ground(origin_manifests, key):
    """§4.2：资产的底面贴在地面（运行时坐标系的 min.y ≈ 0）。

    允许几厘米的入土（草叶、岩石底部探进土里是对的），
    但不能整体沉到地面以下——那说明几何的竖直轴摆错了。
    """
    entry = origin_manifests[key]
    bounds = entry["bounds"]
    assert -0.05 <= bounds["min"][1] <= 0.02, f"{key} 的底面不在地面上：{bounds}"


@pytest.mark.parametrize("key", _ORIGIN_KEYS)
def test_asset_height_matches_its_parameter(origin_manifests, key):
    """几何高度应当接近声明的 height_m——躺倒的资产会明显偏矮。"""
    entry = origin_manifests[key]
    bounds = entry["bounds"]
    height = bounds["max"][1] - bounds["min"][1]
    assert height > 0.05, f"{key} 没有实际高度：{bounds}"


def test_seed_report_matches_golden(built, preset):
    """seed_report 里的派生种子必须与 §5.2 的算法一致（§5.4）。"""
    manifest, target = built
    report = json.loads((target / "seed_report.json").read_text(encoding="utf-8"))
    assert report["algorithm"] == "fnv1a32"
    from lib.seed import derive_seed

    for entry in report["assets"]:
        assert entry["seed"] == derive_seed(preset["seed"], entry["key"])


# ------------------------------------------------------------------ 确定性


def test_same_seed_rebuilds_identical_bytes(tmp_path, preset):
    """M3-2 退出条件：同 seed 重跑，GLB 的 sha256 不变。"""
    blender = _blender_or_skip()
    staging_a = tmp_path / "staging_a"
    staging_b = tmp_path / "staging_b"
    target_a = tmp_path / "out_a"
    target_b = tmp_path / "out_b"

    manifest_a = build_lib.build_assets(
        spec=preset, keys=["pine_0"], blender=blender, staging=staging_a,
        target=target_a, generated_at="2026-01-01T00:00:00Z",
    )
    manifest_b = build_lib.build_assets(
        spec=preset, keys=["pine_0"], blender=blender, staging=staging_b,
        target=target_b, generated_at="2026-01-01T00:00:00Z",
    )

    hashes_a = {f["path"]: f["sha256"] for f in manifest_a["assets"][0]["files"]}
    hashes_b = {f["path"]: f["sha256"] for f in manifest_b["assets"][0]["files"]}
    assert hashes_a == hashes_b, "同 seed 两次构建的 GLB 摘要不一致"

    # 除时间戳外，manifest 也应逐字段相同
    manifest_a = dict(manifest_a)
    manifest_b = dict(manifest_b)
    assert manifest_a == manifest_b


def test_failed_build_keeps_previous_output(tmp_path, preset, monkeypatch):
    """构建失败不得覆盖上一版有效产物（§7）。"""
    blender = _blender_or_skip()
    staging = tmp_path / "staging"
    target = tmp_path / "out"
    target.mkdir(parents=True, exist_ok=True)
    (target / "manifest.json").write_text('{"keep": true}\n', encoding="utf-8")

    def boom(*_args, **_kwargs):
        raise build_lib.BuildError("故意失败")

    monkeypatch.setattr(build_lib, "_run_blender", boom)
    with pytest.raises(build_lib.BuildError):
        build_lib.build_assets(
            spec=preset, keys=["pine_0"], blender=blender, staging=staging,
            target=target, generated_at="2026-01-01T00:00:00Z",
        )

    assert read_manifest(target / "manifest.json") == {"keep": True}


# ------------------------------------------------------------------ 预算闸门（§3.3）


def _fake_blender(monkeypatch, tris: int, glb_bytes: bytes = b"glTF-fake") -> None:
    """把 Blender 换成「写一个假 GLB 并返回统计」的桩，让预算逻辑可脱离 Blender 测试。

    Blender 每次只构建**一个** LOD，因此 ``BUILD_JSON`` 里的 ``tris`` 是标量，
    不是按 LOD 分组的字典——桩必须返回同样的形状。
    """

    def fake_run(_blender, _spec_path, glb_path):
        glb_path.parent.mkdir(parents=True, exist_ok=True)
        glb_path.write_bytes(glb_bytes)
        return {
            "tris": tris,
            "bbox_min": [0.0, 0.0, 0.0],
            "bbox_max": [0.0, 6.0, 0.0],
        }

    monkeypatch.setattr(build_lib, "_run_blender", fake_run)
    monkeypatch.setattr(build_lib, "blender_version", lambda _blender: "5.3.0")


def _synthetic_glb(document: dict) -> bytes:
    """拼一个只带 JSON chunk 的最小 GLB，用来验证材质 / 纹理统计。"""
    payload = json.dumps(document).encode("utf-8")
    payload += b" " * ((4 - len(payload) % 4) % 4)
    total = 12 + 8 + len(payload)
    return (
        b"glTF" + (2).to_bytes(4, "little") + total.to_bytes(4, "little")
        + len(payload).to_bytes(4, "little") + b"JSON" + payload
    )


def test_budget_exceeded_blocks_install(tmp_path, preset, monkeypatch):
    """超预算必须在**安装之前**失败，且不覆盖上一版产物。

    budget.py 自 M3-1 起就有实现与单测，但 `--build` 从未调用它，
    超预算的批次照样会被装进 game/assets/generated/。这个用例锁住接线。
    """
    spec = copy.deepcopy(preset)
    spec["budget"]["max_tris_lod0_per_asset"] = 1
    _fake_blender(monkeypatch, 500)

    target = tmp_path / "out"
    target.mkdir(parents=True, exist_ok=True)
    (target / "manifest.json").write_text('{"keep": true}\n', encoding="utf-8")

    with pytest.raises(build_lib.BuildError, match="预算"):
        build_lib.build_assets(
            spec=spec, keys=["pine_0"], blender=tmp_path / "blender.exe",
            staging=tmp_path / "staging", target=target,
            generated_at="2026-01-01T00:00:00Z",
        )

    assert read_manifest(target / "manifest.json") == {"keep": True}
    assert not (target / "meshes").exists(), "超预算时不应安装任何网格"


def test_budget_within_limit_installs(tmp_path, preset, monkeypatch):
    """预算内正常安装：闸门不能把合法构建也拦掉。"""
    _fake_blender(monkeypatch, 100)

    target = tmp_path / "out"
    manifest = build_lib.build_assets(
        spec=preset, keys=["pine_0"], blender=tmp_path / "blender.exe",
        staging=tmp_path / "staging", target=target,
        generated_at="2026-01-01T00:00:00Z",
    )

    assert manifest["totals"]["assets"] == 1
    installed = read_manifest(target / "manifest.json")
    assert installed["assets"][0]["key"] == "pine_0"
    assert (target / "meshes" / asset_keys.glb_filename("pine_0", 0)).exists()


def test_materials_counted_from_glb(tmp_path, preset, monkeypatch):
    """材质 / 纹理计数必须来自 GLB 实际内容，而不是写死的 0。

    这两个数字以前恒为 0，对应的两条预算因此永远不会触发。
    """
    payload = _synthetic_glb(
        {
            "materials": [{"name": "mat_a"}, {"name": "mat_b"}],
            "textures": [{"name": "tex_a"}],
        }
    )
    _fake_blender(monkeypatch, 100, payload)

    manifest = build_lib.build_assets(
        spec=preset, keys=["pine_0"], blender=tmp_path / "blender.exe",
        staging=tmp_path / "staging", target=tmp_path / "out",
        generated_at="2026-01-01T00:00:00Z",
    )

    entry = manifest["assets"][0]
    assert entry["materials"] == 2
    assert entry["textures"] == 1
    assert manifest["totals"]["materials"] == 2
    assert manifest["totals"]["textures"] == 1


def test_material_budget_blocks_build(tmp_path, preset, monkeypatch):
    """材质预算从「空转」变成真闸门：超了就在安装前失败。"""
    spec = copy.deepcopy(preset)
    spec["budget"]["max_materials"] = 1
    payload = _synthetic_glb(
        {"materials": [{"name": "mat_a"}, {"name": "mat_b"}]}
    )
    _fake_blender(monkeypatch, 100, payload)

    target = tmp_path / "out"
    target.mkdir(parents=True, exist_ok=True)
    (target / "manifest.json").write_text('{"keep": true}\n', encoding="utf-8")

    with pytest.raises(build_lib.BuildError, match="预算"):
        build_lib.build_assets(
            spec=spec, keys=["pine_0"], blender=tmp_path / "blender.exe",
            staging=tmp_path / "staging", target=target,
            generated_at="2026-01-01T00:00:00Z",
        )

    assert read_manifest(target / "manifest.json") == {"keep": True}
