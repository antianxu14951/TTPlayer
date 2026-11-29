"""隐藏 WebEngine 页面：注入 Kazumi 同款 JS hook 拦截真实播放地址。

只在 Python 直链解析失败时启用；解析完成立即停止加载并释放页面。
"""
from __future__ import annotations

from PySide6.QtCore import QObject, QTimer, Signal, Slot
from PySide6.QtWebChannel import QWebChannel
from PySide6.QtWebEngineCore import QWebEnginePage
from PySide6.QtWebEngineWidgets import QWebEngineView

_HOOK_JS = r"""
(function () {
  var candidates = [];
  function push(url) {
    if (!url || typeof url !== 'string') return;
    if (/^\/\//.test(url)) url = location.protocol + url;
    if (!/^https?:/.test(url)) return;
    if (!/\.m3u8|\.mp4/.test(url.split('?')[0])) return;
    if (candidates.indexOf(url) < 0 && window.ttResolver) {
      candidates.push(url);
      window.ttResolver.onCandidate(url);
    }
  }
  var origText = Response.prototype.text;
  Response.prototype.text = function () {
    var self = this;
    return origText.call(self).then(function (text) {
      if (/^#EXTM3U/.test(text || '')) push(self.url);
      return text;
    });
  };
  var origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    push(String(url));
    this.addEventListener('load', function () {
      try {
        var text = String(this.responseText || '');
        if (/^#EXTM3U/.test(text)) push(String(url));
      } catch (e) {}
    });
    return origOpen.apply(this, arguments);
  };
  function scanVideo() {
    var nodes = document.querySelectorAll('video, source');
    for (var i = 0; i < nodes.length; i++) {
      push(nodes[i].getAttribute('src') || nodes[i].src || '');
    }
  }
  new MutationObserver(scanVideo).observe(document.documentElement || document,
    { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
  setInterval(scanVideo, 1000);
  var iframes = document.querySelectorAll('iframe');
  for (var j = 0; j < iframes.length; j++) {
    try { push(iframes[j].contentWindow.location.href); } catch (e) {}
  }
})();
"""


class ResolverBridge(QObject):
    candidateFound = Signal(str)

    @Slot(str)
    def onCandidate(self, url: str) -> None:  # noqa: N802 - JS 调用约定
        self.candidateFound.emit(url)


class ResolverPage(QObject):
    """一次性地址解析页面。用完后调用 ``stop()`` 释放。"""

    def __init__(self, parent: QObject | None = None) -> None:
        super().__init__(parent)
        self._bridge = ResolverBridge(self)
        self._channel = QWebChannel(self)
        self._channel.registerObject("ttResolver", self._bridge)
        self._view = QWebEngineView()
        self._view.page().setWebChannel(self._channel)
        self._view.hide()
        self._candidates: list[str] = []
        self._wired = False
        self._timer = QTimer(self)
        self._timer.setSingleShot(True)
        self._timeout_ms = 8000

    def resolve(self, url: str, *, timeout_ms: int = 8000) -> list[str]:
        """加载分集页，返回拦截到的候选地址。同步等待，调用方应在后台线程之外调用。"""
        from PySide6.QtCore import QEventLoop

        self._candidates = []
        self._timeout_ms = timeout_ms
        if not self._wired:
            self._bridge.candidateFound.connect(self._on_candidate)
            self._view.loadFinished.connect(self._on_load_finished)
            self._wired = True
        self._view.load(url)
        loop = QEventLoop(self)
        self._timer.timeout.connect(loop.quit)
        self._timer.start(timeout_ms)
        loop.exec()
        self.stop()
        return list(self._candidates)

    def _on_load_finished(self, ok: bool) -> None:
        self._view.page().runJavaScript(_HOOK_JS)
        # 页面加载完再注入可能错过早期请求；额外跑一次扫描兜底。
        self._timer.start(min(2000, self._timeout_ms))

    def _on_candidate(self, url: str) -> None:
        if url not in self._candidates:
            self._candidates.append(url)
        if len(self._candidates) >= 1:
            self._timer.start(400)

    def stop(self) -> None:
        self._timer.stop()
        if self._wired:
            try:
                self._bridge.candidateFound.disconnect(self._on_candidate)
            except (RuntimeError, TypeError):
                pass
            try:
                self._view.loadFinished.disconnect(self._on_load_finished)
            except (RuntimeError, TypeError):
                pass
            self._wired = False
        self._view.stop()
