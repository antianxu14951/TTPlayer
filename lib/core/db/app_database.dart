/// SQLite 数据层 —— schema v5，与 Python 版完全同构。
///
/// 与旧版共用同一个数据文件（%APPDATA%/MusicPlayer/media/musicplayer.db），
/// 老用户升级后曲库 / 歌单 / 视频源 / 番剧规则 / 进度全部无缝继承。
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/anime_rule.dart';
import '../models/media.dart';
import '../models/track.dart';

class AppDatabase {
  AppDatabase._(this._db);

  static AppDatabase? _instance;
  final Database _db;

  static AppDatabase get instance {
    assert(_instance != null, 'AppDatabase.initialize() must run first');
    return _instance!;
  }

  /// 数据目录：%APPDATA%/MusicPlayer（可用 TTPLAYER_DATA_DIR 覆盖）。
  static Directory dataDir() {
    final override = Platform.environment['TTPLAYER_DATA_DIR'];
    if (override != null && override.isNotEmpty) {
      return Directory(override);
    }
    final appdata = Platform.environment['APPDATA'];
    return Directory(
      p.join(appdata ?? Directory.current.path, 'MusicPlayer'),
    );
  }

  /// database_location.json 指针：故意放 SQLite 外（鸡生蛋问题）。
  static File locationPointer(Directory data) =>
      File(p.join(data.path, 'database_location.json'));

  static String defaultDbPath(Directory data) =>
      p.join(data.path, 'media', 'musicplayer.db');

  static String currentDbPath() {
    final data = dataDir();
    final pointer = locationPointer(data);
    if (pointer.existsSync()) {
      try {
        final j =
            jsonDecode(pointer.readAsStringSync()) as Map<String, Object?>;
        final file = (j['db_file'] ?? '') as String;
        if (file.isNotEmpty) return file;
      } catch (_) {
        // 指针损坏时回落默认位置，不阻塞启动。
      }
    }
    return defaultDbPath(data);
  }

  static Future<void> initialize() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final data = dataDir();
    for (final sub in ['media', 'covers', 'temp']) {
      Directory(p.join(data.path, sub)).createSync(recursive: true);
    }

