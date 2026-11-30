"""数据库 schema 5 增量升级与五表 CRUD 验证。"""
from __future__ import annotations

import os
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

# config.settings 在导入时就解析 DATA_DIR / DB_LOCATION_FILE，所以必须在
# 任何项目模块导入前设置隔离目录，否则会误用真实用户的数据库位置指针。
_TMP_DIR = tempfile.mkdtemp(prefix="tt-schema-")
os.environ["MUSICPLAYER_DATA_DIR"] = _TMP_DIR


def main() -> int:
    from config.settings import close_db, get_db, load_config
    from core.database import SCHEMA_VERSION
    from core.media.models import MediaKind, MediaProgress, ProgressStatus

    assert SCHEMA_VERSION == 5
    try:
        tmp = _TMP_DIR
        from config.settings import reload_db_location
        reload_db_location()
        db = get_db()
        db.set_settings({"theme": "mist", "volume": 0.5})
        close_db()

        # 模拟旧库：删除 v5 新表与索引
        con = sqlite3.connect(str(Path(tmp) / "musicplayer.db"))
        for table in ("video_sources", "anime_rules", "media_progress",
                      "media_favorites", "search_history"):
            con.execute(f"DROP TABLE IF EXISTS {table}")
        for index in ("idx_media_progress_media", "idx_media_favorites_kind",
                      "idx_search_history_kind"):
            con.execute(f"DROP INDEX IF EXISTS {index}")
        con.commit()
        con.close()

        db = get_db()
        names = {r[0] for r in db._connection.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        )}
        assert {"video_sources", "anime_rules", "media_progress",
                "media_favorites", "search_history"} <= names
        assert db.get_setting("theme") == "mist"
        assert db.get_setting("volume") == 0.5
        print("schema 4 -> 5 upgrade preserves data: OK")

        db.save_video_source({"id": "s1", "name": "源A", "url": "http://x/api", "enabled": True})
        assert db.load_video_sources()[0]["name"] == "源A"
        db.save_anime_rule({"id": "r1", "name": "233dm", "payload": {"api": "2"}, "enabled": True})
        assert db.load_anime_rules()[0]["payload"]["api"] == "2"
        db.save_media_progress(MediaProgress(
            MediaKind.VIDEO, "m1", "e1", 12000, 60000, ProgressStatus.WATCHING, 1.0
        ))
        assert db.load_media_progress("video", "m1", "e1")["position_ms"] == 12000
        db.save_favorite("anime", "a1", "葬送的芙莉莲", "")
        assert db.is_favorite("anime", "a1")
        db.add_search_history("video", "芙莉莲")
        assert db.list_search_history("video") == ["芙莉莲"]
        print("five-table CRUD: OK")
        print("config keys:", len(load_config()))
        close_db()
    finally:
        shutil.rmtree(_TMP_DIR, ignore_errors=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
