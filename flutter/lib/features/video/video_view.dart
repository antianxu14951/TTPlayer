/// 视频界面：搜索态（LibreTV 卡片流）↔ 观看态（media_kit 三段式）。
library;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/db/app_database.dart';
import '../../core/models/media.dart';
import '../../core/net/proxy_server.dart';
import '../../core/theme/app_theme.dart';
import '../../core/video/grouping.dart';
import '../../core/video/service.dart';
import '../../shared/widgets.dart';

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

  final Player _player = Player();
  late final VideoController _videoController =
      VideoController(_player);

  @override
  void dispose() {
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
    _playEpisode(detail.$3.first);
  }

  Future<void> _playEpisode(Episode episode) async {
    if (!mounted) return;
    setState(() {
      _currentEpisode = episode;
      _stageHint = '正在加载：${episode.title}';
    });
    // 所有地址经本地代理补头 + m3u8 重写。
    final url = proxyServer.proxyUrl(episode.url);
    await _player.open(Media(url));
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
// 观看态：信息条 / 舞台+选集 / 控制条
// ---------------------------------------------------------------------------

class _WatchPage extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        // 信息条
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
                onPressed: onBack,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontSize: 15),
                    ),
                    Text(
                      [
                        if (item.year.isNotEmpty) item.year,
                        if (item.category.isNotEmpty) item.category,
                        item.remarks,
                      ].where((s) => s.isNotEmpty).join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: c.accentTint,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '${episodes.length} 集',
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
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 舞台
              Expanded(
                child: Container(
                  color: Colors.black,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Video(controller: controller),
                      if (hint.isNotEmpty)
                        Container(
                          color: Colors.black54,
                          padding: const EdgeInsets.all(20),
                          child: Text(
                            hint,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 15),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              // 选集队列
              Container(
                width: 240,
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: c.border)),
                ),
                child: ListView.builder(
                  padding: const EdgeInsets.all(10),
                  itemCount: episodes.length,
                  itemBuilder: (context, i) {
                    final ep = episodes[i];
                    final selected = current?.id == ep.id;
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              selected ? c.accent : c.surfaceAlt,
                          foregroundColor:
                              selected ? Colors.white : null,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: () => onEpisode(ep),
                        child: Text(
                          ep.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        // 控制条
        _WatchControlBar(player: player),
      ],
    );
  }
}

class _WatchControlBar extends StatelessWidget {
  const _WatchControlBar({required this.player});

  final Player player;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = ttColors(context);
    return Container(
      height: 76,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: StreamBuilder<Duration>(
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
                  StreamBuilder<bool>(
                    stream: player.stream.playing,
                    builder: (context, playingSnap) {
                      final playing = playingSnap.data ?? false;
                      return IconButton(
                        iconSize: 28,
                        icon: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        onPressed: () =>
                            playing ? player.pause() : player.play(),
                      );
                    },
                  ),
                  Text(
                    '${_formatMs(position)} / ${_formatMs(duration)}',
                    style: theme.textTheme.bodySmall,
                  ),
                  Expanded(
                    child: Slider(
                      value: progress.clamp(0.0, 1.0),
                      onChanged: duration > 0
                          ? (v) => player
                              .seek(Duration(
                                  milliseconds: (v * duration).round()))
                          : null,
                    ),
                  ),
                  IconButton(
                    tooltip: '全屏',
                    icon: const Icon(Icons.fullscreen, size: 26),
                    onPressed: () {},
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}
