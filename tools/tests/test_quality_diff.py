"""tools/quality_diff.py 的门禁行为测试。

这个脚本的职责是「当前截图 vs 已入库基线」，必须能失败：
一致时 0、超阈值时 1、没有可比对的图时 2。

跑法：python -m pytest tools -q
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import quality_diff  # noqa: E402


def _write(path: Path, value: int, size: tuple[int, int] = (8, 8)) -> None:
    """写一张纯色小图；颜色值就是像素差异的来源。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(np.full((size[1], size[0], 3), value, dtype=np.uint8)).save(path)


def _pair(tmp_path: Path, ref: int, cur: int) -> tuple[Path, Path]:
    reference = tmp_path / "reference"
    current = tmp_path / "current"
    _write(reference / "q2_ssao_camp.png", ref)
    _write(current / "q2_ssao_camp.png", cur)
    return reference, current


def _args(reference: Path, current: Path, *extra: str) -> list[str]:
    return ["--reference", str(reference), "--current", str(current), *extra]


def test_identical_images_pass(tmp_path: Path) -> None:
    reference, current = _pair(tmp_path, 128, 128)
    assert quality_diff.main(_args(reference, current, "--fail-over", "0")) == 0


def test_changed_image_exceeds_threshold(tmp_path: Path) -> None:
    reference, current = _pair(tmp_path, 10, 200)
    assert quality_diff.main(_args(reference, current, "--fail-over", "1")) == 1


def test_without_threshold_only_reports(tmp_path: Path) -> None:
    """不设阈值时保持只报告，不因差异返回失败。"""
    reference, current = _pair(tmp_path, 10, 200)
    assert quality_diff.main(_args(reference, current)) == 0


def test_missing_reference_dir_returns_2(tmp_path: Path) -> None:
    assert quality_diff.main(
        _args(tmp_path / "nope", tmp_path / "cur")
    ) == 2


def test_missing_current_shot_is_skipped(tmp_path: Path) -> None:
    """基线里有、本次没跑到的图只跳过，不让整次检查失败。"""
    reference, current = _pair(tmp_path, 128, 128)
    (current / "q2_ssao_path.png").unlink(missing_ok=True)
    _write(reference / "q2_ssao_path.png", 128)
    assert quality_diff.main(_args(reference, current)) == 0


def test_all_missing_returns_2(tmp_path: Path) -> None:
    reference, current = _pair(tmp_path, 128, 128)
    (current / "q2_ssao_camp.png").unlink()
    assert quality_diff.main(_args(reference, current)) == 2


def test_shape_mismatch_is_skipped(tmp_path: Path) -> None:
    """尺寸不一致（换了窗口大小 / 分辨率）跳过该图，而不是拿错图硬比。"""
    reference, current = _pair(tmp_path, 128, 128)
    _write(current / "q2_ssao_camp.png", 128, size=(9, 8))
    _write(current / "q2_ssao_path.png", 128)
    _write(reference / "q2_ssao_path.png", 128)
    assert quality_diff.main(_args(reference, current)) == 0


def test_tier_filter(tmp_path: Path) -> None:
    """--tiers 只比指定档位；过滤后没有可比对象应返回 2。"""
    reference, current = _pair(tmp_path, 128, 128)
    assert quality_diff.main(_args(reference, current, "--tiers", "q9")) == 2
    assert quality_diff.main(_args(reference, current, "--tiers", "q2_ssao")) == 0


@pytest.mark.parametrize("value", [0, 255])
def test_extremes_do_not_wrap(tmp_path: Path, value: int) -> None:
    """差值用 int16 计算，0 与 255 的差异不能因 uint8 回绕变成 1。"""
    reference, current = _pair(tmp_path, 0, 255)
    results = quality_diff.compare(reference, current)
    assert results[0]["changed_percent"] == pytest.approx(100.0)
    assert results[0]["mean_abs"] == pytest.approx(255.0)


def test_tier_names_with_underscores_are_split_at_last_underscore(
    tmp_path: Path,
) -> None:
    """档位名里有下划线（q2_ssao）也要能正确拆出机位。"""
    reference, current = _pair(tmp_path, 128, 128)
    (reference / "q2_ssao_path.png").unlink(missing_ok=True)
    _write(reference / "q2_ssao_path.png", 128)
    _write(current / "q2_ssao_path.png", 128)
    results = quality_diff.compare(reference, current)
    assert {r["tier"] for r in results} == {"q2_ssao"}
    assert {r["view"] for r in results} == {"camp", "path"}


