/// 播放器外壳：把分集、线路、解析状态一次性喂给内嵌控件。
///
/// 拆成独立文件是为了让「播放器长什么样」和「播放怎么跑」互不干扰：
/// anime_view.dart 只管状态与网络，这里只管摆位。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/models/media.dart';
import 'anime_watch_body.dart';
import 'anime_watch_view.dart';
import '../shell/window_state.dart';

class AnimeWatchStage extends StatefulWidget {
  const AnimeWatchStage({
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
  });

  final Player player;
  final VideoController controller;
  final String title;
  final String ruleName;

  /// 全量分集（含全部线路）。
  final List<Episode> episodes;

  /// 全部线路名。
  final List<String> lines;

  /// 正在播放的线路。
  final String activeLine;

  /// 当前生效的全局下标（-1 = 还没确定播哪集）。
  final int currentIndex;

  /// 正在解析播放地址。
  final bool resolving;

  /// 画面上要显示的提示（失败原因），空串表示不显示。
  final String hint;

  final Future<void> Function() onBack;
  final void Function(int) onPlay;

  /// 播放失败提示里的「换个线路」：弹线路框选完直接重播。
  final VoidCallback onSwitchRoad;

  /// 集号解析（剧集标题里带「第N集」时优先用它显示）。
  final int Function(Episode)? episodeNumber;

  @override
  State<AnimeWatchStage> createState() => _AnimeWatchStageState();
}

class _AnimeWatchStageState extends State<AnimeWatchStage> {
  /// 抽屉开关放在 State 里而不是页面里：舞台重建（切集）不该收起抽屉，
  /// 但离开观看态时它会随舞台一起销毁，不会残留展开状态。
  final ValueNotifier<bool> _panelOpen = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _panelOpen.dispose();
    // 离开观看态（返回详情页 / 首页）必须退出全屏，否则会把整个应用
    // 困在全屏里，用户找不到标题栏。
    unawaited(windowManager.setFullScreen(false).catchError((_) {}));
    // 壳层顶栏/底栏同步恢复（此时控制栏可能已不挂载，收不到窗口事件）。
    windowFullscreen.value = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimeWatchScope(
      player: widget.player,
      controller: widget.controller,
      title: widget.title,
      ruleName: widget.ruleName,
      episodes: widget.episodes,
      lines: widget.lines,
      activeLine: widget.activeLine,
      currentIndex: widget.currentIndex,
      resolving: widget.resolving,
      hint: widget.hint,
      onBack: widget.onBack,
      onPlay: widget.onPlay,
      onSwitchRoad: widget.onSwitchRoad,
      episodeNumber: widget.episodeNumber,
      child: AnimeWatchPanel(
        open: _panelOpen,
        child: const AnimeWatchBody(),
      ),
    );
  }
}
