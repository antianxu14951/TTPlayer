"""P6 UI 验证：三模式切换、布局重构、音乐零回归。"""
from __future__ import annotations

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtCore import QTimer  # noqa: E402
from PySide6.QtWidgets import QApplication  # noqa: E402

from ui.main_window import MainWindow  # noqa: E402


def main() -> int:
    app = QApplication.instance() or QApplication([])
    window = MainWindow()
    window.show()
    app.processEvents()

    assert window.mode_stack.count() == 3
    print("mode stack pages:", window.mode_stack.count())
    print("initial mode:", window._active_mode, "page:", window.mode_stack.currentIndex())

    checks = [
        ("video", 1, window.video_view),
        ("anime", 2, window.anime_view),
        ("music", 0, window.music_interface),
    ]
    for mode, index, widget in checks:
        window.mode_switch.set_mode(mode, emit=True)
        app.processEvents()
        assert window._active_mode == mode, (mode, window._active_mode)
        assert window.mode_stack.currentIndex() == index, (mode, window.mode_stack.currentIndex())
        assert window.mode_stack.currentWidget() is widget
        shot = f".design/player/mode-{mode}.png"
        window.grab().save(shot)
        print(f"switch to {mode}: OK -> {shot}")

    # 音乐零回归：控件仍在、表格可读
    assert window.playlist_list.count() >= 1
    assert window.table.rowCount() >= 1
    print("music regression: OK, playlists", window.playlist_list.count(),
          "tracks", window.table.rowCount())

    QTimer.singleShot(0, app.quit)
    app.exec()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
