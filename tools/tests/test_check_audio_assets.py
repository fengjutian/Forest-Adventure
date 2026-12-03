"""``tools/check_audio_assets.py`` 的行为测试。

**这个闸门必须证明自己会失败**。
只断言「仓库里通过」是不够的——那样的话，一个因为笔误而静默失效的检查
和「检查器有效」看起来一模一样。所以每条检查都配一条负例：
把该坏的东西弄坏，断言它**确实**被报出来。

跑法：``python -m pytest tools/tests -q``
"""

from __future__ import annotations

import hashlib
import json
import math
import struct
import sys
import wave
from pathlib import Path

import numpy as np
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_audio_assets as checker  # noqa: E402

SAMPLE_RATE = 8000
DURATION_SECONDS = 0.1
FREQUENCY = 100.0  # 0.1 秒正好 10 个整周期 → 接缝处连续


def _make_wav(path: Path, amplitude: float = 0.5) -> np.ndarray:
    """写一段周期正弦（接缝连续，能通过接缝检查）。"""
    frames = int(SAMPLE_RATE * DURATION_SECONDS)
    t = np.arange(frames) / SAMPLE_RATE
    samples = np.sin(2.0 * math.pi * FREQUENCY * t) * amplitude
    pcm = (samples * 32767.0).astype("<i2")
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(SAMPLE_RATE)
        handle.writeframes(pcm.tobytes())
    return samples


def _import_file(
    path: Path,
    loop_mode: int = 2,
    compress: int = 0,
    res_path: str | None = None,
) -> Path:
    import_path = path.with_suffix(".wav.import")
    source = res_path or f"res://assets/generated/audio/{path.name}"
    import_path.write_text(
        "[remap]\n\n"
        'importer="wav"\n'
        'type="AudioStreamWAV"\n\n'
        "[deps]\n\n"
        f'source_file="{source}"\n\n'
        "[params]\n\n"
        "force/8_bit=false\n"
        "force/mono=false\n"
        "force/max_rate=false\n"
        "force/max_rate_hz=44100\n"
        "edit/trim=false\n"
        "edit/normalize=false\n"
        f"edit/loop_mode={loop_mode}\n"
        "edit/loop_begin=0\n"
        "edit/loop_end=-1\n"
        f"compress/mode={compress}\n",
        encoding="utf-8",
    )
    return import_path


def _rms_db(samples: np.ndarray) -> float:
    """一段采样的 RMS 响度（dB）。"""
    return 20.0 * math.log10(max(float(np.sqrt((samples**2).mean())), 1e-9))


