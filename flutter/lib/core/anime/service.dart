/// 动漫规则搜索 / 分集 / Bangumi 日历 —— 对应 core/anime/service.py。
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xml/xml.dart';

import '../db/app_database.dart';
import '../models/anime_rule.dart';
import '../models/media.dart';
import '../net/http_client.dart';
import 'strategy.dart';

class AnimeHit {
  const AnimeHit(this.rule, this.name, this.sourceId);
  final AnimeRule rule;
  final String name;

  /// 分集请求参数（Kazumi 的 source 语义：章节页地址或详情 id）。
  final String sourceId;
}

class AnimeState {
  const AnimeState({
    this.results = const [],
    this.searching = false,
    this.error = '',
    this.keyword = '',
  });

  final List<AnimeHit> results;
  final bool searching;
  final String error;
  final String keyword;

  AnimeState copyWith({
    List<AnimeHit>? results,
    bool? searching,
    String? error,
    String? keyword,
  }) {
    return AnimeState(
      results: results ?? this.results,
      searching: searching ?? this.searching,
      error: error ?? this.error,
      keyword: keyword ?? this.keyword,
    );
  }
}

class AnimeSearchController extends Notifier<AnimeState> {
  int _generation = 0;

  @override
  AnimeState build() => const AnimeState();

  Future<void> search(String keyword) async {
    if (keyword.trim().isEmpty) return;
    _generation++;
    final gen = _generation;
    await AppDatabase.instance.addSearchHistory(MediaKind.anime, keyword);

    final rules = (await AppDatabase.instance.loadAnimeRules())
        .where((r) => r.enabled)
        .toList();

    state = AnimeState(searching: true, keyword: keyword);

    final hits = <AnimeHit>[];
    // 规则并发（Python 版 6 线程 → 这里分批并发 6）。
    for (var i = 0; i < rules.length; i += 6) {
      final batch = rules.sublist(i, i + 6 > rules.length ? rules.length : i + 6);
      final batchResults = await Future.wait(
        batch.map((r) => _searchRule(r, keyword)),
      );
      if (gen != _generation) return;
      for (final list in batchResults) {
        hits.addAll(list);
      }
      state = state.copyWith(results: [...hits]);
    }

    state = state.copyWith(searching: false, results: hits);
  }

  Future<List<AnimeHit>> _searchRule(AnimeRule rule, String keyword) async {
    try {
      var url = rule.searchURL
          .replaceAll('@keyword', Uri.encodeComponent(keyword));
      if (!url.startsWith('http')) {
        url = _join(rule.baseURL, url);
      }
      final headers =
          rule.httpHeaders.map((k, v) => MapEntry(k, v.toString()));
      Object? body;
      if (rule.searchMode == 'jsonpath') {
        final resp = await httpOnce(headers: headers).get(url);
        body = resp.data;
      } else {
        final resp = rule.usePost
            ? await httpOnce(headers: headers)
                .post(url, data: {'wd': keyword})
            : await httpOnce(headers: headers).get(url);
        body = resp.data.toString();
      }
      return parseRuleSearch(rule, body);
    } catch (_) {
      return [];
    }
  }

  /// 解析搜索响应 → 命中列表（XPath / JSONPath 双模式）。
  List<AnimeHit> parseRuleSearch(AnimeRule rule, Object? body) {
    final out = <AnimeHit>[];
    if (rule.searchMode == 'jsonpath') {
      final nodes = miniJsonPath(body, rule.searchList);
      for (final n in nodes) {
        final name = miniJsonPathText(n, rule.searchName);
        final src = miniJsonPathText(n, rule.searchResult);
        if (name.isNotEmpty && src.isNotEmpty) {
          out.add(AnimeHit(rule, name, src));
        }
      }
      return out;
    }

    final doc = XmlDocument.parse(body as String);
    final nodes = doc.miniXPath(rule.searchList);
    for (final n in nodes.whereType<XmlElement>()) {
      final name = n.miniXPathText(rule.searchName);
      var src = n.miniXPathText(rule.searchResult);
      if (src.isEmpty) {
        // @source/@id 模板：Kazumi 允许从节点属性取章节参数。
        final attrMatch =
            RegExp(r'@([\w-]+)$').firstMatch(rule.searchResult);
        if (attrMatch != null) {
          src = n.getAttribute(attrMatch.group(1)!) ?? '';
        }
      }
      if (name.isNotEmpty && src.isNotEmpty) {
        out.add(AnimeHit(rule, name, src));
      }
    }
    return out;
  }

