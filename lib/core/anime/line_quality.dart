/// 动漫「线路」（road）网络质量探测。
///
/// ## 为什么需要它
///
/// 内置规则里能出片的站常年只有一两个，而同一条源内部的线路（maccms 的
/// `sid=1/2/3`、规则里的「线路1/2/3」）差别也很大：一半线路的 CDN 域名是死的，
/// 另一半才通。进播放页时默认选的是「第一条线路」，等于让用户每次先踩一次坑，
/// 失败后再手动换 —— 用户看到的现象就是"线路加载出来了，但点了播不了"。
///
/// ## 为什么之前明确不做，现在又能做了
///
/// 旧实现曾经挂过一套「预检」：对每条线路的分集页跑纯 HTTP 正则找 m3u8，
/// 结论必然是全部失败（采集站地址是页面 JS 运行时拼的），于是每条线路都被
/// 盖章「预检未通过」—— 那是**假信号**，比没有信号更糟，所以整块删掉了。
///
/// 这里换了个判据：**只测"网络能不能通、通得有多快"，不判"能不能播"**。
/// - 拿得到分集页 → 这条线路的服务器是活的，记下响应耗时；
/// - 页面里能直接挖到媒体地址（maccms 的 `player_aaaa` 很常见）→ 再打一个
///   只取头几字节的请求，量真实 CDN 的首包延迟 + 确认是不是 `#EXTM3U`；
/// - 什么都拿不到 → 标「未测出」，**不标"坏"**，也不参与推荐。
///
/// 这套信号不会误伤：JS 站只是"测不出媒体"，页面通了照样有页面耗时；
/// 真死站是连页面都超时，那时"未测出"也是诚实的结论。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media.dart' show Episode;
import '../net/http_client.dart';
import 'road_logic.dart';
import 'video_resolver.dart';

/// 线路测速状态。
enum AnimeLineState {
  /// 还没测完。
  probing,

  /// 至少分集页有响应（[AnimeLineQuality.mediaMs] 为 0 表示只测到页面）。
  measured,

  /// 没测出结果：超时 / 被站点拦 / 连页面都打不开。
  ///
  /// **不代表这条线路坏**，只是没有证据。
  unknown,
}

/// 一条线路的测速结论。
@immutable
class AnimeLineQuality {
  const AnimeLineQuality({
    required this.line,
    required this.count,
    this.state = AnimeLineState.probing,
    this.pageMs = 0,
    this.mediaMs = 0,
    this.hls = false,
  });

  /// 线路名（规则给的原文，可能为空 = 默认线路）。
  final String line;

  /// 该线路的集数。
  final int count;

  final AnimeLineState state;

  /// 分集页响应耗时（ms）。
  final int pageMs;

  /// 媒体地址首包耗时（ms）；0 = 没测到（多为页面 JS 拼地址的站）。
  final int mediaMs;

  /// 媒体首包确认是 HLS 清单（以 `#EXTM3U` 开头）。
  final bool hls;

  bool get measured => state == AnimeLineState.measured;

  /// 参与推荐时需要展示的耗时：优先媒体实测，其次页面。
  int get latencyMs => mediaMs > 0 ? mediaMs : pageMs;

  /// 排序分（越小越好）。
  ///
  /// 分档刻意做得比耗时差距更大：**测到媒体**永远排在"只测到页面"前面 ——
  /// 前者证明 CDN 真的在响应，后者只证明站点首页能打开。
  int get score {
    if (!measured) return 1 << 30;
    // 320 / 1600 是分档安全边界：页面档最慢按 3 倍折算后仍落在媒体档之后。
    return mediaMs > 0 ? mediaMs : 1600 + pageMs * 3;
  }

  AnimeLineQuality copyWith({
    AnimeLineState? state,
    int? pageMs,
    int? mediaMs,
    bool? hls,
  }) =>
      AnimeLineQuality(
        line: line,
        count: count,
        state: state ?? this.state,
        pageMs: pageMs ?? this.pageMs,
        mediaMs: mediaMs ?? this.mediaMs,
        hls: hls ?? this.hls,
      );

  @override
  String toString() =>
      'AnimeLineQuality($line, $state, page=$pageMs, media=$mediaMs, hls=$hls)';
}

/// 耗时 → 给用户看的四个字（不带"能不能播"的语义）。
String animeSpeedLabel(int ms) {
  if (ms <= 0) return '';
  if (ms < 300) return '极快';
  if (ms < 800) return '流畅';
  if (ms < 2000) return '一般';
  return '较慢';
}

