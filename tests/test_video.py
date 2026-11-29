"""P3 视频模块验证：本地假 CMS 服务器测并发搜索、超时隔离、详情兜底。"""
from __future__ import annotations

import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtCore import QCoreApplication  # noqa: E402
from PySide6.QtWidgets import QApplication  # noqa: E402

from core.video.cms import (  # noqa: E402
    extract_episodes_from_play_url, extract_m3u8_from_text, parse_detail,
    parse_pagecount, parse_search_list, pick_best_line, relevance,
)
from core.video.service import VideoService  # noqa: E402


class FakeCMS(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    slow = False

    def log_message(self, *args):
        pass

    def do_GET(self):
        q = parse_qs(urlparse(self.path).query)
        ac = q.get("ac", [""])[0]
        wd = q.get("wd", [""])[0]
        pg = q.get("pg", ["1"])[0]
        if ac == "videolist" and "wd" in q:
            if self.slow:
                time.sleep(2)
            if pg == "1":
                payload = {
                    "pagecount": 2,
                    "list": [
                        {"vod_id": "1", "vod_name": f"{wd} 正片", "vod_pic": "",
                         "vod_play_url": "第1集$http://x/1.mp4#第2集$http://x/2.mp4"},
                        {"vod_id": "2", "vod_name": "成人内容", "vod_play_url": ""},
                    ],
                }
            else:
                payload = {
                    "pagecount": 2,
                    "list": [
                        {"vod_id": "3", "vod_name": f"{wd} 第2页", "vod_play_url": ""},
                    ],
                }
        elif ac == "videolist" and "ids" in q:
            payload = {"list": [{
                "vod_id": q["ids"][0], "vod_name": "详情片",
                "vod_play_from": "线路1$$$线路2",
                "vod_play_url": "第1集$http://x/a.mp4#第2集$http://x/b.mp4$$$"
                                "第1集$http://x/a.m3u8#第2集$http://x/b.m3u8",
            }]}
        else:
            payload = {"list": None}
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def test_cms_pure():
    assert relevance("葬送的芙莉莲", "葬送的芙莉莲") == 3
    assert relevance("芙莉莲", "葬送的芙莉莲") == 1
    assert parse_pagecount({"list": None, "pagecount": None}) == 1
    payload = {"list": [
        {"vod_id": "1", "vod_name": "葬送的芙莉莲", "vod_play_url": ""},
        {"vod_id": "2", "vod_name": "成人福利", "vod_play_url": ""},
        {"vod_id": "3", "vod_name": "无关内容", "vod_play_url": ""},
    ]}
    items = parse_search_list(payload, "s1", query="芙莉莲")
    assert [i.title for i in items] == ["葬送的芙莉莲"], [i.title for i in items]
    play = ("第1集$http://x/a.mp4#第2集$http://x/b.mp4$$$"
            "第1集$http://x/a.m3u8#第2集$http://x/b.m3u8")
    _, eps = extract_episodes_from_play_url(play, "s1:1", play_from="线路1$$$线路2")
    best = pick_best_line(eps)
    assert len(best) == 2 and all(".m3u8" in e.url for e in best)
    parsed = parse_detail({"list": [{
        "vod_id": "1", "vod_name": "详情片", "vod_play_from": "线路1$$$线路2",
        "vod_play_url": play,
    }]}, "s1")
    assert parsed is not None and len(parsed[1]) == 2
    assert extract_m3u8_from_text(r'{"url":"https://x/v.m3u8"}') == "https://x/v.m3u8"
    print("CMS pure functions: OK")


def main() -> int:
    test_cms_pure()
    app = QApplication.instance() or QApplication([])

    fast = ThreadingHTTPServer(("127.0.0.1", 0), FakeCMS)
    slow = ThreadingHTTPServer(("127.0.0.1", 0), FakeCMS)
    FakeCMS.slow = False
    threading.Thread(target=fast.serve_forever, daemon=True).start()
    # slow 服务器用 subclass 避免全局标志影响 fast
    class SlowCMS(FakeCMS):
        slow = True
    slow = ThreadingHTTPServer(("127.0.0.1", 0), SlowCMS)
    threading.Thread(target=slow.serve_forever, daemon=True).start()

    sources = [
        {"id": "fast", "url": f"http://127.0.0.1:{fast.server_port}/api.php", "enabled": True},
        {"id": "slow", "url": f"http://127.0.0.1:{slow.server_port}/api.php", "enabled": True},
    ]
    service = VideoService()
    results: dict[str, list] = {}
    finished: list[int] = []
    failed: list[str] = []
    service.source_results.connect(lambda k, v: results.setdefault(k, []).extend(v))
    service.search_finished.connect(lambda k, n: finished.append(n))
    service.source_failed.connect(lambda k, m: failed.append(k))

    # 网络请求走 SSRF：本地源需要放行。测试里直接 patch 会话的校验开关。
    import core.net.http as http_mod
    original_request = http_mod.request
    def local_request(session, method, url, **kwargs):
        kwargs.setdefault("validate", False)
        return original_request(session, method, url, **kwargs)
    http_mod.request = local_request
    import core.video.service as svc_mod
    svc_mod.get_json = lambda session, url, **kw: http_mod.get_json(session, url, validate=False, **kw)

    service.search("芙莉莲", sources, max_pages=2, timeout_ms=600)
    deadline = time.time() + 6
    while not finished and time.time() < deadline:
        app.processEvents()
        time.sleep(0.02)
    print("results:", {k: [i.title for i in v] for k, v in results.items()})
    print("failed:", failed, "finished:", finished)
    assert "fast" in results, "快源必须返回结果"
    assert "slow" in failed, "慢源必须超时失败"
    assert finished, "必须发出完成信号"
    print("multi-source concurrency + timeout isolation: OK")

    service.close()
    fast.shutdown()
    slow.shutdown()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
