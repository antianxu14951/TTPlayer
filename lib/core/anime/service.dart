/// 动漫规则搜索 / 分集 / Bangumi 日历。
///
/// 搜索与分集统一走 RuleEngine（XPath / API 双模式、多线路、异常分类），
/// 上层只负责状态与代际防竞态。
import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../models/anime_rule.dart';
import '../models/media.dart';
import '../net/http_client.dart';
import 'rule_config.dart';
import 'rule_engine.dart';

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
    this.ruleStatus = const {},
    this.episodeError = '',
  });

  final List<AnimeHit> results;
  final bool searching;
  final String error;
  final String keyword;

  /// 每个规则的搜索状态：success / noResult / captcha / error。
  final Map<String, String> ruleStatus;
  final String episodeError;

  AnimeState copyWith({
    List<AnimeHit>? results,
    bool? searching,
    String? error,
    String? keyword,
    Map<String, String>? ruleStatus,
    String? episodeError,
  }) {
    return AnimeState(
      results: results ?? this.results,
      searching: searching ?? this.searching,
      error: error ?? this.error,
      keyword: keyword ?? this.keyword,
      ruleStatus: ruleStatus ?? this.ruleStatus,
      episodeError: episodeError ?? this.episodeError,
    );
  }
}

class AnimeSearchController extends Notifier<AnimeState> {
  AnimeSearchController({AnimeRuleEngine? engine})
      : _engine = engine ?? AnimeRuleEngine();

  final AnimeRuleEngine _engine;
  int _generation = 0;

  @override
  AnimeState build() => const AnimeState();

  Future<void> search(String keyword) async {
    if (keyword.trim().isEmpty) return;
    _generation++;
    final gen = _generation;

    final rules = (await AppDatabase.instance.loadAnimeRules())
        .where((r) => r.enabled)
        .toList();
    if (gen != _generation) return;

    state = AnimeState(
      searching: true,
      keyword: keyword,
      ruleStatus: {
        for (final r in rules) r.name: 'pending',
      },
    );

    final hits = <AnimeHit>[];
    final statuses = <String, String>{};
    // 每条规则独立写回状态：慢规则不挡住已完成的规则展示。
    await Future.wait(rules.map((rule) async {
      final (ruleHits, status, message) = await _searchRule(rule, keyword);
      if (gen != _generation) return;
      hits.addAll(ruleHits);
      statuses[rule.name] = status;
      state = state.copyWith(
        results: List<AnimeHit>.from(hits),
        ruleStatus: Map<String, String>.from(statuses),
        error: message,
      );
    }));

    if (gen != _generation) return;
    final failures = statuses.values.where((s) => s == 'error').length;
    state = state.copyWith(
      searching: false,
      results: List<AnimeHit>.from(hits),
      error: failures == rules.length && rules.isNotEmpty
          ? '全部规则搜索失败，请检查规则或网络'
          : state.error,
    );
  }

  Future<(List<AnimeHit>, String, String)> _searchRule(
      AnimeRule rule, String keyword) async {
    try {
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final result = await _engine.search(cfg, keyword);
      return (
        result.items
            .map((e) => AnimeHit(rule, e.name, e.src))
            .toList(growable: false),
        'success',
        '',
      );
    } on NoResultException {
      return (const <AnimeHit>[], 'noResult', '');
    } on CaptchaRequiredException {
      return (const <AnimeHit>[], 'captcha', '部分规则需要验证码');
    } on AnimeRuleException catch (e) {
      return (const <AnimeHit>[], 'error', e.message);
    } catch (_) {
      return (const <AnimeHit>[], 'error', '规则执行异常');
    }
  }

