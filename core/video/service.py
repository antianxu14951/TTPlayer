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
        # 一份 LibreTV 订阅可展开几十个源；并发太小会让整轮搜索拖到分钟级。
        self._executor = ThreadPoolExecutor(max_workers=16, thread_name_prefix="tt-video")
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
        # 缓存键必须包含本次源集合：导入新订阅后不能命中旧结果（对齐 LibreTV）。
        cache_key = self._cache_key(keyword, sources, filter_adult)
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
                    f, s, keyword, all_results, generation, counter, guard, cache_key
                )
            )

    def _on_source_done(self, future: Any, source: dict[str, Any], keyword: str,
                        sink: list[MediaItem], generation: int,
                        counter: dict[str, int], guard: Any, cache_key: str) -> None:
        source_key = str(source.get("id", ""))
        stale = generation != self._generation
        try:
            items = future.result()
        except Exception as exc:  # noqa: BLE001 - 单源失败不影响其他源
            if not stale:
                self.source_failed.emit(source_key, str(exc))
                state = HealthState.from_row(
                    source.get("health", 0), source.get("disabled_until", 0)
                )
                updated = record_failure(state)
                source["health"] = updated.tier
                source["failures"] = updated.failures
                source["disabled_until"] = updated.disabled_until
        else:
            if not stale:
                sink.extend(items)
                self.source_results.emit(source_key, list(items))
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
            # 只在整轮结束时写缓存，避免把「前几个源的部分结果」缓存下来。
            self._cache[cache_key] = (time.time(), list(sink))
            self.search_finished.emit(keyword, len(sink))

    @staticmethod
    def _cache_key(keyword: str, sources: list[dict[str, Any]], filter_adult: bool) -> str:
        urls = sorted(str(s.get("url", "")).rstrip("/") for s in sources)
        return f"{keyword}|{int(filter_adult)}|" + "|".join(urls)

    def _search_one(self, source: dict[str, Any], keyword: str, max_pages: int,
                    timeout_ms: int, filter_adult: bool, generation: int) -> list[MediaItem]:
        """单源搜索：先取首页读 pagecount，再并行抓剩余页。

        整源受 ``timeout_ms`` 死线约束，单页失败只丢该页；与 LibreTV 的
        ``searchSource`` 行为一致，慢源不会拖住已经返回结果的源。
        """
        source_key = str(source.get("id", ""))
        deadline = time.time() + timeout_ms / 1000.0

        def fetch_page(page: int) -> Any:
            remaining = deadline - time.time()
            if remaining <= 0:
                raise TimeoutError("源搜索超时")
            url = self._source_url(source, {
                "ac": "videolist", "wd": keyword, "pg": str(page),
            })
            return get_json(self._session, url, timeout=max(0.1, remaining))

        def parse(payload: Any) -> list[MediaItem]:
            return parse_search_list(
                payload, source_key, filter_adult=filter_adult, query=keyword
            )

        # 首页失败 = 整源失败，交给 _on_source_done 记健康度；后续页失败才丢弃。
        first = fetch_page(1)
        items = parse(first)
        if generation != self._generation:
            return items
        page_count = min(max_pages, max(1, parse_pagecount(first, 1)))
        if page_count <= 1:
            return items

        # 页间并行：用独立的小池，避免占满外层源级线程池造成死锁。
        pages = list(range(2, page_count + 1))
        with ThreadPoolExecutor(max_workers=min(len(pages), 5),
                                thread_name_prefix="tt-video-page") as pool:
            futures = {pool.submit(fetch_page, page): page for page in pages}
            for future in as_completed(futures, timeout=max(0.1, deadline - time.time())):
                if generation != self._generation:
                    break
                try:
                    items.extend(parse(future.result()))
                except Exception:  # noqa: BLE001 - 丢掉失败的单页
                    continue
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
