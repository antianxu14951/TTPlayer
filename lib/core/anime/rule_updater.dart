/// KazumiRules 在线更新：拉官方仓库 `index.json`，按版本号增量更新本地规则。
///
/// 与 `rule_bundle.dart` 的分工：
/// - `rule_bundle` 负责**内置资产**导入（随包分发的 sources/anime/*.json）；
/// - 本文件负责**在线增量更新**，站点改名 / 换域名后能自己跟上，不用等发版。
///
/// 【为什么不直接复用 KazumiRuleBundle.sync()】
/// `sync()` 的语义是「以这份订阅为全集」——远端没有的规则会被删除。
/// 但官方 `index.json` 只列 18 条在用规则，本地有 86 条（含 68 条 deprecated
/// 历史规则，用户可能手动开过其中几条）。拿 `sync()` 做在线更新会把这 68 条
/// 连同用户的开关一起清掉，属于数据丢失。
/// 所以在线更新只做 **新增 + 更新**，永不删除；删除只在「从内置文件重载」时发生。
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../models/anime_rule.dart';
import '../net/http_client.dart';
import 'rule_bundle.dart';

/// 规则仓库镜像基址（都以 `/` 结尾，直接拼 `index.json` / `<name>.json`）。
///
/// 【2026-12-02 实测】四个地址都能取到同一份内容，耗时 0.6~1.2s：
/// 直连 raw.githubusercontent 在部分地区会超时，所以镜像必须留，
/// 否则「自动更新」在用户机器上会静默失败。
const List<String> kKazumiRulesRepos = <String>[
  'https://raw.githubusercontent.com/Predidit/KazumiRules/main/',
  // GitHub 反代（Kazumi 自己用的就是这家）。
  'https://gh-proxy.org/https://raw.githubusercontent.com/Predidit/KazumiRules/main/',
  'https://ghfast.top/https://raw.githubusercontent.com/Predidit/KazumiRules/main/',
  // jsDelivr CDN：不拼接前缀，走自己的仓库路径。
  'https://cdn.jsdelivr.net/gh/Predidit/KazumiRules@main/',
];

/// 设置表里记录「上次检查更新时间」等元信息的键。
const String kRuleUpdateAtKey = 'anime_rule_update_at';
const String kRuleUpdateSourceKey = 'anime_rule_update_source';
const String kRuleUpdateMessageKey = 'anime_rule_update_message';

/// 自动检查的节流间隔：启动时最多每 6 小时发一次请求。
const Duration kRuleAutoCheckInterval = Duration(hours: 6);

/// 目录请求超时（单个镜像）。
const Duration _catalogTimeout = Duration(seconds: 12);

/// 单条规则请求超时。
const Duration _ruleTimeout = Duration(seconds: 20);

/// 单条规则下载并发数。
const int _downloadConcurrency = 4;

/// 抓取一段文本；抽成函数便于测试注入假网络。
typedef RuleFetcher = Future<String> Function(String url);

/// `index.json` 里的一条：官方目录**只有**名称与版本，规则正文要单独拉。
class RuleCatalogEntry {
  const RuleCatalogEntry({required this.name, required this.version});

  final String name;
  final String version;

  /// 规则文件名。站点名是 ASCII，但仍要编码，避免带空格的名字拼出坏 URL。
  String get fileName => '${Uri.encodeComponent(name)}.json';

  @override
  String toString() => '$name@$version';
}

/// 在线更新结果。
class AnimeRuleUpdateResult {
  const AnimeRuleUpdateResult({
    this.ok = true,
    this.message = '',
    this.detail = '',
    this.catalogSize = 0,
    this.added = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.failed = 0,
    this.source = '',
    this.checkedAt,
  });

  /// 是否成功拿到规则目录（单条失败不算整体失败）。
  final bool ok;

  /// 给用户看的一句话结论。
  final String message;

  /// 排错细节（各镜像的失败原因），只写日志 / 展开区。
  final String detail;

  /// 远端目录条目数。
  final int catalogSize;

  final int added;
  final int updated;

  /// 版本一致、无需下载的条目数。
  final int unchanged;

  /// 需要更新但下载失败的条目数。
  final int failed;

  /// 实际命中的仓库地址（用户能据此判断走的哪个镜像）。
  final String source;

  final DateTime? checkedAt;

  int get changed => added + updated;

  @override
  String toString() =>
      'AnimeRuleUpdateResult(ok: $ok, added: $added, updated: $updated, '
      'failed: $failed, catalog: $catalogSize, source: $source)';
}

