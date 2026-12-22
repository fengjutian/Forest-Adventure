"""角色资产一致性闸门（CI 用）。

**它抓的是什么**——都是「看着没坏，其实已经坏了」那一类静默失效：

1. **材质槽顺序对不上**：Blender 里 ``join`` 合并材质槽的顺序取决于
   「哪个部件先出现」。部件表里皮肤排在皮革前面，合出来的槽位就成了
   cloth / skin / leather。运行时若按**下标**换材质，皮革和皮肤会互换——
   脸上的材质变成皮革的粗糙度，身上的皮件变成皮肤的粗糙度。
   这类错**截图看不出来**：顶点色决定了颜色，材质只管高光。
2. **manifest 与 GLB 对不上**：manifest 记的材质顺序、动画列表、面数
   是运行时和闸门的唯一事实源。改了 GLB 忘了重生成 manifest，
   运行时就会拿着旧的槽位表去套新的模型。
3. **顶点色退化成「每材质一个常量」**：逐顶点烘焙（高度渐变、部位微调、
   磨损、凹陷）是角色看起来「细腻」的全部来源。哪天 `_shade` 被改坏、
   或者导出时颜色属性没带上，角色会退回成一整块平涂——**画面照样出图**，
   只是所有立体感都没了。这种退化必须被拦住。
4. **运行时没有某种材质的对应实现**：GLB 里有金属槽，运行时没建金属材质，
   那一槽就退回 Godot 默认材质，看起来像塑料。
5. **贴图缺了**：运行时找不到贴图会退回纯顶点色，**只在日志里留一行警告**，
   画面上完全看不出少了什么。

跑法::

    python tools/check_character_asset.py

退出码：0 = 全过；1 = 有问题（逐条打印）。
"""

from __future__ import annotations

import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CHAR_DIR = ROOT / "game" / "assets" / "generated" / "character"
GLB_PATH = CHAR_DIR / "ranger.glb"
MANIFEST_PATH = CHAR_DIR / "ranger.manifest.json"
RUNTIME_SCRIPT = ROOT / "game" / "scripts" / "gameplay" / "third_person_body.gd"

#: 材质槽的**固定顺序**。生成管线按这个顺序排，运行时按材质名查表。
#: 顺序被钉死，是为了「部件表改一行不至于让整套材质串位」。
EXPECTED_MATERIALS = ("char_cloth", "char_leather", "char_skin", "char_metal")

#: 逐顶点烘焙至少要有的明暗跨度（0..1）。低于这个值就当成「一整块平涂」。
#:
#: 数字是按实际烘焙结果量的：高度渐变单独就有 0.4 以上的跨度，
#: 这里取 0.03 是为了让「只有一两处轻微差异」也算退化。
MIN_COLOR_SPREAD = 0.03

#: 每个 primitive 至少要有的不同颜色数量。一个就是常量色。
MIN_DISTINCT_COLORS = 2


class GlbError(Exception):
    """GLB 读不出来。"""


# ---------------------------------------------------------------- GLB 解析