/// 从一批结论里挑出推荐线路；没有任何实测结论时返回 null。
///
/// 平手（同分）时保留原顺序：线路列表的原始顺序是站点给的，不要无端打乱。
String? recommendLine(List<AnimeLineQuality> qualities) {
  String? best;
  var bestScore = 1 << 30;
  for (final q in qualities) {
    if (!q.measured) continue;
    if (q.score < bestScore) {
      bestScore = q.score;
      best = q.line;
    }
  }
  return best;
}

/// 有实测结论的排前面（同档保持原顺序），未测出的沉底。
///
/// 只用于「按质量排序」这类显式需求；线路面板本身**不重排** ——
/// 用户正在看的列表突然换位，比排得不准更难受。
List<AnimeLineQuality> sortByQuality(List<AnimeLineQuality> qualities) {
  final indexed = <(int, AnimeLineQuality)>[
    for (var i = 0; i < qualities.length; i++) (i, qualities[i]),
  ]..sort((a, b) {
      final s = a.$2.score.compareTo(b.$2.score);
      return s != 0 ? s : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed) e.$2];
}

// ---------------------------------------------------------------------------
// 探测实现
// ---------------------------------------------------------------------------

/// 分集页抓取结果（[ms] 为拿到响应体的耗时）。
typedef AnimeLinePageFetch = Future<({int ms, String body})> Function(
  String url,
  Map<String, String> headers,
  Duration timeout,
);

/// 媒体地址探测结果（[hls] = 首包是 `#EXTM3U`）。
typedef AnimeLineMediaFetch = Future<({int ms, bool hls})> Function(
  String url,
  Map<String, String> headers,
  Duration timeout,
);

/// 网络 IO 注入点：单测里换成假实现，不必联网。
class AnimeLineProbeIo {
  const AnimeLineProbeIo({this.page = httpLinePage, this.media = httpLineMedia});

  final AnimeLinePageFetch page;
  final AnimeLineMediaFetch media;
}

/// 抓分集页并计时。
///
/// 只要页面 HTML，不做任何解析 —— 解析交给 [AnimeVideoResolver] 的本地方法
/// （纯正则，不再发请求），所以每条线路**只有一次**网络往返。
Future<({int ms, String body})> httpLinePage(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  final dio = httpOnce(
    headers: headers,
    connectTimeout: timeout,
    receiveTimeout: timeout,
  );
  final sw = Stopwatch()..start();
  try {
    final resp = await dio.get<dynamic>(
      url,
      options: Options(responseType: ResponseType.plain),
    );
    sw.stop();
    final data = resp.data;
    // `ResponseType.plain` 对 JSON 响应不生效（data 会是 Map/List），
    // 直接 toString() 得到的是 Dart 字面量 —— 这里只为量耗时与抓地址，
    // 用 jsonEncode 兜一下，别把花括号喂给正则。
    final body = data is String
        ? data
        : (data == null ? '' : jsonEncode(data));
    // 与 AnimeVideoResolver.fetchPage 保持一致：JSON 里常见的 `\/` 要先还原。
    return (ms: sw.elapsedMilliseconds, body: body.replaceAll(r'\/', '/'));
  } finally {
    dio.close(force: true);
  }
}

/// 探测媒体地址的首包延迟。
///
/// 用 `Range: bytes=0-2047` + 流式响应，拿到第一块就取消订阅：
/// 既能量到真实的「首包时间」（含 DNS/TCP/TLS，正是用户能感知的卡顿来源），
/// 又不会因为某个 CDN 忽略 Range 而把整部片子拖下来。
Future<({int ms, bool hls})> httpLineMedia(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  final dio = httpOnce(
    headers: {
      ...headers,
      // 有的站会对 Range 返回 206，有的忽略（此时靠流式取消兜住）。
      'Range': 'bytes=0-2047',
    },
    connectTimeout: timeout,
    receiveTimeout: timeout,
  );
  final sw = Stopwatch()..start();
  try {
    final resp = await dio.get<ResponseBody>(
      url,
      options: Options(responseType: ResponseType.stream),
    );
    final body = resp.data;
    if (body == null) throw StateError('empty body');
    final chunk = await body.stream.first.timeout(timeout);
    sw.stop();
    final head = utf8.decode(
      chunk.take(16).toList(growable: false),
      allowMalformed: true,
    );
    return (ms: sw.elapsedMilliseconds, hls: head.startsWith('#EXTM3U'));
  } finally {
    dio.close(force: true);
  }
}

/// 一次线路测速会话。
///
/// 生命周期由调用方（`AnimeView`）按 `mediaId` 缓存：同一条源重复打开线路面板
/// 直接复用结论，不会重复打请求。`dispose()` 后所有在飞的探测都会静默丢弃。
class AnimeLineProbe extends ValueNotifier<List<AnimeLineQuality>> {
  AnimeLineProbe({
    required List<Episode> episodes,
    required this.ruleHeaders,
    required this.userAgent,
    required this.referer,
    this.concurrency = 4,
    this.pageTimeout = const Duration(seconds: 5),
    this.mediaTimeout = const Duration(seconds: 4),
    AnimeLineProbeIo? io,
  })  : _io = io ?? const AnimeLineProbeIo(),
        _brief = lineBrief(episodes),
        super(_placeholder(episodes));