  /// 分集请求：返回每集 (标题, 地址)。线路折叠为一条。
  Future<List<Episode>> fetchEpisodes(AnimeHit hit, String mediaId) async {
    final rule = hit.rule;
    try {
      var url = hit.sourceId;
      if (!url.startsWith('http')) url = _join(rule.baseURL, url);
      final headers =
          rule.httpHeaders.map((k, v) => MapEntry(k, v.toString()));

      Object? body;
      if (rule.chapterMode == 'jsonpath') {
        body = (await httpOnce(headers: headers).get(url)).data;
        final roads = miniJsonPath(body, rule.chapterRoads);
        final episodes = <Episode>[];
        for (final road in roads) {
          final items = miniJsonPath(road, rule.chapterResult);
          for (var i = 0; i < items.length; i++) {
            final item = items[i];
            final name = miniJsonPathText(item, 'name');
            final epUrl = miniJsonPathText(item, 'url');
            if (epUrl.isEmpty) continue;
            episodes.add(Episode(
              id: '$mediaId:0:${episodes.length}',
              mediaId: mediaId,
              title: name.isEmpty ? '第${episodes.length + 1}集' : name,
              url: _maybeJoin(rule.baseURL, epUrl),
              index: episodes.length,
              line: '线路1',
            ));
          }
        }
        return episodes;
      }

      final html = (await httpOnce(headers: headers).get(url)).data.toString();
      final doc = XmlDocument.parse(html);
      final episodes = <Episode>[];

      if (rule.chapterRoads.isNotEmpty) {
        final roads = doc.miniXPath(rule.chapterRoads)
            .whereType<XmlElement>()
            .toList();
        for (final road in roads) {
          final links = road.miniXPath(rule.chapterResult)
              .whereType<XmlElement>()
              .toList();
          for (final link in links) {
            final href = link.getAttribute('href') ?? '';
            if (href.isEmpty) continue;
            episodes.add(Episode(
              id: '$mediaId:0:${episodes.length}',
              mediaId: mediaId,
              title: link.innerText.trim().isEmpty
                  ? '第${episodes.length + 1}集'
                  : link.innerText.trim(),
              url: _maybeJoin(rule.baseURL, href),
              index: episodes.length,
              line: '线路1',
            ));
          }
          if (episodes.isNotEmpty) break; // Python 版同样只取首条有效线路
        }
      } else {
        final links =
            doc.miniXPath(rule.chapterResult).whereType<XmlElement>();
        for (final link in links) {
          final href = link.getAttribute('href') ?? '';
          if (href.isEmpty) continue;
          episodes.add(Episode(
            id: '$mediaId:0:${episodes.length}',
            mediaId: mediaId,
            title: link.innerText.trim().isEmpty
                ? '第${episodes.length + 1}集'
                : link.innerText.trim(),
            url: _maybeJoin(rule.baseURL, href),
            index: episodes.length,
            line: '线路1',
          ));
        }
      }
      return episodes;
    } catch (_) {
      return [];
    }
  }
}

String _join(String base, String path) {
  if (base.isEmpty) return path;
  final b = Uri.tryParse(base);
  if (b == null) return path;
  return b.resolve(path).toString();
}

String _maybeJoin(String base, String url) {
  if (url.startsWith('http')) return url;
  return _join(base, url);
}

final animeSearchProvider =
    NotifierProvider<AnimeSearchController, AnimeState>(
        AnimeSearchController.new);

// ---------------------------------------------------------------------------
// Bangumi 放送日历
// ---------------------------------------------------------------------------

class BangumiItem {
  const BangumiItem({
    required this.name,
    required this.nameCn,
    required this.weekday,
    this.cover = '',
    this.score = 0,
  });

  final String name;
  final String nameCn;
  final int weekday;
  final String cover;
  final double score;

  factory BangumiItem.fromJson(Map<String, Object?> j) => BangumiItem(
        name: (j['name'] ?? '') as String,
        nameCn: (j['name_cn'] ?? '') as String,
        weekday: ((j['weekday'] ?? const {}) as Map)['id'] is int
            ? ((j['weekday']) as Map)['id'] as int
            : 0,
        cover: (((j['images'] ?? const {}) as Map)['common'] ?? '') as String,
        score:
            (((j['rating'] ?? const {}) as Map)['score'] ?? 0) is num
                ? (((j['rating']) as Map)['score'] as num).toDouble()
                : 0,
      );
}

/// Bangumi.tv 每日放送，6 小时缓存，离线静默降级。
class BangumiCalendar {
  static final BangumiCalendar instance = BangumiCalendar._();
  BangumiCalendar._();

  List<List<BangumiItem>>? _cache;
  DateTime _cacheAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isFresh =>
      DateTime.now().difference(_cacheAt) < const Duration(hours: 6);

  Future<List<List<BangumiItem>>> calendar() async {
    if (_cache != null && isFresh) return _cache!;
    try {
      final resp = await http.get('https://api.bgm.tv/calendar');
      final data = (resp.data is String)
          ? jsonDecode(resp.data as String) as List
          : resp.data as List;
      final weeks = <List<BangumiItem>>[];
      for (final day in data) {
        final items =
            ((day as Map)['items'] as List? ?? const [])
                .whereType<Map>()
                .map((j) => BangumiItem.fromJson(
                    Map<String, Object?>.from(j)))
                .toList();
        weeks.add(items);
      }
      _cache = weeks;
      _cacheAt = DateTime.now();
      return weeks;
    } catch (_) {
      return _cache ?? const <List<BangumiItem>>[];
    }
  }
}