def parse_glb(path: Path) -> tuple[dict, bytes]:
    """读 GLB，返回 (gltf JSON, BIN chunk)。"""
    raw = path.read_bytes()
    if len(raw) < 12:
        raise GlbError("文件太短，不是 GLB")
    magic, version, _length = struct.unpack("<III", raw[:12])
    if magic != 0x46546C67:
        raise GlbError(f"magic 不是 glTF（{magic:#x}）")
    if version != 2:
        raise GlbError(f"GLB 版本不是 2（{version}）")

    json_chunk = b""
    bin_chunk = b""
    offset = 12
    while offset + 8 <= len(raw):
        chunk_length, chunk_type = struct.unpack("<II", raw[offset:offset + 8])
        payload = raw[offset + 8:offset + 8 + chunk_length]
        if chunk_type == 0x4E4F534A:
            json_chunk = payload
        elif chunk_type == 0x004E4942:
            bin_chunk = payload
        offset += 8 + chunk_length

    if not json_chunk:
        raise GlbError("没有 JSON chunk")
    try:
        gltf = json.loads(json_chunk.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        raise GlbError(f"JSON chunk 解析失败：{error}") from error
    return gltf, bin_chunk


def _accessor_values(gltf: dict, bin_chunk: bytes, accessor_index: int) -> list[tuple]:
    """把一个 accessor 的数据读成元组列表。"""
    accessor = gltf["accessors"][accessor_index]
    if "bufferView" not in accessor:
        return []
    view = gltf["bufferViews"][accessor["bufferView"]]
    if view.get("buffer", 0) != 0:
        raise GlbError(f"accessor {accessor_index} 指向了非 0 号 buffer")

    component_type = accessor["componentType"]
    count = accessor["count"]
    components = {"VEC3": 3, "VEC4": 4}.get(accessor["type"])
    if components is None:
        raise GlbError(f"accessor {accessor_index} 的类型是 {accessor['type']}，不支持")

    fmt = {5121: "B", 5123: "H", 5125: "I", 5126: "f"}.get(component_type)
    if fmt is None:
        raise GlbError(f"accessor {accessor_index} 的分量类型 {component_type} 不支持")
    item_size = struct.calcsize("<" + fmt) * components

    start = view.get("byteOffset", 0) + accessor.get("byteOffset", 0)
    stride = view.get("byteStride") or item_size
    values: list[tuple] = []
    for index in range(count):
        base = start + index * stride
        chunk = bin_chunk[base:base + item_size]
        if len(chunk) < item_size:
            raise GlbError(f"accessor {accessor_index} 的数据被截断了")
        values.append(struct.unpack("<" + fmt * components, chunk))
    if accessor.get("normalized") and component_type in (5121, 5123, 5125):
        # 归一化的整数要除以该类型的最大值：u8→255、u16→65535、u32→2^32-1
        scale = float((1 << (8 * struct.calcsize("<" + fmt))) - 1)
        values = [tuple(component / scale for component in row) for row in values]
    return values


# ---------------------------------------------------------------- 检查项


def check_materials(gltf: dict) -> list[str]:
    """材质槽的顺序必须与固定顺序一致，且每个槽都要有材质。"""
    problems: list[str] = []
    materials = gltf.get("materials", [])
    names = [str(material.get("name", "")) for material in materials]
    if names != list(EXPECTED_MATERIALS):
        problems.append(
            f"材质槽顺序是 {names}，期望 {list(EXPECTED_MATERIALS)}"
            "——运行时按下标换材质时会串位（皮革和皮肤互换）"
        )
    return problems


def check_primitives(gltf: dict, bin_chunk: bytes) -> list[str]:
    """每个 primitive 都要有顶点色，而且**不能**是每材质一个常量。"""
    problems: list[str] = []
    meshes = gltf.get("meshes", [])
    if not meshes:
        return ["GLB 里没有 mesh"]

    for mesh in meshes:
        for index, primitive in enumerate(mesh.get("primitives", [])):
            attributes = primitive.get("attributes", {})
            if "COLOR_0" not in attributes:
                problems.append(
                    f"{mesh.get('name')} 的第 {index} 个 primitive 没有顶点色"
                    "——逐顶点烘焙（高度渐变 / 部位微调 / 磨损）全丢了"
                )
                continue
            try:
                colors = _accessor_values(gltf, bin_chunk, attributes["COLOR_0"])
            except GlbError as error:
                problems.append(f"{mesh.get('name')} 的顶点色读不出来：{error}")
                continue
            if not colors:
                problems.append(f"{mesh.get('name')} 的第 {index} 个 primitive 顶点色是空的")
                continue

            distinct = {tuple(round(value, 5) for value in row[:3]) for row in colors}
            if len(distinct) < MIN_DISTINCT_COLORS:
                problems.append(
                    f"{mesh.get('name')} 的第 {index} 个 primitive 顶点色只有 "
                    f"{len(distinct)} 种颜色——退化成每材质一个常量了，"
                    "角色会变成一整块平涂"
                )
                continue

            spread = 0.0
            for channel in range(3):
                values = [row[channel] for row in colors if len(row) > channel]
                spread = max(spread, max(values) - min(values))
            if spread < MIN_COLOR_SPREAD:
                problems.append(
                    f"{mesh.get('name')} 的第 {index} 个 primitive 顶点色明暗跨度只有 "
                    f"{spread:.4f}（阈值 {MIN_COLOR_SPREAD}）——烘焙基本没生效"
                )
    return problems


def check_manifest(manifest: dict, gltf: dict) -> list[str]:
    """manifest 与 GLB 对得上。"""
    problems: list[str] = []

    materials = [str(name) for name in manifest.get("materials", [])]
    gltf_materials = [str(material.get("name", "")) for material in gltf.get("materials", [])]
    if materials != gltf_materials:
        problems.append(
            f"manifest 记的材质顺序是 {materials}，GLB 里是 {gltf_materials}"
            "——manifest 是运行时的唯一事实源，对不上就会按旧槽位表换材质"
        )

    animations = [str(name) for name in manifest.get("animations", [])]
    gltf_animations = [str(anim.get("name", "")) for anim in gltf.get("animations", [])]
    if sorted(animations) != sorted(gltf_animations):
        problems.append(
            f"manifest 记的动画是 {animations}，GLB 里是 {gltf_animations}"
        )

    triangles = 0
    for mesh in gltf.get("meshes", []):
        for primitive in mesh.get("primitives", []):
            indices = primitive.get("indices")
            if indices is None:
                continue
            triangles += gltf["accessors"][indices]["count"] // 3
    declared_tris = manifest.get("tris")
    if isinstance(declared_tris, int) and declared_tris != triangles:
        problems.append(
            f"manifest 记的面数是 {declared_tris}，GLB 里实际是 {triangles}"
            "——改完模型忘了重生成 manifest"
        )

    skins = gltf.get("skins", [])
    declared_bones = manifest.get("bones")
    if skins and isinstance(declared_bones, int):
        actual_bones = len(skins[0].get("joints", []))
        if actual_bones != declared_bones:
            problems.append(
                f"manifest 记的骨骼数是 {declared_bones}，GLB 里实际是 {actual_bones}"
            )

    speeds = manifest.get("animation_speeds")
    if not isinstance(speeds, dict) or not speeds:
        problems.append("manifest 里没有 animation_speeds——脚会在地上滑")
    return problems


def check_runtime_materials(gltf: dict, script_path: Path) -> list[str]:
    """运行时得给每种材质都建一套自己的材质。"""
    problems: list[str] = []
    if not script_path.is_file():
        return [f"找不到运行时脚本 {script_path}"]

    source = script_path.read_text(encoding="utf-8", errors="replace")
    for material in gltf.get("materials", []):
        name = str(material.get("name", ""))
        kind = name[5:] if name.startswith("char_") else name
        if not kind:
            continue
        if not re.search(r'&"%s"\s*:' % re.escape(kind), source):
            problems.append(
                f"运行时没有 &\"{kind}\" 的材质——GLB 里的 {name} 那一槽"
                "会退回 Godot 默认材质，看着像塑料"
            )
    return problems


def check_textures(gltf: dict, char_dir: Path) -> list[str]:
    """每种材质都要有对应的细节贴图。"""
    problems: list[str] = []
    for material in gltf.get("materials", []):
        name = str(material.get("name", ""))
        kind = name[5:] if name.startswith("char_") else name
        if not kind:
            continue
        path = char_dir / f"char_{kind}.png"
        if not path.is_file():
            problems.append(
                f"缺少贴图 {path.name}——运行时找不到就退回纯顶点色"
                "（只在日志里留一行警告，画面上看不出少了什么）"
            )
    return problems


# ---------------------------------------------------------------- 入口


def run(
    glb_path: Path = GLB_PATH,
    manifest_path: Path = MANIFEST_PATH,
    script_path: Path = RUNTIME_SCRIPT,
    char_dir: Path = CHAR_DIR,
) -> list[str]:
    """跑完所有检查，返回问题清单（空 = 全过）。"""
    problems: list[str] = []
    if not glb_path.is_file():
        return [f"角色 GLB 不存在：{glb_path}"]
    if not manifest_path.is_file():
        return [f"角色 manifest 不存在：{manifest_path}"]

    try:
        gltf, bin_chunk = parse_glb(glb_path)
    except GlbError as error:
        return [f"GLB 读不出来：{error}"]

    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        return [f"manifest 读不出来：{error}"]

    problems.extend(check_materials(gltf))
    problems.extend(check_primitives(gltf, bin_chunk))
    problems.extend(check_manifest(manifest, gltf))
    problems.extend(check_runtime_materials(gltf, script_path))
    problems.extend(check_textures(gltf, char_dir))
    return problems


def main(argv: list[str] | None = None) -> int:
    problems = run()
    for problem in problems:
        print(f"[error] {problem}", file=sys.stderr)
    if problems:
        print(f"[error] 角色资产检查未通过：{len(problems)} 条", file=sys.stderr)
        return 1
    print("[ok] 角色资产检查通过")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
