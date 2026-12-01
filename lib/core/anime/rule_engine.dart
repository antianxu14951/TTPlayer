/// 动漫规则统一执行引擎：XPath / API 双模式、多线路、异常分类。
///
/// 结构对齐 Kazumi：策略负责「请求准备 + 响应解析」，引擎负责执行、
/// 错误归类与诊断；上层搜索控制器只消费结果，不再自己拼解析逻辑。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, TlsException;

import 'package:dio/dio.dart';
import 'package:html/dom.dart' show Node;
import 'package:html/parser.dart' show parseFragment;
import 'package:json_path/json_path.dart';
import 'package:xpath_selector/xpath_selector.dart';
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import '../net/http_client.dart';
import 'rule_config.dart';

/// 请求执行器：注入 referer / UA / 规则自定义头，支持取消。
abstract interface class AnimeRequestExecutor {
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  });
}

class AnimeRuleEngine {
  AnimeRuleEngine({AnimeRequestExecutor? executor})
      : _executor = executor ?? _HttpRuleRequestExecutor();

  final AnimeRequestExecutor _executor;
  final _ApiRuleStrategy _api = const _ApiRuleStrategy();
  final _XPathRuleStrategy _xpath = const _XPathRuleStrategy();

  Future<RuleSearchResult> search(
    RuleExecutionConfig config,
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    late final PreparedRuleRequest request;
    try {
      request = config.searchMode == AnimeRuleMode.api
          ? _api.prepareSearch(config, keyword)
          : _xpath.prepareSearch(config, keyword);
    } catch (error) {
      throw SearchErrorException(config.pluginName, cause: error);
    }

    final raw = await _execute(
      request,
      config,
      cancelToken: cancelToken,
      wrap: (e) => SearchErrorException(config.pluginName, cause: e),
    );

    try {
      final result = config.searchMode == AnimeRuleMode.api
          ? _api.parseSearch(
              raw,
              config.searchApi,
              config.baseUrl,
              // API 分集规则用 @source 传 id，不能把 id 拼成 URL。
              rawSource: config.chapterMode == AnimeRuleMode.api,
            )
          : _xpath.parseSearch(raw, config);
      if (result.items.isEmpty) {
        throw NoResultException(config.pluginName);
      }
      return result;
    } on AnimeRuleException {
      rethrow;
    } catch (error) {
      throw SearchErrorException(config.pluginName, cause: error);
    }
  }

  Future<RuleChapterResult> queryChapters(
    RuleExecutionConfig config,
    String source, {
    CancelToken? cancelToken,
  }) async {
    late final PreparedRuleRequest request;
    try {
      request = config.chapterMode == AnimeRuleMode.api
          ? _api.prepareChapter(config, source)
          : _xpath.prepareChapter(config, source);
    } catch (error) {
      throw ChapterErrorException(config.pluginName, cause: error);
    }

    final raw = await _execute(
      request,
      config,
      cancelToken: cancelToken,
      wrap: (e) => ChapterErrorException(config.pluginName, cause: e),
    );

    try {
      final result = config.chapterMode == AnimeRuleMode.api
          ? _api.parseChapters(raw, config.chapterApi,
              source: source, baseUrl: config.baseUrl)
          : _xpath.parseChapters(raw, config);
      if (result.roads.isEmpty) {
        throw ChapterErrorException(config.pluginName);
      }
      return result;
    } on AnimeRuleException {
      rethrow;
    } catch (error) {
      throw ChapterErrorException(config.pluginName, cause: error);
    }
  }

  Future<String> _execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    required AnimeRuleException Function(Object error) wrap,
    CancelToken? cancelToken,
  }) async {
    try {
      return await _executor.execute(request, config, cancelToken: cancelToken);
    } on AnimeRuleException {
      rethrow;
    } catch (error) {
      throw wrap(error);
    }
  }
}