  /// 静默搜索：不写入 [animeSearchProvider] 状态、不记搜索历史，
  /// 只按名找到可用于播放的命中项。推荐页 / 分类页点击走这条，
  /// 避免把 UI 搜索状态带起来（点击推荐不应跳搜索页）。
  Future<AnimeHit?> findHit(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return null;
    final rules = (await AppDatabase.instance.loadAnimeRules())
        .where((r) => r.enabled)
        .toList();
    if (rules.isEmpty) return null;
    final lower = kw.toLowerCase();
    final all = <AnimeHit>[];
    await Future.wait(rules.map((rule) async {
      // 与 _fetchRuleEntries 保持一致的 8 秒上限：
      // httpOnce 最长 45 秒，没有 timeout 时一条慢规则就能让
      // "点推荐"卡住半分钟，看起来像完全没响应。
      final (hits, _, _) = await _searchRule(rule, kw).timeout(
        const Duration(seconds: 8),
        onTimeout: () => (const <AnimeHit>[], 'error', ''),
      );
      all.addAll(hits);
    }));
    if (all.isEmpty) return null;
    // 优先完全同名，否则第一条命中。
    return all.firstWhere(
      (h) => h.name.toLowerCase() == lower,
      orElse: () => all.first,
    );
  }

  /// 分集请求：保留全部线路，每条线路生成一组 Episode。
  Future<List<Episode>> fetchEpisodes(AnimeHit hit, String mediaId) async {
    final rule = hit.rule;
    try {
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final result = await _engine.queryChapters(cfg, hit.sourceId);
      final headers = <String, String>{...cfg.headers};
      if (cfg.userAgent.isNotEmpty) headers['User-Agent'] = cfg.userAgent;
      if (cfg.referer.isNotEmpty) headers['Referer'] = cfg.referer;

      final episodes = <Episode>[];
      for (var ri = 0; ri < result.roads.length; ri++) {
        final road = result.roads[ri];
        for (var ei = 0; ei < road.urls.length; ei++) {
          episodes.add(Episode(
            id: '$mediaId:$ri:$ei',
            mediaId: mediaId,
            title: ei < road.names.length && road.names[ei].isNotEmpty
                ? road.names[ei]
                : '第${ei + 1}集',
            url: road.urls[ei],
            index: episodes.length,
            line: road.name,
            headers: headers,
          ));
        }
      }
      state = state.copyWith(episodeError: '');
      return episodes;
    } on AnimeRuleException catch (e) {
      state = state.copyWith(episodeError: e.message);
      return const <Episode>[];
    } catch (_) {
      state = state.copyWith(episodeError: '分集解析失败');
      return const <Episode>[];
    }
  }
}

final animeSearchProvider =
    NotifierProvider<AnimeSearchController, AnimeState>(
        AnimeSearchController.new);

/// 观看历史：读本地 anime_history 表（由播放链路写入）。
final animeHistoryProvider =
    FutureProvider<List<AnimeHistoryEntry>>((ref) async {
  return AppDatabase.instance.loadAnimeHistory();
});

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

  factory BangumiItem.fromJson(Map<String, Object?> j) {
    // weekday 兼容两种形态：日历接口的 {id: n} 与缓存里的整数。
    final weekdayRaw = j['weekday'];
    var weekday = 0;
    if (weekdayRaw is int) {
      weekday = weekdayRaw;
    } else if (weekdayRaw is Map && weekdayRaw['id'] is int) {
      weekday = weekdayRaw['id'] as int;
    }
    final images = (j['images'] ?? const {}) as Map;
    final rating = (j['rating'] ?? const {}) as Map;
    return BangumiItem(
      name: (j['name'] ?? '') as String,
      nameCn: (j['name_cn'] ?? '') as String,
      weekday: weekday,
      cover: (images['common'] ?? '') as String,
      score: rating['score'] is num ? (rating['score'] as num).toDouble() : 0,
    );
  }

  /// v0 搜索 / 条目接口的条目结构（无 weekday，日历数据用 weekday 传入）。
  factory BangumiItem.fromV0(Map<String, Object?> j, {int weekday = 0}) {
    final images = (j['images'] ?? const {}) as Map;
    final rating = (j['rating'] ?? const {}) as Map;
    return BangumiItem(
      name: (j['name'] ?? '').toString(),
      nameCn: (j['name_cn'] ?? '').toString(),
      weekday: weekday,
      cover: (images['common'] ?? images['large'] ?? images['medium'] ?? '')
          .toString(),
      score: rating['score'] is num ? (rating['score'] as num).toDouble() : 0,
    );
  }

  Map<String, Object?> toJson() => {
        'name': name,
        'name_cn': nameCn,
        'weekday': weekday,
        'cover': cover,
        'score': score,
      };
}

