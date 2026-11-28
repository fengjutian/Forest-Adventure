"""按资产粒度的局部重生成（docs/forest-pipeline-spec.md §9）。

``content-pipeline.md`` §7 的 ``update_asset`` 操作：
**只重建一个资产键**，其他资产的文件与 sha256 必须保持不变。

**为什么不能直接用 ``--build --build-keys pine_0``**

``build_assets()`` 产出的 manifest 只含它构建的那几个键。
全量构建时这是对的；局部重生成时却是灾难——
改一棵树的高度，manifest 里其余 28 个键的条目全被抹掉了，
运行时那 28 个资产直接「不存在」。

所以局部重生成走另一条路：构建完一个键之后**合并**进已有的 manifest，
其余条目原样保留（§9 的第一条规则）。

**落盘顺序**：文件 → SceneSpec → seed_report → manifest。

manifest 最后写，跟全量构建一个理由（§6）：中途被打断时 manifest 里的 sha256
仍指向旧文件，导入检查器能查出不一致，而不是静默损坏。

该键不再需要的旧文件（LOD 变少时）在 manifest 写完之后才删——
留着只是个没人引用的孤儿文件；删早了则会让 manifest 指向不存在的文件（P0）。
"""

from __future__ import annotations

import copy
import json
from pathlib import Path
from typing import Any

from . import asset_keys
from . import build as build_lib
from .budget import check_budget
from .manifest import compute_totals, read_manifest, write_json_atomic, write_manifest
from .seed import derive_seed
from .spec import validate_spec

__all__ = [
    "UpdateError",
    "OP_UPDATE_ASSET",
    "ALLOWED_CHANGE_FIELDS",
    "parse_operation",
    "update_asset",
]


#: 操作类型（``content-pipeline.md`` §7）
OP_UPDATE_ASSET = "update_asset"

#: 允许在 ``changes`` 里出现的 SceneSpec 资产字段。
#:
#: ``key`` 不在其中——改了键名就是换了一个资产，不是「改这个资产」。
#: 其余字段都是「这个资产自己的属性」，改了就只影响它。
ALLOWED_CHANGE_FIELDS: tuple[str, ...] = (
    "height_m",
    "tags",
    "lods",
    "collision",
    "variant",
)


class UpdateError(Exception):
    """操作本身不合法（不该动任何文件）。"""


def parse_operation(payload: Any) -> dict:
    """校验并归一化一个 ``update_asset`` 操作。

    校验失败抛 :class:`UpdateError`——**一个文件都不动**。
    """
    if not isinstance(payload, dict):
        raise UpdateError("操作必须是一个 JSON 对象")

    operation = payload.get("operation")
    if operation != OP_UPDATE_ASSET:
        raise UpdateError(f"只支持 '{OP_UPDATE_ASSET}' 操作，收到：{operation!r}")

    region_id = payload.get("region_id")
    if not isinstance(region_id, str) or not region_id:
        raise UpdateError("操作缺少 region_id")

    key = payload.get("key")
    if not isinstance(key, str) or not key:
        raise UpdateError("操作缺少 key")
    if not asset_keys.is_known(key):
        raise UpdateError(f"未知资产键 '{key}'（不在 §4.1 的键表内）")

    changes = payload.get("changes", {})
    if not isinstance(changes, dict):
        raise UpdateError("changes 必须是一个 JSON 对象")
    unknown = [field for field in changes if field not in ALLOWED_CHANGE_FIELDS]
    if unknown:
        raise UpdateError(
            f"changes 里有不允许的字段：{', '.join(sorted(unknown))}"
            f"（允许：{', '.join(ALLOWED_CHANGE_FIELDS)}）"
        )
    if not changes:
        raise UpdateError("changes 是空的，没什么可改")

    return {
        "operation": OP_UPDATE_ASSET,
        "region_id": region_id,
        "key": key,
        "changes": dict(changes),
    }


