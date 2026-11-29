"""规则解析策略：XPath 与 JSONPath。

输入是 HTML / JSON 文本 + AnimeRule，输出统一媒体模型。
lxml 与 jsonpath-ng 都是必需依赖（见 requirements.txt）。
"""
from __future__ import annotations

import json
import re
from typing import Any

from lxml import html as lxml_html
from jsonpath_ng.ext import parse as jsonpath_parse

from core.media.models import Episode, MediaItem, MediaKind
from core.anime.rule import AnimeRule

# Kazumi 的分集格式：线路用 $$$ 分隔，集用 # 分隔，字段用 $ 分隔。
_DELIMITED_EPISODE_RE = re.compile(r"^(.+?)\$(.+)$")


def _text(node: Any) -> str:
    if node is None:
        return ""
    if isinstance(node, str):
        return node.strip()
    if hasattr(node, "text_content"):
        return str(node.text_content() or "").strip()
    return str(getattr(node, "text", "") or "").strip()


def _attr(node: Any, name: str = "href") -> str:
    if node is None:
        return ""
    try:
        values = node.xpath(f"./@{name}")
        return str(values[0]) if values else ""
    except Exception:  # noqa: BLE001
        return ""


def _first(tree: Any, expression: str) -> Any:
    if not expression:
        return None
    try:
        nodes = tree.xpath(expression)
        return nodes[0] if nodes else None
    except Exception:  # noqa: BLE001 - 规则写错时返回空，不崩溃
        return None


def _all(tree: Any, expression: str) -> list[Any]:
    if not expression:
        return []
    try:
        return list(tree.xpath(expression))
    except Exception:  # noqa: BLE001
        return []


def parse_xpath_search(page: str, rule: AnimeRule) -> list[MediaItem]:
    """XPath 模式搜索：searchList 结果节点，节点内取名称与链接。"""
    if not page:
        return []
    tree = lxml_html.fromstring(page)
    items: list[MediaItem] = []
    for node in _all(tree, rule.search_list):
        name_node = _first(node, rule.search_name)
        title = _text(name_node) or _text(node)
        href = _attr(_first(node, rule.search_result)) if rule.search_result else _attr(node)
        if not title or not href:
            continue
        url = rule.normalize(href)
        items.append(MediaItem(
            id=url,
            kind=MediaKind.ANIME,
            title=title,
            source=rule.name,
            payload={"detail_url": url},
        ))
    return items


def parse_xpath_chapters(page: str, rule: AnimeRule, media: MediaItem) -> list[Episode]:
    """XPath 模式分集：chapterRoads 线路节点，线路内 chapterResult 每集链接。"""
    if not page:
        return []
    tree = lxml_html.fromstring(page)
    episodes: list[Episode] = []
    road_nodes = _all(tree, rule.chapter_roads)
    if not road_nodes:
        road_nodes = [tree]
    for road_index, road in enumerate(road_nodes):
        for node in _all(road, rule.chapter_result):
            title = _text(node)
            href = _attr(node)
            if not href:
                continue
            episodes.append(Episode(
                id=f"{media.id}:{road_index}:{len(episodes)}",
                media_id=media.id,
                title=title or f"第{len(episodes) + 1}集",
                url=rule.normalize(href),
                index=len(episodes),
                line=f"线路{road_index + 1}",
            ))
    return episodes


def _jsonpath_values(data: Any, expression: str) -> list[Any]:
    if not expression:
        return []
    try:
        return [match.value for match in jsonpath_parse(expression).find(data)]
    except Exception:  # noqa: BLE001 - 规则表达式错误不崩溃
        return []


def _first_value(data: Any, expression: str, default: Any = "") -> Any:
    values = _jsonpath_values(data, expression)
    return values[0] if values else default


