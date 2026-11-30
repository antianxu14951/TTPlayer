/// 四平台原生搜索（kw/kg/tx/wy）—— 直译自 core/native_search.py。
/// musicInfo 字段全量构造，保证混淆的 LX 脚本也能解析出播放地址。
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../models/track.dart';
import '../net/http_client.dart';

const Map<String, String> kPlatformLabels = {
  'kw': '酷我',
  'kg': '酷狗',
  'tx': 'QQ',
  'wy': '网易云',
};

const Map<String, List<String>> kPlatformQualitys = {
  'kw': ['128k', '320k', 'flac'],
  'kg': ['128k', '320k', 'flac'],
  'tx': ['128k', '320k', 'flac'],
  'wy': ['128k', '320k', 'flac'],
};

String _clean(Object? v) => (v ?? '').toString().trim();

SearchHit _hit(
  String platform,
  String songId,
  String title,
  String artist,
  String album,
  int durationMs,
  Map<String, Object?> musicInfo,
  String coverUrl,
) {
  return SearchHit(
    title: title.isEmpty ? '未知曲目' : title,
    artist: artist,
    album: album,
    durationMs: durationMs < 0 ? 0 : durationMs,
    source: platform,
    musicInfo: {
      'platform': platform,
      'music_info': musicInfo,
      'qualities': kPlatformQualitys[platform] ?? const ['128k'],
      'cover_url': coverUrl,
    },
  );
}

Future<Object?> _getJson(String url, {Map<String, String> headers = const {}}) async {
  final resp = await http.get(url, options: Options(headers: headers));
  final data = resp.data;
  if (data is String) return jsonDecode(data);
  return data;
}

Future<List<SearchHit>> searchKw(String keyword, int limit) async {
  final url = 'http://search.kuwo.cn/r.s?all=${Uri.encodeComponent(keyword)}'
      '&ft=music&itemset=web_2013&client=kt&pn=0&rn=$limit'
      '&rformat=json&encoding=utf8';
  final resp = await http.get(url);
  final text = resp.data.toString().trim();
  Object? data;
  try {
    data = jsonDecode(text);
  } catch (_) {
    return []; // 酷我偶发返回非 JSON，静默丢弃
  }
  final hits = <SearchHit>[];
  final list = (data as Map)['abslist'];
  if (list is! List) return hits;
  for (final rec in list.take(limit)) {
    if (rec is! Map) continue;
    final item = Map<String, Object?>.from(rec);
    var rid = _clean(item['DC_TARGETID'] ?? item['MUSICRID']);
    if (rid.isEmpty) continue;
    rid = rid.replaceAll('MUSIC_', '');
    final name = _clean(item['NAME'] ?? item['SONGNAME']);
    final artist = _clean(item['ARTIST']);
    final album = _clean(item['ALBUM']);
    final duration = _ms(item['DURATION']);
    final pic = _clean(item['web_albumpic_short']);
    final cover = pic.isEmpty ? '' : 'https://img1.kuwo.cn/star/albumcover/$pic';
    hits.add(_hit('kw', rid, name, artist, album, duration, {
      'source': 'kw',
      'songmid': rid,
      'rid': rid,
      'id': rid,
      'songId': rid,
      'musicrid': 'MUSIC_$rid',
      'name': name,
      'singer': artist,
      'albumName': album,
      'albumId': _clean(item['ALBUMID']),
      'interval': '${duration ~/ 1000}',
    }, cover));
  }
  return hits;
}

Future<List<SearchHit>> searchKg(String keyword, int limit) async {
  final url = 'https://songsearch.kugou.com/song_search_v2'
      '?keyword=${Uri.encodeComponent(keyword)}&page=1&pagesize=$limit'
      '&platform=WebFilter&userid=-1&clientver=2000&iscorrection=1'
      '&privilege_filter=0';
  final data = await _getJson(url);
  final rows = (((data as Map)['data'] as Map?)?['lists'] as List?) ?? [];
  final hits = <SearchHit>[];
  for (final rec in rows.take(limit)) {
    if (rec is! Map) continue;
    final item = Map<String, Object?>.from(rec);
    final fileHash = _clean(item['FileHash']);
    if (fileHash.isEmpty) continue;
    final name = _clean(item['SongName']);
    final artist = _clean(item['SingerName']);
    final album = _clean(item['AlbumName']);
    final duration = _ms(item['Duration']);
    final image = _clean(item['Image'] ?? item['AlbumImage']);
    final cover = image.replaceAll('{size}', '240');
    hits.add(_hit('kg', fileHash, name, artist, album, duration, {
      'source': 'kg',
      'hash': fileHash,
      'songmid': fileHash,
      'id': _clean(item['MixSongID'] ?? item['SongID']),
      'songId': _clean(item['SongID']),
      'name': name,
      'singer': artist,
      'albumName': album,
      'albumId': _clean(item['AlbumID']),
      'interval': '${duration ~/ 1000}',
      '_types': {
        '128k': {'hash': fileHash, 'size': null},
        '320k': {'hash': _clean(item['HQFileHash']).isEmpty ? fileHash : _clean(item['HQFileHash'])},
        'flac': {'hash': _clean(item['SQFileHash']).isEmpty ? fileHash : _clean(item['SQFileHash'])},
      },
    }, cover));
  }
  return hits;
}