class _HttpRuleRequestExecutor implements AnimeRequestExecutor {
  /// 把 Dio 的返回值还原成**原始字符串**（实现见 [ruleResponseBody]）。
  ///
  /// 【2026-12-01 实测】`ResponseType.plain` 对 `content-type: application/json`
  /// 的响应并不生效：Dio 仍然把 body 解析成 `Map`，`resp.data` 是 `_Map<String,dynamic>`。
  /// 旧代码直接 `resp.data.toString()`，拿到的是 Dart 的 Map 字面量
  /// `{code: 1, msg: 数据列表, ...}`（键值都不带引号），
  /// 再交给 `jsonDecode` 必然抛 "API 响应不是有效 JSON"。
  /// 结果是**所有 API 模式的规则在搜索阶段就全灭** ——
  /// 用户看到的"只有两个源"就是这么来的（十几个站点其实活着）。
  @override
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    final headers = <String, String>{
      'referer': config.referer.isNotEmpty
          ? config.referer
          : '${config.baseUrl}/',
      ...config.headers,
      ...request.headers,
    };
    if (config.userAgent.isNotEmpty) headers['user-agent'] = config.userAgent;
    if (request.bodyType == ApiBodyType.json) {
      headers.putIfAbsent('content-type', () => 'application/json');
    } else if (request.bodyType == ApiBodyType.form) {
      headers.putIfAbsent(
          'content-type', () => 'application/x-www-form-urlencoded');
    }
    final dio = httpOnce(headers: headers);
    try {
      return await _send(dio, request, cancelToken);
    } on DioException catch (e) {
      if (!_isTlsHandshake(e)) rethrow;
      // 【2026-12-02 实测】agedm.io 只支持 TLS1.2，证书链由 SSL.com 2022
      // 新根签发，而 Dart 内置根库（BoringSSL + Mozilla 快照）里没有这条，
      // 握手直接失败；Windows 自带 TLS 栈 / curl 却能验证通过。
      // 这不是"站点挂了"，重试一次放宽证书即可救回一整个源。
      dio.close(force: true);
      final relaxed = httpOnce(
        headers: headers,
        trustAllCertificates: true,
      );
      try {
        return await _send(relaxed, request, cancelToken);
      } finally {
        relaxed.close(force: true);
      }
    } finally {
      dio.close(force: true);
    }
  }

  Future<String> _send(
    Dio dio,
    PreparedRuleRequest request,
    CancelToken? cancelToken,
  ) async {
    final resp = await dio.request<Object?>(
      request.url,
      queryParameters: request.query.isEmpty ? null : request.query,
      data: request.body,
      options: Options(
        method: request.method,
        responseType: ResponseType.plain,
      ),
      cancelToken: cancelToken,
    );
    return ruleResponseBody(resp.data);
  }

  /// 只认 TLS 握手层面的失败（证书链 / 协议版本），不含普通连接超时。
  bool _isTlsHandshake(DioException e) {
    final inner = e.error;
    return inner is HandshakeException || inner is TlsException;
  }
}

