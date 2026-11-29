"""本地 HTTP 代理：解决媒体请求的 CORS / Referer / m3u8 相对地址问题。

只监听 127.0.0.1 的随机端口。所有目标 URL 在转发前经过 SSRF 校验，
重定向后的最终地址会再次校验，防止公网源跳转到内网。
m3u8 文本会被重写：分片、key、map 全部改写成走本代理的地址。
"""
from __future__ import annotations

import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import parse_qs, quote, urlencode, urljoin, urlparse

from core.net.http import USER_AGENT, make_session
from core.net.ssrf import UnsafeUrlError, validate_public_url

_KEY_URI_RE = re.compile(r'(URI=")([^"]+)(")')
_MAP_URI_RE = _KEY_URI_RE

# 响应头中允许透传给播放器的部分。Content-Length 由实际转发内容决定，
# 这里显式透传是为了让 Range 请求返回正确的 206 语义。
_PASSTHROUGH_HEADERS = (
    "Content-Type", "Accept-Ranges", "Content-Range", "Cache-Control",
    "ETag", "Last-Modified", "Expires",
)


class ProxyError(Exception):
    """代理处理失败。"""


class _ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "TTProxy/1.0"

    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: A003
        # 默认会打印到 stderr，播放时每分片一条，噪音很大。
        return

    def do_GET(self) -> None:  # noqa: N802
        try:
            self._handle()
        except Exception as exc:  # noqa: BLE001 - 代理线程不能崩
            self._send_error(502, str(exc))

    def do_HEAD(self) -> None:  # noqa: N802
        try:
            self._handle(head_only=True)
        except Exception as exc:  # noqa: BLE001
            self._send_error(502, str(exc))

    def _target_url(self) -> str:
        parsed = urlparse(self.path)
        if parsed.path not in ("/proxy", "/"):
            raise ProxyError("未知路径")
        values = parse_qs(parsed.query).get("url", [])
        if not values:
            raise ProxyError("缺少 url 参数")
        return values[0]

    def _handle(self, *, head_only: bool = False) -> None:
        allow_local = bool(getattr(self.server, "allow_local", False))  # type: ignore[attr-defined]
        target = validate_public_url(self._target_url(), allow_local=allow_local)
        forward_headers: dict[str, str] = {}
        for name in ("Range", "Referer", "Origin", "Accept"):
            value = self.headers.get(name)
            if value:
                forward_headers[name] = value
        if not forward_headers.get("Referer"):
            parts = urlparse(target)
            forward_headers["Referer"] = f"{parts.scheme}://{parts.netloc}/"
        forward_headers.setdefault("User-Agent", USER_AGENT)

        session = self.server.session  # type: ignore[attr-defined]
        try:
            upstream = session.get(
                target, headers=forward_headers, stream=True, timeout=(10, 30),
                allow_redirects=True,
            )
        except Exception as exc:  # noqa: BLE001
            raise ProxyError(f"上游请求失败：{exc}") from exc

        final_url = upstream.url
        # 重定向目标必须再次校验，否则公网源可以跳转到 127.0.0.1。
        try:
            validate_public_url(final_url, allow_local=allow_local)
        except UnsafeUrlError as exc:
            upstream.close()
            raise ProxyError(f"上游重定向到不安全地址：{exc}") from exc

        content_type = upstream.headers.get("Content-Type", "")
        is_manifest = "mpegurl" in content_type.lower() or final_url.lower().split("?")[0].endswith(".m3u8")
        try:
            if is_manifest and not head_only:
                body = self._rewrite_manifest(upstream.text, final_url)
                headers = self._response_headers(upstream, len(body.encode("utf-8")))
                self._send(200, headers, body)
            else:
                status = upstream.status_code
                declared = upstream.headers.get("Content-Length")
                headers = self._response_headers(upstream, int(declared) if declared else None)
                self.send_response(status, upstream.reason or "")
                for key, value in headers.items():
                    self.send_header(key, value)
                self.end_headers()
                if not head_only:
                    for chunk in upstream.iter_content(chunk_size=64 * 1024):
                        if chunk:
                            self.wfile.write(chunk)
        finally:
            upstream.close()

    def _response_headers(self, upstream: Any, length: int | None = None) -> dict[str, str]:
        result: dict[str, str] = {}
        for key in _PASSTHROUGH_HEADERS:
            value = upstream.headers.get(key)
            if value and not (key == "Content-Length" and length is None):
                result[key] = value
        if length is not None:
            result["Content-Length"] = str(length)
        result.setdefault("Content-Type", "application/octet-stream")
        result["Access-Control-Allow-Origin"] = "*"
        result["Cache-Control"] = result.get("Cache-Control", "no-cache")
        return result

    def _rewrite_manifest(self, text: str, final_url: str) -> str:
        base = self.server.base_url  # type: ignore[attr-defined]
        lines: list[str] = []
        for raw in text.splitlines():
            line = raw.strip()
            if not line:
                lines.append(raw)
                continue
            if line.startswith("#EXT-X-KEY:") or line.startswith("#EXT-X-MAP:"):
                def replace(match: re.Match[str]) -> str:
                    absolute = urljoin(final_url, match.group(2))
                    return match.group(1) + self._proxy_url(base, absolute) + match.group(3)
                lines.append(_KEY_URI_RE.sub(replace, raw))
            elif line.startswith("#"):
                lines.append(raw)
            else:
                absolute = urljoin(final_url, line)
                lines.append(self._proxy_url(base, absolute))
        return "\n".join(lines) + "\n"

    @staticmethod
    def _proxy_url(base: str, target: str) -> str:
        return f"{base}/proxy?url={quote(target, safe='')}"

    def _send(self, status: int, headers: dict[str, str], body: str) -> None:
        data = body.encode("utf-8")
        self.send_response(status)
        for key, value in headers.items():
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def _send_error(self, status: int, message: str) -> None:
        body = message.encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass


class LocalProxy:
    """在后台线程运行的本地代理。"""

    def __init__(self, timeout: float = 30.0, *, allow_local: bool = False) -> None:
        self._server: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None
        self._session = make_session(timeout=timeout, retries=1, verify_ssl=True)
        # 仅用于本地测试：生产环境必须保持 False，防止 SSRF。
        self._allow_local = allow_local

    def start(self) -> str:
        if self._server is not None:
            return self.base_url
        server = ThreadingHTTPServer(("127.0.0.1", 0), _ProxyHandler)
        server.daemon_threads = True
        server.session = self._session  # type: ignore[attr-defined]
        server.allow_local = self._allow_local  # type: ignore[attr-defined]
        server.base_url = ""  # type: ignore[attr-defined]
        server.base_url = f"http://127.0.0.1:{server.server_port}"  # type: ignore[attr-defined]
        thread = threading.Thread(target=server.serve_forever, name="tt-proxy", daemon=True)
        thread.start()
        self._server = server
        self._thread = thread
        return self.base_url

    @property
    def base_url(self) -> str:
        if self._server is None:
            return ""
        return str(self._server.base_url)  # type: ignore[attr-defined]

    def proxy_url(self, target: str) -> str:
        """把目标地址包装成本地代理地址。"""
        return f"{self.base_url}/proxy?{urlencode({'url': target})}"

    def stop(self) -> None:
        if self._server is not None:
            self._server.shutdown()
            self._server.server_close()
        self._server = None
        self._thread = None
        self._session.close()
