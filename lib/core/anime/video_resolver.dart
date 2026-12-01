/// 动漫分集页 → 真实媒体地址的解析工具集。
///
/// 两条通道：纯 HTTP 正则（直链 / HTML / JSON / iframe）与 headless WebView2
/// 媒体请求嗅探，分别由 [httpAnimeVideoCandidates] / [webviewAnimePlaySources]
/// 暴露。上层 anime_view 并行取候选、逐条试播，解析不出来则摊开播放源层让用户挑。
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../net/http_client.dart';
import 'road_logic.dart' show looksLikeHls;
import 'rule_engine.dart' show normalizeAnimeUrl;
import 'webview_resolver.dart';


class AnimeVideoResolveException implements Exception {
  const AnimeVideoResolveException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'AnimeVideoResolveException: $message';
}

class ResolvedAnimeVideo {
  const ResolvedAnimeVideo({
    required this.url,
    required this.pageUrl,
    required this.headers,
    this.fromPage = false,
    this.isHls = false,
  });

  final String url;
  final String pageUrl;
  final Map<String, String> headers;
  final bool fromPage;

  /// 已知是 HLS 清单（原生嗅探按响应体 `#EXTM3U` 判定，或地址形状像 m3u8）。
  ///
  /// ⚠️ 仅作信息保留，**不驱动 mpv 属性**。曾经据此设 `demuxer-lavf-format=hls`，
  /// 本机 libmpv 实测会令 HLS 永远缓冲（时长恒 0、无报错），是"动漫全都播不了"
  /// 的直接原因。ffmpeg 自己按 `#EXTM3U` 嗅探即可，不需要也不应该手动指定。
  final bool isHls;
}

/// 规则里声明的自定义请求头 + 默认 UA/Referer 的统一构造。
Map<String, String> animeHeadersFor(
  String url,
  Map<String, String> ruleHeaders,
  String userAgent,
  String referer,
) {
  final uri = Uri.tryParse(url);
  final origin = uri != null && uri.host.isNotEmpty
      ? '${uri.scheme}://${uri.host}/'
      : '';
  return <String, String>{
    'User-Agent': userAgent.isEmpty ? kUserAgent : userAgent,
    'Referer': referer.isEmpty ? origin : referer,
    ...ruleHeaders,
  };
}

/// 播放地址可选条目：URL + 对应请求头。
class AnimeVideoCandidates {
  const AnimeVideoCandidates({
    required this.pageUrl,
    required this.urls,
    required this.headers,
  });

  final String pageUrl;
  final List<String> urls;

  /// 所有 URL 共享同一套请求头（同源；Referer 取分集页 origin）。
  final Map<String, String> headers;

  bool get isEmpty => urls.isEmpty;
}

/// 一个可试播的播放源：谁给的、给的是什么地址、带什么请求头。
///
/// Kazumi 的播放面板列的是「线路」，我们列的是「真正能喂给 mpv 的地址」——
/// 同一集里网页正则可能吐出正片、预告、广告好几条，webview 嗅探又可能给一条，
/// 让用户看见并自己挑，比程序静默猜一条要可靠。
class AnimePlaySource {
  const AnimePlaySource({
    required this.url,
    required this.headers,
    required this.kind,
    required this.label,
    this.fromPage = true,
    this.isHls = false,
  });

  /// 原始媒体地址（未做任何改写）。
  final String url;

  /// 该地址对应的请求头（UA / Referer / 规则自定义头）。
  final Map<String, String> headers;

  /// 来源类型，见 [kAnimePlayHttp] / [kAnimePlayWebviewMedia]。
  final String kind;

  /// 给用户看的短标签，如「网页提取 1」「动态嗅探」。
  final String label;

  /// 地址是从分集页里挖出来的（而非探针自己重构的）。
  final bool fromPage;

  /// 已确认是 HLS 清单（见 [ResolvedAnimeVideo.isHls]）。
  final bool isHls;

  /// 去重用的稳定键：地址 + 来源类型（同一地址不同来源算不同源）。
  String get key => '$kind|$url';

