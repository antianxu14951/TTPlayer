"""三模式共用播放条的右侧功能槽。

音乐模式沿用 MainWindow 原有控件（零回归）；本模块为视频/动漫模式
提供可替换的功能槽控件：倍速、全屏、画中画、已看、自动连播、弹幕。
"""
from __future__ import annotations

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QComboBox, QHBoxLayout, QPushButton, QToolButton, QWidget


class VideoFunctionSlot(QWidget):
    """视频模式功能槽。"""

    rateChanged = Signal(float)
    fullscreenRequested = Signal()
    pipRequested = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("functionSlot")
        layout = QHBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(4)
        self.rate_combo = QComboBox()
        self.rate_combo.setObjectName("utilityCombo")
        self.rate_combo.addItems(["0.5x", "0.75x", "1.0x", "1.25x", "1.5x", "2.0x"])
        self.rate_combo.setCurrentIndex(2)
        self.rate_combo.currentTextChanged.connect(self._on_rate)
        layout.addWidget(self.rate_combo)
        self.fullscreen_button = QToolButton()
        self.fullscreen_button.setObjectName("utilityButton")
        self.fullscreen_button.setText("全屏")
        self.fullscreen_button.clicked.connect(self.fullscreenRequested.emit)
        layout.addWidget(self.fullscreen_button)
        self.pip_button = QToolButton()
        self.pip_button.setObjectName("utilityButton")
        self.pip_button.setText("画中画")
        self.pip_button.clicked.connect(self.pipRequested.emit)
        layout.addWidget(self.pip_button)

    def _on_rate(self, text: str) -> None:
        try:
            self.rateChanged.emit(float(text.rstrip("x")))
        except ValueError:
            pass


class AnimeFunctionSlot(QWidget):
    """动漫模式功能槽。"""

    rateChanged = Signal(float)
    fullscreenRequested = Signal()
    watchedToggled = Signal(bool)
    autoplayToggled = Signal(bool)
    danmakuToggled = Signal(bool)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("functionSlot")
        layout = QHBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(4)
        self.rate_combo = QComboBox()
        self.rate_combo.setObjectName("utilityCombo")
        self.rate_combo.addItems(["0.5x", "0.75x", "1.0x", "1.25x", "1.5x", "2.0x"])
        self.rate_combo.setCurrentIndex(2)
        self.rate_combo.currentTextChanged.connect(self._on_rate)
        layout.addWidget(self.rate_combo)
        self.watched_button = QToolButton()
        self.watched_button.setObjectName("utilityButton")
        self.watched_button.setText("已看")
        self.watched_button.setCheckable(True)
        self.watched_button.toggled.connect(self.watchedToggled.emit)
        layout.addWidget(self.watched_button)
        self.autoplay_button = QToolButton()
        self.autoplay_button.setObjectName("utilityButton")
        self.autoplay_button.setText("连播")
        self.autoplay_button.setCheckable(True)
        self.autoplay_button.setChecked(True)
        self.autoplay_button.toggled.connect(self.autoplayToggled.emit)
        layout.addWidget(self.autoplay_button)
        self.danmaku_button = QToolButton()
        self.danmaku_button.setObjectName("utilityButton")
        self.danmaku_button.setText("弹幕")
        self.danmaku_button.setCheckable(True)
        self.danmaku_button.toggled.connect(self.danmakuToggled.emit)
        layout.addWidget(self.danmaku_button)
        self.fullscreen_button = QToolButton()
        self.fullscreen_button.setObjectName("utilityButton")
        self.fullscreen_button.setText("全屏")
        self.fullscreen_button.clicked.connect(self.fullscreenRequested.emit)
        layout.addWidget(self.fullscreen_button)

    def _on_rate(self, text: str) -> None:
        try:
            self.rateChanged.emit(float(text.rstrip("x")))
        except ValueError:
            pass
