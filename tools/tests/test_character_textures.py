"""角色细节贴图生成器的回归测试。

跑法：python -m pytest tools -q

这里的重点不是「图好不好看」，而是：
1. 四张图都能生成、尺寸正确；
2. 同一个 seed 逐字节一致（否则每次跑管线，角色外观都会变）；
3. 换 seed 会变（防止 seed 根本没接进随机源）。
"""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import gen_character_textures as gen  # noqa: E402

TILES = ("cloth", "leather", "skin", "metal")


def _run(out: Path, size: int = 128, seed: int = 41721) -> int:
    return gen.main(["--out", str(out), "--size", str(size), "--seed", str(seed)])


def test_generates_four_tiles(tmp_path: Path) -> None:
    assert _run(tmp_path) == 0
    for name in TILES:
        path = tmp_path / f"char_{name}.png"
        assert path.exists(), path
        with Image.open(path) as image:
            assert image.size == (128, 128)
            assert image.mode == "RGB"


def test_same_seed_is_byte_identical(tmp_path: Path) -> None:
    first = tmp_path / "a"
    second = tmp_path / "b"
    assert _run(first) == 0
    assert _run(second) == 0
    for name in TILES:
        assert (first / f"char_{name}.png").read_bytes() == (
            second / f"char_{name}.png"
        ).read_bytes(), f"{name} 两次生成结果不一致"


def test_different_seed_changes_texture(tmp_path: Path) -> None:
    first = tmp_path / "a"
    second = tmp_path / "b"
    assert _run(first, seed=1) == 0
    assert _run(second, seed=2) == 0
    # 皮肤几乎不依赖 seed，用布料判断即可
    assert (first / "char_cloth.png").read_bytes() != (
        second / "char_cloth.png"
    ).read_bytes()


def test_rejects_bad_size(tmp_path: Path) -> None:
    assert _run(tmp_path, size=32) == 2
    assert not (tmp_path / "char_cloth.png").exists()