  String get host {
    final uri = Uri.tryParse(url);
    final h = uri?.host ?? '';
    return h.isNotEmpty ? h : url;
  }

  ResolvedAnimeVideo toResolved() => ResolvedAnimeVideo(
        url: url,
        pageUrl: url,
        headers: headers,
        fromPage: fromPage,
        isHls: isHls,
      );
}

/// 网页正则里挖到的媒体地址。
const String kAnimePlayHttp = 'http';

/// webview 嗅探到的媒体请求本身。
const String kAnimePlayWebviewMedia = 'webview-media';

/// 只做纯 HTTP 正则提取，返回页面上全部候选地址（不试播）。
///
/// 供「与 webview 嗅探并行」的快速通道使用：一条分集页往往同时藏着
/// 预卷广告与正片，逐个交给 libmpv 试播比任何静态规则都准。
Future<AnimeVideoCandidates> httpAnimeVideoCandidates(
  String pageUrl, {
  Map<String, String> ruleHeaders = const <String, String>{},
  String userAgent = '',
  String referer = '',
  Duration timeout = const Duration(seconds: 6),
  Future<String> Function(
    String url,
    Map<String, String> headers,
    Duration timeout,
  )? fetchText,
}) async {
  final normalized = normalizeAnimeUrl('', pageUrl);
  final headers =
      animeHeadersFor(normalized, ruleHeaders, userAgent, referer);
  if (AnimeVideoResolver.isMediaUrl(normalized)) {
    return AnimeVideoCandidates(
      pageUrl: pageUrl,
      urls: [normalized],
      headers: headers,
    );
  }
  final resolver = AnimeVideoResolver(fetchText: fetchText);

  // 【2026-12-02 真机取证 giriGiriLove】分集地址本身就是个「包装页」：
  //   https://pl.girigirilove.com/addons/aplyer/atom.php?key=0&url=<URL编码的 .m3u8>
  // 它的路径是 atom.php，`isMediaUrl` 判否，于是我们去抓这个地址，抓到的是
  // 一个 1.2KB 的 AtomPlayer HTML 壳（真地址在 `?url=` 里，由页面 JS 读出来塞给
  // hls.js）。旧逻辑在这里直接返回 0 个候选 —— 页面里躺着一条能播的 m3u8，
  // 我们却报"没有可播放地址"。baimao 的 artplayer 壳（`index.html?url=…`）同理。
  final directFromWrapper = AnimeVideoResolver.unwrapMediaParams(normalized);
  if (directFromWrapper.isNotEmpty) {
    return AnimeVideoCandidates(
      pageUrl: pageUrl,
      urls: List<String>.unmodifiable(directFromWrapper),
      headers: headers,
    );
  }

  final html = await resolver.fetchPage(normalized, headers, timeout);
  // macCMS 的 player_aaaa：明文正则一条都抓不到时，这里往往才是真地址。
  final fromPlayer = resolver.extractPlayerUrls(html);
  final playerMedia = fromPlayer
      .where(AnimeVideoResolver.isMediaUrl)
      .toList(growable: false);
  final playerPages = fromPlayer
      .where((u) => !AnimeVideoResolver.isMediaUrl(u))
      .where((u) => u.startsWith('http://') || u.startsWith('https://'))
      .toList(growable: false);
  final urls = <String>[
    ...resolver.extractCandidates(html, normalized),
    ...playerMedia,
    ...await resolver.extractEmbedCandidates(
      html,
      normalized,
      ruleHeaders: ruleHeaders,
      userAgent: userAgent,
      referer: referer,
      timeout: timeout,
    ),
    ...await resolver.extractPages(
      playerPages,
      ruleHeaders: ruleHeaders,
      userAgent: userAgent,
      referer: referer,
      timeout: timeout,
    ),
  ];
  // 候选里可能还有「包装页」（iframe 的播放器外壳），把内层直链提到最前面。
  final expanded = <String>[];
  for (final u in urls) {
    for (final inner in AnimeVideoResolver.unwrapMediaParams(u)) {
      if (!expanded.contains(inner)) expanded.add(inner);
    }
  }
  for (final u in urls) {
    if (!expanded.contains(u)) expanded.add(u);
  }
  return AnimeVideoCandidates(
    pageUrl: pageUrl,
    urls: List<String>.unmodifiable(expanded),
    headers: headers,
  );
}

