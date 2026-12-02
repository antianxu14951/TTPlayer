/// 番剧信息：详情页顶部那块「这是哪部番」的展示数据。
///
/// 【2026-12-02 用户反馈】详情页一度只剩「标题 + 源列表」，封面传进来了却
/// 没用，简介/评分/年份全都没有 —— 用户原话是"动漫链路选择界面我之前说要
/// 展示动漫信息的，现在为什么这块内容没有了"。
///
/// 数据分两层，缺一不可：
/// 1. **入口即时信息**：推荐页的 Bangumi 条目自带封面/评分/原名，搜索结果
///    自带封面。这部分必须立刻显示，不能让用户对着空卡片等网络。
/// 2. **网络补全**：简介 / 年份 / 标签按番名去查。异步到，到了再填
///    （[merged]），失败只是少一段简介。
///
/// 补全走双源：**Bangumi 优先（中文简介），AniList 兜底**。
/// 【2026-12-02 真机取证】`api.bgm.tv` 在用户网络上被 DNS 污染（解析到
/// Facebook / Dropbox 的 IP，`curl` 与 app 内请求一律超时，`bgm.tv` 同样），
/// 只写 Bangumi 等于详情页永远没有简介。AniList 实测 1.0s 返回、字段齐全
/// （日文原名 / 评分 / 年份 / 类型 / 封面），缺点是简介通常为英文。
/// 一旦 Bangumi 超时就把 [_bgmAlive] 置 false，同进程不再重复白等。
///
/// 第 2 层绝不能影响源列表：所有异常都吞掉返回 null，详情页该照常工作。
library;

import 'dart:convert';
import 'dart:io' show gzip;

import 'package:dio/dio.dart';

import '../net/http_client.dart';

/// 番剧展示信息。全部字段都可为空 —— 拿不到就少显示一行，不留空白占位。
class AnimeInfo {
  const AnimeInfo({
    required this.name,
    this.altName = '',
    this.cover = '',
    this.score = 0,
    this.date = '',
    this.summary = '',
    this.tags = const <String>[],
  });

  /// 主标题（中文名优先）。
  final String name;

  /// 原名（日文名，Bangumi 的 `name`）。
  final String altName;

  final String cover;

  /// Bangumi 评分（0~10，0 表示暂无）。
  final double score;

  /// 首播日期原文（`2006-01-07`），可能只有年份。
  final String date;

  /// 简介（Bangumi summary 含大量换行与制作人员信息，展示时截断）。
  final String summary;

  /// 标签（前若干个，作为类型提示）。
  final List<String> tags;

  /// 首播年份；日期解析不出来返回空串。
  String get year {
    final m = RegExp(r'(\d{4})').firstMatch(date);
    return m?.group(1) ?? '';
  }

  /// 用 [extra] 补全自己：已有字段优先，空字段才用对面的。
  ///
  /// 详情页先画入口信息、再吃掉网络结果，正好是"保留已显示的，补上缺的"。
  AnimeInfo merged(AnimeInfo? extra) {
    if (extra == null) return this;
    return AnimeInfo(
      name: name.isNotEmpty ? name : extra.name,
      altName: altName.isNotEmpty ? altName : extra.altName,
      cover: cover.isNotEmpty ? cover : extra.cover,
      score: score > 0 ? score : extra.score,
      date: date.isNotEmpty ? date : extra.date,
      summary: summary.isNotEmpty ? summary : extra.summary,
      tags: tags.isNotEmpty ? tags : extra.tags,
    );
  }
}

const String _bgmSearchApi = 'https://api.bgm.tv/v0/search/subjects';
const String _aniListApi = 'https://graphql.anilist.co';
const String _kitsuApi = 'https://kitsu.io/api/edge/anime';

/// Bangumi 通道的下一次重试时间；null 表示可以尝试。
///
/// 用户网络被 DNS 污染时每次请求都要白等一个超时，十几部番看下来就是
/// 十几秒的空白。失败后静默 10 分钟，之后自动重探 —— 用户换网络或开代理
/// 时会自愈，不必重启 app。
DateTime? _bgmRetryAfter;

bool get _bgmAlive =>
    _bgmRetryAfter == null || DateTime.now().isAfter(_bgmRetryAfter!);

