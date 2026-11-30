/// LibreTV-SourceList 订阅同步 —— 直译自 core/video/source_bundle.py。
/// 兼容四种格式：完整 {name,version,sources,liveSources} / 只 sources /
/// 裸数组 / TVBox sites。
library;
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../db/app_database.dart';
import '../models/media.dart';

class SourceBundle {
  const SourceBundle._();

  /// 解析订阅 JSON，返回去重后的 (name, url) 列表。
  static List<SourceEntry> parse(String text) {
    Object? data;
    try {
      data = jsonDecode(text);
    } catch (_) {
      return [];
    }

    List entries;
    if (data is Map) {
      final sources = data['sources'];
      if (sources is List) {
        entries = sources;
      } else if (data['sites'] is List) {
        entries = data['sites'] as List;
      } else {
        return [];
      }
    } else if (data is List) {
      entries = data;
    } else {
      return [];
    }

    final out = <SourceEntry>[];
    final seen = <String>{};
    for (final e in entries) {
      if (e is! Map) continue;
      final name = (e['name'] ?? e['key'] ?? '').toString().trim();
      var url = (e['url'] ?? e['api'] ?? '').toString().trim();
      // 剥尾部 ?/# 与斜杠（TVBox 常见 ?flag=fill 兼容写法）。
      while (url.endsWith('?') || url.endsWith('#') || url.endsWith('/')) {
        url = url.substring(0, url.length - 1);
      }
      if (name.isEmpty || url.isEmpty) continue;
      final uri = Uri.tryParse(url);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      // 字面量内网 IP 拒绝。
      final host = uri.host.toLowerCase();
      if (host.startsWith('127.') ||
          host.startsWith('10.') ||
          host.startsWith('192.168.') ||
          host.startsWith('169.254.') ||
          host == 'localhost') {
        continue;
      }
      if (seen.contains(url)) continue;
      seen.add(url);
      out.add(SourceEntry(name: name, url: url));
      if (out.length >= 100) break;
    }
    return out;
  }

  /// 把一份订阅文件同步进数据库；只增删 bundle_ 前缀的源。
  /// 返回 (added, removed, updated)。
  static Future<(int, int, int)> sync(String jsonText) async {
    final entries = parse(jsonText);
    if (entries.isEmpty) return (0, 0, 0);

    final db = AppDatabase.instance;
    final existing = await db.loadVideoSources();
    final bundleKeys = <String>{};
    final byKey = <String, VideoSource>{};
    for (final s in existing) {
      byKey[s.id] = s;
      if (s.id.startsWith('bundle_')) bundleKeys.add(s.id);
    }

    final now = DateTime.now();
    var added = 0;
    final wanted = <String>{};
    for (final e in entries) {
      final hash = sha1
          .convert(utf8.encode(e.url))
          .toString()
          .substring(0, 12);
      final id = 'bundle_${e.name}_$hash';
      wanted.add(id);
      if (byKey.containsKey(id)) continue; // 保留健康度与创建时间
      await db.upsertVideoSource(
        VideoSource(
          id: id,
          name: e.name,
          url: e.url,
          enabled: true,
          createdAt: now.millisecondsSinceEpoch.toString(),
        ),
      );
      added++;
    }

    var removed = 0;
    for (final key in bundleKeys.difference(wanted)) {
      await db.deleteVideoSource(key);
      removed++;
    }
    return (added, removed, wanted.length - added);
  }
}

class SourceEntry {
  const SourceEntry({required this.name, required this.url});
  final String name;
  final String url;
}

/// 启动时扫描 sources/video/*.json 并同步进数据库（对应 Python 版
/// main_window._sync_bundled_sources → sync_video_source_bundles）。
/// 返回 (added, removed, updated) 汇总。
Future<(int, int, int)> syncBundledVideoSources() async {
  // 两个起点都向上逐级找：① 当前工作目录（flutter run / 双击 exe 通常一致）
  // ② exe 所在目录（快捷方式启动时工作目录可能指向别处）。
  final roots = <Directory>[Directory.current];
  final exeDir = File(Platform.resolvedExecutable).parent;
  if (!roots.any((r) => r.path == exeDir.path)) roots.add(exeDir);

  Directory? dir;
  for (final root in roots) {
    for (var d = root;; d = d.parent) {
      final candidate = Directory(
          '${d.path}${Platform.pathSeparator}sources'
          '${Platform.pathSeparator}video');
      if (candidate.existsSync()) {
        dir = candidate;
        break;
      }
      if (d.path == d.parent.path) break;
    }
    if (dir != null) break;
  }
  if (dir == null) return (0, 0, 0);

  var added = 0;
  var removed = 0;
  var updated = 0;
  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    try {
      final r = await SourceBundle.sync(f.readAsStringSync());
      added += r.$1;
      removed += r.$2;
      updated += r.$3;
    } catch (_) {
      // 单份订阅损坏不影响其余导入。
    }
  }
  return (added, removed, updated);
}