def parse_api_search(payload: Any, rule: AnimeRule) -> list[MediaItem]:
    """API 模式搜索：JSONPath 取列表、名称与地址。"""
    config = rule.search_api
    if not config:
        return []
    list_path = str(config.get("listPath", ""))
    name_path = str(config.get("namePath", ""))
    source_path = str(config.get("sourcePath", ""))
    template = str(config.get("sourceTemplate", ""))
    records = _jsonpath_values(payload, list_path)
    if records and isinstance(records[0], list):
        records = list(records[0])
    items: list[MediaItem] = []
    for record in records:
        if not isinstance(record, dict):
            continue
        title = str(_first_value(record, name_path)) if name_path else str(record.get("name", ""))
        raw_url = str(_first_value(record, source_path)) if source_path else str(record.get("url", ""))
        if template:
            raw_url = template.replace("@id", raw_url).replace("@source", rule.base_url)
        if not title or not raw_url:
            continue
        url = rule.normalize(raw_url)
        items.append(MediaItem(
            id=url, kind=MediaKind.ANIME, title=title, source=rule.name,
            payload={"detail_url": url},
        ))
    return items


def parse_api_chapters(payload: Any, rule: AnimeRule, media: MediaItem) -> list[Episode]:
    """API 模式分集：nested（线路/集/地址三层）与 delimited 两种格式。"""
    config = rule.chapter_api
    if not config:
        return []
    mode = str(config.get("type", "nested") or "nested")
    episodes: list[Episode] = []
    if mode == "delimited":
        roads_path = str(config.get("roadsPath", ""))
        raw_roads = _first_value(payload, roads_path, "")
        roads = [str(road) for road in str(raw_roads).split("$$$") if road]
        for road_index, road in enumerate(roads):
            for pair in road.split("#"):
                if not pair:
                    continue
                match = _DELIMITED_EPISODE_RE.match(pair)
                if match:
                    title, url = match.group(1), match.group(2)
                else:
                    title, url = f"第{len(episodes) + 1}集", pair
                episodes.append(Episode(
                    id=f"{media.id}:{road_index}:{len(episodes)}",
                    media_id=media.id, title=title, url=rule.normalize(url),
                    index=len(episodes), line=f"线路{road_index + 1}",
                ))
        return episodes

    roads_path = str(config.get("roadsPath", ""))
    episodes_path = str(config.get("episodesPath", ""))
    url_path = str(config.get("episodeUrlPath", ""))
    name_path = str(config.get("episodeNamePath", ""))
    roads = _jsonpath_values(payload, roads_path)
    # jsonpath_ng 对 ``$.roads`` 返回的是 [roads列表]，需要展平一层。
    if roads and isinstance(roads[0], list):
        roads = list(roads[0])
    if not roads:
        roads = [payload]
    for road_index, road in enumerate(roads):
        candidates = _jsonpath_values(road, episodes_path)
        if candidates and isinstance(candidates[0], list):
            candidates = list(candidates[0])
        for candidate in candidates:
            url = _first_value(candidate, url_path)
            title = _first_value(candidate, name_path) if name_path else ""
            if not url:
                continue
            episodes.append(Episode(
                id=f"{media.id}:{road_index}:{len(episodes)}",
                media_id=media.id,
                title=str(title) or f"第{len(episodes) + 1}集",
                url=rule.normalize(str(url)),
                index=len(episodes),
                line=f"线路{road_index + 1}",
            ))
    return episodes


def search(payload: Any, rule: AnimeRule) -> list[MediaItem]:
    """按规则的 mode 分派搜索解析。"""
    if rule.search_mode == "api":
        return parse_api_search(payload, rule)
    if rule.search_mode == "xpath" and isinstance(payload, str):
        return parse_xpath_search(payload, rule)
    return []


def chapters(payload: Any, rule: AnimeRule, media: MediaItem) -> list[Episode]:
    """按规则的 mode 分派分集解析。"""
    if rule.chapter_mode == "api":
        return parse_api_chapters(payload, rule, media)
    if rule.chapter_mode == "xpath" and isinstance(payload, str):
        return parse_xpath_chapters(payload, rule, media)
    return []