/// 按番名查番剧信息：Bangumi（中文简介）优先，不可用/查不到换 AniList。
///
/// [altName] 是入口自带的原名（推荐页有日文名）。中文名在 AniList 上
/// 搜不到时，用原名再试一次能救回一部分冷门番。
Future<AnimeInfo?> fetchAnimeInfo(String keyword, {String altName = ''}) async {
  final kw = keyword.trim();
  if (kw.isEmpty) return null;

  if (_bgmAlive) {
    final (info, reachable) = await _fetchBgm(kw);
    if (info != null) return info;
    if (!reachable) {
      _bgmRetryAfter = DateTime.now().add(const Duration(minutes: 10));
    }
  }
  // Kitsu：中文可达的兜底通道 —— AniList 对很多中文名索引为空
  // （实测「葬送的芙莉莲」0 结果），而 Kitsu 的 titles 带zh_cn 且
  // filter[text] 能按中文匹配； Bangumi 在被污染的网络下常年关闭。
  final kitsu = await _fetchKitsu(kw);
  if (kitsu != null) return kitsu;
  final info = await _fetchAniList(kw);
  if (info != null) return info;
  final alt = altName.trim();
  if (alt.isNotEmpty && alt != kw) return _fetchAniList(alt);
  return null;
}

/// Bangumi 查询。返回 `(信息, 网络是否可达)`：
/// 可达但查无此条要保留后续尝试（可能是关键词问题），不可达才关掉整条通道。
Future<(AnimeInfo?, bool)> _fetchBgm(String kw) async {
  final dio = httpOnce(
    headers: {'content-type': 'application/json'},
    // 短超时：它只是"顺带试一下"，不能让详情页等它。
    connectTimeout: const Duration(milliseconds: 2500),
    receiveTimeout: const Duration(seconds: 4),
  );
  try {
    final resp = await dio.post<Object?>(
      _bgmSearchApi,
      data: {
        'keyword': kw,
        'sort': 'match',
        // 2 = 动画。不加过滤会搜到三次元与书籍条目。
        'filter': {
          'type': [2],
        },
      },
      options: Options(responseType: ResponseType.plain),
    );
    return (parseAnimeSearch(resp.data, kw), true);
  } catch (_) {
    return (null, false);
  } finally {
    dio.close(force: true);
  }
}

/// AniList GraphQL 查询：只取详情页要展示的字段，别拉整个条目。
const String _aniListQuery = '''
query (\$search: String) {
  Media(search: \$search, type: ANIME, isAdult: false) {
    title { native romaji english }
    description(asHtml: false)
    averageScore
    startDate { year }
    genres
    coverImage { extraLarge large }
  }
}
''';

