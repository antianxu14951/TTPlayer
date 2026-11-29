"""视频模式视图：76px 图标轨道 + 16:9 舞台 + 右侧剧集队列。

布局与 `.design/player/video.svg` 对齐。搜索走 VideoService，
播放走 HlsPlayer；本类只负责控件组织与信号连线。
"""
from __future__ import annotations

from typing import Any

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QFrame, QHBoxLayout, QLabel, QLineEdit, QListWidget, QListWidgetItem,
    QPushButton, QStackedWidget, QVBoxLayout, QWidget,
)

from core.media.models import Episode, MediaItem
from ui.mode_switch import ModeSwitch
from ui.player.hls_player import HlsPlayer
from ui.player_bar import VideoFunctionSlot


class VideoView(QWidget):
    """视频模式主视图。"""

    searchRequested = Signal(str)
    sourceRequested = Signal(MediaItem)
    episodeRequested = Signal(Episode)
    favoriteToggled = Signal(str)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("videoView")
        self._episodes: list[Episode] = []
        self._current: MediaItem | None = None
        self._build()

    def _build(self) -> None:
        root = QHBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        # 76px 图标轨道：搜索 / 片单 / 收藏 / 设置
        rail = QFrame()
        rail.setObjectName("videoRail")
        rail.setFixedWidth(76)
        rail_layout = QVBoxLayout(rail)
        rail_layout.setContentsMargins(8, 12, 8, 12)
        rail_layout.setSpacing(8)
        self.rail_buttons: list[QPushButton] = []
        for icon, label in (("搜", "搜索"), ("单", "片单"), ("藏", "收藏"), ("设", "设置")):
            button = QPushButton(icon)
            button.setObjectName("railButton")
            button.setFixedSize(52, 48)
            button.setToolTip(label)
            button.setCheckable(True)
            self.rail_buttons.append(button)
            rail_layout.addWidget(button)
        rail_layout.addStretch(1)
        root.addWidget(rail)

        # 主区
        main = QWidget()
        main_layout = QVBoxLayout(main)
        main_layout.setContentsMargins(16, 12, 16, 12)
        main_layout.setSpacing(10)

        topbar = QFrame()
        topbar.setObjectName("videoTopbar")
        topbar.setFixedHeight(60)
        top_layout = QHBoxLayout(topbar)
        top_layout.setContentsMargins(16, 0, 16, 0)
        top_layout.setSpacing(10)
        self.search_edit = QLineEdit()
        self.search_edit.setObjectName("searchInput")
        self.search_edit.setPlaceholderText("搜索电影、剧集，回车开始")
        self.search_edit.setClearButtonEnabled(True)
        self.search_edit.returnPressed.connect(self._on_search)
        self.search_button = QPushButton("搜索")
        self.search_button.setObjectName("primaryButton")
        self.search_button.clicked.connect(self._on_search)
        top_layout.addWidget(self.search_edit, stretch=1)
        top_layout.addWidget(self.search_button)
        self.mode_switch = ModeSwitch(topbar)
        top_layout.addWidget(self.mode_switch)
        main_layout.addWidget(topbar)

        content = QHBoxLayout()
        content.setSpacing(14)

        stage = QFrame()
        stage.setObjectName("videoStage")
        stage_layout = QVBoxLayout(stage)
        stage_layout.setContentsMargins(0, 0, 0, 0)
        self.player = HlsPlayer(self)
        self.player.view().setMinimumSize(640, 360)
        stage_layout.addWidget(self.player.view(), stretch=1)
        content.addWidget(stage, stretch=1)

        queue = QFrame()
        queue.setObjectName("videoQueue")
        queue.setFixedWidth(260)
        queue_layout = QVBoxLayout(queue)
        queue_layout.setContentsMargins(10, 10, 10, 10)
        queue_layout.setSpacing(8)
        self.queue_title = QLabel("播放列表")
        self.queue_title.setObjectName("viewTitle")
        queue_layout.addWidget(self.queue_title)
        self.episode_list = QListWidget()
        self.episode_list.setObjectName("episodeList")
        self.episode_list.itemClicked.connect(self._on_episode_clicked)
        queue_layout.addWidget(self.episode_list, stretch=1)
        content.addWidget(queue)
        main_layout.addLayout(content, stretch=1)

        # 搜索结果浮层：覆盖在舞台上方
        self.result_list = QListWidget()
        self.result_list.setObjectName("resultList")
        self.result_list.itemDoubleClicked.connect(self._on_result_clicked)
        self.result_list.hide()
        main_layout.addWidget(self.result_list)

        # 播放条：与音乐共用几何，功能槽换成倍速/全屏/画中画。
        bar = QFrame()
        bar.setObjectName("playerBar")
        bar.setFixedHeight(104)
        bar_layout = QHBoxLayout(bar)
        bar_layout.setContentsMargins(16, 0, 12, 0)
        bar_layout.setSpacing(16)
        self.track_title = QLabel("未播放")
        self.track_title.setObjectName("trackTitle")
        self.track_subtitle = QLabel("选择片单开始观看")
        self.track_subtitle.setObjectName("trackSubtitle")
        info = QVBoxLayout()
        info.addWidget(self.track_title)
        info.addWidget(self.track_subtitle)
        bar_layout.addLayout(info, stretch=1)
        transport = QHBoxLayout()
        self.play_toggle = QPushButton("▶")
        self.play_toggle.setObjectName("playButton")
        self.play_toggle.setFixedSize(38, 38)
        self.play_toggle.clicked.connect(self._toggle_play)
        transport.addWidget(self.play_toggle)
        bar_layout.addLayout(transport)
        self.elapsed_label = QLabel("00:00")
        self.elapsed_label.setObjectName("timeLabel")
        self.total_label = QLabel("00:00")
        self.total_label.setObjectName("timeLabel")
        bar_layout.addWidget(self.elapsed_label)
        bar_layout.addWidget(self.total_label)
        self.function_slot = VideoFunctionSlot()
        bar_layout.addWidget(self.function_slot)
        main_layout.addWidget(bar)
        self._playing = False
        self.player.positionChanged.connect(self._on_position)
        self.player.durationChanged.connect(self._on_duration)
        self.function_slot.fullscreenRequested.connect(self.player.set_fullscreen)
        self.function_slot.rateChanged.connect(self.player.set_rate)

        root.addWidget(main)

    def _on_search(self) -> None:
        keyword = self.search_edit.text().strip()
        if keyword:
            self.searchRequested.emit(keyword)

    def _on_result_clicked(self, item: QListWidgetItem) -> None:
        media = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(media, MediaItem):
            self.sourceRequested.emit(media)

    def _on_episode_clicked(self, item: QListWidgetItem) -> None:
        episode = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(episode, Episode):
            self.episodeRequested.emit(episode)

    def show_results(self, items: list[MediaItem]) -> None:
        self.result_list.clear()
        for media in items:
            label = media.title
            if media.year:
                label += f" · {media.year}"
            if media.remarks:
                label += f" · {media.remarks}"
            item = QListWidgetItem(label)
            item.setData(Qt.ItemDataRole.UserRole, media)
            self.result_list.addItem(item)
        self.result_list.setVisible(bool(items))

    def show_episodes(self, media: MediaItem, episodes: list[Episode]) -> None:
        self._current = media
        self._episodes = episodes
        self.queue_title.setText(f"{media.title} · {len(episodes)} 集")
        self.episode_list.clear()
        for episode in episodes:
            item = QListWidgetItem(episode.title)
            item.setData(Qt.ItemDataRole.UserRole, episode)
            self.episode_list.addItem(item)
        if episodes:
            self.episode_list.setCurrentRow(0)

    def play(self, url: str, headers: dict[str, str] | None = None) -> None:
        self.player.load(url, headers)

    def current_media(self) -> MediaItem | None:
        return self._current

    def episodes(self) -> list[Episode]:
        return list(self._episodes)

    def _toggle_play(self) -> None:
        self._playing = not self._playing
        if self._playing:
            self.player.play()
        else:
            self.player.pause()
        self.play_toggle.setText("⏸" if self._playing else "▶")

    def _on_position(self, ms: int) -> None:
        self.elapsed_label.setText(_format_time(ms))

    def _on_duration(self, ms: int) -> None:
        self.total_label.setText(_format_time(ms))


def _format_time(ms: int) -> str:
    seconds = max(0, int(ms // 1000))
    return f"{seconds // 60:02d}:{seconds % 60:02d}"