@pytest.fixture()
def fixture(tmp_path: Path) -> dict:
    """一套完整且自洽的音频资产夹具。"""
    assets_dir = tmp_path
    audio_dir = assets_dir / "generated" / "audio"
    zone_dir = tmp_path / "zones"
    audio_dir.mkdir(parents=True)
    zone_dir.mkdir()

    wav_path = audio_dir / "creek.wav"
    samples = _make_wav(wav_path)
    _import_file(wav_path)

    rms_db = 20.0 * math.log10(float(np.sqrt((samples**2).mean())))
    peak = float(np.max(np.abs(samples)))
    manifest = {
        "schema": "audio-manifest/3",
        "sample_rate": SAMPLE_RATE,
        "loop_seconds": DURATION_SECONDS,
        "layers": [
            {
                "id": "creek",
                "file": "generated/audio/creek.wav",
                "source": "procedural",
                "sample_rate": SAMPLE_RATE,
                "channels": 1,
                "duration_seconds": DURATION_SECONDS,
                "rms_db": round(rms_db, 2),
                "peak": round(peak, 4),
                "sha256": hashlib.sha256(wav_path.read_bytes()).hexdigest(),
            }
        ],
        "oneshots": [],
    }

    # --- 交互音效（一次性音）：另一个目录、另一套导入预设 --------------------
    sfx_audio_dir = audio_dir / "sfx"
    sfx_audio_dir.mkdir()
    sfx_resource_dir = tmp_path / "resources" / "audio" / "sfx"
    sfx_resource_dir.mkdir(parents=True)

    oneshots: list[dict] = []
    for sfx_id, looping in (("hit_wood", False), ("bow_draw", True)):
        wav = sfx_audio_dir / f"{sfx_id}.wav"
        sfx_samples = _make_wav(wav)
        _import_file(
            wav,
            loop_mode=2 if looping else 1,
            res_path=f"res://assets/generated/audio/sfx/{wav.name}",
        )
        oneshots.append(
            {
                "id": sfx_id,
                "file": f"generated/audio/sfx/{wav.name}",
                "source": "procedural",
                "sample_rate": SAMPLE_RATE,
                "channels": 1,
                "duration_seconds": DURATION_SECONDS,
                "loop": looping,
                "rms_db": round(_rms_db(sfx_samples), 2),
                "peak": round(float(np.max(np.abs(sfx_samples))), 4),
                "sha256": hashlib.sha256(wav.read_bytes()).hexdigest(),
            }
        )
    manifest["oneshots"] = oneshots

    manifest_path = audio_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

    zone_table = {
        "schema": "audio-zones/1",
        "global_zone_id": "global",
        "zones": [
            {
                "zone_id": "global",
                "global_gain_db": 0.0,
                "layers": [{"id": "creek", "artistic_db": -15.0}],
            }
        ],
    }
    zone_table_path = zone_dir / "zones.json"
    zone_table_path.write_text(json.dumps(zone_table, indent=2), encoding="utf-8")
    (zone_dir / "global.tres").write_text("[gd_resource type=\"Resource\"]\n", encoding="utf-8")

    # --- 音效混音表与生成的资源 --------------------------------------------
    sfx_table = {
        "schema": "audio-sfx/1",
        "sfx": [
            {"id": "hit_wood", "artistic_db": -12.0, "spatial": True},
            {"id": "bow_draw", "artistic_db": -24.0, "spatial": False},
        ],
    }
    sfx_table_path = sfx_resource_dir / "sfx.json"
    sfx_table_path.write_text(json.dumps(sfx_table, indent=2), encoding="utf-8")
    for sfx_id in ("hit_wood", "bow_draw"):
        (sfx_resource_dir / f"{sfx_id}.tres").write_text(
            "[gd_resource]\n", encoding="utf-8"
        )

    return {
        "assets_dir": tmp_path,
        "audio_dir": audio_dir,
        "manifest_path": manifest_path,
        "zone_table_path": zone_table_path,
        "zone_dir": zone_dir,
        "wav_path": wav_path,
        "sfx_audio_dir": sfx_audio_dir,
        "sfx_table_path": sfx_table_path,
        "sfx_resource_dir": sfx_resource_dir,
        "hit_wav_path": sfx_audio_dir / "hit_wood.wav",
        "draw_wav_path": sfx_audio_dir / "bow_draw.wav",
    }


def _run(fixture: dict) -> list[str]:
    return checker.run(
        assets_dir=fixture["assets_dir"],
        manifest_path=fixture["manifest_path"],
        zone_table_path=fixture["zone_table_path"],
        zone_dir=fixture["zone_dir"],
        sfx_table_path=fixture["sfx_table_path"],
        sfx_dir=fixture["sfx_resource_dir"],
        sfx_audio_dir=fixture["sfx_audio_dir"],
    )


def _rewrite_manifest(fixture: dict, manifest: dict) -> None:
    fixture["manifest_path"].write_text(json.dumps(manifest, indent=2), encoding="utf-8")


def _load_manifest(fixture: dict) -> dict:
    return json.loads(fixture["manifest_path"].read_text(encoding="utf-8"))


def _load_sfx_table(fixture: dict) -> dict:
    return json.loads(fixture["sfx_table_path"].read_text(encoding="utf-8"))


def _rewrite_sfx_table(fixture: dict, table: dict) -> None:
    fixture["sfx_table_path"].write_text(json.dumps(table, indent=2), encoding="utf-8")


def _oneshot_entry(fixture: dict, sfx_id: str) -> dict:
    """从清单里取出某条一次性音的条目。"""
    manifest = _load_manifest(fixture)
    for entry in manifest["oneshots"]:
        if entry["id"] == sfx_id:
            return entry
    raise KeyError(sfx_id)


