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
    """不设阈值时（只报告模式）缺一张图只跳过，不让整次检查失败。

    CI 用的就是只报告模式，那里拍不全往往只是环境问题。
    **闸门模式不一样**——见下面的 `test_missing_shot_fails_the_gate_mode`。
    """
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


# ---------------------------------------------------------------- 抓图必须与时间无关
#
# 2026-12-08 的教训：草木摇曳是 TIME 驱动的，相位取决于「开跑到现在过了多少秒」，
# 而那取决于机器当时的负载。实测**同一份代码只多等 6 帧**（0.1 秒），
# 像素差异就到了 2.27%~2.61%——比阈值 2.5% 还大。
# 闸门于是会把「这次抓图晚了 0.1 秒」当成「画面坏了」。
#
# 所以抓图脚本必须**冻住时间**：冻结之后同一份代码无论早晚抓、机器多忙，
# 抓出来的图逐字节相同（实测 0.00%），闸门只反映内容的变化。
# 下面这几条就是钉住这个约定：去掉冻结，测试必须变红。


def test_capture_script_freezes_time() -> None:
    """抓图脚本必须把时间冻住（Engine.time_scale = 0.0）。

    不冻的话，闸门量的是「抓图晚了多久」，不是「画面变了没有」。
    断言的是**没被注释掉的那一行**——注释掉等于没开。
    """
    text = _repo_text("game/tests/capture_quality.gd")
    assert re.search(r"^\s*Engine\.time_scale\s*=\s*0\.0\s*$", text, re.M), (
        "抓图脚本没有真正冻住时间，闸门会量到动画相位"
    )


def test_capture_script_reports_frozen_timescale() -> None:
    """抓图日志必须报出时间倍率：事后才知道基线是在什么状态下录的。"""
    text = _repo_text("game/tests/capture_quality.gd")
    assert "timescale=%s" in text, "抓图日志没有报时间倍率"
    assert "Engine.time_scale" in text


def test_capture_script_keeps_player_grounded() -> None:
    """冻住时间后玩家不会自己落地，状态机会停在 Airborne。

    基线图左下角显示「状态: Airborne」会让人以为游戏出问题了，
    所以抓图脚本要手动把状态切回 Grounded。
    """
    text = _repo_text("game/tests/capture_quality.gd")
    assert re.search(
        r"transition_to\(PlayerStateMachine\.State\.GROUNDED\)", text
    ), "抓图脚本没有把玩家状态切回 Grounded"


def test_quality_docs_mention_the_time_freeze() -> None:
    """文档必须写明「抓图冻住时间」这件事。

    这是最容易悄悄漂掉的一处：脚本改了、文档没改，
    下一个人照着文档理解噪声底，就会按旧数字判断门禁。
    """
    text = _repo_text("docs/quality-tiers.md")
    assert "Engine.time_scale" in text, "docs/quality-tiers.md 没写抓图为什么要冻住时间"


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


# --- 少抓的图不算通过 ------------------------------------------------------
#
# 「这张图没抓到」和「这张图抓到了、且一模一样」在退出码上长得一模一样：
# 都是「没报差异」。可前者意味着**这个机位这一轮根本没被验证过**——
# 画面变了多少，只有真的比过才知道。
# 抓图脚本只拍出一个机位就收工，闸门照样说「全部通过」。


def test_missing_shot_fails_the_gate_mode(tmp_path: Path) -> None:
    """**负例**：闸门模式下少抓一张图 → 必须判红。

    这正是「没跑到」与「跑了没事」在输出上长得一样的那个毛病：
    没抓到的那张图，报告里看不出它压根没被看过。
    """
    reference, current = _pair(tmp_path, 128, 128)
    _write(reference / "q2_ssao_path.png", 128)
    assert quality_diff.main(_args(reference, current, "--fail-over", "2.5")) == 2


def test_missing_shot_only_reports_without_a_threshold(tmp_path: Path) -> None:
    """不设阈值时保持「只报告」——CI 用的就是那个模式。

    CI 是 Linux + 软件光栅化，拍不全多半只是环境问题，
    不该因此把流水线弄红；真正的闸门在本地跑。
    """
    reference, current = _pair(tmp_path, 128, 128)
    _write(reference / "q2_ssao_path.png", 128)
    assert quality_diff.main(_args(reference, current)) == 0


def test_size_mismatch_also_fails_the_gate_mode(tmp_path: Path) -> None:
    """**负例**：尺寸对不上（换了窗口大小）同样等于没比过 → 判红。

    拿错图硬比出来的差异是假的，不如直接说「这张没比上」。
    """
    reference, current = _pair(tmp_path, 128, 128)
    _write(reference / "q2_ssao_path.png", 128, size=(16, 16))
    _write(current / "q2_ssao_path.png", 128, size=(8, 8))
    assert quality_diff.main(_args(reference, current, "--fail-over", "2.5")) == 2


def test_gate_mode_still_reports_the_threshold_failure_first(tmp_path: Path) -> None:
    """超阈值优先于「跳过」——画面真的变了比「没比上」更紧急。"""
    reference, current = _pair(tmp_path, 10, 200)
    _write(reference / "q2_ssao_path.png", 128)
    assert quality_diff.main(_args(reference, current, "--fail-over", "1")) == 1
