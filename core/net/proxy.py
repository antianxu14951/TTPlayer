"""本地 HTTP 代理：解决媒体请求的 CORS / Referer / m3u8 相对地址问题。

只监听 127.0.0.1 的随机端口。所有目标 URL 在转发前经过 SSRF 校验，
重定向后的最终地址会再次校验，防止公网源跳转到内网。
m3u8 文本会被重写：分片、key、map 全部改写成走本代理的地址。
"""
from __future__ import annotations

import io
import ipaddress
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


# 播放器 seek / 切集 / 关闭 hls 时会主动断开正在下载的分片连接。
# 此时写 socket 必然失败，属于正常现象，不是业务错误，不能再往上抛。
_CLIENT_GONE = (
    ConnectionAbortedError, ConnectionResetError, BrokenPipeError, ConnectionError,
)
# Windows 断连错误码：10053 主机中止连接，10054 对端重置，10058 发送超时。
_CLIENT_GONE_WINERRORS = {10053, 10054, 10058}


def _client_gone(exc: BaseException) -> bool:
    """区分「客户端主动走了」与「我们自己的逻辑错误」。"""
    if isinstance(exc, _CLIENT_GONE):
        return True
    if isinstance(exc, OSError):
        return getattr(exc, "winerror", None) in _CLIENT_GONE_WINERRORS
    return False


# 本机 / 内网主机的判定。明文 http 的 m3u8 地址若指向 127.0.0.1、局域网
# 或 0.0.0.0，那是「我们自己的代理」，不是采集站给的公网地址。
_PRIVATE_NETS = tuple(
    ipaddress.ip_network(cidr)
    for cidr in ("127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12",
                 "192.168.0.0/16", "169.254.0.0/16", "0.0.0.0/8", "::1/128")
)


def _is_local_host(host: str) -> bool:
    """主机名是否指向本机 / 内网。"""
    if not host:
        return False
    name = host.strip("[]").lower()
    if name in ("localhost", "localhost.localdomain", "ip6-localhost"):
        return True
    try:
        address = ipaddress.ip_address(name)
    except ValueError:
        return False
    if address.is_loopback or address.is_private or address.is_link_local:
        return True
    return any(address in net for net in _PRIVATE_NETS if net.version == address.version)


class ProxyError(Exception):
    """代理层错误：上游不可达、地址不安全等。"""


