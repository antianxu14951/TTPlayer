"""动漫模式视图：232px 追番栏 + 横幅 + 3 列分集卡。

布局与 `.design/player/anime.svg` 对齐。搜索走 AnimeService，
元数据可选走 Bangumi API；本类只负责控件组织。
"""
from __future__ import annotations

from typing import Any

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QFrame, QGridLayout, QHBoxLayout, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QPushButton, QScrollArea, QVBoxLayout, QWidget,
)

from core.media.models import Episode, MediaItem
from ui.mode_switch import ModeSwitch
from ui.player.hls_player import HlsPlayer
from ui.player_bar import AnimeFunctionSlot


class AnimeView(QWidget):
    """动漫模式主视图。"""

    searchRequested = Signal(str)
    animeRequested = Signal(MediaItem)
    episodeRequested = Signal(Episode)
    favoriteToggled = Signal(str, bool)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("animeView")
        self._episodes: list[Episode] = []
        self._current: MediaItem | None = None
        self._build()

    def _build(self) -> None:
        root = QHBoxLayout(self)
        root.setContentsMargins(0, 0, 0, 0)
        root.setSpacing(0)

        # 232px 追番栏：搜索 + 日历 + 追番列表
        sidebar = QFrame()
        sidebar.setObjectName("animeSidebar")
        sidebar.setFixedWidth(232)
        side_layout = QVBoxLayout(sidebar)
        side_layout.setContentsMargins(12, 12, 12, 12)
        side_layout.setSpacing(10)
        self.search_edit = QLineEdit()
        self.search_edit.setObjectName("searchInput")
        self.search_edit.setPlaceholderText("搜索番剧")
        self.search_edit.returnPressed.connect(self._on_search)
        side_layout.addWidget(self.search_edit)
        self.search_button = QPushButton("搜索番剧")
        self.search_button.setObjectName("primaryButton")
        self.search_button.clicked.connect(self._on_search)
        side_layout.addWidget(self.search_button)
        self.calendar_label = QLabel("本周新番")
        self.calendar_label.setObjectName("sectionLabel")
        side_layout.addWidget(self.calendar_label)
        self.calendar_list = QListWidget()
        self.calendar_list.setObjectName("calendarList")
        side_layout.addWidget(self.calendar_list, stretch=1)
        root.addWidget(sidebar)

        main = QWidget()
        main_layout = QVBoxLayout(main)
        main_layout.setContentsMargins(16, 12, 16, 12)
        main_layout.setSpacing(10)

        # 72px 顶栏
        topbar = QFrame()
        topbar.setObjectName("animeTopbar")
        topbar.setFixedHeight(72)
        top_layout = QHBoxLayout(topbar)
        top_layout.setContentsMargins(18, 0, 18, 0)
        self.title_label = QLabel("追番")
        self.title_label.setObjectName("viewTitle")
        self.subtitle_label = QLabel("本周更新与分集列表")
        self.subtitle_label.setObjectName("viewSubtitle")
        title_box = QWidget()
        title_layout = QVBoxLayout(title_box)
        title_layout.setContentsMargins(0, 0, 0, 0)
        title_layout.setSpacing(3)
        title_layout.addWidget(self.title_label)
        title_layout.addWidget(self.subtitle_label)
        top_layout.addWidget(title_box, stretch=1)
        self.rule_button = QPushButton("规则管理")
        self.rule_button.setObjectName("utilityButton")
        top_layout.addWidget(self.rule_button)
        self.mode_switch = ModeSwitch(topbar)
        top_layout.addWidget(self.mode_switch)
        main_layout.addWidget(topbar)

        # 横幅：番剧信息 + 播放按钮
        banner = QFrame()
        banner.setObjectName("animeBanner")
        banner.setFixedHeight(120)
        banner_layout = QHBoxLayout(banner)
        banner_layout.setContentsMargins(20, 12, 20, 12)
        banner_text = QVBoxLayout()
        banner_text.setSpacing(6)
        self.banner_title = QLabel("选择一部番剧开始观看")
        self.banner_title.setObjectName("bannerTitle")
        self.banner_subtitle = QLabel("支持规则解析与直链播放")
        self.banner_subtitle.setObjectName("bannerSubtitle")
        banner_text.addWidget(self.banner_title)
        banner_text.addWidget(self.banner_subtitle)
        banner_layout.addLayout(banner_text, stretch=1)
        self.play_button = QPushButton("开始播放")
        self.play_button.setObjectName("primaryButton")
        self.play_button.setFixedSize(96, 36)
        banner_layout.addWidget(self.play_button)
        main_layout.addWidget(banner)

        # 分集区：上方播放器 + 下方 3 列卡片
        self.player_host = QFrame()
        self.player_host.setObjectName("animeStage")
        self.player_host.setFixedHeight(280)
        host_layout = QHBoxLayout(self.player_host)
        host_layout.setContentsMargins(0, 0, 0, 0)
        self.player = HlsPlayer(self)
        host_layout.addWidget(self.player.view())
        self.player_host.hide()
        main_layout.addWidget(self.player_host)

        self.episode_scroll = QScrollArea()
        self.episode_scroll.setObjectName("episodeScroll")
        self.episode_scroll.setWidgetResizable(True)
        self.episode_grid_host = QWidget()
        self.episode_grid = QGridLayout(self.episode_grid_host)
        self.episode_grid.setContentsMargins(0, 0, 0, 0)
        self.episode_grid.setSpacing(10)
        for column in range(3):
            self.episode_grid.setColumnStretch(column, 1)
        self.episode_scroll.setWidget(self.episode_grid_host)
        main_layout.addWidget(self.episode_scroll, stretch=1)

        bar = QFrame()
        bar.setObjectName("playerBar")
        bar.setFixedHeight(104)
        bar_layout = QHBoxLayout(bar)
        bar_layout.setContentsMargins(16, 0, 12, 0)
        bar_layout.setSpacing(16)
        self.track_title = QLabel("未播放")
        self.track_title.setObjectName("trackTitle")
        self.track_subtitle = QLabel("选择番剧开始观看")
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
        self.function_slot = AnimeFunctionSlot()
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

    def show_calendar(self, entries: list[dict[str, Any]]) -> None:
        self.calendar_list.clear()
        for entry in entries:
            label = f"{entry.get('weekday', '')} {entry.get('title', '')}".strip()
            item = QListWidgetItem(label or "未命名")
            item.setData(Qt.ItemDataRole.UserRole, entry)
            self.calendar_list.addItem(item)

    def show_results(self, items: list[MediaItem]) -> None:
        self.calendar_list.clear()
        for media in items:
            item = QListWidgetItem(media.title)
            item.setData(Qt.ItemDataRole.UserRole, media)
            self.calendar_list.addItem(item)
        if items:
            self.calendar_label.setText(f"搜索结果 · {len(items)}")

    def show_anime(self, media: MediaItem, episodes: list[Episode]) -> None:
        self._current = media
        self._episodes = episodes
        self.banner_title.setText(media.title)
        self.banner_subtitle.setText(
            f"{media.source} · {len(episodes)} 集" + (f" · {media.remarks}" if media.remarks else "")
        )
        self.title_label.setText(media.title)
        self.subtitle_label.setText("分集列表")
        self._render_episodes()

    def _render_episodes(self) -> None:
        while self.episode_grid.count():
            item = self.episode_grid.takeAt(0)
            widget = item.widget()
            if widget is not None:
                widget.deleteLater()
        for index, episode in enumerate(self._episodes):
            card = QPushButton(episode.title)
            card.setObjectName("episodeCard")
            card.setMinimumHeight(64)
            card.clicked.connect(lambda checked=False, e=episode: self.episodeRequested.emit(e))
            self.episode_grid.addWidget(card, index // 3, index % 3)

    def play(self, url: str, headers: dict[str, str] | None = None) -> None:
        self.player_host.show()
        self.player.load(url, headers)

    def current_anime(self) -> MediaItem | None:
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
        seconds = max(0, int(ms // 1000))
        self.elapsed_label.setText(f"{seconds // 60:02d}:{seconds % 60:02d}")

    def _on_duration(self, ms: int) -> None:
        seconds = max(0, int(ms // 1000))
        self.total_label.setText(f"{seconds // 60:02d}:{seconds % 60:02d}")
