"""重新生成程序化角色 GLB（Blender 后台构建）。

用法：
    python tools/gen_character.py
    python tools/gen_character.py --out game/assets/generated/character/ranger.glb

角色是「盒体 + 18 骨骼 + 5 段动作」，由
``tools/forest_generator/blender/character.py`` 生成。同版本、同参数重跑，
输出应当逐字节一致——这是管线「可复现」的底线。
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools" / "forest_generator"))

from lib.build import BuildError, find_blender  # noqa: E402

DEFAULT_OUT = ROOT / "game" / "assets" / "generated" / "character" / "ranger.glb"
SCRIPT = ROOT / "tools" / "forest_generator" / "blender" / "character.py"


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="生成程序化角色 GLB")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args(argv)

    try:
        blender = find_blender()
    except BuildError as exc:
        print(f"[error] {exc}", file=sys.stderr)
        return 2

    if not SCRIPT.exists():
        print(f"[error] 缺少 Blender 脚本：{SCRIPT}", file=sys.stderr)
        return 2

    proc = subprocess.run(
        [
            str(blender),
            "--background",
            "--factory-startup",
            "--python",
            str(SCRIPT),
            "--",
            str(args.out),
        ],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )

    for line in (proc.stdout or "").splitlines():
        if line.startswith("BUILD_JSON:"):
            print(line)
            payload = json.loads(line[len("BUILD_JSON:") :])
            manifest_path = args.out.with_suffix(".manifest.json")
            manifest = {
                "source": "tools/forest_generator/blender/character.py",
                "bytes": payload.get("bytes"),
                "vertices": payload.get("vertices"),
                "tris": payload.get("tris"),
                "bones": payload.get("bones"),
                "blended_vertices": payload.get("blended_vertices"),
                # 材质槽顺序。运行时按**材质名**换材质，manifest 是它唯一的
                # 事实源——写死下标的话，Blender 里换一下部件顺序就会串材质。
                "materials": payload.get("materials"),
                "animations": payload.get("animations"),
                "animation_speeds": payload.get("animation_speeds"),
            }
            manifest_path.write_text(
                json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            print(f"manifest={manifest_path}")
            if args.out.exists():
                print(f"sha256={sha256(args.out)}")
            return 0

    tail = "\n".join(((proc.stdout or "") + (proc.stderr or "")).splitlines()[-20:])
    print(f"[error] Blender 没有输出 BUILD_JSON（退出码 {proc.returncode}）\n{tail}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
