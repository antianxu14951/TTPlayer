"""动漫服务：规则并发搜索、章节解析、规则导入导出、Bangumi 元数据。"""
from __future__ import annotations

import json
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from typing import Any
from urllib.parse import urlparse

from PySide6.QtCore import QObject, Signal

from core.anime.rule import AnimeRule
from core.anime.strategy import chapters, search as parse_search
from core.media.models import Episode, MediaItem
from core.net.http import get_json, get_text, make_session

_BANGUMI_CALENDAR = "https://api.bgm.tv/calendar"


class AnimeService(QObject):
    rule_results = Signal(str, list)       # (rule_name, items)
    rule_failed = Signal(str, str)         # (rule_name, error)
    search_finished = Signal(str, int)     # (keyword, total)
    chapters_ready = Signal(str, list)     # (media_id, episodes)

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._session = make_session(timeout=10.0, retries=1)
        self._executor = ThreadPoolExecutor(max_workers=6, thread_name_prefix="tt-anime")
        self._generation = 0
        self._calendar_cache: tuple[float, list[dict[str, Any]]] | None = None

    def close(self) -> None:
        self._generation += 1
        self._executor.shutdown(wait=False, cancel_futures=True)
        self._session.close()

    def search(self, keyword: str, rules: list[dict[str, Any]]) -> None:
        keyword = keyword.strip()
        if not keyword:
            self.search_finished.emit("", 0)
            return
        self._generation += 1
        generation = self._generation
        parsed = [AnimeRule.from_dict(r) for r in rules if r.get("enabled", True) and r.get("name")]
        if not parsed:
            self.search_finished.emit(keyword, 0)
            return
        sink: list[MediaItem] = []
        counter = {"left": len(parsed)}
        guard = threading.Lock()
        for rule in parsed:
            future = self._executor.submit(self._search_one, rule, keyword, generation)
            future.add_done_callback(
                lambda f, r=rule: self._on_done(f, r, keyword, sink, generation, counter, guard)
            )

    def _search_one(self, rule: AnimeRule, keyword: str, generation: int) -> list[MediaItem]:
        request = rule.search_request(keyword)
        url = request["url"]
        if not url:
            raise ValueError("规则缺少 searchURL")
        if rule.search_mode == "api":
            payload = get_json(
                self._session, url, headers=request["headers"],
                data=request.get("data"),
            )
        else:
            page = get_text(
                self._session, url, headers=request["headers"],
                data=request.get("data"),
            )
            payload = page
        if generation != self._generation:
            return []
        return parse_search(payload, rule)

    def _on_done(self, future: Any, rule: AnimeRule, keyword: str,
                 sink: list[MediaItem], generation: int,
                 counter: dict[str, int], guard: threading.Lock) -> None:
        try:
            items = future.result()
        except Exception as exc:  # noqa: BLE001 - 单规则失败隔离
            self.rule_failed.emit(rule.name, str(exc))
            items = []
        sink.extend(items)
        self.rule_results.emit(rule.name, items)
        with guard:
            counter["left"] -= 1
            left = counter["left"]
        if left == 0 and generation == self._generation:
            self.search_finished.emit(keyword, len(sink))

    def load_chapters(self, rules: list[dict[str, Any]], media: MediaItem) -> None:
        """解析某个条目的分集。按 detail_url 异步加载。"""
        detail_url = str(media.payload.get("detail_url", ""))
        if not detail_url:
            self.chapters_ready.emit(media.id, [])
            return
        rule = next(
            (AnimeRule.from_dict(r) for r in rules
             if r.get("enabled", True) and r.get("name") == media.source),
            None,
        )
        if rule is None:
            self.chapters_ready.emit(media.id, [])
            return
        future = self._executor.submit(self._load_chapters_one, rule, media, detail_url)
        future.add_done_callback(lambda f: self._on_chapters_done(f, media.id))

    def _load_chapters_one(self, rule: AnimeRule, media: MediaItem,
                           detail_url: str) -> list[Episode]:
        if rule.chapter_mode == "api":
            config = rule.chapter_api.get("request") or {}
            api_url = rule.prepare_url(str(config.get("url", "")), "")
            if not api_url:
                api_url = detail_url
            payload = get_json(self._session, api_url, headers=rule.headers)
        else:
            payload = get_text(self._session, detail_url, headers=rule.headers)
        return chapters(payload, rule, media)

    def _on_chapters_done(self, future: Any, media_id: str) -> None:
        try:
            episodes = future.result()
        except Exception:  # noqa: BLE001
            episodes = []
        self.chapters_ready.emit(media_id, episodes)

    @staticmethod
    def import_rules(payload: Any, *, source_url: str = "") -> list[dict[str, Any]]:
        """导入规则 JSON：兼容单条 dict、列表、Kazumi 订阅格式。"""
        if isinstance(payload, dict):
            records = payload.get("rules") or payload.get("sites") or [payload]
        elif isinstance(payload, list):
            records = payload
        else:
            raise ValueError("规则格式不支持")
        result: list[dict[str, Any]] = []
        for record in records:
            if not isinstance(record, dict):
                continue
            rule = AnimeRule.from_dict(record)
            if not rule.name:
                continue
            dict_form = rule.to_dict()
            dict_form["origin"] = source_url
            dict_form["version"] = rule.raw.get("version", "")
            result.append(dict_form)
        return result

    def fetch_subscription(self, url: str) -> list[dict[str, Any]]:
        """从用户指定的 URL 拉取规则订阅（不内置任何订阅源）。"""
        parsed = urlparse(url)
        if parsed.scheme not in ("http", "https"):
            raise ValueError("订阅地址必须是 http(s)")
        payload = get_json(self._session, url)
        return self.import_rules(payload, source_url=url)

    def bangumi_calendar(self, *, force: bool = False) -> list[dict[str, Any]]:
        """Bangumi 放送日历，缓存 6 小时。离线时返回空列表。"""
        now = time.time()
        if not force and self._calendar_cache and now - self._calendar_cache[0] < 6 * 3600:
            return self._calendar_cache[1]
        try:
            data = get_json(self._session, _BANGUMI_CALENDAR)
            result = []
            for day in data if isinstance(data, list) else []:
                for subject in day.get("items", []):
                    result.append({
                        "id": str(subject.get("id", "")),
                        "title": str(subject.get("name_cn") or subject.get("name", "")),
                        "image": str((subject.get("images") or {}).get("common", "")),
                        "weekday": str(day.get("weekday", {}).get("cn", "")),
                        "rating": str((subject.get("rating") or {}).get("score", "")),
                        "collection": str(subject.get("collection", "")),
                    })
            self._calendar_cache = (now, result)
            return result
        except Exception:  # noqa: BLE001 - 离线时静默降级
            return self._calendar_cache[1] if self._calendar_cache else []
