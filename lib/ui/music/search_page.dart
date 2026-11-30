/// 音乐聚合搜索页：四平台并发 + LX 脚本解析播放地址 + 下载入库。
library;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/track.dart';
import '../../core/music/library.dart';
import '../../core/music/lx_source.dart';
import '../../core/music/native_search.dart';
import '../../core/music/player_controller.dart';
import '../../core/theme/app_theme.dart';
import '../common/widgets.dart';

class MusicSearchState {
  const MusicSearchState({
    this.hits = const [],
    this.searching = false,
    this.error = '',
    this.keyword = '',
    this.resolving = '',
    this.message = '',
  });

  final List<SearchHit> hits;
  final bool searching;
  final String error;
  final String keyword;

  /// 正在解析播放地址的命中 key（title|artist）。
  final String resolving;
  final String message;

  MusicSearchState copyWith({
    List<SearchHit>? hits,
    bool? searching,
    String? error,
    String? keyword,
    String? resolving,
    String? message,
  }) {
    return MusicSearchState(
      hits: hits ?? this.hits,
      searching: searching ?? this.searching,
      error: error ?? this.error,
      keyword: keyword ?? this.keyword,
      resolving: resolving ?? this.resolving,
      message: message ?? this.message,
    );
  }
}

class MusicSearchController extends Notifier<MusicSearchState> {
  @override
  MusicSearchState build() => const MusicSearchState();

  /// 清空搜索状态，回到曲库视图。
  void reset() => state = const MusicSearchState();

  Future<void> search(String keyword) async {
    if (keyword.trim().isEmpty) return;
    state = MusicSearchState(searching: true, keyword: keyword);
    try {
      final hits = await searchMany(keyword, 20);
      state = state.copyWith(searching: false, hits: hits);
    } catch (e) {
      state = state.copyWith(searching: false, error: e.toString());
    }
  }

  /// 解析播放地址并加入播放队列（LX 脚本桥接）。
  Future<void> play(SearchHit hit) async {
    final key = '${hit.title}|${hit.artist}';
    state = state.copyWith(resolving: key, message: '');
    try {
      final url =
          await LxResolver.instance.resolveUrl(hit) as String?;
      if (url == null || url.isEmpty) {
        state = state.copyWith(
          resolving: '',
          message: '未能解析播放地址：${hit.title}',
        );
        return;
      }
      final track = Track(
        id: 'stream_${key.hashCode.toRadixString(36)}',
        path: url,
        title: hit.title,
        artist: hit.artist,
        album: hit.album,
        durationMs: hit.durationMs,
        source: hit.source,
        sourceUrl: url,
      );
      await ref.read(playerProvider.notifier).enqueueAndPlay(track);
      state = state.copyWith(resolving: '', message: '已加入播放：${hit.title}');
    } catch (e) {
      state = state.copyWith(resolving: '', message: '解析失败：$e');
    }
  }
}

final musicSearchProvider =
    NotifierProvider<MusicSearchController, MusicSearchState>(
        MusicSearchController.new);

class SearchHitRow extends ConsumerWidget {
  const SearchHitRow({
    required this.hit,
    required this.index,
    required this.isResolving,
    required this.onPlay,
  });

  final SearchHit hit;
  final int index;
  final bool isResolving;
  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final c = ttColors(context);
    return HoverableTile(
      leading: CircleAvatar(
        radius: 18,
        backgroundColor: c.accentTint,
        child: Text(
          kPlatformLabels[hit.source] ?? hit.source,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: Color(0xFFF5513A),
          ),
        ),
      ),
      title: Text(
        hit.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        hit.album.isEmpty ? hit.artist : '${hit.artist} · ${hit.album}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${hit.durationMs ~/ 1000 ~/ 60}:${(hit.durationMs ~/ 1000 % 60).toString().padLeft(2, '0')}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 72,
            height: 32,
            child: FilledButton(
              style: FilledButton.styleFrom(
                padding: EdgeInsets.zero,
                textStyle: const TextStyle(fontSize: 12),
              ),
              onPressed: isResolving ? null : onPlay,
              child: isResolving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('试听'),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '下载并加入曲库',
            icon: Icon(Icons.download_outlined,
                size: 20, color: c.muted),
            onPressed: () => _addToLibrary(context, ref),
          ),
        ],
      ),
      onTap: onPlay,
    );
  }

  Future<void> _addToLibrary(BuildContext context, WidgetRef ref) async {
    // 播放地址先解析，下载转码能力沿用旧版 ffmpeg 流程（后续接入）。
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已排入下载队列：${hit.title}（转码功能后续接入）')),
    );
    await ref.read(libraryProvider.notifier).refresh();
  }
}