Future<List<SearchHit>> searchTx(String keyword, int limit) async {
  final url = 'https://c.y.qq.com/soso/fcgi-bin/client_search_cp'
      '?w=${Uri.encodeComponent(keyword)}&format=json&n=$limit&p=1'
      '&cr=1&new_json=1';
  final data = await _getJson(url, headers: {'Referer': 'https://y.qq.com'});
  final rows =
      ((((data as Map)['data'] as Map?)?['song'] as Map?)?['list'] as List?) ?? [];
  final hits = <SearchHit>[];
  for (final rec in rows.take(limit)) {
    if (rec is! Map) continue;
    final item = Map<String, Object?>.from(rec);
    final songmid = _clean(item['songmid'] ?? item['mid']);
    if (songmid.isEmpty) continue;
    final fileInfo = (item['file'] ?? const {}) as Map;
    final mediaMid = _clean(item['strMediaMid'] ??
        item['media_mid'] ??
        fileInfo['media_mid'] ??
        songmid);
    final singers = (item['singer'] ?? const []) as List;
    final artist = singers
        .whereType<Map>()
        .map((s) => _clean(s['name']))
        .where((s) => s.isNotEmpty)
        .join(' / ');
    final album = _clean(item['albumname'] ?? (item['album'] as Map?)?['name']);
    final name = _clean(item['songname'] ?? item['name'] ?? item['title']);
    final duration = _ms(item['interval']);
    final albumMid = _clean(item['albummid'] ?? (item['album'] as Map?)?['mid']);
    final cover = albumMid.isEmpty
        ? ''
        : 'https://y.gtimg.cn/music/photo_new/T002R300x300M000$albumMid.jpg';
    hits.add(_hit('tx', songmid, name, artist, album, duration, {
      'source': 'tx',
      'songmid': songmid,
      'mid': songmid,
      'id': songmid,
      'strMediaMid': mediaMid,
      'mediaId': mediaMid,
      'albumMid': albumMid,
      'name': name,
      'singer': artist,
      'albumName': album,
      'albumId': (item['albumid'] ?? '').toString(),
      'interval': '${duration ~/ 1000}',
    }, cover));
  }
  return hits;
}

Future<List<SearchHit>> searchWy(String keyword, int limit) async {
  final url = 'https://music.163.com/api/search/get/web'
      '?s=${Uri.encodeComponent(keyword)}&type=1&offset=0&limit=$limit';
  final data = await _getJson(url, headers: {
    'Referer': 'https://music.163.com',
    'Cookie': 'appver=8.7.01',
  });
  final rows =
      (((data as Map)['result'] as Map?)?['songs'] as List?) ?? [];
  final hits = <SearchHit>[];
  for (final rec in rows.take(limit)) {
    if (rec is! Map) continue;
    final item = Map<String, Object?>.from(rec);
    final songId = _clean(item['id']);
    if (songId.isEmpty) continue;
    final artists = (item['artists'] ?? const []) as List;
    final artist = artists
        .whereType<Map>()
        .map((a) => _clean(a['name']))
        .where((s) => s.isNotEmpty)
        .join(' / ');
    final albumInfo = (item['album'] ?? const {}) as Map;
    final album = _clean(albumInfo['name']);
    final name = _clean(item['name']);
    final durationMs = item['duration'] is int
        ? item['duration'] as int
        : int.tryParse(item['duration']?.toString() ?? '') ?? 0;
    final pic = _clean(item['picUrl'] ?? albumInfo['picUrl']);
    final cover = pic.isEmpty ? '' : '$pic?param=200y200';
    hits.add(_hit('wy', songId, name, artist, album, durationMs, {
      'source': 'wy',
      'songmid': songId,
      'id': songId,
      'songId': songId,
      'name': name,
      'singer': artist,
      'albumName': album,
      'albumId': (albumInfo['id'] ?? '').toString(),
      'interval': '${durationMs ~/ 1000}',
      'img': _clean(item['picUrl']),
    }, cover));
  }
  return hits;
}

int _ms(Object? secondsRaw) {
  final f = double.tryParse((secondsRaw ?? 0).toString()) ?? 0;
  return (f * 1000).round();
}

/// 四平台并发，单平台失败静默隔离。
Future<List<SearchHit>> searchMany(String keyword, int limit,
    {Duration timeout = const Duration(seconds: 12)}) async {
  final futures = <Future<List<SearchHit>>>[
    searchKw(keyword, limit).timeout(timeout, onTimeout: () => []),
    searchKg(keyword, limit).timeout(timeout, onTimeout: () => []),
    searchTx(keyword, limit).timeout(timeout, onTimeout: () => []),
    searchWy(keyword, limit).timeout(timeout, onTimeout: () => []),
  ];
  final results = await Future.wait(futures);
  final all = <SearchHit>[];
  for (final list in results) {
    all.addAll(list);
  }
  return _dedupe(all);
}

/// (title, artist) 去重，对应 Python 版聚合搜索语义。
List<SearchHit> _dedupe(List<SearchHit> hits) {
  final seen = <String>{};
  final out = <SearchHit>[];
  for (final h in hits) {
    final key = '${h.title}|${h.artist}'.toLowerCase();
    if (seen.contains(key)) continue;
    seen.add(key);
    out.add(h);
  }
  return out;
}
