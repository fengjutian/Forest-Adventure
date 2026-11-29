"""扫描 .tscn 里的 parent 路径写法，找出「指向非根子节点」的短路径。

Godot 的 .tscn 里，``[node ... parent="X"]`` 的 X 是**从场景根出发的完整路径**。
所以 ``parent="CreekUpperRegion"`` 指的是「根的子节点 CreekUpperRegion」——
如果它其实是根的孙节点（``ChunkedWorld/CreekUpperRegion``），Godot 就找不到父节点，
碰撞体之类的子节点会变成孤儿，触发器从此静默失效。

这个脚本把这类写法全找出来。它只读场景文件，不改任何东西。

跑法：python tools/scan_scene_parents.py [场景目录...]
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SCAN_DIR = ROOT / "game" / "scenes"

NODE_RE = re.compile(r'^\[node\s')
NAME_RE = re.compile(r'name="([^"]+)"')
PARENT_RE = re.compile(r'parent="([^"]*)"')


def _parse_header(line: str) -> tuple[str, str | None] | None:
    """解析一行 ``[node ...]`` 头，返回 (节点名, 父路径)。

    属性顺序不固定（``parent=`` 可能排在 ``type=`` 后面，也可能排在最前面），
    所以两个属性要**分别搜**，不能靠一个整体正则——
    否则用可选组匹配的话，正则会优先走「不匹配可选组」的分支，
    把后面真正存在的 parent 漏掉（这个坑踩过一次）。
    """
    stripped = line.strip()
    if not NODE_RE.match(stripped):
        return None
    name_match = NAME_RE.search(stripped)
    if not name_match:
        return None
    parent_match = PARENT_RE.search(stripped)
    return name_match.group(1), parent_match.group(1) if parent_match else None


def scan(path: Path) -> list[dict]:
    """返回该场景里所有「短路径指向非根子节点」的节点。"""
    problems: list[dict] = []
    # 记录每个完整路径对应的节点名，用来判断短路径能不能解析。
    direct_children: set[str] = set()
    full_paths: set[str] = set()

    lines = path.read_text(encoding="utf-8").splitlines()
    headers = []
    for line in lines:
        parsed = _parse_header(line)
        if parsed is None:
            continue
        headers.append((parsed, line.strip()))
        name, parent = parsed
        if parent is None or parent == ".":
            # 没有 parent，或 parent="."：都是场景根的直接子节点。
            direct_children.add(name)
            full_paths.add(name)
        else:
            full_paths.add(f"{parent}/{name}")

    for (name, parent), line in headers:
        if parent is None:
            continue
        if parent == ".":
            continue  # 场景根，正确写法
        if "/" in parent:
            continue  # 完整路径，不会歧义
        if parent in direct_children:
            continue  # 确实是根的子节点，没问题
        problems.append(
            {
                "scene": path.name,
                "line": line,
                "node": name,
                "parent": parent,
                "reason": f"父路径 '{parent}' 不是场景根的子节点，Godot 会解析失败",
            }
        )
    return problems


def main(argv: list[str]) -> int:
    targets = [Path(a) for a in argv[1:]] or [DEFAULT_SCAN_DIR]
    problems: list[dict] = []
    for target in targets:
        paths = sorted(target.rglob("*.tscn")) if target.is_dir() else [target]
        for path in paths:
            problems.extend(scan(path))

    if not problems:
        print(f"场景 parent 路径扫描：{len(targets)} 个目标，没有可疑写法")
        return 0

    print(f"场景 parent 路径扫描：发现 {len(problems)} 处可疑写法")
    for problem in problems:
        print(f"  {problem['scene']}：{problem['node']} → {problem['reason']}")
        print(f"    {problem['line']}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
