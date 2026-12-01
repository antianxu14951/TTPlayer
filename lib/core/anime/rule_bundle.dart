/// KazumiRules 规则订阅：sources/anime/*.json 随包分发、启动导入、
/// 版本升级保留用户开关。规则文件可由用户自行增删。
///
/// 规则源：https://github.com/Predidit/KazumiRules （MIT，见 sources/anime/LICENSE-KazumiRules）。
/// 约定：deprecated 的规则仍然入库但默认关闭，用户可在设置页手动打开。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../models/anime_rule.dart';

class AnimeRuleImportResult {
  const AnimeRuleImportResult({
    this.total = 0,
    this.added = 0,
    this.updated = 0,
    this.removed = 0,
    this.cleaned = 0,
  });

  final int total;
  final int added;
  final int updated;
  final int removed;
  final int cleaned;

  @override
  String toString() =>
      'AnimeRuleImportResult(total: $total, added: $added, updated: $updated, '
      'removed: $removed, cleaned: $cleaned)';
}

class KazumiRuleBundle {
  const KazumiRuleBundle._();

  /// 解析 KazumiRules 订阅 JSON。
  /// 兼容三种形态：规则数组（官方 index 导出）、单条规则对象（单文件）、
  /// 以及 `{"rules": [...]}` 包裹结构。无法识别或缺少名称的条目直接忽略。
  static List<AnimeRule> parse(String text) {
    Object? data;
    try {
      data = jsonDecode(text);
    } catch (_) {
      return const <AnimeRule>[];
    }
    if (data is Map && data['rules'] is List) data = data['rules'];
    final List entries;
    if (data is Map) {
      entries = [data]; // 单文件单规则
    } else if (data is List) {
      entries = data;
    } else {
      return const <AnimeRule>[];
    }

    final out = <AnimeRule>[];
    final seen = <String>{};
    for (final e in entries) {
      if (e is! Map) continue;
      final j = Map<String, Object?>.from(e);
      final name = (j['name'] ?? '').toString().trim();
      if (name.isEmpty || seen.contains(name)) continue;
      seen.add(name);
      final deprecated = j['deprecated'] == true;
      try {
        out.add(AnimeRule.fromJson({
          ...j,
          'name': name,
          'origin': 'kazumi',
          'enabled': !deprecated,
        }));
      } catch (_) {
        // 单条坏规则不影响整批导入。
      }
    }
    return out;
  }

  /// 把规则集同步进数据库。
  /// - 用户手工规则（origin != kazumi）永不覆盖；
  /// - 已导入规则升级时保留用户当前的启用/停用状态；
  /// - 完全不可搜索的残缺规则会被清理。
  static Future<AnimeRuleImportResult> sync(String text) async {
    final bundled = parse(text);
    if (bundled.isEmpty) return const AnimeRuleImportResult();

    final db = AppDatabase.instance;
    final existing = await db.loadAnimeRules();

    var cleaned = 0;
    for (final rule in existing) {
      // 只清理**正在启用**的残缺规则：那种规则点了必然搜不到，留着是噪音。
      //
      // 已弃用且残缺的历史规则（如 XY 缺 searchResult）不能清理：
      // 它们默认关闭、用户可能留作参考，而且内置文件里还在，
      // 删掉会在同一轮被 added 补回——每次启动都「删一次加一次」，
      // 顺手把用户拨过的开关重置成默认值。
      if (rule.enabled && !_canSearch(rule)) {
        await db.deleteAnimeRule(rule.name);
        cleaned++;
      }
    }

    // 清理后重新读取，保证同一轮同步就能补回被误删的同名规则。
    final remaining = await db.loadAnimeRules();
    final byName = <String, AnimeRule>{for (final r in remaining) r.name: r};

    var added = 0;
    var updated = 0;
    final wanted = <String>{};
    for (final rule in bundled) {
      wanted.add(rule.name);
      final old = byName[rule.name];
      if (old == null) {
        await db.upsertAnimeRule(rule);
        added++;
        continue;
      }
      if (old.origin != 'kazumi') continue; // 用户自定义同名规则优先
      final preserved = rule.copyWith(enabled: old.enabled);
      if (old.version == preserved.version &&
          jsonEncode(old.toJson()) == jsonEncode(preserved.toJson())) {
        continue;
      }
      await db.upsertAnimeRule(preserved);
      updated++;
    }

    var removed = 0;
    for (final old in remaining) {
      if (old.origin == 'kazumi' && !wanted.contains(old.name)) {
        await db.deleteAnimeRule(old.name);
        removed++;
      }
    }

    return AnimeRuleImportResult(
      total: bundled.length,
      added: added,
      updated: updated,
      removed: removed,
      cleaned: cleaned,
    );
  }

  static bool _canSearch(AnimeRule rule) {
    if (rule.searchApiConfig.isNotEmpty) return true;
    return rule.searchURL.trim().isNotEmpty &&
        rule.searchList.trim().isNotEmpty &&
        rule.searchResult.trim().isNotEmpty;
  }
}

/// 启动同步：扫描 sources/anime/*.json 并导入（对应视频源 sources/video 的
/// 目录约定）。两个起点都向上逐级查找：当前工作目录 + exe 所在目录。
Future<AnimeRuleImportResult> syncBundledAnimeRules() async {
  final roots = <Directory>[Directory.current];
  final exeDir = File(Platform.resolvedExecutable).parent;
  if (!roots.any((r) => r.path == exeDir.path)) roots.add(exeDir);

  Directory? dir;
  for (final root in roots) {
    for (var d = root;; d = d.parent) {
      final candidate = Directory(
          '${d.path}${Platform.pathSeparator}sources'
          '${Platform.pathSeparator}anime');
      if (candidate.existsSync()) {
        dir = candidate;
        break;
      }
      if (d.path == d.parent.path) break;
    }
    if (dir != null) break;
  }
  if (dir == null) return const AnimeRuleImportResult();

  final files = dir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.json'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  var total = 0;
  var added = 0;
  var updated = 0;
  var removed = 0;
  var cleaned = 0;
  for (final f in files) {
    try {
      final r = await KazumiRuleBundle.sync(f.readAsStringSync());
      total += r.total;
      added += r.added;
      updated += r.updated;
      removed += r.removed;
      cleaned += r.cleaned;
    } catch (_) {
      // 单份订阅损坏不影响其余导入。
    }
  }
  return AnimeRuleImportResult(
    total: total,
    added: added,
    updated: updated,
    removed: removed,
    cleaned: cleaned,
  );
}

/// 设置页规则列表。
final animeRulesProvider = FutureProvider<List<AnimeRule>>((ref) async {
  return AppDatabase.instance.loadAnimeRules();
});
