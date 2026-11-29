"""QWebEngine 播放器：加载本地 hls.js 页面，通过 QWebChannel 双向通信。

Web 层只做解码；源解析、代理、业务逻辑全部在 Python 侧。
"""
from __future__ import annotations

from pathlib import Path
from typing import Any

from PySide6.QtCore import QObject, Qt, Signal, Slot
from PySide6.QtWebChannel import QWebChannel
from PySide6.QtWebEngineCore import QWebEnginePage, QWebEngineSettings
from PySide6.QtWebEngineWidgets import QWebEngineView
from PySide6.QtWidgets import QWidget

from config.settings import PROJECT_ROOT

_PLAYER_DIR = PROJECT_ROOT / "assets" / "js"


class PlayerBridge(QObject):
    """暴露给 JavaScript 的桥接对象。"""

    eventReceived = Signal(str, object)

    @Slot(str, str)
    def onEvent(self, name: str, value: str) -> None:  # noqa: N802 - JS 调用约定
        # 参数必须是 str：QWebChannel 传来的 QJsonValue(null) 无法转换为
        # PyObjectWrapper，会触发 PySide6 段错误（QTBUG 相关）。JS 侧已归一化。
        self.eventReceived.emit(name, value)


class HlsPlayer(QWidget):
    """视频 / 动漫共用的播放控件。"""

    positionChanged = Signal(int)
    durationChanged = Signal(int)
    stateChanged = Signal(str)
    playbackError = Signal(str)
    playbackEnded = Signal()
    ready = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._bridge = PlayerBridge(self)
        self._bridge.eventReceived.connect(self._on_web_event)
        self._channel = QWebChannel(self)
        self._channel.registerObject("bridge", self._bridge)
        self._view = QWebEngineView(self)
        self._view.page().setWebChannel(self._channel)
        settings = self._view.page().settings()
        settings.setAttribute(QWebEngineSettings.WebAttribute.LocalContentCanAccessRemoteUrls, True)
        settings.setAttribute(QWebEngineSettings.WebAttribute.LocalContentCanAccessFileUrls, True)
        settings.setAttribute(QWebEngineSettings.WebAttribute.JavascriptEnabled, True)
        self._view.setContextMenuPolicy(Qt.ContextMenuPolicy.NoContextMenu)
        self._view.loadFinished.connect(self._on_load_finished)
        self._pending: tuple[str, dict[str, str]] | None = None
        self._view.load(_PLAYER_DIR.joinpath("player.html").as_uri())

    def _on_load_finished(self, ok: bool) -> None:
        if not ok:
            self.playbackError.emit("播放器页面加载失败")
            return
        if self._pending is not None:
            url, headers = self._pending
            self._pending = None
            self.load(url, headers)

    def _eval(self, script: str) -> None:
        self._view.page().runJavaScript(script)

    def _on_web_event(self, name: str, value: Any) -> None:
        if name == "position":
            self.positionChanged.emit(int(value or 0))
        elif name == "duration":
            self.durationChanged.emit(int(value or 0))
        elif name == "state":
            self.stateChanged.emit(str(value or ""))
        elif name == "error":
            self.playbackError.emit(str(value or "播放失败"))
        elif name == "ended":
            self.playbackEnded.emit()
        elif name == "ready":
            self.ready.emit()

    # ---------- 控制接口 ----------

    def load(self, url: str, headers: dict[str, str] | None = None) -> None:
        if not url:
            return
        payload = headers or {}
        script = (
            "if (window.ttPlayer) window.ttPlayer.load("
            + _js_string(url) + ", " + _js_object(payload) + ");"
        )
        if self._view.url().isEmpty():
            self._pending = (url, payload)
        else:
            self._eval(script)

    def play(self) -> None:
        self._eval("if (window.ttPlayer) window.ttPlayer.play();")

    def pause(self) -> None:
        self._eval("if (window.ttPlayer) window.ttPlayer.pause();")

    def seek(self, milliseconds: int) -> None:
        self._eval(f"if (window.ttPlayer) window.ttPlayer.seek({int(milliseconds)});")

    def set_rate(self, rate: float) -> None:
        self._eval(f"if (window.ttPlayer) window.ttPlayer.setRate({float(rate)});")

    def set_volume(self, value: float) -> None:
        self._eval(f"if (window.ttPlayer) window.ttPlayer.setVolume({float(value)});")

    def set_muted(self, muted: bool) -> None:
        self._eval(f"if (window.ttPlayer) window.ttPlayer.setMuted({'true' if muted else 'false'});")

    def set_fullscreen(self) -> None:
        self._eval("if (window.ttPlayer) window.ttPlayer.setFullscreen();")

    def set_ad_filter(self, enabled: bool) -> None:
        self._eval(f"if (window.ttPlayer) window.ttPlayer.setAdFilter({'true' if enabled else 'false'});")

    def stop(self) -> None:
        self._eval("if (window.ttPlayer) window.ttPlayer.destroy();")

    def view(self) -> QWebEngineView:
        return self._view


def _js_string(value: str) -> str:
    escaped = (
        str(value).replace("\\", "\\\\").replace("\"", "\\\"")
        .replace("\n", "\\n").replace("\r", "\\r")
    )
    return f'"{escaped}"'


def _js_object(values: dict[str, str]) -> str:
    return "{" + ",".join(f"{_js_string(k)}:{_js_string(v)}" for k, v in values.items()) + "}"
