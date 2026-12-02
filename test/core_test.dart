// 核心逻辑单元测试：版本比较 / CMS 解析 / 分组聚合 / SSRF 校验。
//
// 运行：flutter test
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:tt_player/core/anime/rule_bundle.dart';
import 'package:tt_player/core/anime/rule_config.dart';
import 'package:tt_player/core/anime/rule_engine.dart';
import 'package:tt_player/core/anime/service.dart';
import 'package:tt_player/core/anime/road_logic.dart' show looksLikeHls;
import 'package:tt_player/core/anime/video_resolver.dart';
import 'package:tt_player/core/db/app_database.dart';
import 'package:tt_player/core/video/catalog_cache.dart';
import 'package:tt_player/core/video/cms.dart';
import 'package:tt_player/core/video/grouping.dart';
import 'package:tt_player/core/video/service.dart';
import 'package:tt_player/core/models/anime_rule.dart';
import 'package:tt_player/core/models/media.dart';

void main() {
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

  group('视频目录缓存与分类', () {
    test('序列化往返保留 category 字段', () {
      final item = MediaItem(
        id: 'src:1',
        kind: MediaKind.video,
        title: '测试影片',
        source: 'src',
        category: '动作片',
        year: '2024',
        rawId: '1',
      );
      final entry = VideoCatalogEntry(
        key: 'latest',
        items: [item],
        updatedAt: DateTime.now().millisecondsSinceEpoch / 1000.0,
      );
      final restored = VideoCatalogEntry.decode(entry.encode());
      expect(restored.key, 'latest');
      expect(restored.items, hasLength(1));
      expect(restored.items.first.category, '动作片');
      expect(restored.items.first.rawId, '1');
      expect(restored.isToday(), isTrue);
    });

    test('跨天缓存判定为过期', () {
      final old = DateTime.now().subtract(const Duration(days: 2));
      final entry = VideoCatalogEntry(
        key: 'latest',
        items: const [],
        updatedAt: old.millisecondsSinceEpoch / 1000.0,
      );
      expect(entry.isToday(), isFalse);
      expect(VideoCatalogEntry.decode(entry.encode()).isToday(), isFalse);
    });

    test('分类直接取数据 category 字段，不做人为映射', () {
      const catalog = VideoCatalog(items: [
        MediaItem(
            id: 'a', kind: MediaKind.video, title: 'A', source: 's1', category: '泰国剧'),
        MediaItem(
            id: 'b', kind: MediaKind.video, title: 'B', source: 's1', category: '动作片'),
        MediaItem(
            id: 'c', kind: MediaKind.video, title: 'C', source: 's1', category: '泰国剧'),
      ]);
      final cats = catalog.categories();
      expect(cats, hasLength(2));
      expect(cats.first.key, '泰国剧');
      expect(cats.first.count, 2);
      expect(catalog.itemsOf('动作片'), hasLength(1));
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

  group('动漫 RuleEngine', () {
    test('XPath 五选择器搜索 + 多线路分集', () async {
      final rule = AnimeRule(
        name: 'xpath-site',
        baseURL: 'https://site.example',
        searchURL: 'https://site.example/search?wd=@keyword',
        searchList: '//div[@class="item"]',
        searchName: './/h3/a',
        searchResult: './/h3/a/@href',
        chapterRoads: '//div[@class="roads"]/ul',
        chapterResult: './/li/a',
      );
      final engine = AnimeRuleEngine(
        executor: _FakeExecutor([
          '<div class="item"><h3><a href="/detail/1">番剧A</a></h3></div>'
          '<div class="item"><h3><a href="/detail/2">番剧B</a></h3></div>',
          '<div class="roads">'
          '<ul><li><a href="/play/1-1">第1集</a></li></ul>'
          '<ul><li><a href="/play/2-1">线路二第1集</a></li></ul>'
          '</div>',
        ]),
      );
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final search = await engine.search(cfg, '番剧');
      expect(search.items.map((e) => e.name), ['番剧A', '番剧B']);
      expect(search.items.first.src, 'https://site.example/detail/1');

      final chapters = await engine.queryChapters(cfg, search.items.first.src);
      expect(chapters.roads, hasLength(2));
      expect(chapters.roads.first.names, ['第1集']);
      expect(chapters.roads.first.urls, ['https://site.example/play/1-1']);
    });

    test('API 模式：模板渲染 + sourceTemplate + nested 分集', () async {
      final rule = AnimeRule(
        name: 'api-site',
        baseURL: 'https://api.example',
        searchURL: '',
        searchList: '',
        searchName: '',
        searchResult: '',
        chapterResult: '',
        searchMode: 'api',
        chapterMode: 'api',
        searchApiConfig: {
          'request': {
            'method': 'POST',
            'url': 'https://api.example/search',
            'bodyType': 'form',
            'body': {'kw': '@keyword'},
          },
          'listPath': r'$.data[*]',
          'namePath': r'$.title',
          'sourcePath': r'$.id',
          'sourceTemplate': 'https://site.example/v/@source',
        },
        chapterApiConfig: {
          'request': {'url': 'https://api.example/episodes/@source'},
          'format': 'nested',
          'roadsPath': r'$.data[*]',
          'roadNamePath': r'$.name',
          'episodesPath': r'$.list[*]',
          'episodeNamePath': r'$.title',
          'episodeUrlPath': r'$.url',
        },
      );
      final executor = _FakeExecutor([
        '{"data":[{"title":"番剧C","id":"42"}]}',
        '{"data":[{"name":"线路A","list":[{"title":"第1集","url":"/m3u8/1.m3u8"}]},'
        '{"name":"线路B","list":[{"title":"第1集","url":"/m3u8/2.m3u8"}]}]}',
      ]);
      final engine = AnimeRuleEngine(executor: executor);
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final search = await engine.search(cfg, '番剧C');
      expect(search.items.single.src, 'https://site.example/v/42');
      final chapters = await engine.queryChapters(cfg, '42');
      expect(chapters.roads.map((e) => e.name), ['线路A', '线路B']);
      expect(chapters.roads.last.urls, ['https://api.example/m3u8/2.m3u8']);
    });
  });

  group('KazumiRules 内置规则', () {
    test('解析全部规则、区分官方弃用状态', () {
      final text =
          File('sources/anime/kazumi_rules.json').readAsStringSync();
      final rules = KazumiRuleBundle.parse(text);
      expect(rules, hasLength(86));
      expect(rules.where((r) => r.enabled).length, 18);
      final age = rules.firstWhere((r) => r.name == 'AGE');
      expect(age.enabled, isTrue);
      expect(age.origin, 'kazumi');
      expect(age.searchURL, contains('agedm.io'));
      expect(rules.firstWhere((r) => r.name == '233dm').enabled, isFalse);
      final xfdmnext = rules.firstWhere((r) => r.name == 'xfdmnext');
      expect((xfdmnext.searchApiConfig['request'] as Map)['method'], 'POST');
    });

    test('兼容单条规则文件与 rules 包裹结构', () {
      final single = KazumiRuleBundle.parse(
          '{"name":"demo","api":"4","searchURL":"https://d.example/s?wd=@keyword",'
          '"searchList":"//div","searchName":"//a","searchResult":"//a","deprecated":false}');
      expect(single, hasLength(1));
      expect(single.single.name, 'demo');
      expect(single.single.enabled, isTrue);

      final wrapped = KazumiRuleBundle.parse(
          '{"rules":[{"name":"w1","searchURL":"https://w.example/s",'
          '"searchList":"//div","searchName":"//a","searchResult":"//a","deprecated":true}]}');
      expect(wrapped, hasLength(1));
      expect(wrapped.single.enabled, isFalse);
    });

    test('导入清理残缺规则，重同步保留用户停用状态', () async {
      final dir = Directory.systemTemp.createTempSync('tt_anime_rules_');
      try {
        Directory('${dir.path}/media').createSync(recursive: true);
        await AppDatabase.initialize(
          dbPath: '${dir.path}/media/musicplayer.db',
        );
        await AppDatabase.instance.upsertAnimeRule(const AnimeRule(
          name: '233dm',
          api: '2',
          searchURL: '',
          searchList: '',
          searchName: '',
          searchResult: '',
          chapterResult: '',
        ));
        final text =
            File('sources/anime/kazumi_rules.json').readAsStringSync();
        final first = await KazumiRuleBundle.sync(text);
        expect(first.cleaned, 1);
        expect(first.total, 86);
        final rules = await AppDatabase.instance.loadAnimeRules();
        expect(rules.length, 86);
        expect(rules.where((r) => r.enabled).length, 18);

        final age = rules.firstWhere((r) => r.name == 'AGE');
        await AppDatabase.instance
            .upsertAnimeRule(age.copyWith(enabled: false));
        await KazumiRuleBundle.sync(text);
        final again = await AppDatabase.instance.loadAnimeRules();
        expect(
          again.firstWhere((r) => r.name == 'AGE').enabled,
          isFalse,
        );
      } finally {
        await AppDatabase.instance.close();
        dir.deleteSync(recursive: true);
      }
    });

    test('API 分集规则保留原始 id，episodePage.query 拼进 URL', () async {
      final rule = AnimeRule(
        name: 'api-id',
        baseURL: 'https://site.example/',
        searchMode: 'api',
        chapterMode: 'api',
        searchURL: '',
        searchList: '',
        searchName: '',
        searchResult: '',
        chapterResult: '',
        searchApiConfig: {
          'request': {
            'url': 'https://api.example/search',
            'query': {'wd': '@keyword'},
          },
          'listPath': r'$.list[*]',
          'namePath': r'$.name',
          'sourcePath': r'$.id',
        },
        chapterApiConfig: {
          'request': {'url': 'https://api.example/detail/@source'},
          'format': 'delimited',
          'roadNamesPath': r'$.name',
          'roadEpisodesPath': r'$.eps',
          'roadSeparator': r'$$$',
          'episodeSeparator': '#',
          'fieldSeparator': r'$',
          'episodePage': {
            'url': 'https://site.example/play',
            'query': {'key': '0', 'url': '@episodeUrl'},
          },
        },
      );
      final executor = _FakeExecutor([
        r'{"list":[{"name":"番剧","id":"123"}]}',
        r'{"name":"线路A","eps":"第1集$https://cdn.example/1.m3u8"}',
      ]);
      final engine = AnimeRuleEngine(executor: executor);
      final cfg = RuleExecutionConfig.fromAnimeRule(rule);
      final search = await engine.search(cfg, '番剧');
      expect(search.items.single.src, '123');
      final chapters = await engine.queryChapters(cfg, '123');
      expect(chapters.roads.single.urls.single,
          'https://site.example/play?key=0&url=https%3A%2F%2Fcdn.example%2F1.m3u8');
    });
  });

  group('动漫观看历史与 Bangumi 缓存', () {
    test('AnimeHistoryEntry 进度百分比与边界截断', () {
      final e = AnimeHistoryEntry(
        name: '葬送的芙莉莲',
        ruleName: 'AGE',
        sourceId: '/subject/1',
        episodeId: 'anime_x:0:2',
        episodeTitle: '第3集',
        episodeIndex: 2,
        positionMs: 600000,
        durationMs: 1400000,
      );
      expect(e.progress, closeTo(42.857, 0.1));

      final noDuration = AnimeHistoryEntry(
        name: 'a', ruleName: 'b', sourceId: 'c',
        positionMs: 100, durationMs: 0,
      );
      expect(noDuration.progress, 0);

      final overflow = AnimeHistoryEntry(
        name: 'a', ruleName: 'b', sourceId: 'c',
        positionMs: 200, durationMs: 100,
      );
      expect(overflow.progress, 100);
    });

    test('BangumiCache 写入读取与删除', () async {
      final dir = Directory.systemTemp.createTempSync('tt_bangumi_cache_');
      try {
        Directory('${dir.path}/media').createSync(recursive: true);
        await AppDatabase.initialize(
          dbPath: '${dir.path}/media/musicplayer.db',
        );
        const items = [
          BangumiItem(
            name: 'Frieren', nameCn: '葬送的芙莉莲',
            weekday: 5, cover: 'https://img.example/a.jpg', score: 9.6,
          ),
        ];
        await BangumiCache.save('anime_recommend', items);
        final loaded = await BangumiCache.load('anime_recommend');
        expect(loaded, isNotNull);
        expect(loaded!.$1.single.nameCn, '葬送的芙莉莲');
        expect(loaded.$1.single.weekday, 5);
        expect(BangumiCache.isToday(loaded.$2), isTrue);

        await BangumiCache.delete('anime_recommend');
        expect(await BangumiCache.load('anime_recommend'), isNull);
      } finally {
        await AppDatabase.instance.close();
        dir.deleteSync(recursive: true);
      }
    });

    test('RecommendEntry 缓存往返：Bangumi 条目与规则命中重建', () async {
      final dir = Directory.systemTemp.createTempSync('tt_recommend_cache_');
      try {
        Directory('${dir.path}/media').createSync(recursive: true);
        await AppDatabase.initialize(
          dbPath: '${dir.path}/media/musicplayer.db',
        );
        final rule = AnimeRule(
          name: 'AGE动漫', searchURL: 'https://example.com/s=@keyword',
          searchList: '//div', searchName: '//text()', searchResult: '//a',
          chapterResult: '//a',
        );
        final entries = [
          // Bangumi 来源：无 hit、有封面评分。
          RecommendEntry(
            name: '葬送的芙莉莲', altName: 'Frieren',
            cover: 'https://img.example/a.jpg', score: 9.6, weekday: 5,
          ),
          // 规则来源：hit 序列化成 rule_name + source_id。
          RecommendEntry(
            name: '咒术回战',
            hit: AnimeHit(rule, '咒术回战', '/search/123'),
            ruleName: 'AGE动漫',
          ),
        ];
        await saveRecommendEntries('anime_recommend_test', entries);

        final loaded = await loadRecommendEntries(
          'anime_recommend_test',
          {'AGE动漫': rule},
        );
        expect(loaded, isNotNull);
        expect(loaded!.$1.length, 2);
        // Bangumi 条目原样恢复。
        expect(loaded.$1.first.name, '葬送的芙莉莲');
        expect(loaded.$1.first.cover, 'https://img.example/a.jpg');
        expect(loaded.$1.first.hit, isNull);
        // 规则命中被重建为可直接观看的 AnimeHit。
        final ruleHit = loaded.$1.last;
        expect(ruleHit.fromRule, isTrue);
        expect(ruleHit.hit, isNotNull);
        expect(ruleHit.hit!.sourceId, '/search/123');
        expect(ruleHit.hit!.rule.name, 'AGE动漫');

        // 规则不存在时降级为按名聚合搜索（hit 为空但不丢条目）。
        final degraded = await loadRecommendEntries(
          'anime_recommend_test',
          {},
        );
        expect(degraded!.$1.last.hit, isNull);
        expect(degraded.$1.last.name, '咒术回战');
      } finally {
        await AppDatabase.instance.close();
        dir.deleteSync(recursive: true);
      }
    });
  });

  group('动漫播放地址解析', () {
    test('从页面提取 m3u8 并带 Referer', () async {
      final resolver = AnimeVideoResolver(
        fetchText: (url, headers, timeout) async =>
            '<html><video src="https://cdn.example/v/play.m3u8"></video></html>',
      );
      final result = await resolver.resolve('https://site.example/play/1');
      expect(result.url, 'https://cdn.example/v/play.m3u8');
      expect(result.headers['Referer'], 'https://site.example/');
      expect(result.fromPage, isTrue);
    });

    test('媒体直链不请求页面', () async {
      var called = false;
      final resolver = AnimeVideoResolver(
        fetchText: (url, headers, timeout) async {
          called = true;
          return '';
        },
      );
      final result = await resolver.resolve('https://cdn.example/a.m3u8');
      expect(result.url, 'https://cdn.example/a.m3u8');
      expect(called, isFalse);
    });

    test('动态拼接的媒体地址原样保留，不被二次归一化破坏', () async {
      final resolver = AnimeVideoResolver(
        fetchText: (url, headers, timeout) async =>
            '<html><script>var u="https://cdn.example/hls/index.m3u8'
            '?sign=abc&t=1700000000";</script></html>',
      );
      final result = await resolver.resolve('https://site.example/play/1');
      expect(result.url.startsWith('https://cdn.example/hls/index.m3u8?'),
          isTrue);
      expect(result.url, contains('sign=abc'));
    });

    test('候选地址包含 iframe 内层播放页', () async {
      final candidates = StringBuffer();
      final resolver = AnimeVideoResolver(
        fetchText: (url, headers, timeout) async {
          candidates.write(url);
          return url == 'https://site.example/play/1'
              ? '<iframe src="https://player.example/ec.php?id=1"></iframe>'
              : '<script>var u="https://cdn.example/v.m3u8";</script>';
        },
      );
      final result = await resolver.resolve('https://site.example/play/1');
      expect(result.url, contains('https://cdn.example/v.m3u8'));
      expect(candidates.toString(), contains('player.example/ec.php'));
    });

    test('URL 归一化', () {
      expect(
        normalizeAnimeUrl('https://site.example/base/', '/play/1'),
        'https://site.example/play/1',
      );
    });

    test('多个候选源都带标签且不重复', () async {
      final sources = await httpAnimePlaySources(
        'https://site.example/play/1',
        ruleHeaders: const {},
        userAgent: '',
        referer: '',
        timeout: const Duration(seconds: 2),
        fetchText: (url, headers, timeout) async =>
            '<video src="https://cdn.example/a.m3u8"></video>'
            '<source src="https://cdn.example/a.m3u8">'
            '<source src="https://cdn.example/b.mp4">',
      );
      expect(sources.length, 2);
      expect(sources.first.kind, kAnimePlayHttp);
      expect(sources.first.url, startsWith('https://cdn.example/a.m3u8'));
      expect(sources.first.headers['User-Agent'], isNotEmpty);
      // 同一 URL 只出现一次（去重按 url，不按标签）。
      expect(sources.map((s) => s.url).toSet().length, sources.length);
      // 标签从 1 起编号，便于用户说"播第 2 个"。
      expect(sources.map((s) => s.label).join('|'), contains('网页提取 1'));
    });

    test('HLS 标记随源一路带到播放层（Kazumi 的 VideoSourceFormat 等价物）', () {
      // 嗅探给的结论是权威：原生按响应体 `#EXTM3U` 判定，不看扩展名。
      // 播放层据此设 demuxer-lavf-format=hls，否则无扩展名的 m3u8 打不开。
      const sniffed = AnimePlaySource(
        url: 'https://cdn.example/proxy?token=abc',
        headers: <String, String>{},
        kind: kAnimePlayWebviewMedia,
        label: '动态嗅探',
        isHls: true,
      );
      expect(sniffed.isHls, isTrue);
      // 转成播放指令时不能把结论丢掉。
      expect(sniffed.toResolved().isHls, isTrue);

      const plain = AnimePlaySource(
        url: 'https://cdn.example/movie.mp4',
        headers: <String, String>{},
        kind: kAnimePlayHttp,
        label: '网页提取 1',
      );
      expect(plain.toResolved().isHls, isFalse);
    });

    test('地址形状兜底判 HLS：带 query 的 m3u8 也要认得', () {
      expect(looksLikeHls('https://a.example/x.m3u8?sign=1&t=2'), isTrue);
      expect(looksLikeHls('https://a.example/hls/index'), isFalse);
      expect(looksLikeHls('https://a.example/v.mp4'), isFalse);
    });

    test('广告与统计脚本不进候选源', () async {
      final sources = await httpAnimePlaySources(
        'https://site.example/play/1',
        fetchText: (url, headers, timeout) async =>
            '<script src="https://cdn.example/analytics.js"></script>'
            '<img src="https://ad.example/banner.jpg">'
            '<video src="https://cdn.example/real.m3u8"></video>',
      );
      expect(sources.length, 1);
      expect(sources.single.url, contains('real.m3u8'));
    });
  });

  group('搜索历史', () {
    test('记录 → 去重置顶 → 裁剪 → 删除 → 清空，scope 互不干扰', () async {
      final dir = Directory.systemTemp.createTempSync('tt_search_history_');
      try {
        Directory('${dir.path}/media').createSync(recursive: true);
        await AppDatabase.initialize(
          dbPath: '${dir.path}/media/musicplayer.db',
        );
        final db = AppDatabase.instance;
        for (final kw in ['柯南', '芙莉莲', '咒术回战']) {
          await db.addSearchHistory('anime', kw);
        }
        // 新的在前。
        expect(await db.searchHistory('anime'),
            ['咒术回战', '芙莉莲', '柯南']);

        // 重复关键词刷新时间戳 → 置顶，不产生重复条目。
        await db.addSearchHistory('anime', '柯南');
        expect(await db.searchHistory('anime'),
            ['柯南', '咒术回战', '芙莉莲']);

        // 裁剪：keep=2 只留最近两条。
        await db.addSearchHistory('anime', '进击的巨人', keep: 2);
        expect(await db.searchHistory('anime'), ['进击的巨人', '柯南']);

        // scope 隔离：video 写入不影响 anime 列表。
        await db.addSearchHistory('video', '狂飙');
        expect(await db.searchHistory('video'), ['狂飙']);
        expect(await db.searchHistory('anime'), ['进击的巨人', '柯南']);

        // 删除单条 / 清空。
        await db.removeSearchHistory('anime', '柯南');
        expect(await db.searchHistory('anime'), ['进击的巨人']);
        await db.clearSearchHistory('video');
        expect(await db.searchHistory('video'), isEmpty);

        // 空白关键词与全空白不落库。
        await db.addSearchHistory('anime', '   ');
        expect(await db.searchHistory('anime'), ['进击的巨人']);
      } finally {
        await AppDatabase.instance.close();
        dir.deleteSync(recursive: true);
      }
    });

    test('Python 旧版遗留表（无 scope 列）在打开时被删旧重建', () async {
      final dir = Directory.systemTemp.createTempSync('tt_search_hist_mig_');
      final dbPath = '${dir.path}/media/musicplayer.db';
      try {
        Directory('${dir.path}/media').createSync(recursive: true);
        // 手工造一个 Python 旧版形状的同名表。
        final raw = await databaseFactory.openDatabase(dbPath);
        await raw.execute('CREATE TABLE search_history ('
            'kind TEXT NOT NULL, keyword TEXT NOT NULL, '
            'searched_at REAL NOT NULL DEFAULT 0, '
            'PRIMARY KEY (kind, keyword))');
        await raw.execute(
            "INSERT INTO search_history VALUES ('agg', '旧版记录', 1)");
        await raw.close();

        await AppDatabase.initialize(dbPath: dbPath);
        // 旧形状表已被删掉重建，写入读取全部正常。
        await AppDatabase.instance.addSearchHistory('anime', '芙莉莲');
        expect(await AppDatabase.instance.searchHistory('anime'), ['芙莉莲']);
      } finally {
        await AppDatabase.instance.close();
      }
      // 旧版遗留行不迁移（一次性数据）；新表结构含 scope 列。
      final check = await databaseFactory.openDatabase(dbPath,
          options: OpenDatabaseOptions(readOnly: true));
      try {
        final cols = await check.rawQuery('PRAGMA table_info(search_history)');
        expect(cols.map((c) => c['name']).toList(), contains('scope'));
        final rows = await check.rawQuery('SELECT * FROM search_history');
        expect(rows.map((r) => r['keyword']).toList(), ['芙莉莲']);
      } finally {
        await check.close();
        dir.deleteSync(recursive: true);
      }
    });
  });
}

class _FakeExecutor implements AnimeRequestExecutor {
  _FakeExecutor(this.responses);

  final List<String> responses;
  int _index = 0;

  @override
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    CancelToken? cancelToken,
  }) async {
    return responses[_index++];
  }
}
