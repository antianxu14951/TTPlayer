/// LX 音源管理 —— 对应 core/lx_source.py + lx_bootstrap.py。
///
/// 启动时扫描 sources/music/*.js（SHA1 索引去重进 DB），解析播放地址时
/// 每源一个常驻 Node 进程，按序尝试所有启用源直到拿到 URL。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../db/app_database.dart';
import '../models/track.dart';
import 'lx_bridge.dart';

class LxSourceRecord {
  LxSourceRecord({
    required this.id,
    required this.name,
    required this.script,
    this.enabled = true,
    this.platforms = const [],
  });

  final String id;
  final String name;
  final String script;
  final bool enabled;
  final List<String> platforms;
}

/// 扫描 sources/music/ 并把新脚本入库（SHA1 索引）。
/// 返回 (loaded, skipped, failed)。
Future<(int, int, int)> bootstrapLxSources() async {
  final dir = _musicSourceDir();
  final indexFile = File(_indexPath());
  Map<String, String> index = {};
  if (indexFile.existsSync()) {
    try {
      final raw = jsonDecode(indexFile.readAsStringSync()) as Map;
      index = raw.map((k, v) => MapEntry(k as String, v as String));
    } catch (_) {}
  }

  final db = AppDatabase.instance;
  final files = dir.existsSync()
      ? dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.js'))
          .toList()
      : <File>[];

  var loaded = 0;
  var skipped = 0;
  var failed = 0;
  final onDisk = <String>{};

  for (final file in files) {
    final code = file.readAsStringSync();
    final hash = sha1.convert(utf8.encode(code)).toString();
    onDisk.add(file.path);
    if (index[file.path] == hash) {
      skipped++;
      continue;
    }
    try {
      final name = _scriptName(code, file);
      await db.upsertLxSource(
        id: 'lx_${hash.substring(0, 12)}',
        name: name,
        script: code,
      );
      index[file.path] = hash;
      loaded++;
    } catch (_) {
      failed++;
    }
  }

  // 磁盘删掉的脚本自动从 DB 移除（按哈希 id 对账）。
  final keepIds = <String>{};
  for (final hash in index.values) {
    keepIds.add('lx_${hash.substring(0, 12)}');
  }
  await AppDatabase.instance.removeLxSourcesNotIn(keepIds);
  indexFile.parent.createSync(recursive: true);
  indexFile.writeAsStringSync(jsonEncode(index));
  return (loaded, skipped, failed);
}

Directory _musicSourceDir() {
  // 运行目录向上找 sources/music（开发目录 / 打包目录均兼容）。
  for (var dir = Directory.current; ; dir = dir.parent) {
    final candidate = Directory('${dir.path}${Platform.pathSeparator}sources');
    if (candidate.existsSync()) {
      final music = Directory('${candidate.path}${Platform.pathSeparator}music');
      return music.existsSync() ? music : candidate;
    }
    if (dir.path == dir.parent.path) {
      return Directory('sources${Platform.pathSeparator}music');
    }
  }
}

String _indexPath() {
  final dataDir = Platform.environment['APPDATA'] ?? Directory.current.path;
  return '$dataDir${Platform.pathSeparator}MusicPlayer'
      '${Platform.pathSeparator}lx_script_index.json';
}

String _scriptName(String code, File file) {
  // 脚本 banner 注释 /*! @name xxx */ 优先。
  final m = RegExp(r'/\*!\s*@name\s+([^\*]+?)\s*\*/').firstMatch(code);
  if (m != null) return m.group(1)!.trim();
  return file.uri.pathSegments.last.replaceAll('.js', '');
}

/// 解析器：按序尝试所有启用源直到拿到播放地址。
class LxResolver {
  LxResolver._();
  static final LxResolver instance = LxResolver._();

  final Map<String, LxProcess> _processes = {};

  /// 已成功 init 的源 id。脚本 id 由内容 SHA1 生成（不可变），进程常驻
  /// 且只需 load 一次；init 失败的源不进集合，冷却期后自动重试。
  final Set<String> _loadedIds = <String>{};

  /// init 失败的源 -> 失败时间。冷却期内跳过，别让死源每次点播都白等
  /// 20s 的 init 超时（与动漫 Bangumi `_bgmRetryAfter` 同一套路）。
  static const _failCooldown = Duration(minutes: 10);
  final Map<String, DateTime> _failedAt = <String, DateTime>{};

  /// 上次取址成功的源 id，优先尝试 —— 可用源在 DB 里按名称排序常常
  /// 排最后，没有这个字段用户每首歌都要等十几个失败源跑完。
  String? _preferredId;

  String _nodePath() {
    final override = Platform.environment['TTPLAYER_NODE'];
    if (override != null && override.isNotEmpty) return override;
    // 项目 runtime/node.exe。
    for (var dir = Directory.current;; dir = dir.parent) {
      final candidate =
          File('${dir.path}${Platform.pathSeparator}runtime${Platform.pathSeparator}node.exe');
      if (candidate.existsSync()) return candidate.path;
      if (dir.path == dir.parent.path) break;
    }
    return 'node';
  }

  Future<Object?> resolveUrl(SearchHit hit, {String quality = '128k'}) async {
    final all = await AppDatabase.instance.loadLxSources(enabledOnly: true);
    // 上次成功的源排最前（点歌的等待时间由它决定），其余按 DB 顺序。
    final sources = <Map<String, Object?>>[
      if (_preferredId != null)
        ...all.where((s) => s['id'] == _preferredId),
      ...all.where((s) => s['id'] != _preferredId),
    ];
    Object? lastError;
    for (final src in sources) {
      final id = src['id'] as String? ?? '';
      final script = src['script'] as String? ?? '';
      if (id.isEmpty || script.isEmpty) continue;
      final failedAt = _failedAt[id];
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _failCooldown) {
        continue; // 冷却期内跳过死源
      }
      final proc = _processes.putIfAbsent(id, () => LxProcess(_nodePath()));
      if (!_loadedIds.contains(id)) {
        try {
          await proc.load(script);
          _loadedIds.add(id);
          _failedAt.remove(id);
        } catch (e) {
          // init 失败：记冷却期 + 丢弃进程（可能停在半初始化状态）。
          lastError = e;
          _failedAt[id] = DateTime.now();
          _loadedIds.remove(id);
          await proc.dispose();
          _processes.remove(id);
          continue;
        }
      }
      try {
        final info =
            Map<String, Object?>.from(hit.musicInfo['music_info'] as Map? ?? {});
        final result = await proc.call(
          hit.source,
          'musicUrl',
          {'type': quality, 'musicInfo': info},
        );
        final url = _extractUrl(result);
        if (url != null && url.isNotEmpty) {
          _preferredId = id;
          return url;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError != null) throw lastError;
    return null;
  }

  String? _extractUrl(Object? result) {
    if (result is String) return result;
    if (result is Map) {
      final url = result['url'] ?? result['data'];
      if (url is String) return url;
    }
    return null;
  }

  Future<void> dispose() async {
    for (final p in _processes.values) {
      await p.dispose();
    }
    _processes.clear();
  }
}
