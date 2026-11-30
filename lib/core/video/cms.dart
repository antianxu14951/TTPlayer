/// Apple CMS V10 采集接口解析 —— 直译自 Python 版 core/video/cms.py。
/// 纯函数：输入源站 JSON，输出统一 MediaItem / Episode，便于单测。
import 'dart:convert';

import 'package:html_unescape/html_unescape.dart';

import '../models/media.dart';

final HtmlUnescape _html = HtmlUnescape();

final RegExp _punctRe =
    RegExp(r'''[\s\-\.·:：,，/\\()（）\[\]【】!！?？'"“”]+''');
final RegExp _seasonRe = RegExp(r'(第?\d+季|season\d+|s\d+)$');
final RegExp _m3u8Re =
    RegExp(r'''https?://[^\s"'<>]+?\.m3u8[^\s"'<>*]*''', caseSensitive: false);

const List<String> _adultWords = [
  '成人', '伦理', '色情', '福利', '嫩模', '约炮', '丝袜', '胸推',
  'porn', 'xxx', 'hentai', '18+', '宅男', '福利视频',
];

String normalizeTitle(String title) {
  var value = title.toLowerCase().replaceAll(_punctRe, '');
  return value.replaceAll(_seasonRe, '');
}

bool isAdult(String title) {
  final lowered = title.toLowerCase();
  return _adultWords.any((w) => lowered.contains(w.toLowerCase()));
}

/// 相关性打分：精确 3 / 前缀 2 / 包含 1 / 无关 0。
int relevance(String query, String title) {
  final q = normalizeTitle(query);
  final t = normalizeTitle(title);
  if (q.isEmpty) return 0;
  if (q == t) return 3;
  if (t.startsWith(q)) return 2;
  if (t.contains(q)) return 1;
  return 0;
}

/// CMS 响应统一解码：大量采集站返回 Content-Type: text/html，
/// dio 不会自动 JSON 解码，交付的是原始字符串 —— 这里兜底解一次。
/// 解不了就原样返回（交由上层按 Map/List/String 分支处理）。
Object? decodeCmsPayload(Object? payload) {
  if (payload is String) {
    final t = payload.trim();
    if (t.startsWith('{') || t.startsWith('[')) {
      try {
        return jsonDecode(t);
      } catch (_) {
        return payload;
      }
    }
  }
  return payload;
}

/// 解析 CMS 搜索结果。兼容 list 为数组 / null / 单对象。
List<MediaItem> parseSearchList(
  Object? payload,
  String sourceKey, {
  bool filterAdult = true,
  String query = '',
}) {
  payload = decodeCmsPayload(payload);
  if (payload is! Map) return [];
  var records = payload['list'];
  if (records is Map) records = [records];
  if (records is! List) return [];
  final items = <MediaItem>[];
  for (final rec in records) {
    if (rec is! Map) continue;
    final record = Map<String, Object?>.from(rec);
    final title = (record['vod_name'] ?? '').toString().trim();
    if (title.isEmpty || (filterAdult && isAdult(title))) continue;
    if (query.isNotEmpty && relevance(query, title) == 0) continue;
    final mediaId = (record['vod_id'] ?? '').toString().trim();
    if (mediaId.isEmpty) continue;
    final playUrl = record['vod_play_url']?.toString() ?? '';
    items.add(
      MediaItem(
        id: '$sourceKey:$mediaId',
        kind: MediaKind.video,
        title: title,
        source: sourceKey,
        cover: (record['vod_pic'] ?? '').toString(),
        year: (record['vod_year'] ?? '').toString(),
        area: (record['vod_area'] ?? '').toString(),
        category: (record['type_name'] ?? '').toString(),
        remarks: (record['vod_remarks'] ?? '').toString(),
        content: (record['vod_content'] ?? '').toString(),
        rawId: mediaId,
      ),
    );
    // 详情流程会重新请求详情接口，与 Python 版一致；这里无需缓存。
    assert(playUrl.isEmpty || playUrl.isNotEmpty);
  }
  return items;
}

/// 解析 vod_play_url：线路间 $$$，线路内 集名$URL#集名$URL。
/// 返回 (线路名列表, 分集列表)。
(List<String>, List<Episode>) extractEpisodesFromPlayUrl(
  String playUrl,
  String mediaId,
  String playFrom,
) {
  final lines = playUrl
      .split('\$\$\$')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  final names = playFrom
      .split('\$\$\$')
      .map((s) => s.trim())
      .toList();
  final lineNames = <String>[];
  final episodes = <Episode>[];
  for (var li = 0; li < lines.length; li++) {
    final name =
        li < names.length && names[li].isNotEmpty ? names[li] : '线路${li + 1}';
    lineNames.add(name);
    for (final pair in lines[li].split('#')) {
      if (pair.trim().isEmpty) continue;
      String epTitle;
      String epUrl;
      if (pair.contains('\$')) {
        final i = pair.indexOf('\$');
        epTitle = pair.substring(0, i);
        epUrl = pair.substring(i + 1);
      } else {
        epTitle = '第${episodes.length + 1}集';
        epUrl = pair;
      }
      epUrl = epUrl.trim();
      if (epUrl.isEmpty) continue;
      episodes.add(
        Episode(
          id: '$mediaId:$li:${episodes.length}',
          mediaId: mediaId,
          title: epTitle.trim().isEmpty ? '第${episodes.length + 1}集' : epTitle.trim(),
          url: epUrl,
          index: episodes.length,
          line: name,
        ),
      );
    }
  }
  return (lineNames, episodes);
}

