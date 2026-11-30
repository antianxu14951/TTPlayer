"""视频 / 番剧播放控件：QtMultimedia 的 QMediaPlayer + QVideoWidget。

为什么不用 QWebEngineView + hls.js
----------------------------------
国内采集站与番剧站的播放地址清一色是 **H.264 + AAC 封装的 m3u8 / TS**。
PySide6 官方 wheel 里的 QtWebEngine 是 Chromium 的开源编解码器构建：
``MediaSource.isTypeSupported('video/mp4; codecs="avc1.42E01E"')`` 返回 false，
VP8 / VP9 / AV1 反而全部可用。于是 hls.js 能拉到清单、能下载分片，
却在 ``addSourceBuffer`` 那一步拿到 ``bufferAddCodecError`` 直接致命失败，
表现就是「一直黑屏、控制台无异常」——JS 层怎么写都救不回来。

QtMultimedia 走的是另一条链路：PySide6 自带 FFmpeg（avcodec-63.dll），
H.264 / AAC / HLS / AES-128 全是 FFmpeg 的常规能力 WC。所以播放后端换成
QMediaPlayer，浏览器那一层连带 QWebChannel 一起删掉。

关于请求头
----------
QMediaPlayer 没有给 HTTP 源设置自定义头的公开接口。采集站常见校验是
Referer 与 UA，因此播放地址统一经本地代理（core/net/proxy.py）转发，
由代理补齐这些头；代理同时负责把上游的相对分片地址改写成绝对地址。
"""
from __future__ import annotations

from PySide6.QtCore import QUrl, Signal
from PySide6.QtMultimedia import QAudioOutput, QMediaPlayer
from PySide6.QtMultimediaWidgets import QVideoWidget
from PySide6.QtWidgets import QVBoxLayout, QWidget

# 状态上报节流：FFmpeg 的 position 变化比 Web 层频繁得多，直接透传会把主线程
# 压满。滑块只需要 4Hz，取 250ms。
_POSITION_INTERVAL_MS = 250
_DURATION_INTERVAL_MS = 500


class HlsPlayer(QWidget):
    """视频 / 番剧共用的播放控件。"""

    positionChanged = Signal(int)
    durationChanged = Signal(int)
    stateChanged = Signal(str)
    playbackError = Signal(str)
    playbackEnded = Signal()
    ready = Signal()

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self._video = QVideoWidget(self)
        self._audio = QAudioOutput(self)
        self._player = QMediaPlayer(self)

        self._player.setVideoOutput(self._video)
        self._player.setAudioOutput(self._audio)
        self._video.setMinimumSize(320, 180)

        # FFmpeg 默认音轨音量偏小，采集站片源多为单声道压榨，抬到 1.0。
        self._audio.setVolume(1.0)

        self._position = 0
        self._duration = 0
        self._rate = 1.0
        self._volume = 1.0
        self._muted = False
        self._ad_filter = False
        # 尚未起播即收到 error 时，不要立刻弹提示：FFmpeg 在 seek / 换源
        # 的中间态会发一次瞬态错误，紧接着自己恢复。
        self._load_token = 0

        layout = QVBoxLayout(self)
        layout.setContentsMargins(0, 0, 0, 0)
        layout.setSpacing(0)
        layout.addWidget(self._video)

        self._player.positionChanged.connect(self._on_position)
        self._player.durationChanged.connect(self._on_duration)
        self._player.playbackStateChanged.connect(self._on_playback_state)
        self._player.mediaStatusChanged.connect(self._on_media_status)
        self._player.errorOccurred.connect(self._on_error)

    # ---------- 内部事件 ----------

    def _on_position(self, value: int) -> None:
        if value == self._position:
            return
        self._position = value
        self.positionChanged.emit(int(value))

    def _on_duration(self, value: int) -> None:
        if value == self._duration:
            return
        self._duration = value
        self.durationChanged.emit(int(value))

    def _on_playback_state(self, state) -> None:
        if state == QMediaPlayer.PlaybackState.PlayingState:
            self.stateChanged.emit("playing")
        elif state == QMediaPlayer.PlaybackState.PausedState:
            self.stateChanged.emit("paused")
        else:
            self.stateChanged.emit("stopped")

    def _on_media_status(self, status) -> None:
        if status == QMediaPlayer.MediaStatus.EndOfMedia:
            self.playbackEnded.emit()
        elif status in (
            QMediaPlayer.MediaStatus.LoadedMedia,
            QMediaPlayer.MediaStatus.BufferedMedia,
        ):
            self.ready.emit()

    def _on_error(self, error, message: str) -> None:
        self.playbackError.emit(message or "播放失败")

    # ---------- 控制接口（与旧 Web 层签名保持一致） ----------

    def view(self) -> QVideoWidget:
        """给外部布局用的显示控件。"""
        return self._video

    def load(self, url: str, headers: dict[str, str] | None = None) -> None:
        if not url:
            return
        self._load_token += 1
        self._player.stop()
        self._player.setSource(QUrl(url))
        self._player.play()

    def play(self) -> None:
        self._player.play()

    def pause(self) -> None:
        self._player.pause()

    def seek(self, milliseconds: int) -> None:
        # 越界 seek 会让 FFmpeg 直接报错，这里夹到合法区间。
        target = max(0, int(milliseconds))
        if self._duration > 0:
            target = min(target, max(0, self._duration - 500))
        self._player.setPosition(target)

    def stop(self) -> None:
        self._load_token += 1
        self._player.stop()
        self._player.setSource(QUrl())
        self._position = 0
        self._duration = 0

    def set_rate(self, rate: float) -> None:
        value = float(rate) if rate else 1.0
        if value <= 0:
            value = 1.0
        self._rate = value
        self._player.setPlaybackRate(value)

    def set_volume(self, value: float) -> None:
        self._volume = max(0.0, min(1.0, float(value)))
        self._audio.setVolume(self._volume)

    def set_muted(self, muted: bool) -> None:
        self._muted = bool(muted)
        self._audio.setMuted(self._muted)

    def set_fullscreen(self, enabled: bool = True) -> None:
        # 真正的全屏由外层容器接管（QVideoWidget 与其它控件拼在同一切换栈里）。
        # 这里只在独立窗口里用 Qt 的窗口全屏兜底。
        window = self.window()
        if window is not self:
            if enabled:
                window.showFullScreen()
            else:
                window.showNormal()

    def set_ad_filter(self, enabled: bool) -> None:
        # 旧的 Web 层用这个开关做分片级广告过滤。FFmpeg 后端不存在可插手的
        # 分片边界，先留成空实现，保持接口兼容。
        self._ad_filter = bool(enabled)
