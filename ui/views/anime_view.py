"""动漫模式：搜索态 + 观看态两层布局。

默认只显示顶栏搜索框与引导文字；搜索出结果后单击进入观看态，
此时才出现精简信息条、播放器、分集卡片与播放条。
"""
from __future__ import annotations

from typing import Any

from PySide6.QtCore import Qt, Signal
from PySide6.QtWidgets import (
    QFrame, QGridLayout, QHBoxLayout, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QPushButton, QScrollArea, QStackedWidget, QVBoxLayout, QWidget,
)

from core.media.models import Episode, MediaItem
from ui.mode_switch import ModeSwitch
from ui.player.hls_player import HlsPlayer
from ui.player_bar import AnimeFunctionSlot

_SEARCH_PAGE = 0
_WATCH_PAGE = 1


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
        self._in_watch = False
        self._build()

    def _build(self) -> None:
        root = QVBoxLayout(self)
        root.setContentsMargins(16, 12, 16, 12)
        root.setSpacing(10)

        # 顶栏：返回 + 搜索 + 模式切换
        topbar = QFrame()
        topbar.setObjectName("animeTopbar")
        topbar.setFixedHeight(64)
        top_layout = QHBoxLayout(topbar)
        top_layout.setContentsMargins(14, 0, 14, 0)
        top_layout.setSpacing(8)
        self.back_button = QPushButton("←")
        self.back_button.setObjectName("backButton")
        self.back_button.setFixedSize(32, 32)
        self.back_button.setToolTip("返回搜索")
        self.back_button.hide()
        self.back_button.clicked.connect(self.back_to_search)
        top_layout.addWidget(self.back_button)
        self.search_edit = QLineEdit()
        self.search_edit.setObjectName("searchInput")
        self.search_edit.setPlaceholderText("搜索番剧，回车开始")
        self.search_edit.setClearButtonEnabled(True)
        self.search_edit.returnPressed.connect(self._on_search)
        self.search_button = QPushButton("搜索")
        self.search_button.setObjectName("primaryButton")
        self.search_button.clicked.connect(self._on_search)
        self.rule_button = QPushButton("规则管理")
        self.rule_button.setObjectName("utilityButton")
        self.rule_button.hide()
        self.mode_switch = ModeSwitch(topbar)
        top_layout.addWidget(self.search_edit, stretch=1)
        top_layout.addWidget(self.search_button)
        top_layout.addWidget(self.rule_button)
        top_layout.addWidget(self.mode_switch)
        root.addWidget(topbar)

        self.stack = QStackedWidget()
        self.stack.setObjectName("viewStack")

        # 搜索态：空状态引导与结果列表互斥
        search_page = QWidget()
        search_page.setObjectName("searchPage")
        search_layout = QVBoxLayout(search_page)
        search_layout.setContentsMargins(0, 0, 0, 0)
        search_layout.setSpacing(10)
        self.hero = QFrame()
        self.hero.setObjectName("searchHero")
        hero_layout = QVBoxLayout(self.hero)
        hero_layout.setContentsMargins(0, 0, 0, 0)
        hero_layout.setSpacing(8)
        hero_layout.addStretch(1)
        hero_title = QLabel("搜索番剧")
        hero_title.setObjectName("searchHeroTitle")
        hero_title.setAlignment(Qt.AlignmentFlag.AlignCenter)
        hero_hint = QLabel("输入番名或关键词，回车开始搜索")
        hero_hint.setObjectName("searchHeroHint")
        hero_hint.setAlignment(Qt.AlignmentFlag.AlignCenter)
        hero_layout.addWidget(hero_title)
        hero_layout.addWidget(hero_hint)
        hero_layout.addStretch(1)
        self.result_list = QListWidget()
        self.result_list.setObjectName("resultList")
        self.result_list.itemClicked.connect(self._on_result_clicked)
        self.result_list.hide()
        self.calendar_list = self.result_list
        search_layout.addWidget(self.hero, stretch=1)
        search_layout.addWidget(self.result_list, stretch=1)
        self.stack.addWidget(search_page)

        # 观看态：精简信息条 + 播放器 + 分集卡片
        watch_page = QWidget()
        watch_page.setObjectName("watchPage")
        watch_layout = QVBoxLayout(watch_page)
        watch_layout.setContentsMargins(0, 0, 0, 0)
        watch_layout.setSpacing(10)
        info_bar = QFrame()
        info_bar.setObjectName("animeWatchBar")
        info_bar.setFixedHeight(56)
        info_layout = QHBoxLayout(info_bar)
        info_layout.setContentsMargins(16, 0, 16, 0)
        info_layout.setSpacing(10)
        info_text = QVBoxLayout()
        info_text.setSpacing(2)
        self.title_label = QLabel("")
        self.title_label.setObjectName("viewTitle")
        self.subtitle_label = QLabel("")
        self.subtitle_label.setObjectName("viewSubtitle")
        info_text.addWidget(self.title_label)
        info_text.addWidget(self.subtitle_label)
        info_layout.addLayout(info_text, stretch=1)
        watch_layout.addWidget(info_bar)

        self.player_host = QFrame()
        self.player_host.setObjectName("animeStage")
        self.player_host.setFixedHeight(280)
        host_layout = QHBoxLayout(self.player_host)
        host_layout.setContentsMargins(0, 0, 0, 0)
        self.player = HlsPlayer(self)
        host_layout.addWidget(self.player.view())
        watch_layout.addWidget(self.player_host)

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
        watch_layout.addWidget(self.episode_scroll, stretch=1)
        self.stack.addWidget(watch_page)
        root.addWidget(self.stack, stretch=1)

        # 播放条：只在观看态出现
        bar = QFrame()
        bar.setObjectName("playerBar")
        bar.setFixedHeight(104)
        bar_layout = QHBoxLayout(bar)
        bar_layout.setContentsMargins(16, 0, 12, 0)
        bar_layout.setSpacing(16)
        self.track_title = QLabel("未播放")
        self.track_title.setObjectName("trackTitle")
        self.track_subtitle = QLabel("")
        self.track_subtitle.setObjectName("trackSubtitle")
        info = QVBoxLayout()
        info.addWidget(self.track_title)
        info.addWidget(self.track_subtitle)
        bar_layout.addLayout(info, stretch=1)
        self.play_toggle = QPushButton("▶")
        self.play_toggle.setObjectName("playButton")
        self.play_toggle.setFixedSize(38, 38)
        self.play_toggle.clicked.connect(self._toggle_play)
        bar_layout.addWidget(self.play_toggle)
        self.elapsed_label = QLabel("00:00")
        self.elapsed_label.setObjectName("timeLabel")
        self.total_label = QLabel("00:00")
        self.total_label.setObjectName("timeLabel")
        bar_layout.addWidget(self.elapsed_label)
        bar_layout.addWidget(self.total_label)
        self.function_slot = AnimeFunctionSlot()
        bar_layout.addWidget(self.function_slot)
        self.player_bar = bar
        bar.hide()
        root.addWidget(bar)

        self._playing = False
        self.player.positionChanged.connect(self._on_position)
        self.player.durationChanged.connect(self._on_duration)
        self.function_slot.fullscreenRequested.connect(self.player.set_fullscreen)
        self.function_slot.rateChanged.connect(self.player.set_rate)

    # ---------- 状态切换 ----------

    def _on_search(self) -> None:
        keyword = self.search_edit.text().strip()
        if not keyword:
            return
        self.back_to_search()
        self.searchRequested.emit(keyword)

    def back_to_search(self) -> None:
        """退出观看态，回到搜索结果。"""
        self._in_watch = False
        self.stack.setCurrentIndex(_SEARCH_PAGE)
        self.player_bar.hide()
        self.back_button.hide()
        self.player.stop()
        self._playing = False
        self.play_toggle.setText("▶")

    def show_calendar(self, entries: list[dict[str, Any]]) -> None:
        self.result_list.clear()
        for entry in entries:
            label = f"{entry.get('weekday', '')} {entry.get('title', '')}".strip()
            item = QListWidgetItem(label or "未命名")
            item.setData(Qt.ItemDataRole.UserRole, entry)
            self.result_list.addItem(item)
        has_items = bool(entries)
        self.hero.setHidden(has_items)
        self.result_list.setVisible(has_items)

    def show_results(self, items: list[MediaItem]) -> None:
        """只更新结果列表，不打断正在观看的内容。"""
        self.result_list.clear()
        for media in items:
            item = QListWidgetItem(media.title)
            item.setData(Qt.ItemDataRole.UserRole, media)
            self.result_list.addItem(item)
        has_items = bool(items)
        self.hero.setHidden(has_items)
        self.result_list.setVisible(has_items)

    def show_anime(self, media: MediaItem, episodes: list[Episode]) -> None:
        self._current = media
        self._episodes = episodes
        self.banner_title = self.title_label
        self.banner_subtitle = self.subtitle_label
        self.title_label.setText(media.title)
        self.subtitle_label.setText(
            f"{media.source} · {len(episodes)} 集" + (f" · {media.remarks}" if media.remarks else "")
        )
        self._render_episodes()
        self._in_watch = True
        self.stack.setCurrentIndex(_WATCH_PAGE)
        self.player_bar.show()
        self.back_button.show()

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
        if not self._in_watch:
            return
        self.player.load(url, headers)

    def current_anime(self) -> MediaItem | None:
        return self._current

    def episodes(self) -> list[Episode]:
        return list(self._episodes)

    def is_watching(self) -> bool:
        return self._in_watch

    # ---------- 交互 ----------

    def _on_result_clicked(self, item: QListWidgetItem) -> None:
        media = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(media, MediaItem):
            self.animeRequested.emit(media)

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
