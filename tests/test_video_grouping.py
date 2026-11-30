"""视频搜索结果页：LibreTV 式跨源聚合、归类筛选与卡片展开验证。"""
from __future__ import annotations

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PySide6.QtWidgets import QApplication  # noqa: E402

from core.media.models import MediaItem, MediaKind  # noqa: E402
from core.video.grouping import aggregate_results, sort_groups  # noqa: E402
from ui.views.video_view import VideoView  # noqa: E402


def _item(title: str, source: str, *, year: str = "2024", remarks: str = "全34集") -> MediaItem:
    return MediaItem(
        id=f"{source}:{title}",
        kind=MediaKind.VIDEO,
        title=title,
        source=source,
        year=year,
        area="中国大陆",
        category="剧集",
        remarks=remarks,
        description="<p>测试简介</p>",
    )


def main() -> int:
    # 纯数据聚合
    items = [
        _item("庆余年", "src_a", remarks="全34集"),
        _item("庆余年", "src_b", remarks="更新至34集"),
        _item("庆余年", "src_c", remarks="完结"),
        _item("庆余年", "src_a", year="2019", remarks="全46集"),
        _item("繁花", "src_b"),
    ]
    groups = aggregate_results(items, keyword="庆余年")
    assert len(groups) == 3, [g.key for g in groups]
    qing = next(g for g in groups if g.title == "庆余年" and g.year == "2024")
    assert len(qing.items) == 3
    assert qing.remarks == "全34集", qing.remarks
    assert groups[0].key == qing.key, "精确命中应排在最前"
    assert [g.title for g in sort_groups(groups, "sources")][0] == "庆余年"
    assert sort_groups(groups, "year")[0].year == "2024"
    print("aggregate + sort: OK")

    app = QApplication.instance() or QApplication([])
    view = VideoView()
    view.show()
    view.set_source_names({"src_a": "A 站", "src_b": "B 站", "src_c": "C 站"})
    view.set_searching("庆余年", 3)
    view.show_results(items)
    app.processEvents()

    assert view.result_header.isVisible()
    assert view.result_list.count() == 3
    assert "3 部影片" in view.result_summary.text()
    card = view.result_list.itemWidget(view.result_list.item(0))
    assert card is not None
    assert not card.sources_panel.isVisible() or len(card.group.items) == 1
    print("result header + cards: OK")

    # 多源卡展开后列出各来源，且卡片高度增加
    multi_key = qing.key
    view._on_toggle_source(multi_key)
    app.processEvents()
    card = next(c for c in view._cards.values() if c.group.key == multi_key)
    assert card.sources_panel.isVisible()
    assert card.sources_panel.layout().count() == 3
    assert card.height_hint() > 118
    print("source expansion: OK")

    # 点击来源行内的播放按钮，发出对应 MediaItem
    emitted: list[MediaItem] = []
    view.sourceRequested.connect(emitted.append)
    button, expected = card._play_buttons[1]
    button.click()
    assert emitted and emitted[0].id == expected.id
    print("source selection: OK")

    # 按来源筛选：只保留含该来源的影片组
    index = view.source_filter.findData("src_a")
    assert index >= 0
    def visible_rows() -> int:
        return sum(
            1 for row in range(view.result_list.count())
            if not view.result_list.item(row).isHidden()
        )

    view.source_filter.setCurrentIndex(index)
    app.processEvents()
    assert visible_rows() == 2, visible_rows()
    view.source_filter.setCurrentIndex(0)
    app.processEvents()
    assert visible_rows() == 3, visible_rows()
    print("source filter: OK")

    # 失败源提示不影响结果
    view.add_failed_source("src_b")
    assert view.failure_label.isVisible()
    assert view.result_list.count() == 3
    print("failure notice: OK")

    print("video grouping UI PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
