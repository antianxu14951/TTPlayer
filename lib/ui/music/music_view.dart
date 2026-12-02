/// 音乐界面：左侧歌单栏 + 曲目表 + 底部播放条 + 队列面板。
library;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/track.dart';
import '../../core/music/library.dart';
import '../../core/music/player_controller.dart';
import '../../core/theme/app_theme.dart';
import '../common/search_history_bar.dart';
import '../common/widgets.dart';
import 'queue_panel.dart';
import 'recommend_section.dart';
import 'search_page.dart';

String _formatDuration(int ms) {
  final s = (ms / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

class MusicView extends ConsumerStatefulWidget {
  const MusicView({super.key});

  @override
  ConsumerState<MusicView> createState() => _MusicViewState();
}

class _MusicViewState extends ConsumerState<MusicView> {
  bool _restored = false;

  @override
  Widget build(BuildContext context) {
    final lib = ref.watch(libraryProvider);
    final search = ref.watch(musicSearchProvider);
    final c = ttColors(context);

    // 播放反馈必须可见：试听成功（已加入播放）/ 失败（解析失败原因）
    // 都经 message 通知。之前没人显示它，试听失败就是静默无反应。
    ref.listen<String>(
      musicSearchProvider.select((s) => s.message),
      (prev, next) {
        if (next.isEmpty) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(next)));
      },
    );

    return lib.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => EmptyState(
        icon: Icons.error_outline,
        title: '曲库加载失败',
        subtitle: e.toString(),
      ),
      data: (state) {
        // 曲库就绪后再恢复上次播放会话（initState 时曲库可能还在加载）。
        if (!_restored) {
          _restored = true;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            await ref
                .read(playerProvider.notifier)
                .restoreSession(state.tracks);
          });
        }
        final player = ref.watch(playerProvider);
        final searching = search.keyword.isNotEmpty;
        final tracks = state.tracksOf(state.selectedPlaylist);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PlaylistSidebar(state: state),
            VerticalDivider(width: 1, color: c.border),
            Expanded(
              child: Column(
                children: [
                  _SearchBar(searching: search.searching),
                  Expanded(
                    child: searching
                        ? _SearchResults(search: search)
                        : tracks.isEmpty
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // 没有本地曲目时推荐区就是主角；
                                  // 拉不到网络时整区自动收起。
                                  const RecommendSection(),
                                  Expanded(
                                    child: EmptyState(
                                      icon: Icons.library_music_outlined,
                                      title: '歌单还是空的',
                                      subtitle:
                                          '在上方搜索歌曲，或把本地音乐导入曲库',
                                    ),
                                  ),
                                ],
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // 推荐歌单固定在曲目表上方：横滑封面卡片，
                                  // 网络不可用时自动消失，不占地方。
                                  const RecommendSection(),
                                  Expanded(
                                    child: _TrackTable(tracks: tracks),
                                  ),
                                ],
                              ),
                  ),
                  _PlayerBar(player: player, volume: player.volume),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 内联聚合搜索框：输入后敲回车即搜，结果直接替换下方列表，不跳转页面。
class _SearchBar extends ConsumerStatefulWidget {
  const _SearchBar({required this.searching});

  final bool searching;

  @override
  ConsumerState<_SearchBar> createState() => _SearchBarState();
}

class _SearchBarState extends ConsumerState<_SearchBar> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _submit(String v) {
    _focus.unfocus();
    if (v.trim().isNotEmpty) {
      ref.read(musicSearchProvider.notifier).search(v);
    }
  }

  void _clear() {
    _controller.clear();
    ref.read(musicSearchProvider.notifier).reset();
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final hasText = _controller.text.isNotEmpty;
    // 搜索也可以被外部触发（推荐歌单弹窗点曲目 = 按歌名搜索）：关键词
    // 变化时同步进输入框，用户能看到自己搜的是什么、也能改词重搜。
    ref.listen<String>(
      musicSearchProvider.select((s) => s.keyword),
      (prev, next) {
        if (next.isNotEmpty && _controller.text != next) {
          _controller.text = next;
        }
        // 每次关键词落定都记入历史（手动回车与推荐歌单点歌都走这里）。
        if (next.isNotEmpty) {
          unawaited(SearchHistoryStore.of('music').add(next));
        }
      },
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: SearchHistoryDropdown(
        scope: 'music',
        focusNode: _focus,
        // 点击历史词条：回填 + 立即搜索（面板随失焦自动收起）。
        onSearch: (kw) {
          _controller.text = kw;
          _submit(kw);
        },
        child: TextField(
          controller: _controller,
          focusNode: _focus,
          textInputAction: TextInputAction.search,
          onSubmitted: _submit,
          onChanged: (_) => setState(() {}),
        style: const TextStyle(fontSize: 13.5),
        decoration: InputDecoration(
          isDense: true,
          hintText: '搜索歌曲 / 歌手，敲回车搜索',
          hintStyle: TextStyle(fontSize: 13, color: c.muted),
          prefixIcon: Icon(Icons.search_rounded, size: 19, color: c.muted),
          suffixIcon: widget.searching
              ? const Padding(
                  padding: EdgeInsets.all(11),
                  child: SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : (hasText
                  ? IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 17, color: c.muted),
                      onPressed: _clear,
                    )
                  : null),
          filled: true,
          fillColor: c.surfaceAlt,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: c.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: c.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: c.accent, width: 1.2),
          ),
        ),
      ),
      ),
    );
  }
}

