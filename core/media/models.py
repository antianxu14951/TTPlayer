"""统一媒体模型：音乐 / 视频 / 动漫共用的数据结构。

所有外部源（CMS 采集站、番剧规则、本地曲库）都必须先归一化成这里的类型，
UI 只认识这些类型。字段设计刻意保持宽松：源站的额外信息放进 ``payload``，
避免每加一个源就改一次数据库 schema。
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import Enum
from typing import Any


class MediaKind(str, Enum):
    """三种播放模式对应的媒体类型。字符串值可直接写进数据库。"""

    MUSIC = "music"
    VIDEO = "video"
    ANIME = "anime"


@dataclass
class MediaItem:
    """一个可播放条目（电影、剧集、番剧的顶层条目）。"""

    id: str
    kind: MediaKind
    title: str
    source: str = ""
    cover: str = ""
    year: str = ""
    area: str = ""
    category: str = ""
    remarks: str = ""
    description: str = ""
    payload: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "kind": self.kind.value if isinstance(self.kind, MediaKind) else str(self.kind),
            "title": self.title,
            "source": self.source,
            "cover": self.cover,
            "year": self.year,
            "area": self.area,
            "category": self.category,
            "remarks": self.remarks,
            "description": self.description,
            "payload": self.payload,
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> MediaItem:
        kind_raw = raw.get("kind", MediaKind.VIDEO.value)
        try:
            kind = MediaKind(str(kind_raw))
        except ValueError:
            kind = MediaKind.VIDEO
        payload = raw.get("payload")
        return cls(
            id=str(raw.get("id", "") or ""),
            kind=kind,
            title=str(raw.get("title", "") or ""),
            source=str(raw.get("source", "") or ""),
            cover=str(raw.get("cover", "") or ""),
            year=str(raw.get("year", "") or ""),
            area=str(raw.get("area", "") or ""),
            category=str(raw.get("category", "") or ""),
            remarks=str(raw.get("remarks", "") or ""),
            description=str(raw.get("description", "") or ""),
            payload=dict(payload) if isinstance(payload, dict) else {},
        )


@dataclass
class Episode:
    """一集：``media_id`` 指向 MediaItem，``url`` 可能是分集网页或直链。"""

    id: str
    media_id: str
    title: str
    url: str
    index: int = 0
    line: str = ""
    headers: dict[str, str] = field(default_factory=dict)
    payload: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "media_id": self.media_id,
            "title": self.title,
            "url": self.url,
            "index": self.index,
            "line": self.line,
            "headers": self.headers,
            "payload": self.payload,
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> Episode:
        headers = raw.get("headers")
        payload = raw.get("payload")
        try:
            index = int(raw.get("index", 0) or 0)
        except (TypeError, ValueError):
            index = 0
        return cls(
            id=str(raw.get("id", "") or ""),
            media_id=str(raw.get("media_id", "") or ""),
            title=str(raw.get("title", "") or ""),
            url=str(raw.get("url", "") or ""),
            index=index,
            line=str(raw.get("line", "") or ""),
            headers={str(k): str(v) for k, v in headers.items()} if isinstance(headers, dict) else {},
            payload=dict(payload) if isinstance(payload, dict) else {},
        )


class ProgressStatus(str, Enum):
    """观看状态。"""

    UNWATCHED = "unwatched"
    WATCHING = "watching"
    FINISHED = "finished"


@dataclass
class MediaProgress:
    """一条续播进度。主键是 ``(kind, media_id, episode_id)``。"""

    kind: MediaKind
    media_id: str
    episode_id: str
    position_ms: int = 0
    duration_ms: int = 0
    status: ProgressStatus = ProgressStatus.WATCHING
    updated_at: float = 0.0

    def to_dict(self) -> dict[str, Any]:
        return {
            "kind": self.kind.value if isinstance(self.kind, MediaKind) else str(self.kind),
            "media_id": self.media_id,
            "episode_id": self.episode_id,
            "position_ms": self.position_ms,
            "duration_ms": self.duration_ms,
            "status": self.status.value if isinstance(self.status, ProgressStatus) else str(self.status),
            "updated_at": self.updated_at,
        }

    @classmethod
    def from_dict(cls, raw: dict[str, Any]) -> MediaProgress:
        try:
            kind = MediaKind(str(raw.get("kind", MediaKind.VIDEO.value)))
        except ValueError:
            kind = MediaKind.VIDEO
        try:
            status = ProgressStatus(str(raw.get("status", ProgressStatus.WATCHING.value)))
        except ValueError:
            status = ProgressStatus.WATCHING
        return cls(
            kind=kind,
            media_id=str(raw.get("media_id", "") or ""),
            episode_id=str(raw.get("episode_id", "") or ""),
            position_ms=int(raw.get("position_ms", 0) or 0),
            duration_ms=int(raw.get("duration_ms", 0) or 0),
            status=status,
            updated_at=float(raw.get("updated_at", 0) or 0),
        )
