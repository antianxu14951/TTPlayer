/// 视频画面 + 内嵌控制层 + 内嵌选集抽屉（全屏黑底，无外挂面板）。
///
/// 控件自动隐藏、点击唤出、Esc 关抽屉、空格暂停，全部只作用于播放器内部。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/theme/app_theme.dart';
import 'anime_episode_sheet.dart';
import 'anime_player_badges.dart';
import 'anime_player_controls.dart';
import 'anime_watch_view.dart';

class AnimeWatchBody extends StatefulWidget {
  const AnimeWatchBody({super.key});

  @override
  State<AnimeWatchBody> createState() => _AnimeWatchBodyState();
}

class _AnimeWatchBodyState extends State<AnimeWatchBody> {
  bool _controlsVisible = true;
  Timer? _hideTimer;

  /// post frame 才拿得到 scope 里的 player，订阅放这里管理。
  StreamSubscription<bool>? _playingSub;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_playingSub != null) return;
    final player = AnimeWatchScope.of(context).player;
    _playingSub = player.stream.playing.listen((playing) {
      if (!mounted) return;
      if (playing) {
        _scheduleHide();
      } else {
        _showControls();
      }
    });
    if (player.state.playing) _scheduleHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _playingSub?.cancel();
    super.dispose();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (!mounted) return;
      final panel = AnimeWatchPanel.of(context);
      if (panel != null && (panel.notifier?.value ?? false)) return;
      if (AnimeWatchScope.of(context).player.state.playing) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControls() {
    _hideTimer?.cancel();
    if (!_controlsVisible && mounted) {
      setState(() => _controlsVisible = true);
    }
  }

  /// 鼠标移动：显形并重新计时（播放中才有必要自动隐藏）。
  void _poke() {
    _showControls();
    final panel = AnimeWatchPanel.of(context);
    if (AnimeWatchScope.of(context).player.state.playing &&
        (panel == null || !panel.notifier!.value)) {
      _scheduleHide();
    }
  }

  /// 点击画面：显隐切换。抽屉开着时点画面只收抽屉，不动控制层。
  void _tapStage() {
    final panel = AnimeWatchPanel.of(context);
    if (panel != null && panel.notifier!.value) {
      panel.notifier!.value = false;
      _showControls();
      return;
    }
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _poke();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AnimeWatchScope.of(context);
    final c = ttColors(context);
    final panel = AnimeWatchPanel.of(context);
    final panelOpen = panel?.notifier?.value ?? false;
    final showChrome = _controlsVisible || panelOpen;
    // 解析地址失败时给一句明确原因，不让用户对着一句"稍后重试"干猜。
    final showHint = !scope.resolving && scope.hint.isNotEmpty;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.space): () {
          final player = scope.player;
          if (player.state.playing) {
            unawaited(player.pause());
          } else {
            unawaited(player.play());
          }
          _poke();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () async {
          // 全屏时 Esc 先退全屏（与桌面播放器一致），再按一次才关抽屉。
          try {
            if (await windowManager.isFullScreen()) {
              await windowManager.setFullScreen(false);
              return;
            }
          } catch (_) {
            // 窗口状态取不到就按普通 Esc 处理。
          }
          if (context.mounted) AnimeWatchPanel.close(context);
        },
      },
      child: Focus(
        autofocus: true,
        child: MouseRegion(
          onHover: (_) => _poke(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _tapStage,
            child: Container(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 视频铺满整个区域（旧版右侧被 250 宽选集栏挤掉四分之一）。
                  RepaintBoundary(
                    child: Video(
                      controller: scope.controller,
                      controls: NoVideoControls,
                      fill: Colors.black,
                    ),
                  ),
                  // 解析中 / 失败提示：居中，不拦截鼠标。
                  if (scope.resolving)
                    Center(
                      child: AnimeResolvingBadge(
                        accent: c.accent,
                        episode: scope.current?.title ?? '',
                      ),
                    )
                  else if (showHint)
                    Center(
                      child: AnimeHintBadge(
                        text: scope.hint,
                        accent: c.accent,
                        onRetry: () {
                          if (scope.currentIndex >= 0) {
                            scope.onPlay(scope.currentIndex);
                          }
                        },
                        // 单线路没有可换的，别给一个点了没反应的按钮。
                        onSwitchRoad: scope.lines.length > 1
                            ? scope.onSwitchRoad
                            : null,
                      ),
                    ),
                  // 底部控制栏。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      ignoring: !showChrome,
                      child: AnimatedSlide(
                        duration: const Duration(milliseconds: 180),
                        offset:
                            showChrome ? Offset.zero : const Offset(0, 0.25),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 180),
                          opacity: showChrome ? 1 : 0,
                          child: const AnimePlayerControls(),
                        ),
                      ),
                    ),
                  ),
                  // 选集抽屉：从画面右侧滑出，仍是播放器的一部分。
                  AnimatedPositioned(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    top: 0,
                    bottom: 0,
                    width: 268,
                    right: panelOpen ? 0 : -272,
                    child: IgnorePointer(
                      ignoring: !panelOpen,
                      child: const AnimeEpisodeSheet(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
