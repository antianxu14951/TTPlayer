"""v2.0 三模式设置：视频源管理、番剧规则管理、播放设置。

独立于既有 SettingsDialog，避免音乐设置回归。
"""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

from PySide6.QtWidgets import (
    QCheckBox, QDialog, QDialogButtonBox, QFileDialog, QFormLayout, QFrame,
    QHBoxLayout, QInputDialog, QLabel, QLineEdit, QListWidget, QListWidgetItem,
    QMessageBox, QPushButton, QSpinBox, QTabWidget, QVBoxLayout, QWidget,
)

from config.settings import (
    load_anime_rules, load_config, load_video_sources, save_anime_rule,
    save_config, save_video_source, delete_anime_rule, delete_video_source,
)
from core.video.source_bundle import sync_video_source_bundles


class MediaSettingsDialog(QDialog):
    """视频源 / 番剧规则 / 播放设置三页签。"""

    def __init__(self, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.setWindowTitle("视频与动漫设置")
        self.setMinimumSize(720, 520)
        sync_video_source_bundles()
        self._video_sources = [dict(s) for s in load_video_sources()]
        self._anime_rules = [dict(r) for r in load_anime_rules()]
        self._config = dict(load_config())
        self._build_ui()
        self._load_lists()

    def _build_ui(self) -> None:
        root = QVBoxLayout(self)
        tabs = QTabWidget()
        tabs.addTab(self._video_page(), "视频源")
        tabs.addTab(self._anime_page(), "番剧规则")
        tabs.addTab(self._playback_page(), "播放设置")
        root.addWidget(tabs)
        buttons = QDialogButtonBox(
            QDialogButtonBox.StandardButton.Ok | QDialogButtonBox.StandardButton.Cancel
        )
        buttons.accepted.connect(self.accept)
        buttons.rejected.connect(self.reject)
        root.addWidget(buttons)

    def _video_page(self) -> QWidget:
        page = QWidget()
        layout = QHBoxLayout(page)
        self.video_list = QListWidget()
        layout.addWidget(self.video_list)
        form_host = QFrame()
        form = QFormLayout(form_host)
        self.video_name = QLineEdit()
        self.video_url = QLineEdit()
        self.video_detail = QLineEdit()
        self.video_enabled = QCheckBox("启用")
        self.video_enabled.setChecked(True)
        self.video_adult = QCheckBox("成人源")
        form.addRow("名称", self.video_name)
        form.addRow("API 地址", self.video_url)
        form.addRow("详情页根地址", self.video_detail)
        form.addRow("", self.video_enabled)
        form.addRow("", self.video_adult)
        actions = QHBoxLayout()
        add = QPushButton("添加")
        add.clicked.connect(self._add_video)
        save = QPushButton("保存")
        save.clicked.connect(self._save_video)
        remove = QPushButton("删除")
        remove.clicked.connect(self._remove_video)
        actions.addWidget(add)
        actions.addWidget(save)
        actions.addWidget(remove)
        form.addRow(actions)
        note = QLabel(
            "sources/video/*.json 订阅会自动导入；数组内每个 URL 都是一个独立源。\n"
            "订阅源以文件为准，手动修改会在下次启动时被覆盖。"
        )
        note.setWordWrap(True)
        form.addRow(note)
        layout.addWidget(form_host)
        self.video_list.itemClicked.connect(self._load_video)
        return page

    def _anime_page(self) -> QWidget:
        page = QWidget()
        layout = QHBoxLayout(page)
        self.anime_list = QListWidget()
        layout.addWidget(self.anime_list)
        form_host = QFrame()
        form = QFormLayout(form_host)
        self.anime_name = QLineEdit()
        self.anime_payload = QLineEdit()
        self.anime_enabled = QCheckBox("启用")
        self.anime_enabled.setChecked(True)
        form.addRow("名称", self.anime_name)
        form.addRow("规则 JSON", self.anime_payload)
        form.addRow("", self.anime_enabled)
        actions = QHBoxLayout()
        add = QPushButton("添加")
        add.clicked.connect(self._add_anime)
        save = QPushButton("保存")
        save.clicked.connect(self._save_anime)
        remove = QPushButton("删除")
        remove.clicked.connect(self._remove_anime)
        import_btn = QPushButton("导入 JSON…")
        import_btn.clicked.connect(self._import_anime)
        actions.addWidget(add)
        actions.addWidget(save)
        actions.addWidget(remove)
        actions.addWidget(import_btn)
        form.addRow(actions)
        layout.addWidget(form_host)
        self.anime_list.itemClicked.connect(self._load_anime)
        return page

    def _playback_page(self) -> QWidget:
        page = QWidget()
        form = QFormLayout(page)
        self.max_pages = QSpinBox()
        self.max_pages.setRange(1, 50)
        self.max_pages.setValue(int(self._config.get("video_search_max_pages", 5)))
        self.timeout_ms = QSpinBox()
        self.timeout_ms.setRange(2000, 60000)
        self.timeout_ms.setSingleStep(1000)
        self.timeout_ms.setValue(int(self._config.get("video_source_timeout_ms", 10000)))
        self.filter_adult = QCheckBox("过滤成人内容")
        self.filter_adult.setChecked(bool(self._config.get("video_filter_adult", True)))
        self.autoplay = QCheckBox("自动连播")
        self.autoplay.setChecked(bool(self._config.get("player_autoplay", True)))
        self.ad_filter = QCheckBox("HLS 广告分片过滤（实验性）")
        self.ad_filter.setChecked(bool(self._config.get("player_ad_filter", False)))
        self.proxy_enabled = QCheckBox("启用本地媒体代理（解决跨域与防盗链）")
        self.proxy_enabled.setChecked(bool(self._config.get("proxy_enabled", True)))
        form.addRow("视频搜索最大页数", self.max_pages)
        form.addRow("单源超时（毫秒）", self.timeout_ms)
        form.addRow("", self.filter_adult)
        form.addRow("", self.autoplay)
        form.addRow("", self.ad_filter)
        form.addRow("", self.proxy_enabled)
        note = QLabel(
            "提示：本项目不内置任何资源站或番剧规则。请自行添加公开接口，\n"
            "并遵守当地法律法规与站点服务条款。"
        )
        note.setWordWrap(True)
        form.addRow(note)
        return page

    def _load_lists(self) -> None:
        self.video_list.clear()
        for source in self._video_sources:
            self.video_list.addItem(source.get("name", "未命名"))
        self.anime_list.clear()
        for rule in self._anime_rules:
            self.anime_list.addItem(rule.get("name", "未命名"))

    def _load_video(self, item: QListWidgetItem) -> None:
        source = self._video_sources[self.video_list.row(item)]
        self.video_name.setText(source.get("name", ""))
        self.video_url.setText(source.get("url", ""))
        self.video_detail.setText(source.get("detail", ""))
        self.video_enabled.setChecked(bool(source.get("enabled", True)))
        self.video_adult.setChecked(bool(source.get("is_adult", False)))

    def _load_anime(self, item: QListWidgetItem) -> None:
        rule = self._anime_rules[self.anime_list.row(item)]
        self.anime_name.setText(rule.get("name", ""))
        self.anime_payload.setText(json.dumps(rule.get("payload", {}), ensure_ascii=False))
        self.anime_enabled.setChecked(bool(rule.get("enabled", True)))

    def _add_video(self) -> None:
        source = {
            "id": f"video_{len(self._video_sources) + 1}_{int(__import__('time').time())}",
            "name": "新视频源", "url": "", "detail": "",
            "enabled": True, "is_adult": False,
        }
        self._video_sources.append(source)
        self._load_lists()
        self.video_list.setCurrentRow(len(self._video_sources) - 1)
        self._load_video(self.video_list.currentItem())

    def _save_video(self) -> None:
        row = self.video_list.currentRow()
        if row < 0:
            return
        self._video_sources[row].update({
            "name": self.video_name.text().strip(),
            "url": self.video_url.text().strip(),
            "detail": self.video_detail.text().strip(),
            "enabled": self.video_enabled.isChecked(),
            "is_adult": self.video_adult.isChecked(),
        })
        save_video_source(self._video_sources[row])
        self._load_lists()
        self.video_list.setCurrentRow(row)

    def _remove_video(self) -> None:
        row = self.video_list.currentRow()
        if row < 0:
            return
        delete_video_source(str(self._video_sources[row].get("id", "")))
        self._video_sources.pop(row)
        self._load_lists()

    def _add_anime(self) -> None:
        rule = {
            "id": f"rule_{len(self._anime_rules) + 1}_{int(__import__('time').time())}",
            "name": "新规则", "payload": {}, "enabled": True,
        }
        self._anime_rules.append(rule)
        self._load_lists()
        self.anime_list.setCurrentRow(len(self._anime_rules) - 1)
        self._load_anime(self.anime_list.currentItem())

    def _save_anime(self) -> None:
        row = self.anime_list.currentRow()
        if row < 0:
            return
        try:
            payload = json.loads(self.anime_payload.text() or "{}")
            if not isinstance(payload, dict):
                raise ValueError("规则必须是 JSON 对象")
        except ValueError as exc:
            QMessageBox.warning(self, "规则无效", str(exc))
            return
        self._anime_rules[row].update({
            "name": self.anime_name.text().strip(),
            "payload": payload,
            "enabled": self.anime_enabled.isChecked(),
        })
        save_anime_rule(self._anime_rules[row])
        self._load_lists()
        self.anime_list.setCurrentRow(row)

    def _remove_anime(self) -> None:
        row = self.anime_list.currentRow()
        if row < 0:
            return
        delete_anime_rule(str(self._anime_rules[row].get("id", "")))
        self._anime_rules.pop(row)
        self._load_lists()

    def _import_anime(self) -> None:
        path, _ = QFileDialog.getOpenFileName(self, "导入规则 JSON", "", "JSON 文件 (*.json)")
        if not path:
            return
        try:
            payload = json.loads(Path(path).read_text(encoding="utf-8"))
            from core.anime.service import AnimeService

            imported = AnimeService.import_rules(payload)
        except Exception as exc:  # noqa: BLE001
            QMessageBox.warning(self, "导入失败", str(exc))
            return
        for rule in imported:
            rule["id"] = f"rule_{len(self._anime_rules) + 1}_{int(__import__('time').time())}"
            self._anime_rules.append(rule)
            save_anime_rule(rule)
        self._load_lists()
        QMessageBox.information(self, "导入完成", f"已导入 {len(imported)} 条规则")

    def accept(self) -> None:  # noqa: N802 - Qt naming
        self._config["video_search_max_pages"] = self.max_pages.value()
        self._config["video_source_timeout_ms"] = self.timeout_ms.value()
        self._config["video_filter_adult"] = self.filter_adult.isChecked()
        self._config["player_autoplay"] = self.autoplay.isChecked()
        self._config["player_ad_filter"] = self.ad_filter.isChecked()
        self._config["proxy_enabled"] = self.proxy_enabled.isChecked()
        save_config(self._config)
        super().accept()