/// 搜索结果列表（内嵌在音乐页主区域，不跳转页面）。
class _SearchResults extends ConsumerWidget {
  const _SearchResults({required this.search});

  final MusicSearchState search;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    final theme = Theme.of(context);

    if (search.error.isNotEmpty) {
      return EmptyState(
        icon: Icons.wifi_off_rounded,
        title: '搜索失败',
        subtitle: search.error,
      );
    }
    if (search.searching) {
      return ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: 8,
        itemBuilder: (_, __) => const Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: SkeletonBlock(height: 56),
        ),
      );
    }
    if (search.hits.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off_rounded,
        title: '没有找到相关歌曲',
        subtitle: '换个关键词试试，或检查音源脚本是否可用',
      );
    }
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: search.hits.length,
            itemBuilder: (context, i) {
              final hit = search.hits[i];
              return SearchHitRow(
                hit: hit,
                index: i,
                isResolving:
                    search.resolving == '${hit.title}|${hit.artist}',
                onPlay: () =>
                    ref.read(musicSearchProvider.notifier).play(hit),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            '共 ${search.hits.length} 条结果 · 点击播放经 LX 音源解析并加入队列',
            style: theme.textTheme.bodySmall,
          ),
        ),
        SizedBox(height: 4, child: Divider(height: 1, color: c.border)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 左侧歌单栏
// ---------------------------------------------------------------------------

class _PlaylistSidebar extends ConsumerWidget {
  const _PlaylistSidebar({required this.state});

  final LibraryState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    return SizedBox(
      width: 248,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: SectionHeader(
              title: '我的歌单',
              trailing: IconButton(
                tooltip: '新建歌单',
                icon: const Icon(Icons.add, size: 20),
                onPressed: () => _newPlaylist(context, ref),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: state.playlists.length,
              itemBuilder: (context, i) {
                final pl = state.playlists[i];
                final selected = pl.id == state.selectedPlaylist;
                final count = state.trackIdsOf(pl.id).length;
                return ListTile(
                  selected: selected,
                  leading: Icon(
                    pl.id == 'default'
                        ? Icons.favorite_rounded
                        : Icons.queue_music_rounded,
                    size: 20,
                    color: selected ? c.accent : c.muted,
                  ),
                  title: Text(
                    pl.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? c.accent : null,
                    ),
                  ),
                  subtitle: Text('$count 首',
                      style: const TextStyle(fontSize: 11)),
                  trailing: pl.id == 'default'
                      ? null
                      : PopupMenuButton<String>(
                          icon: const Icon(Icons.more_horiz, size: 18),
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                                value: 'delete', child: Text('删除歌单')),
                          ],
                          onSelected: (v) {
                            if (v == 'delete') {
                              ref
                                  .read(libraryProvider.notifier)
                                  .deletePlaylist(pl.id);
                            }
                          },
                        ),
                  onTap: () => ref
                      .read(libraryProvider.notifier)
                      .selectPlaylist(pl.id),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.accentTint,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.audiotrack_rounded,
                      size: 18, color: Color(0xFFF5513A)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '曲库共 ${state.tracks.length} 首',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _newPlaylist(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建歌单'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '歌单名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      await ref.read(libraryProvider.notifier).createPlaylist(name);
    }
  }
}

// ---------------------------------------------------------------------------
// 曲目表
// ---------------------------------------------------------------------------

class _TrackTable extends ConsumerWidget {
  const _TrackTable({required this.tracks});

  final List<Track> tracks;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerProvider);
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      itemCount: tracks.length,
      itemBuilder: (context, i) {
        final track = tracks[i];
        final isCurrent = player.current?.id == track.id;
        return _TrackRow(
          track: track,
          index: i + 1,
          isCurrent: isCurrent,
          isPlaying: isCurrent && player.playing,
          onPlay: () => ref
              .read(playerProvider.notifier)
              .playTracks(tracks, startIndex: i, playlistId: 'default'),
        );
      },
    );
  }
}

