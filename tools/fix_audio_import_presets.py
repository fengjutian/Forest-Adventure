"""把音频的导入预设改成该有的样子。

**为什么需要它**：Godot 4.6 导入 WAV 的默认预设是
``compress/mode=2``（QOA，**有损**）与 ``edit/loop_mode=0``（探测循环）。
两个默认值对这套音频都不对：

- **有损压缩**：接缝检查与响度检查都是量在 PCM 文件上的，
  压成 QOA 之后实际播出来的波形已经不是被检查过的那条。
- **探测循环**：没有 smpl 块时等于不循环，环境声每 8 秒硬切一次；
  一次性音更糟——开着循环的话，弓松手的声音会每 0.35 秒重播一次。

所以这里按「谁是一次性」把预设改对：

- 环境声层（清单 ``layers``）：开循环（Forward）、PCM 无损；
- 一次性音（清单 ``oneshots``）：``loop=true`` 的开循环，其余**关掉**，都 PCM 无损。

**改完必须重新导入一次**，``.sample`` 才会按新预设生成：

    godot --headless --path game --import

跑法：python tools/fix_audio_import_presets.py
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = ROOT / "game" / "assets" / "generated" / "audio" / "manifest.json"
ASSETS_DIR = ROOT / "game" / "assets"

#: Godot 4 的 WAV 导入预设取值。
LOOP_DISABLED = 1
LOOP_FORWARD = 2
COMPRESS_PCM = 0


def _loop_ids(manifest: dict) -> tuple[set[str], set[str]]:
    """返回 (要开循环的文件, 要关循环的文件)。按文件路径判断，不按 id。"""
    looping: set[str] = set()
    not_looping: set[str] = set()
    for entry in manifest.get("layers", []):
        if isinstance(entry, dict) and entry.get("file"):
            looping.add(str(entry["file"]))
    for entry in manifest.get("oneshots", []):
        if not isinstance(entry, dict) or not entry.get("file"):
            continue
        if entry.get("loop"):
            looping.add(str(entry["file"]))
        else:
            not_looping.add(str(entry["file"]))
    return looping, not_looping


def _patch(import_path: Path, loop_mode: int) -> bool:
    """改一个 .import 文件的 [params] 段。返回是否真的改了。"""
    text = import_path.read_text(encoding="utf-8")
    lines = text.splitlines()
    changed = False
    in_params = False
    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith("["):
            in_params = stripped == "[params]"
            continue
        if not in_params:
            continue
        if stripped.startswith("edit/loop_mode="):
            wanted = f"edit/loop_mode={loop_mode}"
            if stripped != wanted:
                lines[index] = wanted
                changed = True
        elif stripped.startswith("compress/mode="):
            wanted = f"compress/mode={COMPRESS_PCM}"
            if stripped != wanted:
                lines[index] = wanted
                changed = True
    if changed:
        import_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return changed


def main() -> int:
    if not MANIFEST_PATH.is_file():
        print(f"[error] 找不到清单：{MANIFEST_PATH}")
        return 1
    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    looping, not_looping = _loop_ids(manifest)

    touched = 0
    problems: list[str] = []
    for relative, want_loop in (
        *((path, LOOP_FORWARD) for path in sorted(looping)),
        *((path, LOOP_DISABLED) for path in sorted(not_looping)),
    ):
        import_path = ASSETS_DIR / Path(relative).with_suffix(".wav.import").as_posix()
        if not import_path.is_file():
            problems.append(f"{relative}：没有 .import 文件（先跑一次 godot --import）")
            continue
        if _patch(import_path, want_loop):
            touched += 1
            print(f"已修正 {import_path.name}（循环={'开' if want_loop == LOOP_FORWARD else '关'}）")

    if problems:
        for problem in problems:
            print(f"[error] {problem}")
        return 1
    print(f"导入预设已对齐（改了 {touched} 个文件）")
    print("接着重跑一次导入让 .sample 按新预设生成：")
    print("    godot --headless --path game --import")
    return 0


if __name__ == "__main__":
    sys.exit(main())