/// 上次检查的元信息（设置页展示用）。
class AnimeRuleUpdateMeta {
  const AnimeRuleUpdateMeta({
    this.checkedAt,
    this.source = '',
    this.message = '',
  });

  final DateTime? checkedAt;
  final String source;
  final String message;

  bool get never => checkedAt == null;
}

/// 解析 `index.json`。
///
/// 官方格式是对象数组；对 `{"rules": [...]}` 包裹也兼容（自建仓库常见）。
/// 缺 name 或版本的条目直接跳过，不让一条坏数据拖垮整次更新。
List<RuleCatalogEntry> parseRuleCatalog(String text) {
  Object? data;
  try {
    data = jsonDecode(text);
  } catch (_) {
    return const <RuleCatalogEntry>[];
  }
  if (data is Map && data['rules'] is List) data = data['rules'];
  if (data is! List) return const <RuleCatalogEntry>[];

  final out = <RuleCatalogEntry>[];
  final seen = <String>{};
  for (final item in data) {
    if (item is! Map) continue;
    final name = (item['name'] ?? '').toString().trim();
    if (name.isEmpty || !seen.add(name)) continue;
    out.add(RuleCatalogEntry(
      name: name,
      version: (item['version'] ?? '').toString().trim(),
    ));
  }
  return out;
}

/// 远端版本是否比本地新。
///
/// 不能用字符串比较：`1.10` 按字典序小于 `1.2`，会让一次正式更新被判定成
/// 「没有更新」。按点分数字逐位比较，长度不足补 0（`1.3` == `1.3.0`）。
/// 版本号里有非数字（如 `1.3-beta`）时只取数字段，避免把预发布版本反复重装。
bool isNewerRuleVersion(String remote, String local) {
  final r = remote.trim();
  final l = local.trim();
  if (r.isEmpty) return false;
  if (l.isEmpty) return true;
  if (r == l) return false;

  final rp = _versionParts(r);
  final lp = _versionParts(l);
  if (rp.isEmpty || lp.isEmpty) {
    // 拿不到数字就没法排序，宁可更新一次（内容可能真的变了）。
    return true;
  }
  final len = rp.length > lp.length ? rp.length : lp.length;
  for (var i = 0; i < len; i++) {
    final a = i < rp.length ? rp[i] : 0;
    final b = i < lp.length ? lp[i] : 0;
    if (a != b) return a > b;
  }
  return false;
}

List<int> _versionParts(String value) =>
    RegExp(r'\d+').allMatches(value).map((m) => int.parse(m[0]!)).toList();

/// 一次合并要做的写库动作。
class RuleMergePlan {
  const RuleMergePlan({
    this.inserts = const <AnimeRule>[],
    this.updates = const <AnimeRule>[],
    this.kept = 0,
  });

  final List<AnimeRule> inserts;
  final List<AnimeRule> updates;

  /// 远端未提供、本地原样保留的规则数（含 deprecated 历史规则）。
  final int kept;

  bool get isEmpty => inserts.isEmpty && updates.isEmpty;
}

/// 计算「远端规则」如何落到「本地规则」上。**纯函数**，不碰数据库，便于测试。
///
/// 三条硬规则：
/// 1. 本地同名规则若 `origin != 'kazumi'`（用户自定义），永不被覆盖；
/// 2. 已存在的 kazumi 规则保留用户当前的启用状态，远端只更新规则正文；
/// 3. 远端没有的本地规则**保留**，绝不删除（官方 index 只列在用规则）。
RuleMergePlan planRuleMerge(List<AnimeRule> local, List<AnimeRule> remote) {
  final localByName = <String, AnimeRule>{for (final r in local) r.name: r};
  final inserts = <AnimeRule>[];
  final updates = <AnimeRule>[];
  final seen = <String>{};

  for (final rule in remote) {
    if (!seen.add(rule.name)) continue;
    final old = localByName[rule.name];
    if (old == null) {
      inserts.add(rule);
      continue;
    }
    if (old.origin != 'kazumi') continue;
    final next = rule.copyWith(enabled: old.enabled);
    if (_sameRule(old, next)) continue;
    updates.add(next);
  }

  final kept = local.where((r) => !seen.contains(r.name)).length;
  return RuleMergePlan(inserts: inserts, updates: updates, kept: kept);
}

bool _sameRule(AnimeRule a, AnimeRule b) {
  // enabled 已在上面统一，剩下的差异都算「规则正文变了」。
  try {
    return jsonEncode(a.toJson()) == jsonEncode(b.toJson());
  } catch (_) {
    return false;
  }
}

