"""生成角色用的程序化细节贴图：布料织纹 / 皮革纹理 / 皮肤 / 拉丝金属。

为什么不是一张「图集」：角色网格是盒体，没有可用的 UV（每个面都贴满 0..1，
拼图集只会把三块纹理同时糊在每个面上）。材质用 triplanar 投影采样，
因此四张独立的可平铺贴图才是正确的形态；四张都按同一 seed 生成，方便整体重跑。

贴图只负责「detail」：亮度接近白，靠明暗差表现织纹和磨损，
颜色仍由顶点色（albedo）决定——这样同一张贴图能复用到不同配色的角色上。

**织纹的频率不能太高**。贴图是按世界坐标投影的，织纹落在屏幕上只有一两个
像素时，mipmap 救不回来——只会叠出一层大尺度的摩尔纹（斗篷变成棋盘格）。
所以织纹每格约两厘米，贴图升到 1024² 也是为了同样的目的：格子大了，
细节就得更多，否则整块布是平的。

用法：
    python tools/gen_character_textures.py
    python tools/gen_character_textures.py --size 1024 --seed 41721 --out game/assets/generated/character
"""

from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

DEFAULT_OUT = Path("game/assets/generated/character")
DEFAULT_SIZE = 1024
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
    """平纹布：经纬各一组正弦条纹，叠一点脏污。

    **相位要用噪声揉过**：两组正弦做外积得到的是**方格**，不是织纹——
    贴在斗篷上就是一层棋盘格，看着像塑料编织袋。揉过相位之后，
    经纬线会弯弯曲曲，才像布。

    织纹每张贴图 48 格。格数少了，单格在屏幕上就大于一个像素，
    才不会叠出摩尔纹。
    """
    axis = np.arange(size, dtype=np.float32)
    period = max(8.0, size / 48.0)
    phase = axis * (2.0 * np.pi / period)
    warp = 0.5 + 0.5 * np.sin(phase[None, :] + _fbm(rng, size, 2) * 2.4)
    weft = 0.5 + 0.5 * np.sin(phase[:, None] + _fbm(rng, size, 2) * 2.4 + np.pi * 0.5)
    # 经线为主、纬线为辅：全都要等权的话，网格感又回来了
    weave = 0.72 * warp + 0.28 * weft
    # 织纹只压暗 5%，太强会变成条纹布
    base = 0.978 - 0.050 * (1.0 - weave)
    # 纤维噪声：把还剩下的规则感盖掉
    base += _fbm(rng, size, 4) * 0.030
    # 几块不规则的脏污
    stains = np.zeros((size, size), dtype=np.float32)
    yy, xx = np.mgrid[0:size, 0:size]
    for _ in range(5):
        cx, cy = rng.integers(0, size, size=2)
        radius = rng.uniform(size * 0.05, size * 0.14)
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


def metal(size: int, rng: np.random.Generator) -> np.ndarray:
    """金属：低频的锤打起伏 + 几道划痕 + 一点氧化斑。

    **不做细密的拉丝纹**：条纹周期一旦小于两个像素就会叠出摩尔纹，
    金属在屏幕上本来就没几个像素，与其糊成一片噪点，不如只留大尺度的起伏。
    """
    base = 0.93 + _fbm(rng, size, 3) * 0.035
    # 锤打起伏：低频、对比拉高
    hammer = np.tanh(_fbm(rng, size, 2) * 1.6)
    base += hammer * 0.025

    # 几道浅浅的划痕：比起伏更长的随机线段
    scratches = Image.new("L", (size, size), 255)
    from PIL import ImageDraw

    draw = ImageDraw.Draw(scratches)
    for _ in range(14):
        y = rng.integers(0, size)
        x = rng.integers(0, size)
        length = rng.uniform(size * 0.06, size * 0.30)
        draw.line((x, y, x + length, y + rng.uniform(-2, 2)),
                  fill=int(rng.uniform(200, 235)), width=1)
    scratch = np.asarray(scratches.filter(ImageFilter.GaussianBlur(0.5)),
                         dtype=np.float32) / 255.0
    base *= 0.93 + 0.07 * scratch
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

    for name, builder in (("cloth", cloth), ("leather", leather),
                          ("skin", skin), ("metal", metal)):
        values = builder(args.size, rng)
        path = args.out / f"char_{name}.png"
        to_image(values).save(path)
        mean = float(values.mean())
        print(f"{path}  {args.size}x{args.size}  mean={mean:.3f}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
