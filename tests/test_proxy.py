"""P2 网络基座验证：用本地假服务器测代理重写、分片转发、SSRF 与断连容错。"""
from __future__ import annotations

import io
import os
import socket
import sys
import threading
import time
from contextlib import redirect_stderr
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import quote, urlparse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from core.net.proxy import LocalProxy, _client_gone  # noqa: E402
from core.net.ssrf import UnsafeUrlError  # noqa: E402
from core.net.http import make_session, request  # noqa: E402

_CLIENT_GONE_ERRORS = (
    ConnectionAbortedError, ConnectionResetError, BrokenPipeError,
)


class FakeSource(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):  # noqa: N802
        if self.path.startswith("/hls/index.m3u8"):
            body = (
                "#EXTM3U\n#EXT-X-VERSION:3\n"
                "#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n"
                "#EXT-X-MAP:URI=\"init.mp4\"\n"
                "#EXTINF:4.0,\nseg1.ts\n"
                "#EXTINF:4.0,\n../hls/seg2.ts\n"
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/vnd.apple.mpegurl")
        elif "seg" in self.path or self.path.endswith(("key.bin", "init.mp4")):
            body = b"MEDIA-" + self.path.encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Accept-Ranges", "bytes")
        else:
            body = b'{"code":1}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def handle_one_request(self):
        # 客户端提前断开时 write 会抛 ConnectionAborted，测试源站同样要静默容忍。
        try:
            super().handle_one_request()
        except _CLIENT_GONE_ERRORS:
            self.close_connection = True


class FakeEdge(BaseHTTPRequestHandler):
    """模拟采集站的 CDN 边缘：http 入口 302 到写死 127.0.0.1 的 m3u8。

    真实站点会按协议把播放地址拼成 ``http://127.0.0.1:port/.../x.m3u8``，
    requests 会把这个明文地址原样带回。代理若在 SSRF 校验里拒绝它，
    Web 层拿到 502，画面就只剩一块黑屏。
    """

    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):  # noqa: N802
        if self.path.startswith("/go"):
            inner = urlparse(self.path).query.split("=", 1)[-1]
            self.send_response(302)
            self.send_header("Location", inner)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = b"#EXTM3U\n#EXTINF:4.0,\nseg1.ts\n"
        self.send_response(200)
        self.send_header("Content-Type", "application/vnd.apple.mpegurl")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def handle_one_request(self):
        try:
            super().handle_one_request()
        except _CLIENT_GONE_ERRORS:
            self.close_connection = True


def test_client_gone_classifier() -> None:
    abort = ConnectionAbortedError(10053, "你的主机中的软件中止了一个已建立的连接。")
    assert _client_gone(abort), "WinError 10053 必须被识别为客户端断连"
    assert _client_gone(BrokenPipeError())
    assert _client_gone(ConnectionResetError())
    plain = OSError(2, "No such file")
    plain.winerror = None
    assert not _client_gone(plain), "普通 OSError 不能被当成断连吞掉"
    assert not _client_gone(ValueError("bad json"))
    print("client gone classifier: OK")


def _abort_midway(port: int, target: str) -> None:
    sock = socket.create_connection(("127.0.0.1", port), timeout=5)
    sock.sendall(
        f"GET /proxy?url={quote(target, safe='')} HTTP/1.1\r\n"
        f"Host: 127.0.0.1\r\n\r\n".encode()
    )
    sock.close()