def update_asset(
    spec_path: Path,
    target: Path,
    operation: dict,
    blender: Path,
    staging: Path,
    generated_at: str,
) -> dict:
    """重建单个资产并合并进已有产物。返回被重建键的 manifest 条目。"""
    op = parse_operation(operation)
    key = op["key"]
    region_id = op["region_id"]

    spec = json.loads(Path(spec_path).read_text(encoding="utf-8"))
    spec_region = (spec.get("region") or {}).get("id")
    if spec_region != region_id:
        raise UpdateError(
            f"SceneSpec 的 region.id 是 '{spec_region}'，"
            f"与操作里的 region_id '{region_id}' 不一致"
        )

    # --- 改动应用到 SceneSpec 的副本上（原件不动，失败时不留半截状态）
    new_spec = copy.deepcopy(spec)
    entry = _find_spec_entry(new_spec, key)
    for field, value in op["changes"].items():
        entry[field] = copy.deepcopy(value)

    issues = validate_spec(new_spec)
    errors = [issue for issue in issues if issue.get("level") == "error"]
    if errors:
        details = "\n".join(f"  [{i['path']}] {i['message']}" for i in errors)
        raise UpdateError("改动后的 SceneSpec 不合法：\n" + details)

    manifest_path = target / "manifest.json"
    seed_path = target / "seed_report.json"
    if not manifest_path.exists():
        raise UpdateError(f"找不到 manifest：{manifest_path}（先跑一次全量构建）")

    manifest = read_manifest(manifest_path)
    old_entry = _find_manifest_entry(manifest, key)
    if old_entry is None:
        raise UpdateError(f"manifest 里没有 '{key}'，先跑一次全量构建")

    # --- 只构建这一个键，不安装（安装会覆盖整个 manifest）
    fragment = build_lib.build_assets(
        spec=new_spec,
        keys=[key],
        blender=blender,
        staging=staging,
        target=target,
        generated_at=generated_at,
        install=False,
    )
    new_entry = fragment["assets"][0]

    # --- 合并：其余条目原样保留（§9 第一条规则）
    merged_assets = [
        new_entry if asset.get("key") == key else asset
        for asset in manifest.get("assets", [])
    ]

    # --- 预算按合并后的**全集**判：只看被重建的那一个键是不够的
    budget = new_spec.get("budget")
    if isinstance(budget, dict):
        budget_stats = [
            {
                "key": asset["key"],
                "tris": asset.get("tris") or {},
                "materials": int(asset.get("materials") or 0),
                "textures": int(asset.get("textures") or 0),
                "bytes": sum(int(f["bytes"]) for f in asset.get("files") or []),
            }
            for asset in merged_assets
        ]
        budget_issues = check_budget(budget, budget_stats)
        if budget_issues:
            details = "\n".join(
                f"  [{issue['path']}] {issue['message']}" for issue in budget_issues
            )
            raise UpdateError("合并后的资产集超出资源预算，本次不安装任何产物：\n" + details)

    # --- 落盘：文件 → SceneSpec → seed_report → manifest
    for file_entry in new_entry.get("files", []):
        relative = str(file_entry.get("path", ""))
        if not relative:
            continue
        build_lib.atomic_copy(staging / relative, target / relative)

    write_json_atomic(spec_path, new_spec)

    if seed_path.exists():
        seed_report = json.loads(seed_path.read_text(encoding="utf-8"))
    else:
        seed_report = {"assets": []}
    base_seed = int(new_spec.get("seed", 0))
    lods = list(entry.get("lods") or [0])
    new_seed_entry = {"key": key, "seed": derive_seed(base_seed, key), "lods": lods}
    seed_report["assets"] = [
        new_seed_entry if asset.get("key") == key else asset
        for asset in seed_report.get("assets", [])
    ]
    write_json_atomic(seed_path, seed_report)

    merged = dict(manifest)
    merged["assets"] = merged_assets
    merged["totals"] = compute_totals(merged_assets)
    merged["generated_at"] = generated_at
    write_manifest(manifest_path, merged)

    # --- 该键不再需要的旧文件（LOD 变少时）：manifest 写完之后才删
    for relative in _stale_files(old_entry, new_entry):
        stale_path = target / relative
        if stale_path.exists():
            stale_path.unlink()

    return new_entry


def _find_spec_entry(spec: dict, key: str) -> dict:
    """在 SceneSpec 的两组资产里找某个键的条目。"""
    assets = spec.get("assets") or {}
    for group in ("vegetation", "props"):
        for entry in assets.get(group) or []:
            if isinstance(entry, dict) and entry.get("key") == key:
                return entry
    raise UpdateError(f"SceneSpec 里没有资产 '{key}'")


def _find_manifest_entry(manifest: dict, key: str) -> dict | None:
    """在 manifest 的资产条目里找某个键。"""
    for entry in manifest.get("assets", []):
        if isinstance(entry, dict) and entry.get("key") == key:
            return entry
    return None


def _stale_files(old_entry: dict, new_entry: dict) -> list[str]:
    """该键不再需要的旧文件（相对 manifest 的路径）。"""
    new_paths = {
        str(file_entry.get("path", ""))
        for file_entry in new_entry.get("files", [])
        if isinstance(file_entry, dict)
    }
    stale: list[str] = []
    for file_entry in old_entry.get("files", []):
        if not isinstance(file_entry, dict):
            continue
        relative = str(file_entry.get("path", ""))
        if relative and relative not in new_paths:
            stale.append(relative)
    return stale