/// 网页正则给出的全部候选，逐条打上来源标签（去重，按出现顺序）。
///
/// [httpAnimeVideoCandidates] 只回地址列表；播放源选择层需要「这是第几条」
/// 才能把候选排成 网页提取 1 / 2 / 3 给用户挑。
Future<List<AnimePlaySource>> httpAnimePlaySources(
  String pageUrl, {
  Map<String, String> ruleHeaders = const <String, String>{},
  String userAgent = '',
  String referer = '',
  Duration timeout = const Duration(seconds: 6),
  Future<String> Function(
    String url,
    Map<String, String> headers,
    Duration timeout,
  )? fetchText,
}) async {
  final list = await httpAnimeVideoCandidates(
    pageUrl,
    ruleHeaders: ruleHeaders,
    userAgent: userAgent,
    referer: referer,
    timeout: timeout,
    fetchText: fetchText,
  );
  final out = <AnimePlaySource>[];
  final seen = <String>{};
  for (var i = 0; i < list.urls.length; i++) {
    final url = list.urls[i];
    if (!seen.add(url)) continue;
    out.add(AnimePlaySource(
      url: url,
      headers: list.headers,
      kind: kAnimePlayHttp,
      label: '网页提取 ${out.length + 1}',
      // 网页正则只能靠地址形状判 HLS；形状不像也没关系，
      // 真正的判据在嗅探通道（原生按内容判定）。
      isHls: looksLikeHls(url),
    ));
  }
  return List<AnimePlaySource>.unmodifiable(out);
}

/// webview 嗅探给出的播放源（未做任何静态过滤）。
///
/// 注意与 [httpAnimeVideoCandidates] 的分工：那条通道只相信 URL 形状，
/// 而嗅探拿到的是**播放器真的请求了什么**，形状可能完全不像媒体文件
/// （`blob:`、无扩展名、带签名参数的 m3u8 代理），所以这里不做形状过滤，
/// 只排除明显不是媒体的协议与非媒体地址，其余交给 libmpv 判定。
Future<List<AnimePlaySource>> webviewAnimePlaySources(
  String pageUrl,
  String userAgent,
  String referer, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  // 请求头对齐 Kazumi：只给 UA + 规则显式声明的 Referer。
  //
  // 这里**不能**像网页提取那样补分集页 origin 当 Referer：嗅探到的 m3u8
  // 往往来自第三方播放器域（player.xxx.com），而分集页 origin 不在它的
  // 防盗链白名单里，带上去反而直接 403；Kazumi 对这种情况就是"不带 Referer"。
  final headers = <String, String>{
    'User-Agent': userAgent.isEmpty ? kUserAgent : userAgent,
    if (referer.isNotEmpty) 'Referer': referer,
  };

  // 顺序即优先级：播放器真的请求过的地址最可能直接能播，排在最前。
  final captured = await WebviewVideoResolver.instance
      .resolveMany(pageUrl, timeout: timeout)
      .catchError((_) => const <SniffedMedia>[]);
  return sniffedToPlaySources(captured, headers);
}