/// 把 Dio 返回体还原成原始字符串。
///
/// Dio 的 `ResponseType.plain` 对 JSON 响应不生效，`data` 可能已经是 Map/List；
/// 直接 `toString()` 会得到不带引号的 Dart Map 字面量，`jsonDecode` 必炸。
String ruleResponseBody(Object? data) {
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

// ---------------------------------------------------------------------------
// API 模式
// ---------------------------------------------------------------------------

class _ApiRuleStrategy {
  const _ApiRuleStrategy();

  PreparedRuleRequest prepareSearch(
      RuleExecutionConfig config, String keyword) {
    return _prepare(
      config.searchApi.request,
      <String, Object?>{'keyword': keyword},
      fallbackHeaders: config.headers,
    );
  }

  PreparedRuleRequest prepareChapter(
      RuleExecutionConfig config, String source) {
    return _prepare(
      config.chapterApi.request,
      <String, Object?>{'source': source},
      fallbackHeaders: config.headers,
    );
  }

  PreparedRuleRequest _prepare(
    ApiRequestConfig cfg,
    Map<String, Object?> variables, {
    Map<String, String> fallbackHeaders = const <String, String>{},
  }) {
    final method = cfg.method.toUpperCase();
    if (method != 'GET' && method != 'POST') {
      throw const FormatException('规则仅支持 GET / POST');
    }
    final url = renderRuleTemplate(cfg.url.trim(), variables, encode: true);
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw FormatException('规则 URL 无效: $url');
    }
    final hasBody = method == 'POST' && cfg.bodyType != ApiBodyType.none;
    return PreparedRuleRequest(
      method: method,
      url: url,
      headers: {
        ...fallbackHeaders,
        // 请求头名大小写不敏感，统一小写避免重复；query 键名必须原样保留。
        ...renderRuleMap(cfg.headers, variables, lowerCaseKeys: true),
      },
      // query 值**不能**在这里做 URL 编码：它会作为 `queryParameters` 交给 Dio，
      // Dio 自己会编码一次。原先这里 encode=true，等于编了两遍 ——
      // 关键词变成 `%25E5%2590%258D…`，站点拿到的是字面量 `%E5%90%8D`，
      // 于是搜不到任何结果 / 直接 400。这是"很多规则搜不出东西"的根源。
      query: renderRuleMap(cfg.query, variables, encode: false),
      bodyType: cfg.bodyType,
      body: hasBody
          ? _renderBody(
              cfg.body,
              variables,
              encode: cfg.bodyType != ApiBodyType.json,
            )
          : null,
      includeCookies: true,
    );
  }

  Object? _renderBody(
    Object? body,
    Map<String, Object?> variables, {
    required bool encode,
  }) {
    if (body is String) {
      return renderRuleTemplate(body, variables, encode: encode);
    }
    if (body is Map) {
      return body.map((key, value) => MapEntry(
            key.toString(),
            value is String
                ? renderRuleTemplate(value, variables, encode: encode)
                : value,
          ));
    }
    if (body is List) {
      return body
          .map((e) => _renderBody(e, variables, encode: encode))
          .toList();
    }
    return body;
  }

  RuleSearchResult parseSearch(
    String raw,
    ApiSearchConfig cfg,
    String baseUrl, {
    bool rawSource = false,
  }) {
    final doc = _decode(raw);
    final nodes = _read(doc, cfg.listPath);
    final diagnostics = <String>[];
    final items = <AnimeSearchItem>[];
    for (var i = 0; i < nodes.length; i++) {
      try {
        final name = _asString(_readFirst(nodes[i], cfg.namePath));
        final src = _asString(_readFirst(nodes[i], cfg.sourcePath));
        if (name.isEmpty || src.isEmpty) {
          diagnostics.add('搜索节点 $i 缺少名称或地址，已跳过');
          continue;
        }
        final resolved = cfg.sourceTemplate.isEmpty
            ? (rawSource ? src : normalizeAnimeUrl(baseUrl, src))
            : normalizeAnimeUrl(
                baseUrl,
                cfg.sourceTemplate.replaceAll(
                  '@source',
                  Uri.encodeComponent(src),
                ),
              );
        items.add(AnimeSearchItem(name: name, src: resolved));
      } catch (_) {
        diagnostics.add('搜索节点 $i 解析失败，已跳过');
      }
    }
    // 只有**一条结果都没有**时才怀疑是验证码墙（先解析、后判定）。
    if (items.isEmpty && _looksLikeCaptcha(raw)) {
      throw const CaptchaRequiredException('api');
    }
    return RuleSearchResult(items: items, diagnostics: diagnostics);
  }

  RuleChapterResult parseChapters(
    String raw,
    ApiChapterConfig cfg, {
    required String source,
    required String baseUrl,
  }) {
    final doc = _decode(raw);
    final variables = <String, Object?>{'source': source};
    cfg.variables.forEach((key, path) {
      final value = _readFirst(doc, path.toString());
      if (value != null) variables[key] = value;
    });

    if (cfg.format == ApiChapterFormat.delimited) {
      return _parseDelimited(doc, cfg, variables, baseUrl);
    }
    final roadNodes = _read(doc, cfg.roadsPath);
    final roads = <AnimeRoad>[];
    final diagnostics = <String>[];
    for (var ri = 0; ri < roadNodes.length; ri++) {
      final roadNode = roadNodes[ri];
      try {
        final roadName = _asString(_readFirst(roadNode, cfg.roadNamePath));
        final epNodes = _read(roadNode, cfg.episodesPath);
        final urls = <String>[];
        final names = <String>[];
        for (var ei = 0; ei < epNodes.length; ei++) {
          final ep = epNodes[ei];
          final rawUrl = _asString(_readFirst(ep, cfg.episodeUrlPath));
          if (rawUrl.isEmpty) continue;
          final vars = <String, Object?>{
            ...variables,
            'episodeUrl': rawUrl,
            'episodeNumber': ei + 1,
            'name': _asString(_readFirst(ep, cfg.episodeNamePath)),
          };
          final pageUrl = _episodePageUrl(cfg, vars);
          urls.add(normalizeAnimeUrl(baseUrl, pageUrl));
          names.add(_asString(_readFirst(ep, cfg.episodeNamePath)).isEmpty
              ? '第${ei + 1}集'
              : _asString(_readFirst(ep, cfg.episodeNamePath)));
        }
        if (urls.isEmpty) {
          diagnostics.add('线路 $ri 没有有效剧集，已跳过');
          continue;
        }
        roads.add(AnimeRoad(
          name: roadName.isEmpty ? '线路${roads.length + 1}' : roadName,
          urls: urls,
          names: names,
        ));
      } catch (_) {
        diagnostics.add('线路 $ri 解析失败，已跳过');
      }
    }
    return RuleChapterResult(roads: roads, diagnostics: diagnostics);
  }

  RuleChapterResult _parseDelimited(
    Object? doc,
    ApiChapterConfig cfg,
    Map<String, Object?> variables,
    String baseUrl,
  ) {
    final roadNames = _asString(_readFirst(doc, cfg.roadNamesPath))
        .split(cfg.roadSeparator)
        .where((s) => s.isNotEmpty)
        .toList();
    final roadEpisodes = _asString(_readFirst(doc, cfg.roadEpisodesPath))
        .split(cfg.roadSeparator)
        .where((s) => s.isNotEmpty)
        .toList();
    final roads = <AnimeRoad>[];
    for (var ri = 0; ri < roadEpisodes.length; ri++) {
      final urls = <String>[];
      final names = <String>[];
      for (final piece in roadEpisodes[ri].split(cfg.episodeSeparator)) {
        if (piece.trim().isEmpty) continue;
        final parts = piece.split(cfg.fieldSeparator);
        final name = parts.length > 1 ? parts[0].trim() : '';
        final rawUrl =
            parts.length > 1 ? parts.sublist(1).join(cfg.fieldSeparator) : parts[0];
        if (rawUrl.trim().isEmpty) continue;
        vars(String url) => <String, Object?>{
              ...variables,
              'episodeUrl': url,
              'episodeNumber': urls.length + 1,
              'name': name,
            };
        final pageUrl = _episodePageUrl(cfg, vars(rawUrl));
        urls.add(normalizeAnimeUrl(baseUrl, pageUrl));
        names.add(name.isEmpty ? '第${urls.length}集' : name);
      }
      if (urls.isEmpty) continue;
      roads.add(AnimeRoad(
        name: ri < roadNames.length && roadNames[ri].isNotEmpty
            ? roadNames[ri]
            : '线路${roads.length + 1}',
        urls: urls,
        names: names,
      ));
    }
    return RuleChapterResult(roads: roads);
  }

  /// 拼接 episodePage.url 与 episodePage.query，兼容只写 query 的规则。
  String _episodePageUrl(
    ApiChapterConfig cfg,
    Map<String, Object?> vars,
  ) {
    final raw = vars['episodeUrl']?.toString() ?? '';
    final base = cfg.episodePageUrl.isEmpty
        ? raw
        : renderRuleTemplate(cfg.episodePageUrl, vars, encode: true);
    if (cfg.episodePageQuery.isEmpty) return base;
    final uri = Uri.tryParse(base);
    if (uri == null || !uri.hasScheme) return base;
    final query = <String, String>{...uri.queryParameters};
    cfg.episodePageQuery.forEach((key, value) {
      query[key] =
          renderRuleTemplate(value?.toString() ?? '', vars, encode: false);
    });
    return uri.replace(queryParameters: query).toString();
  }

  Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      throw const FormatException('API 响应不是有效 JSON');
    }
  }

  List<Object?> _read(Object? root, String path) {
    if (path.isEmpty) return const <Object?>[];
    try {
      return JsonPath(path).read(root).map((m) => m.value).toList();
    } catch (_) {
      return const <Object?>[];
    }
  }

  Object? _readFirst(Object? root, String path) {
    final values = _read(root, path);
    return values.isEmpty ? null : values.first;
  }

  String _asString(Object? value) {
    if (value == null) return '';
    if (value is List) return value.isEmpty ? '' : _asString(value.first);
    return value.toString().trim();
  }
}

