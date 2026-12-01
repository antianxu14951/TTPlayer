/// 动漫规则配置与结果模型（对齐 Kazumi 的规则形态）。
///
/// 配置对象既可由 `AnimeRule.searchApiConfig` / `chapterApiConfig` 反序列化，
/// 也可在旧版 `jsonpath` 规则缺少配置时由五个选择器推导出来。
library;

import '../models/anime_rule.dart';

class AnimeRuleMode {
  static const String xpath = 'xpath';
  static const String api = 'api';

  static String normalize(Object? value) {
    final v = value?.toString() ?? '';
    return (v == api || v == 'jsonpath') ? api : xpath;
  }
}

class ApiBodyType {
  static const String none = 'none';
  static const String json = 'json';
  static const String form = 'form';

  static String normalize(Object? value) => switch (value?.toString()) {
        json => json,
        form => form,
        _ => none,
      };
}

class ApiChapterFormat {
  static const String nested = 'nested';
  static const String delimited = 'delimited';

  static String normalize(Object? value) =>
      value?.toString() == delimited ? delimited : nested;
}

class ApiRequestConfig {
  ApiRequestConfig({
    this.method = 'GET',
    this.url = '',
    Map<String, Object?>? headers,
    Map<String, Object?>? query,
    this.bodyType = ApiBodyType.none,
    this.body,
  })  : headers = headers ?? <String, Object?>{},
        query = query ?? <String, Object?>{};

  String method;
  String url;
  Map<String, Object?> headers;
  Map<String, Object?> query;
  String bodyType;
  Object? body;

  factory ApiRequestConfig.fromJson(Object? value) {
    final j = value is Map ? value : const <Object?, Object?>{};
    return ApiRequestConfig(
      method: (j['method'] ?? 'GET').toString().toUpperCase(),
      url: (j['url'] ?? '').toString(),
      headers: j['headers'] is Map
          ? Map<String, Object?>.from(j['headers'] as Map)
          : <String, Object?>{},
      query: j['query'] is Map
          ? Map<String, Object?>.from(j['query'] as Map)
          : <String, Object?>{},
      bodyType: ApiBodyType.normalize(j['bodyType']),
      body: j['body'],
    );
  }

  Map<String, Object?> toJson() => {
        'method': method,
        'url': url,
        if (headers.isNotEmpty) 'headers': headers,
        if (query.isNotEmpty) 'query': query,
        if (bodyType != ApiBodyType.none) 'bodyType': bodyType,
        if (bodyType != ApiBodyType.none && body != null) 'body': body,
      };
}

class ApiSearchConfig {
  ApiSearchConfig({
    ApiRequestConfig? request,
    this.listPath = r'$.data[*]',
    this.namePath = r'$.name',
    this.sourcePath = r'$.url',
    this.sourceTemplate = '',
  }) : request = request ?? ApiRequestConfig();

  ApiRequestConfig request;
  String listPath;
  String namePath;
  String sourcePath;
  String sourceTemplate;

  factory ApiSearchConfig.fromJson(Object? value) {
    final j = value is Map ? value : const <Object?, Object?>{};
    return ApiSearchConfig(
      request: ApiRequestConfig.fromJson(j['request']),
      listPath: (j['listPath'] ?? r'$.data[*]').toString(),
      namePath: (j['namePath'] ?? r'$.name').toString(),
      sourcePath: (j['sourcePath'] ?? r'$.url').toString(),
      sourceTemplate: (j['sourceTemplate'] ?? '').toString(),
    );
  }

  Map<String, Object?> toJson() => {
        'request': request.toJson(),
        'listPath': listPath,
        'namePath': namePath,
        'sourcePath': sourcePath,
        if (sourceTemplate.isNotEmpty) 'sourceTemplate': sourceTemplate,
      };
}

class ApiChapterConfig {
  ApiChapterConfig({
    ApiRequestConfig? request,
    this.format = ApiChapterFormat.nested,
    this.roadsPath = r'$.data.roads[*]',
    this.roadNamePath = r'$.name',
    this.episodesPath = r'$.episodes[*]',
    this.episodeNamePath = r'$.name',
    this.episodeUrlPath = r'$.url',
    this.roadNamesPath = '',
    this.roadEpisodesPath = '',
    this.roadSeparator = r'$$$',
    this.episodeSeparator = '#',
    this.fieldSeparator = r'$',
    Map<String, Object?>? variables,
    this.episodePageUrl = '',
    Map<String, Object?>? episodePageQuery,
  })  : request = request ?? ApiRequestConfig(),
        variables = variables ?? <String, Object?>{},
        episodePageQuery = episodePageQuery ?? <String, Object?>{};

