"""分集页 -> 真实播放地址解析（三级策略）。

1. Python 直接抓分集页，正则提取 m3u8 / mp4 / 播放器配置 / iframe。
2. 失败时由隐藏 WebEngine 页注入 JS hook（见 ui/player/resolver_page.py）。
3. 都不行则返回空，UI 给出明确错误。

本模块只实现第 1 级和第 3 级；第 2 级通过回调接口注入，
避免 core 层依赖 Qt WebEngine。
"""
from __future__ import annotations

import html
import re
from typing import Any, Callable
from urllib.parse import urljoin, urlparse

from core.net.http import get_text, make_session

_M3U8_RE = re.compile(r"(?:https?:)?//[^\s\"'<>]+?\.m3u8[^\s\"'<>*]*", re.I)
_MP4_RE = re.compile(r"(?:https?:)?//[^\s\"'<>]+?\.mp4[^\s\"'<>*]*", re.I)
_IFRAME_RE = re.compile(r"<iframe[^>]+src=[\"']([^\"']+)[\"']", re.I)
_JSON_URL_RE = re.compile(r"[\"'](?:url|src|video|play_url)[\"']\s*:\s*[\"']([^\"']+)[\"']", re.I)
_AD_DOMAINS = ("ad.", "ads.", "track.", "analytics.", "stat.", "goto.")


def _normalize(url: str, base: str) -> str:
    value = html.unescape(url).replace("\\/", "/").strip()
    if value.startswith("//"):
        value = "https:" + value
    if not value.lower().startswith("http"):
        value = urljoin(base, value)
    return value


def _is_ad(url: str) -> bool:
    host = urlparse(url).netloc.lower()
    return any(marker in host for marker in _AD_DOMAINS)


def extract_from_html(page: str, page_url: str) -> list[str]:
    """从分集页 HTML / JS 中提取候选媒体地址。"""
    text = html.unescape(str(page or "")).replace("\\/", "/")
    candidates: list[str] = []
    for pattern in (_M3U8_RE, _MP4_RE, _JSON_URL_RE):
        for match in pattern.findall(text):
            url = _normalize(str(match), page_url)
            if _is_ad(url):
                continue
            if url not in candidates:
                candidates.append(url)
    # m3u8 优先，mp4 次之
    candidates.sort(key=lambda u: 0 if ".m3u8" in u.lower() else 1)
    return candidates


def resolve(episode_url: str, *, referer: str = "",
            webview_fallback: Callable[[str], list[str]] | None = None,
            timeout: float = 10.0) -> dict[str, Any]:
    """解析一个分集地址。

    返回 ``{"url": str, "headers": dict, "method": str}``；
    失败返回 ``{"url": "", "headers": {}, "method": ""}``。
    """
    if not episode_url:
        return {"url": "", "headers": {}, "method": ""}
    headers = {"Referer": referer or episode_url}
    session = make_session(timeout=timeout, retries=1)
    try:
        page = get_text(session, episode_url, headers=headers)
    except Exception:  # noqa: BLE001 - 页面抓取失败走兜底
        page = ""
    finally:
        session.close()

    candidates = extract_from_html(page, episode_url)
    if candidates:
        return {"url": candidates[0], "headers": headers, "method": "python"}

    # 页面本身可能就是媒体地址
    if ".m3u8" in episode_url.lower() or ".mp4" in episode_url.lower():
        return {"url": episode_url, "headers": headers, "method": "direct"}

    if webview_fallback is not None:
        try:
            hooked = webview_fallback(episode_url)
        except Exception:  # noqa: BLE001
            hooked = []
        for url in hooked:
            if url and not _is_ad(url):
                return {"url": url, "headers": headers, "method": "webview"}

    return {"url": "", "headers": headers, "method": ""}


def build_player_headers(url: str, referer: str) -> dict[str, str]:
    """给播放器用的请求头。跨域 m3u8 通常需要 Referer 和 UA。"""
    return {
        "Referer": referer or url,
        "Origin": urlparse(referer or url).scheme + "://" + urlparse(referer or url).netloc,
    }