// ---------------------------------------------------------------------------
// XPath 模式（五个选择器，容错 HTML）
// ---------------------------------------------------------------------------

class _XPathRuleStrategy {
  const _XPathRuleStrategy();

  PreparedRuleRequest prepareSearch(
      RuleExecutionConfig config, String keyword) {
    final url = config.searchUrl.replaceAll(
      '@keyword',
      Uri.encodeQueryComponent(keyword),
    );
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw FormatException('搜索 URL 无效: $url');
    }
    if (!config.usePost) {
      return PreparedRuleRequest(method: 'GET', url: url, includeCookies: true);
    }
    return PreparedRuleRequest(
      method: 'POST',
      url: uri.replace(query: null).toString(),
      bodyType: ApiBodyType.form,
      body: uri.queryParameters,
      includeCookies: true,
    );
  }

  PreparedRuleRequest prepareChapter(
      RuleExecutionConfig config, String source) {
    final url = normalizeAnimeUrl(config.baseUrl, source);
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw FormatException('分集 URL 无效: $url');
    }
    return PreparedRuleRequest(method: 'GET', url: url);
  }

  RuleSearchResult parseSearch(String raw, RuleExecutionConfig config) {
    final root = HtmlXPath.node(parseFragment(raw)).root;
    final diagnostics = <String>[];
    final items = <AnimeSearchItem>[];
    final nodes = safeQuery(root, config.searchList);
    for (var i = 0; i < nodes.length; i++) {
      try {
        final node = nodes[i];
        final nameNodes = safeQuery(node, config.searchName);
        final name = nameNodes.isEmpty ? '' : (nameNodes.first.text ?? '').trim();
        final src = _hrefOf(node, config.searchResult);
        if (name.isEmpty || src.isEmpty) {
          diagnostics.add('搜索节点 $i 缺少名称或地址，已跳过');
          continue;
        }
        items.add(AnimeSearchItem(
          name: name,
          src: normalizeAnimeUrl(config.baseUrl, src),
        ));
      } catch (_) {
        diagnostics.add('搜索节点 $i 解析失败，已跳过');
      }
    }
    // 只有**一条结果都没有**时才怀疑是验证码墙。
    //
    // 旧实现先判后解析，判定词里还有裸 `captcha` / `cloudflare`：
    // agedm.io 页面正常（52KB，只是引用了 recaptcha 脚本），搜索结果也正常，
    // 却被判成「需要验证码」——用户看到的就是"这个源搜不到"。
    // 先解析、有结果就返回，能把绝大部分误判直接吃掉。
    if (items.isEmpty && _looksLikeCaptcha(raw)) {
      throw CaptchaRequiredException(config.pluginName);
    }
    return RuleSearchResult(items: items, diagnostics: diagnostics);
  }

  RuleChapterResult parseChapters(String raw, RuleExecutionConfig config) {
    final root = HtmlXPath.node(parseFragment(raw)).root;
    final roads = <AnimeRoad>[];
    final diagnostics = <String>[];
    final roadNodes = config.chapterRoads.trim().isEmpty
        ? <XPathNode<Node>>[root]
        : safeQuery(root, config.chapterRoads);
    for (var ri = 0; ri < roadNodes.length; ri++) {
      // chapterResult 常写成 //li/a：// 在 XPath 里是从文档根开始的绝对路径，
      // 对每条线路节点求值都会命中整页所有 li/a（线路数 × 全站链接爆炸）。
      // 在这里改写成相对该线路节点的 .//li/a，只取本线路下的剧集。
      final epNodes =
          safeQuery(roadNodes[ri], _relativeExpr(config.chapterResult));
      final urls = <String>[];
      final names = <String>[];
      for (var ei = 0; ei < epNodes.length; ei++) {
        final ep = epNodes[ei];
        final src = _hrefOf(ep, config.chapterResult, fallbackNode: ep);
        if (src.isEmpty) continue;
        final name = (ep.text ?? '').replaceAll(RegExp(r'\s+'), '');
        urls.add(normalizeAnimeUrl(config.baseUrl, src));
        names.add(name.isEmpty ? '第${urls.length}集' : name);
      }
      if (urls.isEmpty) {
        diagnostics.add('线路 $ri 没有有效剧集，已跳过');
        continue;
      }
      roads.add(AnimeRoad(
        name: '线路${roads.length + 1}',
        urls: urls,
        names: names,
      ));
    }
    return RuleChapterResult(roads: roads, diagnostics: diagnostics);
  }

  /// `//x` → `.//x`（限定在当前节点子树内）；`/x` → `./x`；其余原样。
  String _relativeExpr(String expr) {
    final t = expr.trim();
    if (t.startsWith('.//') || t.startsWith('./')) return t;
    if (t.startsWith('//')) return '.$t';
    if (t.startsWith('/')) return '.$t';
    return t;
  }

  String _hrefOf(
    XPathNode<Node> node,
    String expr, {
    XPathNode<Node>? fallbackNode,
  }) {
    if (expr.isNotEmpty) {
      final result = HtmlXPath.node(node.node).query(expr);
      final attr = result.attrs.firstWhere((e) => e != null, orElse: () => null);
      if (attr != null && attr.isNotEmpty) return attr;
      final first = result.node;
      if (first != null) {
        final href = first.attributes['href'] ?? first.attributes['src'];
        if (href != null && href.isNotEmpty) return href;
      }
    }
    final target = fallbackNode ?? node;
    return target.attributes['href'] ?? target.attributes['src'] ?? '';
  }

  List<XPathNode<Node>> safeQuery(XPathNode<Node> node, String expr) {
    if (expr.trim().isEmpty) return const <XPathNode<Node>>[];
    try {
      return HtmlXPath.node(node.node).query(expr).nodes;
    } catch (_) {
      return const <XPathNode<Node>>[];
    }
  }
}

