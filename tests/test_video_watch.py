"""视频观看态回归：播放器控制接口、播放状态、代理地址。"""
from __future__ import annotations

import os
import sys
from pathlib import Path
from urllib.parse import parse_qs, urlparse

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtWidgets import QApplication  # noqa: E402

from core.media.models import Episode, MediaItem, MediaKind  # noqa: E402
from ui.main_window import MainWindow  # noqa: E402
from ui.player.hls_player import HlsPlayer  # noqa: E402
from ui.views.video_view import VideoView  # noqa: E402

app = QApplication.instance() or QApplication([])



def _media() -> MediaItem:
    return MediaItem(
        id="bundle_test:123", kind=MediaKind.VIDEO, title="庆余年 第二季",
        source="bundle_test", category="国产剧", year="2024",
        remarks="更新至32集", payload={"raw_id": "123"},
    )


def _episode() -> Episode:
    return Episode(
        id="bundle_test:123:0:0", media_id="bundle_test:123",
        title="第1集", url="https://cdn.example.com/video/index.m3u8",
        index=0, line="线路1",
    )


def test_player_load_sets_source() -> None:
    player = HlsPlayer()
    url = "https://cdn.example.com/video/index.m3u8"
    player.load(url)

    # load() 必须真的把地址交给播放器并请求起播，而不是只记一个待办。
    # playbackState 的翻转由 FFmpeg 后台线程异步完成，这里只断言「已请求」。
    assert player._player.source().toString() == url, player._player.source()
    assert player._player.playbackState() != player._player.PlaybackState.PausedState, (
        "load 之后不应停留在暂停态"
    )
    print("player load sets source: OK")


def test_player_stop_clears_source() -> None:
    player = HlsPlayer()
    player.load("https://cdn.example.com/video/index.m3u8")
    player.stop()
    assert player._player.source().toString() == ""
    assert player._player.playbackState() == player._player.PlaybackState.StoppedState
    print("player stop clears source: OK")


def test_player_seek_clamps() -> None:
    player = HlsPlayer()
    player._duration = 30_000

    player.seek(-5_000)
    assert player._player.position() == 0, "负进度必须夹到 0"

    player.seek(999_000)
    # 越界 seek 会让 FFmpeg 报错，上限取片尾前一点。
    assert player._player.position() <= 30_000, player._player.position()
    print("player seek clamps: OK")


def test_player_rate_and_volume() -> None:
    player = HlsPlayer()
    player.set_rate(1.5)
    assert abs(player._player.playbackRate() - 1.5) < 1e-6
    player.set_rate(0)
    assert abs(player._player.playbackRate() - 1.0) < 1e-6, "0 倍速会让解码停摆，必须回落 1.0"

    player.set_volume(2.0)
    assert abs(player._audio.volume() - 1.0) < 1e-6, "音量必须夹进 0..1"
    player.set_volume(-1.0)
    assert abs(player._audio.volume() - 0.0) < 1e-6

    player.set_muted(True)
    assert player._audio.isMuted()
    player.set_muted(False)
    assert not player._audio.isMuted()
    print("player rate + volume: OK")



