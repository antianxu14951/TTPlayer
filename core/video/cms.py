"""Apple CMS V10 采集接口解析。

纯函数模块：输入源站 JSON / HTML，输出统一的 MediaItem / Episode。
不负责网络请求，也不依赖 Qt，方便单元测试。
"""
from __future__ import annotations

import html
import re
from typing import Any
from urllib.parse import urljoin

from core.media.models import Episode, MediaItem, MediaKind

# 成人内容关键词：命中任意一项即过滤。默认开启，可在设置中关闭。
_ADULT_WORDS = (
    "成人", "伦理", "色情", "福利", "嫩模", "约炮", "丝袜", "胸推",
    "porn", "xxx", "hentai", "18+", "宅男", "福利视频",
)

_PUNCT_RE = re.compile(r"[\s\-\.·:：,，/\\()（）\[\]【】!！?？'\"“”]+")
_M3U8_RE = re.compile(r"https?://[^\s\"'<>]+?\.m3u8[^\s\"'<>*]*", re.I)


def normalize_title(title: str) -> str:
    """标题归一化：去标点、空白与季数后缀，用于相关性比较。"""
    value = _PUNCT_RE.sub("", str(title or "")).lower()
    value = re.sub(r"(第?\d+季|season\d+|s\d+)$", "", value)
    return value


def is_adult(title: str) -> bool:
    lowered = str(title or "").lower()
    return any(word.lower() in lowered for word in _ADULT_WORDS)


def relevance(query: str, title: str) -> int:
    """相关性打分：精确命中最高，归一化命中次之。"""
    q = normalize_title(query)
    t = normalize_title(title)
    if not q:
        return 0
    if q == t:
        return 3
    if t.startswith(q):
        return 2
    if q in t:
        return 1
    return 0


def parse_search_list(payload: Any, source_key: str, *,
                      filter_adult: bool = True, query: str = "") -> list[MediaItem]:
    """解析 CMS 搜索结果。兼容 ``list`` 为数组 / null / 单对象。"""
    if not isinstance(payload, dict):
        return []
    records = payload.get("list")
    if isinstance(records, dict):
        records = [records]
    if not isinstance(records, list):
        return []
    items: list[MediaItem] = []
    for record in records:
        if not isinstance(record, dict):
            continue
        title = str(record.get("vod_name", "") or "").strip()
        if not title or (filter_adult and is_adult(title)):
            continue
        if query and relevance(query, title) == 0:
            continue
        media_id = str(record.get("vod_id", "") or "").strip()
        if not media_id:
            continue
        remark = str(record.get("vod_remarks", "") or "")
        items.append(MediaItem(
            id=f"{source_key}:{media_id}",
            kind=MediaKind.VIDEO,
            title=title,
            source=source_key,
            cover=str(record.get("vod_pic", "") or ""),
            year=str(record.get("vod_year", "") or ""),
            area=str(record.get("vod_area", "") or ""),
            category=str(record.get("type_name", "") or ""),
            remarks=remark,
            description=str(record.get("vod_content", "") or ""),
            payload={"raw_id": media_id, "detail": record.get("vod_play_url") or ""},
        ))
    return items


def extract_episodes_from_play_url(play_url: str, media_id: str,
                                   play_from: str = "") -> tuple[list[str], list[Episode]]:
    """解析 ``vod_play_url``。

    格式：线路间 ``$$$``，线路内 ``集名$URL#集名$URL``。
    返回 (线路名列表, Episode 列表)。优先处理含 m3u8 的线路由调用方决定。
    """
    lines = [str(part or "").strip() for part in str(play_url or "").split("$$$")]
    lines = [line for line in lines if line]
    names = [str(part or "").strip() for part in str(play_from or "").split("$$$")]
    line_names: list[str] = []
    episodes: list[Episode] = []
    for line_index, line in enumerate(lines):
        name = names[line_index] if line_index < len(names) and names[line_index] else f"线路{line_index + 1}"
        line_names.append(name)
        for pair in line.split("#"):
            if not pair.strip():
                continue
            if "$" in pair:
                ep_title, ep_url = pair.split("$", 1)
            else:
                ep_title, ep_url = f"第{len(episodes) + 1}集", pair
            ep_url = ep_url.strip()
            if not ep_url:
                continue
            episodes.append(Episode(
                id=f"{media_id}:{line_index}:{len(episodes)}",
                media_id=media_id,
                title=ep_title.strip() or f"第{len(episodes) + 1}集",
                url=ep_url,
                index=len(episodes),
                line=name,
                payload={"line_index": line_index},
            ))
    return line_names, episodes


