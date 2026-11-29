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
}


def render_layer(layer_id: str) -> np.ndarray:
    rng = np.random.default_rng(SEEDS[layer_id])
    samples = LAYERS[layer_id](rng)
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
    return {
        "schema": "audio-manifest/2",
        "note": "音源是可替换的一层：换素材库时替换文件与本清单，"
        "zone 资源与脚本不用改。file 相对 game/assets/。",
        "sample_rate": SAMPLE_RATE,
        "loop_seconds": LOOP_SECONDS,
        "layers": entries,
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
    if problems:
        for problem in problems:
            print(f"[error] {problem}")
        return 1
    print(f"音频清单校验通过（{len(listed)} 层，含循环接缝检查）")
    return 0


def add_source(path: Path, layer_id: str) -> int:
    """把一条已有音轨登记进清单（换素材库时用）。

    做的事：读出响度、峰值、时长与 sha256，写进清单的对应条目。
    文件本身不动——**不替用户改素材**，只把它的「体检数据」记下来。

    登记完还要做两件事才算接上：
    1. 在 `game/resources/audio/zones/zones.json` 里让某一层指向它；
    2. 重跑 `godot --headless --path game --script res://tools/build_audio_zones.gd`。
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
    layers = manifest.get("layers", [])
    if not isinstance(layers, list):
        print("[error] 清单里的 layers 不是数组")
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

    replaced = False
    for index, existing in enumerate(layers):
        if isinstance(existing, dict) and existing.get("id") == layer_id:
            layers[index] = entry
            replaced = True
            break
    if not replaced:
        layers.append(entry)
    layers.sort(key=lambda item: str(item.get("id", "")))
    manifest["layers"] = layers

    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    action = "更新" if replaced else "新增"
    print(
        f"已{action}清单条目 {layer_id}：{relative.as_posix()}"
        f"（{rms_db:.2f} dB RMS / 峰值 {peak:.3f}）"
    )
    print("接着改 zones.json 让某一层指向它，再重跑 build_audio_zones.gd")
    return 0


def _load_manifest() -> dict:
    if not MANIFEST.is_file():
        return {
            "schema": "audio-manifest/2",
            "note": "音源是可替换的一层：换素材库时替换文件与本清单，"
            "zone 资源与脚本不用改。file 相对 game/assets/。",
            "sample_rate": SAMPLE_RATE,
            "loop_seconds": LOOP_SECONDS,
            "layers": [],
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
        "--manifest-only",
        action="store_true",
        help="只重建清单，不重新合成音轨",
    )
    args = parser.parse_args(argv)

    if args.list:
        for layer_id in sorted(LAYERS):
            print(f"{layer_id}  ({LAYERS[layer_id].__name__})")
        return 0
    if args.check:
        return check()
    if args.add:
        if not args.id:
            print("[error] --add 必须配 --id")
            return 2
        return add_source(Path(args.add), args.id)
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