/// 把用户填的仓库地址归一化成「以 / 结尾的基址」。
///
/// 接受目录（`https://x/y/`）、`index.json` 完整地址、以及不带斜杠的目录。
String normalizeRuleRepoBase(String input) {
  var value = input.trim();
  if (value.isEmpty) return '';
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw const FormatException('规则仓库地址必须是 http 或 https 的 URL');
  }
  if (value.toLowerCase().endsWith('index.json')) {
    value = value.substring(0, value.length - 'index.json'.length);
  }
  if (!value.endsWith('/')) value = '$value/';
  return value;
}

/// 在线更新器。`repository` 留空走官方默认仓库 + 镜像。
class KazumiRuleUpdater {
  KazumiRuleUpdater({
    String repository = '',
    RuleFetcher? fetch,
  })  : _repository = repository.trim(),
        _fetch = fetch ?? fetchRuleText;

  final String _repository;
  final RuleFetcher _fetch;

  /// 候选基址：自定义仓库只直连，默认仓库按「直连 → 镜像 → CDN」依次尝试。
  List<String> get candidateBases {
    if (_repository.isEmpty) return kKazumiRulesRepos;
    return <String>[normalizeRuleRepoBase(_repository)];
  }

  /// 跑一次完整更新。
  Future<AnimeRuleUpdateResult> run() async {
    final checkedAt = DateTime.now();
    final db = AppDatabase.instance;

    // ① 取目录：哪个基址先回就用哪个，后续单条规则也走同一个基址，
    //    避免目录走镜像、规则走直连导致一半条目卡死。
    String? catalogText;
    String? base;
    final failures = <String>[];
    for (final candidate in candidateBases) {
      try {
        final text =
            await _fetch('${candidate}index.json').timeout(_catalogTimeout);
        final entries = parseRuleCatalog(text);
        if (entries.isEmpty) {
          failures.add('${_hostOf(candidate)} 目录为空或格式不对');
          continue;
        }
        catalogText = text;
        base = candidate;
        break;
      } catch (e) {
        failures.add('${_hostOf(candidate)} ${_shortError(e)}');
      }
    }

    if (base == null || catalogText == null) {
      final message = '无法连接规则仓库（已尝试 ${candidateBases.length} 个地址）';
      await _saveMeta(checkedAt, '', message);
      return AnimeRuleUpdateResult(
        ok: false,
        message: message,
        detail: failures.join('；'),
        checkedAt: checkedAt,
      );
    }

    // ② 对比版本，只下载真正需要的条目。
    final entries = parseRuleCatalog(catalogText);
    final local = await db.loadAnimeRules();
    final localByName = <String, AnimeRule>{for (final r in local) r.name: r};
    final wanted = <RuleCatalogEntry>[];
    for (final entry in entries) {
      final old = localByName[entry.name];
      if (old == null) {
        wanted.add(entry);
        continue;
      }
      if (old.origin != 'kazumi') continue; // 用户自定义同名规则优先
      if (isNewerRuleVersion(entry.version, old.version)) wanted.add(entry);
    }

    // ③ 并发下载规则正文。单条失败只计数，不影响其余条目。
    final fetched = <AnimeRule>[];
    var failed = 0;
    var cursor = 0;
    Future<void> worker() async {
      while (true) {
        final i = cursor++;
        if (i >= wanted.length) return;
        final entry = wanted[i];
        try {
          final text = await _fetch('$base${entry.fileName}')
              .timeout(_ruleTimeout);
          final parsed = KazumiRuleBundle.parse(text);
          if (parsed.isEmpty) {
            failed++;
            continue;
          }
          fetched.add(parsed.first);
        } catch (_) {
          failed++;
        }
      }
    }

    final workers = wanted.length < _downloadConcurrency
        ? wanted.length
        : _downloadConcurrency;
    await Future.wait([for (var i = 0; i < workers; i++) worker()]);

    // ④ 合并入库。重新读一次本地：下载期间用户可能在设置页拨过开关。
    final fresh = await db.loadAnimeRules();
    final plan = planRuleMerge(fresh, fetched);
    for (final rule in plan.inserts) {
      await db.upsertAnimeRule(rule);
    }
    for (final rule in plan.updates) {
      await db.upsertAnimeRule(rule);
    }

    final unchanged = entries.length - wanted.length;
    final message = _composeMessage(
      added: plan.inserts.length,
      updated: plan.updates.length,
      failed: failed,
      total: entries.length,
    );
    await _saveMeta(checkedAt, base, message);

    return AnimeRuleUpdateResult(
      message: message,
      detail: failures.join('；'),
      catalogSize: entries.length,
      added: plan.inserts.length,
      updated: plan.updates.length,
      unchanged: unchanged,
      failed: failed,
      source: base,
      checkedAt: checkedAt,
    );
  }

