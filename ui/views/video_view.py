"""视频模式：搜索态 + 观看态两层布局。

默认只显示顶栏搜索框与引导文字；搜索出结果后单击进入观看态，
此时才出现播放器、剧集列表与播放条。观看态可返回搜索。

搜索结果页参考 LibreTV：同名影片跨源折叠为一张卡片（封面 / 标题 /
类型年份 / 简介 / 来源徽章），多来源时展开后选择具体来源播放。
"""
from __future__ import annotations

import html
import re
from typing import Any

from PySide6.QtCore import Qt, QTimer, QUrl, Signal
from PySide6.QtGui import QPixmap
from PySide6.QtNetwork import QNetworkAccessManager, QNetworkReply, QNetworkRequest
from PySide6.QtWidgets import (
    QComboBox, QFrame, QHBoxLayout, QLabel, QLineEdit, QListWidget,
    QListWidgetItem, QPushButton, QSlider, QStackedLayout, QStackedWidget,
    QVBoxLayout, QWidget,
)

from core.media.models import Episode, MediaItem
from core.video.grouping import VideoGroup, aggregate_results, sort_groups
from ui.mode_switch import ModeSwitch
from ui.player.hls_player import HlsPlayer
from ui.player_bar import VideoFunctionSlot

_SEARCH_PAGE = 0
_WATCH_PAGE = 1
_RESULT_PAGE_SIZE = 60
_COVER_W = 70
_COVER_H = 96


def _plain_text(value: str) -> str:
    """采集站简介常带 HTML 标签，结果卡片只显示纯文本。"""
    return html.unescape(re.sub(r"<[^>]*>", "", str(value or ""))).strip()


class _CoverLoader(QWidget):
    """异步加载结果封面，失败时卡片保留文字占位。"""

    coverLoaded = Signal(str, QPixmap)

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.hide()
        self._manager = QNetworkAccessManager(self)
        self._cache: dict[str, QPixmap] = {}
        self._pending: set[str] = set()
        self._manager.finished.connect(self._on_finished)

    def pixmap(self, url: str) -> QPixmap | None:
        return self._cache.get(url)

    def load(self, url: str) -> None:
        if not url or not url.lower().startswith(("http://", "https://")):
            return
        if url in self._cache or url in self._pending:
            return
        self._pending.add(url)
        request = QNetworkRequest(QUrl(url))
        try:
            request.setAttribute(QNetworkRequest.Attribute.UserAgentHeader, "TTPlayer/2.2")
        except AttributeError:  # 兼容不同 PySide6 版本的枚举命名
            pass
        try:
            request.setTransferTimeout(6000)
        except AttributeError:  # 老版本 Qt 没有传输超时接口
            pass
        self._manager.get(request)

    def _on_finished(self, reply: QNetworkReply) -> None:
        url = reply.url().toString()
        self._pending.discard(url)
        try:
            if reply.error() != QNetworkReply.NetworkError.NoError:
                return
            data = bytes(reply.readAll())
            pixmap = QPixmap()
            if not pixmap.loadFromData(data) or pixmap.isNull():
                return
            pixmap = pixmap.scaled(
                _COVER_W, _COVER_H,
                Qt.AspectRatioMode.KeepAspectRatioByExpanding,
                Qt.TransformationMode.SmoothTransformation,
            )
            self._cache[url] = pixmap
            self.coverLoaded.emit(url, pixmap)
        finally:
            reply.deleteLater()


