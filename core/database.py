"""SQLite persistence for settings, tracks and playlists.

The database is the single source of truth at rest. On startup the library is
loaded into memory once, so all UI reads stay O(1) while writes are grouped
into short transactions. Existing JSON data is migrated in place on first run.
"""
from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path
from typing import Any, Iterable

from core.models import MusicSource, Playlist, Track

SCHEMA_VERSION = 5

_PLAYBACK_FIELDS = (
    "playlist_id",
    "track_id",
    "position_ms",
    "volume",
    "audio_device_id",
)

# Schema is created incrementally at runtime, never shipped as a database file.
# Each table/index is created only when missing, and columns introduced in
# later versions are added in place. Existing rows are never deleted or
# rewritten, so upgrading keeps whatever data the user has accumulated.
_TABLE_DDL: dict[str, str] = {
    "settings": """
        CREATE TABLE IF NOT EXISTS settings (
            key   TEXT PRIMARY KEY,
            value TEXT NOT NULL
        )
    """,
    "tracks": """
        CREATE TABLE IF NOT EXISTS tracks (
            id           TEXT PRIMARY KEY,
            path         TEXT NOT NULL,
            title        TEXT NOT NULL,
            artist       TEXT NOT NULL DEFAULT '',
            album        TEXT NOT NULL DEFAULT '',
            duration_ms  INTEGER NOT NULL DEFAULT 0,
            cover_file   TEXT NOT NULL DEFAULT '',
            source       TEXT NOT NULL DEFAULT 'local',
            source_url   TEXT NOT NULL DEFAULT '',
            added_at     TEXT NOT NULL DEFAULT '',
            download_url TEXT NOT NULL DEFAULT '',
            origin_url   TEXT NOT NULL DEFAULT ''
        )
    """,
    "playlists": """
        CREATE TABLE IF NOT EXISTS playlists (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL,
            created_at TEXT NOT NULL DEFAULT ''
        )
    """,
    "playlist_tracks": """
        CREATE TABLE IF NOT EXISTS playlist_tracks (
            playlist_id TEXT NOT NULL,
            track_id    TEXT NOT NULL,
            position    INTEGER NOT NULL,
            PRIMARY KEY (playlist_id, track_id),
            FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        )
    """,
    # One row holds everything needed to restore the last listening session.
    "playback_state": """
        CREATE TABLE IF NOT EXISTS playback_state (
            id              INTEGER PRIMARY KEY CHECK (id = 1),
            playlist_id     TEXT NOT NULL DEFAULT '',
            track_id        TEXT NOT NULL DEFAULT '',
            position_ms     INTEGER NOT NULL DEFAULT 0,
            volume          REAL NOT NULL DEFAULT 0.7,
            audio_device_id TEXT NOT NULL DEFAULT '',
            updated_at      TEXT NOT NULL DEFAULT ''
        )
    """,
    # Each row is a full MusicSource serialized as JSON, so new protocol fields
    # can be added without another schema migration.
    "music_sources": """
        CREATE TABLE IF NOT EXISTS music_sources (
            id      TEXT PRIMARY KEY,
            name    TEXT NOT NULL DEFAULT '',
            enabled INTEGER NOT NULL DEFAULT 1,
            payload TEXT NOT NULL DEFAULT '{}'
        )
    """,
    # v5 · 三模式升级：视频 CMS 采集源。
    "video_sources": """
        CREATE TABLE IF NOT EXISTS video_sources (
            id             TEXT PRIMARY KEY,
            name           TEXT NOT NULL DEFAULT '',
            url            TEXT NOT NULL DEFAULT '',
            detail         TEXT NOT NULL DEFAULT '',
            enabled        INTEGER NOT NULL DEFAULT 1,
            is_adult       INTEGER NOT NULL DEFAULT 0,
            health         INTEGER NOT NULL DEFAULT 0,
            failures       INTEGER NOT NULL DEFAULT 0,
            disabled_until REAL NOT NULL DEFAULT 0,
            created_at     REAL NOT NULL DEFAULT 0
        )
    """,
    # v5 · 番剧规则：整条规则序列化进 payload，字段仅用于展示和筛选。
    "anime_rules": """
        CREATE TABLE IF NOT EXISTS anime_rules (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL DEFAULT '',
            payload    TEXT NOT NULL DEFAULT '{}',
            enabled    INTEGER NOT NULL DEFAULT 1,
            origin     TEXT NOT NULL DEFAULT '',
            version    TEXT NOT NULL DEFAULT '',
            updated_at REAL NOT NULL DEFAULT 0
        )
    """,
    # v5 · 视频/动漫续播进度。音乐仍沿用 playback_state。
    "media_progress": """
        CREATE TABLE IF NOT EXISTS media_progress (
            kind        TEXT NOT NULL,
            media_id    TEXT NOT NULL,
            episode_id  TEXT NOT NULL,
            position_ms INTEGER NOT NULL DEFAULT 0,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            status      TEXT NOT NULL DEFAULT 'watching',
            updated_at  REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, media_id, episode_id)
        )
    """,
    # v5 · 跨模式收藏。
    "media_favorites": """
        CREATE TABLE IF NOT EXISTS media_favorites (
            kind       TEXT NOT NULL,
            media_id   TEXT NOT NULL,
            title      TEXT NOT NULL DEFAULT '',
            cover      TEXT NOT NULL DEFAULT '',
            payload    TEXT NOT NULL DEFAULT '{}',
            created_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, media_id)
        )
    """,
    # v5 · 搜索历史，按模式隔离。
    "search_history": """
        CREATE TABLE IF NOT EXISTS search_history (
            kind       TEXT NOT NULL,
            keyword    TEXT NOT NULL,
            searched_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, keyword)
        )
    """,
}

