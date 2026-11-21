"""生成角色用的程序化细节贴图：布料织纹 / 皮革纹理 / 皮肤。

为什么不是一张「图集」：角色网格是盒体，没有可用的 UV（每个面都贴满 0..1，
拼图集只会把三块纹理同时糊在每个面上）。材质用 triplanar 投影采样，
因此三张独立的可平铺贴图才是正确的形态；三张都按同一 seed 生成，方便整体重跑。

贴图只负责「detail」：亮度接近白，靠明暗差表现织纹和磨损，
颜色仍由顶点色（albedo）决定——这样同一张贴图能复用到不同配色的角色上。

用法：
    python tools/gen_character_textures.py
    python tools/gen_character_textures.py --size 512 --seed 41721 --out game/assets/generated/character
"""

from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

DEFAULT_OUT = Path("game/assets/generated/character")
DEFAULT_SIZE = 512
DEFAULT_SEED = 41721


def _fbm(rng: np.random.Generator, size: int, octaves: int = 4) -> np.ndarray:
    """简单分形噪声：多尺度随机噪声叠加，范围大概 [-1, 1]。"""
    result = np.zeros((size, size), dtype=np.float32)
    amplitude = 1.0
    total = 0.0
    for octave in range(octaves):
        cells = 4 * (2**octave)
        grid = rng.normal(size=(cells, cells)).astype(np.float32)
        image = Image.fromarray(((grid + 1.0) * 127.5).astype(np.uint8)).resize(
            (size, size), Image.BICUBIC
        )
        layer = np.asarray(image, dtype=np.float32) / 127.5 - 1.0
        result += layer * amplitude
        total += amplitude
        amplitude *= 0.5
    return result / max(total, 1e-6)


def cloth(size: int, rng: np.random.Generator) -> np.ndarray:
    """平纹布：经纬各一组正弦条纹，叠一点脏污。"""
    axis = np.arange(size, dtype=np.float32)
    period = max(6.0, size / 64.0)
    warp = 0.5 + 0.5 * np.sin(axis * 2.0 * np.pi / period)
    weft = 0.5 + 0.5 * np.sin(axis * 2.0 * np.pi / period + np.pi * 0.5)
    weave = np.outer(weft, warp)
    # 织纹只压暗 12%，太强会变成条纹布
    base = 0.955 - 0.075 * (1.0 - weave)
    base += _fbm(rng, size, 3) * 0.025
    # 几块不规则的脏污
    stains = np.zeros((size, size), dtype=np.float32)
    for _ in range(5):
        cx, cy = rng.integers(0, size, size=2)
        radius = rng.uniform(size * 0.05, size * 0.14)
        yy, xx = np.mgrid[0:size, 0:size]
        dist = np.sqrt((xx - cx) ** 2 + (yy - cy) ** 2) / radius
        stains -= np.clip(1.0 - dist, 0.0, 1.0) * rng.uniform(0.03, 0.07)
    return np.clip(base + stains, 0.0, 1.0)


def leather(size: int, rng: np.random.Generator) -> np.ndarray:
    """皮革：细胞状颗粒 + 细小裂纹 + 边缘磨损（磨损靠更大尺度的斑驳）。"""
    grain = _fbm(rng, size, 4)
    # 把噪声做几次对比度拉伸，得到「颗粒」而不是云
    grain = np.tanh(grain * 2.2)
    base = 0.90 + grain * 0.08

    # 裂纹：随机短线段压暗
    cracks = Image.new("L", (size, size), 255)
    from PIL import ImageDraw

    draw = ImageDraw.Draw(cracks)
    for _ in range(26):
        x = rng.integers(0, size)
        y = rng.integers(0, size)
        angle = rng.uniform(0.0, 2.0 * np.pi)
        length = rng.uniform(size * 0.02, size * 0.07)
        x2 = x + np.cos(angle) * length
        y2 = y + np.sin(angle) * length
        draw.line((x, y, x2, y2), fill=int(rng.uniform(120, 190)), width=1)
    crack = np.asarray(cracks.filter(ImageFilter.GaussianBlur(0.6)), dtype=np.float32) / 255.0
    base *= 0.45 + 0.55 * crack

    # 大尺度斑驳：像被摸旧的地方
    blotch = _fbm(rng, size, 2)
    base *= 0.95 + 0.05 * blotch
    return np.clip(base, 0.0, 1.0)


def skin(size: int, rng: np.random.Generator) -> np.ndarray:
    """皮肤：极轻微的斑驳，几乎不动，只是别让它是一块死板的纯色。"""
    base = 0.985 + _fbm(rng, size, 3) * 0.012
    return np.clip(base, 0.0, 1.0)


def to_image(values: np.ndarray) -> Image.Image:
    rgb = (np.clip(values, 0.0, 1.0) * 255.0).astype(np.uint8)
    return Image.fromarray(np.dstack([rgb, rgb, rgb]), mode="RGB")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="生成角色细节贴图")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--size", type=int, default=DEFAULT_SIZE)
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED)
    args = parser.parse_args(argv)

    if args.size < 64 or args.size > 4096:
        print("尺寸必须在 64..4096 之间")
        return 2

    args.out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(args.seed)

    for name, builder in (("cloth", cloth), ("leather", leather), ("skin", skin)):
        values = builder(args.size, rng)
        path = args.out / f"char_{name}.png"
        to_image(values).save(path)
        mean = float(values.mean())
        print(f"{path}  {args.size}x{args.size}  mean={mean:.3f}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
