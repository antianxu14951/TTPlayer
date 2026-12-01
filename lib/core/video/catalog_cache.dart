/// 视频目录缓存：把多源最新片单整体序列化进 SQLite，按天更新。
///
/// 界面先读缓存展示，缓存过期（或不存在）时再后台拉网络并写回，
/// 因此用户重复打开时看到的是上次的缓存，而不是空白等待。
library;

import 'dart:convert';

import '../models/media.dart';

class VideoCatalogEntry {
  const VideoCatalogEntry({
    required this.key,
    required this.items,
    required this.updatedAt,
  });

  /// 缓存键，例如 'latest'。
  final String key;
  final List<MediaItem> items;

  /// 写入时间，秒级 Unix 时间戳（与项目其它表一致）。
  final double updatedAt;

  /// 是否与 [now] 同一天（本地时区）；用于「每天更新一次」。
  bool isToday([DateTime? now]) {
    final written = DateTime.fromMillisecondsSinceEpoch(
        (updatedAt * 1000).round());
    final current = now ?? DateTime.now();
    return written.year == current.year &&
        written.month == current.month &&
        written.day == current.day;
  }

  String encode() => jsonEncode({
        'key': key,
        'updated_at': updatedAt,
        'items': items.map(_itemToJson).toList(),
      });

  factory VideoCatalogEntry.decode(String raw) {
    final data = jsonDecode(raw) as Map<String, Object?>;
    final list = data['items'];
    final items = <MediaItem>[];
    if (list is List) {
      for (final e in list) {
        if (e is Map) items.add(_itemFromJson(Map<String, Object?>.from(e)));
      }
    }
    final ts = data['updated_at'];
    return VideoCatalogEntry(
      key: (data['key'] ?? '').toString(),
      items: items,
      updatedAt: ts is num ? ts.toDouble() : 0,
    );
  }
}

Map<String, Object?> _itemToJson(MediaItem e) => {
      'id': e.id,
      'kind': e.kind.name,
      'title': e.title,
      'source': e.source,
      'category': e.category,
      'year': e.year,
      'area': e.area,
      'remarks': e.remarks,
      'cover': e.cover,
      'content': e.content,
      'raw_id': e.rawId,
    };

MediaItem _itemFromJson(Map<String, Object?> m) {
  MediaKind kind;
  try {
    kind = MediaKind.values.byName((m['kind'] ?? 'video').toString());
  } catch (_) {
    kind = MediaKind.video;
  }
  return MediaItem(
    id: (m['id'] ?? '').toString(),
    kind: kind,
    title: (m['title'] ?? '').toString(),
    source: (m['source'] ?? '').toString(),
    category: (m['category'] ?? '').toString(),
    year: (m['year'] ?? '').toString(),
    area: (m['area'] ?? '').toString(),
    remarks: (m['remarks'] ?? '').toString(),
    cover: (m['cover'] ?? '').toString(),
    content: (m['content'] ?? '').toString(),
    rawId: (m['raw_id'] ?? '').toString(),
  );
}