class _TrackRow extends ConsumerWidget {
  const _TrackRow({
    required this.track,
    required this.index,
    required this.isCurrent,
    required this.isPlaying,
    required this.onPlay,
  });

  final Track track;
  final int index;
  final bool isCurrent;
  final bool isPlaying;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return HoverableTile(
      leading: SizedBox(
        width: 40,
        height: 40,
        child: Stack(
          children: [
            CoverImage(source: track.coverFile, width: 40, height: 40),
            if (isPlaying)
              Container(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Center(
                  child: Icon(Icons.volume_up_rounded,
                      size: 18, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
      title: Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          fontSize: 13.5,
          color: isCurrent ? c.accent : theme.colorScheme.onSurface,
        ),
      ),
      subtitle: Text(
        '${track.artist}  ·  ${track.album}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_formatDuration(track.durationMs),
              style: theme.textTheme.bodySmall),
          const SizedBox(width: 4),
          PopupMenuButton<String>(
            icon: Icon(Icons.more_vert, size: 18, color: c.muted),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'remove', child: Text('从歌单移除')),
              PopupMenuItem(value: 'delete', child: Text('删除曲目与文件')),
            ],
            onSelected: (v) async {
              final lib = ref.read(libraryProvider.notifier);
              if (v == 'remove') {
                await lib.removeFromPlaylist('default', track.id);
              } else if (v == 'delete') {
                await lib.deleteTrackWithFile(track.id);
              }
            },
          ),
        ],
      ),
      // 双击播放，单击不触发（与 Python 版一致）。
      onDoubleTap: onPlay,
    );
  }
}

// ---------------------------------------------------------------------------
// 底部播放条
// ---------------------------------------------------------------------------

class _PlayerBar extends ConsumerWidget {
  const _PlayerBar({required this.player, required this.volume});

  final PlayerState player;
  final double volume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    final track = player.current;
    final progress = player.durationMs > 0
        ? player.positionMs / player.durationMs
        : 0.0;

