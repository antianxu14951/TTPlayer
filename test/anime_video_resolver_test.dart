import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/video_resolver.dart';
import 'package:tt_player/core/anime/webview_resolver.dart';

/// 媒体地址提取的回归护栏。
///
/// 背景（2026-12-01 真实站点实测，MXdm / dcc3.com）：
/// 采集站把播放地址写在 JS 字符串里，形如
///   `player_aaaa=... "url":"https:\/\/x.vip\/20260116\/4703_ac4395ad\/index.m3u8",...`
/// 旧正则尾部是 `[^\s<>]*`，把收尾的 `',` 一起吃进 URL，抓出
///   `https://x.vip/.../index.m3u8',`
/// 这条地址必然 Failed to open。页面里明明有一条好 m3u8，程序却先把坏地址
/// 交给 mpv 等满 12s + 12s，用户看到的就是"线路加载出来了但播不了"。
/// 只要这一条守住，同类采集站的容错就回来了。
void main() {
  group('媒体地址尾部清洗', () {
    test('剥掉 JS 字符串收尾的 , 和引号', () {
      expect(
        AnimeVideoResolver.stripUrlTail("https://a.com/x/index.m3u8',"),
        'https://a.com/x/index.m3u8',
      );
      expect(
        AnimeVideoResolver.stripUrlTail('https://a.com/x/a.mp4");'),
        'https://a.com/x/a.mp4',
      );
      expect(
        AnimeVideoResolver.stripUrlTail('https://a.com/x/a.m3u8</span>'),
        'https://a.com/x/a.m3u8',
      );
    });

    test('先还原 HTML 实体再剥尾部，查询串不能丢', () {
      expect(
        AnimeVideoResolver.stripUrlTail('https://a.com/a.m3u8?t=1&amp;sign=ab'),
        'https://a.com/a.m3u8?t=1&sign=ab',
      );
    });

    test('正常地址原样返回（含查询串与等号）', () {
      const url = 'https://a.com/a.m3u8?auth_key=1&expire=2';
      expect(AnimeVideoResolver.stripUrlTail(url), url);
    });
  });

  group('extractCandidates 在 maccms 页面上的表现', () {
    test('同一地址被 JS 与裸串各命中一次，去重后只剩一条', () {
      final page = '<script>url:"https://a.com/v/index.m3u8",'
          'x:"https://a.com/v/index.m3u8";</script>';
      final urls = AnimeVideoResolver().extractCandidates(
        page,
        'https://site.com/play/1-1-1.html',
      );
      expect(urls, ['https://a.com/v/index.m3u8']);
    });

    test('尾部带标点时抽出来的必须是干净地址', () {
      final page = '<script>var p={"url":"https://b.com/p/a.m3u8",'
          '"next":"https://b.com/p/b.m3u8");</script>';
      final urls = AnimeVideoResolver().extractCandidates(
        page,
        'https://site.com/play/1-1-1.html',
      );
      expect(urls, contains('https://b.com/p/a.m3u8'));
      for (final u in urls) {
        expect(u.endsWith("'"), isFalse, reason: 'URL 不应以引号结尾: $u');
        expect(u.endsWith(','), isFalse, reason: 'URL 不应以逗号结尾: $u');
        expect(u.endsWith(')'), isFalse, reason: 'URL 不应以括号结尾: $u');
        expect(u, isNot(contains('"'))); // 引号不可能是地址的一部分
      }
    });

    test('没有媒体地址的页面返回空列表，不瞎猜', () {
      final urls = AnimeVideoResolver().extractCandidates(
        '<html><body>没有播放器</body></html>',
        'https://site.com/play/1-1-1.html',
      );
      expect(urls, isEmpty);
    });
  });

  /// 【2026-12-02 真机取证 7sefun】macCMS 的 `player_aaaa` 播放器配置。
  ///
  /// 分集页 239KB HTML 里**一个 `.m3u8` 都没有**，地址在 `player_aaaa.url`，
  /// 且 `encrypt:2` 是「先 URL 编码、再整体 base64」的双重编码：
  ///   `JTY4JTc0…` → base64 → `%68%74%74%70…` → URL decode → 真实地址。
  /// 不处理这个，整站就是"有 1281 集但取不到任何播放地址"。
  group('macCMS player_aaaa 地址解出', () {
    // 真实站点原文（7sefun 名侦探柯南 第1001集）。
    const realEncoded =
        'JTY4JTc0JTc0JTcwJTczJTNBJTJGJTJGJTc3JTc3JTc3JTJFJTZDJTZEJTZEJTMyJTMyJTJF'
        'JTYzJTZGJTZEJTJGJTcwJTZDJTYxJTc5JTJGJTMxJTM0JTMzJTMwJTVGJTMxJTVGJTMxJTJF'
        'JTY4JTc0JTZEJTZD';

    test('encrypt=2：base64 + URL 编码双重解码出真实播放页', () {
      final html = '<script>var player_aaaa={"flag":"play","encrypt":2,'
          '"url":"$realEncoded"}</script>';
      final urls =
          AnimeVideoResolver().extractPlayerUrls(html);
      expect(urls, ['https://www.lmm22.com/play/1430_1_1.html']);
    });

    test('encrypt=0：明文地址原样取出（含查询串）', () {
      final html = '<script>var player_aaaa={"encrypt":0,'
          '"url":"https:\\/\\/cdn.example.com\\/a\\/index.m3u8?sign=1"}'
          '</script>';
      final urls = AnimeVideoResolver().extractPlayerUrls(html);
      expect(urls, ['https://cdn.example.com/a/index.m3u8?sign=1']);
    });

    test('encrypt=1：base64(明文) 也能解', () {
      // base64('https://cdn.example.com/b/index.m3u8')
      const encoded = 'aHR0cHM6Ly9jZG4uZXhhbXBsZS5jb20vYi9pbmRleC5tM3U4';
      final html = '<script>player_bbbb={"encrypt":1,"url":"$encoded"}'
          '</script>';
      final urls = AnimeVideoResolver().extractPlayerUrls(html);
      expect(urls, ['https://cdn.example.com/b/index.m3u8']);
    });

    test('没有 player 配置 / 解不出来时返回空，不乱猜', () {
      expect(
        AnimeVideoResolver().extractPlayerUrls('<html>没有播放器</html>'),
        isEmpty,
      );
      // 自定义 JS 混淆（不是 base64）：宁可放弃，也不能拿垃圾地址去试播。
      final junk = '<script>player_aaaa={"encrypt":2,"url":"@@@@"}</script>';
      expect(AnimeVideoResolver().extractPlayerUrls(junk), isEmpty);
    });

    test('解密出来的广告地址被过滤', () {
      final ad = base64Encode(utf8.encode('https://ad.example.com/banner/x.mp4'));
      final html = '<script>player_aaaa={"encrypt":1,"url":"$ad"}</script>';
      expect(AnimeVideoResolver().extractPlayerUrls(html), isEmpty);
    });
  });

  /// 【2026-12-02 真机取证】嗅探通道把结果整理成候选时的回归护栏。
  ///
  /// 曾经这里有两个 bug，合起来让「原生明明抓到地址」的站点全部表现为
  /// "解析不出播放地址"：
  ///   1. 去重在解包**前后各做一次**，不需要解包的直链第二次必然 false 被丢；
  ///   2. `onSourceLoaded` 把 `hls.min.js` 当媒体，第一条即收工，真地址还没到。
  /// 站点实测：moonci / aafun / DM84 / dalvdm / xfdmnext 全部踩中。
  group('嗅探结果 → 播放源候选', () {
    const headers = <String, String>{'User-Agent': 'UA'};

    test('直接是 m3u8/mp4 的地址必须留下（曾被去重误杀）', () {
      final out = sniffedToPlaySources(const [
        SniffedMedia(url: 'https://p.example.com/a/index.m3u8', isHls: true),
        SniffedMedia(
            url: 'https://p.example.com/b/01.mp4?sign=9d7d&t=1', isHls: false),
      ], headers);
      expect(out.map((e) => e.url), [
        'https://p.example.com/a/index.m3u8',
        'https://p.example.com/b/01.mp4?sign=9d7d&t=1',
      ]);
      expect(out.first.isHls, isTrue);
      expect(out[1].isHls, isFalse);
    });

    test('播放器外壳解包成直链', () {
      final out = sniffedToPlaySources(const [
        SniffedMedia(
          url: 'https://www.bmddm.com/hdst/player/artplayer/index.html'
              '?url=https%3A%2F%2Fcdn.example.com%2Findex.m3u8',
          isHls: false,
        ),
      ], headers);
      expect(out.map((e) => e.url), ['https://cdn.example.com/index.m3u8']);
    });

    test('脚本/样式永远不是媒体，哪怕名字带 hls', () {
      final out = sniffedToPlaySources(const [
        SniffedMedia(
            url: 'https://www.moonci.com/player/assets/js/hls-prefetch.js',
            isHls: false),
        SniffedMedia(
            url: 'https://s4.zstatic.net/ajax/libs/hls.js/1.6.16/hls.min.js',
            isHls: false),
        SniffedMedia(
            url: 'https://p.example.com/a/index.m3u8', isHls: true),
      ], headers);
      expect(out.map((e) => e.url), ['https://p.example.com/a/index.m3u8']);
    });

    test('同一地址重复出现只留一条，解包后撞车的也去重', () {
      final out = sniffedToPlaySources(const [
        SniffedMedia(
            url: 'https://cdn.example.com/a/index.m3u8', isHls: true),
        SniffedMedia(
            url: 'https://cdn.example.com/a/index.m3u8', isHls: true),
        SniffedMedia(
          url: 'https://wrap.example.com/p?url=https%3A%2F%2Fcdn.example.com'
              '%2Fa%2Findex.m3u8',
          isHls: false,
        ),
      ], headers);
      expect(out.map((e) => e.url), ['https://cdn.example.com/a/index.m3u8']);
    });

    test('非 http 协议一律丢弃', () {
      final out = sniffedToPlaySources(const [
        SniffedMedia(url: 'blob:https://a.com/1234', isHls: false),
        SniffedMedia(url: 'data:video/mp4;base64,AAAA', isHls: false),
      ], headers);
      expect(out, isEmpty);
    });
  });
}
