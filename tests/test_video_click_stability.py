"""结果页点击稳定性：点第 N 行只影响第 N 行，增量结果不挪动已有行。"""
from __future__ import annotations

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtCore import Qt  # noqa: E402
from PySide6.QtWidgets import QApplication  # noqa: E402

from core.media.models import MediaItem, MediaKind  # noqa: E402
from ui.views.video_view import VideoView  # noqa: E402


def _item(title: str, source: str, remarks: str = "全24集") -> MediaItem:
    return MediaItem(
        id=f"{source}:{title}", kind=MediaKind.VIDEO, title=title,
        source=source, year="2024", category="国产剧", remarks=remarks,
    )


def _row_keys(view: VideoView) -> list[str]:
    return [
        str(view.result_list.item(row).data(Qt.ItemDataRole.UserRole + 1))
        for row in range(view.result_list.count())
        if not view.result_list.item(row).isHidden()
    ]


def main() -> int:
    app = QApplication.instance() or QApplication([])
    view = VideoView()
    view.show()
    view.set_source_names({"s1": "一号源", "s2": "二号源", "s3": "三号源"})
    view.set_searching("测试", 3)

    items = [
        _item(name, source)
        for name in ("A片", "B片", "C片")
        for source in ("s1", "s2", "s3")
    ]
    view.show_results(items)
    app.processEvents()
    keys = _row_keys(view)
    assert keys == ["A片|2024", "B片|2024", "C片|2024"], keys
    cards = dict(view._cards)
    print("initial rows:", keys)

    emitted: list[MediaItem] = []
    view.sourceRequested.connect(emitted.append)

    # 点第二行的展开按钮：只有第二行展开，且不能误触发播放
    second = cards["B片|2024"]
    assert second.expand_button is not None
    second.expand_button.click()
    app.processEvents()
    assert second.is_expanded() and second.sources_panel.isVisible()
    assert not cards["A片|2024"].is_expanded()
    assert not cards["C片|2024"].is_expanded()
    assert not emitted, "展开按钮误触发了播放"
    assert all(view._cards[key] is cards[key] for key in keys), "展开时重建了卡片"
    assert _row_keys(view) == keys, "展开时行顺序变了"
    print("expand affects only clicked row: OK")

    # 点第二行里的来源播放按钮：发射的必须是该行的来源
    button, expected = second._play_buttons[2]
    button.click()
    assert len(emitted) == 1 and emitted[0].id == expected.id, emitted[0].id
    print("source play targets correct item: OK")

    # 增量结果：已有卡片原地更新，新影片追加到末尾，不重排
    extra = items + [_item("D片", "s1")] + [_item("A片", "s4")]
    view.set_source_names({**view._source_names, "s4": "四号源"})
    view.show_results(extra)
    app.processEvents()
    grown_keys = _row_keys(view)
    assert grown_keys[:3] == keys, grown_keys
    assert grown_keys[-1] == "D片|2024", grown_keys
    assert view._cards["A片|2024"] is cards["A片|2024"], "增量结果重建了已有卡片"
    assert view._cards["B片|2024"] is cards["B片|2024"]
    assert view._cards["B片|2024"].is_expanded(), "增量结果丢失了展开状态"
    print("incremental results keep row identity and order: OK")

    # 用户主动切换排序才重排，卡片仍然不重建
    assert view._cards["A片|2024"] is cards["A片|2024"]
    view.sort_combo.setCurrentIndex(1)
    app.processEvents()
    assert view._cards["A片|2024"] is cards["A片|2024"], "排序时重建了卡片"
    assert set(_row_keys(view)) == set(grown_keys)
    print("explicit sort reorders without recreating cards: OK")

    # 单源卡使用显式播放按钮
    view.set_searching("单机", 1)
    view.show_results([_item("独播片", "s1")])
    app.processEvents()
    single = view.result_list.itemWidget(view.result_list.item(0))
    assert single.single_play_button is not None
    single.single_play_button.click()
    assert emitted[-1].title == "独播片"
    print("single-source explicit play: OK")

    print("video click stability PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