class _SilentWriter(io.RawIOBase):
    """客户端已断开后的空写出目标，丢弃所有写入。

    继承 ``io.RawIOBase`` 是为了自带 ``closed`` / ``close`` / ``flush``
    等接口：socketserver 收尾时会访问并调用它们，缺任何一个都会在
    ``finish()`` 里抛异常，把断连噪音又打回控制台。
    """

    def writable(self) -> bool:
        return True

    def write(self, data: bytes) -> int:  # type: ignore[override]
        return len(data)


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
            # 客户端已经断开（seek / 切集 / 关播放器）时不再回写，否则
            # 会在 end_headers 上再抛一次，冒成 ThreadingHTTPServer 的堆栈。
            if _client_gone(exc):
                return
            self._send_error(502, str(exc))

    def do_HEAD(self) -> None:  # noqa: N802
        try:
            self._handle(head_only=True)
        except Exception as exc:  # noqa: BLE001
            if _client_gone(exc):
                return
            self._send_error(502, str(exc))

    def _target_url(self) -> str:
        parsed = urlparse(self.path)

    def _target_url(self) -> str:
        parsed = urlparse(self.path)
        if parsed.path not in ("/proxy", "/"):
            raise ProxyError("未知路径: " + str(self.path))
        values = parse_qs(parsed.query).get("url", [])
        if not values:
            raise ProxyError("缺少 url 参数")
        return values[0]

    def _handle(self, *, head_only: bool = False) -> None:
        allow_local = bool(getattr(self.server, "allow_local", False))  # type: ignore[attr-defined]
        raw_target = self._target_url()
        # 采集站的明文 http 地址会被上游强制跳转到自己的 https 站，播完就是
        # 一个指向 127.0.0.1 的 m3u8。这不是 SSRF，而是我们自己的代理入口，
        # 必须先在套娃处放行，否则整条播放链会在 SSRF 校验上直接断掉。
        # 真实源站就是 127.0.0.1 的情况（本地假服务器）直接转发给上游，不绕路。
        parts = urlparse(raw_target)
        if _is_local_host(parts.hostname or "") and not self._is_upstream_local(parts):
            self._relay_local(raw_target, head_only=head_only)
            return
        target = validate_public_url(raw_target, allow_local=allow_local)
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
            # 客户端可能已经在下载途中掐断连接（seek / 切集 / 关播放器）。
            # 这里主动探测一次：已断就换成静默写出目标并标记连接不可复用，
            # 避免 socketserver 收尾时 flush 再抛 ConnectionAbortedError。
            self._forget_client_if_gone()

    def _is_upstream_local(self, parts: Any) -> bool:
        """目标是否属于「测试假源站」，而不是本代理自己的套娃入口。

        ``allow_local`` 打开时，上游根指向 127.0.0.1 只是测试用假源站，
        不该被当成再来一轮代理。判定只认**端口**：假源站端口与本代理
        端口不同，而真正套娃的回连地址一定是本代理自己的端口。
        """
        if not getattr(self.server, "allow_local", False):  # type: ignore[attr-defined]
            return False
        upstream = getattr(self.server, "upstream_base", "") or ""  # type: ignore[attr-defined]
        root = urlparse(upstream)
        if not root.hostname or not root.port:
            return False
        # 测试环境里假源站与代理同在回环地址上：只有端口对得上才算「假源站」，
        # 端口对不上就是本代理自己的套娃入口。生产环境 upstream_base 为空，
        # 这一层直接不生效，回环目标一律回连本机端口。
        if not _is_local_host(root.hostname):
            return False
        return parts.port == root.port

    def _relay_local(self, inner: str, *, head_only: bool = False) -> None:
        """本地 m3u8 里已经写成本代理的地址：直接回本机，不再做 SSRF 校验。

        只允许回连本代理自己的端口。``allow_local`` 是测试开关，不参与
        这里的放行判定，避免测试配置顺带把线上 SSRF 门也打开。
        """
        parts = urlparse(inner)
        if not parts.hostname or not parts.port or parts.port != self.server.server_port:
            raise ProxyError(f"拒绝回连非本代理地址：{parts.hostname}:{parts.port}")
        if parts.path not in ("/proxy", "/"):
            raise ProxyError("拒绝回连非代理路径")
        try:
            upstream = self.server.session.get(  # type: ignore[attr-defined]
                inner, headers={"User-Agent": USER_AGENT}, stream=True,
                timeout=(10, 30), allow_redirects=False, verify=True,
            )
        except Exception as exc:  # noqa: BLE001
            raise ProxyError(f"回连本代理失败：{exc}") from exc
        try:
            self.send_response(upstream.status_code, upstream.reason or "")
            content_type = upstream.headers.get("Content-Type")
            self.send_header("Content-Type", content_type or "application/octet-stream")
            declared = upstream.headers.get("Content-Length")
            if declared:
                self.send_header("Content-Length", declared)
            self.send_header("Accept-Ranges", upstream.headers.get("Accept-Ranges", "bytes"))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Connection", "close")
            self.end_headers()
            if not head_only:
                for chunk in upstream.iter_content(chunk_size=64 * 1024):
                    if chunk:
                        self.wfile.write(chunk)
        finally:
            upstream.close()
            self.close_connection = True

    def _forget_client_if_gone(self) -> None:
        """转发结束后探测对端是否仍在线，已断则静默收尾。"""
        sock = getattr(self, "connection", None)
        if sock is None:
            return
        try:
            sock.setblocking(False)
            pending = sock.recv(1)
            sock.setblocking(True)
        except BlockingIOError:
            # 没有待读数据：TCP 层尚未感知关闭，视为存活。
            try:
                sock.setblocking(True)
            except OSError:
                pass
            return
        except OSError:
            pending = b""
        if pending == b"":
            # 收到 EOF 或套接字已失效：后续写入必然失败。
            self.close_connection = True
            self.wfile = _SilentWriter()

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
            # 错误响应也不能复用长连接：分片通道随时可能被播放器掐断。
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            self.close_connection = True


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
        server.upstream_base = server.base_url  # type: ignore[attr-defined]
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