_INDEX_DDL: dict[str, str] = {
    "idx_tracks_path": "CREATE INDEX IF NOT EXISTS idx_tracks_path ON tracks(path)",
    "idx_playlist_tracks_track": (
        "CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track "
        "ON playlist_tracks(track_id)"
    ),
    "idx_media_progress_media": (
        "CREATE INDEX IF NOT EXISTS idx_media_progress_media "
        "ON media_progress(kind, media_id)"
    ),
    "idx_media_favorites_kind": (
        "CREATE INDEX IF NOT EXISTS idx_media_favorites_kind "
        "ON media_favorites(kind, created_at)"
    ),
    "idx_search_history_kind": (
        "CREATE INDEX IF NOT EXISTS idx_search_history_kind "
        "ON search_history(kind, searched_at)"
    ),
}

# Columns that may be absent in a database created by an older build. Keys are
# the column definitions used by ALTER TABLE; primary-key columns are omitted
# because SQLite cannot add them after the fact.
_ADD_COLUMNS: dict[str, dict[str, str]] = {
    "tracks": {
        "artist": "TEXT NOT NULL DEFAULT ''",
        "album": "TEXT NOT NULL DEFAULT ''",
        "duration_ms": "INTEGER NOT NULL DEFAULT 0",
        "cover_file": "TEXT NOT NULL DEFAULT ''",
        "source": "TEXT NOT NULL DEFAULT 'local'",
        "source_url": "TEXT NOT NULL DEFAULT ''",
        "added_at": "TEXT NOT NULL DEFAULT ''",
        # v4 溯源字段：旧库启动时由 ensure_schema 自动补列，老数据保持空串。
        "download_url": "TEXT NOT NULL DEFAULT ''",
        "origin_url": "TEXT NOT NULL DEFAULT ''",
    },
    "playlists": {"created_at": "TEXT NOT NULL DEFAULT ''"},
    "playlist_tracks": {"position": "INTEGER NOT NULL DEFAULT 0"},
    "playback_state": {
        "playlist_id": "TEXT NOT NULL DEFAULT ''",
        "track_id": "TEXT NOT NULL DEFAULT ''",
        "position_ms": "INTEGER NOT NULL DEFAULT 0",
        "volume": "REAL NOT NULL DEFAULT 0.7",
        "audio_device_id": "TEXT NOT NULL DEFAULT ''",
        "updated_at": "TEXT NOT NULL DEFAULT ''",
    },
    "music_sources": {
        "name": "TEXT NOT NULL DEFAULT ''",
        "enabled": "INTEGER NOT NULL DEFAULT 1",
        "payload": "TEXT NOT NULL DEFAULT '{}'",
    },
}


def ensure_table(connection: Any, name: str, ddl: str) -> bool:
    """Create ``name`` only when missing; return whether it was created."""
    exists = connection.execute(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", (name,)
    ).fetchone()
    if exists is not None:
        return False
    connection.execute(ddl)
    return True


