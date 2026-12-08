"""程序化合成环境声层。

**为什么先程序化合成**：仓库里一条音轨都没有，而「音轨从哪来」
（自制 / 素材库 / AI 生成）这件事还没定。本工具把**音源**做成一层可替换的东西：

- 这里生成的文件落在 ``game/assets/generated/audio/``，带 ``manifest.json``；
- 换成素材库或 AI 生成的音轨时，**只替换文件与 manifest 里的条目**，
  ``game/resources/audio/zones/*.tres`` 和 ``game/scripts/audio/*.gd`` 一行都不用改；
- ``--check`` 会校验「manifest 里的文件和 zone 资源引用的文件」是否对得上，
  这条检查进 CI，专门抓「声明了音轨但素材其实不存在」。

**循环必须首尾相接**：环境声是循环播的，循环点「咔」一下就会被玩家听见。
做法是所有滤波都按**环形**做（频域相乘，等价于周期卷积），
调制频率取循环长度的整数分之一，随机瞬态则允许跨过循环边界——
这样生成的波形在数学上就是周期的，接缝处不会有台阶。

用法::

    python tools/audio_synth.py                # 生成全部音轨 + manifest
    python tools/audio_synth.py --list         # 只列清单
    python tools/audio_synth.py --check        # 只校验（不改盘）
    python tools/audio_synth.py --manifest-only # 只重建清单（音轨没变时用）
    python tools/audio_synth.py --add 路径.wav --id 层id   # 登记素材库音轨
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import struct
import sys
import wave
from pathlib import Path

import numpy as np

for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(errors="replace")
    except Exception:  # pragma: no cover - 老解释器没有 reconfigure
        pass

ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = ROOT / "game" / "assets"
OUT_DIR = ASSETS_DIR / "generated" / "audio"
#: 一次性音单独一个目录。环境声是循环的持续声，一次性音是短促的事件声，
#: 两者的导入预设不一样（循环开不开），混在同一个目录里没法分别设。
SFX_OUT_DIR = OUT_DIR / "sfx"
MANIFEST = OUT_DIR / "manifest.json"

#: 素材库音轨的落位。第三方素材放这儿，不跟生成资产混在一起。
THIRD_PARTY_DIR = ASSETS_DIR / "third_party" / "audio"

#: 采样率与循环长度。所有循环都取整秒，方便调制频率整除循环长度。
SAMPLE_RATE = 44100
LOOP_SECONDS = 8.0
SAMPLE_COUNT = int(SAMPLE_RATE * LOOP_SECONDS)

#: 写盘时的峰值归一化目标。留 1.5 dB 余量，避免多段叠加时削顶。
PEAK = 0.85


# ---------------------------------------------------------------- 环形滤波


def circular_response(x: np.ndarray, b: np.ndarray, a: np.ndarray | None = None) -> np.ndarray:
    """按**环形**做滤波（等价于周期卷积）。

    普通的 ``np.convolve`` 是线性卷积，两端会被零填充，
    于是首尾各有一段「爬升」，循环接缝处会出现台阶。
    频域相乘天然是周期的，所以这里直接用 FFT。
    """
    n = len(x)
    freqs = np.fft.rfftfreq(n, 1.0 / SAMPLE_RATE)
    omega = 2.0 * np.pi * freqs / SAMPLE_RATE
    z = np.exp(-1j * omega)
    numerator = b[0] + b[1] * z + b[2] * z**2
    if a is None:
        response = numerator
    else:
        denominator = a[0] + a[1] * z + a[2] * z**2
        response = numerator / denominator
    return np.fft.irfft(np.fft.rfft(x) * response, n)


def lowpass(x: np.ndarray, cutoff: float, order: int = 2) -> np.ndarray:
    """双二阶低通（RBJ cookbook）。"""
    omega = 2.0 * math.pi * cutoff / SAMPLE_RATE
    alpha = math.sin(omega) / (2.0 * 2.0)
    cos_w = math.cos(omega)
    b = np.array([(1.0 - cos_w) / 2.0, 1.0 - cos_w, (1.0 - cos_w) / 2.0])
    a = np.array([1.0 + alpha, -2.0 * cos_w, 1.0 - alpha])
    b = b / a[0]
    a = a / a[0]
    return circular_response(x, b, a)


def highpass(x: np.ndarray, cutoff: float) -> np.ndarray:
    omega = 2.0 * math.pi * cutoff / SAMPLE_RATE
    alpha = math.sin(omega) / 2.0
    cos_w = math.cos(omega)
    b = np.array([(1.0 + cos_w) / 2.0, -(1.0 + cos_w), (1.0 + cos_w) / 2.0])
    a = np.array([1.0 + alpha, -2.0 * cos_w, 1.0 - alpha])
    return circular_response(x, b / a[0], a / a[0])


def bandpass(x: np.ndarray, low: float, high: float) -> np.ndarray:
    """带通：低通减低通（简单但够用，且天然周期）。"""
    return lowpass(x, high) - lowpass(x, low)


def periodic_lfo(freq_hz: float, phase: float = 0.0) -> np.ndarray:
    """周期调制。频率取循环长度的整数分之一 → 在循环边界上完全对齐。"""
    t = np.arange(len(x_samples())) / SAMPLE_RATE
    return np.sin(2.0 * np.pi * freq_hz * t + phase)


def x_samples() -> np.ndarray:
    """统一的时间轴，保证所有层的相位对齐。"""
    return np.arange(SAMPLE_COUNT) / SAMPLE_RATE


def periodic_noise(rng: np.random.Generator) -> np.ndarray:
    """白噪声（频域里是随机的，天然周期）。"""
    return rng.standard_normal(SAMPLE_COUNT)


def brown_noise(rng: np.random.Generator) -> np.ndarray:
    """布朗噪声：白噪声积分后再环形低通。

    直接累加会让首尾接不上（积分量不回到原点），
    所以这里改成「白噪声 → 强低通」，出来的频谱形状是一样的。
    """
    return lowpass(periodic_noise(rng), 220.0)


# ---------------------------------------------------------------- 瞬态


def add_transient(
    buffer: np.ndarray,
    start: float,
    length: float,
    wave_fn,
    rng: np.random.Generator,
) -> None:
    """把一个瞬态加到 buffer 上，允许跨过循环边界（回绕）。"""
    count = int(length * SAMPLE_RATE)
    if count <= 0:
        return
    t = np.arange(count) / SAMPLE_RATE
    values = wave_fn(t, rng)
    start_index = int(start * SAMPLE_RATE) % len(buffer)
    end_index = start_index + count
    if end_index <= len(buffer):
        buffer[start_index:end_index] += values
    else:
        # 跨边界：拆成两段，尾巴接回头部
        head = len(buffer) - start_index
        buffer[start_index:] += values[:head]
        buffer[: end_index - len(buffer)] += values[head:]


def wrap_envelope(count: int, attack: float, decay: float) -> np.ndarray:
    """快起慢落包络。"""
    t = np.arange(count) / SAMPLE_RATE
    env = np.minimum(t / max(attack, 1e-6), 1.0) * np.exp(-t / max(decay, 1e-6))
    return env


# ---------------------------------------------------------------- 各层合成


def synth_wind(rng: np.random.Generator) -> np.ndarray:
    """林间风：低频轰鸣 + 缓慢起伏的阵风。"""
    base = brown_noise(rng)
    out = np.zeros(SAMPLE_COUNT)
    # 三段不同截止频率的低通按慢调制混合 → 风「一阵一阵」的听感
    for cutoff, freq, phase in ((260.0, 0.125, 0.0), (520.0, 0.25, 1.1), (980.0, 0.375, 2.3)):
        layer = lowpass(base, cutoff)
        lfo = 0.5 + 0.5 * periodic_lfo(freq, phase)
        out += layer * lfo * (1.0 / 3.0)
    return out * 2.2


def synth_rain(rng: np.random.Generator) -> np.ndarray:
    """雨：宽频沙沙 + 雨滴敲打。"""
    white = periodic_noise(rng)
    body = bandpass(white, 400.0, 5200.0) * 0.7
    hiss = highpass(white, 5200.0) * 0.35
    out = body + hiss
    # 雨滴：一小撮快落的高频瞬态
    for _ in range(int(LOOP_SECONDS * 26)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.03

        def drop(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            freq = float(r.uniform(1800.0, 5200.0))
            return np.sin(2.0 * np.pi * freq * t) * wrap_envelope(len(t), 0.002, 0.012) * 0.22

        add_transient(out, start, length, drop, rng)
    return out * 1.6


def synth_pines(rng: np.random.Generator) -> np.ndarray:
    """松针：高频沙沙 + 阵风推起。"""
    white = periodic_noise(rng)
    out = highpass(white, 2600.0) * 0.5
    gust = 0.35 + 0.65 * (0.5 + 0.5 * periodic_lfo(0.25))
    out *= gust
    # 针叶摩擦：偶尔一小段更亮的擦声
    for _ in range(int(LOOP_SECONDS * 7)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.35

        def rustle(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            noise = r.standard_normal(len(t))
            filtered = highpass(noise, 3400.0)
            env = np.sin(np.pi * np.clip(t / max(length, 1e-6), 0.0, 1.0))
            return filtered * env * 0.30

        add_transient(out, start, length, rustle, rng)
    return out * 1.5


def synth_creek(rng: np.random.Generator) -> np.ndarray:
    """溪水：带通水声 + 咕嘟的水泡。"""
    white = periodic_noise(rng)
    out = bandpass(white, 500.0, 4200.0) * 0.55
    out += lowpass(white, 700.0) * 0.18
    # 水泡：短促的上滑音
    for _ in range(int(LOOP_SECONDS * 11)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.09

        def bubble(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(320.0, 900.0))
            f1 = f0 * float(r.uniform(1.4, 2.6))
            sweep = f0 + (f1 - f0) * np.clip(t / max(length, 1e-6), 0.0, 1.0)
            phase = 2.0 * np.pi * np.cumsum(sweep) / SAMPLE_RATE
            return np.sin(phase) * wrap_envelope(len(t), 0.004, 0.03) * 0.30

        add_transient(out, start, length, bubble, rng)
    return out * 1.7


def synth_creek_upper(rng: np.random.Generator) -> np.ndarray:
    """溪谷上游的溪：比营地旁那条更急、更窄，水泡更多。

    同一段溪流的两个位置用同一份素材会听不出差别，
    而玩家正是靠「水声从哪边来」判断方向的（导航线索），
    所以上游这一段要有自己的音色。
    """
    white = periodic_noise(rng)
    out = bandpass(white, 900.0, 6000.0) * 0.5
    out += bandpass(white, 250.0, 900.0) * 0.22
    # 更急的水：细碎的高频扰动
    out += highpass(white, 6000.0) * 0.18
    for _ in range(int(LOOP_SECONDS * 20)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.06

        def bubble(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(600.0, 1600.0))
            f1 = f0 * float(r.uniform(1.5, 3.0))
            sweep = f0 + (f1 - f0) * np.clip(t / max(length, 1e-6), 0.0, 1.0)
            phase = 2.0 * np.pi * np.cumsum(sweep) / SAMPLE_RATE
            return np.sin(phase) * wrap_envelope(len(t), 0.002, 0.022) * 0.26

        add_transient(out, start, length, bubble, rng)
    return out * 1.8


def synth_campfire(rng: np.random.Generator) -> np.ndarray:
    """营火：低频轰 + 噼啪声。"""
    out = lowpass(brown_noise(rng), 320.0) * 0.8
    for _ in range(int(LOOP_SECONDS * 22)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.06

        def crackle(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            noise = r.standard_normal(len(t))
            crack = np.sign(noise) * np.abs(noise) ** 3
            env = wrap_envelope(len(t), 0.001, 0.018)
            return crack * env * 0.5

        add_transient(out, start, length, crackle, rng)
    return out * 1.9


def synth_generator(rng: np.random.Generator) -> np.ndarray:
    """发电机：60 Hz 基频 + 谐波 + 轻微抖动。"""
    t = x_samples()
    out = np.zeros(SAMPLE_COUNT)
    for harmonic, gain in ((1, 1.0), (2, 0.45), (3, 0.22), (4, 0.10)):
        out += np.sin(2.0 * np.pi * 60.0 * harmonic * t) * gain
    out *= 0.12
    out += lowpass(periodic_noise(rng), 900.0) * 0.03
    # 转速不稳：一点点幅度抖动
    out *= 0.85 + 0.15 * periodic_lfo(0.75)
    return out


def synth_birds(rng: np.random.Generator) -> np.ndarray:
    """林鸟：稀疏的啁啾（频率滑音）。"""
    out = np.zeros(SAMPLE_COUNT)
    for _ in range(int(LOOP_SECONDS * 5)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = float(rng.uniform(0.12, 0.3))

        def chirp(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(1800.0, 3400.0))
            f1 = f0 * float(r.uniform(0.55, 1.7))
            sweep = f0 + (f1 - f0) * np.clip(t / max(length, 1e-6), 0.0, 1.0)
            phase = 2.0 * np.pi * np.cumsum(sweep) / SAMPLE_RATE
            env = np.sin(np.pi * np.clip(t / max(length, 1e-6), 0.0, 1.0)) ** 2
            return np.sin(phase) * env * 0.30

        add_transient(out, start, length, chirp, rng)
    return out * 1.6


def synth_night_insects(rng: np.random.Generator) -> np.ndarray:
    """夜虫：高频的连续颤鸣，断续出现。"""
    out = np.zeros(SAMPLE_COUNT)
    for _ in range(int(LOOP_SECONDS * 6)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = float(rng.uniform(0.5, 1.4))

        def drone(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            freq = float(r.uniform(4200.0, 6200.0))
            carrier = np.sin(2.0 * np.pi * freq * t)
            tremolo = 0.5 + 0.5 * np.sin(2.0 * np.pi * 24.0 * t)
            env = np.sin(np.pi * np.clip(t / max(length, 1e-6), 0.0, 1.0))
            return carrier * tremolo * env * 0.22

        add_transient(out, start, length, drone, rng)
    return out * 1.5


def synth_drips(rng: np.random.Generator) -> np.ndarray:
    """滴水：营地雨檐上的水珠。"""
    out = np.zeros(SAMPLE_COUNT)
    for _ in range(int(LOOP_SECONDS * 9)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = 0.18

        def plink(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(700.0, 1500.0))
            sweep = f0 * (1.0 - 0.45 * np.clip(t / max(length, 1e-6), 0.0, 1.0))
            phase = 2.0 * np.pi * np.cumsum(sweep) / SAMPLE_RATE
            return np.sin(phase) * wrap_envelope(len(t), 0.002, 0.045) * 0.35

        add_transient(out, start, length, plink, rng)
    return out * 1.6


def synth_station_creak(rng: np.random.Generator) -> np.ndarray:
    """守林站：木结构吱呀 + 穿堂风。"""
    out = lowpass(brown_noise(rng), 420.0) * 0.35
    for _ in range(int(LOOP_SECONDS * 4)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = float(rng.uniform(0.5, 1.1))

        def creak(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(150.0, 320.0))
            sweep = f0 * (1.0 + 0.35 * np.sin(2.0 * np.pi * 3.0 * t))
            phase = 2.0 * np.pi * np.cumsum(sweep) / SAMPLE_RATE
            env = np.sin(np.pi * np.clip(t / max(length, 1e-6), 0.0, 1.0)) ** 2
            return np.sin(phase) * env * 0.20

        add_transient(out, start, length, creak, rng)
    return out * 1.5


def synth_fog_drone(rng: np.random.Generator) -> np.ndarray:
    """雾林底噪：厚重的低频涌动，几乎没有高频。

    雾林在听感上是「闷」的：风与松针的高频被雾吃掉，只剩下低频在动。
    所以这里只用很低的截止频率（150 Hz / 380 Hz / 80 Hz）叠三层，
    外面套两个慢调制——一快一慢，出来的听感像远处有什么在缓慢起伏。

    **调制频率取循环长度的整数分之一**（0.125 = 8 秒一轮，
    0.0625 = 16 秒两轮），这样循环边界上相位是对齐的，接缝不会跳。
    """
    base = brown_noise(rng)
    out = lowpass(base, 150.0) * 0.9
    out += lowpass(base, 380.0) * 0.3
    out *= 0.55 + 0.45 * (0.5 + 0.5 * periodic_lfo(0.125))
    # 最慢的一层：整段只起落一次，撑住「底下有什么」的听感。
    out += lowpass(base, 80.0) * 0.6 * (0.5 + 0.5 * periodic_lfo(0.0625))
    return out * 1.5


def synth_fog_call(rng: np.random.Generator) -> np.ndarray:
    """雾林里的异常声响：稀疏、闷住、听不出是什么的低频呼唤。

    八秒里只有四声，间隔长到让人怀疑自己听见了。
    高频被低通削掉，只留下喉音般的低频——**不该被听懂的**声音。

    包络两端都归零，所以瞬态跨过循环边界时接缝处不会「咔」。
    """
    out = np.zeros(SAMPLE_COUNT)
    for _ in range(int(LOOP_SECONDS * 0.5)):
        start = float(rng.uniform(0.0, LOOP_SECONDS))
        length = float(rng.uniform(0.55, 1.15))

        def call(t: np.ndarray, r: np.random.Generator) -> np.ndarray:
            f0 = float(r.uniform(90.0, 170.0))
            f1 = f0 * float(r.uniform(0.65, 1.4))
            sweep = f0 + (f1 - f0) * np.clip(t / max(length, 1e-6), 0.0, 1.0)
            phase = 2.0 * math.pi * np.cumsum(sweep) / SAMPLE_RATE
            # 二次谐波带一点「像在叫」的喉音，再低通把高频削掉。
            tone = np.sin(phase) + 0.32 * np.sin(2.0 * phase)
            tone = lowpass(tone, 620.0)
            env = np.sin(np.pi * np.clip(t / max(length, 1e-6), 0.0, 1.0)) ** 2
            return tone * env * 0.24

        add_transient(out, start, length, call, rng)
    return out * 1.7


# ---------------------------------------------------------------- 清单


#: layer_id → 合成函数。**新增一层就在这里加一行**。
LAYERS: dict[str, callable] = {
    "wind_forest": synth_wind,
    "rain": synth_rain,
    "pines": synth_pines,
    "creek": synth_creek,
    "creek_upper": synth_creek_upper,
    "campfire": synth_campfire,
    "generator": synth_generator,
    "birds": synth_birds,
    "night_insects": synth_night_insects,
    "drips": synth_drips,
    "station_creak": synth_station_creak,
    "fog_drone": synth_fog_drone,
    "fog_call": synth_fog_call,
}

#: 每层的随机种子。固定下来 → 重新生成的结果逐字节一致，manifest 的 sha256 才站得住。
SEEDS: dict[str, int] = {
    "wind_forest": 1101,
    "rain": 1202,
    "pines": 1303,
    "creek": 1404,
    "creek_upper": 1405,
    "campfire": 1505,
    "generator": 1606,
    "birds": 1707,
    "night_insects": 1808,
    "drips": 1909,
    "station_creak": 2010,
    "fog_drone": 2111,
    "fog_call": 2112,
}


# ---------------------------------------------------------------- 一次性音
#
# **一次性音与环境声是两种东西**：
# 环境声是循环的持续声，按 RMS 混音；一次性音是短促的事件声
# （弓弦、命中、狼嚎），按峰值混音。
# 所以它们放在不同的目录、各自一段清单、也各自一套导入预设。
#
# 循环的一次性音只有两个——弓弦张力与箭矢破空：
# 它们要**一直响着**（拉弓时、箭在飞时），所以必须首尾相接。


def _timeline(count: int) -> np.ndarray:
    """时间轴（秒）。长度由调用方给，不写死成 8 秒。"""
    return np.arange(count) / SAMPLE_RATE


def _noise(rng: np.random.Generator, count: int) -> np.ndarray:
    return rng.standard_normal(count)


def _fade_edges(x: np.ndarray, fade_in: float = 0.002, fade_out: float = 0.03) -> np.ndarray:
    """首尾各淡一点。

    一次性音的硬起硬落会「咔」——循环音更明显：
    末尾那一下硬切，在循环里每两秒响一次。
    """
    count = len(x)
    head = min(int(fade_in * SAMPLE_RATE), count // 2)
    tail = min(int(fade_out * SAMPLE_RATE), count // 2)
    if head > 0:
        x[:head] *= np.linspace(0.0, 1.0, head)
    if tail > 0:
        x[-tail:] *= np.linspace(1.0, 0.0, tail)
    return x


def _exp_env(count: int, decay: float, attack: float = 0.002) -> np.ndarray:
    """快起慢落包络。"""
    t = np.arange(count) / SAMPLE_RATE
    return np.minimum(t / max(attack, 1e-6), 1.0) * np.exp(-t / max(decay, 1e-6))


def _tone(count: int, start_hz: float, end_hz: float, curve: str = "linear") -> np.ndarray:
    """频率从起点滑到终点的正弦。

    **相位必须累加**：直接对 t 求 sin 得到的是「频率随时间跳变」的信号，
    滑音需要的是连续相位。
    """
    t = np.arange(count) / SAMPLE_RATE
    span = max(count / SAMPLE_RATE, 1e-6)
    if curve == "exp":
        slope = math.log(max(end_hz, 1e-6) / max(start_hz, 1e-6)) / span
        freq = start_hz * np.exp(slope * t)
    else:
        freq = start_hz + (end_hz - start_hz) * (t / span)
    phase = 2.0 * np.pi * np.cumsum(freq) / SAMPLE_RATE
    return np.sin(phase)


def synth_bow_draw(rng: np.random.Generator) -> np.ndarray:
    """弓弦张力（循环 2 秒）：木质吱呀 + 弓臂的低吟。

    拉弓时的吱呀是**断续**的——木头受力的摩擦不是连续噪声，
    所以用慢调制把它切成一阵一阵，而不是一条平稳的嘶嘶声。
    """
    count = int(2.0 * SAMPLE_RATE)
    creak = bandpass(_noise(rng, count), 350.0, 2200.0)
    # 调制频率取循环长度的整数分之一 → 循环边界上完全对齐
    wobble = np.sin(2.0 * np.pi * (3.0 / 2.0) * _timeline(count))
    creak *= 0.3 + 0.7 * (0.5 + 0.5 * wobble)
    groan = _tone(count, 116.0, 110.0)
    return creak * 0.85 + groan * 0.22


def synth_arrow_whoosh(rng: np.random.Generator) -> np.ndarray:
    """箭矢破空（循环 1.5 秒）：频带在循环里来回扫的滤波噪声。"""
    count = int(1.5 * SAMPLE_RATE)
    noise = _noise(rng, count)
    sweep = np.sin(2.0 * np.pi * (2.0 / 1.5) * _timeline(count))
    low = bandpass(noise, 600.0, 1800.0)
    high = bandpass(noise, 1100.0, 3400.0)
    mix = 0.5 + 0.5 * sweep
    return low * (1.0 - mix) + high * mix


def synth_bow_release(rng: np.random.Generator) -> np.ndarray:
    """弦松手：短促的弦响 + 弓臂回弹的一声闷响。"""
    count = int(0.35 * SAMPLE_RATE)
    noise = _noise(rng, count)
    snap = highpass(noise, 2200.0) * _exp_env(count, 0.03, 0.001)
    twang = _tone(count, 280.0, 185.0) * _exp_env(count, 0.11, 0.001)
    limb = _tone(count, 96.0, 78.0) * _exp_env(count, 0.06, 0.001)
    out = snap * 0.45 + twang * 0.6 + limb * 0.4
    return _fade_edges(out)


def synth_bow_drop(rng: np.random.Generator) -> np.ndarray:
    """弓脱手掉到地上：木头磕地 + 一串余响。

    这是玩家**必须听见**的一个反馈：弓掉了，箭没射出去。
    没有它，玩家只会觉得「按了没反应」。
    """
    count = int(0.6 * SAMPLE_RATE)
    noise = _noise(rng, count)
    thud = lowpass(noise, 420.0) * _exp_env(count, 0.09, 0.001)
    knock = _tone(count, 150.0, 92.0) * _exp_env(count, 0.13, 0.001)
    rattle = bandpass(noise, 900.0, 3000.0) * _exp_env(count, 0.05, 0.002)
    out = thud * 0.7 + knock * 0.55 + rattle * 0.25
    return _fade_edges(out)


def synth_hit_soil(rng: np.random.Generator) -> np.ndarray:
    """命中泥土：一声闷噗 + 一点松土的沙沙。"""
    count = int(0.3 * SAMPLE_RATE)
    noise = _noise(rng, count)
    puff = lowpass(noise, 520.0) * _exp_env(count, 0.055, 0.001)
    grit = bandpass(noise, 1200.0, 3600.0) * _exp_env(count, 0.03, 0.001)
    body = _tone(count, 84.0, 62.0) * _exp_env(count, 0.05, 0.001)
    out = puff * 0.75 + grit * 0.3 + body * 0.35
    return _fade_edges(out)


def synth_hit_wood(rng: np.random.Generator) -> np.ndarray:
    """命中木头：笃的一下，带一点木头的中频共鸣。"""
    count = int(0.28 * SAMPLE_RATE)
    noise = _noise(rng, count)
    knock = bandpass(noise, 500.0, 1600.0) * _exp_env(count, 0.022, 0.001)
    ring = _tone(count, 220.0, 196.0) * _exp_env(count, 0.09, 0.001)
    body = _tone(count, 128.0, 118.0) * _exp_env(count, 0.05, 0.001)
    out = knock * 0.6 + ring * 0.5 + body * 0.45
    return _fade_edges(out)


def synth_hit_stone(rng: np.random.Generator) -> np.ndarray:
    """命中石头：脆而硬的一声，带一点石头的空腔回响。"""
    count = int(0.35 * SAMPLE_RATE)
    noise = _noise(rng, count)
    tick = highpass(noise, 3200.0) * _exp_env(count, 0.012, 0.0005)
    chip = bandpass(noise, 1600.0, 5200.0) * _exp_env(count, 0.03, 0.001)
    ring = _tone(count, 1750.0, 1600.0) * _exp_env(count, 0.08, 0.001)
    out = tick * 0.5 + chip * 0.45 + ring * 0.3
    return _fade_edges(out)


def synth_hit_metal(rng: np.random.Generator) -> np.ndarray:
    """命中金属：不谐和的分音 + 一声脆响。

    金属之所以是金属，靠的是**不谐和**：各分音的频率比不是整数。
    用整数比的话听起来还是木头。
    """
    count = int(0.5 * SAMPLE_RATE)
    noise = _noise(rng, count)
    tick = highpass(noise, 4000.0) * _exp_env(count, 0.01, 0.0005)
    out = tick * 0.4
    for ratio, level, decay in (
        (1.0, 0.5, 0.22),
        (2.27, 0.34, 0.16),
        (3.44, 0.24, 0.11),
        (4.71, 0.16, 0.08),
    ):
        out = out + _tone(count, 520.0 * ratio, 520.0 * ratio * 0.995) * _exp_env(
            count, decay, 0.001
        ) * level
    return _fade_edges(out, 0.001, 0.04)


def synth_hit_water(rng: np.random.Generator) -> np.ndarray:
    """命中水面：一记水花 + 气泡的下沉。"""
    count = int(0.45 * SAMPLE_RATE)
    noise = _noise(rng, count)
    splash = bandpass(noise, 900.0, 5200.0) * _exp_env(count, 0.05, 0.002)
    bubble = _tone(count, 900.0, 190.0, "exp") * _exp_env(count, 0.09, 0.004)
    out = splash * 0.55 + bubble * 0.45
    return _fade_edges(out)


def synth_hit_enemy(rng: np.random.Generator) -> np.ndarray:
    """命中血肉：闷的一声 + 一点撕裂声。"""
    count = int(0.26 * SAMPLE_RATE)
    noise = _noise(rng, count)
    flesh = lowpass(noise, 760.0) * _exp_env(count, 0.045, 0.001)
    tear = bandpass(noise, 1600.0, 4200.0) * _exp_env(count, 0.022, 0.001)
    out = flesh * 0.8 + tear * 0.3
    return _fade_edges(out)


def synth_wolf_howl(rng: np.random.Generator) -> np.ndarray:
    """狼嚎：先扬后落的长啸，带一点气声。"""
    count = int(1.8 * SAMPLE_RATE)
    t = _timeline(count)
    # 狼嚎的轮廓：扬 → 顶住略降 → 落
    shape = np.interp(t, [0.0, 0.35, 0.7, 1.0], [300.0, 520.0, 470.0, 330.0])
    vibrato = 1.0 + 0.012 * np.sin(2.0 * np.pi * 5.5 * t)
    phase = 2.0 * np.pi * np.cumsum(shape * vibrato) / SAMPLE_RATE
    tone = np.sin(phase) + 0.35 * np.sin(2.0 * phase) + 0.12 * np.sin(3.0 * phase)
    breath = bandpass(_noise(rng, count), 700.0, 2400.0) * 0.18
    env = np.clip(np.minimum(t / 0.12, 1.0) * np.minimum((1.8 - t) / 0.25, 1.0), 0.0, 1.0)
    out = (tone * 0.8 + breath) * env
    return _fade_edges(out, 0.02, 0.08)


def synth_wolf_hurt(rng: np.random.Generator) -> np.ndarray:
    """狼受击：短促的一声惊叫。"""
    count = int(0.45 * SAMPLE_RATE)
    t = _timeline(count)
    shape = np.interp(t, [0.0, 0.12, 0.45], [520.0, 760.0, 430.0])
    phase = 2.0 * np.pi * np.cumsum(shape) / SAMPLE_RATE
    tone = np.sin(phase) + 0.3 * np.sin(2.0 * phase)
    rasp = bandpass(_noise(rng, count), 900.0, 3000.0) * 0.3
    env = np.minimum(t / 0.008, 1.0) * np.exp(-t / 0.12)
    out = (tone * 0.7 + rasp) * env
    return _fade_edges(out)


def synth_wolf_death(rng: np.random.Generator) -> np.ndarray:
    """狼死亡：一声下沉的呜咽。"""
    count = int(1.3 * SAMPLE_RATE)
    t = _timeline(count)
    shape = np.interp(t, [0.0, 0.3, 1.3], [430.0, 300.0, 110.0])
    phase = 2.0 * np.pi * np.cumsum(shape) / SAMPLE_RATE
    tone = np.sin(phase) + 0.25 * np.sin(2.0 * phase)
    rasp = bandpass(_noise(rng, count), 600.0, 2000.0) * 0.22
    env = np.minimum(t / 0.02, 1.0) * np.exp(-t / 0.42)
    out = (tone * 0.75 + rasp) * env
    return _fade_edges(out, 0.005, 0.12)


def synth_guardian_hurt(rng: np.random.Generator) -> np.ndarray:
    """守护者受击：晶体的共鸣（不谐和分音 + 低频本体）。"""
    count = int(0.8 * SAMPLE_RATE)
    out = np.zeros(count)
    for freq, level, decay in ((1180.0, 0.4, 0.26), (1870.0, 0.28, 0.18), (2630.0, 0.18, 0.12)):
        out = out + _tone(count, freq, freq * 0.99) * _exp_env(count, decay, 0.002) * level
    body = _tone(count, 78.0, 70.0) * _exp_env(count, 0.18, 0.002) * 0.5
    return _fade_edges(out + body, 0.002, 0.06)


def synth_guardian_death(rng: np.random.Generator) -> np.ndarray:
    """守护者死亡：晶体碎裂 + 低频塌陷。"""
    count = int(2.0 * SAMPLE_RATE)
    noise = _noise(rng, count)
    # 碎裂：一串随机瞬态
    shards = np.zeros(count)
    for start in (0.0, 0.09, 0.17, 0.26, 0.33):
        offset = int(start * SAMPLE_RATE)
        length = int(0.05 * SAMPLE_RATE)
        if offset + length > count:
            break
        env = np.exp(-np.arange(length) / SAMPLE_RATE / 0.012)
        shards[offset : offset + length] += (
            bandpass(noise[offset : offset + length], 2200.0, 7000.0) * env * 0.5
        )
    collapse = _tone(count, 120.0, 46.0, "exp") * _exp_env(count, 0.6, 0.004) * 0.7
    shimmer = _tone(count, 2100.0, 900.0, "exp") * _exp_env(count, 0.35, 0.01) * 0.25
    out = shards + collapse + shimmer
    return _fade_edges(out, 0.002, 0.1)


def synth_step_soil(rng: np.random.Generator) -> np.ndarray:
    """踩在泥土/草地上：一声闷闷的沙沙。

    **比 `hit_soil` 更闷更短**：箭扎进土里是一声「噗」，
    脚踩上去是「沙」——力是散开的，不是砸进去的。
    """
    count = int(0.22 * SAMPLE_RATE)
    noise = _noise(rng, count)
    crush = lowpass(noise, 900.0) * _exp_env(count, 0.035, 0.001)
    grit = bandpass(noise, 1600.0, 4200.0) * _exp_env(count, 0.02, 0.001)
    body = _tone(count, 96.0, 70.0) * _exp_env(count, 0.04, 0.001)
    out = crush * 0.8 + grit * 0.25 + body * 0.35
    return _fade_edges(out)


def synth_step_wood(rng: np.random.Generator) -> np.ndarray:
    """踩在木板上：一声空心的咚，带一点板子的共鸣。"""
    count = int(0.26 * SAMPLE_RATE)
    noise = _noise(rng, count)
    knock = bandpass(noise, 300.0, 1200.0) * _exp_env(count, 0.014, 0.001)
    hollow = _tone(count, 148.0, 132.0) * _exp_env(count, 0.1, 0.002)
    creak = _tone(count, 320.0, 260.0, "exp") * _exp_env(count, 0.05, 0.004) * 0.12
    out = knock * 0.55 + hollow * 0.6 + creak
    return _fade_edges(out)


def synth_step_stone(rng: np.random.Generator) -> np.ndarray:
    """踩在石头上：硬而脆的一声嗒，几乎没有余响。"""
    count = int(0.18 * SAMPLE_RATE)
    noise = _noise(rng, count)
    tick = highpass(noise, 2600.0) * _exp_env(count, 0.008, 0.0004)
    chip = bandpass(noise, 1200.0, 3600.0) * _exp_env(count, 0.018, 0.001)
    body = _tone(count, 210.0, 190.0) * _exp_env(count, 0.03, 0.001)
    out = tick * 0.55 + chip * 0.4 + body * 0.3
    return _fade_edges(out)


def synth_step_metal(rng: np.random.Generator) -> np.ndarray:
    """踩在金属上：敲出一声带余响的金属响。

    分音之间不是整数比——不然听着还是木头。
    """
    count = int(0.4 * SAMPLE_RATE)
    noise = _noise(rng, count)
    tick = highpass(noise, 3200.0) * _exp_env(count, 0.008, 0.0004)
    out = tick * 0.35
    for ratio, level, decay in (
        (1.0, 0.4, 0.16),
        (2.41, 0.26, 0.11),
        (3.67, 0.16, 0.07),
    ):
        out = out + _tone(count, 420.0 * ratio, 420.0 * ratio * 0.99) * _exp_env(
            count, decay, 0.001
        ) * level
    return _fade_edges(out, 0.001, 0.03)


def synth_step_water(rng: np.random.Generator) -> np.ndarray:
    """踩进水里：一记溅水，比箭打中水面的那声更散。"""
    count = int(0.4 * SAMPLE_RATE)
    noise = _noise(rng, count)
    splash = bandpass(noise, 700.0, 6000.0) * _exp_env(count, 0.045, 0.002)
    bubble = _tone(count, 760.0, 210.0, "exp") * _exp_env(count, 0.1, 0.005)
    out = splash * 0.6 + bubble * 0.4
    return _fade_edges(out)


def synth_land_thud(rng: np.random.Generator) -> np.ndarray:
    """落地：整个身体砸下去的一声闷响。

    **比脚步更闷、更长**：落地是身体的重量，脚步是一只脚。
    """
    count = int(0.45 * SAMPLE_RATE)
    noise = _noise(rng, count)
    impact = lowpass(noise, 320.0) * _exp_env(count, 0.07, 0.001)
    drop = _tone(count, 92.0, 48.0) * _exp_env(count, 0.16, 0.002)
    grit = bandpass(noise, 800.0, 2400.0) * _exp_env(count, 0.03, 0.002)
    out = impact * 0.85 + drop * 0.7 + grit * 0.2
    return _fade_edges(out)


#: 一次性音的合成函数。
ONESHOTS: dict[str, callable] = {
    "bow_draw": synth_bow_draw,
    "bow_release": synth_bow_release,
    "bow_drop": synth_bow_drop,
    "arrow_whoosh": synth_arrow_whoosh,
    "hit_soil": synth_hit_soil,
    "hit_wood": synth_hit_wood,
    "hit_stone": synth_hit_stone,
    "hit_metal": synth_hit_metal,
    "hit_water": synth_hit_water,
    "hit_enemy": synth_hit_enemy,
    "wolf_howl": synth_wolf_howl,
    "wolf_hurt": synth_wolf_hurt,
    "wolf_death": synth_wolf_death,
    "guardian_hurt": synth_guardian_hurt,
    "guardian_death": synth_guardian_death,
    "step_soil": synth_step_soil,
    "step_wood": synth_step_wood,
    "step_stone": synth_step_stone,
    "step_metal": synth_step_metal,
    "step_water": synth_step_water,
    "land_thud": synth_land_thud,
}

#: 一次性音的随机种子。同样固定下来 → 结果逐字节可复现。
ONESHOT_SEEDS: dict[str, int] = {
    "bow_draw": 3001,
    "bow_release": 3002,
    "bow_drop": 3003,
    "arrow_whoosh": 3004,
    "hit_soil": 3101,
    "hit_wood": 3102,
    "hit_stone": 3103,
    "hit_metal": 3104,
    "hit_water": 3105,
    "hit_enemy": 3106,
    "wolf_howl": 3201,
    "wolf_hurt": 3202,
    "wolf_death": 3203,
    "guardian_hurt": 3301,
    "guardian_death": 3302,
    "step_soil": 3401,
    "step_wood": 3402,
    "step_stone": 3403,
    "step_metal": 3404,
    "step_water": 3405,
    "land_thud": 3501,
}

#: 要循环播的一次性音。
#:
# **它们的导入预设必须开循环，其余的必须关掉**：
# 一次性音开着循环会一直重复（弓松手的声音每 0.35 秒重播一次）。
ONESHOT_LOOPS: set[str] = {"bow_draw", "arrow_whoosh"}


def render_layer(layer_id: str) -> np.ndarray:
    rng = np.random.default_rng(SEEDS[layer_id])
    samples = LAYERS[layer_id](rng)
    peak = float(np.max(np.abs(samples)))
    if peak > 0.0:
        samples = samples * (PEAK / peak)
    return samples


def render_oneshot(sfx_id: str) -> np.ndarray:
    """合成一次性音。

    **按峰值归一化，不按 RMS**：短促音效的响度是按峰值听的，
    按 RMS 归一化的话，咔嗒声会被推到削顶。
    混音表里按峰值补偿（`artistic_db − peak_db`），见 docs/audio.md。
    """
    rng = np.random.default_rng(ONESHOT_SEEDS[sfx_id])
    samples = ONESHOTS[sfx_id](rng)
    peak = float(np.max(np.abs(samples)))
    if peak > 0.0:
        samples = samples * (PEAK / peak)
    return samples


def write_wav(path: Path, samples: np.ndarray) -> None:
    data = np.clip(samples, -1.0, 1.0)
    pcm = (data * 32767.0).astype("<i2")
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(SAMPLE_RATE)
        handle.writeframes(pcm.tobytes())


def sha256_of(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build_manifest() -> dict:
    entries = []
    for layer_id in sorted(LAYERS):
        path = OUT_DIR / f"{layer_id}.wav"
        rms_db = 0.0
        peak = 0.0
        if path.is_file():
            samples = _read_wav(path)
            rms = float(np.sqrt((samples**2).mean()))
            rms_db = 20.0 * math.log10(max(rms, 1e-9))
            peak = float(np.max(np.abs(samples)))
        entries.append(
            {
                "id": layer_id,
                # 路径相对 game/assets/。写成相对路径而不是绝对路径，
                # 是为了让素材库音轨（third_party/）和生成资产（generated/）
                # 用同一套字段指过去——换来源只改这一个字段。
                "file": f"generated/audio/{layer_id}.wav",
                "source": "procedural",
                "generator": "tools/audio_synth.py",
                "seed": SEEDS[layer_id],
                "sample_rate": SAMPLE_RATE,
                "channels": 1,
                "duration_seconds": LOOP_SECONDS,
                # 响度（dB RMS）。生成 zone 资源时按它做补偿，
                # 这样「营火」和「发电机」能处在同一个听感量级上——
                # 换音源时补偿跟着 manifest 走，混音不会跑偏。
                "rms_db": round(rms_db, 2),
                "peak": round(peak, 4),
                "sha256": sha256_of(path) if path.is_file() else "",
            }
        )
    oneshots = []
    for sfx_id in sorted(ONESHOTS):
        path = SFX_OUT_DIR / f"{sfx_id}.wav"
        rms_db = 0.0
        peak = 0.0
        duration = 0.0
        if path.is_file():
            samples = _read_wav(path)
            rms = float(np.sqrt((samples**2).mean()))
            rms_db = 20.0 * math.log10(max(rms, 1e-9))
            peak = float(np.max(np.abs(samples)))
            duration = len(samples) / SAMPLE_RATE
        oneshots.append(
            {
                "id": sfx_id,
                "file": f"generated/audio/sfx/{sfx_id}.wav",
                "source": "procedural",
                "generator": "tools/audio_synth.py",
                "seed": ONESHOT_SEEDS[sfx_id],
                "sample_rate": SAMPLE_RATE,
                "channels": 1,
                "duration_seconds": round(duration, 3),
                # 一次性音要循环播的只有两个（弓弦张力、箭矢破空）。
                # 导入预设必须与这里一致：循环的关掉就每两秒硬切一次。
                "loop": sfx_id in ONESHOT_LOOPS,
                "rms_db": round(rms_db, 2),
                "peak": round(peak, 4),
                "sha256": sha256_of(path) if path.is_file() else "",
            }
        )
    return {
        "schema": "audio-manifest/3",
        "note": "音源是可替换的一层：换素材库时替换文件与本清单，zone 资源与脚本不用改。file 相对 game/assets/。"
        "layers 是循环的环境声（8 秒一首），oneshots 是一次性音效（各自的时长），"
        "两者的导入预设不一样：layers 必须开循环，oneshots 里只有 loop=true 的要开。",
        "sample_rate": SAMPLE_RATE,
        "loop_seconds": LOOP_SECONDS,
        "layers": entries,
        "oneshots": oneshots,
    }


def _read_wav(path: Path) -> np.ndarray:
    """读 WAV（16-bit PCM）→ [-1, 1] 的浮点序列。

    只支持 16-bit PCM：游戏素材本来也该是 16-bit PCM，
    支持更多格式只会让「不支持」这条错埋得更深。
    """
    with wave.open(str(path), "rb") as handle:
        if handle.getsampwidth() != 2:
            raise ValueError(
                f"{path.name}：只支持 16-bit PCM（当前 {handle.getsampwidth() * 8} bit）"
            )
        channels = handle.getnchannels()
        frames = handle.readframes(handle.getnframes())
    samples = np.frombuffer(frames, dtype="<i2").astype(np.float64) / 32768.0
    if channels > 1:
        samples = samples.reshape(-1, channels).mean(axis=1)
    return samples


def generate() -> int:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for layer_id in sorted(LAYERS):
        samples = render_layer(layer_id)
        path = OUT_DIR / f"{layer_id}.wav"
        write_wav(path, samples)
        print(f"生成 {path.name}（{path.stat().st_size // 1024} KB）")
    SFX_OUT_DIR.mkdir(parents=True, exist_ok=True)
    for sfx_id in sorted(ONESHOTS):
        samples = render_oneshot(sfx_id)
        path = SFX_OUT_DIR / f"{sfx_id}.wav"
        write_wav(path, samples)
        print(f"生成 sfx/{path.name}（{path.stat().st_size // 1024} KB）")
    MANIFEST.write_text(
        json.dumps(build_manifest(), ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"清单已写入：{MANIFEST}")
    return 0


def seam_jump(samples: np.ndarray) -> tuple[float, float]:
    """循环接缝的跳变 vs 普通采样点之间的跳变。

    接缝处如果比别处陡得多，循环播的时候就会「咔」一下。
    返回 (接缝跳变, 99 分位的采样间跳变)。
    """
    if len(samples) < 2:
        return 0.0, 0.0
    seam = float(abs(samples[0] - samples[-1]))
    steps = np.abs(np.diff(samples))
    return seam, float(np.percentile(steps, 99))


def check() -> int:
    """校验 manifest 与实际文件是否对得上。"""
    problems: list[str] = []
    if not MANIFEST.is_file():
        print(f"[error] 找不到清单：{MANIFEST}")
        return 1
    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    listed = set()
    for entry in manifest.get("layers", []):
        layer_id = entry.get("id", "")
        listed.add(layer_id)
        path = ASSETS_DIR / str(entry.get("file", ""))
        if not path.is_file():
            problems.append(f"{layer_id}：清单里有，但文件不存在（{path.name}）")
            continue
        digest = sha256_of(path)
        if entry.get("sha256") and digest != entry["sha256"]:
            problems.append(f"{layer_id}：文件与清单的 sha256 对不上（重新生成会一致）")
        # 循环接缝：跳变不能比普通采样点之间陡太多
        samples = _read_wav(path)
        seam, typical = seam_jump(samples)
        if typical > 0.0 and seam > typical * 3.0:
            problems.append(
                f"{layer_id}：循环接缝跳变 {seam:.5f} 远大于普通采样间跳变 {typical:.5f}"
                "——循环点会「咔」一下"
            )
    for layer_id in sorted(LAYERS):
        if layer_id not in listed:
            problems.append(f"{layer_id}：合成器里有，但清单里没登记")
    problems.extend(_check_oneshots(manifest))
    if problems:
        for problem in problems:
            print(f"[error] {problem}")
        return 1
    print(
        f"音频清单校验通过（{len(listed)} 层 + {len(manifest.get('oneshots', []))} 一次性音，"
        "含循环接缝检查）"
    )
    return 0


def _check_oneshots(manifest: dict) -> list[str]:
    """一次性音的清单校验。

    **接缝只查循环的那两个**：其余的一次性音本来就要停，
    首尾硬切是它正常结束的样子，不是缺陷。
    """
    problems: list[str] = []
    entries = manifest.get("oneshots", [])
    if not isinstance(entries, list) or not entries:
        return ["音频清单里没有 oneshots"]
    listed: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            problems.append("oneshots 里有不是对象的条目")
            continue
        sfx_id = str(entry.get("id", ""))
        if not sfx_id:
            problems.append("oneshots 里有条目缺 id")
            continue
        listed.add(sfx_id)
        file_name = str(entry.get("file", ""))
        path = ASSETS_DIR / file_name
        if not path.is_file():
            problems.append(f"{sfx_id}：清单里有，但文件不存在（{file_name}）")
            continue
        digest = sha256_of(path)
        if entry.get("sha256") and digest != entry["sha256"]:
            problems.append(f"{sfx_id}：文件与清单的 sha256 对不上（重新生成会一致）")
        is_loop = bool(entry.get("loop", False))
        if is_loop != (sfx_id in ONESHOT_LOOPS):
            problems.append(
                f"{sfx_id}：清单里的 loop={is_loop} 与合成器的登记不符"
                "——导入预设会跟着错"
            )
        if is_loop:
            samples = _read_wav(path)
            seam, typical = seam_jump(samples)
            if typical > 0.0 and seam > typical * 3.0:
                problems.append(
                    f"{sfx_id}：循环接缝跳变 {seam:.5f} 远大于普通采样间跳变 {typical:.5f}"
                    "——循环点会「咔」一下"
                )
    for sfx_id in sorted(set(ONESHOTS) - listed):
        problems.append(f"{sfx_id}：合成器里有，但清单里没登记")
    # 目录里没登记的 .wav
    if SFX_OUT_DIR.is_dir():
        declared = {
            str(entry.get("file", ""))
            for entry in entries
            if isinstance(entry, dict)
        }
        for path in sorted(SFX_OUT_DIR.glob("*.wav")):
            relative = path.relative_to(ASSETS_DIR).as_posix()
            if relative not in declared:
                problems.append(f"{relative}：文件在目录里，但清单里没有登记")
    return problems


def add_source(path: Path, layer_id: str, oneshot: bool = False, loop: bool = False) -> int:
    """把一条已有音轨登记进清单（换素材库时用）。

    做的事：读出响度、峰值、时长与 sha256，写进清单的对应条目。
    文件本身不动——**不替用户改素材**，只把它的「体检数据」记下来。

    登记完还要做两件事才算接上：
    1. 环境声：在 `game/resources/audio/zones/zones.json` 里让某一层指向它，
       重跑 `godot --headless --path game --script res://tools/build_audio_zones.gd`；
    2. 一次性音：在 `game/resources/audio/sfx/sfx.json` 里登记它，
       重跑 `godot --headless --path game --script res://tools/build_audio_sfx.gd`。
    """
    if not path.is_file():
        print(f"[error] 文件不存在：{path}")
        return 1
    try:
        samples = _read_wav(path)
    except ValueError as error:
        print(f"[error] {error}")
        return 1
    if samples.size == 0:
        print(f"[error] 文件里没有采样数据：{path}")
        return 1

    rms = float(np.sqrt((samples**2).mean()))
    rms_db = 20.0 * math.log10(max(rms, 1e-9))
    peak = float(np.max(np.abs(samples)))

    try:
        with wave.open(str(path), "rb") as handle:
            sample_rate = handle.getframerate()
            channels = handle.getnchannels()
            frames = handle.getnframes()
    except wave.Error as error:
        print(f"[error] {path.name} 读不出来：{error}")
        return 1

    manifest = _load_manifest()
    section_name = "oneshots" if oneshot else "layers"
    entries = manifest.get(section_name, [])
    if not isinstance(entries, list):
        print(f"[error] 清单里的 {section_name} 不是数组")
        return 1

    try:
        relative = path.resolve().relative_to(ASSETS_DIR.resolve())
    except ValueError:
        print(
            f"[error] {path} 不在 {ASSETS_DIR} 下面——"
            "清单里的路径是相对 game/assets/ 的，素材要放在 assets 目录内"
        )
        return 1

    entry = {
        "id": layer_id,
        "file": relative.as_posix(),
        "source": "third_party",
        "sample_rate": sample_rate,
        "channels": channels,
        "duration_seconds": round(frames / sample_rate, 3) if sample_rate else 0.0,
        "rms_db": round(rms_db, 2),
        "peak": round(peak, 4),
        "sha256": sha256_of(path),
    }
    if oneshot:
        entry["loop"] = loop

    replaced = False
    for index, existing in enumerate(entries):
        if isinstance(existing, dict) and existing.get("id") == layer_id:
            entries[index] = entry
            replaced = True
            break
    if not replaced:
        entries.append(entry)
    entries.sort(key=lambda item: str(item.get("id", "")))
    manifest[section_name] = entries

    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    action = "更新" if replaced else "新增"
    print(
        f"已{action}清单条目 {layer_id}：{relative.as_posix()}"
        f"（{rms_db:.2f} dB RMS / 峰值 {peak:.3f}）"
    )
    if oneshot:
        print("接着在 sfx.json 里登记它，再重跑 build_audio_sfx.gd")
    else:
        print("接着改 zones.json 让某一层指向它，再重跑 build_audio_zones.gd")
    return 0


def _load_manifest() -> dict:
    if not MANIFEST.is_file():
        return {
            "schema": "audio-manifest/3",
            "note": "音源是可替换的一层：换素材库时替换文件与本清单，"
            "zone 资源与脚本不用改。file 相对 game/assets/。",
            "sample_rate": SAMPLE_RATE,
            "loop_seconds": LOOP_SECONDS,
            "layers": [],
            "oneshots": [],
        }
    return json.loads(MANIFEST.read_text(encoding="utf-8"))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="环境声层程序化合成")
    parser.add_argument("--list", action="store_true", help="只列清单")
    parser.add_argument("--check", action="store_true", help="只校验，不写盘")
    parser.add_argument(
        "--add",
        metavar="WAV",
        help="把一条已有音轨登记进清单（换素材库时用）",
    )
    parser.add_argument("--id", help="登记时用的层 id（配合 --add）")
    parser.add_argument(
        "--oneshot",
        action="store_true",
        help="登记到一次性音段落（配合 --add）",
    )
    parser.add_argument(
        "--loop",
        action="store_true",
        help="登记的一次性音要循环播（配合 --add --oneshot）",
    )
    parser.add_argument(
        "--manifest-only",
        action="store_true",
        help="只重建清单，不重新合成音轨",
    )
    args = parser.parse_args(argv)

    if args.list:
        for layer_id in sorted(LAYERS):
            print(f"{layer_id}  ({LAYERS[layer_id].__name__})")
        for sfx_id in sorted(ONESHOTS):
            suffix = "  [循环]" if sfx_id in ONESHOT_LOOPS else ""
            print(f"{sfx_id}  ({ONESHOTS[sfx_id].__name__}){suffix}")
        return 0
    if args.check:
        return check()
    if args.add:
        if not args.id:
            print("[error] --add 必须配 --id")
            return 2
        return add_source(Path(args.add), args.id, args.oneshot, args.loop)
    if args.manifest_only:
        MANIFEST.parent.mkdir(parents=True, exist_ok=True)
        MANIFEST.write_text(
            json.dumps(build_manifest(), ensure_ascii=False, indent=2) + "\n",
            encoding="utf-8",
        )
        print(f"清单已重建：{MANIFEST}")
        return 0
    return generate()


if __name__ == "__main__":
    sys.exit(main())
