"""搜索优先两态布局验证：搜索态与观看态互斥切换，后台结果不打断观看。"""
from __future__ import annotations

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtWidgets import QApplication  # noqa: E402

from core.media.models import Episode, MediaItem, MediaKind  # noqa: E402
from ui.main_window import MainWindow  # noqa: E402


def _sample(kind: MediaKind) -> MediaItem:
    return MediaItem(id=f"{kind.value}:1", kind=kind, title="测试片名", source="test")


def _episode(item: MediaItem) -> Episode:
    return Episode(id="e1", media_id=item.id, title="第1集", url="https://example.com/1.m3u8")


def main() -> int:
    app = QApplication.instance() or QApplication([])
    window = MainWindow()
    window.show()
    app.processEvents()

    for mode, view, kind in (
        ("video", window.video_view, MediaKind.VIDEO),
        ("anime", window.anime_view, MediaKind.ANIME),
    ):
        window.mode_switch.set_mode(mode, emit=True)
        app.processEvents()

        # 默认：搜索态，无播放器/播放条
        assert view.stack.currentIndex() == 0
        assert not view.player_bar.isVisible()
        assert not view.back_button.isVisible()
        assert view.hero.isVisible()
        print(mode, "default search state: OK")

        item = _sample(kind)
        episode = _episode(item)

        # 搜索出结果：引导让位给结果列表
        view.show_results([item])
        app.processEvents()
        assert not view.hero.isVisible()
        assert view.result_list.isVisible()
        assert view.result_list.count() == 1
        print(mode, "results shown: OK")

        # 选片：进入观看态，播放器与播放条出现
        if kind == MediaKind.VIDEO:
            view.show_episodes(item, [episode])
        else:
            view.show_anime(item, [episode])
        app.processEvents()
        assert view.stack.currentIndex() == 1
        assert view.player_bar.isVisible()
        assert view.back_button.isVisible()
        assert view.is_watching()
        print(mode, "watch state: OK")

        # 后台其他源的结果回来，不能把用户踢回搜索页
        view.show_results([item, _sample(kind)])
        app.processEvents()
        assert view.stack.currentIndex() == 1, "后台结果打断了观看"
        print(mode, "background results do not interrupt: OK")

        # 返回搜索
        view.back_to_search()
        app.processEvents()
        assert view.stack.currentIndex() == 0
        assert not view.player_bar.isVisible()
        assert not view.is_watching()
        print(mode, "back to search: OK")

    print("search-watch regression PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
