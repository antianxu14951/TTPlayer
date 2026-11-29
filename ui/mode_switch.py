"""应用级三模式切换器：音乐 / 视频 / 动漫。

放在顶栏固定位置，三个模式共用同一个组件；切换时由 MainWindow
重建侧栏与主区布局，而不是在一张固定表格里换数据。
"""
from __future__ import annotations

from PySide6.QtCore import Signal
from PySide6.QtWidgets import QButtonGroup, QHBoxLayout, QPushButton, QWidget


class ModeSwitch(QWidget):
    """三个分段按钮组成的模式选择器。"""

    modeChanged = Signal(str)

    MODES = (("music", "音乐"), ("video", "视频"), ("anime", "动漫"))

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("modeSwitch")
        layout = QHBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(4)
        self._group = QButtonGroup(self)
        self._group.setExclusive(True)
        self._buttons: dict[str, QPushButton] = {}
        for key, label in self.MODES:
            button = QPushButton(label)
            button.setObjectName("modeButton")
            button.setCheckable(True)
            button.setFixedHeight(32)
            button.setMinimumWidth(58)
            self._group.addButton(button)
            layout.addWidget(button)
            self._buttons[key] = button
        self._group.idClicked.connect(self._on_clicked)
        self._current = "music"
        self._buttons["music"].setChecked(True)

    def _on_clicked(self, button_id: int) -> None:
        button = self._group.button(button_id)
        for key, candidate in self._buttons.items():
            if candidate is button and key != self._current:
                self._current = key
                self.modeChanged.emit(key)
                return

    def current(self) -> str:
        return self._current

    def set_mode(self, mode: str, *, emit: bool = False) -> None:
        """外部设置模式（如从设置恢复）。默认不触发切换信号。"""
        if mode not in self._buttons or mode == self._current:
            return
        self._buttons[mode].setChecked(True)
        self._current = mode
        if emit:
            self.modeChanged.emit(mode)
