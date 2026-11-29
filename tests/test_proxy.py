"""P2 网络基座验证：用本地假服务器测代理重写与 SSRF。"""
from __future__ import annotations

import os
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from core.net.http import make_session, request  # noqa: E402
from core.net.proxy import LocalProxy  # noqa: E402
from core.net.ssrf import UnsafeUrlError, validate_public_url  # noqa: E402


class FakeSource(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_GET(self):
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


def main() -> int:
    fake = ThreadingHTTPServer(("127.0.0.1", 0), FakeSource)
    threading.Thread(target=fake.serve_forever, daemon=True).start()
    fake_base = f"http://127.0.0.1:{fake.server_port}"

    proxy = LocalProxy(allow_local=True)
    base = proxy.start()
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

    proxy.stop()
    fake.shutdown()
    session.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
