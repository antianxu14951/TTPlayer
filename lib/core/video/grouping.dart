/// 跨源影片级聚合（对齐 LibreTV）—— 直译自 core/video/grouping.py。
import 'package:equatable/equatable.dart';

import '../models/media.dart';
import 'cms.dart';

enum GroupSort { relevance, sources, year }

/// 一张结果卡：一部影片 + 若干来源条目。
class VideoGroup extends Equatable {
  const VideoGroup({
    required this.key,
    required this.title,
    required this.items,
    this.year = '',
    this.category = '',
    this.area = '',
    this.cover = '',
    this.remarks = '',
    this.content = '',
  });

  final String key;
  final String title;
  final List<MediaItem> items;
  final String year;
  final String category;
  final String area;
  final String cover;
  final String remarks;
  final String content;

  MediaItem get primary => items.first;

  int get sourceCount =>
      items.map((e) => e.source).where((s) => s.isNotEmpty).toSet().length;

  int score(String keyword) => items
      .map((e) => relevance(keyword, e.title))
      .fold(0, (a, b) => a > b ? a : b);

  @override
  List<Object?> get props => [key, items.length, title, year];
}

final RegExp _episodeNumRe = RegExp(r'(\d+)');
final RegExp _remarkWordRe = RegExp(r'(更新至|全|共|完结|已完结|集|话|期)');

/// 集数文案归一签名：'全34集' / '更新至34集' / '完结' 推同一结论。
String _remarkSignature(String text) {
  var value = text.trim();
  if (value.isEmpty) return '';
  value = value.replaceAll(_remarkWordRe, '');
  return value
      .replaceAllMapped(_episodeNumRe, (m) => '#${int.parse(m.group(1)!)}')
      .trim();
}

/// 从各源文案推出统一结论，避免同剧不同来源互相矛盾的集数。
String inferGroupRemarks(Iterable<MediaItem> items) {
  final remarks =
      items.map((e) => e.remarks.trim()).where((s) => s.isNotEmpty).toList();
  if (remarks.isEmpty) return '';
  final counts = <String, int>{};
  for (final r in remarks) {
    final sig = _remarkSignature(r);
    if (sig.isEmpty) continue;
    counts[sig] = (counts[sig] ?? 0) + 1;
  }
  if (counts.isEmpty) return remarks.first;
  String bestSig = '';
  var bestN = -1;
  counts.forEach((sig, n) {
    if (n > bestN) {
      bestN = n;
      bestSig = sig;
    }
  });
  if (bestSig.isEmpty) return remarks.first;
  for (final r in remarks) {
    if (_remarkSignature(r) == bestSig) return r;
  }
  return remarks.first;
}

/// 同名影片折叠成组；同名不同年的翻拍各自成组。
List<VideoGroup> aggregateResults(Iterable<MediaItem> items,
    {String keyword = ''}) {
  final buckets = <String, List<MediaItem>>{};
  for (final item in items) {
    final name = item.title.trim();
    if (name.isEmpty) continue;
    final year = item.year.trim();
    buckets.putIfAbsent('$name|$year', () => []).add(item);
  }

  final groups = <VideoGroup>[];
  buckets.forEach((key, members) {
    // 组内：标题更贴近关键词、来源名靠前的作默认来源。
    final ordered = [...members]
      ..sort((a, b) {
        final r = relevance(keyword, b.title) - relevance(keyword, a.title);
        if (r != 0) return r;
        return a.source.compareTo(b.source);
      });
    final first = ordered.first;
    groups.add(
      VideoGroup(
        key: key,
        title: first.title.trim(),
        items: ordered,
        year: first.year.trim(),
        category: ordered.map((m) => m.category).firstWhere((s) => s.isNotEmpty, orElse: () => ''),
        area: ordered.map((m) => m.area).firstWhere((s) => s.isNotEmpty, orElse: () => ''),
        cover: ordered.map((m) => m.cover).firstWhere((s) => s.isNotEmpty, orElse: () => ''),
        remarks: inferGroupRemarks(ordered),
        content: ordered.map((m) => m.content).firstWhere((s) => s.isNotEmpty, orElse: () => ''),
      ),
    );
  });

  groups.sort((a, b) {
    final r = b.score(keyword) - a.score(keyword);
    if (r != 0) return r;
    final n = b.items.length - a.items.length;
    if (n != 0) return n;
    final t = a.title.compareTo(b.title);
    if (t != 0) return t;
    return a.year.compareTo(b.year);
  });
  return groups;
}

/// 结果页排序切换。
List<VideoGroup> sortGroups(List<VideoGroup> groups, GroupSort mode,
    {String keyword = ''}) {
  final ordered = [...groups];
  switch (mode) {
    case GroupSort.sources:
      ordered.sort((a, b) {
        final n = b.items.length - a.items.length;
        if (n != 0) return n;
        final r = b.score(keyword) - a.score(keyword);
        if (r != 0) return r;
        return a.title.compareTo(b.title);
      });
      break;
    case GroupSort.year:
      ordered.sort((a, b) => a.year.compareTo(b.year));
      ordered.sort((a, b) => b.score(keyword) - a.score(keyword));
      ordered.sort((a, b) => b.year.compareTo(a.year));
      break;
    case GroupSort.relevance:
      ordered.sort((a, b) {
        final r = b.score(keyword) - a.score(keyword);
        if (r != 0) return r;
        final n = b.items.length - a.items.length;
        if (n != 0) return n;
        final t = a.title.compareTo(b.title);
        if (t != 0) return t;
        return a.year.compareTo(b.year);
      });
      break;
  }
  return ordered;
}