  ApiRequestConfig request;
  String format;
  String roadsPath;
  String roadNamePath;
  String episodesPath;
  String episodeNamePath;
  String episodeUrlPath;
  String roadNamesPath;
  String roadEpisodesPath;
  String roadSeparator;
  String episodeSeparator;
  String fieldSeparator;
  Map<String, Object?> variables;

  /// 可选：用响应变量拼出最终播放页面地址。
  String episodePageUrl;
  Map<String, Object?> episodePageQuery;

  factory ApiChapterConfig.fromJson(Object? value) {
    final j = value is Map ? value : const <Object?, Object?>{};
    final page = j['episodePage'];
    final pageMap = page is Map ? page : const <Object?, Object?>{};
    return ApiChapterConfig(
      request: ApiRequestConfig.fromJson(j['request']),
      format: ApiChapterFormat.normalize(j['format']),
      roadsPath: (j['roadsPath'] ?? r'$.data.roads[*]').toString(),
      roadNamePath: (j['roadNamePath'] ?? r'$.name').toString(),
      episodesPath: (j['episodesPath'] ?? r'$.episodes[*]').toString(),
      episodeNamePath: (j['episodeNamePath'] ?? r'$.name').toString(),
      episodeUrlPath: (j['episodeUrlPath'] ?? r'$.url').toString(),
      roadNamesPath: (j['roadNamesPath'] ?? '').toString(),
      roadEpisodesPath: (j['roadEpisodesPath'] ?? '').toString(),
      roadSeparator: (j['roadSeparator'] ?? r'$$$').toString(),
      episodeSeparator: (j['episodeSeparator'] ?? '#').toString(),
      fieldSeparator: (j['fieldSeparator'] ?? r'$').toString(),
      variables: j['variables'] is Map
          ? Map<String, Object?>.from(j['variables'] as Map)
          : <String, Object?>{},
      episodePageUrl: (pageMap['url'] ?? '').toString(),
      episodePageQuery: pageMap['query'] is Map
          ? Map<String, Object?>.from(pageMap['query'] as Map)
          : <String, Object?>{},
    );
  }

  Map<String, Object?> toJson() => {
        'request': request.toJson(),
        'format': format,
        'roadsPath': roadsPath,
        'roadNamePath': roadNamePath,
        'episodesPath': episodesPath,
        'episodeNamePath': episodeNamePath,
        'episodeUrlPath': episodeUrlPath,
        'roadNamesPath': roadNamesPath,
        'roadEpisodesPath': roadEpisodesPath,
        'roadSeparator': roadSeparator,
        'episodeSeparator': episodeSeparator,
        'fieldSeparator': fieldSeparator,
        if (variables.isNotEmpty) 'variables': variables,
        if (episodePageUrl.isNotEmpty)
          'episodePage': {
            'url': episodePageUrl,
            'query': episodePageQuery,
          },
      };
}

/// 一次规则执行的完整配置。
class RuleExecutionConfig {
  RuleExecutionConfig({
    required this.pluginName,
    required this.baseUrl,
    required this.searchMode,
    required this.chapterMode,
    required this.searchUrl,
    required this.searchList,
    required this.searchName,
    required this.searchResult,
    required this.chapterRoads,
    required this.chapterResult,
    required this.usePost,
    required this.headers,
    required this.userAgent,
    required this.referer,
    required this.searchApi,
    required this.chapterApi,
  });

  final String pluginName;
  final String baseUrl;
  final String searchMode;
  final String chapterMode;
  final String searchUrl;
  final String searchList;
  final String searchName;
  final String searchResult;
  final String chapterRoads;
  final String chapterResult;
  final bool usePost;
  final Map<String, String> headers;
  final String userAgent;
  final String referer;
  final ApiSearchConfig searchApi;
  final ApiChapterConfig chapterApi;

  factory RuleExecutionConfig.fromAnimeRule(AnimeRule rule) {
    final searchMode = AnimeRuleMode.normalize(rule.searchMode);
    final chapterMode = AnimeRuleMode.normalize(rule.chapterMode);
    final headers = <String, String>{
      for (final e in rule.httpHeaders.entries)
        e.key.toLowerCase(): e.value?.toString() ?? '',
    };
    return RuleExecutionConfig(
      pluginName: rule.name,
      baseUrl: rule.baseURL,
      searchMode: searchMode,
      chapterMode: chapterMode,
      searchUrl: rule.searchURL,
      searchList: rule.searchList,
      searchName: rule.searchName,
      searchResult: rule.searchResult,
      chapterRoads: rule.chapterRoads,
      chapterResult: rule.chapterResult,
      usePost: rule.usePost,
      headers: headers,
      userAgent: rule.userAgent,
      referer: rule.referer,
      searchApi: rule.searchApiConfig.isEmpty
          ? _legacySearchConfig(rule)
          : ApiSearchConfig.fromJson(rule.searchApiConfig),
      chapterApi: rule.chapterApiConfig.isEmpty
          ? _legacyChapterConfig(rule)
          : ApiChapterConfig.fromJson(rule.chapterApiConfig),
    );
  }

