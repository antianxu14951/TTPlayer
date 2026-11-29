"""视频多源聚合服务：并发搜索、分页、去重、缓存、信号回调。

不直接操作 UI；通过 Qt Signal 把每个源的结果推送给订阅者，
UI 可以边搜边显示，而不是等所有源都超时。
"""
from __future__ import annotations

import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Any, Callable

from PySide6.QtCore import QObject, Signal

from core.media.health import HealthState, is_available, record_failure, record_success
from core.media.models import Episode, MediaItem
from core.net.http import get_json, get_text, make_session
from core.video.cms import (
    extract_m3u8_from_text, parse_detail, parse_detail_page_html,
    parse_pagecount, parse_search_list,
)


class VideoService(QObject):
    """视频搜索与详情服务。每个实例自己持有 HTTP Session。"""

    # 单个源返回搜索结果：(source_key, items)
    source_results = Signal(str, list)
    # 所有源结束：(keyword, total)
    search_finished = Signal(str, int)
    # 源失败：(source_key, message)
    source_failed = Signal(str, str)

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._session = make_session(timeout=10.0, retries=1)
        self._cache: dict[str, tuple[float, list[MediaItem]]] = {}
        self._cache_ttl = 60.0
        self._executor = ThreadPoolExecutor(max_workers=6, thread_name_prefix="tt-video")
        self._generation = 0

    def close(self) -> None:
        self._generation += 1
        self._executor.shutdown(wait=False, cancel_futures=True)
        self._session.close()

    def _source_url(self, source: dict[str, Any], params: dict[str, str]) -> str:
        base = str(source.get("url", "")).strip().rstrip("?&")
        separator = "&" if "?" in base else "?"
        return base + separator + "&".join(f"{k}={v}" for k, v in params.items())

    def search(self, keyword: str, sources: list[dict[str, Any]], *,
               max_pages: int = 5, timeout_ms: int = 10000,
               filter_adult: bool = True) -> None:
        """异步搜索。每个源独立提交任务，结果通过信号逐个推送。"""
        keyword = keyword.strip()
        if not keyword:
            self.search_finished.emit("", 0)
            return
        self._generation += 1
        generation = self._generation
        cache_key = f"{keyword}|{filter_adult}"
        cached = self._cache.get(cache_key)
        if cached and time.time() - cached[0] < self._cache_ttl:
            merged = self._dedupe(cached[1])
            self.source_results.emit("cache", merged)
            self.search_finished.emit(keyword, len(merged))
            return

        enabled = [s for s in sources if s.get("enabled", True)]
        if not enabled:
            self.search_finished.emit(keyword, 0)
            return
        now = time.time()
        all_results: list[MediaItem] = []
        eligible = []
        for source in enabled:
            state = HealthState.from_row(
                source.get("health", 0), source.get("disabled_until", 0)
            )
            if not is_available(state, now):
                self.source_failed.emit(str(source.get("id", "")), "源已被健康度停用")
            else:
                eligible.append(source)
        if not eligible:
            self.search_finished.emit(keyword, 0)
            return

        # 每个源完成时递减计数，最后一个完成的发 finished，不再依赖私有队列。
        import threading
        counter = {"left": len(eligible)}
        guard = threading.Lock()

        for source in eligible:
            future = self._executor.submit(
                self._search_one, source, keyword, max_pages, timeout_ms, filter_adult,
                generation,
            )
            future.add_done_callback(
                lambda f, s=source: self._on_source_done(
                    f, s, keyword, all_results, generation, counter, guard
                )
            )

    def _on_source_done(self, future: Any, source: dict[str, Any], keyword: str,
                        sink: list[MediaItem], generation: int,
                        counter: dict[str, int], guard: Any) -> None:
        source_key = str(source.get("id", ""))
        try:
            items = future.result()
        except Exception as exc:  # noqa: BLE001 - 单源失败不影响其他源
            self.source_failed.emit(source_key, str(exc))
            state = HealthState.from_row(
                source.get("health", 0), source.get("disabled_until", 0)
            )
            updated = record_failure(state)
            source["health"] = updated.tier
            source["failures"] = updated.failures
            source["disabled_until"] = updated.disabled_until
        else:
            sink.extend(items)
            self.source_results.emit(source_key, list(items))
            self._cache[f"{keyword}|True"] = (time.time(), list(sink))
            success = record_success(
                HealthState.from_row(source.get("health", 0), source.get("disabled_until", 0))
            )
            source["health"] = success.tier
            source["failures"] = success.failures
            source["disabled_until"] = success.disabled_until

        with guard:
            counter["left"] -= 1
            left = counter["left"]
        if left == 0 and generation == self._generation:
            self.search_finished.emit(keyword, len(sink))

    def _search_one(self, source: dict[str, Any], keyword: str, max_pages: int,
                    timeout_ms: int, filter_adult: bool, generation: int) -> list[MediaItem]:
        source_key = str(source.get("id", ""))
        deadline = time.time() + timeout_ms / 1000.0
        items: list[MediaItem] = []
        page = 1
        while page <= max_pages and time.time() < deadline:
            url = self._source_url(source, {
                "ac": "videolist", "wd": keyword, "pg": str(page),
            })
            payload = get_json(self._session, url, timeout=max(1.0, deadline - time.time()))
            page_items = parse_search_list(
                payload, source_key, filter_adult=filter_adult, query=keyword
            )
            items.extend(page_items)
            if page == 1:
                max_pages = min(max_pages, parse_pagecount(payload, 1))
            if not page_items or generation != self._generation:
                break
            page += 1
        return items

    @staticmethod
    def _dedupe(items: list[MediaItem]) -> list[MediaItem]:
        seen: set[str] = set()
        result: list[MediaItem] = []
        for item in items:
            key = f"{item.source}:{item.payload.get('raw_id', item.id)}"
            if key in seen:
                continue
            seen.add(key)
            result.append(item)
        return result

    def detail(self, source: dict[str, Any], item: MediaItem) -> tuple[MediaItem, list[Episode]] | None:
        """同步取详情，失败时回退详情页 HTML。"""
        raw_id = str(item.payload.get("raw_id", ""))
        if not raw_id:
            return None
        url = self._source_url(source, {"ac": "videolist", "ids": raw_id})
        try:
            payload = get_json(self._session, url)
            parsed = parse_detail(payload, item.source)
            if parsed and parsed[1]:
                return parsed
        except Exception:  # noqa: BLE001 - 走 HTML 兜底
            pass
        detail_root = str(source.get("detail", "") or "").strip()
        if detail_root:
            page_url = f"{detail_root.rstrip('/')}/index.php/vod/detail/id/{raw_id}.html"
            try:
                page = get_text(self._session, page_url)
                episodes = parse_detail_page_html(page, page_url, item.id)
                if episodes:
                    return item, episodes
            except Exception:  # noqa: BLE001
                pass
        return None