Future<AnimeInfo?> _fetchAniList(String kw) async {
  final dio = httpOnce(
    headers: {
      'content-type': 'application/json',
      // AniList 在 Cloudflare 后面：压缩协商失败会拿到解不了的字节体。
      'Accept-Encoding': 'identity',
    },
    connectTimeout: const Duration(seconds: 6),
    receiveTimeout: const Duration(seconds: 8),
  );
  try {
    final resp = await dio.post<List<int>>(
      _aniListApi,
      data: {
        'query': _aniListQuery,
        'variables': {'search': kw},
      },
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = resp.data ?? const <int>[];
    var text = utf8.decode(raw, allowMalformed: true);
    // Cloudflare 可能无视 identity 返回 gzip：按魔数判断后手动解压。
    if (raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b) {
      text = utf8.decode(gzip.decode(raw));
    }
    return parseAniListSearch(text, fallbackName: kw);
  } catch (_) {
    return null;
  } finally {
    dio.close(force: true);
  }
}

/// AniList 类型 → 中文标签。用户看到「动作」比「Action」更快认。
const Map<String, String> _genreCn = {
  'Action': '动作',
  'Adventure': '冒险',
  'Comedy': '喜剧',
  'Drama': '剧情',
  'Ecchi': '福利',
  'Fantasy': '奇幻',
  'Horror': '恐怖',
  'Mahou Shoujo': '魔法少女',
  'Mecha': '机甲',
  'Music': '音乐',
  'Mystery': '悬疑',
  'Psychological': '心理',
  'Romance': '恋爱',
  'Sci-Fi': '科幻',
  'Slice of Life': '日常',
  'Sports': '运动',
  'Supernatural': '超自然',
  'Thriller': '惊悚',
};

/// 解析 AniList GraphQL 响应（字符串或已解码的 Map 都接）。
AnimeInfo? parseAniListSearch(Object? raw, {String fallbackName = ''}) {
  Object? decoded = raw;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  final data = decoded['data'];
  if (data is! Map) return null;
  final media = data['Media'];
  if (media is! Map) return null;

  final title = media['title'] is Map ? media['title'] as Map : const {};
  final cover = media['coverImage'] is Map ? media['coverImage'] as Map : const {};
  final start = media['startDate'] is Map ? media['startDate'] as Map : const {};
  final native = (title['native'] ?? '').toString().trim();
  final romaji = (title['romaji'] ?? '').toString().trim();
  final english = (title['english'] ?? '').toString().trim();

  final genres = <String>[];
  final rawGenres = media['genres'];
  if (rawGenres is List) {
    for (final g in rawGenres) {
      final key = g.toString().trim();
      if (key.isEmpty) continue;
      final cn = _genreCn[key];
      if (cn != null && !genres.contains(cn)) genres.add(cn);
    }
  }

  final score = media['averageScore'];
  final year = start['year'];

  return AnimeInfo(
    name: fallbackName.isNotEmpty ? fallbackName : native,
    // 副标题优先日文原名（AniList 的 native），其次罗马音。
    altName: native.isNotEmpty && native != fallbackName
        ? native
        : (romaji.isNotEmpty && romaji != fallbackName ? romaji : english),
    cover: (cover['extraLarge'] ?? cover['large'] ?? '').toString(),
    score: score is num ? score.toDouble() / 10 : 0,
    date: year is int ? '$year' : '',
    summary: _plainText((media['description'] ?? '').toString()),
    tags: genres,
  );
}

/// Kitsu 查询：JSON API，`filter[text]` 对中文标题（titles.zh_cn 与
/// 同义词）有索引。Bangumi 不可达时这是中文命名的唯一可靠封面来源。
Future<AnimeInfo?> _fetchKitsu(String kw) async {
  final dio = httpOnce(
    headers: {
      'accept': 'application/vnd.api+json',
      // 与 AniList 同理：CDN/压缩协商出问题会拿到解不了的字节体。
      'Accept-Encoding': 'identity',
    },
    connectTimeout: const Duration(seconds: 6),
    receiveTimeout: const Duration(seconds: 8),
  );
  try {
    final resp = await dio.get(
      _kitsuApi,
      queryParameters: <String, Object?>{
        'filter[text]': kw,
        'page[limit]': 5,
      },
    );
    return parseKitsuSearch(resp.data, fallbackName: kw);
  } catch (_) {
    return null;
  } finally {
    dio.close(force: true);
  }
}

/// 解析 Kitsu JSON:API 响应，挑出最匹配 [fallbackName] 的一条。
///
/// 纯函数，可脱网测。`data[].attributes` 里取：
/// - 海报：posterImage.medium（卡片尺寸够用，省流量）→ original 兜底；
/// - 评分：averageRating 是百分制字符串（"88.85"）→ /10 折 10 分制；
/// - 中文名：titles.zh_cn（zh_hk/zh_hant 也可能是繁体，一并列作候选）。
AnimeInfo? parseKitsuSearch(Object? raw, {String fallbackName = ''}) {
  Object? decoded = raw;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
  if (decoded is! Map) return null;
  final data = decoded['data'];
  if (data is! List || data.isEmpty) return null;

  final kw = fallbackName.trim().toLowerCase();
  Map? best;
  var bestScore = -1;
  for (final item in data) {
    if (item is! Map) continue;
    final attrs = item['attributes'];
    if (attrs is! Map) continue;
    // 与 Bangumi 通道同样的思路：候选标题里命中关键词多的优先，
    // 没有任何命中的按顺序兜底（接口本身就是按相关度返回的）。
    var score = 0;
    for (final t in _kitsuTitleCandidates(attrs)) {
      final v = t.toLowerCase();
      if (v.isEmpty) continue;
      if (v == kw) score += 3;
      if (kw.isNotEmpty && v.contains(kw)) score += 2;
      if (kw.isNotEmpty && kw.contains(v)) score += 1;
    }
    if (score > bestScore) {
      bestScore = score;
      best = attrs;
    }
    best ??= attrs;
  }
  if (best == null) return null;

  final titles = best['titles'] is Map ? best['titles'] as Map : const {};
  final poster = best['posterImage'] is Map
      ? best['posterImage'] as Map
      : const {};
  final cover = best['coverImage'] is Map ? best['coverImage'] as Map : const {};
  final rating = double.tryParse((best['averageRating'] ?? '').toString());

  return AnimeInfo(
    name: fallbackName,
    altName: _kitsuAltName(titles, fallbackName),
    cover: (poster['medium'] ??
            poster['original'] ??
            poster['large'] ??
            cover['original'] ??
            '')
        .toString(),
    score: rating == null ? 0 : (rating / 10),
    date: (best['startDate'] ?? '').toString(),
    summary: _plainText((best['synopsis'] ?? '').toString()),
    tags: const <String>[],
  );
}

/// Kitsu 的标题候选池：titles 全语言 + synonyms。
List<String> _kitsuTitleCandidates(Map attrs) {
  final titles = attrs['titles'];
  final out = <String>[];
  if (titles is Map) {
    for (final v in titles.values) {
      final s = v.toString().trim();
      if (s.isNotEmpty) out.add(s);
    }
  }
  final syn = attrs['synonyms'];
  if (syn is List) {
    for (final s in syn) {
      // synonyms 可能是字符串或 {text: ...} 对象两种形状。
      final text = s is Map ? (s['text'] ?? '').toString() : s.toString();
      final v = text.trim();
      if (v.isNotEmpty) out.add(v);
    }
  }
  return out;
}

/// 副标题：优先日文原名（ja_jp），其次罗马音/英文名（en_jp 是日文名的
/// 罗马音拼写），与 AniList 通道的语义对齐。
String _kitsuAltName(Map titles, String fallbackName) {
  for (final key in ['ja_jp', 'en_jp', 'en']) {
    final v = (titles[key] ?? '').toString().trim();
    if (v.isNotEmpty && v != fallbackName) return v;
  }
  return '';
}

/// AniList 的 description 偶尔带 HTML 片段（`<br>`、`<i>`），去掉标签并把
/// 连续空行压成一行，避免详情页里出现一屏空白。
String _plainText(String raw) {  if (raw.isEmpty) return '';
  var s = raw.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
  s = s.replaceAll(RegExp(r'<[^>]+>'), '');
  s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return s.trim();
}

/// 解析 Bangumi `v0/search/subjects` 的响应体，挑出最匹配 [keyword] 的一条。
///
/// 抽成公开函数是为了能脱网测：真实网络在测试进程里不可用，
/// 但"响应怎么解析、挑哪一条"恰恰是最容易出错的地方。
AnimeInfo? parseAnimeSearch(Object? raw, String keyword) {
  final kw = keyword.trim();
  if (kw.isEmpty) return null;
  final subject = _pick(_subjects(raw), kw);
  return subject == null ? null : _fromSubject(subject);
}

/// 解析 v0 搜索响应体。
///
/// `ResponseType.plain` 对 JSON 响应不一定生效（见 rule_engine 的复盘），
/// `data` 可能已经是 Map，也可能还是字符串，两种都得接。
List<Map<String, Object?>> _subjects(Object? raw) {
  Object? decoded = raw;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return const <Map<String, Object?>>[];
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return const <Map<String, Object?>>[];
    }
  }
  if (decoded is! Map) return const <Map<String, Object?>>[];
  final list = decoded['data'];
  if (list is! List) return const <Map<String, Object?>>[];
  return <Map<String, Object?>>[
    for (final e in list)
      if (e is Map) Map<String, Object?>.from(e),
  ];
}