class Database:
    """Thin, synchronous SQLite wrapper used by settings and Library."""

    def __init__(self, path: Path | str) -> None:
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self._connection = sqlite3.connect(str(self.path), check_same_thread=False)
        self._connection.row_factory = sqlite3.Row
        self._connection.execute("PRAGMA journal_mode=WAL")
        self._connection.execute("PRAGMA foreign_keys=ON")
        self.ensure_schema()

    def ensure_schema(self) -> list[str]:
        """Add missing tables/indexes/columns without touching existing data.

        Called on every startup (and on every redirected connection). A user
        database is therefore upgraded in place: rows are preserved and only
        the pieces the current build needs are created.
        """
        connection = self._connection
        existing_objects = {
            str(row[0])
            for row in connection.execute(
                "SELECT name FROM sqlite_master WHERE type IN ('table', 'index')"
            )
        }
        changes: list[str] = []

        for name, ddl in _TABLE_DDL.items():
            if name not in existing_objects:
                connection.execute(ddl)
                changes.append(f"表 {name}")

        for name, ddl in _INDEX_DDL.items():
            if name not in existing_objects:
                connection.execute(ddl)
                changes.append(f"索引 {name}")

        for table, columns in _ADD_COLUMNS.items():
            present = {
                str(row[1])
                for row in connection.execute(f"PRAGMA table_info({table})")
            }
            for column, definition in columns.items():
                if column not in present:
                    connection.execute(
                        f"ALTER TABLE {table} ADD COLUMN {column} {definition}"
                    )
                    changes.append(f"字段 {table}.{column}")

        if changes:
            connection.commit()
        return changes

    def close(self) -> None:
        self._connection.close()

    # ---------- settings ----------

    def all_settings(self) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for row in self._connection.execute("SELECT key, value FROM settings"):
            result[str(row["key"])] = _decode(row["value"])
        return result

    def get_setting(self, key: str, default: Any = None) -> Any:
        row = self._connection.execute(
            "SELECT value FROM settings WHERE key = ?", (key,)
        ).fetchone()
        return _decode(row["value"]) if row is not None else default

    def set_setting(self, key: str, value: Any) -> None:
        with self._connection:
            self._connection.execute(
                "INSERT INTO settings(key, value) VALUES (?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, json.dumps(value, ensure_ascii=False)),
            )

    def set_settings(self, values: dict[str, Any]) -> None:
        with self._connection:
            self._connection.executemany(
                "INSERT INTO settings(key, value) VALUES (?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                [
                    (key, json.dumps(value, ensure_ascii=False))
                    for key, value in values.items()
                ],
            )

    def delete_setting(self, key: str) -> None:
        """删除单个设置键（用于清理已废弃的配置项）。"""
        with self._connection:
            self._connection.execute("DELETE FROM settings WHERE key = ?", (key,))

    # ---------- playback state ----------

    def load_playback_state(self) -> dict[str, Any]:
        row = self._connection.execute(
            "SELECT playlist_id, track_id, position_ms, volume, audio_device_id "
            "FROM playback_state WHERE id = 1"
        ).fetchone()
        if row is None:
            return {}
        return {
            "playlist_id": str(row["playlist_id"] or ""),
            "track_id": str(row["track_id"] or ""),
            "position_ms": int(row["position_ms"] or 0),
            "volume": float(row["volume"]),
            "audio_device_id": str(row["audio_device_id"] or ""),
        }

    def save_playback_state(self, values: dict[str, Any]) -> None:
        """Persist the latest listening session in a single upsert."""
        current = self.load_playback_state()
        current.update(
            {key: value for key, value in values.items() if key in _PLAYBACK_FIELDS}
        )
        current["volume"] = float(current.get("volume", 0.7))
        current["position_ms"] = int(current.get("position_ms", 0))
        with self._connection:
            self._connection.execute(
                "INSERT INTO playback_state(id, playlist_id, track_id, position_ms, "
                "volume, audio_device_id, updated_at) VALUES (1, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(id) DO UPDATE SET "
                "playlist_id = excluded.playlist_id, track_id = excluded.track_id, "
                "position_ms = excluded.position_ms, volume = excluded.volume, "
                "audio_device_id = excluded.audio_device_id, updated_at = excluded.updated_at",
                (
                    current.get("playlist_id", ""),
                    current.get("track_id", ""),
                    current["position_ms"],
                    current["volume"],
                    current.get("audio_device_id", ""),
                    time.time(),
                ),
            )

    def forget_playback_refs(
        self, playlist_id: str, track_ids: Iterable[str]
    ) -> None:
        """Blank out saved-session fields that point at deleted data.

        Deleting a playlist removes its rows; a stale playlist_id or track_id
        in playback_state would otherwise survive until the next save.
        """
        ids = set(track_ids)
        state = self.load_playback_state()
        if not state:
            return
        stale_playlist = state.get("playlist_id") == playlist_id
        stale_track = state.get("track_id") in ids
        if not (stale_playlist or stale_track):
            return
        if stale_playlist:
            state["playlist_id"] = ""
        if stale_track:
            state["track_id"] = ""
            state["position_ms"] = 0
        self.save_playback_state(state)

    # ---------- music sources ----------

    def load_sources(self) -> list[MusicSource]:
        sources: list[MusicSource] = []
        for row in self._connection.execute(
            "SELECT payload FROM music_sources ORDER BY rowid"
        ):
            try:
                source = MusicSource.from_dict(_decode(str(row["payload"])))
            except (TypeError, ValueError):
                continue
            if source.id:
                sources.append(source)
        return sources

    def replace_sources(self, sources: Iterable[MusicSource]) -> None:
        """Persist the full source list in one transaction, preserving order."""
        with self._connection:
            self._connection.execute("DELETE FROM music_sources")
            self._connection.executemany(
                "INSERT INTO music_sources(id, name, enabled, payload) VALUES (?, ?, ?, ?)",
                [
                    (
                        source.id,
                        source.name,
                        1 if source.enabled else 0,
                        json.dumps(source.to_dict(), ensure_ascii=False),
                    )
                    for source in sources
                ],
            )

    # ---------- video sources (v5) ----------

    def load_video_sources(self) -> list[dict[str, Any]]:
        rows = []
        for row in self._connection.execute("SELECT * FROM video_sources ORDER BY rowid"):
            item = dict(row)
            item["enabled"] = bool(item.get("enabled"))
            item["is_adult"] = bool(item.get("is_adult"))
            rows.append(item)
        return rows

    def save_video_source(self, source: dict[str, Any]) -> None:
        fields = (
            "id", "name", "url", "detail", "enabled", "is_adult", "health",
            "failures", "disabled_until", "created_at",
        )
        values: list[Any] = []
        for key in fields:
            raw = source.get(key)
            if key in ("id", "name", "url", "detail"):
                values.append(str(raw or ""))
            else:
                values.append(raw)
        values[4] = 1 if source.get("enabled") else 0
        values[5] = 1 if source.get("is_adult") else 0
        values[6] = int(values[6] or 0)
        values[7] = int(values[7] or 0)
        values[8] = float(values[8] or 0)
        values[9] = float(values[9] or time.time())
        with self._connection:
            self._connection.execute(
                "INSERT INTO video_sources(" + ", ".join(fields) + ") VALUES ("
                + ", ".join("?" for _ in fields) + ") "
                "ON CONFLICT(id) DO UPDATE SET "
                + ", ".join(f"{key} = excluded.{key}" for key in fields[1:]),
                values,
            )

    def delete_video_source(self, source_id: str) -> None:
        with self._connection:
            self._connection.execute("DELETE FROM video_sources WHERE id = ?", (source_id,))

    def replace_video_sources(self, sources: list[dict[str, Any]]) -> None:
        with self._connection:
            self._connection.execute("DELETE FROM video_sources")
        for source in sources:
            self.save_video_source(source)

    # ---------- anime rules (v5) ----------

    def load_anime_rules(self) -> list[dict[str, Any]]:
        rules: list[dict[str, Any]] = []
        for row in self._connection.execute("SELECT * FROM anime_rules ORDER BY rowid"):
            item = dict(row)
            item["enabled"] = bool(item.get("enabled"))
            item["payload"] = _decode(str(item.get("payload", "{}")))
            rules.append(item)
        return rules

    def save_anime_rule(self, rule: dict[str, Any]) -> None:
        payload = json.dumps(rule.get("payload", {}), ensure_ascii=False)
        with self._connection:
            self._connection.execute(
                "INSERT INTO anime_rules(id, name, payload, enabled, origin, version, updated_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(id) DO UPDATE SET name = excluded.name, payload = excluded.payload, "
                "enabled = excluded.enabled, origin = excluded.origin, "
                "version = excluded.version, updated_at = excluded.updated_at",
                (
                    str(rule.get("id", "")), str(rule.get("name", "")), payload,
                    1 if rule.get("enabled") else 0, str(rule.get("origin", "")),
                    str(rule.get("version", "")), float(rule.get("updated_at") or time.time()),
                ),
            )

    def delete_anime_rule(self, rule_id: str) -> None:
        with self._connection:
            self._connection.execute("DELETE FROM anime_rules WHERE id = ?", (rule_id,))

    # ---------- library ----------

    def load_library(self) -> tuple[dict[str, Track], dict[str, Playlist]]:
        tracks: dict[str, Track] = {}
        for row in self._connection.execute("SELECT * FROM tracks"):
            track = Track.from_dict(dict(row))
            if track.id and track.path:
                tracks[track.id] = track

        playlists: dict[str, Playlist] = {}
        for row in self._connection.execute("SELECT * FROM playlists ORDER BY rowid"):
            playlist = Playlist(
                id=str(row["id"]),
                name=str(row["name"]),
                created_at=str(row["created_at"] or ""),
            )
            playlists[playlist.id] = playlist

        members: dict[str, list[str]] = {}
        for row in self._connection.execute(
            "SELECT playlist_id, track_id FROM playlist_tracks "
            "ORDER BY playlist_id, position"
        ):
            members.setdefault(str(row["playlist_id"]), []).append(str(row["track_id"]))
        for playlist_id, track_ids in members.items():
            if playlist_id in playlists:
                playlists[playlist_id].track_ids = [
                    track_id for track_id in track_ids if track_id in tracks
                ]
        return tracks, playlists

    def replace_library(
        self, tracks: Iterable[Track], playlists: Iterable[Playlist]
    ) -> None:
        """Atomically persist the full in-memory library in one transaction."""
        track_list = list(tracks)
        playlist_list = list(playlists)
        with self._connection:
            self._connection.execute("DELETE FROM playlist_tracks")
            self._connection.execute("DELETE FROM playlists")
            self._connection.execute("DELETE FROM tracks")
            self._connection.executemany(
                "INSERT INTO tracks(id, path, title, artist, album, duration_ms, "
                "cover_file, source, source_url, added_at, download_url, origin_url) "
                "VALUES (:id, :path, :title, :artist, :album, :duration_ms, "
                ":cover_file, :source, :source_url, :added_at, "
                ":download_url, :origin_url)",
                [track.to_dict() for track in track_list],
            )
            self._connection.executemany(
                "INSERT INTO playlists(id, name, created_at) VALUES (?, ?, ?)",
                [
                    (playlist.id, playlist.name, playlist.created_at)
                    for playlist in playlist_list
                ],
            )
            members = []
            for playlist in playlist_list:
                for position, track_id in enumerate(playlist.track_ids):
                    members.append((playlist.id, track_id, position))
            self._connection.executemany(
                "INSERT INTO playlist_tracks(playlist_id, track_id, position) "
                "VALUES (?, ?, ?)",
                members,
            )

    # ---------- media progress / favorites / history (v5) ----------

    def save_media_progress(self, progress: Any) -> None:
        with self._connection:
            self._connection.execute(
                "INSERT INTO media_progress(kind, media_id, episode_id, position_ms, "
                "duration_ms, status, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(kind, media_id, episode_id) DO UPDATE SET "
                "position_ms = excluded.position_ms, duration_ms = excluded.duration_ms, "
                "status = excluded.status, updated_at = excluded.updated_at",
                (
                    progress.kind.value, progress.media_id, progress.episode_id,
                    int(progress.position_ms), int(progress.duration_ms),
                    progress.status.value, float(progress.updated_at or time.time()),
                ),
            )

    def load_media_progress(self, kind: str, media_id: str, episode_id: str) -> dict[str, Any] | None:
        row = self._connection.execute(
            "SELECT * FROM media_progress WHERE kind = ? AND media_id = ? AND episode_id = ?",
            (kind, media_id, episode_id),
        ).fetchone()
        return dict(row) if row is not None else None

    def list_media_progress(self, kind: str | None = None) -> list[dict[str, Any]]:
        if kind:
            rows = self._connection.execute(
                "SELECT * FROM media_progress WHERE kind = ? ORDER BY updated_at DESC", (kind,)
            )
        else:
            rows = self._connection.execute(
                "SELECT * FROM media_progress ORDER BY updated_at DESC"
            )
        return [dict(row) for row in rows]

    def save_favorite(self, kind: str, media_id: str, title: str, cover: str,
                      payload: dict[str, Any] | None = None) -> None:
        with self._connection:
            self._connection.execute(
                "INSERT INTO media_favorites(kind, media_id, title, cover, payload, created_at) "
                "VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(kind, media_id) DO UPDATE SET "
                "title = excluded.title, cover = excluded.cover, payload = excluded.payload",
                (kind, media_id, title, cover,
                 json.dumps(payload or {}, ensure_ascii=False), time.time()),
            )

    def delete_favorite(self, kind: str, media_id: str) -> None:
        with self._connection:
            self._connection.execute(
                "DELETE FROM media_favorites WHERE kind = ? AND media_id = ?", (kind, media_id)
            )

    def is_favorite(self, kind: str, media_id: str) -> bool:
        return self._connection.execute(
            "SELECT 1 FROM media_favorites WHERE kind = ? AND media_id = ?",
            (kind, media_id),
        ).fetchone() is not None

    def list_favorites(self, kind: str | None = None) -> list[dict[str, Any]]:
        if kind:
            rows = self._connection.execute(
                "SELECT * FROM media_favorites WHERE kind = ? ORDER BY created_at DESC", (kind,)
            )
        else:
            rows = self._connection.execute(
                "SELECT * FROM media_favorites ORDER BY created_at DESC"
            )
        result = []
        for row in rows:
            item = dict(row)
            item["payload"] = _decode(str(item.get("payload", "{}")))
            result.append(item)
        return result

    def add_search_history(self, kind: str, keyword: str) -> None:
        keyword = keyword.strip()
        if not keyword:
            return
        with self._connection:
            self._connection.execute(
                "INSERT INTO search_history(kind, keyword, searched_at) VALUES (?, ?, ?) "
                "ON CONFLICT(kind, keyword) DO UPDATE SET searched_at = excluded.searched_at",
                (kind, keyword, time.time()),
            )

    def list_search_history(self, kind: str, limit: int = 12) -> list[str]:
        rows = self._connection.execute(
            "SELECT keyword FROM search_history WHERE kind = ? "
            "ORDER BY searched_at DESC LIMIT ?",
            (kind, limit),
        )
        return [str(row["keyword"]) for row in rows]

    def clear_search_history(self, kind: str) -> None:
        with self._connection:
            self._connection.execute("DELETE FROM search_history WHERE kind = ?", (kind,))


