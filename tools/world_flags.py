"""世界旗标的两种正当用途：门槛与世界事实。

背景
----
一个装置（``DeviceInteractable``）修好后会置上一个**世界旗标**
（场景里的 ``sets_world_flag``）。这个旗标只有两种正当用途：

1. **当门槛**：区的 ``gate_flag`` 或路线的 ``gate_flag``。
   旗标开了，那个区/那条路才进得去。
2. **当世界事实**：**有代码读它**，世界的某个状态因此改变。
   例如 ``fog_lamps_lit``——守林人的灯油倒进灯桩之后，
   雾林那串灯从此常亮（``FogLanterns`` 每帧读它）。

两种都不是的话，这个旗标就是**死的**：装置写进去了，没有任何人读。
那一段代码看上去全对（旗标真的置上了），而世界里什么都没发生。

**为什么不能只认门槛**
--------------------
「灯油倒完了灯就常亮」不是门槛——它不挡住任何路。
把「不是门槛」当成错误报出来，等于逼着人把世界事实硬塞进门槛表，
那才是真的把语义弄脏了。所以这里给世界事实留一条正路，
但**要求它真的有人读**：旗标摆在代码里没人读，和死旗标没区别。

怎么读
------
扫 ``game/scripts`` 与 ``game/autoload`` 下的 GDScript：
``GameState.get_flag(...)`` / ``GameState.has_flag(...)`` 的实参。
实参可以是字面量（``&"fog_lamps_lit"``），也可以是本文件里的常量
（``const LAMP_FLAG := &"fog_lamps_lit"``）——后者必须顺着常量解一遍，
否则「灯链认得自己续过油了吗」那处读取会被漏掉，
旗标会被误判成没人用。
"""

from __future__ import annotations

import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]

#: 扫这些目录：世界行为都在这儿。
SCRIPT_DIRS = (
    REPO_ROOT / "game" / "scripts",
    REPO_ROOT / "game" / "autoload",
)

#: ``const NAME := &"字面量"``（GDScript 的推断类型写法）
#: 与 ``const NAME: StringName = &"字面量"``（显式类型）。
#:
#: **两种写法都要认**：只认一种的话，另一处读旗标的代码会被漏掉，
#: 旗标会被误判成「没人用」。
_CONST_RE = re.compile(
    r'^\s*const\s+([A-Za-z_][A-Za-z_0-9]*)\s*(?::[^=\n]*)?=\s*&?"([^"]+)"',
    re.M,
)

#: ``get_flag(`` / ``has_flag(`` 的第一个实参：字面量或常量名。
_FLAG_READ_RE = re.compile(
    r'(?:get_flag|has_flag)\(\s*(&?"[^"]+"|[A-Za-z_][A-Za-z_0-9]*)',
)


def collect_flag_reads(script_dirs: tuple[Path, ...] | None = None) -> set[str]:
    """代码里真的读过的世界旗标。

    **只算游戏代码**（``game/scripts`` 与 ``game/autoload``）：
    只有测试读过的旗标，在游戏里依然是死的。

    返回值是旗标 id 的集合。读不到目录就当没有读到——
    调用方（闸门）会照常把没人用的旗标报出来，而不是默默放过。
    """
    if script_dirs is None:
        script_dirs = SCRIPT_DIRS
    found: set[str] = set()
    for directory in script_dirs:
        if not directory.exists():
            continue
        for path in sorted(directory.rglob("*.gd")):
            try:
                text = path.read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
            constants = {name: value for name, value in _CONST_RE.findall(text)}
            for argument in _FLAG_READ_RE.findall(text):
                if argument.startswith(('&"', '"')):
                    found.add(argument[2:-1])
                    continue
                value = constants.get(argument)
                if value:
                    found.add(value)
    return found


def read_flag_is_used(
    flag: str,
    script_dirs: tuple[Path, ...] | None = None,
) -> bool:
    """这个旗标有没有被代码读过。"""
    return flag in collect_flag_reads(script_dirs)