// ---------------------------------------------------------------------------
// Bangumi 推荐 / 分类：数据库缓存优先，按天更新，离线保留旧缓存。
// ---------------------------------------------------------------------------

const String kBangumiRecommendKey = 'anime_recommend';

/// 动漫分类：中文标签 → AniList genre（Bangumi tag 搜索仍用中文标签）。
const List<(String, String)> kAnimeCategories = [
  ('热血', 'Action'), ('恋爱', 'Romance'), ('搞笑', 'Comedy'),
  ('治愈', 'Slice of Life'), ('奇幻', 'Fantasy'), ('科幻', 'Sci-Fi'),
  ('悬疑', 'Mystery'), ('惊悚', 'Thriller'), ('运动', 'Sports'),
  ('机甲', 'Mecha'), ('音乐', 'Music'), ('冒险', 'Adventure'),
];

String animeGenreFor(String label) {
  for (final (l, g) in kAnimeCategories) {
    if (l == label) return g;
  }
  return 'Action';
}

/// AniList GraphQL：Bangumi 被 DNS 污染时的备用数据源（自带封面/评分/放送日）。
const String kAniListApi = 'https://graphql.anilist.co';

Future<List<BangumiItem>> _fetchAniList({String? genre}) async {
  // AniList 在 Cloudflare 后面：dart:io HttpClient 的压缩协商会拿到
  // 解不了的二进制体（FormatException），强制 identity 返回纯 JSON。
  final dio = httpOnce(headers: {
    'content-type': 'application/json',
    'Accept-Encoding': 'identity',
  });
  const fields = '''
      title { native romaji english userPreferred }
      coverImage { extraLarge }
      averageScore
      nextAiringEpisode { airingAt }
    ''';
  final query = genre == null
      ? 'query { Page(perPage: 30) { media(type: ANIME, status: RELEASING, '
          'sort: POPULARITY_DESC, isAdult: false) { $fields } } }'
      : 'query (\$genre: String) { Page(perPage: 30) { media(type: ANIME, '
          'genre: \$genre, sort: POPULARITY_DESC, isAdult: false) '
          '{ $fields } } }';
  final resp = await dio.post<List<int>>(
    kAniListApi,
    data: {
      'query': query,
      if (genre != null) 'variables': {'genre': genre},
    },
    options: Options(responseType: ResponseType.bytes),
  );
  // Cloudflare 可能返回 gzip 压缩体：按魔数检测后手动解压再解析 JSON。
  final raw = resp.data ?? const <int>[];
  var data = utf8.decode(raw, allowMalformed: true);
  if (raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b) {
    data = utf8.decode(gzip.decode(raw));
  }
  dio.close(force: true);
  final decoded = jsonDecode(data) as Map<String, Object?>;
  final page = decoded['data'] as Map<String, Object?>?;
  final media = page?['Page'] is Map
      ? ((page!['Page'] as Map)['media'] as List? ?? const [])
      : const [];
  final items = <BangumiItem>[];
  for (final e in media) {
    if (e is! Map) continue;
    final title = (e['title'] ?? const {}) as Map;
    final cover = (e['coverImage'] ?? const {}) as Map;
    final airing = e['nextAiringEpisode'] as Map?;
    // 放送日：下次放送 unix 时间戳 → 周一=1 ... 周日=7。
    var weekday = 0;
    if (airing?['airingAt'] is int) {
      final at = DateTime.fromMillisecondsSinceEpoch(
          (airing!['airingAt'] as int) * 1000);
      weekday = at.weekday;
    }
    final score = e['averageScore'] is num
        ? (e['averageScore'] as num).toDouble() / 10 // 0-100 → 10 分制
        : 0.0;
    // 显示名优先英文/userPreferred，副名用原名。
    final display = (title['english'] ?? title['userPreferred'] ??
            title['romaji'] ?? title['native'] ?? '')
        .toString();
    items.add(BangumiItem(
      name: (title['native'] ?? '').toString(),
      nameCn: display,
      weekday: weekday,
      cover: (cover['extraLarge'] ?? '').toString(),
      score: score,
    ));
  }
  return items;
}