def test_self_loop_and_redirect(proxy: LocalProxy, base: str) -> None:
    """http 上游 302 到本代理地址时，仍要能取回真正的 m3u8。

    这是 V10 采集站的常态：站内地址是 http，跳转后拼出的播放地址却写死
    127.0.0.1。代理在 SSRF 处拒绝它，播放器只会拿到 502 和一块黑屏。
    """
    session = make_session(timeout=8)
    edge = ThreadingHTTPServer(("127.0.0.1", 0), FakeEdge)
    threading.Thread(target=edge.serve_forever, daemon=True).start()
    edge_base = f"http://127.0.0.1:{edge.server_port}"
    proxy._server.upstream_base = edge_base  # type: ignore[union-attr]
    inner = f"{edge_base}/hls/index.m3u8"
    entry_url = f"{edge_base}/go?to={quote(inner, safe='')}"
    try:
        r = request(session, "GET", proxy.proxy_url(entry_url), validate=False)
        assert r.status_code == 200, r.status_code
        assert "#EXTM3U" in r.text, r.text
        assert "seg1.ts" in r.text
        print("same-origin redirect unwrapped: OK")
    finally:
        edge.shutdown()
        edge.server_close()
        session.close()

    # 本代理不回连别人：端口对不上必须直接拒绝，避免变成任意本地端口跳板。
    other = ThreadingHTTPServer(("127.0.0.1", 0), FakeEdge)
    threading.Thread(target=other.serve_forever, daemon=True).start()
    try:
        target = f"http://127.0.0.1:{other.server_port}/hls/index.m3u8"
        r = request(make_session(timeout=8), "GET", proxy.proxy_url(target), validate=False)
        assert r.status_code == 502, r.status_code
        assert "回连" in r.text, r.text
        print("local relay port guard: OK")
    finally:
        other.shutdown()
        other.server_close()


def main() -> int:
    test_client_gone_classifier()

    fake = ThreadingHTTPServer(("127.0.0.1", 0), FakeSource)
    threading.Thread(target=fake.serve_forever, daemon=True).start()
    fake_base = f"http://127.0.0.1:{fake.server_port}"

    proxy = LocalProxy(allow_local=True)
    base = proxy.start()
    # 假源站也在 127.0.0.1：把测试代理的上游根指过去，回连判定才会把
    # 「127.0.0.1:代理端口」当套娃入口、把「127.0.0.1:源站端口」当真实上游。
    proxy._server.upstream_base = fake_base  # type: ignore[union-attr]
    print("proxy:", base)

    session = make_session(timeout=5)
    manifest_url = f"{fake_base}/hls/index.m3u8"

    # 1) 通过代理拿 m3u8，确认分片/key/map 都改写成代理地址
    r = request(session, "GET", proxy.proxy_url(manifest_url), validate=False)
    text = r.text
    print("--- rewritten manifest ---")
    print(text.strip())
    assert "#EXTM3U" in text
    assert f"{base}/proxy?url=" in text
    assert text.count(f"{base}/proxy?url=") == 4, "应有 key/map/两段分片共 4 个重写地址"
    print("m3u8 rewrite: OK")

    # 2) 重写后的分片地址能取回真实内容
    seg_line = [ln for ln in text.splitlines() if "seg1.ts" in ln][0]
    r2 = request(session, "GET", seg_line, validate=False)
    assert r2.content == b"MEDIA-/hls/seg1.ts", r2.content
    print("segment fetch: OK")

    # 3) SSRF 拒绝内网目标
    try:
        request(session, "GET", proxy.proxy_url("http://192.168.1.1/x"))
        raise AssertionError("should be blocked")
    except UnsafeUrlError:
        print("SSRF reject: OK")

    # 4) 客户端中途断开（seek / 切集）后不该再有堆栈冒到服务器线程
    captured = io.StringIO()
    with redirect_stderr(captured):
        for _ in range(5):
            _abort_midway(proxy._server.server_port, f"{fake_base}/hls/seg1.ts")  # type: ignore[union-attr]
        time.sleep(0.5)
    noise = captured.getvalue()
    assert "ConnectionAbortedError" not in noise, noise[:800]
    assert "Exception occurred during processing of request" not in noise, noise[:800]
    print("client abort tolerated: OK")

    # 5) 上游 302 指向本代理时，二次跳转要解包而不是 502 黑屏
    test_self_loop_and_redirect(proxy, base)

    proxy.stop()
    fake.shutdown()
    fake.server_close()
    session.close()
    print("proxy regression PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