/// 把嗅探结果整理成播放源候选（**纯函数**，脱网可测）。
///
/// 三条规则，任何一条写错都会让"嗅探到了却一条候选都没有"：
/// 1. 只留 http(s)；脚本/样式永远不是媒体（`hls.min.js` 会骗过形状判断）。
/// 2. 外壳地址（`player.html?url=<编码的 m3u8>`）先解包成直链。
/// 3. 去重只做一次，且在解包**之后** —— 解包前后各 `seen.add` 一次，
///    会把所有不需要解包的直链全部丢掉。
List<AnimePlaySource> sniffedToPlaySources(
  List<SniffedMedia> captured,
  Map<String, String> headers,
) {
  final out = <AnimePlaySource>[];
  final seen = <String>{};
  for (final media in captured) {
    var url = media.url;
    if (url.isEmpty) continue;
    final lower = url.toLowerCase();
    if (!(lower.startsWith('http://') || lower.startsWith('https://'))) {
      continue;
    }
    if (lower.contains('.js') || lower.contains('.css')) continue;
    final direct = AnimeVideoResolver.unwrapMediaParams(url);
    if (direct.isNotEmpty) url = direct.first;
    if (url.isEmpty || !seen.add(url)) continue;
    out.add(AnimePlaySource(
      url: url,
      headers: headers,
      kind: kAnimePlayWebviewMedia,
      label: out.isEmpty ? '动态嗅探' : '动态嗅探 ${out.length + 1}',
      // 原生层给的结论：`#EXTM3U` 响应体 → hls，video/* → 非 hls。
      isHls: media.isHls,
    ));
  }
  return List<AnimePlaySource>.unmodifiable(out);
}

class AnimeVideoResolver {
  /// 注入抓页函数便于单测；默认走真实 HTTP。
  AnimeVideoResolver({this.fetchText});

  final Future<String> Function(
    String url,
    Map<String, String> headers,
    Duration timeout,
  )?
      fetchText;

  /// 媒体地址正则的**尾部**必须排除标点。
  ///
  /// 【2026-12-01 实测】旧写法尾部是 `[^\s<>]*`，在 maccms 站上会吃进 JS 字符串的
  /// 收尾标点，抓出 `https://…/index.m3u8',` 这种地址：
  /// 页面里明摆着一条好 m3u8，我们却先把坏地址交给 mpv，等它 12s+12s 判超时，
  /// 用户看到的就是"线路加载出来了但播不了/一直转圈"。
  /// 真正能播的那条被排到了第二个候选，很多集只有一条地址时就彻底播不了。
  ///
  /// `\x22` / `\x27` 分别代表 `"` 和 `'`，这样整条正则可以保持 raw string。
  static const String _urlTail = r'''[^\s<>\x22\x27,;)\]}|]*''';

  final RegExp _m3u8Re = RegExp(
    r'https?://[^\s<>\x22\x27,;)\]}]+?\.m3u8' + _urlTail,
    caseSensitive: false,
  );
  final RegExp _mp4Re = RegExp(
    r'https?://[^\s<>\x22\x27,;)\]}]+?\.(mp4|m4v|webm|flv)' + _urlTail,
    caseSensitive: false,
  );
  final RegExp _srcRe = RegExp(
    r'''(?:src|url|file)\s*[:=]\s*["']([^"']+)["']''',
    caseSensitive: false,
  );
  final RegExp _iframeRe = RegExp(
    r'''<iframe[^>]*src\s*=\s*["']([^"']+)["']''',
    caseSensitive: false,
  );

  /// [ruleHeaders] 是规则里声明的自定义请求头，[userAgent]/[referer] 是规则级覆盖。
  /// [reject] 里是调用方已试播失败的地址，跳过。
  Future<ResolvedAnimeVideo> resolve(
    String pageUrl, {
    Map<String, String> ruleHeaders = const <String, String>{},
    String userAgent = '',
    String referer = '',
    Duration timeout = const Duration(seconds: 15),
    Set<String> reject = const <String>{},
  }) async {
    final normalized = normalizeAnimeUrl('', pageUrl);
    final headers =
        animeHeadersFor(normalized, ruleHeaders, userAgent, referer);

    // 规则已经给出媒体直链：无需再请求页面。
    if (isMediaUrl(normalized)) {
      return ResolvedAnimeVideo(
        url: normalized,
        pageUrl: pageUrl,
        headers: headers,
      );
    }

    final html = await fetchPage(normalized, headers, timeout);
    final candidates = extractCandidates(html, normalized)
        .where((u) => !reject.contains(u))
        .toList(growable: false);

    // iframe / 内嵌播放页：再往下抓一层，仍然只用 HTTP。
    if (candidates.isEmpty) {
      final sub = await extractEmbedCandidates(
        html,
        normalized,
        ruleHeaders: ruleHeaders,
        userAgent: userAgent,
        referer: referer,
        timeout: timeout,
      );
      final accepted = sub.where((u) => !reject.contains(u)).toList();
      if (accepted.isNotEmpty) {
        return ResolvedAnimeVideo(
          url: accepted.first,
          pageUrl: pageUrl,
          headers: headers,
          fromPage: true,
        );
      }
    }

    if (candidates.isEmpty) {
      throw const AnimeVideoResolveException('页面中未找到可播放的 m3u8 / mp4 地址');
    }
    return ResolvedAnimeVideo(
      url: candidates.first,
      pageUrl: pageUrl,
      headers: headers,
      fromPage: true,
    );
  }