def _decode(raw: str) -> Any:
    try:
        return json.loads(raw)
    except (TypeError, ValueError):
        return raw


def migrate_legacy(
    db: Database, library_file: Path, config_file: Path
) -> list[str]:
    """Import legacy JSON files once, leaving renamed backups behind.

    Returns a short list of human-readable descriptions of what was migrated.
    Safe to call on every startup: each source is only consumed when the
    corresponding SQLite table is still empty.
    """
    notes: list[str] = []

    if config_file.is_file() and not db.all_settings():
        try:
            with config_file.open("r", encoding="utf-8") as handle:
                stored = json.load(handle)
            if isinstance(stored, dict) and stored:
                db.set_settings(stored)
                _retire_file(config_file)
                notes.append(f"配置（{len(stored)} 项）")
        except (OSError, ValueError):
            pass

    tracks, playlists = db.load_library()
    if library_file.is_file() and not tracks and not playlists:
        try:
            with library_file.open("r", encoding="utf-8") as handle:
                payload = json.load(handle)
            imported_tracks = [
                Track.from_dict(item)
                for item in payload.get("tracks", [])
                if isinstance(item, dict)
            ]
            imported_playlists = [
                Playlist.from_dict(item)
                for item in payload.get("playlists", [])
                if isinstance(item, dict)
            ]
            db.replace_library(imported_tracks, imported_playlists)
            _retire_file(library_file)
            notes.append(
                f"媒体库（{len(imported_tracks)} 首曲目、{len(imported_playlists)} 个歌单）"
            )
        except (OSError, ValueError, TypeError):
            pass
    return notes


def _retire_file(path: Path) -> None:
    backup = path.with_name(path.name + ".migrated")
    if backup.exists():
        backup = path.with_name(f"{path.name}.migrated.{int(time.time())}")
    try:
        path.replace(backup)
    except OSError:
        pass  # Keep the original file if it cannot be renamed.
