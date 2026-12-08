"""检查箭矢命中面的材质声明是否齐全。

背景
----
箭打中不同材质的东西应该有不同的表现（docs/archery-and-realism.md §4 P0-2）：
木头垂直钉入、泥土斜插、石头和金属弹开掉落、水里沉掉、敌人身上留个洞。
材质由碰撞体上的 ``arrow_surface`` 元数据决定，**没标的按泥土算**。

「没标的按泥土算」这个兜底看着方便，实际上是个静默失效：
新加一张木工作台，忘了标材质，箭就会斜插进去——
没有测试会变红，玩家只会觉得「这游戏做得真糙」。

这个脚本把**箭打得到**的碰撞体全找出来，要求它们明确声明材质。
箭打得到哪些层，由 ``arrow_projectile.gd`` 里的射线掩码决定，
所以箭改了掩码，这个检查自动跟着改。

跑法：python tools/check_arrow_surfaces.py
退出码：0 = 全过；1 = 有问题（逐条打印）。
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS_DIR = REPO_ROOT / "game" / "scripts"
SCENES_DIR = REPO_ROOT / "game" / "scenes"
ARROW_SCRIPT = REPO_ROOT / "game" / "scripts" / "combat" / "arrow_projectile.gd"

# 物理体类型。Area3D 不算：箭的射线不查 Area（collide_with_areas = false）。
BODY_TYPES = (
    "StaticBody3D",
    "CharacterBody3D",
    "RigidBody3D",
    "AnimatableBody3D",
    "PhysicalBody3D",
)

# 敌人层。敌人按类型判定材质（Surface.enemy），不需要 arrow_surface 元数据。
ENEMY_LAYER = 8

# 元数据键名。
SURFACE_META = "arrow_surface"

_CONST_RE = re.compile(r"^const\s+(\w+)\s*(?::\s*\w+\s*)?:=\s*(\d+)\s*$")
_LAYER_ASSIGN_RE = re.compile(r"^(\w+)\.collision_layer\s*=\s*(.+?)\s*$")
# ``var body := StaticBody3D.new()`` 和成员变量 ``_body = StaticBody3D.new()``
# 两种写法都要认：world_chunk.gd 的地形碰撞体就是后者，
# 只认 ``var `` 的话那处会被漏掉（假阴性比误报更坏）。
_BODY_CREATE_RE = re.compile(
    r"^(?:var\s+)?(\w+)\s*(?::\s*[\w\[\]]+\s*)?(?::=|=)\s*(\w+)\.new\(\)"
)
_META_CALL_RE = re.compile(r"^(\w+)\.set_meta\(\s*[\"']" + SURFACE_META + r"[\"']")
# 箭的**探测射线**的掩码。只认 ``query.collision_mask``：
# 箭自己身上那些 ``body.collision_mask`` 说的是「箭不跟谁碰撞」，
# 跟「箭能打中谁」不是一回事，混进来会查错层。
_RAY_MASK_RE = re.compile(r"^query\.collision_mask\s*=\s*(.+?)\s*$")
# 掩码写成常量时的表达式（如 ``const COLLISION_MASK := 1 | 8 | 16``）。
_CONST_EXPR_RE = re.compile(r"^const\s+(\w+)\s*(?::\s*\w+\s*)?:=\s*(.+?)\s*$")
# 只由数字与竖线组成的位掩码表达式。
_NUM_EXPR_RE = re.compile(r"^[0-9\s\|]+$")
_NODE_HEADER_RE = re.compile(r'^\[node\s+(?P<attrs>.*)\]\s*$')
_NODE_ATTR_RE = re.compile(r'(\w+)="([^"]*)"')


def _parse_mask_expr(expr: str, constants: dict[str, str], path: Path) -> set[int]:
    """把一个掩码表达式解析成层号集合。

    表达式有两种写法，都得认：

    - 字面量：``1 | 8 | 16``
    - 常量：``COLLISION_MASK`` → 回到本文件的 ``const`` 里取

    认不出来的**抛错**，不返回空集——
    空集会让这道闸门什么都不查，输出「全部通过」，
    看上去一直在干活，其实从没看过任何东西。
    """
    expr = expr.split("#")[0].strip()
    if _NUM_EXPR_RE.match(expr):
        layers: set[int] = set()
        for part in expr.split("|"):
            part = part.strip()
            if not part.isdigit():
                raise ValueError(f"在 {path} 里解析不出掩码表达式的一层：{part!r}")
            layers.add(int(part))
        if not layers:
            raise ValueError(f"在 {path} 里的掩码表达式是空的：{expr!r}")
        return layers
    if expr in constants:
        return _parse_mask_expr(constants[expr], constants, path)
    raise ValueError(f"在 {path} 里解析不出箭的碰撞掩码表达式：{expr!r}")


def parse_arrow_layers(path: Path = ARROW_SCRIPT) -> set[int]:
    """箭的射线掩码包含哪些层。

    直接从 ``arrow_projectile.gd`` 读，不写死：
    箭改了掩码（比如又加了一层），这个检查自动跟着变。

    **跟着事实源走，而不是跟着写法走**：箭把掩码收成常量
    （``const COLLISION_MASK := 1 | 8 | 16``）之后，
    按字面量去正则匹配就什么都读不到——读不到时返回空集的话，
    这道闸门会变成「什么都不查还报全部通过」，
    比没有闸门更坏（它让人以为这里有人看着）。
    所以掩码是字面量还是常量都认，读不出来就报错。
    """
    text = path.read_text(encoding="utf-8")

    constants: dict[str, str] = {}
    for line in text.splitlines():
        match = _CONST_EXPR_RE.match(line.strip())
        if match:
            constants[match.group(1)] = match.group(2)

    layers: set[int] = set()
    found = False
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("#"):
            continue
        match = _RAY_MASK_RE.match(stripped)
        if match is None:
            continue
        found = True
        layers |= _parse_mask_expr(match.group(1), constants, path)
    if not found:
        raise ValueError(f"在 {path} 里找不到箭的探测射线掩码（query.collision_mask）")
    return layers


def parse_layer_constants(scripts_dir: Path = SCRIPTS_DIR) -> dict[str, int]:
    """收集 ``const NAME := <整数>``，用来解析 ``collision_layer = SOME_CONST``。"""
    constants: dict[str, int] = {}
    for path in sorted(scripts_dir.rglob("*.gd")):
        for line in path.read_text(encoding="utf-8").splitlines():
            match = _CONST_RE.match(line.strip())
            if match:
                constants[match.group(1)] = int(match.group(2))
    return constants


def _resolve_layer(expr: str, constants: dict[str, int]) -> int | None:
    expr = expr.split("#")[0].strip()
    if expr.isdigit():
        return int(expr)
    return constants.get(expr)


def _function_blocks(lines: list[str]) -> list[tuple[int, int]]:
    """把文件切成函数的行区间 ``[start, end)``。"""
    blocks: list[tuple[int, int]] = []
    start: int | None = None
    for index, line in enumerate(lines):
        if line.strip().startswith("func "):
            if start is not None:
                blocks.append((start, index))
            start = index
    if start is not None:
        blocks.append((start, len(lines)))
    return blocks


def scan_script(
    path: Path,
    layers: set[int],
    constants: dict[str, int],
) -> list[dict]:
    """检查一个 .gd 文件里箭打得到的碰撞体有没有声明材质。"""
    problems: list[dict] = []
    lines = path.read_text(encoding="utf-8").splitlines()

    for start, end in _function_blocks(lines):
        body_vars: dict[str, str] = {}
        for index in range(start, end):
            stripped = lines[index].strip()
            create = _BODY_CREATE_RE.match(stripped)
            if create:
                # 只有物理体才登记。Area3D 也在这一行里匹配得到，
                # 但箭的射线不查 Area（collide_with_areas = false），
                # 把它算进去就是误报。
                if create.group(2) in BODY_TYPES:
                    body_vars[create.group(1)] = create.group(2)
                continue
            assign = _LAYER_ASSIGN_RE.match(stripped)
            if assign is None:
                continue
            var_name, expr = assign.group(1), assign.group(2)
            if var_name not in body_vars:
                # 不是这里新建的物理体（比如成员变量、别的函数传进来的），不管。
                continue
            layer = _resolve_layer(expr, constants)
            if layer is None:
                problems.append(
                    {
                        "path": path,
                        "line": index + 1,
                        "why": f"{var_name}.collision_layer = {expr} 解析不出层号",
                    }
                )
                continue
            if layer not in layers or layer == ENEMY_LAYER:
                continue
            if _declares_surface(lines, start, end, var_name):
                continue
            problems.append(
                {
                    "path": path,
                    "line": index + 1,
                    "why": (
                        f"{var_name} 在第 {layer} 层（箭打得到），"
                        f'但没有 set_meta("{SURFACE_META}", ...)'
                    ),
                }
            )
    return problems


def _declares_surface(lines: list[str], start: int, end: int, var_name: str) -> bool:
    """同一个函数里，这个变量有没有声明命中面材质。"""
    pattern = re.compile(
        r"^" + re.escape(var_name) + r"\.set_meta\(\s*[\"']" + SURFACE_META + r"[\"']"
    )
    for index in range(start, end):
        if pattern.match(lines[index].strip()):
            return True
    return False


def scan_scene(path: Path, layers: set[int]) -> list[dict]:
    """检查一个 .tscn 里箭打得到的碰撞体有没有声明材质。"""
    problems: list[dict] = []
    lines = path.read_text(encoding="utf-8").splitlines()

    index = 0
    while index < len(lines):
        header = _NODE_HEADER_RE.match(lines[index].strip())
        if header is None:
            index += 1
            continue
        attrs = dict(_NODE_ATTR_RE.findall(header.group("attrs")))
        node_type = attrs.get("type", "")
        node_name = attrs.get("name", "?")
        if node_type not in BODY_TYPES:
            index += 1
            continue

        layer: int | None = None
        has_meta = False
        probe = index + 1
        while probe < len(lines) and not lines[probe].strip().startswith("["):
            text = lines[probe].strip()
            layer_match = re.match(r"^collision_layer\s*=\s*(\d+)", text)
            if layer_match:
                layer = int(layer_match.group(1))
            if text.startswith("metadata/" + SURFACE_META):
                has_meta = True
            probe += 1

        if layer is not None and layer in layers and layer != ENEMY_LAYER and not has_meta:
            problems.append(
                {
                    "path": path,
                    "line": index + 1,
                    "why": (
                        f"节点 {node_name} 在第 {layer} 层（箭打得到），"
                        f'但没有 metadata/{SURFACE_META}'
                    ),
                }
            )
        index = probe if probe > index else index + 1
    return problems


def check_repository(
    scripts_dir: Path | None = None,
    scenes_dir: Path | None = None,
    arrow_script: Path | None = None,
) -> list[dict]:
    """检查整个仓库。返回问题列表（空 = 全过）。

    参数默认在**调用时**从模块变量上取，不写进函数签名：
    写成默认参数的话，值在定义时就绑定了，
    测试里 monkeypatch 模块变量就不会生效（退出码那类用例会假通过）。
    """
    scripts_dir = scripts_dir if scripts_dir is not None else SCRIPTS_DIR
    scenes_dir = scenes_dir if scenes_dir is not None else SCENES_DIR
    arrow_script = arrow_script if arrow_script is not None else ARROW_SCRIPT

    layers = parse_arrow_layers(arrow_script)
    constants = parse_layer_constants(scripts_dir)

    problems: list[dict] = []
    for path in sorted(scripts_dir.rglob("*.gd")):
        problems.extend(scan_script(path, layers, constants))
    for path in sorted(scenes_dir.rglob("*.tscn")):
        problems.extend(scan_scene(path, layers))
    return problems


def main(argv: list[str]) -> int:
    try:
        problems = check_repository()
    except ValueError as exc:
        # 闸门自己坏掉时**必须报出来**：读不出箭的碰撞掩码就等于
        # 这道检查没有真正跑过，此时报「全部通过」是在骗人。
        print(f"命中面材质声明检查：闸门失效——{exc}")
        print("（读不出箭的碰撞掩码，这道检查没有真正跑过；请更新箭的写法或这道闸门。）")
        return 1
    if not problems:
        print("命中面材质声明检查：全部通过")
        return 0
    print(f"命中面材质声明检查：发现 {len(problems)} 处问题")
    for problem in problems:
        try:
            shown = problem["path"].relative_to(REPO_ROOT)
        except ValueError:
            shown = problem["path"]
        print(f"  {shown}:{problem['line']}: {problem['why']}")
    print(
        "\n每个箭打得到的碰撞体都要声明命中面材质："
        f'{SURFACE_META} = "soil" / "wood" / "stone" / "metal" / "water"'
    )
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
