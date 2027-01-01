"""把当前截图与**已入库的基线**逐像素比对，超阈值即失败。

原来的用法是「同一批截图里各档位互相比」，那只能回答「档位之间差多少」，
回答不了「这次改动有没有把画面改坏」——因为基线和当前都是同一次跑出来的。

现在分两个目录：

- ``--reference``：已入库的基线（默认 ``tools/baselines/quality``），跟着 Git 走；
- ``--current``：本次跑 ``tests/capture_quality.tscn`` 的产物（默认 ``build/screenshots/quality``）。

两边按**同名文件**配对（``<档位>_<机位>.png``），所以基线换机器也有效——
前提是抓图脚本把窗口尺寸钉死（见 ``capture_quality.gd`` 的 ``CAPTURE_SIZE``）。

用法::

    python tools/quality_diff.py                       # 只报告
    python tools/quality_diff.py --fail-over 2.5       # 超过 2.5% 像素变化即失败
    python tools/quality_diff.py --tiers q2_ssao --json

退出码：0 全部在阈值内（或未设阈值）；1 有图超阈值；2 没有可比对的图。
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_REFERENCE = ROOT / "tools" / "baselines" / "quality"
DEFAULT_CURRENT = ROOT / "build" / "screenshots" / "quality"

#: 单像素差异超过这个值才算「变了」，滤掉压缩噪声与一档内的细微抖动
PIXEL_THRESHOLD = 6

#: 本机跑视觉门禁时用的面积阈值（%）。数字是量出来的，不是拍的：
#:
#: - **噪声底**（同一份代码、同一条抓图命令）：机器空闲时 0.07%～0.22%；
#:   机器有负载时（旁边还跑着别的活）实测涨到 1.00%～1.46%。
#:   根因是 SSAO 每帧的随机采样：树冠、草叶这些细边的着色每次都不同
#:   （本仓库 `game/tests/capture_bow.gd` 早就写着这一点）。
#: - **真变化**（画面确实变了）：整体右移 1 像素就有 5.48%，
#:   高斯模糊 4.84%，亮度 +25% 是 99.96%。
#:
#: 2.5% 落在两者之间：比最坏噪声底高 1.7 倍，比最小的真实变化低 2.2 倍。
#: 想要更严的阈值，先把抓图环境变安静（见 docs/quality-tiers.md §8），
#: 而不是把阈值压到噪声底上——那道闸门一旦开始误报，就会被人无视。
#: **抓图命令必须与录基线时完全一致**（``--disable-vsync``），否则噪声底会涨到 2%~3%。
DEFAULT_FAIL_OVER_PCT = 2.5


def _load(directory: Path, name: str) -> np.ndarray:
    return np.asarray(Image.open(directory / name).convert("RGB"), dtype=np.int16)


def _split_name(name: str) -> tuple[str, str]:
    """``q2_ssao_camp.png`` → ``("q2_ssao", "camp")``。档位名里允许有下划线。"""
    stem = Path(name).stem
    tier, _, view = stem.rpartition("_")
    return tier, view


def compare(
    reference: Path,
    current: Path,
    tiers: list[str] | None = None,
) -> list[dict]:
    """按同名文件配对比对。缺失或不一致的文件记进 ``skipped``。"""
    results: list[dict] = []
    if not reference.is_dir():
        return [{"file": "-", "skipped": f"基线目录不存在：{reference}"}]

    for path in sorted(reference.glob("*.png")):
        tier, view = _split_name(path.name)
        if tiers and tier not in tiers:
            continue
        try:
            base = _load(reference, path.name)
        except OSError as exc:
            results.append({"file": path.name, "skipped": f"基线读取失败：{exc}"})
            continue

        try:
            other = _load(current, path.name)
        except FileNotFoundError:
            results.append({"file": path.name, "skipped": "本次没有这张图"})
            continue
        except OSError as exc:
            results.append({"file": path.name, "skipped": f"当前图读取失败：{exc}"})
            continue

        if other.shape != base.shape:
            results.append(
                {
                    "file": path.name,
                    "skipped": f"尺寸不一致 {other.shape} != {base.shape}",
                }
            )
            continue

        diff = np.abs(base - other).mean(axis=2)
        results.append(
            {
                "file": path.name,
                "tier": tier,
                "view": view,
                "mean_abs": float(diff.mean()),
                "changed_percent": float((diff > PIXEL_THRESHOLD).mean() * 100.0),
                "max": float(diff.max()),
            }
        )
    return results


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="画质截图与入库基线的像素差异")
    parser.add_argument(
        "--reference",
        metavar="DIR",
        default=str(DEFAULT_REFERENCE),
        help="已入库的基线目录（默认 game/tests/baselines/quality）",
    )
    parser.add_argument(
        "--current",
        metavar="DIR",
        default=str(DEFAULT_CURRENT),
        help="本次抓图目录（默认 build/screenshots/quality）",
    )
    parser.add_argument(
        "--tiers",
        metavar="LIST",
        default=None,
        help="只比这些档位，逗号分隔（默认比对基线里出现的全部档位）",
    )
    parser.add_argument(
        "--fail-over",
        metavar="PCT",
        type=float,
        default=None,
        help="任一图 changed 百分比超过该值即返回 1（不设则只打印）",
    )
    parser.add_argument("--json", action="store_true", help="以 JSON 输出结果")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    reference = Path(args.reference)
    current = Path(args.current)
    tiers = [t.strip() for t in args.tiers.split(",") if t.strip()] if args.tiers else None

    results = compare(reference, current, tiers)
    compared = [r for r in results if "skipped" not in r]

    if args.json:
        print(json.dumps(results, ensure_ascii=False, indent=2))
    else:
        for row in results:
            if "skipped" in row:
                print(f"  {row['file']:28s} 跳过：{row['skipped']}")
                continue
            print(
                f"  {row['file']:28s} mean_abs={row['mean_abs']:6.2f} "
                f"changed>{PIXEL_THRESHOLD}={row['changed_percent']:6.2f}%  "
                f"max={row['max']:3.0f}"
            )

    if not compared:
        print(f"[error] {reference} 与 {current} 之间没有可比对的图", file=sys.stderr)
        return 2

    if args.fail_over is not None:
        over = [r for r in compared if r["changed_percent"] > args.fail_over]
        if over:
            for row in over:
                print(
                    f"[error] {row['file']} 变化 {row['changed_percent']:.2f}% "
                    f"超过阈值 {args.fail_over:.2f}%",
                    file=sys.stderr,
                )
            return 1

    # **少抓的图不算通过。**
    #
    # 「这张图没抓到」和「这张图抓到了、且一模一样」在退出码上长得一模一样——
    # 都是「没报差异」。可前者意味着**这个机位根本没被验证过**：
    # 画面变了多少，只有真的比过才知道。
    # 抓图脚本只拍出一个机位就收工，闸门照样说「全部通过」，
    # 而这一轮压根没看过另一个机位的画面。
    #
    # **只在闸门模式（设了 `--fail-over`）下判红**：不设阈值时这一步是
    # 「只报告」（CI 用的就是那个模式，那里拍不全多半只是环境问题）。
    skipped = [r for r in results if "skipped" in r]
    if skipped and args.fail_over is not None:
        for row in skipped:
            print(
                f"[error] {row['file']} 没被比对：{row['skipped']}"
                "——跳过不等于通过，这个机位这一轮没被验证过",
                file=sys.stderr,
            )
        return 2

    return 0


if __name__ == "__main__":
    sys.exit(main())