def pick_best_line(episodes: list[Episode]) -> list[Episode]:
    """优先选含 m3u8 的线路；同一源内其余线路丢弃。"""
    by_line: dict[str, list[Episode]] = {}
    for episode in episodes:
        by_line.setdefault(episode.line, []).append(episode)
    if not by_line:
        return []
    for items in by_line.values():
        if any(".m3u8" in item.url.lower() for item in items):
            return items
    return next(iter(by_line.values()))


def parse_detail(payload: Any, source_key: str) -> tuple[MediaItem, list[Episode]] | None:
    """解析 CMS 详情接口返回。返回媒体条目与推荐线路的分集。"""
    records = None
    if isinstance(payload, dict):
        records = payload.get("list")
    elif isinstance(payload, list):
        records = payload
    if isinstance(records, dict):
        records = [records]
    if not isinstance(records, list) or not records:
        return None
    record = records[0]
    if not isinstance(record, dict):
        return None
    media_id = str(record.get("vod_id", "") or "").strip()
    title = str(record.get("vod_name", "") or "").strip()
    if not media_id or not title:
        return None
    item = MediaItem(
        id=f"{source_key}:{media_id}",
        kind=MediaKind.VIDEO,
        title=title,
        source=source_key,
        cover=str(record.get("vod_pic", "") or ""),
        year=str(record.get("vod_year", "") or ""),
        area=str(record.get("vod_area", "") or ""),
        category=str(record.get("type_name", "") or ""),
        remarks=str(record.get("vod_remarks", "") or ""),
        description=str(record.get("vod_content", "") or ""),
        payload={"raw_id": media_id},
    )
    _, episodes = extract_episodes_from_play_url(
        str(record.get("vod_play_url", "") or ""), item.id,
        play_from=str(record.get("vod_play_from", "") or ""),
    )
    return item, pick_best_line(episodes)


def extract_m3u8_from_text(text: str, base_url: str = "") -> str:
    """从详情页 HTML / JS 中提取 m3u8 地址。优先绝对地址。"""
    candidates = _M3U8_RE.findall(str(text or ""))
    if not candidates:
        return ""
    absolute = [url for url in candidates if url.lower().startswith("http")]
    chosen = absolute[0] if absolute else candidates[0]
    if not chosen.lower().startswith("http") and base_url:
        chosen = urljoin(base_url, chosen)
    return html.unescape(chosen).replace("\\/", "/")


def parse_detail_page_html(page_html: str, detail_url: str, media_id: str) -> list[Episode]:
    """详情页 HTML 兜底：从脚本与播放器配置中提取 m3u8。

    CMS 的 ``vod_play_url`` 偶尔为空，此时详情页里通常还留有地址。
    """
    text = html.unescape(str(page_html or ""))
    found: list[str] = []
    for url in _M3U8_RE.findall(text):
        clean = url.replace("\\/", "/")
        if not clean.lower().startswith("http"):
            clean = urljoin(detail_url, clean)
        if clean not in found:
            found.append(clean)
    episodes: list[Episode] = []
    for index, url in enumerate(found):
        episodes.append(Episode(
            id=f"{media_id}:html:{index}",
            media_id=media_id,
            title=f"播放地址{index + 1}",
            url=url,
            index=index,
            line="详情页",
        ))
    return episodes


def parse_pagecount(payload: Any, default: int = 1) -> int:
    """从 CMS 搜索响应读取总页数，容错 ``list: null``。"""
    if not isinstance(payload, dict):
        return default
    try:
        value = int(payload.get("pagecount", default) or default)
    except (TypeError, ValueError):
        return default
    return max(1, min(value, 50))
