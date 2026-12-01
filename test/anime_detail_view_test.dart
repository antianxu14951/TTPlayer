/// 动漫详情页（Kazumi InfoPage 等价物）的回归测试。
///
/// 守的是这次补上的交互链路：搜索/推荐 → 详情页列出**所有**命中规则的源 →
/// 展开看线路与集数 → 点集才进播放。之前点击直接开播，用户只能看到
/// 第一条命中规则内部的线路，误以为"只有两个源"。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/anime_info.dart';
import 'package:tt_player/core/models/anime_rule.dart';
import 'package:tt_player/core/models/media.dart';
import 'package:tt_player/core/theme/app_theme.dart';
import 'package:tt_player/core/theme/palette.dart';
import 'package:tt_player/ui/anime/anime_detail_view.dart';

AnimeRule _rule(String name) => AnimeRule.fromJson(<String, Object?>{
      'name': name,
      'version': '1.0',
      'baseURL': 'https://example.com/',
      'searchURL': 'https://example.com/search?wd=@keyword',
      'searchList': '//div',
      'searchName': '//a',
      'searchResult': '//a',
      'chapterRoads': '//div',
      'chapterResult': '//a',
    });

List<Episode> _episodes(String line, int n) => <Episode>[
      for (var i = 0; i < n; i++)
        Episode(
          id: '$line:$i',
          mediaId: 'm',
          title: '第${i + 1}集',
          url: 'https://example.com/p/$i',
          index: i,
          line: line,
        ),
    ];

Widget _host(Widget child) => MaterialApp(
      theme: buildAppTheme(paletteById('daylight')).copyWith(
        extensions: [ttColorsFrom(paletteById('daylight'))],
      ),
      home: Scaffold(body: child),
    );

void main() {
  paginationAndLabelTests();
  infoCardTests();

  testWidgets('详情页列出所有源，并显示每条的集数', (tester) async {
    final a = AnimeSourceEntry(rule: _rule('站点A'), name: '名侦探柯南', sourceId: 'a')
      ..episodes = _episodes('线路1', 12);
    final b = AnimeSourceEntry(rule: _rule('站点B'), name: '名侦探柯南 ', sourceId: 'b')
      ..episodes = _episodes('默认', 6);
    final c = AnimeSourceEntry(rule: _rule('站点C'), name: '名侦探柯南　', sourceId: 'c')
      ..error = '分集解析失败';

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [a, b, c],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));

    expect(find.text('站点A'), findsOneWidget);
    expect(find.text('站点B'), findsOneWidget);
    expect(find.text('站点C'), findsOneWidget);
    expect(find.text('12 集'), findsOneWidget);
    expect(find.text('6 集'), findsOneWidget);
    expect(find.text('暂不可用'), findsOneWidget);
    // 三个源都在，不是"只能看到 2 个"。
    expect(find.byType(InkWell), findsAtLeast(3));
  });

  testWidgets('展开源后显示集数网格，点某一集回调正确索引', (tester) async {
    final entry = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = _episodes('线路1', 5);

    int? played;
    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [entry],
        onLoadEpisodes: (_) async {},
        onPlay: (_, index) => played = index,
        onBack: () {},
      ),
    ));

    // 未展开时看不到剧集。
    expect(find.text('第3集'), findsNothing);
    await tester.tap(find.text('站点A'));
    await tester.pumpAndSettle();
    // 集 chip 显示站点给的剧集名，不是行号 1/2/3。
    expect(find.text('第3集'), findsOneWidget);
    expect(find.text('3'), findsNothing, reason: '不能退回纯数字行号');

    await tester.tap(find.text('第3集'));
    await tester.pumpAndSettle();
    expect(played, 2, reason: '第 3 个格子应对应索引 2');
  });

  testWidgets('多线路源：默认只显示首条线路的集数，切线路换网格', (tester) async {
    final entry = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = <Episode>[
        ..._episodes('线路1', 3),
        ..._episodes('线路2', 4),
      ];

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [entry],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));
    expect(find.text('2 线路 · 最多 4 集'), findsOneWidget);

    await tester.tap(find.text('站点A'));
    await tester.pumpAndSettle();
    expect(find.text('线路1 · 3'), findsOneWidget);
    expect(find.text('线路2 · 4'), findsOneWidget);
    // 首条线路只有 3 集，第 4 个格子不该出现。
    expect(find.text('第4集'), findsNothing);

    await tester.tap(find.text('线路2 · 4'));
    await tester.pumpAndSettle();
    expect(find.text('第4集'), findsOneWidget);
  });

  testWidgets('展开未解析过的源会触发一次加载', (tester) async {
    final entry = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    );
    var loads = 0;
    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [entry],
        onLoadEpisodes: (e) async {
          loads++;
          e.episodes = _episodes('线路1', 2);
        },
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));
    expect(find.text('待解析'), findsOneWidget);
    await tester.tap(find.text('站点A'));
    await tester.pumpAndSettle();
    expect(loads, 1);
    expect(find.text('2 集'), findsOneWidget);
  });
}