  Future<void> _saveMeta(DateTime at, String source, String message) async {
    final db = AppDatabase.instance;
    await db.saveSetting(kRuleUpdateAtKey, at.millisecondsSinceEpoch);
    await db.saveSetting(kRuleUpdateSourceKey, source);
    await db.saveSetting(kRuleUpdateMessageKey, message);
  }
}

String _composeMessage({
  required int added,
  required int updated,
  required int failed,
  required int total,
}) {
  final parts = <String>[];
  if (added > 0) parts.add('新增 $added');
  if (updated > 0) parts.add('更新 $updated');
  if (parts.isEmpty) {
    parts.add('规则已是最新');
  } else {
    parts.insert(0, '已同步 ${added + updated} 条');
  }
  final text = '${parts.join(' · ')}（共 $total 条在线规则）';
  return failed > 0 ? '$text，$failed 条下载失败' : text;
}

String _hostOf(String url) {
  try {
    return Uri.parse(url).host;
  } catch (_) {
    return url;
  }
}

String _shortError(Object error) {
  final text = error.toString().replaceAll('\n', ' ');
  return text.length > 60 ? '${text.substring(0, 60)}…' : text;
}

/// 默认抓取：复用规则抓取那条链路（跟随系统代理 + 放宽证书）。
///
/// GitHub raw / jsDelivr 的证书链在挂了代理的机器上经常验不过，
/// 这里直接用 trustAll 通道，避免「自动更新在国内网络下必然静默失败」。
Future<String> fetchRuleText(String url) async {
  final dio = httpOnce(
    headers: const {'Accept': 'application/json, text/plain, */*'},
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 20),
    trustAllCertificates: true,
  );
  try {
    final resp = await dio.get<Object?>(
      url,
      options: Options(responseType: ResponseType.plain),
    );
    return _asText(resp.data);
  } finally {
    dio.close(force: true);
  }
}

/// Dio 的 `ResponseType.plain` 对 JSON 响应不生效，`data` 可能已是 Map/List；
/// 直接 `toString()` 会得到不带引号的 Dart 字面量，后续 `jsonDecode` 必炸。
String _asText(Object? data) {
  if (data == null) return '';
  if (data is String) return data;
  if (data is Map || data is List) {
    try {
      return jsonEncode(data);
    } catch (_) {
      return data.toString();
    }
  }
  return data.toString();
}

/// 「上次检查」元信息。
Future<AnimeRuleUpdateMeta> loadAnimeRuleUpdateMeta() async {
  final raw = await AppDatabase.instance.loadSettings();
  final at = raw[kRuleUpdateAtKey];
  return AnimeRuleUpdateMeta(
    checkedAt: at is num
        ? DateTime.fromMillisecondsSinceEpoch(at.toInt())
        : null,
    source: (raw[kRuleUpdateSourceKey] ?? '').toString(),
    message: (raw[kRuleUpdateMessageKey] ?? '').toString(),
  );
}

/// 设置页展示的「上次检查」相对时间。
String describeRuleUpdateAge(DateTime? at, {DateTime? now}) {
  if (at == null) return '从未在线检查';
  final current = now ?? DateTime.now();
  final delta = current.difference(at);
  if (delta.isNegative || delta.inMinutes < 1) return '刚刚检查过';
  if (delta.inMinutes < 60) return '${delta.inMinutes} 分钟前检查';
  if (delta.inHours < 24) return '${delta.inHours} 小时前检查';
  final days = delta.inDays;
  if (days < 30) return '$days 天前检查';
  final months = days ~/ 30;
  return '$months 个月前检查';
}

final animeRuleUpdateMetaProvider =
    FutureProvider<AnimeRuleUpdateMeta>((ref) async {
  return loadAnimeRuleUpdateMeta();
});

/// 启动时的自动检查：受设置开关控制，并按 [kRuleAutoCheckInterval] 节流。
///
/// 失败只记录元信息，不弹任何提示——用户没主动点，就不该被打扰。
Future<AnimeRuleUpdateResult?> autoCheckAnimeRuleUpdate() async {
  final prefs = await AppDatabase.instance.loadSettings();
  if (prefs['anime_rule_auto_update'] != true) return null;

  final at = prefs[kRuleUpdateAtKey];
  if (at is num) {
    final last = DateTime.fromMillisecondsSinceEpoch(at.toInt());
    if (DateTime.now().difference(last) < kRuleAutoCheckInterval) return null;
  }
  return KazumiRuleUpdater().run();
}
