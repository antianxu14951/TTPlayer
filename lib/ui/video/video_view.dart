/// 视频界面：搜索态（LibreTV 卡片流）↔ 观看态（media_kit 三段式）。
library;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/db/app_database.dart';
import '../../core/models/media.dart';
import '../../core/net/http_client.dart';
import '../shell/background_layer.dart';
import '../../core/theme/app_theme.dart';
import '../../core/video/grouping.dart';
import '../../core/video/service.dart';
import '../common/widgets.dart';

String _formatMs(int ms) {
  final s = (ms / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class VideoView extends ConsumerStatefulWidget {
  const VideoView({super.key});

  @override
  ConsumerState<VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends ConsumerState<VideoView> {
  bool _inWatch = false;
  MediaItem? _current;
  List<Episode> _episodes = [];
  Episode? _currentEpisode;
  String _stageHint = '';

  /// 构造播放器。
  ///
  /// 【深度复盘 2026-12-01】此前多版修复均无效，根因有二：
  /// 1. 之前用 mux.dev 测试流（多码率、68 个 10 秒分片、无加密）验证，
  ///    与真实采集源（单变体 2180kbps、2812 个 2 秒分片、AES-128 加密）
  ///    结构完全不同，得出的 hls-bitrate=836 在真实源上根本不存在该变体，
  ///    导致 mpv 无法正确选流 —— 必须删除。
  /// 2. 播放走本地代理层，实测 ffmpeg 同一真实源：直连 speed=8.65x，
  ///    走代理仅 0.94x（下载速度卡在播放速度边缘，稍波动即缓冲不足）。
  ///    代理层是吞吐瓶颈 —— 播放链路改为直连 + httpHeaders。
  ///
  /// 保留的 mpv 设置只做两件确定的事：
  /// - protocolWhitelist 补 httpproxy（否则 ffmpeg hls demuxer 打不开子资源，
  ///   mpv 回退到 playlist 解析器把分片当独立文件逐段播）；
  /// - demuxer=lavf 强制走 ffmpeg 层，双保险绕开 mpv playlist 解析器。
  /// 缓冲参数回归 mpv 默认：源站本身够快（8.65x），不需要人为堆 256MB/120 秒，
  /// 过度缓冲反而拖慢起播、且在变体切换时行为异常。
  Player _createPlayer() {
    final p = Player(
      configuration: const PlayerConfiguration(
        protocolWhitelist: [
          'udp', 'rtp', 'tcp', 'tls', 'data', 'file',
          'http', 'https', 'crypto', 'httpproxy',
        ],
      ),
    );
    const props = <String, String>{
      'cache': 'yes',
      // 强制 ffmpeg 层 demuxer（含 hls），绕开 mpv playlist 解析器。
      'demuxer': 'lavf',
      // 关闭磁盘缓存：在线流无需写盘，避免 IO 与杀毒扫描拖慢缓冲。
      'cache-on-disk': 'no',
      // 适度预读/缓冲：兼顾起播速度与网络抖动余量。
      'demuxer-readahead-secs': '10',
      'cache-secs': '30',
    };
    final native = p.platform;
    if (native is NativePlayer) {
      for (final e in props.entries) {
        unawaited(native.setProperty(e.key, e.value));
      }
    }
    return p;
  }

  late final Player _player = _createPlayer();
  late final VideoController _videoController = VideoController(
    _player,
    configuration: const VideoControllerConfiguration(
      enableHardwareAcceleration: true,
    ),
  );

  @override
  void dispose() {
    // 兜底：从观看态直接切走（未走 _backToSearch）时恢复背景层。
    ref.read(backgroundHiddenProvider.notifier).state = false;
    _player.dispose();
    super.dispose();
  }

  Future<void> _openGroup(VideoGroup group) async {
    final ctrl = ref.read(videoSearchProvider.notifier);
    final detail = await ctrl.fetchDetail(group.primary);
    if (!mounted) return;
    if (detail == null || detail.$3.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该来源暂无可用播放地址')),
      );
      return;
    }
    setState(() {
      _inWatch = true;
      _current = detail.$1;
      _episodes = detail.$3;
    });
    // 进入沉浸态：隐藏盖在 UI 顶层的背景装饰层，视频画面纯黑不透视。
    ref.read(backgroundHiddenProvider.notifier).state = true;
    _playEpisode(detail.$3.first);
  }

  Future<void> _playEpisode(Episode episode) async {
    if (!mounted) return;
    setState(() {
      _currentEpisode = episode;
      _stageHint = '正在加载：${episode.title}';
    });
    // 直连播放（绕开本地代理吞吐瓶颈，实测代理使 speed 从 8.65x 跌到 0.94x）。
    // Media.httpHeaders 由 media_kit 转成 mpv 的 http-header-fields，
    // 对整条 HLS 链（master/子清单/分片/key）生效；相对路径分片与 AES key
    // 由 ffmpeg hls demuxer 自动解析，无需代理重写。
    final headers = <String, String>{
      'User-Agent': kUserAgent,
    };
    final uri = Uri.tryParse(episode.url);
    if (uri != null && uri.host.isNotEmpty) {
      headers['Referer'] = '${uri.scheme}://${uri.host}/';
    }
    // 合并 Episode 自带的头（若将来解析层补充了鉴权头）。
    headers.addAll(episode.headers);
    await _player.open(Media(episode.url, httpHeaders: headers));
    await _player.play();
    setState(() => _stageHint = '');
    // 续播进度读取。
    final media = _current;
    if (media != null) {
      final saved = await AppDatabase.instance
          .loadProgress(MediaKind.video, media.id, episode.id);
      if (saved != null && saved.positionMs > 5000) {
        await _player.seek(Duration(milliseconds: saved.positionMs));
      }
    }
  }

  Future<void> _backToSearch() async {
    await _player.pause();
    // 保存进度。
    final media = _current;
    final ep = _currentEpisode;
    if (media != null && ep != null) {
      await AppDatabase.instance.saveProgress(MediaProgress(
        kind: MediaKind.video,
        mediaId: media.id,
        episodeId: ep.id,
        positionMs: _player.state.position.inMilliseconds,
        durationMs: _player.state.duration.inMilliseconds,
      ));
    }
    setState(() => _inWatch = false);
    // 退出沉浸态：恢复背景装饰层。
    ref.read(backgroundHiddenProvider.notifier).state = false;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: _inWatch
          ? _WatchPage(
              key: ValueKey('watch_${_current?.id}'),
              item: _current!,
              episodes: _episodes,
              current: _currentEpisode,
              player: _player,
              controller: _videoController,
              hint: _stageHint,
              onEpisode: _playEpisode,
              onBack: _backToSearch,
            )
          : _SearchPage(key: ValueKey('search'), onOpen: _openGroup),
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索态
// ---------------------------------------------------------------------------

class _SearchPage extends ConsumerStatefulWidget {
  const _SearchPage({super.key, required this.onOpen});

  final void Function(VideoGroup) onOpen;

  @override
  ConsumerState<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<_SearchPage> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(videoSearchProvider);
    final theme = Theme.of(context);
    final c = ttColors(context);

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _controller,
                  decoration: const InputDecoration(
                    hintText: '搜索影片（聚合全部采集源）',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                  onSubmitted: (v) => ref
                      .read(videoSearchProvider.notifier)
                      .search(v),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: state.searching
                    ? null
                    : () => ref
                        .read(videoSearchProvider.notifier)
                        .search(_controller.text),
                icon: state.searching
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.search, size: 18),
                label: const Text('搜索'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (state.searching)
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: c.accent),
                ),
                const SizedBox(width: 10),
                Text(
                  '聚合搜索中 ${state.groups.length} 部影片 · ${state.totalSources} 个源',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          Expanded(
            child: state.groups.isEmpty
                ? EmptyState(
                    icon: Icons.smart_display_outlined,
                    title: state.searching ? '正在聚合搜索…' : '搜索影片开始观看',
                    subtitle: state.searching ? null : '支持多源聚合，同名影片自动归组',
                  )
                : _GroupGrid(
                    groups: state.groups,
                    onOpen: widget.onOpen,
                  ),
          ),
        ],
      ),
    );
  }
}