    final db = await databaseFactory.openDatabase(
      currentDbPath(),
      options: OpenDatabaseOptions(
        version: 5,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
          await db.execute('PRAGMA journal_mode = WAL');
        },
        onCreate: (db, _) async => _createSchema(db),
        onUpgrade: (db, _, __) async => _createSchema(db),
        onOpen: (db) async => _createSchema(db),
      ),
    );
    _instance = AppDatabase._(db);
  }

  static Future<void> _createSchema(Database db) async {
    const tables = <String, String>{
      'settings': '''
        CREATE TABLE IF NOT EXISTS settings (
            key   TEXT PRIMARY KEY,
            value TEXT NOT NULL
        )''',
      'tracks': '''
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
        )''',
      'playlists': '''
        CREATE TABLE IF NOT EXISTS playlists (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL,
            created_at TEXT NOT NULL DEFAULT ''
        )''',
      'playlist_tracks': '''
        CREATE TABLE IF NOT EXISTS playlist_tracks (
            playlist_id TEXT NOT NULL,
            track_id    TEXT NOT NULL,
            position    INTEGER NOT NULL,
            PRIMARY KEY (playlist_id, track_id),
            FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        )''',
      'playback_state': '''
        CREATE TABLE IF NOT EXISTS playback_state (
            id              INTEGER PRIMARY KEY CHECK (id = 1),
            playlist_id     TEXT NOT NULL DEFAULT '',
            track_id        TEXT NOT NULL DEFAULT '',
            position_ms     INTEGER NOT NULL DEFAULT 0,
            volume          REAL NOT NULL DEFAULT 0.7,
            audio_device_id TEXT NOT NULL DEFAULT '',
            updated_at      TEXT NOT NULL DEFAULT ''
        )''',
      'music_sources': '''
        CREATE TABLE IF NOT EXISTS music_sources (
            id      TEXT PRIMARY KEY,
            name    TEXT NOT NULL DEFAULT '',
            enabled INTEGER NOT NULL DEFAULT 1,
            payload TEXT NOT NULL DEFAULT '{}'
        )''',
      'video_sources': '''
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
        )''',
      'anime_rules': '''
        CREATE TABLE IF NOT EXISTS anime_rules (
            id         TEXT PRIMARY KEY,
            name       TEXT NOT NULL DEFAULT '',
            payload    TEXT NOT NULL DEFAULT '{}',
            enabled    INTEGER NOT NULL DEFAULT 1,
            origin     TEXT NOT NULL DEFAULT '',
            version    TEXT NOT NULL DEFAULT '',
            updated_at REAL NOT NULL DEFAULT 0
        )''',
      'media_progress': '''
        CREATE TABLE IF NOT EXISTS media_progress (
            kind        TEXT NOT NULL,
            media_id    TEXT NOT NULL,
            episode_id  TEXT NOT NULL,
            position_ms INTEGER NOT NULL DEFAULT 0,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            status      TEXT NOT NULL DEFAULT 'watching',
            updated_at  REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, media_id, episode_id)
        )''',
      'media_favorites': '''
        CREATE TABLE IF NOT EXISTS media_favorites (
            kind       TEXT NOT NULL,
            media_id   TEXT NOT NULL,
            title      TEXT NOT NULL DEFAULT '',
            cover      TEXT NOT NULL DEFAULT '',
            payload    TEXT NOT NULL DEFAULT '{}',
            created_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, media_id)
        )''',
      'video_history': '''
        CREATE TABLE IF NOT EXISTS video_history (
            media_id      TEXT PRIMARY KEY,
            title         TEXT NOT NULL DEFAULT '',
            source        TEXT NOT NULL DEFAULT '',
            raw_id        TEXT NOT NULL DEFAULT '',
            cover         TEXT NOT NULL DEFAULT '',
            year          TEXT NOT NULL DEFAULT '',
            category      TEXT NOT NULL DEFAULT '',
            remarks       TEXT NOT NULL DEFAULT '',
            episode_id    TEXT NOT NULL DEFAULT '',
            episode_title TEXT NOT NULL DEFAULT '',
            position_ms   INTEGER NOT NULL DEFAULT 0,
            duration_ms   INTEGER NOT NULL DEFAULT 0,
            updated_at    REAL NOT NULL DEFAULT 0
        )''',
      'search_history': '''
        CREATE TABLE IF NOT EXISTS search_history (
            kind        TEXT NOT NULL,
            keyword     TEXT NOT NULL,
            searched_at REAL NOT NULL DEFAULT 0,
            PRIMARY KEY (kind, keyword)
        )''',
      'lx_sources': '''
        CREATE TABLE IF NOT EXISTS lx_sources (
            id          TEXT PRIMARY KEY,
            name        TEXT NOT NULL DEFAULT '',
            version     TEXT NOT NULL DEFAULT '',
            author      TEXT NOT NULL DEFAULT '',
            description TEXT NOT NULL DEFAULT '',
            script_url  TEXT NOT NULL DEFAULT '',
            script      TEXT NOT NULL DEFAULT '',
            enabled     INTEGER NOT NULL DEFAULT 1,
            platforms   TEXT NOT NULL DEFAULT '{}',
            updated_at  TEXT NOT NULL DEFAULT ''
        )''',
    };
    for (final entry in tables.entries) {
      await db.execute(entry.value);
    }
    const indexes = <String>[
      'CREATE INDEX IF NOT EXISTS idx_tracks_path ON tracks(path)',
      'CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track '
          'ON playlist_tracks(track_id)',
      'CREATE INDEX IF NOT EXISTS idx_media_progress_media '
          'ON media_progress(kind, media_id)',
      'CREATE INDEX IF NOT EXISTS idx_video_history_updated '
          'ON video_history(updated_at DESC)',
      'CREATE INDEX IF NOT EXISTS idx_media_favorites_kind '
          'ON media_favorites(kind, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_search_history_kind '
          'ON search_history(kind, searched_at)',
    ];
    for (final sql in indexes) {
      await db.execute(sql);
    }
  }

  // ---------- settings ----------

  Future<Map<String, Object?>> loadSettings() async {
    final rows =
        await _db.query('settings', columns: ['key', 'value']);
    final out = <String, Object?>{};
    for (final row in rows) {
      final key = row['key'] as String;
      final raw = row['value'] as String;
      try {
        out[key] = jsonDecode(raw);
      } catch (_) {
        out[key] = raw;
      }
    }
    return out;
  }

  Future<void> saveSetting(String key, Object? value) async {
    await _db.insert(
      'settings',
      {'key': key, 'value': jsonEncode(value)},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ---------- 曲库 ----------

  Future<List<Track>> loadTracks() async {
    final rows = await _db.query('tracks', orderBy: 'added_at DESC, id');
    return rows.map(Track.fromMap).toList();
  }

  Future<void> upsertTrack(Track t) async {
    await _db.insert(
      'tracks',
      t.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteTrack(String id) async {
    await _db.delete('tracks', where: 'id = ?', whereArgs: [id]);
  }

  Future<List<Playlist>> loadPlaylists() async {
    final rows =
        await _db.query('playlists', orderBy: 'created_at, id');
    return rows.map(Playlist.fromMap).toList();
  }

  Future<void> createPlaylist(String id, String name, String createdAt) async {
    await _db.insert('playlists', {
      'id': id,
      'name': name,
      'created_at': createdAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> renamePlaylist(String id, String name) async {
    await _db
        .update('playlists', {'name': name}, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> deletePlaylist(String id) async {
    await _db.delete('playlists', where: 'id = ?', whereArgs: [id]);
  }

  Future<Map<String, List<String>>> loadPlaylistTracks() async {
    final rows = await _db.query(
      'playlist_tracks',
      orderBy: 'playlist_id, position',
    );
    final out = <String, List<String>>{};
    for (final row in rows) {
      out
          .putIfAbsent(row['playlist_id'] as String, () => [])
          .add(row['track_id'] as String);
    }
    return out;
  }

  Future<void> replacePlaylistTracks(
      String playlistId, List<String> trackIds) async {
    final batch = _db.batch();
    batch.delete(
        'playlist_tracks', where: 'playlist_id = ?', whereArgs: [playlistId]);
    for (var i = 0; i < trackIds.length; i++) {
      batch.insert('playlist_tracks', {
        'playlist_id': playlistId,
        'track_id': trackIds[i],
        'position': i,
      });
    }
    await batch.commit();
  }

  // ---------- 播放会话 ----------

  Future<Map<String, Object?>> loadPlaybackState() async {
    final rows = await _db.query('playback_state', limit: 1);
    if (rows.isEmpty) return {};
    return rows.first;
  }

  Future<void> savePlaybackState({
    required String playlistId,
    required String trackId,
    required int positionMs,
    required double volume,
  }) async {
    await _db.insert(
      'playback_state',
      {
        'id': 1,
        'playlist_id': playlistId,
        'track_id': trackId,
        'position_ms': positionMs,
        'volume': volume,
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ---------- 视频观看历史 ----------

  Future<void> saveVideoHistory(VideoHistoryEntry e) async {
    await _db.insert(
      'video_history',
      {
        'media_id': e.mediaId,
        'title': e.title,
        'source': e.source,
        'raw_id': e.rawId,
        'cover': e.cover,
        'year': e.year,
        'category': e.category,
        'remarks': e.remarks,
        'episode_id': e.episodeId,
        'episode_title': e.episodeTitle,
        'position_ms': e.positionMs,
        'duration_ms': e.durationMs,
        'updated_at': e.updatedAt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<VideoHistoryEntry>> loadVideoHistory({int limit = 60}) async {
    final rows = await _db.query(
      'video_history',
      orderBy: 'updated_at DESC',
      limit: limit,
    );
    return rows.map((r) => VideoHistoryEntry(
          mediaId: (r['media_id'] ?? '') as String,
          title: (r['title'] ?? '') as String,
          source: (r['source'] ?? '') as String,
          rawId: (r['raw_id'] ?? '') as String,
          cover: (r['cover'] ?? '') as String,
          year: (r['year'] ?? '') as String,
          category: (r['category'] ?? '') as String,
          remarks: (r['remarks'] ?? '') as String,
          episodeId: (r['episode_id'] ?? '') as String,
          episodeTitle: (r['episode_title'] ?? '') as String,
          positionMs: (r['position_ms'] ?? 0) as int,
          durationMs: (r['duration_ms'] ?? 0) as int,
          updatedAt: ((r['updated_at'] ?? 0) as num).toDouble(),
        )).toList();
  }

  Future<void> clearVideoHistory() async {
    await _db.delete('video_history');
  }

  // ---------- 视频源 ----------

  Future<List<VideoSource>> loadVideoSources() async {
    final rows = await _db.query('video_sources', orderBy: 'created_at, id');
    return rows.map(_videoSourceFromRow).toList();
  }

  VideoSource _videoSourceFromRow(Map<String, Object?> r) => VideoSource(
        id: r['id'] as String,
        name: (r['name'] ?? '') as String,
        url: (r['url'] ?? '') as String,
        detail: (r['detail'] ?? '') as String,
        enabled: (r['enabled'] ?? 0) == 1,
        isAdult: (r['is_adult'] ?? 0) == 1,
        failures: (r['failures'] ?? 0) as int,
        disabledUntil: ((r['disabled_until'] ?? 0) as num).toDouble(),        createdAt: ((r['created_at'] ?? 0) as num).toString(),
      );

  Future<void> upsertVideoSource(VideoSource s) async {
    await _db.insert(
      'video_sources',
      {
        'id': s.id,
        'name': s.name,
        'url': s.url,
        'detail': s.detail,
        'enabled': s.enabled ? 1 : 0,
        'is_adult': s.isAdult ? 1 : 0,
        'health': 0,
        'failures': s.failures,
        'disabled_until': s.disabledUntil,
        'created_at': double.tryParse(s.createdAt) ?? 0.0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteVideoSource(String id) async {
    await _db.delete('video_sources', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> reportSourceFailure(String id, int failures,
      {double disabledUntil = 0}) async {
    await _db.update(
      'video_sources',
      {'failures': failures, 'disabled_until': disabledUntil},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> reportSourceSuccess(String id) async {
    await _db.update(
      'video_sources',
      {'failures': 0, 'disabled_until': 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ---------- 番剧规则 ----------

  Future<List<AnimeRule>> loadAnimeRules() async {
    final rows = await _db.query('anime_rules', orderBy: 'name');
    final out = <AnimeRule>[];
    for (final row in rows) {
      try {
        final payload =
            jsonDecode((row['payload'] ?? '{}') as String) as Map<String, Object?>;
        out.add(AnimeRule.fromJson(payload));
      } catch (_) {
        // 规则损坏不阻塞整批加载。
      }
    }
    return out;
  }

  Future<void> upsertAnimeRule(AnimeRule rule) async {
    await _db.insert(
      'anime_rules',
      {
        'id': rule.name,
        'name': rule.name,
        'payload': jsonEncode(rule.toJson()),
        'enabled': rule.enabled ? 1 : 0,
        'origin': rule.origin,
        'version': rule.version,
        'updated_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteAnimeRule(String name) async {
    await _db.delete('anime_rules', where: 'id = ?', whereArgs: [name]);
  }

  // ---------- LX 音源 ----------

  Future<void> upsertLxSource({
    required String id,
    required String name,
    required String script,
  }) async {
    await _db.insert(
      'lx_sources',
      {
        'id': id,
        'name': name,
        'version': '',
        'author': '',
        'description': '',
        'script_url': '',
        'script': script,
        'enabled': 1,
        'platforms': '{}',
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<Map<String, Object?>>> loadLxSources(
      {bool enabledOnly = false}) async {
    final rows = await _db.query(
      'lx_sources',
      where: enabledOnly ? 'enabled = 1' : null,
      orderBy: 'name',
    );
    return rows;
  }

  Future<void> removeLxSourcesNotIn(Set<String> dbIds) async {
    final rows = await _db.query('lx_sources', columns: ['id']);
    for (final row in rows) {
      final id = row['id'] as String;
      if (!dbIds.contains(id)) {
        await _db
            .delete('lx_sources', where: 'id = ?', whereArgs: [id]);
      }
    }
  }

  // ---------- 进度 / 收藏 / 历史 ----------

  Future<void> saveProgress(MediaProgress prog) async {
    await _db.insert(
      'media_progress',
      {
        'kind': mediaKindName(prog.kind),
        'media_id': prog.mediaId,
        'episode_id': prog.episodeId,
        'position_ms': prog.positionMs,
        'duration_ms': prog.durationMs,
        'status': prog.status,
        'updated_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<MediaProgress?> loadProgress(
      MediaKind kind, String mediaId, String episodeId) async {
    final rows = await _db.query(
      'media_progress',
      where: 'kind = ? AND media_id = ? AND episode_id = ?',
      whereArgs: [mediaKindName(kind), mediaId, episodeId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return MediaProgress(
      kind: kind,
      mediaId: mediaId,
      episodeId: episodeId,
      positionMs: (r['position_ms'] ?? 0) as int,
      durationMs: (r['duration_ms'] ?? 0) as int,
      status: (r['status'] ?? 'watching') as String,
    );
  }

  Future<void> addFavorite(MediaFavorite fav) async {
    await _db.insert(
      'media_favorites',
      {
        'kind': mediaKindName(fav.kind),
        'media_id': fav.mediaId,
        'title': fav.title,
        'cover': fav.cover,
        'payload': jsonEncode(fav.payload),
        'created_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> removeFavorite(MediaKind kind, String mediaId) async {
    await _db.delete(
      'media_favorites',
      where: 'kind = ? AND media_id = ?',
      whereArgs: [mediaKindName(kind), mediaId],
    );
  }

  Future<List<MediaFavorite>> loadFavorites(MediaKind kind) async {
    final rows = await _db.query(
      'media_favorites',
      where: 'kind = ?',
      whereArgs: [mediaKindName(kind)],
      orderBy: 'created_at DESC',
    );
    return rows
        .map((r) => MediaFavorite(
              kind: kind,
              mediaId: r['media_id'] as String,
              title: (r['title'] ?? '') as String,
              cover: (r['cover'] ?? '') as String,
            ))
        .toList();
  }

  Future<void> addSearchHistory(MediaKind kind, String keyword) async {
    await _db.insert(
      'search_history',
      {
        'kind': mediaKindName(kind),
        'keyword': keyword,
        'searched_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<String>> loadSearchHistory(MediaKind kind,
      {int limit = 12}) async {
    final rows = await _db.query(
      'search_history',
      columns: ['keyword'],
      where: 'kind = ?',
      whereArgs: [mediaKindName(kind)],
      orderBy: 'searched_at DESC',
      limit: limit,
    );
    return rows.map((r) => r['keyword'] as String).toList();
  }
}
