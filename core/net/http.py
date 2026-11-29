"""统一 HTTP 会话：Chrome UA、超时、重试、Referer / Range 转发。

所有采集站与番剧规则请求都走这里，避免每个模块各写一套 requests 参数。
"""
from __future__ import annotations

import time
from typing import Any

import requests
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

from core.net.ssrf import UnsafeUrlError, validate_public_url

USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)


def make_session(*, timeout: float = 10.0, retries: int = 2,
                 verify_ssl: bool = True) -> requests.Session:
    """创建一个配置好的 Session。调用方负责在结束时 close()。"""
    session = requests.Session()
    retry = Retry(
        total=retries,
        connect=retries,
        read=retries,
        status=retries,
        backoff_factor=0.3,
        status_forcelist=(429, 500, 502, 503, 504),
        allowed_methods=frozenset(["GET", "POST"]),
        raise_on_status=False,
    )
    adapter = HTTPAdapter(max_retries=retry, pool_connections=16, pool_maxsize=32)
    session.mount("http://", adapter)
    session.mount("https://", adapter)
    session.headers.update({
        "User-Agent": USER_AGENT,
        "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
    })
    session.verify = verify_ssl
    session.request_timeout = timeout  # type: ignore[attr-defined]
    return session


def request(session: requests.Session, method: str, url: str, *,
            params: dict[str, Any] | None = None,
            headers: dict[str, str] | None = None,
            data: dict[str, Any] | None = None,
            json_body: Any = None,
            timeout: float | None = None,
            allow_local: bool = False,
            validate: bool = True,
            **kwargs: Any) -> requests.Response:
    """发一个经过 SSRF 校验的请求。

    ``validate=False`` 仅用于本地测试服务器；生产调用不得关闭。
    """
    if validate:
        url = validate_public_url(url, allow_local=allow_local)
    effective_timeout = timeout or getattr(session, "request_timeout", 10.0)
    return session.request(
        method.upper(), url, params=params, headers=headers, data=data,
        json=json_body, timeout=effective_timeout, **kwargs
    )


def get_text(session: requests.Session, url: str, **kwargs: Any) -> str:
    """取回文本响应，自动按响应声明的编码解码。"""
    response = request(session, "GET", url, **kwargs)
    response.raise_for_status()
    if not response.encoding or response.encoding.lower() == "iso-8859-1":
        response.encoding = response.apparent_encoding or "utf-8"
    return response.text


def get_json(session: requests.Session, url: str, **kwargs: Any) -> Any:
    response = request(session, "GET", url, **kwargs)
    response.raise_for_status()
    return response.json()


def safe_referer(url: str) -> str:
    """从完整 URL 取 origin，用作 Referer。"""
    from urllib.parse import urlparse

    parts = urlparse(url)
    return f"{parts.scheme}://{parts.netloc}/"


__all__ = [
    "USER_AGENT", "UnsafeUrlError", "make_session", "request",
    "get_text", "get_json", "safe_referer",
]