/// 优先选含 m3u8 的线路；同源其余线路丢弃。
List<Episode> pickBestLine(List<Episode> episodes) {
  final byLine = <String, List<Episode>>{};
  for (final e in episodes) {
    byLine.putIfAbsent(e.line, () => []).add(e);
  }
  if (byLine.isEmpty) return [];
  for (final items in byLine.values) {
    if (items.any((e) => e.url.toLowerCase().contains('.m3u8'))) {
      return items;
    }
  }
  return byLine.values.first;
}

/// 解析 CMS 详情接口返回，返回 (条目, 线路名, 推荐线路分集)。
(MediaItem, List<String>, List<Episode>)? parseDetail(
    Object? payload, String sourceKey) {
  payload = decodeCmsPayload(payload);
  var records = payload is Map ? payload['list'] : (payload is List ? payload : null);
  if (records is Map) records = [records];
  if (records is! List || records.isEmpty) return null;
  final rec = records.first;
  if (rec is! Map) return null;
  final record = Map<String, Object?>.from(rec);
  final mediaId = (record['vod_id'] ?? '').toString().trim();
  final title = (record['vod_name'] ?? '').toString().trim();
  if (mediaId.isEmpty || title.isEmpty) return null;
  final item = MediaItem(
    id: '$sourceKey:$mediaId',
    kind: MediaKind.video,
    title: title,
    source: sourceKey,
    cover: (record['vod_pic'] ?? '').toString(),
    year: (record['vod_year'] ?? '').toString(),
    area: (record['vod_area'] ?? '').toString(),
    category: (record['type_name'] ?? '').toString(),
    remarks: (record['vod_remarks'] ?? '').toString(),
    content: (record['vod_content'] ?? '').toString(),
    rawId: mediaId,
  );
  final (lineNames, episodes) = extractEpisodesFromPlayUrl(
    (record['vod_play_url'] ?? '').toString(),
    item.id,
    (record['vod_play_from'] ?? '').toString(),
  );
  return (item, lineNames, pickBestLine(episodes));
}

/// 从详情页 HTML / JS 提取 m3u8（vod_play_url 为空的兜底）。
String extractM3u8FromText(String text, {String baseUrl = ''}) {
  final candidates = _m3u8Re.allMatches(text).map((m) => m.group(0)!).toList();
  if (candidates.isEmpty) return '';
  final absolute = candidates.where((u) => u.toLowerCase().startsWith('http'));
  var chosen = absolute.isNotEmpty ? absolute.first : candidates.first;
  if (!chosen.toLowerCase().startsWith('http') && baseUrl.isNotEmpty) {
    chosen = Uri.tryParse(baseUrl)?.resolve(chosen).toString() ?? chosen;
  }
  return _html.convert(chosen).replaceAll('\\/', '/');
}

/// 详情页 HTML 兜底 → 分集列表。
List<Episode> parseDetailPageHtml(
    String pageHtml, String detailUrl, String mediaId) {
  final text = _html.convert(pageHtml);
  final found = <String>[];
  for (final m in _m3u8Re.allMatches(text)) {
    var clean = (m.group(0)!).replaceAll('\\/', '/');
    if (!clean.toLowerCase().startsWith('http') && detailUrl.isNotEmpty) {
      clean = Uri.tryParse(detailUrl)?.resolve(clean).toString() ?? clean;
    }
    if (!found.contains(clean)) found.add(clean);
  }
  final episodes = <Episode>[];
  for (var i = 0; i < found.length; i++) {
    episodes.add(
      Episode(
        id: '$mediaId:html:$i',
        mediaId: mediaId,
        title: '播放地址${i + 1}',
        url: found[i],
        index: i,
        line: '详情页',
      ),
    );
  }
  return episodes;
}

/// 从搜索响应读取总页数，容错 list: null，上限 50。
int parsePagecount(Object? payload, [int defaultValue = 1]) {
  payload = decodeCmsPayload(payload);
  if (payload is! Map) return defaultValue;
  final v = payload['pagecount'];
  final n = v is int ? v : int.tryParse(v?.toString() ?? '');
  if (n == null) return defaultValue;
  return n.clamp(1, 50);
}