/// 【2026-12-02 用户反馈】详情页曾经把"第几集"渲染成 1、2、3…（行号），
/// 用户看过去以为"源就叫 1、2、3、4、5、6"。Kazumi 的剧集列表显示的是
/// 站点给的剧集名，这里守住这个差异。
/// 【2026-12-02 用户反馈】详情页只剩「标题 + 源列表」，封面传进来了却没用，
/// 简介/评分/年份全丢 —— "动漫链路选择界面我之前说要展示动漫信息的，
/// 现在为什么这块内容没有了"。这里守住信息卡必须存在且字段齐全。
void infoCardTests() {
  testWidgets('详情页顶部展示番名/原名/评分/年份/标签/简介', (tester) async {
    final entry = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = _episodes('线路1', 3);

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(
          name: '名侦探柯南',
          altName: '名探偵コナン',
          score: 8.6,
          date: '1996-01-08',
          summary: '高中生侦探工藤新一被灌下毒药后身体缩小，化名江户川柯南。',
          tags: ['推理', '悬疑'],
        ),
        sources: [entry],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));

    expect(find.text('番剧详情'), findsOneWidget);
    expect(find.text('名侦探柯南'), findsOneWidget);
    expect(find.text('名探偵コナン'), findsOneWidget);
    expect(find.text('8.6'), findsOneWidget);
    expect(find.text('1996'), findsOneWidget);
    expect(find.text('推理'), findsOneWidget);
    expect(find.text('悬疑'), findsOneWidget);
    expect(find.textContaining('高中生侦探工藤新一'), findsOneWidget);
    // 源统计挪到「可用来源」标题旁，不能因为加信息卡而丢掉。
    expect(find.text('可用来源'), findsOneWidget);
    expect(find.text('3 集'), findsOneWidget);
  });

  testWidgets('长简介默认折叠，点「展开简介」后可收起', (tester) async {
    final long = '江户川柯南' * 60; // 远超 3 行
    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: AnimeInfo(name: '名侦探柯南', summary: long),
        sources: const <AnimeSourceEntry>[],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));

    expect(find.text('展开简介'), findsOneWidget);
    await tester.tap(find.text('展开简介'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
  });

  testWidgets('没有简介/评分时不显示对应区块，不留空档', (tester) async {
    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '无名番'),
        sources: const <AnimeSourceEntry>[],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));
    expect(find.text('无名番'), findsOneWidget);
    expect(find.text('展开简介'), findsNothing);
    // 搜索已结束且没有源：给出明确空态，而不是一片空白。
    expect(find.text('没有找到可用的来源'), findsOneWidget);
  });

  /// 【2026-12-02】内置规则里能出片的站是少数（13 个命中里通常只有 1~2 个），
  /// 预检到能直接取到媒体地址的源必须显式标「可播」，否则用户只能一个个试。
  testWidgets('预检可播的源在集数前标「可播」', (tester) async {
    final playable = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = _episodes('线路1', 12);
    playable.probed = true;
    playable.playable = true;

    final unknown = AnimeSourceEntry(
      rule: _rule('站点B'),
      name: '名侦探柯南',
      sourceId: 'b',
    )..episodes = _episodes('线路1', 6);
    unknown.probed = true; // 预检过但没取到地址：不标记，也不判死

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [playable, unknown],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));

    expect(find.text('可播 · 12 集'), findsOneWidget);
    expect(find.text('6 集'), findsOneWidget, reason: '未取到地址的源仍显示集数');
  });
}

void paginationAndLabelTests() {
  testWidgets('源卡片不再用 1/2/3 当主标识，而是站点名 + 域名', (tester) async {
    final a = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = _episodes('线路1', 3);
    final b = AnimeSourceEntry(
      rule: _rule('站点B'),
      name: '名侦探柯南',
      sourceId: 'b',
    )..episodes = _episodes('线路1', 3);

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [a, b],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));

    // 源名与域名都要露出来，用户才知道"这是哪个站"。
    expect(find.text('站点A'), findsOneWidget);
    expect(find.text('example.com'), findsNWidgets(2));
    // 行号 1、2 不再作为独立文本出现在折叠态。
    expect(find.text('1'), findsNothing);
    expect(find.text('2'), findsNothing);
  });

  testWidgets('上千集只渲染一屏，剩余靠“显示全部”分页', (tester) async {
    final entry = AnimeSourceEntry(
      rule: _rule('站点A'),
      name: '名侦探柯南',
      sourceId: 'a',
    )..episodes = _episodes('线路1', 300);

    await tester.pumpWidget(_host(
      AnimeDetailView(
        info: const AnimeInfo(name: '名侦探柯南'),
        sources: [entry],
        onLoadEpisodes: (_) async {},
        onPlay: (_, _) {},
        onBack: () {},
      ),
    ));
    await tester.tap(find.text('站点A'));
    await tester.pumpAndSettle();

    // 默认 120 集：第 120 集在，第 121 集不在。
    expect(find.text('第120集'), findsOneWidget);
    expect(find.text('第121集'), findsNothing);
    expect(find.text('还有 180 集 · 显示全部'), findsOneWidget);

    final more = find.text('还有 180 集 · 显示全部');
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('第240集'), findsOneWidget);
    expect(find.text('第241集'), findsNothing);
  });
}
