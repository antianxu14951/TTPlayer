"""跨源搜索结果的影片级聚合（对齐 LibreTV 的 aggregateResults）。

采集站对同一部片子给出的文案详略不一（「全34集」/「完结」/「更新至34集」），
所以这里先把结果按「片名 + 年份」分桶，再推断一个统一的展示文案；
点击卡片时由用户选择具体来源，而不是把同一部剧重复列十几次。
"""
from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass, field
from typing import Iterable, Literal

from core.media.models import MediaItem
from core.video.cms import relevance

GroupSort = Literal["relevance", "sources", "year"]


@dataclass
class VideoGroup:
    """一张结果卡：一部影片 + 若干来源条目。"""

    key: str
    title: str
    items: list[MediaItem] = field(default_factory=list)
    year: str = ""
    category: str = ""
    area: str = ""
    cover: str = ""
    remarks: str = ""
    description: str = ""

    @property
    def primary(self) -> MediaItem:
        return self.items[0]

    @property
    def source_count(self) -> int:
        return len({str(item.source) for item in self.items if item.source})

    def score(self, keyword: str) -> int:
        return max((relevance(keyword, item.title) for item in self.items), default=0)


_EPISODE_RE = re.compile(r"(\d+)")


def _remark_signature(text: str) -> str:
    """把集数文案归一成可比较的签名。"""
    value = str(text or "").strip()
    if not value:
        return ""
    value = re.sub(r"(更新至|全|共|完结|已完结|集|话|期)", "", value)
    return _EPISODE_RE.sub(lambda m: f"#{int(m.group(1))}", value).strip()


def infer_group_remarks(items: Iterable[MediaItem]) -> str:
    """从各源文案推出一个统一结论，避免同剧不同来源显示互相矛盾的集数。"""
    remarks = [str(item.remarks or "").strip() for item in items]
    remarks = [value for value in remarks if value]
    if not remarks:
        return ""
    counts = Counter(_remark_signature(value) for value in remarks)
    best_signature, _ = counts.most_common(1)[0]
    if not best_signature:
        return remarks[0]
    for value in remarks:
        if _remark_signature(value) == best_signature:
            return value
    return remarks[0]


def aggregate_results(items: Iterable[MediaItem], *, keyword: str = "") -> list[VideoGroup]:
    """同名影片折叠成组；同名但年份不同的翻拍各自成组。"""
    buckets: dict[tuple[str, str], list[MediaItem]] = {}
    for item in items:
        name = str(item.title or "").strip()
        if not name:
            continue
        year = str(item.year or "").strip()
        buckets.setdefault((name, year), []).append(item)

    groups: list[VideoGroup] = []
    for (name, year), members in buckets.items():
        # 组内：标题更贴近关键词、来源名靠前的作为默认来源。
        ordered = sorted(
            members,
            key=lambda item: (-relevance(keyword, item.title), str(item.source)),
        )
        first = ordered[0]
        groups.append(VideoGroup(
            key=f"{name}|{year}",
            title=name,
            items=ordered,
            year=year,
            category=next((m.category for m in ordered if m.category), ""),
            area=next((m.area for m in ordered if m.area), ""),
            cover=next((m.cover for m in ordered if m.cover), ""),
            remarks=infer_group_remarks(ordered),
            description=next((m.description for m in ordered if m.description), ""),
        ))

    # 精确命中的片子优先；同分时有更多来源的更值得先展开。
    groups.sort(key=lambda group: (
        -group.score(keyword), -len(group.items), group.title, group.year,
    ))
    return groups


def sort_groups(groups: list[VideoGroup], mode: GroupSort, keyword: str = "") -> list[VideoGroup]:
    """结果页的排序切换，不改动原始到达顺序。"""
    ordered = list(groups)
    if mode == "sources":
        ordered.sort(key=lambda group: (
            -len(group.items), -group.score(keyword), group.title,
        ))
    elif mode == "year":
        ordered.sort(key=lambda group: group.score(keyword), reverse=True)
        ordered.sort(key=lambda group: group.year, reverse=True)
    else:
        ordered.sort(key=lambda group: (
            -group.score(keyword), -len(group.items), group.title, group.year,
        ))
    return ordered
