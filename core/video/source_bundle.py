"""视频聚合源（LibreTV-SourceList JSON）加载与同步。

``sources/video/`` 下每份 JSON 都视作一份数据源订阅：``sources`` 数组里的
每个 URL 都是一个独立的 Apple CMS 采集站。解析规则对齐 LibreTV：

* 支持完整 ``{name, version, sources, liveSources}``、只有 ``sources`` 的
  老格式、裸数组，以及 TVBOX 的 ``sites`` / 接口目录 ``baseUrl``；
* URL 去尾部 ``?`` / ``#`` 与斜杠，按 URL 去重（先到先得），最多 100 条；
* 只接受 http(s) 公网地址，字面量内网 IP 直接丢弃；域名解析后的 SSRF
  校验仍由 ``core.net.http.request`` 在真正发请求时完成。

同步只替换由本模块导入的源（id 以 ``bundle_`` 开头），手动添加的源不受
影响；同一 URL 的既有源会保留健康度与创建时间，避免升级后重新计数。
"""
from __future__ import annotations

import hashlib
import ipaddress
import json
import re
import sys
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from config.settings import DATA_DIR, get_db

MAX_SOURCES = 100
_BUNDLE_ID_PREFIX = "bundle_"


def _candidate_bases() -> list[Path]:
    """与音源脚本一致：exe 旁、包内、源码根目录、工作目录、用户数据目录。"""
    bases: list[Path] = []
    if getattr(sys, "frozen", False):
        bases.append(Path(sys.executable).resolve().parent / "sources")
        bases.append(Path(getattr(sys, "_MEIPASS", ".") or ".") / "sources")
    root = Path(__file__).resolve().parents[2]
    bases.extend((
        root / "sources",
        Path.cwd() / "sources",
        Path(DATA_DIR) / "sources",
    ))
    result: list[Path] = []
    seen: set[Path] = set()
    for base in bases:
        try:
            key = base.resolve()
        except OSError:
            continue
        if key not in seen:
            seen.add(key)
            result.append(base)
    return result


def bundle_folders() -> list[Path]:
    """实际存在的所有 ``sources/video`` 目录。"""
    return [base / "video" for base in _candidate_bases() if (base / "video").is_dir()]


def normalize_url(raw: Any) -> str | None:
    """规范化点播接口地址；非法地址返回 None。"""
    if not isinstance(raw, str):
        return None
    text = raw.strip()
    if not re.match(r"^https?://", text, re.I):
        return None
    # LibreTV: 先剥掉结尾空的 ? / #，再去尾部斜杠；带参数的地址保持原样。
    text = re.sub(r"[?#]+$", "", text).rstrip("/")
    try:
        parts = urlparse(text)
    except ValueError:
        return None
    if not parts.hostname or parts.username or parts.password:
        return None
    # 字面量内网 IP 直接拒绝；域名交给请求时的 SSRF 校验（含 DNS 解析）。
    try:
        literal = ipaddress.ip_address(parts.hostname.strip("[]"))
    except ValueError:
        literal = None
    if literal is not None and (
        literal.is_private or literal.is_loopback or literal.is_link_local
        or literal.is_reserved or literal.is_multicast or literal.is_unspecified
    ):
        return None
    return text


def _entries(payload: Any) -> list[dict[str, Any]]:
    """从三种订阅形态里取出点播源条目。"""
    if isinstance(payload, list):
        return [item for item in payload if isinstance(item, dict)]
    if not isinstance(payload, dict):
        return []
    for key in ("sources", "sites"):
        value = payload.get(key)
        if isinstance(value, list):
            return [item for item in value if isinstance(item, dict)]
    return []


def _source_id(stem: str, url: str) -> str:
    safe_stem = re.sub(r"[^A-Za-z0-9_-]+", "_", stem).strip("_") or "list"
    digest = hashlib.sha1(url.encode("utf-8")).hexdigest()[:12]
    return f"{_BUNDLE_ID_PREFIX}{safe_stem}_{digest}"


def _hostname(url: str) -> str:
    try:
        return urlparse(url).hostname or url
    except ValueError:
        return url


def parse_bundle_file(path: Path) -> list[dict[str, Any]]:
    """解析一份 JSON 订阅文件，返回可直接写入 video_sources 的字典列表。"""
    payload = json.loads(path.read_text(encoding="utf-8-sig"))
    result: list[dict[str, Any]] = []
    seen: set[str] = set()
    for entry in _entries(payload):
        if len(result) >= MAX_SOURCES:
            break
        raw_url = entry.get("url", entry.get("baseUrl", entry.get("api")))
        url = normalize_url(raw_url)
        if not url or url in seen:
            continue
        if entry.get("enabled", True) is False or entry.get("searchable", 1) == 0:
            continue
        seen.add(url)
        name = str(entry.get("name") or "").strip() or _hostname(url)
        adult = entry.get("isAdult", entry.get("is_adult", False)) is True
        detail = str(entry.get("detail") or "").strip()
        result.append({
            "id": _source_id(path.stem, url),
            "name": name,
            "url": url,
            "detail": detail,
            "enabled": True,
            "is_adult": adult,
            "health": 0,
            "failures": 0,
            "disabled_until": 0.0,
        })
    return result


def is_bundle_source(source: dict[str, Any]) -> bool:
    return str(source.get("id", "")).startswith(_BUNDLE_ID_PREFIX)


def sync_video_source_bundles() -> tuple[int, int, int]:
    """把 ``sources/video/*.json`` 同步进数据库。

    返回 ``(有效源数, 新增数, 移除数)``。坏文件只跳过，不影响其他订阅。
    """
    parsed: list[dict[str, Any]] = []
    for folder in bundle_folders():
        for path in sorted(folder.glob("*.json")):
            try:
                parsed.extend(parse_bundle_file(path))
            except (OSError, ValueError):
                continue
    # 跨文件也按 URL 去重，先遇到的订阅优先（与 LibreTV 一致）。
    by_url: dict[str, dict[str, Any]] = {}
    for source in parsed:
        by_url.setdefault(source["url"], source)
    fresh = list(by_url.values())
    expected_ids = {str(source["id"]) for source in fresh}

    db = get_db()
    existing = db.load_video_sources()
    by_id = {str(source.get("id", "")): source for source in existing}
    removed = 0
    for source in existing:
        source_id = str(source.get("id", ""))
        if is_bundle_source(source) and source_id not in expected_ids:
            db.delete_video_source(source_id)
            removed += 1

    added = 0
    for source in fresh:
        old = by_id.get(str(source["id"]))
        if old is None:
            added += 1
        else:
            for key in ("health", "failures", "disabled_until", "created_at"):
                if key in old:
                    source[key] = old[key]
        db.save_video_source(source)
    return (len(fresh), added, removed)