# ---------------------------------------------------------------- 文档与命令的一致性
#
# 2026-12-07 的教训：那道闸门一直报红，根因不是画面变了，
# 而是**抓图命令**与录基线时不一致（一个开着垂直同步、一个自由跑）。
# 阈值和抓图命令都是「写下来就会漂」的东西，所以在这里钉住。


def _repo_text(relative: str) -> str:
    return (quality_diff.ROOT / relative).read_text(encoding="utf-8")


def test_documented_threshold_matches_constant() -> None:
    """文档里写的 --fail-over 必须是 quality_diff.DEFAULT_FAIL_OVER_PCT。

    阈值散落在 README、文档、CI 里各写一遍，迟早会写成三个数。
    """
    expected = quality_diff.DEFAULT_FAIL_OVER_PCT
    documents = [
        "README.md",
        "docs/quality-tiers.md",
        "docs/adoption-checklist.md",
    ]
    for name in documents:
        text = _repo_text(name)
        found = re.findall(r"--fail-over\s+([0-9.]+)", text)
        assert found, f"{name} 里没有 --fail-over 的写法"
        for value in found:
            assert float(value) == expected, (
                f"{name} 里的 --fail-over {value} 与常量 {expected} 不一致"
            )


def test_capture_command_is_the_same_everywhere() -> None:
    """抓图命令必须处处带 --disable-vsync。

    开着垂直同步抓的图与基线差 2%~3%，足够把闸门变成假警报。
    """
    targets = [
        "README.md",
        ".github/workflows/ci.yml",
        "game/tests/capture_quality.gd",
    ]
    for name in targets:
        text = _repo_text(name)
        assert "capture_quality.tscn" in text, f"{name} 里没有抓图命令"
        for line in text.splitlines():
            if "capture_quality.tscn" not in line:
                continue
            # 只看命令行本身：文档里的散文说明不算
            if "--path" in line or "--quit-after" in line or "godot" in line.lower():
                assert "--disable-vsync" in line, (
                    f"{name} 的抓图命令少了 --disable-vsync：{line.strip()}"
                )


def test_capture_script_reports_vsync_and_hides_live_readout() -> None:
    """抓图脚本必须问显示端的垂直同步状态，并藏掉实时 FPS 读数。

    实时 FPS 每次跑都不一样，混进像素比对只会把
    「画面变了」和「帧率读数变了」搅在一起。
    """
    text = _repo_text("game/tests/capture_quality.gd")
    assert "window_get_vsync_mode()" in text
    assert "debug_overlay.visible = false" in text


# ---------------------------------------------------------------- 对着真基线的负例
#
# 上面那些用例证明的是**退出码逻辑**；
# 下面两条证明的是**这套度量在真实画面上够灵**——拿入库基线本身做变异。


def test_real_baseline_matches_itself(tmp_path: Path) -> None:
    """基线与基线自己比：0.00%，退出码 0。"""
    names = sorted(p.name for p in quality_diff.DEFAULT_REFERENCE.glob("*.png"))
    assert names, "没有入库基线，视觉门禁无从谈起"
    reference = tmp_path / "reference"
    current = tmp_path / "current"
    reference.mkdir()
    current.mkdir()
    for name in names:
        Image.open(quality_diff.DEFAULT_REFERENCE / name).convert("RGB").save(reference / name)
        Image.open(quality_diff.DEFAULT_REFERENCE / name).convert("RGB").save(current / name)
    assert quality_diff.main(_args(reference, current)) == 0


def test_real_baseline_detects_a_one_pixel_shift(tmp_path: Path) -> None:
    """把真基线整体右移 1 像素，闸门必须失败。

    「相机动了一个像素」是最小的真实变化：实测 5.48% / 5.72%，
    远在阈值之上。这一条证明闸门抓得住它——
    只用合成小图的话，测的只是退出码分支，抓不到「这套度量灵不灵」。
    """
    names = sorted(p.name for p in quality_diff.DEFAULT_REFERENCE.glob("*.png"))
    assert names, "没有入库基线，视觉门禁无从谈起"
    reference = tmp_path / "reference"
    current = tmp_path / "current"
    reference.mkdir()
    current.mkdir()
    for name in names:
        source = Image.open(quality_diff.DEFAULT_REFERENCE / name).convert("RGB")
        source.save(reference / name)
        arr = np.array(source, dtype=np.uint8)
        arr[:, 1:] = arr[:, :-1]
        Image.fromarray(arr).save(current / name)
    assert quality_diff.main(
        _args(reference, current, "--fail-over", str(quality_diff.DEFAULT_FAIL_OVER_PCT))
    ) == 1
