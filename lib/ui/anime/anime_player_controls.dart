/// 播放器内的控制栏：进度 / 播放暂停 / 线路 / 选集入口。
///
/// 独立 StatefulWidget：position 与 duration 每 200ms 刷新一次，
/// 若放在 AnimeWatchBody 里会让整棵播放器树（含 Video 纹理）跟着重建。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/anime/road_logic.dart' show siblingInLine;
import '../../core/db/app_database.dart';
import '../../core/theme/app_theme.dart';
import 'anime_player_bits.dart';
import 'anime_watch_view.dart';
import '../shell/window_state.dart';

/// 音量落库用的设置键（与视频模块的 `video_volume` 分开，互不干扰）。
const String kAnimeVolumeSettingKey = 'anime_volume';

class AnimePlayerControls extends StatefulWidget {
  const AnimePlayerControls({super.key});

  @override
  State<AnimePlayerControls> createState() => _AnimePlayerControlsState();
}

class _AnimePlayerControlsState extends State<AnimePlayerControls>
    with WindowListener {
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double? _dragValue;
  bool _playing = false;

  /// 是否处于全屏。跟窗口真实状态同步：用户用系统方式退出全屏时按钮也要跟着变。
  bool _fullscreen = false;

  /// 当前音量（media_kit 范围 0~100）。
  double _volume = 100;

  /// 静音前的音量：点静音再点回来要回到原值，而不是固定 100。
  double _lastVolume = 100;

  final List<StreamSubscription<dynamic>> _subs = [];

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_syncFullscreen());
  }

  Future<void> _syncFullscreen() async {
    try {
      final fs = await windowManager.isFullScreen();
      // 壳层据此隐藏顶栏/底栏（见 ui/shell/window_state.dart）。
      windowFullscreen.value = fs;
      if (mounted && fs != _fullscreen) setState(() => _fullscreen = fs);
    } catch (_) {
      // 读不到窗口状态不影响播放，保持当前按钮样式即可。
    }
  }

  Future<void> _toggleFullscreen() async {
    try {
      await windowManager.setFullScreen(!_fullscreen);
    } finally {
      await _syncFullscreen();
    }
  }

  @override
  void onWindowEnterFullScreen() {
    windowFullscreen.value = true;
    if (mounted && !_fullscreen) setState(() => _fullscreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    windowFullscreen.value = false;
    if (mounted && _fullscreen) setState(() => _fullscreen = false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_subs.isNotEmpty) return;
    final player = AnimeWatchScope.of(context).player;
    _subs.add(player.stream.position.listen((p) {
      if (mounted) setState(() => _position = p);
    }));
    _subs.add(player.stream.duration.listen((d) {
      if (mounted) setState(() => _duration = d);
    }));
    _subs.add(player.stream.playing.listen((p) {
      if (mounted) setState(() => _playing = p);
    }));
    _subs.add(player.stream.volume.listen((v) {
      if (!mounted) return;
      if (v > 0.5) _lastVolume = v;
      setState(() => _volume = v);
    }));
    _position = player.state.position;
    _duration = player.state.duration;
    _playing = player.state.playing;
    _volume = player.state.volume;
    if (_volume > 0.5) _lastVolume = _volume;
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = AnimeWatchScope.of(context);
    final c = ttColors(context);
    final player = scope.player;
    final durationMs = _duration.inMilliseconds;
    final positionMs = _position.inMilliseconds;
    final max = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final value = (_dragValue ?? positionMs.toDouble()).clamp(0.0, max);
    // 上一集/下一集必须限制在当前线路内：扁平 episodes 里线路分块连续，
    // 用全局下标 ±1 会串到别的线路（与连播逻辑不一致）。
    final prevIndex = siblingInLine(scope.episodes, scope.currentIndex, -1);
    final nextIndex = siblingInLine(scope.episodes, scope.currentIndex, 1);
    // 窗口窄时只留静音键，不给滑块 —— 否则会把线路 chip 和右侧按钮挤爆。
    final showVolumeSlider = MediaQuery.sizeOf(context).width >= 880;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 30, 14, 8),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xD9000000), Colors.transparent],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                fmtAnimeDuration(value.round()),
                style: const TextStyle(fontSize: 11.5, color: Colors.white70),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 5.5),
                    overlayShape: SliderComponentShape.noOverlay,
                    activeTrackColor: c.accent,
                    inactiveTrackColor: Colors.white24,
                    thumbColor: c.accent,
                  ),
                  child: Slider(
                    value: value,
                    max: max,
                    onChanged: durationMs <= 0
                        ? null
                        : (v) => setState(() => _dragValue = v),
                    onChangeEnd: durationMs <= 0
                        ? null
                        : (v) {
                            unawaited(player.seek(Duration(milliseconds: v.round())));
                            setState(() => _dragValue = null);
                          },
                  ),
                ),
              ),
              Text(
                fmtAnimeDuration(durationMs),
                style: const TextStyle(fontSize: 11.5, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: _playing ? '暂停（空格）' : '播放（空格）',
                color: Colors.white,
                iconSize: 26,
                icon: Icon(_playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded),
                onPressed: () =>
                    unawaited(_playing ? player.pause() : player.play()),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '上一集',
                color: Colors.white,
                iconSize: 22,
                icon: const Icon(Icons.skip_previous_rounded),
                onPressed: prevIndex >= 0
                    ? () => scope.onPlay(prevIndex)
                    : null,
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '下一集',
                color: Colors.white,
                iconSize: 22,
                icon: const Icon(Icons.skip_next_rounded),
                onPressed: nextIndex >= 0
                    ? () => scope.onPlay(nextIndex)
                    : null,
              ),
              const SizedBox(width: 2),
              // 音量：此前控制栏完全没有音量入口，只能依赖系统音量。
              // 静音键点一下回到上次音量，滑块拖动结束才落库（避免每帧写 SQLite）。
              Builder(
                builder: (context) {
                  final muted = _volume <= 0.5;
                  return IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: muted ? '取消静音' : '静音',
                    color: Colors.white,
                    iconSize: 22,
                    icon: Icon(muted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded),
                    onPressed: () {
                      final target =
                          muted ? (_lastVolume <= 0.5 ? 60.0 : _lastVolume) : 0.0;
                      unawaited(player.setVolume(target));
                      unawaited(AppDatabase.instance
                          .saveSetting(kAnimeVolumeSettingKey, target));
                    },
                  );
                },
              ),
              if (showVolumeSlider)
                SizedBox(
                  width: 84,
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 5),
                      overlayShape: SliderComponentShape.noOverlay,
                      activeTrackColor: Colors.white70,
                      inactiveTrackColor: Colors.white24,
                      thumbColor: Colors.white,
                    ),
                    child: Slider(
                      value: _volume.clamp(0.0, 100.0),
                      // media_kit 音量范围是 0~100，Slider 默认上限 1.0，
                      // 不设 max 会在 value=100 时抛越界断言。
                      min: 0,
                      max: 100,
                      onChanged: (x) => unawaited(player.setVolume(x)),
                      onChangeEnd: (x) => unawaited(
                        AppDatabase.instance
                            .saveSetting(kAnimeVolumeSettingKey, x),
                      ),
                    ),
                  ),
                ),
              const SizedBox(width: 6),
              if (scope.currentLine.isNotEmpty)
                AnimeLineChip(line: scope.currentLine, accent: c.accent),
              const Spacer(),
              // 「线路」直接弹线路选择框；「选集」开右侧剧集抽屉。
              // 此前两者都调 toggle()，点「线路」却打开选集，是明显的语义错配。
              if (scope.lines.length > 1)
                AnimeBarButton(
                  icon: Icons.swap_horiz_rounded,
                  label: '线路',
                  onTap: scope.onSwitchRoad,
                ),
              AnimeBarButton(
                icon: Icons.playlist_play_rounded,
                label: '选集',
                onTap: () => AnimeWatchPanel.toggle(context),
              ),
              const SizedBox(width: 4),
              // 全屏：动画没有独立的播放窗口，全屏就是"最大化"。
              // 主窗口是固定尺寸（不可拉伸），不给这个入口用户就只能看小窗。
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: _fullscreen ? '退出全屏（Esc）' : '全屏',
                color: Colors.white,
                iconSize: 24,
                icon: Icon(_fullscreen
                    ? Icons.fullscreen_exit_rounded
                    : Icons.fullscreen_rounded),
                onPressed: () => unawaited(_toggleFullscreen()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
