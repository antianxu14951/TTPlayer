"""sources/video 聚合源订阅解析与同步回归测试。"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))


def main() -> int:
    with tempfile.TemporaryDirectory() as tmp:
        os.environ["MUSICPLAYER_DATA_DIR"] = tmp
        from config.settings import close_db, get_db, reload_db_location
        reload_db_location()

        from core.video import source_bundle as bundle

        folder = Path(tmp) / "sources" / "video"
        folder.mkdir(parents=True)
        bundle.bundle_folders = lambda: [folder]

        assert bundle.normalize_url("https://x.com/api/?") == "https://x.com/api"
        assert bundle.normalize_url("https://x.com/api/#") == "https://x.com/api"
        assert bundle.normalize_url("http://127.0.0.1/api") is None
        assert bundle.normalize_url("ftp://x.com/api") is None

        payload = {
            "name": "测试订阅",
            "version": 2,
            "sources": [
                {"name": "源A", "url": "https://a.example/api.php/provide/vod/"},
                # 同一地址带尾斜杠，必须去重
                {"name": "源A重复", "url": "https://a.example/api.php/provide/vod"},
                {"name": "内网源", "url": "http://192.168.1.1/api.php/provide/vod"},
                {"name": "成人源", "url": "https://adult.example/api", "isAdult": True},
            ],
        }
        path = folder / "subscription.json"
        path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")

        parsed = bundle.parse_bundle_file(path)
        assert len(parsed) == 2, parsed
        assert parsed[0]["name"] == "源A"
        assert parsed[0]["url"] == "https://a.example/api.php/provide/vod"
        assert parsed[1]["is_adult"] is True
        print("bundle parse + dedupe + url filter: OK")

        db = get_db()
        db.save_video_source({
            "id": "manual_1", "name": "手动源", "url": "https://manual.example/api",
            "enabled": True, "is_adult": False,
        })
        total, added, removed = bundle.sync_video_source_bundles()
        assert (total, added, removed) == (2, 2, 0), (total, added, removed)
        rows = {s["id"]: s for s in db.load_video_sources()}
        assert len(rows) == 3
        assert "manual_1" in rows
        assert all(key.startswith("bundle_") for key in rows if key != "manual_1")

        # 健康度不能被重新同步清零
        bundle_id = parsed[0]["id"]
        rows[bundle_id]["health"] = 2
        rows[bundle_id]["failures"] = 1
        db.save_video_source(rows[bundle_id])
        bundle.sync_video_source_bundles()
        rows = {s["id"]: s for s in db.load_video_sources()}
        assert rows[bundle_id]["health"] == 2
        assert rows[bundle_id]["failures"] == 1
        print("bundle sync preserves manual sources + health: OK")

        path.unlink()
        total, added, removed = bundle.sync_video_source_bundles()
        assert (total, added, removed) == (0, 0, 2), (total, added, removed)
        rows = db.load_video_sources()
        assert len(rows) == 1 and rows[0]["id"] == "manual_1"
        print("bundle removal keeps manual sources: OK")
        close_db()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