    return Container(
      height: 104,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: c.surfaceAlt.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          // 左：封面 + 曲目信息（定宽，保证中区真正居中）。
          CoverImage(source: track?.coverFile ?? '', width: 56, height: 56, radius: 12),
          const SizedBox(width: 12),
          SizedBox(
            width: 190,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  track?.title ?? '未在播放',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 3),
                Text(
                  track?.artist ?? '—',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          // 中：播放控制 + 进度（上下两行，整体居中）。
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: '上一曲',
                      icon: const Icon(Icons.skip_previous_rounded, size: 26),
                      onPressed: () =>
                          ref.read(playerProvider.notifier).playPrevious(),
                    ),
                    const SizedBox(width: 10),
                    _PlayButton(playing: player.playing),
                    const SizedBox(width: 10),
                    IconButton(
                      tooltip: '下一曲',
                      icon: const Icon(Icons.skip_next_rounded, size: 26),
                      onPressed: () =>
                          ref.read(playerProvider.notifier).playNext(),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Text(_formatDuration(player.positionMs),
                          style: theme.textTheme.bodySmall),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context)
                              .copyWith(trackHeight: 3),
                          child: Slider(
                            value: progress.clamp(0.0, 1.0),
                            onChanged: player.durationMs > 0
                                ? (v) => ref
                                    .read(playerProvider.notifier)
                                    .seek((v * player.durationMs).round())
                                : null,
                          ),
                        ),
                      ),
                      Text(_formatDuration(player.durationMs),
                          style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
          ),
          // 右：模式 / 音量 / 队列，工具区等距对齐。
          SizedBox(
            width: 186,
            child: Row(
              children: [
                IconButton(
                  tooltip: playbackModeLabel(player.mode),
                  icon: Icon(
                    switch (player.mode) {
                      PlaybackMode.shuffle => Icons.shuffle_rounded,
                      PlaybackMode.singleLoop => Icons.repeat_one_rounded,
                      PlaybackMode.listLoop => Icons.repeat_rounded,
                    },
                    size: 20,
                    color: c.muted,
                  ),
                  onPressed: () => ref
                      .read(playerProvider.notifier)
                      .setMode(PlaybackMode
                          .values[(player.mode.index + 1) % 3]),
                ),
                Icon(Icons.volume_down_rounded, size: 18, color: c.muted),
                Expanded(
                  child: SliderTheme(
                    data:
                        SliderTheme.of(context).copyWith(trackHeight: 3),
                    child: Slider(
                      value: volume.clamp(0.0, 1.0),
                      onChanged: (v) =>
                          ref.read(playerProvider.notifier).setVolume(v),
                    ),
                  ),
                ),
                _QueueButton(count: player.queue.length),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayButton extends ConsumerWidget {
  const _PlayButton({required this.playing});

  final bool playing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return GestureDetector(
      onTap: () => ref.read(playerProvider.notifier).toggle(),
      child: Container(
        width: 46,
        height: 46,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFF5513A), Color(0xFFD63A24)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          shape: BoxShape.circle,
        ),
        child: Icon(
          playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          color: Colors.white,
          size: 26,
        ),
      ),
    );
  }
}

class _QueueButton extends StatefulWidget {
  const _QueueButton({required this.count});

  final int count;

  @override
  State<_QueueButton> createState() => _QueueButtonState();
}

class _QueueButtonState extends State<_QueueButton> {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;

  void _toggle() {
    if (_entry != null) {
      _remove();
      return;
    }
    _entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          // 点击遮罩收起。
          Positioned.fill(
            child: GestureDetector(
              onTap: _remove,
              behavior: HitTestBehavior.opaque,
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            // 右缘对齐按钮右缘，面板向左展开，避免超出窗口右边界被裁。
            targetAnchor: Alignment.topRight,
            followerAnchor: Alignment.bottomRight,
            offset: const Offset(0, -8),
            child: const QueuePanel(),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_entry!);
    setState(() {});
  }

  void _remove() {
    _entry?.remove();
    _entry = null;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _entry?.remove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return CompositedTransformTarget(
      link: _link,
      child: IconButton(
        tooltip: '播放队列',
        icon: Badge(
          isLabelVisible: widget.count > 0,
          label: Text('${widget.count}'),
          child: Icon(Icons.queue_music_rounded, size: 22, color: c.muted),
        ),
        onPressed: _toggle,
      ),
    );
  }
}
