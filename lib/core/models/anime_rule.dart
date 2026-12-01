/// Kazumi 兼容的动漫规则模型 —— 对应 Python 版 core/anime/rule.py。
import 'package:equatable/equatable.dart';

/// Kazumi 的 api 与旧版 jsonpath 都保留原值，由规则引擎统一归一化。
String _normalizeMode(Object? raw) {
  final v = raw?.toString() ?? '';
  return (v == 'api' || v == 'jsonpath') ? v : 'xpath';
}

class AnimeRule extends Equatable {
  const AnimeRule({
    required this.name,
    this.api = '',
    this.baseURL = '',
    required this.searchURL,
    required this.searchList,
    required this.searchName,
    required this.searchResult,
    this.chapterRoads = '',
    required this.chapterResult,
    this.searchMode = 'xpath',
    this.chapterMode = 'xpath',
    this.usePost = false,
    this.useWebview = false,
    this.useNativePlayer = true,
    this.userAgent = '',
    this.referer = '',
    this.httpHeaders = const {},
    this.searchApiConfig = const {},
    this.chapterApiConfig = const {},
    this.enabled = true,
    this.origin = 'manual',
    this.version = '',
  });

  factory AnimeRule.fromJson(Map<String, Object?> j) => AnimeRule(
        name: (j['name'] ?? '') as String,
        api: (j['api'] ?? '') as String,
        baseURL: (j['baseURL'] ?? j['baseurl'] ?? '') as String,
        searchURL: (j['searchURL'] ?? j['searchUrl'] ?? '') as String,
        searchList: (j['searchList'] ?? '') as String,
        searchName: (j['searchName'] ?? '') as String,
        searchResult: (j['searchResult'] ?? '') as String,
        chapterRoads: (j['chapterRoads'] ?? '') as String,
        chapterResult: (j['chapterResult'] ?? '') as String,
        searchMode: _normalizeMode(j['searchMode']),
        chapterMode: _normalizeMode(j['chapterMode']),
        usePost: (j['usePost'] ?? false) as bool,
        useWebview: (j['useWebview'] ?? false) as bool,
        useNativePlayer: (j['useNativePlayer'] ?? true) as bool,
        userAgent: (j['userAgent'] ?? j['user_agent'] ?? '').toString(),
        referer: (j['referer'] ?? '').toString(),
        httpHeaders:
            Map<String, Object?>.from((j['httpHeaders'] ?? const {}) as Map),
        searchApiConfig:
            Map<String, Object?>.from((j['searchApiConfig'] ?? const {}) as Map),
        chapterApiConfig: Map<String, Object?>.from(
            (j['chapterApiConfig'] ?? const {}) as Map),
        enabled: (j['enabled'] ?? true) as bool,
        origin: (j['origin'] ?? 'manual') as String,
        version: (j['version'] ?? '') as String,
      );

  final String name;
  final String api;
  final String baseURL;
  final String searchURL;
  final String searchList;
  final String searchName;
  final String searchResult;

  /// 线路选择器；空表示整页只有一条线路。
  final String chapterRoads;
  final String chapterResult;
  final String searchMode;
  final String chapterMode;
  final bool usePost;
  final bool useWebview;
  final bool useNativePlayer;
  final String userAgent;
  final String referer;
  final Map<String, Object?> httpHeaders;
  final Map<String, Object?> searchApiConfig;
  final Map<String, Object?> chapterApiConfig;
  final bool enabled;
  final String origin;
  final String version;

  Map<String, Object?> toJson() => {
        'name': name,
        'api': api,
        'baseURL': baseURL,
        'searchURL': searchURL,
        'searchList': searchList,
        'searchName': searchName,
        'searchResult': searchResult,
        'chapterRoads': chapterRoads,
        'chapterResult': chapterResult,
        'searchMode': searchMode,
        'chapterMode': chapterMode,
        'usePost': usePost,
        'useWebview': useWebview,
        'useNativePlayer': useNativePlayer,
        'userAgent': userAgent,
        'referer': referer,
        'httpHeaders': httpHeaders,
        'searchApiConfig': searchApiConfig,
        'chapterApiConfig': chapterApiConfig,
        'enabled': enabled,
        'origin': origin,
        'version': version,
      };

  AnimeRule copyWith({bool? enabled}) => AnimeRule(
        name: name,
        api: api,
        baseURL: baseURL,
        searchURL: searchURL,
        searchList: searchList,
        searchName: searchName,
        searchResult: searchResult,
        chapterRoads: chapterRoads,
        chapterResult: chapterResult,
        searchMode: searchMode,
        chapterMode: chapterMode,
        usePost: usePost,
        useWebview: useWebview,
        useNativePlayer: useNativePlayer,
        userAgent: userAgent,
        referer: referer,
        httpHeaders: httpHeaders,
        searchApiConfig: searchApiConfig,
        chapterApiConfig: chapterApiConfig,
        enabled: enabled ?? this.enabled,
        origin: origin,
        version: version,
      );

  @override
  List<Object?> get props => [name, searchURL, searchList];
}