def test_watch_layout_and_play_state() -> None:
    view = VideoView()
    view.set_source_names({"bundle_test": "量子资源"})
    view.show_episodes(_media(), [_episode()])

    assert view.is_watching()
    assert view.watch_title.text() == "庆余年 第二季"
    assert view.watch_badge.text() == "量子资源"
    assert view.queue_count.text() == "1 集"
    assert view.stage_stack.currentWidget() is view.stage_hint
    assert not view.player_bar.isHidden(), "观看态控制条应显示"

    loaded: list[tuple[str, dict[str, str] | None]] = []
    view.player.load = lambda url, headers=None: loaded.append((url, headers))  # type: ignore[method-assign]
    view.play("http://127.0.0.1:1234/proxy?url=x", {"Referer": "https://example.com/"})
    assert len(loaded) == 1 and loaded[0][0].startswith("http://127.0.0.1")
    assert view.stage_stack.currentWidget() is view.player.view()
    assert view.play_toggle.text() == "⏸"

    view.player.stateChanged.emit("paused")
    assert view.play_toggle.text() == "▶"
    view.player.stateChanged.emit("playing")
    assert view.play_toggle.text() == "⏸"

    view._on_duration(65_000)
    assert view.total_label.text() == "01:05"
    assert view.seek_slider.maximum() == 65_000
    view._on_position(2_000)
    assert view.elapsed_label.text() == "00:02"
    assert view.seek_slider.value() == 2_000

    view.player.playbackError.emit("测试错误")
    assert "播放失败" in view.stage_hint.text()
    assert view.stage_stack.currentWidget() is view.stage_hint
    assert view.play_toggle.text() == "▶"
    print("watch layout + play state: OK")


def test_proxy_url_wraps_target() -> None:
    window = MainWindow()
    try:
        target = "https://cdn.example.com/video/index.m3u8"
        wrapped = window._proxy_url(target)
        parsed = urlparse(wrapped)
        assert parsed.path == "/proxy", wrapped
        assert parse_qs(parsed.query).get("url") == [target], wrapped
    finally:
        proxy = getattr(window, "_local_proxy_instance", None)
        if proxy is not None:
            proxy.stop()
    print("proxy url wraps target: OK")


def test_player_real_m3u8_plays() -> None:
    """真实 m3u8 端到端：必须能读出时长、position 必须真的往前走。

    这一条是「能播放」的硬证据。之前只看 bridge / readyState 之类的中间量，
    结果整条链路死在编解码器上也没被发现。所以这里只认最终结果：
    duration > 0，且 position 随时间递增。
    """
    from PySide6.QtCore import QEventLoop, QTimer

    from core.net.proxy import LocalProxy

    real = "https://vod2.maowushi.com/20240516/zN7aNzzK/index.m3u8"
    proxy = LocalProxy()
    proxy.start()
    player = HlsPlayer()
    player.resize(480, 270)
    player.show()

    durations: list[int] = []
    positions: list[int] = []
    player.ready.connect(lambda: durations.append(int(player._duration)))

    def tick() -> None:
        positions.append(int(player._position))

    timer = QTimer()
    timer.timeout.connect(tick)
    timer.start(500)

    def wait(ms: int) -> None:
        """跑事件循环 ms 毫秒，让 FFmpeg 的异步回调有机会投递。"""
        from PySide6.QtCore import QEventLoop, QTimer as _T

        loop = QEventLoop()
        _T.singleShot(ms, loop.quit)
        loop.exec()

    try:
        player.load(proxy.proxy_url(real))
        # 采集站首次拉流要握手 CDN，给 26 秒；拿到时长且 position 前进就提前收工。
        for _ in range(325):
            wait(80)
            if any(d > 0 for d in durations):
                if sum(1 for a, b in zip(positions, positions[1:]) if b > a) >= 2:
                    break
    finally:
        timer.stop()
        player.stop()
        player.deleteLater()
        proxy.stop()

    print("DUR_SAMPLES " + repr(durations), flush=True)
    print("POS_SAMPLES " + repr(positions), flush=True)
    assert any(d > 0 for d in durations), "未能读出总时长，说明清单/分片没解出来"
    moving = sum(1 for a, b in zip(positions, positions[1:]) if b > a)
    assert moving >= 2, "position 没有前进，实际未播放"
    print("player plays real m3u8: OK")



def main() -> int:
    test_player_load_sets_source()
    test_player_stop_clears_source()
    test_player_seek_clamps()
    test_player_rate_and_volume()
    test_player_real_m3u8_plays()
    test_watch_layout_and_play_state()
    test_proxy_url_wraps_target()
    print("video watch regression PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