  /// 抓分集页 HTML（`\/` 反转义，便于后续正则）。
  Future<String> fetchPage(
    String url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    if (fetchText != null) return fetchText!(url, headers, timeout);
    final dio = httpOnce(headers: headers);
    try {
      final resp = await dio
          .get<String>(
            url,
            options: Options(responseType: ResponseType.plain),
          )
          .timeout(timeout);
      return (resp.data ?? '').replaceAll(r'\/', '/');
    } on DioException catch (e) {
      throw AnimeVideoResolveException('分集页请求失败', cause: e);
    } finally {
      dio.close(force: true);
    }
  }

  /// 页面里所有媒体地址（m3u8 / mp4 …），已过滤广告与统计脚本。
  List<String> extractCandidates(String html, String pageUrl) {
    final out = <String>[];
    void add(String value) {
      final normalized = normalizeAnimeUrl(pageUrl, stripUrlTail(value));
      if (normalized.isEmpty || _isAd(normalized)) return;
      if (!out.contains(normalized)) out.add(normalized);
    }

    for (final m in _m3u8Re.allMatches(html)) {
      add(m.group(0)!);
    }
    for (final m in _mp4Re.allMatches(html)) {
      add(m.group(0)!);
    }
    // JSON / JS 中的裸地址，如 "url":"\/play\/index.m3u8"。
    // 只接受真正的媒体地址：统计脚本 / 广告 js 不能混进播放器。
    for (final m in _srcRe.allMatches(html)) {
      final value = stripUrlTail(m.group(1) ?? '');
      final normalized = normalizeAnimeUrl(pageUrl, value);
      if (isMediaUrl(normalized)) add(normalized);
    }
    return out;
  }

  /// 在第一个"不可能出现在地址里"的字符处截断，再去掉残留的标点。
  ///
  /// 形如 `…/index.m3u8',` `…/a.mp4);` `…/a.m3u8</span>` `…x.mp4&amp;t=1`
  /// 都必须还原成真正的地址；`&amp;` 要先还原成 `&` 再截断，
  /// 否则查询串会被截成 `?a=1` 丢掉后面的签名参数（签名丢了就等于 403）。
  static String stripUrlTail(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return s;
    s = s
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
    // 只用"截断到第一个非法字符"这一条规则，不做逐字符剥尾部：
    // 逐字符剥会把 `</span>` 剥成 `</span`（`>` 剥掉、字母留下），
    // 结果仍然是个坏地址 —— 这正是上一版漏掉的情况。
    const stop = '"\'`,;)]}|<>\\ \t\r\n';
    for (var i = 0; i < s.length; i++) {
      if (stop.contains(s[i])) return s.substring(0, i);
    }
    return s;
  }

