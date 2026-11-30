// 核心逻辑单元测试：版本比较 / CMS 解析 / 分组聚合 / SSRF 校验。
//
// 运行：flutter test
import 'package:flutter_test/flutter_test.dart';

import 'package:tt_player/core/anime/strategy.dart';
import 'package:tt_player/core/update/update_checker.dart';
import 'package:tt_player/core/video/cms.dart';
import 'package:tt_player/core/video/grouping.dart';
import 'package:tt_player/core/models/media.dart';

void main() {
  group('UpdateChecker 语义化版本', () {
    test('patch 递增判定为新版本', () {
      expect(UpdateChecker.isNewer('1.0.0', '1.0.1'), isTrue);
    });
    test('相同版本不提示', () {
      expect(UpdateChecker.isNewer('2.3.0', '2.3.0'), isFalse);
    });
    test('主版本比较', () {
      expect(UpdateChecker.isNewer('2.3.0', '3.0.0'), isTrue);
      expect(UpdateChecker.isNewer('3.0.0', '2.9.9'), isFalse);
    });
  });

  group('Apple CMS 解析', () {
    test('搜索结果解析 + 成人过滤', () {
      final payload = {
        'list': [
          {
            'vod_id': 123,
            'vod_name': '庆余年 第二季',
            'vod_year': '2024',
            'vod_remarks': '更新至32集',
            'vod_play_url': '线路1\$第01集\$https://cdn.example.com/1.m3u8#第02集\$https://cdn.example.com/2.m3u8',
            'vod_play_from': '线路1',
          },
          {'vod_id': 9, 'vod_name': '成人伦理片', 'vod_play_url': ''},
        ],
        'pagecount': 3,
      };
      final items =
          parseSearchList(payload, 'src1', filterAdult: true, query: '庆余年');
      expect(items, hasLength(1));
      expect(items.first.title, '庆余年 第二季');
      expect(items.first.rawId, '123');
      expect(parsePagecount(payload), 3);
    });

    test('text/html 交付的 JSON 字符串也能解析（dio 不自动解码）', () {
      // 采集站常返回 Content-Type: text/html，dio 会以 String 交付，
      // decodeCmsPayload 必须兜底解码，否则所有源都搜不到内容。
      const raw =
          '{"list":[{"vod_id":7,"vod_name":"庆余年","vod_year":"2019",'
          '"vod_remarks":"完结","vod_play_url":"线路1\$第01集\$https://c.example.com/a.m3u8",'
          '"vod_play_from":"线路1"}],"pagecount":1}';
      final items = parseSearchList(
        raw, 'src1', filterAdult: true, query: '庆余年');
      expect(items, hasLength(1));
      expect(items.first.rawId, '7');
      // 详情接口同样适用。
      final detail = parseDetail(raw, 'src1');
      expect(detail, isNotNull);
      expect(detail!.$1.rawId, '7');
      expect(parsePagecount(raw), 1);
      // 坏字符串不抛异常，返回空。
      expect(parseSearchList('not-json', 'src1'), isEmpty);
      expect(parseDetail('not-json', 'src1'), isNull);
    });

    test('vod_play_url 分集与线路解析', () {
      final (lines, eps) = extractEpisodesFromPlayUrl(
        '第01集\$https://a.com/1.m3u8#第02集\$https://a.com/2.m3u8'
        '\$\$\$第01集\$https://b.com/1.m3u8',
        'src1:123',
        '线路1\$\$\$线路2',
      );
      expect(lines, ['线路1', '线路2']);
      expect(eps, hasLength(3));
      expect(eps.first.title, '第01集');
      expect(eps.first.url, 'https://a.com/1.m3u8');
      expect(eps.first.line, '线路1');
      expect(eps.last.line, '线路2');
    });

    test('pick_best_line 优先 m3u8 线路', () {
      final (_, eps) = extractEpisodesFromPlayUrl(
        '线路A\$第01集\$https://a.com/1.mp4'
        '\$\$\$线路B\$第01集\$https://b.com/1.m3u8',
        'm',
        '线路A\$\$\$线路B',
      );
      final best = pickBestLine(eps);
      expect(best.first.line, '线路B');
    });
  });

  group('跨源分组聚合', () {
    MediaItem item(String source, String title, String year, String remarks) =>
        MediaItem(
          id: '$source:1',
          kind: MediaKind.video,
          title: title,
          source: source,
          year: year,
          remarks: remarks,
        );

    test('同片名同年份归组，集数文案取多数签名', () {
      final groups = aggregateResults([
        item('a', '庆余年', '2024', '全34集'),
        item('b', '庆余年', '2024', '更新至34集'),
        item('c', '庆余年', '2024', '完结'),
      ], keyword: '庆余年');
      expect(groups, hasLength(1));
      expect(groups.first.sourceCount, 3);
      expect(groups.first.remarks, '全34集');
    });

    test('同名不同年各自成组', () {
      final groups = aggregateResults([
        item('a', ' ballon', '2019', ''),
        item('b', ' ballon', '2023', ''),
      ], keyword: 'ballon');
      expect(groups, hasLength(2));
    });

    test('排序模式切换', () {
      final groups = [
        VideoGroup(key: 'a', title: 'A', items: [item('s1', 'A', '2020', '')]),
        VideoGroup(key: 'b', title: 'B', items: [
          item('s1', 'B', '2021', ''),
          item('s2', 'B', '2021', ''),
        ]),
      ];
      final bySources = sortGroups(groups, GroupSort.sources);
      expect(bySources.first.title, 'B');
    });
  });

  group('视频观看历史', () {
    test('进度百分比与影片条目转换', () {
      const e = VideoHistoryEntry(
        mediaId: 'src:42',
        title: '测试影片',
        source: 'src',
        rawId: '42',
        cover: 'https://example.com/c.jpg',
        episodeId: '42:0:3',
        episodeTitle: '第4集',
        positionMs: 30,
        durationMs: 100,
      );
      expect(e.progress, 30.0);
      final item = e.toMediaItem();
      expect(item.id, 'src:42');
      expect(item.source, 'src');
      expect(item.rawId, '42');
      expect(item.kind, MediaKind.video);
    });

    test('无时长时进度为 0，进度超界被截断', () {
      const noDur = VideoHistoryEntry(
        mediaId: 's:1', title: 't', source: 's', rawId: '1',
        positionMs: 999,
      );
      expect(noDur.progress, 0.0);
      const over = VideoHistoryEntry(
        mediaId: 's:2', title: 't', source: 's', rawId: '2',
        positionMs: 200, durationMs: 100,
      );
      expect(over.progress, 100.0);
    });
  });

  group('迷你 XPath / JSONPath', () {
    test('JSONPath 子集', () {
      final data = {
        'list': [
          {'name': 'a', 'url': 'u1'},
          {'name': 'b', 'url': 'u2'},
        ],
      };
      expect(miniJsonPath(data, '\$.list[*].name'), ['a', 'b']);
      expect(miniJsonPathText(data, '\$.list[0].url'), 'u1');
    });
  });
}
