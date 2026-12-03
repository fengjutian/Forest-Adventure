"""音频资产一致性闸门（CI 用）。

**它抓的是什么**——都是「声明了但其实没生效」那一类静默失效：

1. **清单里的文件不在了 / 被换过**：sha256 对不上；
2. **清单登记了素材但文件不存在**：这一层永远没声音，冒烟测试却查不出来
   （它只查资源引用，查不到文件被删）；
3. **循环接缝会「咔」**：接缝处的跳变比普通采样点之间陡太多；
4. **素材没开循环**：环境声不循环的话每 8 秒硬切一次，玩家听得见；
5. **导入用了有损压缩**：接缝检查是量在 PCM 文件上的，
   压成 QOA 之后实际播出来的波形就不是被检查过的那条了；
6. **分区表引用了清单里没有的层**：那一层永远没声音；
7. **清单里的素材没有任何分区用它**：白做了一份功，或者忘了接线；
8. **同一个层 id 被两个分区声明**：运行时只会认第一个，另一个被静默忽略；
9. **目录里有没登记的 .wav**：改了文件却没更新清单，校验就成了摆设。

跑法::

    python tools/check_audio_assets.py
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

sys.path.insert(0, str(Path(__file__).resolve().parent))

from audio_synth import seam_jump  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
ASSETS_DIR = ROOT / "game" / "assets"
AUDIO_DIR = ASSETS_DIR / "generated" / "audio"
THIRD_PARTY_DIR = ASSETS_DIR / "third_party" / "audio"
MANIFEST_PATH = AUDIO_DIR / "manifest.json"
ZONE_DIR = ROOT / "game" / "resources" / "audio" / "zones"
ZONE_TABLE_PATH = ZONE_DIR / "zones.json"
#: 交互音效（一次性音）：另一份清单段、另一张混音表、另一套导入预设。
SFX_AUDIO_DIR = AUDIO_DIR / "sfx"
SFX_TABLE_PATH = ROOT / "game" / "resources" / "audio" / "sfx" / "sfx.json"
SFX_RESOURCE_DIR = ROOT / "game" / "resources" / "audio" / "sfx"

#: 接缝跳变不得超过普通采样点跳变的多少倍。
#: 合成出来的音轨在数学上就是周期的，这个比值应该接近 1。
SEAM_LIMIT_RATIO = 3.0

#: Godot 4 的 WAV 导入预设。
COMPRESS_PCM = 0
LOOP_DETECT = 0
LOOP_DISABLED = 1
LOOP_FORWARD = 2


# ---------------------------------------------------------------- 清单 ↔ 文件


def check_manifest(manifest: dict, assets_dir: Path) -> list[str]:
    """清单与实际文件是否对得上。"""
    problems: list[str] = []
    layers = manifest.get("layers", [])
    if not isinstance(layers, list) or not layers:
        return ["音频清单里没有 layers"]

    seen_ids: set[str] = set()
    declared_files: set[str] = set()
    for entry in layers:
        if not isinstance(entry, dict):
            problems.append("清单里有不是对象的条目")
            continue
        layer_id = str(entry.get("id", ""))
        if not layer_id:
            problems.append("清单里有条目缺 id")
            continue
        if layer_id in seen_ids:
            problems.append(f"清单里 {layer_id} 登记了两次")
        seen_ids.add(layer_id)

        file_name = str(entry.get("file", ""))
        if not file_name:
            problems.append(f"{layer_id}：清单里缺 file")
            continue
        declared_files.add(file_name)
        # file 相对 game/assets/：素材库音轨（third_party/）与生成资产
        # （generated/）用同一套字段指过去，换来源只改这一个字段。
        path = assets_dir / file_name
        if not path.is_file():
            problems.append(f"{layer_id}：清单里有，但文件不存在（{file_name}）")
            continue

        problems.extend(_check_wave(entry, layer_id, path))

    # 目录里没登记的 .wav：改了文件却没更新清单，校验就成了摆设。
    for directory in (assets_dir / "generated" / "audio", assets_dir / "third_party" / "audio"):
        if not directory.is_dir():
            continue
        for path in sorted(directory.glob("*.wav")):
            relative = path.relative_to(assets_dir).as_posix()
            if relative not in declared_files:
                problems.append(f"{relative}：文件在目录里，但清单里没有登记")
    return problems


def _check_wave(entry: dict, layer_id: str, path: Path, loop: bool = True) -> list[str]:
    """单个音轨文件：哈希、格式参数、循环接缝。

    ``loop=False`` 时**不查接缝**：一次性音本来就要停，
    首尾硬切是它正常结束的样子，不是缺陷。
    """
    problems: list[str] = []

    digest = _sha256(path)
    expected_digest = str(entry.get("sha256", ""))
    if expected_digest and digest != expected_digest:
        problems.append(f"{layer_id}：文件与清单的 sha256 对不上（重新生成会一致）")

    try:
        with wave.open(str(path), "rb") as handle:
            channels = handle.getnchannels()
            sample_rate = handle.getframerate()
            frames = handle.getnframes()
            raw = handle.readframes(frames)
    except wave.Error as error:
        return [f"{layer_id}：WAV 读不出来（{error}）"]

    expected_rate = int(entry.get("sample_rate", sample_rate))
    if sample_rate != expected_rate:
        problems.append(f"{layer_id}：采样率 {sample_rate}，清单里写的是 {expected_rate}")
    expected_channels = int(entry.get("channels", channels))
    if channels != expected_channels:
        problems.append(f"{layer_id}：声道数 {channels}，清单里写的是 {expected_channels}")

    expected_duration = float(entry.get("duration_seconds", 0.0))
    if expected_duration > 0.0:
        actual_duration = frames / sample_rate if sample_rate else 0.0
        if abs(actual_duration - expected_duration) > 0.01:
            problems.append(
                f"{layer_id}：时长 {actual_duration:.2f}s，清单里写的是 {expected_duration:.2f}s"
            )

    samples = _to_float_samples(raw)
    if loop:
        seam, typical = seam_jump(samples)
        if typical > 0.0 and seam > typical * SEAM_LIMIT_RATIO:
            problems.append(
                f"{layer_id}：循环接缝跳变 {seam:.5f} 远大于普通采样间跳变 {typical:.5f}"
                "——循环点会「咔」一下"
            )

    # 响度与峰值：清单里的数是生成 zone 资源时做补偿的依据。
    # 对不上 → 混音会跑偏（补偿按旧响度算的）。
    rms = float(np.sqrt((samples**2).mean())) if samples.size else 0.0
    rms_db = 20.0 * math.log10(max(rms, 1e-9))
    expected_rms_db = entry.get("rms_db")
    if isinstance(expected_rms_db, (int, float)) and abs(rms_db - float(expected_rms_db)) > 0.05:
        problems.append(
            f"{layer_id}：实际响度 {rms_db:.2f} dB，清单里写的是 {float(expected_rms_db):.2f} dB"
            "——响度补偿会算错"
        )
    peak = float(np.max(np.abs(samples))) if samples.size else 0.0
    expected_peak = entry.get("peak")
    if isinstance(expected_peak, (int, float)) and abs(peak - float(expected_peak)) > 0.005:
        problems.append(
            f"{layer_id}：实际峰值 {peak:.4f}，清单里写的是 {float(expected_peak):.4f}"
        )
    return problems


# ---------------------------------------------------------------- 分区表


def check_zone_table(table: dict, manifest: dict) -> list[str]:
    """分区表与素材清单是否对得上。"""
    problems: list[str] = []
    zones = table.get("zones")
    if not isinstance(zones, list) or not zones:
        return ["分区表里没有 zones 数组"]

    manifest_ids = {
        str(entry.get("id", ""))
        for entry in manifest.get("layers", [])
        if isinstance(entry, dict)
    }

    global_zone_id = str(table.get("global_zone_id", "global"))
    seen_zone_ids: set[str] = set()
    seen_layer_ids: set[str] = set()
    used_sources: set[str] = set()

    for zone in zones:
        if not isinstance(zone, dict):
            problems.append("分区表里有不是对象的分区")
            continue
        zone_id = str(zone.get("zone_id", ""))
        if not zone_id:
            problems.append("分区表里有分区缺 zone_id")
            continue
        if zone_id in seen_zone_ids:
            problems.append(f"分区 {zone_id} 声明了两次")
        seen_zone_ids.add(zone_id)

        gain = zone.get("global_gain_db", 0.0)
        if not isinstance(gain, (int, float)) or isinstance(gain, bool):
            problems.append(f"分区 {zone_id} 的 global_gain_db 不是数字")

        layers = zone.get("layers", [])
        if not isinstance(layers, list):
            problems.append(f"分区 {zone_id} 的 layers 不是数组")
            continue
        for layer in layers:
            if not isinstance(layer, dict):
                problems.append(f"分区 {zone_id} 里有不是对象的层")
                continue
            layer_id = str(layer.get("id", ""))
            if not layer_id:
                problems.append(f"分区 {zone_id} 里有层缺 id")
                continue
            if layer_id in seen_layer_ids:
                problems.append(
                    f"层 {layer_id} 被多个分区声明——运行时只认第一个，另一个会被静默忽略"
                )
            seen_layer_ids.add(layer_id)
            if layer_id not in manifest_ids:
                problems.append(
                    f"层 {layer_id}（分区 {zone_id}）在音频清单里没有对应素材"
                )
            used_sources.add(layer_id)

            artistic = layer.get("artistic_db")
            if not isinstance(artistic, (int, float)) or isinstance(artistic, bool):
                problems.append(f"层 {layer_id} 的 artistic_db 不是数字")

            spatial = bool(layer.get("spatial", False))
            group = str(layer.get("position_from_group", ""))
            if spatial and not group and zone_id == global_zone_id:
                problems.append(
                    f"层 {layer_id} 是空间音源，但既没有 position_from_group，"
                    "又不属于任何分区（无从定位）"
                )

    for layer_id in sorted(manifest_ids - used_sources):
        problems.append(f"素材 {layer_id} 在清单里，但没有任何分区用它")
    return problems


def check_zone_resources(table: dict, zone_dir: Path) -> list[str]:
    """每个分区都要有对应的 .tres，目录里也不该有多余的。"""
    problems: list[str] = []
    zones = table.get("zones", [])
    if not isinstance(zones, list):
        return problems
    expected: set[str] = set()
    for zone in zones:
        if not isinstance(zone, dict):
            continue
        zone_id = str(zone.get("zone_id", ""))
        if not zone_id:
            continue
        expected.add(zone_id)
        if not (zone_dir / f"{zone_id}.tres").is_file():
            problems.append(
                f"分区 {zone_id} 没有生成资源（{zone_id}.tres）——跑一次 "
                "godot --headless --path game --script res://tools/build_audio_zones.gd"
            )
    for path in sorted(zone_dir.glob("*.tres")):
        if path.stem not in expected:
            problems.append(f"分区目录里有多余的 {path.name}（分区表里没有它）")
    return problems


# ---------------------------------------------------------------- 导入预设


def check_import_presets(audio_dir: Path) -> list[str]:
    """导入预设必须开循环、且不能是有损压缩。

    **有损压缩为什么也要挡**：接缝检查是量在 PCM 文件上的。
    压成 QOA 之后实际播出来的波形已经不是被检查过的那条，
    「接缝不咔」这个结论就不成立了。
    """
    problems: list[str] = []
    for path in sorted(audio_dir.glob("*.wav")):
        import_path = path.with_suffix(".wav.import")
        if not import_path.is_file():
            problems.append(f"{path.name}：没有 .import 文件，游戏加载不了它")
            continue
        params = _read_import_params(import_path)

        loop_mode = _int_param(params, "edit/loop_mode", LOOP_DETECT)
        if loop_mode == LOOP_DISABLED:
            problems.append(f"{path.name}：导入预设把循环关了（edit/loop_mode=1）")
        elif loop_mode == LOOP_DETECT and not _has_smpl_chunk(path):
            problems.append(
                f"{path.name}：导入预设是「探测循环」，但 WAV 里没有 smpl 块"
                "——实际是不循环的"
            )

        compress = _int_param(params, "compress/mode", COMPRESS_PCM)
        if compress != COMPRESS_PCM:
            problems.append(
                f"{path.name}：导入用了有损压缩（compress/mode={compress}），"
                "接缝检查就不再等于实际播放的波形"
            )
    return problems


# ---------------------------------------------------------------- 一次性音


def check_oneshot_manifest(
    manifest: dict, assets_dir: Path, sfx_audio_dir: Path
) -> list[str]:
    """清单里的一次性音：文件、哈希、格式参数、循环接缝。

    **接缝只查循环的那几条**：其余的一次性音本来就要停，
    首尾硬切是它正常结束的样子，不是缺陷。
    """
    problems: list[str] = []
    entries = manifest.get("oneshots", [])
    if not isinstance(entries, list) or not entries:
        return ["音频清单里没有 oneshots"]

    seen_ids: set[str] = set()
    declared_files: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            problems.append("oneshots 里有不是对象的条目")
            continue
        sfx_id = str(entry.get("id", ""))
        if not sfx_id:
            problems.append("oneshots 里有条目缺 id")
            continue
        if sfx_id in seen_ids:
            problems.append(f"清单里 {sfx_id} 登记了两次")
        seen_ids.add(sfx_id)

        file_name = str(entry.get("file", ""))
        if not file_name:
            problems.append(f"{sfx_id}：清单里缺 file")
            continue
        declared_files.add(file_name)
        path = assets_dir / file_name
        if not path.is_file():
            problems.append(f"{sfx_id}：清单里有，但文件不存在（{file_name}）")
            continue

        problems.extend(
            _check_wave(entry, sfx_id, path, bool(entry.get("loop", False)))
        )

    # 目录里没登记的 .wav：改了文件却没更新清单，校验就成了摆设。
    if sfx_audio_dir.is_dir():
        for path in sorted(sfx_audio_dir.glob("*.wav")):
            relative = path.relative_to(assets_dir).as_posix()
            if relative not in declared_files:
                problems.append(f"{relative}：文件在目录里，但清单里没有登记")
    return problems


def check_sfx_table(table: dict, manifest: dict) -> list[str]:
    """音效表与清单是否对得上。

    **「清单里有但表里没有」也算问题**：那条音效白做了，
    或者忘了接线——运行时永远不会播它。
    """
    problems: list[str] = []
    entries = table.get("sfx", [])
    if not isinstance(entries, list) or not entries:
        return ["音效表里没有 sfx 数组"]

    manifest_ids = {
        str(entry.get("id", ""))
        for entry in manifest.get("oneshots", [])
        if isinstance(entry, dict)
    }
    seen: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            problems.append("音效表里有不是对象的条目")
            continue
        sfx_id = str(entry.get("id", ""))
        if not sfx_id:
            problems.append("音效表里有条目缺 id")
            continue
        if sfx_id in seen:
            problems.append(f"音效表里 {sfx_id} 登记了两次")
        seen.add(sfx_id)
        if sfx_id not in manifest_ids:
            problems.append(f"音效 {sfx_id} 在音频清单里没有对应素材")
        artistic = entry.get("artistic_db")
        if not isinstance(artistic, (int, float)) or isinstance(artistic, bool):
            problems.append(f"音效 {sfx_id} 的 artistic_db 不是数字")
        spatial = entry.get("spatial")
        if not isinstance(spatial, bool):
            problems.append(f"音效 {sfx_id} 的 spatial 不是布尔值")

    for sfx_id in sorted(manifest_ids - seen):
        problems.append(f"一次性音 {sfx_id} 在清单里，但音效表里没有它")
    return problems


def check_sfx_resources(table: dict, sfx_dir: Path) -> list[str]:
    """每条音效都要有生成的资源，目录里也不该有多余的。"""
    problems: list[str] = []
    entries = table.get("sfx", [])
    if not isinstance(entries, list):
        return problems
    expected: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        sfx_id = str(entry.get("id", ""))
        if not sfx_id:
            continue
        expected.add(sfx_id)
        if not (sfx_dir / f"{sfx_id}.tres").is_file():
            problems.append(
                f"音效 {sfx_id} 没有生成资源（{sfx_id}.tres）——跑一次 "
                "godot --headless --path game --script res://tools/build_audio_sfx.gd"
            )
    for path in sorted(sfx_dir.glob("*.tres")):
        if path.stem not in expected:
            problems.append(f"音效目录里有多余的 {path.name}（音效表里没有它）")
    return problems


def check_sfx_import_presets(sfx_dir: Path, manifest: dict) -> list[str]:
    """一次性音的导入预设：都必须是 PCM；循环的要循环，其余的**必须关掉**。

    **一次性音开着循环会一直重复**：弓松手的声音每 0.35 秒重播一次。
    """
    problems: list[str] = []
    loops = {
        str(entry.get("id", ""))
        for entry in manifest.get("oneshots", [])
        if isinstance(entry, dict) and entry.get("loop")
    }
    for path in sorted(sfx_dir.glob("*.wav")):
        import_path = path.with_suffix(".wav.import")
        if not import_path.is_file():
            problems.append(f"{path.name}：没有 .import 文件，游戏加载不了它")
            continue
        params = _read_import_params(import_path)
        compress = _int_param(params, "compress/mode", COMPRESS_PCM)
        if compress != COMPRESS_PCM:
            problems.append(
                f"{path.name}：导入用了有损压缩（compress/mode={compress}）"
                "——实际播出来的波形就不是被检查过的那条"
            )
        loop_mode = _int_param(params, "edit/loop_mode", LOOP_DETECT)
        sfx_id = path.stem
        if sfx_id in loops:
            if loop_mode != LOOP_FORWARD:
                problems.append(
                    f"{path.name}：它是要循环的一次性音，导入预设却没开循环"
                    f"（edit/loop_mode={loop_mode}）——循环点会「咔」一下"
                )
        elif loop_mode != LOOP_DISABLED:
            problems.append(
                f"{path.name}：一次性音的导入预设必须关掉循环"
                f"（edit/loop_mode={loop_mode}）——它会一直重复"
            )
    return problems


def _read_import_params(path: Path) -> dict[str, str]:
    params: dict[str, str] = {}
    in_params = False
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = line.strip()
        if stripped.startswith("["):
            in_params = stripped == "[params]"
            continue
        if not in_params or "=" not in stripped:
            continue
        key, _, value = stripped.partition("=")
        params[key.strip()] = value.strip()
    return params


def _int_param(params: dict[str, str], key: str, default: int) -> int:
    raw = params.get(key)
    if raw is None:
        return default
    try:
        return int(raw)
    except ValueError:
        return default


def _has_smpl_chunk(path: Path) -> bool:
    """WAV 里有没有 smpl 块（有的话 Godot 能从里面读出循环点）。"""
    data = path.read_bytes()
    if len(data) < 12 or data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        return False
    offset = 12
    while offset + 8 <= len(data):
        chunk_id = data[offset : offset + 4]
        (size,) = struct.unpack("<I", data[offset + 4 : offset + 8])
        if chunk_id == b"smpl":
            return True
        offset += 8 + size + (size & 1)
    return False


# ---------------------------------------------------------------- 工具


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _to_float_samples(raw: bytes) -> np.ndarray:
    """16-bit PCM 字节流 → [-1, 1] 的浮点序列（numpy 数组）。"""
    return np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768.0


def _load_json(path: Path) -> tuple[dict, list[str]]:
    if not path.is_file():
        return {}, [f"找不到文件：{path}"]
    try:
        parsed = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as error:
        return {}, [f"{path.name} 不是合法的 JSON：{error}"]
    if not isinstance(parsed, dict):
        return {}, [f"{path.name} 的顶层不是对象"]
    return parsed, []


def run(
    assets_dir: Path | None = None,
    manifest_path: Path | None = None,
    zone_table_path: Path | None = None,
    zone_dir: Path | None = None,
    sfx_table_path: Path | None = None,
    sfx_dir: Path | None = None,
    sfx_audio_dir: Path | None = None,
) -> list[str]:
    """跑一遍全部检查，返回问题列表（空列表 = 通过）。

    **默认值在调用时才解析**（而不是定义时）：这样测试可以把模块级常量
    换成临时目录，跑的是同一套代码路径。
    """
    assets_dir = ASSETS_DIR if assets_dir is None else assets_dir
    manifest_path = MANIFEST_PATH if manifest_path is None else manifest_path
    zone_table_path = ZONE_TABLE_PATH if zone_table_path is None else zone_table_path
    zone_dir = ZONE_DIR if zone_dir is None else zone_dir
    sfx_table_path = SFX_TABLE_PATH if sfx_table_path is None else sfx_table_path
    sfx_dir = SFX_RESOURCE_DIR if sfx_dir is None else sfx_dir
    sfx_audio_dir = SFX_AUDIO_DIR if sfx_audio_dir is None else sfx_audio_dir

    problems: list[str] = []

    manifest, manifest_problems = _load_json(manifest_path)
    problems.extend(manifest_problems)
    if manifest:
        problems.extend(check_manifest(manifest, assets_dir))
        problems.extend(check_oneshot_manifest(manifest, assets_dir, sfx_audio_dir))

    table, table_problems = _load_json(zone_table_path)
    problems.extend(table_problems)
    if table and manifest:
        problems.extend(check_zone_table(table, manifest))
    if table:
        problems.extend(check_zone_resources(table, zone_dir))

    sfx_table, sfx_table_problems = _load_json(sfx_table_path)
    problems.extend(sfx_table_problems)
    if sfx_table and manifest:
        problems.extend(check_sfx_table(sfx_table, manifest))
    if sfx_table:
        problems.extend(check_sfx_resources(sfx_table, sfx_dir))
    if manifest:
        problems.extend(check_sfx_import_presets(sfx_audio_dir, manifest))

    problems.extend(check_import_presets(assets_dir / "generated" / "audio"))
    problems.extend(check_import_presets(assets_dir / "third_party" / "audio"))
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="音频资产一致性校验")
    parser.add_argument(
        "--quiet", action="store_true", help="只在有问题时输出"
    )
    args = parser.parse_args(argv)

    problems = run()
    if problems:
        for problem in problems:
            print(f"[error] {problem}")
        print(f"音频资产校验失败：{len(problems)} 项问题")
        return 1
    if not args.quiet:
        print("音频资产校验通过（清单 / 文件 / 分区表 / 导入预设一致）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