  /// iframe / 内嵌播放页（最多两层）：只保留真正含媒体地址的。
  Future<List<String>> extractEmbedCandidates(
    String html,
    String pageUrl, {
    Map<String, String> ruleHeaders = const <String, String>{},
    String userAgent = '',
    String referer = '',
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final out = <String>[];
    final embeds = _extractEmbeds(html, pageUrl);
    for (final embed in embeds.take(2)) {
      // iframe 的 src 本身就是包装页（`player.html?url=<m3u8>`）时直接解包。
      final wrapped = AnimeVideoResolver.unwrapMediaParams(embed);
      if (wrapped.isNotEmpty) {
        for (final w in wrapped) {
          if (!out.contains(w)) out.add(w);
        }
        continue;
      }
      try {
        final subHeaders =
            animeHeadersFor(embed, ruleHeaders, userAgent, referer);
        final subHtml = await fetchPage(embed, subHeaders, timeout);
        for (final sub in extractCandidates(subHtml, embed)) {
          if (!out.contains(sub)) out.add(sub);
        }
      } on DioException {
        continue;
      } on AnimeVideoResolveException {
        continue;
      }
    }
    return out;
  }

  /// macCMS 播放器配置里的地址（见 [extractPlayerUrls]）。
  ///
  /// 分集页常把真正的播放地址藏在这里，明文 m3u8 一个都没有：
  /// `player_aaaa={"encrypt":2,"url":"JTY4JTc0…"}`。
  /// 只抓明文的正则会把这个站判成"解析不到媒体地址"。
  static final RegExp _playerHeadRe = RegExp(
    r'player_[A-Za-z0-9_]+\s*=\s*\{',
    caseSensitive: false,
  );
  static final RegExp _playerUrlRe = RegExp(r'"url"\s*:\s*"([^"]*)"');
  static final RegExp _playerEncryptRe = RegExp(r'"encrypt"\s*:\s*(\d+)');

  /// 解出 macCMS `player_aaaa` 里的播放地址（媒体直链或下一层播放页）。
  ///
  /// 【2026-12-02 真机取证，四种真实形态】
  /// - 7sefun `encrypt:2`：`JTY4JTc0…` → base64 → `%68%74%74%70…` → URL decode
  ///   → `https://www.lmm22.com/play/1430_1_1.html`（**双重编码**）
  /// - aafun/moonci `encrypt:1`：`%68%74%74%70…` —— 标称 base64，实际是
  ///   **纯 URL 编码**，直接 base64 解会抛 FormatException 返回空。
  /// - sbdl `encrypt:1`：`%64%6D%62%73…` → `dmbs-BB33909E…`（播放器令牌，
  ///   不是地址，站点侧还要找 dmbs 服务端换流，静态解不出来）
  /// - akianime `encrypt:0`：就是明文 m3u8
  ///
  /// 所以解密不能按 `encrypt` 死板分支，必须**自适应**：按 base64 → URL 解码
  /// 各种组合逐个试，取第一个"看起来是网址"的结果。
  ///
  /// 配置对象用花括号平衡扫描提取，不再依赖 `</script>` 紧随其后 ——
  /// 有的站是 `…};</script>`、有的把整串塞在 `player_aaaa=JSON;` 里。
  List<String> extractPlayerUrls(String html) {
    final out = <String>[];
    for (final m in _playerHeadRe.allMatches(html)) {
      final start = m.end - 1; // 指向 '{'
      final cfgRaw = _balancedJsonAt(html, start);
      if (cfgRaw == null) continue;
      final cfg = cfgRaw.replaceAll(r'\/', '/');
      final raw = (_playerUrlRe.firstMatch(cfg)?.group(1) ?? '').trim();
      if (raw.isEmpty) continue;
      final encrypt =
          int.tryParse(_playerEncryptRe.firstMatch(cfg)?.group(1) ?? '0') ?? 0;
      final decoded = _decodePlayerUrl(raw, encrypt);
      if (decoded.isEmpty) continue;
      final normalized = normalizeAnimeUrl('', decoded);
      if (normalized.isEmpty || _isAd(normalized)) continue;
      if (!out.contains(normalized)) out.add(normalized);
    }
    return out;
  }

  /// 从 [start]（必须指向 `{`）开始做花括号平衡扫描，返回完整的 JSON 对象文本。
  ///
  /// 需要它是为了容忍值里嵌套的对象（`vod_data:{…}`）与字符串里的花括号。
  static String? _balancedJsonAt(String text, int start) {
    if (start >= text.length || text[start] != '{') return null;
    var depth = 0;
    var inStr = false;
    var quote = '';
    for (var i = start; i < text.length; i++) {
      final ch = text[i];
      if (inStr) {
        if (ch == '\\') {
          i++;
          continue;
        }
        if (ch == quote) inStr = false;
        continue;
      }
      if (ch == '"' || ch == "'") {
        inStr = true;
        quote = ch;
        continue;
      }
      if (ch == '{') {
        depth++;
      } else if (ch == '}') {
        depth--;
        if (depth == 0) return text.substring(start, i + 1);
      }
    }
    return null;
  }

  /// 把 `player_aaaa.url` 解成可用的网址；解不出返回空串（不猜）。
  static String _decodePlayerUrl(String raw, int encrypt) {
    final s = _unescapeUnicode(raw.trim());
    if (s.isEmpty) return '';

    final tries = <String>[];
    if (encrypt == 1 || encrypt == 2) {
      final b64 = _tryBase64(s);
      if (b64.isNotEmpty) {
        tries.add(b64);
        final again = _tryUrlDecode(b64);
        if (again != b64) tries.add(again);
      }
    }
    // 标称 base64 但实际是 URL 编码的站（aafun/moonci/sbdl）靠这两条兜住。
    tries.add(s);
    final urlDecoded = _tryUrlDecode(s);
    if (urlDecoded != s) tries.add(urlDecoded);

    for (final t in tries) {
      final v = stripUrlTail(t);
      if (v.isEmpty) continue;
      if (v.startsWith('//')) return 'https:$v';
      if (v.startsWith('http://') || v.startsWith('https://')) return v;
    }
    return '';
  }

  /// 还原 JSON 里的 `\uXXXX`（macCMS 的 `vod_data` 全是这种转义）。
  static String _unescapeUnicode(String value) {
    if (!value.contains(r'\u')) return value;
    return value.replaceAllMapped(
      RegExp(r'\\u([0-9a-fA-F]{4})'),
      (m) => String.fromCharCode(int.parse(m.group(1)!, radix: 16)),
    );
  }

  // -------------------------------------------------------------------------
  // 包装页解包：播放器外壳把真地址放在查询串里
  // -------------------------------------------------------------------------

  /// 查询参数里可能承载媒体地址的键名（各站自定义，覆盖常见写法）。
  static const Set<String> _mediaParamKeys = <String>{
    'url', 'u', 'v', 'vid', 'src', 'source', 'video', 'videourl',
    'video_url', 'play', 'playurl', 'play_url', 'link', 'm3u8',
    'file', 'path', 'href', 'target', 'to', 'uri',
  };

  /// 从「播放器包装页」地址里拆出内层媒体地址。
  ///
  /// 【2026-12-02 真机取证】两类真实包装页：
  /// - `pl.girigirilove.com/addons/aplyer/atom.php?key=0&url=<URL编码 m3u8>`
  ///   → 页面只有 1.2KB，靠 JS 读 `url` 参数交给 hls.js；
  /// - `www.bmddm.com/hdst/player/artplayer/index.html?url=https://cdn…/index.m3u8`
  ///   → artplayer 外壳，同样读 `url` 参数。
  /// 两条内层地址实测都直接返回 `#EXTM3U`，能喂给 mpv。
  ///
  /// 只认「值本身是媒体地址」的情况，不猜站点 API；拆不出来返回空列表。
  static List<String> unwrapMediaParams(String url) {
    final out = <String>[];
    final uri = Uri.tryParse(url);
    if (uri == null || uri.query.isEmpty) return out;

    Map<String, String> params;
    try {
      params = uri.queryParameters;
    } on FormatException {
      return out;
    }

    void consider(String value) {
      var v = value.trim();
      if (v.length < 8) return;
      if (v.startsWith('//')) v = 'https:$v';
      if (!(v.startsWith('http://') || v.startsWith('https://'))) return;
      if (isMediaUrl(v)) {
        if (!out.contains(v)) out.add(v);
      }
    }

    for (final entry in params.entries) {
      if (_mediaParamKeys.contains(entry.key.toLowerCase())) {
        consider(entry.value);
      }
    }
    // 键名千奇百怪（`?a=`、`?k=`），只有一个参数且值是媒体地址时也认。
    if (out.isEmpty && params.length == 1) {
      consider(params.values.first);
    }
    return out;
  }


  static String _tryBase64(String value) {
    final compact = value.replaceAll(RegExp(r'\s'), '');
    if (compact.isEmpty) return '';
    final padded = compact.padRight((compact.length + 3) ~/ 4 * 4, '=');
    try {
      return utf8.decode(base64Decode(padded), allowMalformed: true);
    } on FormatException {
      return '';
    }
  }

  static String _tryUrlDecode(String value) {
    try {
      return Uri.decodeComponent(value);
    } on ArgumentError {
      return value;
    } on FormatException {
      return value;
    }
  }

  /// 把一条或多条播放页再抓一层，提取媒体地址（最多 [limit] 条）。
  ///
  /// 这一层必须**同时**跑明文正则、`player_aaaa` 解密与 iframe 下钻：
  /// macCMS 的 `player_aaaa.url` 常常指向另一个同构的播放页
  /// （7sefun → lmm22 的 `/play/…html`），那个页面里又是 `player_aaaa`。
  /// 旧实现只跑明文正则，于是"解出来一个播放页 → 抓回来一个 m3u8 都没有 →
  /// 判定该源播不了"，整条链断在最后一步。
  Future<List<String>> extractPages(
    List<String> pages, {
    Map<String, String> ruleHeaders = const <String, String>{},
    String userAgent = '',
    String referer = '',
    Duration timeout = const Duration(seconds: 6),
    int limit = 2,
    int depth = 2,
  }) async {
    final out = <String>[];
    for (final page in pages.take(limit)) {
      // 播放页本身就是包装页（`?url=<m3u8>`）：直接解包，不用抓。
      final wrapped = AnimeVideoResolver.unwrapMediaParams(page);
      if (wrapped.isNotEmpty) {
        for (final w in wrapped) {
          if (!out.contains(w)) out.add(w);
        }
        continue;
      }
      try {
        final headers = animeHeadersFor(page, ruleHeaders, userAgent, referer);
        final html = await fetchPage(page, headers, timeout);
        for (final sub in extractCandidates(html, page)) {
          if (!out.contains(sub)) out.add(sub);
        }
        // 关键补丁：播放页里的 player_aaaa 再解一次。
        final nested = extractPlayerUrls(html);
        final nestedPages = <String>[];
        for (final n in nested) {
          if (isMediaUrl(n)) {
            if (!out.contains(n)) out.add(n);
          } else {
            nestedPages.add(n);
          }
        }
        if (depth > 1 && nestedPages.isNotEmpty) {
          for (final sub in await extractPages(
            nestedPages,
            ruleHeaders: ruleHeaders,
            userAgent: userAgent,
            referer: referer,
            timeout: timeout,
            limit: limit,
            depth: depth - 1,
          )) {
            if (!out.contains(sub)) out.add(sub);
          }
        }
        // 播放页里可能还有一层 iframe。
        for (final sub in await extractEmbedCandidates(
          html,
          page,
          ruleHeaders: ruleHeaders,
          userAgent: userAgent,
          referer: referer,
          timeout: timeout,
        )) {
          if (!out.contains(sub)) out.add(sub);
        }
      } on DioException {
        continue;
      } on AnimeVideoResolveException {
        continue;
      }
    }
    return out;
  }

  List<String> _extractEmbeds(String html, String pageUrl) {
    final out = <String>[];
    for (final m in _iframeRe.allMatches(html)) {
      final normalized = normalizeAnimeUrl(pageUrl, m.group(1) ?? '');
      if (normalized.isNotEmpty && !out.contains(normalized)) out.add(normalized);
    }
    return out;
  }

  static bool isMediaUrl(String url) {
    final clean = url.split('?').first.toLowerCase();
    return clean.endsWith('.m3u8') ||
        clean.endsWith('.mp4') ||
        clean.endsWith('.m4v') ||
        clean.endsWith('.webm') ||
        clean.endsWith('.flv');
  }

  bool _isAd(String url) {
    final lower = url.toLowerCase();
    return lower.contains('advert') ||
        lower.contains('/ad/') ||
        lower.contains('banner') ||
        lower.contains('51.la') ||
        lower.contains('analytics') ||
        lower.endsWith('.js');
  }
}