/// Bangumi 条目的 SQLite 缓存：{updated_at, items:[BangumiItem...]}。
class BangumiCache {
  const BangumiCache._();

  /// 返回 (条目, 缓存时间)；无缓存或损坏返回 null。过期不删除，
  /// 由调用方决定「先展示旧缓存 + 后台刷新」。
  static Future<(List<BangumiItem>, double)?> load(String key) async {
    final raw = await AppDatabase.instance.loadRawCatalog(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final data = jsonDecode(raw) as Map<String, Object?>;
      final ts = data['updated_at'];
      final list = data['items'];
      final items = <BangumiItem>[];
      if (list is List) {
        for (final e in list) {
          if (e is Map) {
            items.add(BangumiItem.fromJson(
                Map<String, Object?>.from(e)));
          }
        }
      }
      return (
        items,
        ts is num ? ts.toDouble() : 0.0,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String key, List<BangumiItem> items) async {
    await AppDatabase.instance.saveRawCatalog(
      key,
      jsonEncode({
        'updated_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
        'items': [for (final e in items) e.toJson()],
      }),
    );
  }

  static bool isToday(double updatedAt) {
    final written = DateTime.fromMillisecondsSinceEpoch(
        (updatedAt * 1000).round());
    final now = DateTime.now();
    return written.year == now.year &&
        written.month == now.month &&
        written.day == now.day;
  }

  static Future<void> delete(String key) async {
    await AppDatabase.instance.deleteRawCatalog(key);
  }
}

/// 推荐条目统一视图：Bangumi 数据（有封面/评分）或规则搜索命中（可直接观看）。
class RecommendEntry {
  const RecommendEntry({
    required this.name,
    this.altName = '',
    this.cover = '',
    this.score = 0,
    this.weekday = 0,
    this.hit,
    this.ruleName = '',
  });

  /// 显示名（Bangumi 时为 name_cn，为空则 name）。
  final String name;

  /// 副名（Bangumi 原名；规则命中为空）。
  final String altName;
  final String cover;
  final double score;
  final int weekday;

  /// 规则来源的命中项（内存态）；缓存恢复时按 ruleName 重建。
  final AnimeHit? hit;

  /// 缓存恢复用：来源规则名，空表示 Bangumi 数据。
  final String ruleName;

  bool get fromRule => hit != null || ruleName.isNotEmpty;

  factory RecommendEntry.fromBangumi(BangumiItem item) => RecommendEntry(
        name: item.nameCn.isNotEmpty ? item.nameCn : item.name,
        altName: item.nameCn.isNotEmpty ? item.name : '',
        cover: item.cover,
        score: item.score,
        weekday: item.weekday,
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'alt_name': altName,
        'cover': cover,
        'score': score,
        'weekday': weekday,
        'rule_name': hit?.rule.name ?? ruleName,
        'source_id': hit?.sourceId ?? '',
      };

  factory RecommendEntry.fromJson(Map<String, Object?> j) => RecommendEntry(
        name: (j['name'] ?? '') as String,
        altName: (j['alt_name'] ?? '') as String,
        cover: (j['cover'] ?? '') as String,
        score: j['score'] is num ? (j['score'] as num).toDouble() : 0,
        weekday: j['weekday'] is int ? j['weekday'] as int : 0,
        ruleName: (j['rule_name'] ?? '') as String,
        // source_id 由 loadRecommendEntries 结合规则表回填。
      );
}

/// 读取条目缓存；[rulesByName] 用于把缓存里的规则命中重建为可直接观看的 hit。
Future<(List<RecommendEntry>, double)?> loadRecommendEntries(
    String key, Map<String, AnimeRule> rulesByName) async {
  final raw = await AppDatabase.instance.loadRawCatalog(key);
  if (raw == null || raw.isEmpty) return null;
  try {
    final data = jsonDecode(raw) as Map<String, Object?>;
    final ts = data['updated_at'];
    final list = data['items'];
    final entries = <RecommendEntry>[];
    if (list is List) {
      for (final e in list) {
        if (e is! Map) continue;
        final entry = RecommendEntry.fromJson(Map<String, Object?>.from(e));
        final sourceId = (e['source_id'] ?? '') as String;
        final rule = entry.ruleName.isEmpty ? null : rulesByName[entry.ruleName];
        entries.add(RecommendEntry(
          name: entry.name,
          altName: entry.altName,
          cover: entry.cover,
          score: entry.score,
          weekday: entry.weekday,
          ruleName: entry.ruleName,
          hit: rule != null ? AnimeHit(rule, entry.name, sourceId) : null,
        ));
      }
    }
    return (entries, ts is num ? ts.toDouble() : 0.0);
  } catch (_) {
    return null;
  }
}

Future<void> saveRecommendEntries(String key, List<RecommendEntry> entries) async {
  await AppDatabase.instance.saveRawCatalog(
    key,
    jsonEncode({
      'updated_at': DateTime.now().millisecondsSinceEpoch / 1000.0,
      'items': [for (final e in entries) e.toJson()],
    }),
  );
}

/// 本地无缓存且 Bangumi 不可达时的推荐兜底：每条启用规则搜一个热门关键词，
/// 命中项直接进观看态，不依赖 Bangumi。
const List<String> kRuleRecommendKeywords = [
  '咒术回战', '鬼灭之刃', '海贼王', '火影忍者', '名侦探柯南',
  '斗罗大陆', '凡人修仙传', '灵笼', '夏目友人帐', '蜡笔小新',
];

/// 并发搜索启用规则填充推荐/分类：每条规则一个关键词（按下标轮换），
/// 攒够 [enoughCount] 条提前返回，不等慢规则；最长等 12 秒。
Future<List<RecommendEntry>> _fetchRuleEntries(
  List<String> keywords, {
  int enoughCount = 24,
}) async {
  final rules = (await AppDatabase.instance.loadAnimeRules())
      .where((r) => r.enabled)
      .toList();
  if (rules.isEmpty || keywords.isEmpty) return const <RecommendEntry>[];
  final engine = AnimeRuleEngine();
  final entries = <RecommendEntry>[];
  final seen = <String>{};

  var finished = false;
  Future.wait(rules.asMap().entries.map((e) async {
    final rule = e.value;
    final keyword = keywords[e.key % keywords.length];
    try {
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final result = await engine
          .search(cfg, keyword)
          .timeout(const Duration(seconds: 8));
      for (final hit in result.items
          .map((it) => AnimeHit(rule, it.name, it.src))
          .take(8)) {
        final name = hit.name.trim();
        if (name.isEmpty || !seen.add(name)) continue;
        entries.add(RecommendEntry(name: name, hit: hit, ruleName: rule.name));
      }
    } catch (_) {
      // 单条规则失败不阻塞其余规则的兜底结果。
    }
  })).whenComplete(() => finished = true);

  // 攒够条数或全部规则完成就提前返回。
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!finished &&
      entries.length < enoughCount &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  return entries.take(60).toList(growable: false);
}

/// Bangumi 放送日历展平（纯拉取，不写缓存）。
Future<List<BangumiItem>> _fetchBangumiRecommend() async {
  final weeks = await BangumiCalendar.instance.calendar();
  final items = <BangumiItem>[];
  for (var i = 0; i < weeks.length; i++) {
    for (final e in weeks[i]) {
      items.add(BangumiItem(
        name: e.name,
        nameCn: e.nameCn,
        weekday: i + 1,
        cover: e.cover,
        score: e.score,
      ));
    }
  }
  return items;
}

/// 缓存条目是否带封面（超过半数有图算有效；无封面 = 规则兜底旧数据）。
bool _entriesHaveCovers(List<RecommendEntry> entries) {
  if (entries.isEmpty) return false;
  final withCover = entries.where((e) => e.cover.isNotEmpty).length;
  return withCover >= entries.length / 2;
}

/// 推荐页：本地缓存优先；缓存无封面（旧规则兜底数据）或无缓存时拉远程：
/// Bangumi → AniList → 规则兜底。
final bangumiRecommendProvider =
    FutureProvider<List<RecommendEntry>>((ref) async {
  final rulesByName = {
    for (final r in await AppDatabase.instance.loadAnimeRules()) r.name: r,
  };
  final cached = await loadRecommendEntries(kBangumiRecommendKey, rulesByName);
  if (cached != null && _entriesHaveCovers(cached.$1)) {
    if (!BangumiCache.isToday(cached.$2)) {
      unawaited(_refreshRecommend());
    }
    return cached.$1;
  }
  // 缓存缺失或全是无封面旧数据：规则兜底与远程数据源并行发起。
  // Bangumi（中文资料最全）5 秒内成功则用 Bangumi，否则用 AniList
  // （可达、自带封面），都不可达再用规则聚合结果，不串行等待。
  final ruleFuture = _fetchRuleEntries(kRuleRecommendKeywords);
  try {
    final items = await _fetchBangumiRecommend()
        .timeout(const Duration(seconds: 5));
    if (items.isNotEmpty) {
      final entries = items.map(RecommendEntry.fromBangumi).toList();
      await saveRecommendEntries(kBangumiRecommendKey, entries);
      return entries;
    }
  } catch (_) {
    // Bangumi 失败走 AniList。
  }
  try {
    final items = await _fetchAniList()
        .timeout(const Duration(seconds: 10));
    if (items.isNotEmpty) {
      final entries = items.map(RecommendEntry.fromBangumi).toList();
      await saveRecommendEntries(kBangumiRecommendKey, entries);
      return entries;
    }
  } catch (_) {
    // AniList 失败走规则兜底。
  }
  final ruleEntries = await ruleFuture;
  if (ruleEntries.isNotEmpty) {
    await saveRecommendEntries(kBangumiRecommendKey, ruleEntries);
    return ruleEntries;
  }
  // 远程全挂但本地有无封面旧数据：至少展示出来。
  return cached?.$1 ?? const <RecommendEntry>[];
});

/// 后台刷新：Bangumi → AniList，任一成功即覆盖缓存。
Future<void> _refreshRecommend() async {
  try {
    final items = await _fetchBangumiRecommend()
        .timeout(const Duration(seconds: 5));
    if (items.isNotEmpty) {
      await saveRecommendEntries(
          kBangumiRecommendKey, items.map(RecommendEntry.fromBangumi).toList());
      return;
    }
  } catch (_) {
    // Bangumi 失败试 AniList。
  }
  try {
    final items = await _fetchAniList().timeout(const Duration(seconds: 10));
    if (items.isNotEmpty) {
      await saveRecommendEntries(
          kBangumiRecommendKey, items.map(RecommendEntry.fromBangumi).toList());
    }
  } catch (_) {
    // 刷新失败保留旧缓存。
  }
}

/// 分类页：本地缓存优先；缓存无封面或无缓存时拉远程：
/// Bangumi tag → AniList genre → 规则兜底。
final bangumiTagProvider =
    FutureProvider.family<List<RecommendEntry>, String>((ref, tag) async {
  final key = 'anime_tag_$tag';
  final rulesByName = {
    for (final r in await AppDatabase.instance.loadAnimeRules()) r.name: r,
  };
  final cached = await loadRecommendEntries(key, rulesByName);
  if (cached != null && _entriesHaveCovers(cached.$1)) {
    if (!BangumiCache.isToday(cached.$2)) {
      unawaited(_refreshBangumiTag(tag));
    }
    return cached.$1;
  }
  final ruleFuture = _fetchRuleEntries([tag], enoughCount: 18);
  try {
    final items = await _fetchBangumiTagItems(tag)
        .timeout(const Duration(seconds: 5));
    if (items.isNotEmpty) {
      final entries = items.map(RecommendEntry.fromBangumi).toList();
      await saveRecommendEntries(key, entries);
      return entries;
    }
  } catch (_) {
    // Bangumi 失败走 AniList genre。
  }
  try {
    final items = await _fetchAniList(genre: animeGenreFor(tag))
        .timeout(const Duration(seconds: 10));
    if (items.isNotEmpty) {
      final entries = items.map(RecommendEntry.fromBangumi).toList();
      await saveRecommendEntries(key, entries);
      return entries;
    }
  } catch (_) {
    // AniList 失败走规则兜底。
  }
  final ruleEntries = await ruleFuture;
  if (ruleEntries.isNotEmpty) {
    await saveRecommendEntries(key, ruleEntries);
    return ruleEntries;
  }
  return cached?.$1 ?? const <RecommendEntry>[];
});

Future<List<BangumiItem>> _fetchBangumiTagItems(String tag) async {
  final dio = httpOnce(headers: {'content-type': 'application/json'});
  final resp = await dio.post<Object?>(
    'https://api.bgm.tv/v0/search/subjects',
    data: {
      'keyword': '',
      'filter': {
        'type': [2], // 2 = 动画
        'tags': [tag],
      },
      'limit': 30,
    },
    options: Options(responseType: ResponseType.plain),
  );
  final data = resp.data?.toString() ?? '';
  dio.close(force: true);
  final decoded = jsonDecode(data) as Map<String, Object?>;
  final list = decoded['data'];
  final items = <BangumiItem>[];
  if (list is List) {
    for (final e in list) {
      if (e is Map) {
        items.add(BangumiItem.fromV0(Map<String, Object?>.from(e)));
      }
    }
  }
  return items;
}

/// 后台刷新：Bangumi tag → AniList genre，任一成功即覆盖缓存。
Future<void> _refreshBangumiTag(String tag) async {
  try {
    final items = await _fetchBangumiTagItems(tag)
        .timeout(const Duration(seconds: 5));
    if (items.isNotEmpty) {
      await saveRecommendEntries(
          'anime_tag_$tag', items.map(RecommendEntry.fromBangumi).toList());
      return;
    }
  } catch (_) {
    // Bangumi 失败试 AniList genre。
  }
  try {
    final items = await _fetchAniList(genre: animeGenreFor(tag))
        .timeout(const Duration(seconds: 10));
    if (items.isNotEmpty) {
      await saveRecommendEntries(
          'anime_tag_$tag', items.map(RecommendEntry.fromBangumi).toList());
    }
  } catch (_) {
    // 刷新失败保留旧缓存。
  }
}

/// Bangumi.tv 每日放送，6 小时缓存，离线静默降级。部分网络环境该域被污染，
/// 上层已用 AniList 作备用数据源。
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
      final resp = await http
          .get('https://api.bgm.tv/calendar')
          .timeout(const Duration(seconds: 5));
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
