/// 线路选择弹层的回归测试。
///
/// 三个底线：
/// 1. 「单线路也不能自动跳进播放页」—— 这个行为曾经为了"少打扰用户"
///    被短路成直接返回唯一线路，结果点击番剧后没有任何选择环节，
///    用户感觉是程序自己把他推进了播放界面。
/// 2. 「没有测速数据就不给假信号」—— 曾经的"预检"只走纯 HTTP 正则，
///    结论必然全灭，用户以为线路全坏。现在的测速（line_quality.dart）
///    只测网通不通与耗时、不判"能不能播"，且**没测过时界面必须干净**
///    （没有推荐徽章、没有转圈、没有耗时数字）。
/// 3. 「默认选中 = 推荐线路」只出现在有实测结论时，且必须看得见
///    （底部按钮点名线路，不能只在列表里偷偷高亮）。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/line_quality.dart';
import 'package:tt_player/ui/anime/anime_road_sheet.dart';

/// 在一个最小 App 里拿到可用的 BuildContext（弹层需要 Navigator 祖先）。
Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          ctx = context;
          return const Scaffold(body: SizedBox.expand());
        },
      ),
    ),
  );
  return ctx;
}

AnimeLineQuality _q(String line, int pageMs) => AnimeLineQuality(
      line: line,
      count: 12,
      state: AnimeLineState.measured,
      pageMs: pageMs,
    );