  final AnimeLineProbeIo _io;
  final Map<String, ({int count, Episode first})> _brief;

  final Map<String, String> ruleHeaders;
  final String userAgent;
  final String referer;
  final int concurrency;
  final Duration pageTimeout;
  final Duration mediaTimeout;

  bool _started = false;
  bool _disposed = false;
  bool _done = false;
  final Completer<void> _finished = Completer<void>();

  bool get done => _done;

  static List<AnimeLineQuality> _placeholder(List<Episode> episodes) {
    final brief = lineBrief(episodes);
    return List<AnimeLineQuality>.unmodifiable([
      for (final e in brief.entries)
        AnimeLineQuality(line: e.key, count: e.value.count),
    ]);
  }

  /// 开始（幂等）。返回的 Future 在所有线路都有结论后完成。
  Future<void> start() async {
    if (_started) return _finished.future;
    _started = true;
    final lines = _brief.keys.toList(growable: false);
    var next = 0;

    Future<void> worker() async {
      while (!_disposed) {
        final i = next++;
        if (i >= lines.length) return;
        final line = lines[i];
        final q = await _probeOne(line, _brief[line]!);
        if (_disposed) return;
        _patch(q);
      }
    }

    await Future.wait([
      for (var i = 0; i < math.min(concurrency, lines.length); i++) worker(),
    ]);
    _done = true;
    if (!_finished.isCompleted) _finished.complete();
    return _finished.future;
  }

  /// 最多等 [budget]，等不到就先返回（面板照常打开，结论后续流式更新）。
  ///
  /// 调用方用它给"推荐线路"争取一点确定性：通常 1 秒内页面耗时就回来了，
  /// 面板一打开推荐项已经在上面，比"先弹面板再跳一下"体面。
  Future<void> lead([
    Duration budget = const Duration(milliseconds: 1400),
  ]) async {
    unawaited(start());
    if (_done) return;
    await Future.any<void>([
      _finished.future,
      Future<void>.delayed(budget),
    ]);
  }

  void _patch(AnimeLineQuality q) {
    if (_disposed) return;
    value = List<AnimeLineQuality>.unmodifiable([
      for (final old in value) old.line == q.line ? q : old,
    ]);
  }

  Future<AnimeLineQuality> _probeOne(
    String line,
    ({int count, Episode first}) brief,
  ) async {
    final ep = brief.first;
    final headers = animeHeadersFor(ep.url, ruleHeaders, userAgent, referer);

    ({int ms, String body}) page;
    try {
      page = await _io
          .page(ep.url, headers, pageTimeout)
          .timeout(pageTimeout + const Duration(milliseconds: 800));
    } catch (_) {
      // 连分集页都拿不到：未测出。**不标记为坏线路** ——
      // 站点可能在拦非浏览器的请求，这与"播出画面"没有必然关系。
      return AnimeLineQuality(
        line: line,
        count: brief.count,
        state: AnimeLineState.unknown,
      );
    }

    // 页面里是否有能直接用的媒体地址：纯本地正则，不再发请求。
    String mediaUrl = '';
    try {
      final resolver = AnimeVideoResolver();
      final urls = <String>[
        ...resolver.extractPlayerUrls(page.body),
        ...resolver.extractCandidates(page.body, ep.url),
      ];
      for (final u in urls) {
        if (AnimeVideoResolver.isMediaUrl(u) || looksLikeHls(u)) {
          mediaUrl = u;
          break;
        }
      }
    } catch (_) {
      // 解析失败只影响"能不能测到 CDN"，页面耗时仍然有效。
    }

    if (mediaUrl.isEmpty) {
      return AnimeLineQuality(
        line: line,
        count: brief.count,
        state: AnimeLineState.measured,
        pageMs: page.ms,
      );
    }

    try {
      final m = await _io
          .media(mediaUrl, headers, mediaTimeout)
          .timeout(mediaTimeout + const Duration(milliseconds: 800));
      return AnimeLineQuality(
        line: line,
        count: brief.count,
        state: AnimeLineState.measured,
        pageMs: page.ms,
        mediaMs: m.ms,
        hls: m.hls,
      );
    } catch (_) {
      // 媒体测不到（CDN 拦了/要 Cookie）：退回页面档，别当成失败。
      return AnimeLineQuality(
        line: line,
        count: brief.count,
        state: AnimeLineState.measured,
        pageMs: page.ms,
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_finished.isCompleted) _finished.complete();
    super.dispose();
  }
}
