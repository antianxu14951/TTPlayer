/// 动漫观看态：播放器即唯一界面。
///
/// 选集与选线路不再是独立面板，全部内嵌进播放器本体：
/// - 视频占满整个区域，不再被 250 宽侧栏挤压；
/// - 底部浮起控制栏（播放暂停、进度、线路 chip、选集按钮），
///   播放中 3.5s 自动隐藏，鼠标移动或点画面重新唤出；
/// - 选集抽屉从播放器右侧滑出，切线路时抽屉不关闭，
///   线路内剧集原地重排（对比不同线路的同名集不用重新开抽屉）；
/// - 解析地址期间画面上显示解析中提示，不阻塞切集与返回，
///   切走后旧解析结果自动丢弃。
library;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/models/media.dart';

/// 播放器用的时长格式：分秒，超过一小时带小时段。
String fmtAnimeDuration(int ms) {
  if (ms <= 0) return '00:00';
  final d = Duration(milliseconds: ms);
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// 播放器内控件共享的不可变上下文。
///
/// 用 InheritedWidget 而不是把十几个参数往下传：控件拆得再细，
/// 拿数据也只有一行 AnimeWatchScope.of(context)。
class AnimeWatchScope extends InheritedWidget {
  const AnimeWatchScope({
    super.key,
    required this.player,
    required this.controller,
    required this.title,
    required this.ruleName,
    required this.episodes,
    required this.lines,
    required this.activeLine,
    required this.currentIndex,
    required this.resolving,
    required this.hint,
    required this.onBack,
    required this.onPlay,
    required this.onSwitchRoad,
    this.episodeNumber,
    required super.child,
  });

  final Player player;
  final VideoController controller;
  final String title;
  final String ruleName;

  /// 全量分集（含全部线路）。
  final List<Episode> episodes;

  /// 全部线路名。
  final List<String> lines;

  /// 正在播放的线路（连播 / 选集默认高亮用它）。
  final String activeLine;

  /// 当前生效的全局下标（-1 = 还没确定播哪集）。
  final int currentIndex;

  /// 正在解析播放地址。
  final bool resolving;

  /// 画面上要显示的提示（失败原因），空串表示不显示。
  final String hint;

  final Future<void> Function() onBack;
  final void Function(int) onPlay;

  /// 播放失败提示里的「换个线路」：弹线路框选完直接重播，不退出播放页。
  final VoidCallback onSwitchRoad;

  /// 集号解析（剧集标题里带「第N集」时优先用它显示）。
  final int Function(Episode)? episodeNumber;

  Episode? get current =>
      currentIndex >= 0 && currentIndex < episodes.length
          ? episodes[currentIndex]
          : null;

  /// 当前集的线路（没确定集时用页面侧记录的那条）。
  String get currentLine => current?.line ?? activeLine;

  static AnimeWatchScope of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<AnimeWatchScope>();
    assert(scope != null, 'AnimeWatchScope 只能用在 AnimeWatchStage 内部');
    return scope!;
  }

  @override
  bool updateShouldNotify(AnimeWatchScope oldWidget) =>
      !identical(episodes, oldWidget.episodes) ||
      activeLine != oldWidget.activeLine ||
      currentIndex != oldWidget.currentIndex ||
      resolving != oldWidget.resolving ||
      hint != oldWidget.hint ||
      title != oldWidget.title ||
      ruleName != oldWidget.ruleName;
}

/// 选集抽屉的开合开关。
///
/// 单独抽成 InheritedNotifier，只让真正读到它的控件重建：
/// 抽屉开合不会把 Video 纹理和整棵播放器树推倒重来。
class AnimeWatchPanel extends InheritedNotifier<ValueNotifier<bool>> {
  const AnimeWatchPanel({
    super.key,
    required ValueNotifier<bool> open,
    required super.child,
  }) : super(notifier: open);

  static AnimeWatchPanel? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AnimeWatchPanel>();

  static AnimeWatchPanel? _read(BuildContext context) {
    final widget = context
        .getElementForInheritedWidgetOfExactType<AnimeWatchPanel>()
        ?.widget;
    return widget is AnimeWatchPanel ? widget : null;
  }

  static void toggle(BuildContext context) {
    final panel = _read(context);
    if (panel == null) return;
    panel.notifier!.value = !panel.notifier!.value;
  }

  static void close(BuildContext context) {
    final panel = _read(context);
    panel?.notifier!.value = false;
  }
}