class _GroupGrid extends StatelessWidget {
  const _GroupGrid({required this.groups, required this.onOpen});

  final List<VideoGroup> groups;
  final void Function(VideoGroup) onOpen;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 190,
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        childAspectRatio: 0.62,
      ),
      itemCount: groups.length,
      itemBuilder: (context, i) => _GroupCard(
        group: groups[i],
        onTap: () => onOpen(groups[i]),
      ),
    );
  }
}

class _GroupCard extends StatelessWidget {
  const _GroupCard({required this.group, required this.onTap});

  final VideoGroup group;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = ttColors(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CoverImage(
                      source: group.cover,
                      radius: 12,
                    ),
                  ),
                  if (group.remarks.isNotEmpty)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          group.remarks,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  if (group.sourceCount > 1)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF5513A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${group.sourceCount} 个源',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 7),
            Text(
              group.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (group.year.isNotEmpty) group.year,
                if (group.category.isNotEmpty) group.category,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 观看态：顶部信息条 + 视频内嵌控制层 + 选集抽屉
// ---------------------------------------------------------------------------

class _WatchPage extends StatefulWidget {
  const _WatchPage({
    super.key,
    required this.item,
    required this.episodes,
    required this.current,
    required this.player,
    required this.controller,
    required this.hint,
    required this.onEpisode,
    required this.onBack,
  });

  final MediaItem item;
  final List<Episode> episodes;
  final Episode? current;
  final Player player;
  final VideoController controller;
  final String hint;
  final void Function(Episode) onEpisode;
  final VoidCallback onBack;

  @override
  State<_WatchPage> createState() => _WatchPageState();
}

class _WatchPageState extends State<_WatchPage> {
  bool _episodesOpen = false;
  bool _fullscreen = false;

  Future<void> _toggleFullscreen() async {
    final next = !_fullscreen;
    await windowManager.setFullScreen(next);
    setState(() => _fullscreen = next);
    if (next) {
      // 全屏时隐藏标题栏对应区域，退出时恢复。
      await windowManager.hide();
      await windowManager.show();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        // 顶部信息条（导航用途；全屏时隐藏）。
        if (!_fullscreen)
          Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.border)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: '返回搜索',
                  icon: const Icon(Icons.arrow_back, size: 20),
                  onPressed: widget.onBack,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium
                            ?.copyWith(fontSize: 15),
                      ),
                      Text(
                        [
                          if (widget.item.year.isNotEmpty) widget.item.year,
                          if (widget.item.category.isNotEmpty)
                            widget.item.category,
                          widget.item.remarks,
                        ]
                            .where((s) => s.isNotEmpty)
                            .join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.accentTint,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${widget.episodes.length} 集',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFF5513A),
                    ),
                  ),
                ),
              ],
            ),
          ),
        // 舞台：视频 + 内嵌控制层 + 选集抽屉。
        Expanded(
          child: Container(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(
                  child: Video(
                    controller: widget.controller,
                    // 自定义控制层：所有控制都嵌在视频画面内。
                    controls: (state) => _OverlayControls(
                      player: widget.player,
                      episodesOpen: _episodesOpen,
                      fullscreen: _fullscreen,
                      onToggleEpisodes: () => setState(
                          () => _episodesOpen = !_episodesOpen),
                      onToggleFullscreen: _toggleFullscreen,
                    ),
                  ),
                ),
                if (widget.hint.isNotEmpty)
                  Center(
                    child: Container(
                      color: Colors.black54,
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        widget.hint,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 15),
                      ),
                    ),
                  ),
                // 选集抽屉（视频内右侧滑出，深色底保证可读）。
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  right: _episodesOpen ? 0 : -280,
                  top: 0,
                  bottom: 0,
                  width: 280,
                  child: _EpisodeDrawer(
                    episodes: widget.episodes,
                    current: widget.current,
                    onEpisode: (ep) {
                      widget.onEpisode(ep);
                      setState(() => _episodesOpen = false);
                    },
                    onClose: () => setState(() => _episodesOpen = false),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 视频内嵌控制层：点击显隐，播放中 3.5s 自动隐藏。
class _OverlayControls extends StatefulWidget {
  const _OverlayControls({
    required this.player,
    required this.episodesOpen,
    required this.fullscreen,
    required this.onToggleEpisodes,
    required this.onToggleFullscreen,
  });

  final Player player;
  final bool episodesOpen;
  final bool fullscreen;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onToggleFullscreen;

  @override
  State<_OverlayControls> createState() => _OverlayControlsState();
}

class _OverlayControlsState extends State<_OverlayControls> {
  bool _visible = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    widget.player.stream.playing.listen((playing) {
      if (!mounted) return;
      if (playing) {
        _scheduleHide();
      } else {
        _show();
      }
    });
  }

  void _show() {
    _hideTimer?.cancel();
    if (!_visible && mounted) setState(() => _visible = true);
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted &&
          !widget.episodesOpen &&
          widget.player.state.playing) {
        setState(() => _visible = false);
      }
    });
  }

  void _poke() {
    _show();
    if (widget.player.state.playing && !widget.episodesOpen) {
      _scheduleHide();
    }
  }

  void _tapStage() {
    if (_visible) {
      _hideTimer?.cancel();
      setState(() => _visible = false);
    } else {
      _poke();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onHover: (_) => _poke(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _tapStage,
        child: Stack(
          children: [
            // 底部控制栏。
            AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: _visible ? 1 : 0,
              child: IgnorePointer(
                ignoring: !_visible,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: _ControlBar(
                    player: widget.player,
                    onToggleEpisodes: widget.onToggleEpisodes,
                    onToggleFullscreen: widget.onToggleFullscreen,
                    fullscreen: widget.fullscreen,
                  ),
                ),
              ),
            ),
            // 缓冲指示。
            StreamBuilder<bool>(
              stream: widget.player.stream.buffering,
              builder: (context, snap) {
                if (snap.data != true) return const SizedBox.shrink();
                return const Center(
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: CircularProgressIndicator(
                        strokeWidth: 3, color: Colors.white),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// 底部控制栏（深色渐变底，全白文字）。
class _ControlBar extends StatelessWidget {
  const _ControlBar({
    required this.player,
    required this.onToggleEpisodes,
    required this.onToggleFullscreen,
    required this.fullscreen,
  });

  final Player player;
  final VoidCallback onToggleEpisodes;
  final VoidCallback onToggleFullscreen;
  final bool fullscreen;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xCC000000), Colors.transparent],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(16, 26, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 进度行。
          StreamBuilder<Duration>(
            stream: player.stream.position,
            builder: (context, posSnap) {
              return StreamBuilder<Duration>(
                stream: player.stream.duration,
                builder: (context, durSnap) {
                  final position = posSnap.data?.inMilliseconds ?? 0;
                  final duration = durSnap.data?.inMilliseconds ?? 0;
                  final progress =
                      duration > 0 ? position / duration : 0.0;
                  return Row(
                    children: [
                      Text(_formatMs(position),
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white70)),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3.5,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6),
                            overlayShape: SliderComponentShape.noOverlay,
                            activeTrackColor: const Color(0xFFF5513A),
                            inactiveTrackColor: Colors.white24,
                            thumbColor: const Color(0xFFF5513A),
                          ),
                          child: Slider(
                            value: progress.clamp(0.0, 1.0),
                            onChanged: duration > 0
                                ? (v) => player.seek(Duration(
                                    milliseconds:
                                        (v * duration).round()))
                                : null,
                          ),
                        ),
                      ),
                      Text(_formatMs(duration),
                          style: const TextStyle(
                              fontSize: 12, color: Colors.white70)),
                    ],
                  );
                },
              );
            },
          ),
          // 按钮行。
          Row(
            children: [
              StreamBuilder<bool>(
                stream: player.stream.playing,
                builder: (context, snap) {
                  final playing = snap.data ?? false;
                  return IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 30,
                    color: Colors.white,
                    icon: Icon(playing
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded),
                    onPressed: () =>
                        playing ? player.pause() : player.play(),
                  );
                },
              ),
              const SizedBox(width: 2),
              // 音量。
              StreamBuilder<double>(
                stream: player.stream.volume,
                builder: (context, snap) {
                  final v = (snap.data ?? 100).clamp(0.0, 100.0);
                  return SizedBox(
                    width: 92,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 5),
                        overlayShape: SliderComponentShape.noOverlay,
                        activeTrackColor: Colors.white70,
                        inactiveTrackColor: Colors.white24,
                        thumbColor: Colors.white,
                      ),
                      child: Slider(
                        value: v,
                        // media_kit 音量范围是 0~100，Slider 默认上限 1.0，
                        // 不设 max 会在 value=100 时抛
                        // "Value 100.0 is not between 0.0 and 1.0"。
                        min: 0,
                        max: 100,
                        onChanged: (x) => player.setVolume(x),
                      ),
                    ),
                  );
                },
              ),
              const Spacer(),
              IconButton(
                tooltip: '选集',
                visualDensity: VisualDensity.compact,
                iconSize: 24,
                color: Colors.white,
                icon: const Icon(Icons.playlist_play_rounded),
                onPressed: onToggleEpisodes,
              ),
              IconButton(
                tooltip: fullscreen ? '退出全屏' : '全屏',
                visualDensity: VisualDensity.compact,
                iconSize: 26,
                color: Colors.white,
                icon: Icon(fullscreen
                    ? Icons.fullscreen_exit
                    : Icons.fullscreen),
                onPressed: onToggleFullscreen,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 选集抽屉：深色底，当前集朱红高亮，其余白字。
class _EpisodeDrawer extends StatelessWidget {
  const _EpisodeDrawer({
    required this.episodes,
    required this.current,
    required this.onEpisode,
    required this.onClose,
  });

  final List<Episode> episodes;
  final Episode? current;
  final void Function(Episode) onEpisode;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xE6141414),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
            child: Row(
              children: [
                const Text(
                  '选集',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white),
                ),
                const SizedBox(width: 8),
                Text('${episodes.length} 集',
                    style: const TextStyle(
                        fontSize: 12, color: Colors.white54)),
                const Spacer(),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close,
                      size: 18, color: Colors.white70),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(10),
              itemCount: episodes.length,
              itemBuilder: (context, i) {
                final ep = episodes[i];
                final selected = current?.id == ep.id;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    hoverColor: Colors.white12,
                    onTap: () => onEpisode(ep),
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: selected
                            ? const Color(0xFFF5513A)
                            : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.centerLeft,
                      child: Text(
                        ep.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: selected
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.88),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
