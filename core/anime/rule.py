"""番剧规则模型与解析策略（Kazumi 规则格式）。

支持两类规则：
1. XPath 模式：searchList / searchName / searchResult / chapterRoads / chapterResult
2. API 模式：JSONPath 表达式，分集支持 nested 与 delimited 两种格式

纯函数模块，不依赖 Qt，可单独测试。
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urljoin

from core.media.models import Episode, MediaItem, MediaKind

_KEYWORD_RE = re.compile(r"@keyword", re.I)
_SOURCE_RE = re.compile(r"@source", re.I)
_DELIMITED_ROAD_RE = re.compile(r"\$\$\$")


@dataclass
class AnimeRule:
    """一条番剧站点规则。字段与 KazumiRules 保持兼容。"""

    name: str
    api: str = "2"
    base_url: str = ""
    search_url: str = ""
    search_list: str = ""
    search_name: str = ""
    search_result: str = ""
    chapter_roads: str = ""
    chapter_result: str = ""
    search_mode: str = "xpath"
    chapter_mode: str = "xpath"
    use_post: bool = False
    use_webview: bool = False
    use_native_player: bool = False
    headers: dict[str, str] = field(default_factory=dict)
    search_api: dict[str, Any] = field(default_factory=dict)
    chapter_api: dict[str, Any] = field(default_factory=dict)
    raw: dict[str, Any] = field(default_factory=dict)

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> AnimeRule:
        data = dict(data or {})
        headers = data.get("httpHeaders") or data.get("headers") or {}
        return cls(
            name=str(data.get("name", "") or ""),
            api=str(data.get("api", "2") or "2"),
            base_url=str(data.get("baseURL", "") or ""),
            search_url=str(data.get("searchURL", "") or ""),
            search_list=str(data.get("searchList", "") or ""),
            search_name=str(data.get("searchName", "") or ""),
            search_result=str(data.get("searchResult", "") or ""),
            chapter_roads=str(data.get("chapterRoads", "") or ""),
            chapter_result=str(data.get("chapterResult", "") or ""),
            search_mode=str(data.get("searchMode", "xpath") or "xpath"),
            chapter_mode=str(data.get("chapterMode", "xpath") or "xpath"),
            use_post=bool(data.get("usePost", False)),
            use_webview=bool(data.get("useWebview", False)),
            use_native_player=bool(data.get("useNativePlayer", False)),
            headers={str(k): str(v) for k, v in headers.items()} if isinstance(headers, dict) else {},
            search_api=dict(data.get("searchApiConfig") or {}),
            chapter_api=dict(data.get("chapterApiConfig") or {}),
            raw=data,
        )

    def to_dict(self) -> dict[str, Any]:
        result = dict(self.raw)
        result.update({
            "name": self.name, "api": self.api, "baseURL": self.base_url,
            "searchURL": self.search_url, "searchList": self.search_list,
            "searchName": self.search_name, "searchResult": self.search_result,
            "chapterRoads": self.chapter_roads, "chapterResult": self.chapter_result,
            "searchMode": self.search_mode, "chapterMode": self.chapter_mode,
            "usePost": self.use_post, "useWebview": self.use_webview,
            "useNativePlayer": self.use_native_player,
        })
        return result

    def prepare_url(self, template: str, keyword: str) -> str:
        """替换 @keyword / @source 占位符。"""
        value = _KEYWORD_RE.sub(keyword, str(template or ""))
        value = _SOURCE_RE.sub(self.base_url, value)
        return value.strip()

    def search_request(self, keyword: str) -> dict[str, Any]:
        """构造搜索请求参数（GET / POST 表单）。"""
        url = self.prepare_url(self.search_url, keyword)
        if not url:
            config = self.search_api.get("request") or {}
            url = self.prepare_url(str(config.get("url", "")), keyword)
        result: dict[str, Any] = {
            "method": "POST" if self.use_post else "GET",
            "url": url,
            "headers": dict(self.headers),
        }
        if self.use_post:
            result["data"] = {"wd": keyword}
        return result

    def normalize(self, url: str) -> str:
        """相对地址按 baseURL 归一化。"""
        if not url:
            return ""
        if url.lower().startswith(("http://", "https://")):
            return url
        return urljoin(self.base_url, url)
