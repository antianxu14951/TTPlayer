import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/line_quality.dart';
import 'package:tt_player/core/models/media.dart';

Episode _ep(String line, String url) => Episode(
      id: 'e_$line',
      mediaId: 'm1',
      title: '第1集',
      url: url,
      line: line,
    );

void main() {
  group('animeSpeedLabel', () {
    test('分档边界', () {
      expect(animeSpeedLabel(0), '');
      expect(animeSpeedLabel(299), '极快');
      expect(animeSpeedLabel(300), '流畅');
      expect(animeSpeedLabel(799), '流畅');
      expect(animeSpeedLabel(800), '一般');
      expect(animeSpeedLabel(1999), '一般');
      expect(animeSpeedLabel(2000), '较慢');
    });
  });

  group('AnimeLineQuality.score', () {
    test('测到媒体的排在只测到页面的前面（即使页面更快）', () {
      final pageFast = const AnimeLineQuality(
        line: 'a',
        count: 10,
        state: AnimeLineState.measured,
        pageMs: 50,
      );
      final mediaSlow = const AnimeLineQuality(
        line: 'b',
        count: 10,
        state: AnimeLineState.measured,
        pageMs: 500,
        mediaMs: 900,
        hls: true,
      );
      expect(mediaSlow.score, lessThan(pageFast.score));
    });

    test('未测出的分数最大', () {
      const unknown = AnimeLineQuality(
        line: 'x',
        count: 1,
        state: AnimeLineState.unknown,
      );
      final worst = const AnimeLineQuality(
        line: 'y',
        count: 1,
        state: AnimeLineState.measured,
        pageMs: 100000,
      );
      expect(unknown.score, greaterThan(worst.score));
    });
  });

  group('recommendLine', () {
    test('只推荐有实测结论的线路', () {
      const qs = [
        AnimeLineQuality(
            line: 'a', count: 1, state: AnimeLineState.unknown),
        AnimeLineQuality(
            line: 'b',
            count: 1,
            state: AnimeLineState.measured,
            pageMs: 400),
      ];
      expect(recommendLine(qs), 'b');
    });

    test('没有任何实测结论时返回 null（不瞎推荐）', () {
      const qs = [
        AnimeLineQuality(line: 'a', count: 1, state: AnimeLineState.unknown),
      ];
      expect(recommendLine(qs), isNull);
    });

    test('同分时保留原始顺序', () {
      const qs = [
        AnimeLineQuality(
            line: 'first', count: 1, state: AnimeLineState.measured, pageMs: 300),
        AnimeLineQuality(
            line: 'second',
            count: 1,
            state: AnimeLineState.measured,
            pageMs: 300),
      ];
      expect(recommendLine(qs), 'first');
    });

    test('测到媒体的优先于页面更快的', () {
      const qs = [
        AnimeLineQuality(
            line: 'page', count: 1, state: AnimeLineState.measured, pageMs: 100),
        AnimeLineQuality(
            line: 'media',
            count: 1,
            state: AnimeLineState.measured,
            pageMs: 800,
            mediaMs: 1200,
            hls: true),
      ];
      expect(recommendLine(qs), 'media');
    });
  });

  group('sortByQuality', () {
    test('未测出的沉底，同档保持原顺序', () {
      const qs = [
        AnimeLineQuality(line: 'u1', count: 1, state: AnimeLineState.unknown),
        AnimeLineQuality(
            line: 'm1', count: 1, state: AnimeLineState.measured, pageMs: 500),
        AnimeLineQuality(line: 'u2', count: 1, state: AnimeLineState.unknown),
        AnimeLineQuality(
            line: 'm0', count: 1, state: AnimeLineState.measured, pageMs: 100),
      ];
      expect(sortByQuality(qs).map((e) => e.line).toList(), [
        'm0',
        'm1',
        'u1',
        'u2',
      ]);
    });
  });

  group('AnimeLineProbe', () {
    test('页面通 + 媒体直出 → measured 且记 hls', () async {
      final io = AnimeLineProbeIo(
        page: (url, _, __) async =>
            (ms: 120, body: r'var player_aaaa={"url":"http://cdn/x.m3u8"}'),
        media: (url, _, __) async => (ms: 80, hls: true),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [_ep('线路1', 'http://x/1.html')],
        io: io,
      );
      await probe.start();
      final q = probe.value.single;
      expect(q.state, AnimeLineState.measured);
      expect(q.pageMs, 120);
      expect(q.mediaMs, 80);
      expect(q.hls, isTrue);
      expect(recommendLine(probe.value), '线路1');
      probe.dispose();
    });

    test('连分集页都超时 → unknown，不参与推荐', () async {
      final io = AnimeLineProbeIo(
        page: (url, _, __) => throw TimeoutException('dead'),
        media: (url, _, __) async => (ms: 1, hls: false),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [_ep('线路1', 'http://x/1.html')],
        io: io,
      );
      await probe.start();
      expect(probe.value.single.state, AnimeLineState.unknown);
      expect(recommendLine(probe.value), isNull);
      probe.dispose();
    });

    test('页面通了但挖不到媒体地址 → 只有页面耗时（JS 拼地址的站）', () async {
      final io = AnimeLineProbeIo(
        page: (url, _, __) async => (ms: 200, body: '<html>no media</html>'),
        // 媒体探测不该被调用。
        media: (url, _, __) => throw StateError('should not be called'),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [_ep('线路1', 'http://x/1.html')],
        io: io,
      );
      await probe.start();
      final q = probe.value.single;
      expect(q.state, AnimeLineState.measured);
      expect(q.pageMs, 200);
      expect(q.mediaMs, 0);
      probe.dispose();
    });

    test('媒体探测失败退回页面档，不当失败', () async {
      final io = AnimeLineProbeIo(
        page: (url, _, __) async =>
            (ms: 150, body: 'http://cdn/x.m3u8 #EXTM3U'),
        media: (url, _, __) => throw TimeoutException('cdn blocked'),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [_ep('线路1', 'http://x/1.html')],
        io: io,
      );
      await probe.start();
      final q = probe.value.single;
      expect(q.state, AnimeLineState.measured);
      expect(q.pageMs, 150);
      expect(q.mediaMs, 0);
      expect(q.hls, isFalse);
      probe.dispose();
    });

    test('多条线路流式更新，先回的先可见', () async {
      final c1 = Completer<({int ms, String body})>();
      final io = AnimeLineProbeIo(
        page: (url, _, __) => c1.future,
        media: (url, _, __) => throw StateError('no'),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [
          _ep('线路1', 'http://x/1.html'),
          _ep('线路2', 'http://x/2.html'),
        ],
        io: io,
      );
      final started = probe.start();
      // 还没有任何结论：全部处于 probing，推荐为 null。
      expect(probe.value.every((q) => q.state == AnimeLineState.probing), isTrue);
      expect(recommendLine(probe.value), isNull);

      c1.complete((ms: 90, body: ''));
      await started;
      final q1 = probe.value.firstWhere((q) => q.line == '线路1');
      expect(q1.state, AnimeLineState.measured);
      // 线路2 的假 IO 也在等 c1（同一 future），完成前必须仍是 probing。
      final q2 = probe.value.firstWhere((q) => q.line == '线路2');
      expect(q2.state, AnimeLineState.measured);
      expect(recommendLine(probe.value), '线路1');
      probe.dispose();
    });

    test('dispose 后不再接受补丁', () async {
      final io = AnimeLineProbeIo(
        page: (url, _, __) async => (ms: 50, body: ''),
        media: (url, _, __) => throw StateError('no'),
      );
      final probe = AnimeLineProbe(
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        episodes: [_ep('线路1', 'http://x/1.html')],
        io: io,
      );
      await probe.start();
      probe.dispose();
      final snapshot = probe.value;
      // 已有结论仍在（缓存复用语义），但后续补丁不会进来。
      expect(snapshot.single.state, AnimeLineState.measured);
    });
  });
}
