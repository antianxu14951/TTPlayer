/// 音乐主页「推荐歌单」：网易云公开接口的歌单广场 + 歌单详情。
///
/// ## 为什么是网易而不是 LX 音源
///
/// LX 音源协议（request 事件）只有 `musicUrl` / `pic` / `lyric` 三类 action，
/// 是"取址源"不是内容源 —— 仓库里 19 个源翻了个遍，没有任何歌单/推荐能力。
/// 网易这两条老接口（`api/playlist/list`、`api/playlist/detail`）实测免登录、
/// 免 cookie，返回 JSON 稳定；酷狗 v3 榜单详情已不吐曲目，咪咕 301，QQ 全签名墙。
///
/// ## 职责边界
///
/// 这里只负责"发现"：拉歌单封面卡片与曲目元数据（歌名/歌手/专辑/时长）。
/// **播放不走这里** —— 曲目点击后把「歌名 歌手」交给
/// `MusicSearchController.search`，主页展示聚合搜索结果（带平台徽章），
/// 用户挑一个命中走 `MusicSearchController.play`，LX 解析链路原样复用。
/// 网易元数据本身不可直接播放：音源里没有网易直链。
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// 网易云歌单广场的分类（tab 上展示，请求时 URL 编码）。
const List<String> kPlaylistCategories = <String>[
  '华语',
  '欧美',
  '日语',
  '韩语',
  '电子',
  '轻音乐',
];

/// 一张推荐歌单卡片。
@immutable
class RecommendPlaylist {
  const RecommendPlaylist({
    required this.id,
    required this.name,
    required this.cover,
    required this.trackCount,
  });

  final String id;
  final String name;

  /// 封面 URL（已统一追加网易 CDN 的缩放参数）。
  final String cover;
  final int trackCount;

  @override
  String toString() => 'RecommendPlaylist($id, $name, $trackCount)';
}

