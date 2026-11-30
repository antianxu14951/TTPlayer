"""sources 两级目录：音乐音源走 music/，旧平铺目录兼容，视频/动漫不误扫。"""
from __future__ import annotations

import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))


def main() -> int:
    from core import lx_bootstrap as boot

    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / "sources"
        (base / "music").mkdir(parents=True)
        (base / "video").mkdir()
        (base / "anime").mkdir()
        (base / "music" / "new_source.js").write_text("// new", encoding="utf-8")
        (base / "legacy_source.js").write_text("// legacy", encoding="utf-8")
        (base / "video" / "video_config.js").write_text("// not lx", encoding="utf-8")

        original = boot._candidate_folders
        boot._candidate_folders = lambda: boot._script_folders(base)
        try:
            folders = boot.sources_folders()
            assert [p.name for p in folders] == ["music", "sources"], folders
            names = [p.name for p in boot._script_files(folders)]
            assert names == ["legacy_source.js", "new_source.js"], names
            assert "video_config.js" not in names
        finally:
            boot._candidate_folders = original

    print("sources two-level layout: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