class _ResultCard(QFrame):
    """LibreTV 风格结果卡片。

    交互只用显式按钮：多源卡「选择来源」展开、「播放」选源；单源卡一个
    「播放」按钮。不再让整张卡片隐式响应鼠标按下——那会让 QListWidget 的
    选中态、卡片重建和按钮点击叠在一起，点第一行却像展开第二行。
    """

    playRequested = Signal(MediaItem)
    toggleRequested = Signal(str)

    def __init__(self, group: VideoGroup, source_names: dict[str, str],
                 expanded: bool, cover: QPixmap | None,
                 parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setObjectName("videoResultCard")
        self.group = group
        self._expanded = expanded
        self._source_names = dict(source_names)
        self._play_buttons: list[tuple[QPushButton, MediaItem]] = []

        root_layout = QVBoxLayout(self)
        root_layout.setContentsMargins(10, 10, 10, 10)
        root_layout.setSpacing(6)
        top_row = QHBoxLayout()
        top_row.setContentsMargins(0, 0, 0, 0)
        top_row.setSpacing(12)

        self.cover_label = QLabel()
        self.cover_label.setObjectName("resultCover")
        self.cover_label.setFixedSize(_COVER_W, _COVER_H)
        self.cover_label.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.set_cover(cover)
        top_row.addWidget(self.cover_label, alignment=Qt.AlignmentFlag.AlignTop)

        info = QVBoxLayout()
        info.setContentsMargins(0, 0, 0, 0)
        info.setSpacing(4)

        title_row = QHBoxLayout()
        title_row.setContentsMargins(0, 0, 0, 0)
        title_row.setSpacing(8)
        self.title_label = QLabel(group.title)
        self.title_label.setObjectName("resultTitle")
        self.title_label.setWordWrap(True)
        title_row.addWidget(self.title_label, stretch=1)
        self.badge = QLabel("")
        self.badge.setObjectName("resultSourceBadge")
        title_row.addWidget(self.badge, alignment=Qt.AlignmentFlag.AlignVCenter)
        info.addLayout(title_row)

        self.meta_label = QLabel("")
        self.meta_label.setObjectName("resultMeta")
        info.addWidget(self.meta_label)
        self.desc_label = QLabel("")
        self.desc_label.setObjectName("resultDesc")
        self.desc_label.setWordWrap(True)
        self.desc_label.setMaximumHeight(34)
        info.addWidget(self.desc_label)

        footer = QHBoxLayout()
        footer.setContentsMargins(0, 0, 0, 0)
        footer.setSpacing(8)
        self.remarks_label = QLabel("")
        self.remarks_label.setObjectName("resultRemarks")
        footer.addWidget(self.remarks_label)
        self.source_label = QLabel("")
        self.source_label.setObjectName("resultSourceName")
        footer.addWidget(self.source_label, stretch=1)
        self.actions = QHBoxLayout()
        self.actions.setContentsMargins(0, 0, 0, 0)
        self.actions.setSpacing(6)
        footer.addLayout(self.actions)
        info.addLayout(footer)
        top_row.addLayout(info, stretch=1)
        root_layout.addLayout(top_row)

        self.sources_panel = QWidget(self)
        self.sources_panel.setObjectName("resultSources")
        self.sources_layout = QVBoxLayout(self.sources_panel)
        self.sources_layout.setContentsMargins(82, 4, 0, 0)
        self.sources_layout.setSpacing(3)
        root_layout.addWidget(self.sources_panel)

        self.expand_button: QPushButton | None = None
        self.single_play_button: QPushButton | None = None
        self._sync_actions()
        self.update_group(group, source_names)
        self.sources_panel.setVisible(self._expanded)

    def _clear_layout(self, layout: QHBoxLayout | QVBoxLayout) -> None:
        while layout.count():
            slot = layout.takeAt(0)
            widget = slot.widget()
            if widget is not None:
                widget.deleteLater()

    def _sync_actions(self) -> None:
        """单源显示播放按钮，多源显示展开按钮；按钮始终属于本卡片。"""
        self._clear_layout(self.actions)
        self.expand_button = None
        self.single_play_button = None
        if len(self.group.items) > 1:
            self.expand_button = QPushButton(
                "收起来源 ▴" if self._expanded else "选择来源 ▾"
            )
            self.expand_button.setObjectName("resultExpandButton")
            self.expand_button.clicked.connect(self._toggle)
            self.actions.addWidget(self.expand_button)
        else:
            self.single_play_button = QPushButton("播放 ▸")
            self.single_play_button.setObjectName("sourcePlayButton")
            self.single_play_button.clicked.connect(
                lambda _checked=False, media=self.group.primary: self.playRequested.emit(media)
            )
            self.actions.addWidget(self.single_play_button)

    def _rebuild_source_rows(self) -> None:
        self._play_buttons.clear()
        self._clear_layout(self.sources_layout)
        if len(self.group.items) < 2:
            return
        for media in self.group.items:
            row = QFrame()
            row.setObjectName("resultSourceRow")
            row_layout = QHBoxLayout(row)
            row_layout.setContentsMargins(8, 3, 6, 3)
            row_layout.setSpacing(8)
            name = self._source_names.get(media.source, media.source)
            label = QLabel(name or "未知来源")
            label.setObjectName("resultRowName")
            row_layout.addWidget(label, stretch=1)
            if media.remarks and media.remarks != self.group.remarks:
                remark = QLabel(media.remarks)
                remark.setObjectName("resultRowRemarks")
                row_layout.addWidget(remark)
            play = QPushButton("播放")
            play.setObjectName("sourcePlayButton")
            play.clicked.connect(
                lambda _checked=False, item=media: self.playRequested.emit(item)
            )
            self._play_buttons.append((play, media))
            row_layout.addWidget(play)
            self.sources_layout.addWidget(row)

    def update_group(self, group: VideoGroup, source_names: dict[str, str]) -> None:
        """新来源到达时原地刷新卡片，不替换 widget（行位置因此保持稳定）。"""
        was_multi = len(self.group.items) > 1
        self.group = group
        self._source_names = dict(source_names)
        self.title_label.setText(group.title)
        self.badge.setText(f"{len(group.items)} 个来源")
        self.badge.setVisible(len(group.items) > 1)
        meta_bits = [bit for bit in (group.category, group.year, group.area) if bit]
        self.meta_label.setText(" · ".join(meta_bits))
        self.meta_label.setVisible(bool(meta_bits))
        description = _plain_text(group.description)
        self.desc_label.setText(description)
        self.desc_label.setVisible(bool(description))
        self.remarks_label.setText(group.remarks)
        self.remarks_label.setVisible(bool(group.remarks))
        self.source_label.setText(
            self._source_names.get(group.primary.source, group.primary.source)
        )
        if was_multi != (len(group.items) > 1):
            self._sync_actions()
        elif self.expand_button is not None:
            self.expand_button.setText(
                "收起来源 ▴" if self._expanded else "选择来源 ▾"
            )
        self._rebuild_source_rows()
        self.sources_panel.setVisible(self._expanded and len(group.items) > 1)

    def set_cover(self, pixmap: QPixmap | None) -> None:
        if pixmap and not pixmap.isNull():
            self.cover_label.setPixmap(pixmap)
        else:
            initial = self.group.category[:1] if self.group.category else "影"
            self.cover_label.setText(initial)

    def set_expanded(self, expanded: bool) -> None:
        self._expanded = expanded and len(self.group.items) > 1
        self.sources_panel.setVisible(self._expanded)
        if self.expand_button is not None:
            self.expand_button.setText(
                "收起来源 ▴" if self._expanded else "选择来源 ▾"
            )

    def is_expanded(self) -> bool:
        return self._expanded

    def height_hint(self) -> int:
        base = 118
        if not self._expanded or len(self.group.items) < 2:
            return base
        return base + 34 * len(self.group.items) + 8

    def _toggle(self) -> None:
        self.toggleRequested.emit(self.group.key)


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
        self._in_watch = False
        self._keyword = ""
        self._source_count = 0
        self._source_names: dict[str, str] = {}
        self._all_items: list[MediaItem] = []
        self._groups: list[VideoGroup] = []
        self._cards: dict[str, _ResultCard] = {}
        self._items: dict[str, QListWidgetItem] = {}
        self._row_keys: list[str] = []
        self._expanded: set[str] = set()
        self._failed_sources: list[str] = []
        self._filter_source = ""
        self._sort_mode = "relevance"
        self._visible_count = _RESULT_PAGE_SIZE
        self._build()

    def _build(self) -> None:
        root = QVBoxLayout(self)
        root.setContentsMargins(16, 12, 16, 12)
        root.setSpacing(10)

        # 顶栏：返回 + 搜索 + 模式切换（始终可见）
        topbar = QFrame()
        topbar.setObjectName("videoTopbar")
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
        self.search_edit.setPlaceholderText("搜索电影、剧集，回车开始")
        self.search_edit.setClearButtonEnabled(True)
        self.search_edit.returnPressed.connect(self._on_search)
        self.search_button = QPushButton("搜索")
        self.search_button.setObjectName("primaryButton")
        self.search_button.clicked.connect(self._on_search)
        self.mode_switch = ModeSwitch(topbar)
        top_layout.addWidget(self.search_edit, stretch=1)
        top_layout.addWidget(self.search_button)
        top_layout.addWidget(self.mode_switch)
        root.addWidget(topbar)

        self.stack = QStackedWidget()
        self.stack.setObjectName("viewStack")

        # 搜索态：空状态引导 / 结果头 / 聚合结果卡片
        search_page = QWidget()
        search_page.setObjectName("searchPage")
        search_layout = QVBoxLayout(search_page)
        search_layout.setContentsMargins(0, 0, 0, 0)
        search_layout.setSpacing(8)
        self.hero = QFrame()
        self.hero.setObjectName("searchHero")
        hero_layout = QVBoxLayout(self.hero)
        hero_layout.setContentsMargins(0, 0, 0, 0)
        hero_layout.setSpacing(8)
        hero_layout.addStretch(1)
        hero_title = QLabel("搜索影视")
        hero_title.setObjectName("searchHeroTitle")
        hero_title.setAlignment(Qt.AlignmentFlag.AlignCenter)
        hero_hint = QLabel("输入片名或关键词，回车开始搜索")
        hero_hint.setObjectName("searchHeroHint")
        hero_hint.setAlignment(Qt.AlignmentFlag.AlignCenter)
        hero_layout.addWidget(hero_title)
        hero_layout.addWidget(hero_hint)
        hero_layout.addStretch(1)

        self.result_header = QFrame()
        self.result_header.setObjectName("resultHeader")
        self.result_header.hide()
        header_layout = QHBoxLayout(self.result_header)
        header_layout.setContentsMargins(10, 6, 10, 6)
        header_layout.setSpacing(10)
        self.result_heading = QLabel("")
        self.result_heading.setObjectName("resultHeading")
        self.result_summary = QLabel("")
        self.result_summary.setObjectName("resultSummary")
        header_layout.addWidget(self.result_heading)
        header_layout.addWidget(self.result_summary)
        header_layout.addStretch(1)
        self.source_filter = QComboBox()
        self.source_filter.setObjectName("resultFilter")
        self.source_filter.setToolTip("按来源筛选")
        self.source_filter.currentTextChanged.connect(self._on_filter_changed)
        header_layout.addWidget(self.source_filter)
        self.sort_combo = QComboBox()
        self.sort_combo.setObjectName("resultSort")
        self.sort_combo.addItem("相关度", "relevance")
        self.sort_combo.addItem("来源多优先", "sources")
        self.sort_combo.addItem("年份优先", "year")
        self.sort_combo.setToolTip("结果排序")
        self.sort_combo.currentIndexChanged.connect(self._on_sort_changed)
        header_layout.addWidget(self.sort_combo)

        self.search_status = QLabel("")
        self.search_status.setObjectName("searchStatus")
        self.search_status.hide()
        self.failure_label = QLabel("")
        self.failure_label.setObjectName("resultFailures")
        self.failure_label.setWordWrap(True)
        self.failure_label.hide()

        self.result_list = QListWidget()
        self.result_list.setObjectName("resultList")
        self.result_list.setSpacing(6)
        self.result_list.setFrameShape(QFrame.Shape.NoFrame)
        self.result_list.hide()
        self.more_button = QPushButton("加载更多")
        self.more_button.setObjectName("resultMoreButton")
        self.more_button.hide()
        self.more_button.clicked.connect(self._show_more)

        search_layout.addWidget(self.hero, stretch=1)
        search_layout.addWidget(self.result_header)
        search_layout.addWidget(self.search_status)
        search_layout.addWidget(self.failure_label)
        search_layout.addWidget(self.result_list, stretch=1)
        search_layout.addWidget(self.more_button, alignment=Qt.AlignmentFlag.AlignCenter)
        self.stack.addWidget(search_page)

        # 观看态：信息条 →（播放器 + 选集）→ 独立控制条。
        # 三段各自有明确职责，避免播放键、标题、集数挤在同一行。
        watch_page = QWidget()
        watch_page.setObjectName("watchPage")
        watch_layout = QVBoxLayout(watch_page)
        watch_layout.setContentsMargins(0, 0, 0, 0)
        watch_layout.setSpacing(10)

        info_bar = QFrame()
        info_bar.setObjectName("videoWatchInfo")
        info_bar.setFixedHeight(58)
        info_layout = QHBoxLayout(info_bar)
        info_layout.setContentsMargins(16, 0, 16, 0)
        info_layout.setSpacing(12)
        info_text = QVBoxLayout()
        info_text.setSpacing(2)
        self.watch_title = QLabel("")
        self.watch_title.setObjectName("videoWatchTitle")
        self.watch_subtitle = QLabel("")
        self.watch_subtitle.setObjectName("videoWatchSubtitle")
        info_text.addWidget(self.watch_title)
        info_text.addWidget(self.watch_subtitle)
        info_layout.addLayout(info_text, stretch=1)
        self.watch_badge = QLabel("")
        self.watch_badge.setObjectName("videoWatchBadge")
        info_layout.addWidget(self.watch_badge, alignment=Qt.AlignmentFlag.AlignVCenter)
        watch_layout.addWidget(info_bar)

        main_row = QHBoxLayout()
        main_row.setContentsMargins(0, 0, 0, 0)
        main_row.setSpacing(10)

        stage = QFrame()
        stage.setObjectName("videoStage")
        stage_layout = QVBoxLayout(stage)
        stage_layout.setContentsMargins(0, 0, 0, 0)
        self.player = HlsPlayer(self)
        self.player.view().setMinimumSize(480, 270)
        # 播放器与提示层共用一块舞台：加载/失败时不再只剩一块黑屏。
        self.stage_stack = QStackedLayout()
        self.stage_stack.addWidget(self.player.view())
        self.stage_hint = QLabel("正在准备播放…")
        self.stage_hint.setObjectName("videoStageHint")
        self.stage_hint.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.stage_hint.setWordWrap(True)
        self.stage_stack.addWidget(self.stage_hint)
        stage_layout.addLayout(self.stage_stack, stretch=1)
        main_row.addWidget(stage, stretch=1)

        queue = QFrame()
        queue.setObjectName("videoQueue")
        queue.setFixedWidth(260)
        queue_layout = QVBoxLayout(queue)
        queue_layout.setContentsMargins(12, 12, 12, 12)
        queue_layout.setSpacing(8)
        queue_header = QHBoxLayout()
        queue_header.setContentsMargins(0, 0, 0, 0)
        queue_header.setSpacing(6)
        self.queue_title = QLabel("选集")
        self.queue_title.setObjectName("queueTitle")
        self.queue_count = QLabel("")
        self.queue_count.setObjectName("queueCount")
        queue_header.addWidget(self.queue_title)
        queue_header.addWidget(self.queue_count)
        queue_header.addStretch(1)
        queue_layout.addLayout(queue_header)
        self.episode_list = QListWidget()
        self.episode_list.setObjectName("episodeList")
        self.episode_list.itemClicked.connect(self._on_episode_clicked)
        queue_layout.addWidget(self.episode_list, stretch=1)
        self.queue_hint = QLabel("点击剧集切换播放")
        self.queue_hint.setObjectName("queueHint")
        queue_layout.addWidget(self.queue_hint)
        main_row.addWidget(queue)
        watch_layout.addLayout(main_row, stretch=1)
        self.stack.addWidget(watch_page)
        root.addWidget(self.stack, stretch=1)

        # 控制条：上排进度，下排信息与按钮。
        bar = QFrame()
        bar.setObjectName("playerBar")
        bar.setFixedHeight(96)
        bar_layout = QVBoxLayout(bar)
        bar_layout.setContentsMargins(16, 8, 14, 8)
        bar_layout.setSpacing(6)

        progress_row = QHBoxLayout()
        progress_row.setContentsMargins(0, 0, 0, 0)
        progress_row.setSpacing(10)
        self.elapsed_label = QLabel("00:00")
        self.elapsed_label.setObjectName("timeLabel")
        self.seek_slider = QSlider(Qt.Orientation.Horizontal)
        self.seek_slider.setObjectName("videoSeek")
        self.seek_slider.setRange(0, 1)
        self.seek_slider.setSingleStep(1000)
        self.seek_slider.setPageStep(10000)
        self.seek_slider.sliderMoved.connect(self.player.seek)
        self.total_label = QLabel("00:00")
        self.total_label.setObjectName("timeLabel")
        progress_row.addWidget(self.elapsed_label)
        progress_row.addWidget(self.seek_slider, stretch=1)
        progress_row.addWidget(self.total_label)
        bar_layout.addLayout(progress_row)

        control_row = QHBoxLayout()
        control_row.setContentsMargins(0, 0, 0, 0)
        control_row.setSpacing(12)
        self.track_title = QLabel("未播放")
        self.track_title.setObjectName("trackTitle")
        self.track_subtitle = QLabel("")
        self.track_subtitle.setObjectName("trackSubtitle")
        info = QVBoxLayout()
        info.setSpacing(1)
        info.addWidget(self.track_title)
        info.addWidget(self.track_subtitle)
        control_row.addLayout(info, stretch=1)
        self.play_toggle = QPushButton("▶")
        self.play_toggle.setObjectName("playButton")
        self.play_toggle.setFixedSize(38, 38)
        self.play_toggle.clicked.connect(self._toggle_play)
        control_row.addWidget(self.play_toggle)
        self.function_slot = VideoFunctionSlot()
        control_row.addWidget(self.function_slot)
        bar_layout.addLayout(control_row)
        self.player_bar = bar
        bar.hide()
        root.addWidget(bar)

        self._cover_loader = _CoverLoader(self)
        self._cover_loader.coverLoaded.connect(self._on_cover_loaded)

        self._playing = False
        self._seeking = False
        self.player.positionChanged.connect(self._on_position)
        self.player.durationChanged.connect(self._on_duration)
        self.player.stateChanged.connect(self._on_player_state)
        self.player.playbackError.connect(self._on_player_error)
        self.seek_slider.sliderPressed.connect(self._on_seek_started)
        self.seek_slider.sliderReleased.connect(self._on_seek_finished)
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
        self._seeking = False
        self.play_toggle.setText("▶")
        self.stage_hint.setText("正在准备播放…")
        self.stage_stack.setCurrentWidget(self.stage_hint)

    def show_notice(self, message: str) -> None:
        """在搜索态给出非阻塞提示（例如该源未返回剧集）。"""
        self.search_status.setText(message)
        self.search_status.show()

    def set_source_names(self, names: dict[str, str]) -> None:
        """源 id → 展示名，用于结果条目标注来自哪个采集站。"""
        self._source_names = dict(names)
        for group in self._groups:
            card = self._cards.get(group.key)
            if card is not None:
                card.update_group(group, self._source_names)
                self._refresh_row_size(group.key)

    def set_searching(self, keyword: str, source_count: int) -> None:
        """开始一次多源聚合搜索：清空上一轮结果，不保留旧行。"""
        self._keyword = keyword
        self._source_count = source_count
        self._reset_results()
        self._failed_sources.clear()
        self.failure_label.hide()
        if source_count:
            self.search_status.setText(f"正在聚合搜索 {source_count} 个视频源…")
        else:
            self.search_status.setText("没有可用的视频源，请在设置中添加或导入 sources/video 订阅")
        self.search_status.show()

    def set_search_done(self, total: int) -> None:
        """整轮搜索结束，汇总提示。"""
        if not self.search_status.isVisible():
            return
        suffix = f" · {self._source_count} 个源" if self._source_count else ""
        self.search_status.setText(f"共找到 {total} 条结果{suffix}")

    def add_failed_source(self, source_key: str) -> None:
        """记录失败源，在结果页顶部非阻塞提示。"""
        name = self._source_names.get(source_key, source_key)
        if name and name not in self._failed_sources:
            self._failed_sources.append(name)
            names = "、".join(self._failed_sources[:8])
            if len(self._failed_sources) > 8:
                names += f" 等 {len(self._failed_sources)} 个源"
            self.failure_label.setText(f"部分视频源暂时无响应：{names}")
            self.failure_label.show()

    # ---------- 结果页 ----------

    def _reset_results(self) -> None:
        """只在开始新一轮搜索时清空结果行。"""
        self.result_list.clear()
        self._cards.clear()
        self._items.clear()
        self._row_keys.clear()
        self._groups.clear()
        self._all_items.clear()
        self._expanded.clear()
        self._visible_count = _RESULT_PAGE_SIZE
        self.hero.show()
        self.result_header.hide()
        self.result_list.hide()
        self.more_button.hide()

    def show_results(self, items: list[MediaItem]) -> None:
        """增量更新结果：已有卡片原地刷新，新结果追加，不重排已有行。"""
        if not items and self._groups:
            self._reset_results()
            return
        self._all_items = list(items)
        self._groups = aggregate_results(self._all_items, keyword=self._keyword)
        self._sync_filter_options()

        if not self._row_keys:
            ordered = self._filtered_groups()
            for group in ordered:
                self._add_group(group)
            self._row_keys = [group.key for group in ordered]
        else:
            valid = {group.key for group in self._groups}
            for key in list(self._row_keys):
                if key not in valid:
                    self._remove_group(key)
            for group in self._groups:
                card = self._cards.get(group.key)
                if card is None:
                    self._add_group(group)
                    self._row_keys.append(group.key)
                else:
                    card.update_group(group, self._source_names)
                    self._refresh_row_size(group.key)
        self._apply_visibility()
        self._update_header()

    def _add_group(self, group: VideoGroup) -> None:
        card = _ResultCard(
            group, self._source_names, group.key in self._expanded,
            self._cover_loader.pixmap(group.cover), self.result_list,
        )
        card.playRequested.connect(self.sourceRequested.emit)
        card.toggleRequested.connect(self._on_toggle_source)
        item = QListWidgetItem(self.result_list)
        item.setData(Qt.ItemDataRole.UserRole, group.primary)
        item.setData(Qt.ItemDataRole.UserRole + 1, group.key)
        self.result_list.setItemWidget(item, card)
        item.setSizeHint(self._card_size(card))
        self._cards[group.key] = card
        self._items[group.key] = item
        if group.cover:
            self._cover_loader.load(group.cover)

    def _remove_group(self, key: str) -> None:
        item = self._items.pop(key, None)
        if item is not None:
            row = self.result_list.row(item)
            if row >= 0:
                self.result_list.takeItem(row)
            item.deleteLater()
        card = self._cards.pop(key, None)
        if card is not None:
            card.deleteLater()
        if key in self._row_keys:
            self._row_keys.remove(key)
        self._expanded.discard(key)

    def _apply_visibility(self) -> None:
        allowed = {group.key for group in self._filtered_groups()[:self._visible_count]}
        for key, item in self._items.items():
            item.setHidden(key not in allowed)

    def _update_header(self) -> None:
        groups = self._filtered_groups()
        total_items = sum(len(group.items) for group in groups)
        has_results = bool(self._all_items)
        self.hero.setHidden(has_results)
        self.result_header.setVisible(has_results)
        self.result_list.setVisible(has_results)
        self.more_button.setVisible(has_results and len(groups) > self._visible_count)
        if has_results:
            self.result_heading.setText(f"“{self._keyword}” 的搜索结果")
            self.result_summary.setText(
                f"{len(groups)} 部影片 · {total_items} 条结果"
                + (f" · {self._source_count} 个源" if self._source_count else "")
            )

    def _sync_filter_options(self) -> None:
        sources = sorted({
            item.source for group in self._groups for item in group.items if item.source
        }, key=lambda key: self._source_names.get(key, key))
        current = self.source_filter.currentData() or ""
        self.source_filter.blockSignals(True)
        self.source_filter.clear()
        self.source_filter.addItem("全部来源", "")
        for key in sources:
            self.source_filter.addItem(self._source_names.get(key, key), key)
        index = self.source_filter.findData(current)
        self.source_filter.setCurrentIndex(max(0, index))
        self.source_filter.blockSignals(False)
        self._filter_source = str(self.source_filter.currentData() or "")

    def _filtered_groups(self) -> list[VideoGroup]:
        groups = self._groups
        if self._filter_source:
            groups = [
                group for group in groups
                if any(item.source == self._filter_source for item in group.items)
            ]
        return sort_groups(groups, self._sort_mode, self._keyword)  # type: ignore[arg-type]

    def _rebuild_cards(self) -> None:
        """用户主动切换排序/筛选/加载更多时才重排行，且不重建卡片。"""
        ordered = self._filtered_groups()
        keys = [group.key for group in ordered[:self._visible_count]]
        for index, key in enumerate(keys):
            group = next((g for g in self._groups if g.key == key), None)
            item = self._items.get(key)
            if item is None and group is not None:
                self._add_group(group)
                item = self._items[key]
            if item is None:
                continue
            row = self.result_list.row(item)
            if row < 0:
                self.result_list.addItem(item)
                row = self.result_list.row(item)
            if row != index:
                taken = self.result_list.takeItem(row)
                self.result_list.insertItem(index, taken)
                self.result_list.setItemWidget(taken, self._cards[key])
        for key, item in self._items.items():
            item.setHidden(key not in keys)
        self._row_keys = keys + [key for key in self._row_keys if key not in keys]
        self._update_header()

    def _card_size(self, card: _ResultCard) -> Any:
        from PySide6.QtCore import QSize
        return QSize(max(360, self.result_list.viewport().width() - 14), card.height_hint())

    def _refresh_row_size(self, key: str) -> None:
        card = self._cards.get(key)
        item = self._items.get(key)
        if card is not None and item is not None:
            item.setSizeHint(self._card_size(card))

    def _on_toggle_source(self, key: str) -> None:
        """展开/收起只改当前卡片，不重建列表。"""
        card = self._cards.get(key)
        if card is None:
            return
        expanded = key not in self._expanded
        if expanded:
            self._expanded.add(key)
        else:
            self._expanded.discard(key)
        card.set_expanded(expanded)
        QTimer.singleShot(0, lambda: self._refresh_row_size(key))

    def _on_cover_loaded(self, url: str, pixmap: QPixmap) -> None:
        for card in self._cards.values():
            if card.group.cover == url:
                card.set_cover(pixmap)

    def _on_filter_changed(self, _text: str) -> None:
        self._filter_source = str(self.source_filter.currentData() or "")
        self._visible_count = _RESULT_PAGE_SIZE
        self._rebuild_cards()

    def _on_sort_changed(self, _index: int) -> None:
        self._sort_mode = str(self.sort_combo.currentData() or "relevance")
        self._visible_count = _RESULT_PAGE_SIZE
        self._rebuild_cards()

    def _show_more(self) -> None:
        self._visible_count += _RESULT_PAGE_SIZE
        self._rebuild_cards()

    def show_episodes(self, media: MediaItem, episodes: list[Episode]) -> None:
        self._current = media
        self._episodes = episodes
        self.watch_title.setText(media.title)
        subtitle = " · ".join(
            bit for bit in (media.category, media.year, media.remarks) if bit
        )
        self.watch_subtitle.setText(subtitle or "影视播放")
        self.watch_badge.setText(
            self._source_names.get(media.source, media.source) or "视频源"
        )
        self.queue_title.setText("选集")
        self.queue_count.setText(f"{len(episodes)} 集")
        self.episode_list.clear()
        for episode in episodes:
            item = QListWidgetItem(episode.title)
            item.setData(Qt.ItemDataRole.UserRole, episode)
            self.episode_list.addItem(item)
        self._in_watch = True
        self.stack.setCurrentIndex(_WATCH_PAGE)
        self.player_bar.show()
        self.back_button.show()
        self.stage_hint.setText("正在准备播放…")
        self.stage_stack.setCurrentWidget(self.stage_hint)
        self.seek_slider.setValue(0)
        self.seek_slider.setMaximum(1)
        self.elapsed_label.setText("00:00")
        self.total_label.setText("00:00")
        self._playing = False
        self.play_toggle.setText("▶")
        if episodes:
            self.episode_list.setCurrentRow(0)

    def play(self, url: str, headers: dict[str, str] | None = None) -> None:
        if not self._in_watch:
            return
        self.stage_hint.setText("正在加载视频…")
        self.stage_stack.setCurrentWidget(self.player.view())
        self.player.load(url, headers)
        self._playing = True
        self.play_toggle.setText("⏸")

    def current_media(self) -> MediaItem | None:
        return self._current

    def episodes(self) -> list[Episode]:
        return list(self._episodes)

    def is_watching(self) -> bool:
        return self._in_watch

    # ---------- 交互 ----------

    def _on_result_clicked(self, item: QListWidgetItem) -> None:
        media = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(media, MediaItem):
            self.sourceRequested.emit(media)

    def _on_episode_clicked(self, item: QListWidgetItem) -> None:
        episode = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(episode, Episode):
            self.episodeRequested.emit(episode)

    def _toggle_play(self) -> None:
        self._playing = not self._playing
        if self._playing:
            self.player.play()
        else:
            self.player.pause()
        self.play_toggle.setText("⏸" if self._playing else "▶")

    def _on_player_state(self, state: str) -> None:
        """Web 层是播放状态的权威来源，避免按钮和真实状态相反。"""
        self._playing = state == "playing"
        self.play_toggle.setText("⏸" if self._playing else "▶")

    def _on_player_error(self, message: str) -> None:
        self._playing = False
        self.play_toggle.setText("▶")
        self.stage_hint.setText(f"播放失败：{message}\n可换一个来源或稍后重试")
        self.stage_stack.setCurrentWidget(self.stage_hint)

    def _on_seek_started(self) -> None:
        self._seeking = True

    def _on_seek_finished(self) -> None:
        self._seeking = False

    def _on_position(self, ms: int) -> None:
        seconds = max(0, int(ms // 1000))
        self.elapsed_label.setText(f"{seconds // 60:02d}:{seconds % 60:02d}")
        if not self._seeking:
            self.seek_slider.setValue(max(0, int(ms)))

    def _on_duration(self, ms: int) -> None:
        seconds = max(0, int(ms // 1000))
        self.total_label.setText(f"{seconds // 60:02d}:{seconds % 60:02d}")
        if ms > 0:
            self.seek_slider.setMaximum(int(ms))