/// 歌单里的一首曲（只有元数据，没有播放地址 —— 播放走聚合搜索）。
@immutable
class RecommendTrack {
  const RecommendTrack({
    required this.title,
    required this.artist,
    this.album = '',
    this.durationMs = 0,
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;

  /// 聚合搜索用的关键词：歌名 + 歌手，与网易详情的歌手顺序无关。
  String get searchKeyword => '$title $artist'.trim();

  @override
  String toString() => 'RecommendTrack($title, $artist)';
}

/// 网易 CDN 缩放：把已有 `?param=` 参数或裸 URL 统一成 [size] 正方形。
///
/// 广场接口返回的封面带着一大坨 imageView/watermark 水印参数，只留
/// base 路径重拼参数。顺手把 http 升到 https（CDN 全站支持，明文
/// http 容易被劫持/重置）。**实测必须给请求带浏览器 UA**：网易图片
/// CDN 会拒绝 Dart/IO 默认 UA（Image.network 因此全部走 errorBuilder）。
String _coverWithSize(String url, int size) {
  if (url.isEmpty) return url;
  var base = url.contains('?') ? url.substring(0, url.indexOf('?')) : url;
  if (base.startsWith('http://')) base = 'https://${base.substring(7)}';
  return '$base?param=${size}y$size';
}

/// 网易老接口的 content-type 不是 application/json（实测 text/javascript），
/// Dio 的默认 Transformer **不会自动 jsonDecode**，`resp.data` 停留在 String。
/// 这里统一兜一层：字符串手动解，失败返回 null（上层按空数据处理）。
Object? _decodeBody(Object? data) {
  if (data is String && data.isNotEmpty) {
    try {
      return jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
  return data;
}

/// 解析歌单广场 JSON（`api/playlist/list`）。
///
/// 仅供测试与 [fetchRecommendPlaylists] 使用；字段缺失时跳过该条，
/// 宁可少一张卡片也不给主页渲染一个残缺项。
List<RecommendPlaylist> parsePlaylistList(Object? data, {int limit = 12}) {
  final Map<Object?, Object?>? root = data is Map ? data : null;
  final List<Object?>? list = root?['playlists'] is List
      ? root!['playlists'] as List<Object?>
  : null;
  if (list == null) return const <RecommendPlaylist>[];
  final out = <RecommendPlaylist>[];
  for (final item in list.take(limit)) {
    if (item is! Map) continue;
    final id = item['id'];
    final name = item['name'];
    if (id is! String && id is! int) continue;
    if (name is! String || name.isEmpty) continue;
    final cover = item['coverImgUrl'];
    final trackCount = item['trackCount'];
    out.add(RecommendPlaylist(
      id: id.toString(),
      name: name,
      cover: _coverWithSize(cover is String ? cover : '', 300),
      trackCount: trackCount is int ? trackCount : 0,
    ));
  }
  return List<RecommendPlaylist>.unmodifiable(out);
}

/// 解析歌单详情 JSON（`api/playlist/detail`）里的曲目。
///
/// 网易详情接口偶有 `result.tracks` 缺失（歌单被下架/版权下架）：
/// 返回空列表而不是抛错，调用方据此提示"这个歌单拿不到曲目"。
List<RecommendTrack> parsePlaylistTracks(Object? data) {
  final Map<Object?, Object?>? root = data is Map ? data : null;
  final Object? result = root?['result'];
  final List<Object?>? tracks =
      result is Map && result['tracks'] is List ? result['tracks'] as List<Object?> : null;
  if (tracks == null) return const <RecommendTrack>[];
  final out = <RecommendTrack>[];
  for (final t in tracks) {
    if (t is! Map) continue;
    final title = t['name'];
    if (title is! String || title.isEmpty) continue;
    // artists 数组取名字拼接（多个歌手 "A/B"）。
    final artists = t['artists'];
    final artist = artists is List
        ? artists
            .whereType<Map>()
            .map((a) => a['name'])
            .whereType<String>()
            .join('/')
        : '';
    final album = t['album'];
    final albumName = album is Map && album['name'] is String ? album['name'] as String : '';
    final duration = t['duration'];
    out.add(RecommendTrack(
      title: title,
      artist: artist,
      album: albumName,
      durationMs: duration is int ? duration : 0,
    ));
  }
  return List<RecommendTrack>.unmodifiable(out);
}

/// 推荐歌单仓库：会话级缓存 + 网络抓取。
///
/// - 歌单卡片：切分类时才拉对应分类（每次 ≤12 条，几十 KB）；
/// - 歌单曲目：按 id 缓存（LRU 上限 8 个），同一次会话重复打开不再发请求。
class PlaylistRecommendRepository {
  PlaylistRecommendRepository({Dio? dio, this.timeout = const Duration(seconds: 6)})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: timeout,
              receiveTimeout: timeout,
              headers: {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                        '(KHTML, like Gecko) Chrome/120.0 Safari/537.36',
                'Referer': 'https://music.163.com',
              },
            ));

  final Dio _dio;
  final Duration timeout;

  final Map<String, List<RecommendPlaylist>> _listCache =
      <String, List<RecommendPlaylist>>{};
  final Map<String, List<RecommendTrack>> _tracksCache =
      <String, List<RecommendTrack>>{};

  // 封面字节缓存：NetworkImage 在本机环境不可用（实测反复失败，原因
  // 不明），改用与列表/曲目同一条已验证可靠的 Dio 通道下载。
  final Map<String, Uint8List> _coverCache = <String, Uint8List>{};
  final Map<String, Future<Uint8List>> _coverInflight =
      <String, Future<Uint8List>>{};

  /// 拉某分类的推荐歌单卡片。失败抛出（UI 层静默降级隐藏区块）。
  Future<List<RecommendPlaylist>> fetchPlaylists(
    String cat, {
    int limit = 12,
  }) async {
    final cached = _listCache[cat];
    if (cached != null) return cached;
    final resp = await _dio.get<Object>(
      'https://music.163.com/api/playlist/list',
      queryParameters: {'cat': cat, 'limit': limit, 'order': 'hot'},
      options: Options(responseType: ResponseType.json),
    );
    final out = parsePlaylistList(_decodeBody(resp.data), limit: limit);
    _listCache[cat] = out;
    return out;
  }

  /// 拉歌单曲目（按 id 缓存）。返回空列表 = 该歌单拿不到曲目。
  Future<List<RecommendTrack>> fetchTracks(String playlistId) async {
    final cached = _tracksCache[playlistId];
    if (cached != null) return cached;
    final resp = await _dio.get<Object>(
      'https://music.163.com/api/playlist/detail',
      queryParameters: {'id': playlistId},
      options: Options(responseType: ResponseType.json),
    );
    final out = parsePlaylistTracks(_decodeBody(resp.data));
    _tracksCache[playlistId] = out;
    // LRU：超上限丢最早缓存的。
    if (_tracksCache.length > 8) {
      _tracksCache.remove(_tracksCache.keys.first);
    }
    return out;
  }

  /// 下载封面字节（按 URL 缓存 + 在飞请求去重）。
  ///
  /// 失败抛出，UI 层展示占位图标。上限 24 张的 LRU：一屏 12 张卡片，
  /// 切一次分类翻一倍也够，内存占用 ≤ 几 MB。
  Future<Uint8List> fetchCoverBytes(String url) {
    final cached = _coverCache[url];
    if (cached != null) return SynchronousFuture<Uint8List>(cached);
    final inflight = _coverInflight[url];
    if (inflight != null) return inflight;
    final future = _downloadCover(url).then((bytes) {
      _coverInflight.remove(url);
      _coverCache[url] = bytes;
      while (_coverCache.length > 24) {
        _coverCache.remove(_coverCache.keys.first);
      }
      return bytes;
    });
    _coverInflight[url] = future;
    return future;
  }

  Future<Uint8List> _downloadCover(String url) async {
    final resp = await _dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    final data = resp.data;
    if (data == null || data.isEmpty) {
      throw StateError('empty cover body: $url');
    }
    return Uint8List.fromList(data);
  }

  /// 清缓存（网络切换后可调用；目前仅测试用）。
  void clearCache() {
    _listCache.clear();
    _tracksCache.clear();
    _coverCache.clear();
  }
}