def _refresh_oneshot(fixture: dict, sfx_id: str) -> None:
    """文件被改过之后，把清单里的哈希/响度/峰值重算成当前值。

    不这么做的话，测「接缝」的时候会把「哈希对不上」一起报出来，
    断言就变成在测别的东西了。
    """
    manifest = _load_manifest(fixture)
    for entry in manifest["oneshots"]:
        if entry["id"] != sfx_id:
            continue
        path = fixture["assets_dir"] / entry["file"]
        with wave.open(str(path), "rb") as handle:
            raw = handle.readframes(handle.getnframes())
        samples = checker._to_float_samples(raw)
        entry["sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
        entry["rms_db"] = round(_rms_db(samples), 2)
        entry["peak"] = round(float(np.max(np.abs(samples))), 4)
    _rewrite_manifest(fixture, manifest)


def _break_seam(path: Path) -> None:
    """把最后一个采样点拉满，制造一个首尾不连续的接缝。"""
    with wave.open(str(path), "rb") as handle:
        raw = bytearray(handle.readframes(handle.getnframes()))
        params = handle.getparams()
    raw[-2:] = struct.pack("<h", 32767)
    with wave.open(str(path), "wb") as handle:
        handle.setparams(params)
        handle.writeframes(raw)


# ---------------------------------------------------------------- 正例


def test_repository_audio_assets_pass() -> None:
    """仓库里的音频资产必须全部通过。"""
    problems = checker.run()
    assert problems == [], problems


def test_valid_fixture_passes(fixture: dict) -> None:
    """自洽的夹具不该被报出问题（否则负例说明不了任何事）。"""
    assert _run(fixture) == []


# ---------------------------------------------------------------- 负例


def test_missing_file_is_reported(fixture: dict) -> None:
    """清单里有、文件没了 → 必须报出来。"""
    fixture["wav_path"].unlink()
    problems = _run(fixture)
    assert any("文件不存在" in problem for problem in problems), problems


def test_sha256_mismatch_is_reported(fixture: dict) -> None:
    """文件被换过 → 必须报出来。"""
    manifest = _load_manifest(fixture)
    manifest["layers"][0]["sha256"] = "0" * 64
    _rewrite_manifest(fixture, manifest)
    problems = _run(fixture)
    assert any("sha256" in problem for problem in problems), problems


def test_seam_discontinuity_is_reported(fixture: dict) -> None:
    """接缝处有台阶 → 必须报出来（循环点会「咔」）。"""
    wav_path = fixture["wav_path"]
    with wave.open(str(wav_path), "rb") as handle:
        raw = bytearray(handle.readframes(handle.getnframes()))
    # 把最后一个采样点拉满：首尾差一大截
    raw[-2:] = struct.pack("<h", 32767)
    wav_path.write_bytes(_rewrite_wav_header(wav_path, raw))
    _refresh_manifest_digest(fixture)
    problems = _run(fixture)
    assert any("接缝" in problem for problem in problems), problems


def _rewrite_wav_header(path: Path, raw: bytes) -> bytes:
    """把改过的采样数据写回 WAV（保留头）。"""
    with wave.open(str(path), "rb") as handle:
        params = handle.getparams()
    with wave.open(str(path), "wb") as handle:
        handle.setparams(params)
        handle.writeframes(raw)
    return path.read_bytes()


def _refresh_manifest_digest(fixture: dict) -> None:
    manifest = _load_manifest(fixture)
    manifest["layers"][0]["sha256"] = hashlib.sha256(
        fixture["wav_path"].read_bytes()
    ).hexdigest()
    _rewrite_manifest(fixture, manifest)


def test_loudness_mismatch_is_reported(fixture: dict) -> None:
    """清单里的响度与文件对不上 → 必须报出来（响度补偿会算错）。"""
    manifest = _load_manifest(fixture)
    manifest["layers"][0]["rms_db"] = -30.0
    _rewrite_manifest(fixture, manifest)
    problems = _run(fixture)
    assert any("响度" in problem for problem in problems), problems


def test_disabled_loop_is_reported(fixture: dict) -> None:
    """导入预设把循环关了 → 必须报出来。"""
    _import_file(fixture["wav_path"], loop_mode=1)
    problems = _run(fixture)
    assert any("循环" in problem for problem in problems), problems


def test_detect_loop_without_smpl_is_reported(fixture: dict) -> None:
    """「探测循环」但 WAV 没有 smpl 块 → 实际不循环，必须报出来。"""
    _import_file(fixture["wav_path"], loop_mode=0)
    problems = _run(fixture)
    assert any("smpl" in problem for problem in problems), problems


def test_lossy_compression_is_reported(fixture: dict) -> None:
    """有损压缩 → 接缝检查不再等于实际播放的波形，必须报出来。"""
    _import_file(fixture["wav_path"], compress=2)
    problems = _run(fixture)
    assert any("压缩" in problem for problem in problems), problems


def test_missing_import_file_is_reported(fixture: dict) -> None:
    """没有 .import 文件 → 游戏加载不了它，必须报出来。"""
    fixture["wav_path"].with_suffix(".wav.import").unlink()
    problems = _run(fixture)
    assert any(".import" in problem for problem in problems), problems


def test_undeclared_wav_is_reported(fixture: dict) -> None:
    """目录里多了一个没登记的 .wav → 必须报出来。"""
    extra = fixture["audio_dir"] / "campfire.wav"
    _make_wav(extra)
    _import_file(extra)
    problems = _run(fixture)
    assert any("campfire.wav" in problem for problem in problems), problems


def test_zone_referencing_unknown_source_is_reported(fixture: dict) -> None:
    """分区引用了清单里没有的层 → 那一层永远没声音，必须报出来。"""
    table = json.loads(fixture["zone_table_path"].read_text(encoding="utf-8"))
    table["zones"][0]["layers"].append({"id": "ghost", "artistic_db": -20.0})
    fixture["zone_table_path"].write_text(json.dumps(table, indent=2), encoding="utf-8")
    problems = _run(fixture)
    assert any("ghost" in problem for problem in problems), problems


def test_orphan_source_is_reported(fixture: dict) -> None:
    """清单里的素材没有任何分区用它 → 必须报出来。"""
    table = json.loads(fixture["zone_table_path"].read_text(encoding="utf-8"))
    table["zones"][0]["layers"] = []
    fixture["zone_table_path"].write_text(json.dumps(table, indent=2), encoding="utf-8")
    problems = _run(fixture)
    assert any("没有任何分区用它" in problem for problem in problems), problems


def test_duplicate_layer_id_is_reported(fixture: dict) -> None:
    """同一个层 id 被两个分区声明 → 运行时只认第一个，必须报出来。"""
    table = json.loads(fixture["zone_table_path"].read_text(encoding="utf-8"))
    table["zones"].append(
        {
            "zone_id": "camp",
            "global_gain_db": -4.0,
            "layers": [{"id": "creek", "artistic_db": -20.0}],
        }
    )
    fixture["zone_table_path"].write_text(json.dumps(table, indent=2), encoding="utf-8")
    problems = _run(fixture)
    assert any("多个分区声明" in problem for problem in problems), problems


def test_missing_zone_resource_is_reported(fixture: dict) -> None:
    """分区没有生成 .tres → 必须报出来。"""
    (fixture["zone_dir"] / "global.tres").unlink()
    problems = _run(fixture)
    assert any("global.tres" in problem for problem in problems), problems


def test_extra_zone_resource_is_reported(fixture: dict) -> None:
    """分区目录里有多余的 .tres → 必须报出来。"""
    (fixture["zone_dir"] / "ghost.tres").write_text("[gd_resource]\n", encoding="utf-8")
    problems = _run(fixture)
    assert any("ghost.tres" in problem for problem in problems), problems


def test_malformed_manifest_is_reported(fixture: dict) -> None:
    """清单不是合法 JSON → 必须报出来（而不是抛异常）。"""
    fixture["manifest_path"].write_text("{ 不是 JSON", encoding="utf-8")
    problems = _run(fixture)
    assert any("JSON" in problem for problem in problems), problems


# ---------------------------------------------------------------- 一次性音


def test_oneshot_file_missing_is_reported(fixture: dict) -> None:
    """清单里有这条音效、文件没了 → 运行时播的是空气，必须报出来。"""
    fixture["hit_wav_path"].unlink()
    problems = _run(fixture)
    assert any("hit_wood" in problem and "文件不存在" in problem for problem in problems), problems


def test_oneshot_sha256_mismatch_is_reported(fixture: dict) -> None:
    """一次性音的文件被换过 → 必须报出来。"""
    manifest = _load_manifest(fixture)
    for entry in manifest["oneshots"]:
        if entry["id"] == "hit_wood":
            entry["sha256"] = "0" * 64
    _rewrite_manifest(fixture, manifest)
    problems = _run(fixture)
    assert any("hit_wood" in problem and "sha256" in problem for problem in problems), problems


def test_oneshot_undeclared_wav_is_reported(fixture: dict) -> None:
    """音效目录里多了一个没登记的 .wav → 必须报出来。"""
    extra = fixture["sfx_audio_dir"] / "wolf_howl.wav"
    _make_wav(extra)
    _import_file(extra, loop_mode=1, res_path="res://assets/generated/audio/sfx/wolf_howl.wav")
    problems = _run(fixture)
    assert any("wolf_howl.wav" in problem for problem in problems), problems


def test_oneshot_loudness_mismatch_is_reported(fixture: dict) -> None:
    """一次性音的响度对不上 → 峰值补偿会算错，必须报出来。"""
    manifest = _load_manifest(fixture)
    for entry in manifest["oneshots"]:
        if entry["id"] == "hit_wood":
            entry["rms_db"] = -30.0
    _rewrite_manifest(fixture, manifest)
    problems = _run(fixture)
    assert any("hit_wood" in problem and "响度" in problem for problem in problems), problems


def test_oneshot_peak_mismatch_is_reported(fixture: dict) -> None:
    """一次性音的峰值对不上 → 峰值补偿会算错，必须报出来。"""
    manifest = _load_manifest(fixture)
    for entry in manifest["oneshots"]:
        if entry["id"] == "hit_wood":
            entry["peak"] = 0.25
    _rewrite_manifest(fixture, manifest)
    problems = _run(fixture)
    assert any("hit_wood" in problem and "峰值" in problem for problem in problems), problems


def test_loop_oneshot_seam_discontinuity_is_reported(fixture: dict) -> None:
    """要循环的一次性音（拉弓声）接缝有台阶 → 循环点会「咔」，必须报出来。"""
    _break_seam(fixture["draw_wav_path"])
    _refresh_oneshot(fixture, "bow_draw")
    problems = _run(fixture)
    assert any("bow_draw" in problem and "接缝" in problem for problem in problems), problems


def test_non_loop_oneshot_seam_is_not_checked(fixture: dict) -> None:
    """不循环的一次性音**不查接缝**：它本来就要停，首尾硬切是正常结束。

    这一条是防误报：接缝检查对一次性音没有意义，
    真去查的话，每次命中音都会因为「首尾不连续」被判成缺陷。
    """
    _break_seam(fixture["hit_wav_path"])
    _refresh_oneshot(fixture, "hit_wood")
    assert _run(fixture) == []


def test_sfx_table_referencing_unknown_sound_is_reported(fixture: dict) -> None:
    """音效表引用了清单里没有的音效 → 它永远没有素材，必须报出来。"""
    table = _load_sfx_table(fixture)
    table["sfx"].append({"id": "ghost", "artistic_db": -20.0, "spatial": False})
    _rewrite_sfx_table(fixture, table)
    problems = _run(fixture)
    assert any("ghost" in problem and "没有对应素材" in problem for problem in problems), problems


def test_oneshot_missing_from_sfx_table_is_reported(fixture: dict) -> None:
    """清单里有、混音表里没有 → 这条音效白做了，必须报出来。"""
    table = _load_sfx_table(fixture)
    table["sfx"] = [entry for entry in table["sfx"] if entry["id"] != "hit_wood"]
    _rewrite_sfx_table(fixture, table)
    problems = _run(fixture)
    assert any("hit_wood" in problem and "音效表里没有它" in problem for problem in problems), problems


def test_missing_sfx_resource_is_reported(fixture: dict) -> None:
    """音效没有生成 .tres → 运行时加载不到，必须报出来。"""
    (fixture["sfx_resource_dir"] / "hit_wood.tres").unlink()
    problems = _run(fixture)
    assert any("hit_wood.tres" in problem for problem in problems), problems


def test_extra_sfx_resource_is_reported(fixture: dict) -> None:
    """音效目录里有多余的 .tres → 必须报出来。"""
    (fixture["sfx_resource_dir"] / "ghost.tres").write_text("[gd_resource]\n", encoding="utf-8")
    problems = _run(fixture)
    assert any("ghost.tres" in problem for problem in problems), problems


def test_oneshot_with_loop_enabled_is_reported(fixture: dict) -> None:
    """一次性音的导入预设开着循环 → 它会一直重复，必须报出来。"""
    _import_file(fixture["hit_wav_path"], loop_mode=2, res_path="res://assets/generated/audio/sfx/hit_wood.wav")
    problems = _run(fixture)
    assert any("hit_wood.wav" in problem and "关掉循环" in problem for problem in problems), problems


def test_loop_oneshot_without_loop_enabled_is_reported(fixture: dict) -> None:
    """要循环的一次性音没开循环 → 循环点会「咔」，必须报出来。"""
    _import_file(fixture["draw_wav_path"], loop_mode=1, res_path="res://assets/generated/audio/sfx/bow_draw.wav")
    problems = _run(fixture)
    assert any("bow_draw.wav" in problem and "没开循环" in problem for problem in problems), problems


def test_oneshot_lossy_compression_is_reported(fixture: dict) -> None:
    """一次性音用了有损压缩 → 实际播出来的波形不是被检查过的那条，必须报出来。"""
    _import_file(
        fixture["hit_wav_path"],
        loop_mode=1,
        compress=2,
        res_path="res://assets/generated/audio/sfx/hit_wood.wav",
    )
    problems = _run(fixture)
    assert any("hit_wood.wav" in problem and "压缩" in problem for problem in problems), problems


def test_oneshot_missing_import_file_is_reported(fixture: dict) -> None:
    """一次性音没有 .import 文件 → 游戏加载不了它，必须报出来。"""
    fixture["hit_wav_path"].with_suffix(".wav.import").unlink()
    problems = _run(fixture)
    assert any("hit_wood.wav" in problem and ".import" in problem for problem in problems), problems


def test_sfx_table_artistic_db_must_be_a_number(fixture: dict) -> None:
    """artistic_db 不是数字 → 音量补偿算不出来，必须报出来。"""
    table = _load_sfx_table(fixture)
    table["sfx"][0]["artistic_db"] = "响一点"
    _rewrite_sfx_table(fixture, table)
    problems = _run(fixture)
    assert any("artistic_db" in problem for problem in problems), problems


def test_sfx_table_spatial_must_be_a_bool(fixture: dict) -> None:
    """spatial 不是布尔值 → 空间/非空间播放器分不出来，必须报出来。"""
    table = _load_sfx_table(fixture)
    table["sfx"][0]["spatial"] = "是"
    _rewrite_sfx_table(fixture, table)
    problems = _run(fixture)
    assert any("spatial" in problem for problem in problems), problems


# ---------------------------------------------------------------- 退出码


def test_main_exit_code_is_one_when_oneshot_problems_found(fixture: dict, monkeypatch) -> None:
    """一次性音出问题 → 闸门退出码必须是 1（CI 靠它拦下提交）。"""
    monkeypatch.setattr(checker, "ASSETS_DIR", fixture["assets_dir"])
    monkeypatch.setattr(checker, "MANIFEST_PATH", fixture["manifest_path"])
    monkeypatch.setattr(checker, "ZONE_TABLE_PATH", fixture["zone_table_path"])
    monkeypatch.setattr(checker, "ZONE_DIR", fixture["zone_dir"])
    monkeypatch.setattr(checker, "SFX_TABLE_PATH", fixture["sfx_table_path"])
    monkeypatch.setattr(checker, "SFX_RESOURCE_DIR", fixture["sfx_resource_dir"])
    monkeypatch.setattr(checker, "SFX_AUDIO_DIR", fixture["sfx_audio_dir"])
    assert checker.main([]) == 0

    fixture["hit_wav_path"].unlink()
    assert checker.main([]) == 1