/// 是否像「人机验证 / 五秒盾」拦截页。
///
/// 只认强特征：旧实现把裸 `captcha` / `cloudflare` 也算，
/// 而几乎每个正规站都会在页面里引用 recaptcha 或 CF 统计脚本，
/// 结果把正常页面判成验证码墙（agedm.io 就是这么被误杀的）。
bool _looksLikeCaptcha(String raw) {
  if (raw.length > 200000) return false;
  final lower = raw.toLowerCase();
  const strong = [
    'just a moment',
    'attention required',
    'cf-browser-verification',
    'cf_chl_opt',
    '人机验证',
    '请完成安全验证',
    '请输入验证码',
  ];
  if (!strong.any(lower.contains)) return false;
  return !lower.contains('<video') && !lower.contains('.m3u8');
}

/// 分集页 URL 归一化：相对地址补全、同站协议统一、去尾斜杠。
String normalizeAnimeUrl(String baseUrl, String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  final base = Uri.tryParse(baseUrl.trim());
  final absolute = Uri.tryParse(trimmed);
  Uri? resolved;
  if (absolute != null && absolute.hasScheme && absolute.host.isNotEmpty) {
    resolved = absolute;
  } else if (base != null && base.hasScheme && base.host.isNotEmpty) {
    // 【2026-12-02 真机取证 akianime】`Uri.resolve` 遇到非法百分号编码（页面里
    // 到处是 `data:image/svg+xml,%3Csvg…` 这类串）会抛 FormatException。
    // 这个异常会冒出整个 `httpAnimeVideoCandidates`，导致**明明页面里有明文
    // m3u8 的站也一条候选都给不出**（实测 akianime 就是这样全军覆没的）。
    // 解析失败就退回原串 —— 反正后续 `isMediaUrl` 会把它筛掉。
    try {
      resolved = base.resolve(trimmed);
    } on FormatException {
      resolved = null;
    }
  }
  if (resolved == null || resolved.host.isEmpty) return trimmed;
  if (base != null &&
      base.host == resolved.host &&
      base.scheme != resolved.scheme &&
      (base.scheme == 'http' || base.scheme == 'https') &&
      (resolved.scheme == 'http' || resolved.scheme == 'https')) {
    resolved = resolved.replace(scheme: base.scheme);
  }
  var path = resolved.path;
  while (path.length > 1 && path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  // query 已是编码后的字符串：用 replace 保留原样，避免 % 被二次编码成 %25。
  return resolved.replace(path: path).toString();
}
