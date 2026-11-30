/// 曲库模型 —— 与 Python 版 core/models.py 字段一一对应。
import 'package:equatable/equatable.dart';

class Track extends Equatable {
  const Track({
    required this.id,
    required this.path,
    required this.title,
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
    this.coverFile = '',
    this.source = '',
    this.sourceUrl = '',
    this.addedAt = '',
    this.downloadUrl = '',
    this.originUrl = '',
  });

  factory Track.fromMap(Map<String, Object?> m) => Track(
        id: m['id'] as String,
        path: (m['path'] ?? '') as String,
        title: (m['title'] ?? '') as String,
        artist: (m['artist'] ?? '') as String,
        album: (m['album'] ?? '') as String,
        durationMs: (m['duration_ms'] ?? 0) as int,
        coverFile: (m['cover_file'] ?? '') as String,
        source: (m['source'] ?? '') as String,
        sourceUrl: (m['source_url'] ?? '') as String,
        addedAt: (m['added_at'] ?? '') as String,
        downloadUrl: (m['download_url'] ?? '') as String,
        originUrl: (m['origin_url'] ?? '') as String,
      );

  final String id;
  final String path;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String coverFile;
  final String source;
  final String sourceUrl;
  final String addedAt;
  final String downloadUrl;
  final String originUrl;

  Map<String, Object?> toMap() => {
        'id': id,
        'path': path,
        'title': title,
        'artist': artist,
        'album': album,
        'duration_ms': durationMs,
        'cover_file': coverFile,
        'source': source,
        'source_url': sourceUrl,
        'added_at': addedAt,
        'download_url': downloadUrl,
        'origin_url': originUrl,
      };

  Track copyWith({
    String? id,
    String? path,
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    String? coverFile,
    String? source,
    String? sourceUrl,
    String? addedAt,
    String? downloadUrl,
    String? originUrl,
  }) {
    return Track(
      id: id ?? this.id,
      path: path ?? this.path,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      coverFile: coverFile ?? this.coverFile,
      source: source ?? this.source,
      sourceUrl: sourceUrl ?? this.sourceUrl,
      addedAt: addedAt ?? this.addedAt,
      downloadUrl: downloadUrl ?? this.downloadUrl,
      originUrl: originUrl ?? this.originUrl,
    );
  }

  @override
  List<Object?> get props => [id, path, title, artist, album, durationMs];
}

class Playlist extends Equatable {
  const Playlist({
    required this.id,
    required this.name,
    required this.createdAt,
  });

  factory Playlist.fromMap(Map<String, Object?> m) => Playlist(
        id: m['id'] as String,
        name: (m['name'] ?? '') as String,
        createdAt: (m['created_at'] ?? '') as String,
      );

  final String id;
  final String name;
  final String createdAt;

  @override
  List<Object?> get props => [id, name];
}

/// 音乐搜索命中（试听/下载用）。
class SearchHit extends Equatable {
  const SearchHit({
    required this.title,
    required this.artist,
    this.album = '',
    this.durationMs = 0,
    this.source = '',
    this.musicInfo = const {},
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;

  /// 来源平台标识（kw/kg/tx/wy 或自定义源 id）。
  final String source;

  /// 平台原始 musicInfo（LX 脚本解析播放地址时必需）。
  final Map<String, Object?> musicInfo;

  @override
  List<Object?> get props => [title, artist, album, source, durationMs];
}