  static ApiSearchConfig _legacySearchConfig(AnimeRule rule) => ApiSearchConfig(
        request: ApiRequestConfig(
          method: rule.usePost ? 'POST' : 'GET',
          url: rule.searchURL,
          bodyType: rule.usePost ? ApiBodyType.form : ApiBodyType.none,
          body: rule.usePost ? {'wd': '@keyword'} : null,
        ),
        listPath: rule.searchList.isEmpty ? r'$[*]' : rule.searchList,
        namePath: rule.searchName,
        sourcePath: rule.searchResult,
      );

  static ApiChapterConfig _legacyChapterConfig(AnimeRule rule) =>
      ApiChapterConfig(
        request: ApiRequestConfig(url: '@source'),
        format: ApiChapterFormat.nested,
        roadsPath: rule.chapterRoads.isEmpty ? r'$' : rule.chapterRoads,
        roadNamePath: r'$.name',
        episodesPath: rule.chapterResult,
        episodeNamePath: r'$.name',
        episodeUrlPath: r'$.url',
      );
}

// ---------- 请求与结果 ----------

class PreparedRuleRequest {
  const PreparedRuleRequest({
    required this.method,
    required this.url,
    this.headers = const <String, String>{},
    this.query = const <String, String>{},
    this.bodyType = ApiBodyType.none,
    this.body,
    this.includeCookies = false,
  });

  final String method;
  final String url;
  final Map<String, String> headers;
  final Map<String, String> query;
  final String bodyType;
  final Object? body;
  final bool includeCookies;
}

class AnimeSearchItem {
  const AnimeSearchItem({required this.name, required this.src});
  final String name;
  final String src;
}

class AnimeRoad {
  const AnimeRoad({
    required this.name,
    required this.urls,
    required this.names,
  });

  final String name;
  final List<String> urls;
  final List<String> names;
}

class RuleSearchResult {
  const RuleSearchResult({
    this.items = const <AnimeSearchItem>[],
    this.diagnostics = const <String>[],
  });

  final List<AnimeSearchItem> items;
  final List<String> diagnostics;
}

class RuleChapterResult {
  const RuleChapterResult({
    this.roads = const <AnimeRoad>[],
    this.diagnostics = const <String>[],
  });

  final List<AnimeRoad> roads;
  final List<String> diagnostics;
}

// ---------- 异常分类 ----------

class AnimeRuleException implements Exception {
  const AnimeRuleException(this.pluginName, this.message, {this.cause});

  final String pluginName;
  final String message;
  final Object? cause;

  @override
  String toString() => '$runtimeType($pluginName): $message';
}

class SearchErrorException extends AnimeRuleException {
  const SearchErrorException(String pluginName, {Object? cause})
      : super(pluginName, '搜索失败', cause: cause);
}

class NoResultException extends AnimeRuleException {
  const NoResultException(String pluginName)
      : super(pluginName, '没有找到结果');
}

class ChapterErrorException extends AnimeRuleException {
  const ChapterErrorException(String pluginName, {Object? cause})
      : super(pluginName, '分集解析失败', cause: cause);
}

class CaptchaRequiredException extends AnimeRuleException {
  const CaptchaRequiredException(String pluginName)
      : super(pluginName, '需要验证码');
}

/// 模板渲染：@keyword / @source / @episodeUrl / @episodeNumber 等。
String renderRuleTemplate(
  String template,
  Map<String, Object?> variables, {
  bool encode = false,
}) {
  return template.replaceAllMapped(RegExp(r'@([A-Za-z_][A-Za-z0-9_]*)'), (m) {
    final key = m.group(1)!;
    if (!variables.containsKey(key)) return m.group(0)!;
    final raw = variables[key]?.toString() ?? '';
    return encode ? Uri.encodeComponent(raw) : raw;
  });
}

/// 渲染规则里的 `Map` 字段（请求头 / query / body 里的键值对）。
///
/// [lowerCaseKeys] 只对**请求头**开：HTTP 头名大小写不敏感，小写能避免
/// 规则里 `Referer` / `referer` 混用导致重复。**query 参数绝不能小写** ——
/// 不少站点 API 的键名是驼峰的（TvTFun 的 `pageSize`），小写后服务端认不出来，
/// 直接回 400（2026-12-01 实测）。
Map<String, String> renderRuleMap(
  Map<String, Object?> source,
  Map<String, Object?> variables, {
  bool encode = false,
  bool lowerCaseKeys = false,
}) =>
    source.map((key, value) => MapEntry(
          lowerCaseKeys ? key.toLowerCase() : key,
          renderRuleTemplate(value?.toString() ?? '', variables, encode: encode),
        ));
