"""回归测试：QWebChannel 传入 null 时，PySide6 桥接不得崩溃。

修复前该脚本以段错误退出（exit=139 / Windows 0xC0000005）。
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
sys.path.insert(0, str(ROOT))

from PySide6.QtCore import QEventLoop, QTimer  # noqa: E402
from PySide6.QtWidgets import QApplication  # noqa: E402

from ui.player.hls_player import HlsPlayer  # noqa: E402


def main() -> None:
    app = QApplication.instance() or QApplication([])
    player = HlsPlayer()
    received: list[tuple[str, str]] = []
    player._bridge.eventReceived.connect(lambda name, value: received.append((name, value)))

    loop = QEventLoop()

    def fire() -> None:
        # 故意传 null 与 NaN，模拟旧 JS 层的空参数与未就绪时长。
        script = (
            "new QWebChannel(qt.webChannelTransport, function (channel) {"
            "  var b = channel.objects.bridge;"
            "  b.onEvent('ready', null);"
            "  b.onEvent('position', NaN);"
            "});"
        )
        player.view().page().runJavaScript(script)
        QTimer.singleShot(1500, loop.quit)

    QTimer.singleShot(1200, fire)
    loop.exec()

    # 进程能走到这里即证明没有崩溃；null 必须被归一化为空字符串。
    assert any(name == "ready" and value == "" for name, value in received), received
    print("webchannel null regression PASS")


if __name__ == "__main__":
    main()