/// 从搜索结果里挑最匹配的一条。
///
/// Bangumi 的 match 排序仍会把「名侦探柯南 剧场版」这类条目排前面，
/// 所以先找名字完全相等的，再找互相包含的，最后才退回第一条。
Map<String, Object?>? _pick(List<Map<String, Object?>> list, String kw) {
  if (list.isEmpty) return null;
  final lower = kw.toLowerCase();
  String nameOf(Map<String, Object?> j) =>
      (j['name_cn'] ?? '').toString().trim().toLowerCase();
  String origOf(Map<String, Object?> j) =>
      (j['name'] ?? '').toString().trim().toLowerCase();

  for (final j in list) {
    if (nameOf(j) == lower || origOf(j) == lower) return j;
  }
  for (final j in list) {
    final a = nameOf(j);
    final b = origOf(j);
    if (a.isNotEmpty && (a.contains(lower) || lower.contains(a))) return j;
    if (b.isNotEmpty && (b.contains(lower) || lower.contains(b))) return j;
  }
  return list.first;
}

AnimeInfo _fromSubject(Map<String, Object?> j) {
  final images = j['images'] is Map ? j['images'] as Map : const {};
  final rating = j['rating'] is Map ? j['rating'] as Map : const {};

  final nameCn = (j['name_cn'] ?? '').toString().trim();
  final orig = (j['name'] ?? '').toString().trim();

  final tags = <String>[];
  final rawTags = j['tags'];
  if (rawTags is List) {
    for (final t in rawTags) {
      if (t is Map) {
        final n = (t['name'] ?? '').toString().trim();
        if (n.isNotEmpty && !tags.contains(n)) tags.add(n);
      }
      if (tags.length >= 6) break;
    }
  }

  final score = rating['score'];
  return AnimeInfo(
    name: nameCn.isNotEmpty ? nameCn : orig,
    // 中文名与原名相同时不重复显示。
    altName: nameCn.isNotEmpty && orig.isNotEmpty && orig != nameCn ? orig : '',
    cover: (images['large'] ?? images['common'] ?? images['medium'] ?? '')
        .toString(),
    score: score is num ? score.toDouble() : 0,
    date: (j['date'] ?? '').toString().trim(),
    summary: (j['summary'] ?? '').toString().trim(),
    tags: tags,
  );
}