void main() {
  testWidgets('只有一条线路时依然弹层，等待用户点击确认', (tester) async {
    final ctx = await _pumpHost(tester);

    String? picked;
    var done = false;
    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一'],
      counts: const <int>[12],
    ).then((v) {
      picked = v;
      done = true;
    });

    await tester.pumpAndSettle();

    // 弹层出现，并且明确告知用户需要点击才能进入播放。
    expect(find.text('选择播放线路'), findsOneWidget);
    expect(
      find.text('该番剧只解析出 1 条播放线路，点击线路进入播放'),
      findsOneWidget,
    );
    expect(find.text('线路一'), findsOneWidget);
    expect(find.text('12 集'), findsOneWidget);

    // 弹层还开着时不能有结果 —— 这就是「必须用户选择」的硬证据。
    expect(done, isFalse);

    await tester.tap(find.text('线路一'));
    await tester.pumpAndSettle();

    expect(done, isTrue);
    expect(picked, '线路一');
    expect(find.text('选择播放线路'), findsNothing);
  });

  testWidgets('多线路：显示全部线路与集数，点哪条返回哪条', (tester) async {
    final ctx = await _pumpHost(tester);

    String? picked;
    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
    ).then((v) => picked = v);

    await tester.pumpAndSettle();
    expect(find.text('线路一'), findsOneWidget);
    expect(find.text('线路二'), findsOneWidget);
    expect(find.text('8 集'), findsOneWidget);

    await tester.tap(find.text('线路二'));
    await tester.pumpAndSettle();
    expect(picked, '线路二');
  });

  testWidgets('无测速数据：不出现推荐徽章 / 转圈 / 耗时，也不预选', (tester) async {
    // 没测过 ≠ 测了没测出。没数据时界面必须干净：任何"推荐/测速中"
    // 都是假信号；任何预选都是程序替用户做决定。
    final ctx = await _pumpHost(tester);

    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
    );
    await tester.pumpAndSettle();

    expect(find.text('推荐'), findsNothing);
    expect(find.text('测速中'), findsNothing);
    expect(find.textContaining('ms'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
    // 只剩真实信息：线路名与集数。
    expect(find.text('线路一'), findsOneWidget);
    expect(find.text('12 集'), findsOneWidget);
  });

  testWidgets('有实测结论：推荐线路自动选中并显示耗时与播放按钮', (tester) async {
    final ctx = await _pumpHost(tester);
    final quality = ValueNotifier<List<AnimeLineQuality>>([
      _q('线路一', 500),
      _q('线路二', 120),
    ]);

    String? picked;
    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
      quality: quality,
    ).then((v) => picked = v);

    await tester.pumpAndSettle();

    // 推荐徽章挂在最快（120ms）的线路上，且默认选中它。
    expect(find.text('推荐'), findsOneWidget);
    expect(find.textContaining('120ms'), findsOneWidget);
    expect(find.textContaining('500ms'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
    // 「默认选中」必须看得见：底部按钮点名线路。
    expect(find.text('播放「线路二」'), findsOneWidget);

    // Enter 直接播放推荐线路（桌面端习惯）。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picked, '线路二');
  });

  testWidgets('测速流式更新：先选中的结论不会被后续结论抢走，除非它更快', (tester) async {
    final ctx = await _pumpHost(tester);
    final quality = ValueNotifier<List<AnimeLineQuality>>([
      const AnimeLineQuality(
          line: '线路一', count: 12, state: AnimeLineState.probing),
      _q('线路二', 300),
    ]);

    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
      quality: quality,
    );

    // 用 pump 而非 pumpAndSettle：测速中那一行有转圈动画。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('推荐'), findsOneWidget);
    expect(find.textContaining('300ms'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    // 线路一的结论到了：更慢 → 推荐不换。
    quality.value = [_q('线路一', 900), _q('线路二', 300)];
    await tester.pump();
    expect(find.textContaining('900ms'), findsOneWidget);

    // 线路一变快了 → 推荐与选中跟着换。
    quality.value = [_q('线路一', 90), _q('线路二', 300)];
    await tester.pump();
    expect(find.text('播放「线路一」'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
  });

  testWidgets('全部未测出：不推荐、不预选、显示「未测出」灰字', (tester) async {
    // unknown ≠ 失败：站点可能只是拦非浏览器请求。降级为不推荐，
    // 绝不把"没证据"说成"这条坏"。
    final ctx = await _pumpHost(tester);
    final quality = ValueNotifier<List<AnimeLineQuality>>([
      const AnimeLineQuality(
          line: '线路一', count: 12, state: AnimeLineState.unknown),
      const AnimeLineQuality(
          line: '线路二', count: 8, state: AnimeLineState.unknown),
    ]);

    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
      quality: quality,
    );
    await tester.pumpAndSettle();

    expect(find.text('未测出'), findsNWidgets(2));
    expect(find.text('推荐'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
  });

  testWidgets('正在播放时打开面板：默认选中当前线路而非推荐线路', (tester) async {
    // 换线路场景用户是"来看看别的线路"，不是"求推荐"——
    // 初始线路有值时测速结论不许抢用户的选择。
    final ctx = await _pumpHost(tester);
    final quality = ValueNotifier<List<AnimeLineQuality>>([
      _q('线路一', 500),
      _q('线路二', 120),
    ]);

    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>['线路一', '线路二'],
      counts: const <int>[12, 8],
      quality: quality,
      initialLine: '线路一',
    );
    await tester.pumpAndSettle();

    // 推荐徽章还在（线路二确实最快），但选中的是当前线路一。
    expect(find.text('推荐'), findsOneWidget);
    expect(find.text('播放「线路一」'), findsOneWidget);
  });

  testWidgets('小窗口 + 一堆线路：弹层不越出窗口，列表自身滚动', (tester) async {
    // 窗口只有 420 高（桌面高度不足的极端情况），20 条线路。
    tester.view.physicalSize = const Size(900, 420);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ctx = await _pumpHost(tester);
    final lines = <String>[for (var i = 1; i <= 20; i++) '线路$i'];
    final counts = <int>[for (var i = 1; i <= 20; i++) 12];

    showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: lines,
      counts: counts,
    );
    await tester.pumpAndSettle();

    // 没有任何溢出异常。
    expect(tester.takeException(), isNull);
    // 居中浮层：四边都留白，既不像底部弹层那样贴住下沿，也不会顶到上沿。
    // 旧版底部弹层在 12 条以上线路时高度冲到 745~765px（窗口 789），
    // 顶部只剩 24~44px，用户看到的就是"面板顶出窗口"。
    final rect = tester.getRect(find.byKey(const ValueKey('anime_road_panel')));
    expect(rect.top, greaterThanOrEqualTo(24));
    expect(rect.bottom, lessThanOrEqualTo(420 - 24));
    // 垂直居中：上下留白基本相等。
    expect((rect.top - (420 - rect.bottom)).abs(), lessThan(2));
  });

  testWidgets('没有线路数据时不弹层，直接返回 null', (tester) async {
    final ctx = await _pumpHost(tester);
    final picked = await showAnimeRoadSheet(
      context: ctx,
      title: '测试番剧',
      lines: const <String>[],
      counts: const <int>[],
    );
    expect(picked, isNull);
    expect(find.text('选择播放线路'), findsNothing);
  });
}
