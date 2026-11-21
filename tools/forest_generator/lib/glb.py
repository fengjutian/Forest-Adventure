"""GLB 资产的实际资源统计：材质与纹理计数。

预算里的 ``materials`` / ``textures`` 以前在 ``build.py`` 里恒写 0，两个闸门等于空转：
数字不是从产物算出来的，而是写死的占位符。

GLB 是自描述的：第二个 chunk 是 JSON，里面就有 ``materials`` / ``textures`` / ``images``。
直接读文件即可——不需要 Blender 参与，也不需要信任构建报告里的自称。

口径：**按名字去重**。同一个资产的多档 LOD 共用同一份材质/纹理时只算一个；
名字缺失时退回 ``#下标``，至少能反映「这一档里有几个」。

当前导出侧是 ``export_materials="NONE"``（顶点色反照率 + 运行时共享材质），
所以真实资产统计出来是 0 / 0 —— 这个 0 是**实测结论**，不是占位符。
将来接入材料库，数字会自动跟着涨，预算闸门不需要再改。
"""

from __future__ import annotations

import json
from pathlib import Path

#: GLB 文件头魔数
_MAGIC = b"glTF"
#: GLB 头部固定长度：magic(4) + version(4) + length(4) + chunk_length(4) + chunk_type(4)
_HEADER_SIZE = 20


def read_resource_counts(path: Path | str) -> tuple[set[str], set[str]]:
    """读取一个 GLB 的 (材质名集合, 纹理名集合)。

    非 GLB、没有 JSON chunk、或 JSON 解析失败时返回空集合。
    这类文件会在别处被拦下（存在性、sha256、导入检查），不靠这里报错——
    统计函数不该兼职做校验器。
    """
    data = Path(path).read_bytes()
    if len(data) < _HEADER_SIZE or data[:4] != _MAGIC:
        return set(), set()

    chunk_length = int.from_bytes(data[12:16], "little")
    if data[16:20] != b"JSON":
        return set(), set()

    payload = data[20 : 20 + chunk_length].decode("utf-8", errors="replace")
    try:
        document = json.loads(payload)
    except json.JSONDecodeError:
        return set(), set()
    if not isinstance(document, dict):
        return set(), set()

    materials = {
        _name_of(entry, index)
        for index, entry in enumerate(document.get("materials") or [])
        if isinstance(entry, dict)
    }
    textures = {
        _name_of(entry, index)
        for index, entry in enumerate(document.get("textures") or [])
        if isinstance(entry, dict)
    }
    return materials, textures


def _name_of(entry: dict, index: int) -> str:
    """素材名；没有名字时用 ``#下标`` 兜底，避免多个匿名条目被合并。"""
    name = entry.get("name")
    return str(name) if name else f"#{index}"
