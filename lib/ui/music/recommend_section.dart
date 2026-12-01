/// 音乐主页「推荐歌单」区：分类 tab + 横向封面卡片行 + 歌单详情弹窗。
///
/// 数据来自 `PlaylistRecommendRepository`（网易云公开接口）。整块是
/// **可消失的**：接口拉不到（断网 / 限流 / 被墙）时整区收起，主页回到
/// 纯曲库视图 —— 推荐是锦上添花，绝不能变成主页的故障源。
///
/// 曲目点击 → 关闭弹窗，把「歌名 歌手」交给 `musicSearchProvider.search`，
/// 主区切到聚合搜索结果（带平台徽章），由用户挑一个命中试听。
///
/// 为什么不直接播：列表元数据来自网易，而音源里没有网易直链能力（LX 协议
/// 只有 musicUrl/pic/lyric 三类取址），自动选第一个命中还可能踩到不可用的
/// 音源脚本。搜索结果页让平台命中可见、可换，失败也有处可去。
library;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/music/playlist_recommend.dart';
import '../../core/theme/app_theme.dart';
import 'search_page.dart';

/// 仓库单例：会话级缓存，音乐页与详情弹窗共享。
final _repo = PlaylistRecommendRepository();

/// 推荐歌单区块。加载失败 / 无数据时返回空占位（整区消失）。
class RecommendSection extends ConsumerStatefulWidget {
  const RecommendSection({super.key});

  @override
  ConsumerState<RecommendSection> createState() => _RecommendSectionState();
}

class _RecommendSectionState extends ConsumerState<RecommendSection> {
  String _cat = kPlaylistCategories.first;
  Future<List<RecommendPlaylist>>? _future;

  /// 卡片行横向滚动控制器：滚动条定位 + 滚轮横向平移都要用。
  final ScrollController _hCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _hCtrl.dispose();
    super.dispose();
  }

  /// 桌面端滚轮默认只喂 dx 给横向列表（按住 Shift 才翻转轴向），
  /// 普通滚轮滚不动、超屏卡片够不着。这里把 dy 翻译成横向滚动；
  /// 内层 Scrollable 已通过 PointerSignalResolver 认领事件，
  /// 外层竖向主页列表不会同时滚，不存在双重滚动。
  void _onWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_hCtrl.hasClients) return;
    final delta = event.scrollDelta.dy != 0
        ? event.scrollDelta.dy
        : event.scrollDelta.dx;
    if (delta == 0) return;
    _hCtrl.position.jumpTo(
      (_hCtrl.position.pixels + delta)
          .clamp(0.0, _hCtrl.position.maxScrollExtent),
    );
  }

  /// 常显横向滚动条：让"右边还有内容"可见、可拖。
  Widget _hScrollbar({required Widget child}) {
    final c = ttColors(context);
    return ScrollbarTheme(
      data: ScrollbarThemeData(
        thumbVisibility: const WidgetStatePropertyAll(true),
        thickness: const WidgetStatePropertyAll(6),
        radius: const Radius.circular(3),
        thumbColor: WidgetStatePropertyAll(c.muted.withValues(alpha: 0.45)),
      ),
      child: Scrollbar(
        controller: _hCtrl,
        child: Listener(onPointerSignal: _onWheel, child: child),
      ),
    );
  }

  void _load() {
    setState(() {
      _future = _repo.fetchPlaylists(_cat);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 0, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.explore_rounded, size: 16, color: c.accent),
              const SizedBox(width: 6),
              Text(
                '推荐歌单',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: onSurface,
                ),
              ),
              const SizedBox(width: 14),
              // 分类 tab：从网易云歌单广场选了内容量最大的几个。
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final cat in kPlaylistCategories) _catChip(cat),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 168,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: _buildBody(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _catChip(String cat) {
    final c = ttColors(context);
    final selected = cat == _cat;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: selected
            ? null
            : () {
                setState(() => _cat = cat);
                _load();
              },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: selected ? c.accentTint : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? c.accent.withValues(alpha: 0.4) : c.border,
            ),
          ),
          child: Text(
            cat,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? c.accent : c.muted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final c = ttColors(context);
    final future = _future;
    if (future == null) return const SizedBox.shrink(key: ValueKey('empty'));
    return FutureBuilder<List<RecommendPlaylist>>(
      key: ValueKey('cat_$_cat'),
      future: future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          // 骨架卡：与真实卡片同尺寸，加载完成不跳动。
          return _hScrollbar(
            child: ListView.separated(
              controller: _hCtrl,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(right: 16),
              itemCount: 6,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, __) => Container(
                width: 140,
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
              ),
            ),
          );
        }
        final list = snap.data ?? const <RecommendPlaylist>[];
        // 拉不到 = 整区收起。推荐是锦上添花，不展示故障。
        if (list.isEmpty) {
          return const SizedBox.shrink(key: ValueKey('gone'));
        }
        return _hScrollbar(
          child: ListView.separated(
            controller: _hCtrl,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(right: 16),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, i) => _PlaylistCard(pl: list[i]),
          ),
        );
      },
    );
  }
}

class _PlaylistCard extends StatelessWidget {
  const _PlaylistCard({required this.pl});

  final RecommendPlaylist pl;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openPlaylist(context),
      child: Container(
        width: 140,
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                // 封面走与列表同一条 Dio 通道（NetworkImage 在本机不可用，
                // 实测反复失败），仓库带字节缓存与在飞去重。
                child: FutureBuilder<Uint8List>(
                  future: _repo.fetchCoverBytes(pl.cover),
                  builder: (context, snap) {
                    if (snap.hasData) {
                      return Image.memory(
                        snap.data!,
                        width: double.infinity,
                        fit: BoxFit.cover,
                      );
                    }
                    if (snap.hasError) {
                      return Container(
                        color: c.surfaceAlt,
                        child: Icon(Icons.album_rounded,
                            size: 32, color: c.muted),
                      );
                    }
                    return Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: c.muted,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              pl.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12, height: 1.25, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openPlaylist(BuildContext context) async {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '歌单详情',
      barrierColor: Colors.black.withValues(alpha: 0.5),
      transitionDuration: const Duration(milliseconds: 150),
      pageBuilder: (_, __, ___) => _PlaylistTracksDialog(pl: pl),
      transitionBuilder: (context, anim, _, child) => FadeTransition(
        opacity: CurvedAnimation(
            parent: anim, curve: Curves.easeOutCubic),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// 歌单曲目弹窗：懒拉曲目。曲目点击 = 按歌名搜索（见文件头说明）。
class _PlaylistTracksDialog extends ConsumerStatefulWidget {
  const _PlaylistTracksDialog({required this.pl});

  final RecommendPlaylist pl;

  @override
  ConsumerState<_PlaylistTracksDialog> createState() =>
      _PlaylistTracksDialogState();
}

class _PlaylistTracksDialogState extends ConsumerState<_PlaylistTracksDialog> {
  Future<List<RecommendTrack>>? _tracks;
  bool _fetchFailed = false;

  @override
  void initState() {
    super.initState();
    _tracks = _repo.fetchTracks(widget.pl.id).catchError((Object e) {
      _fetchFailed = true;
      return const <RecommendTrack>[];
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height - 96,
            maxWidth: 560,
          ),
          child: Material(
            color: theme.colorScheme.surface,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(),
                Divider(height: 1, color: c.border),
                Flexible(child: _body(theme)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final c = ttColors(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
      child: Row(
        children: [
          Icon(Icons.queue_music_rounded, size: 18, color: c.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  widget.pl.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  '点击曲目按歌名搜索音源 · ${widget.pl.trackCount} 首',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '关闭（Esc）',
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _body(ThemeData theme) {
    final c = ttColors(context);
    final future = _tracks;
    if (future == null) return const SizedBox.shrink();
    return FutureBuilder<List<RecommendTrack>>(
      future: future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: c.muted),
              ),
            ),
          );
        }
        final tracks = snap.data ?? const <RecommendTrack>[];
        if (tracks.isEmpty) {
          return Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.cloud_off_rounded, size: 28, color: c.muted),
                const SizedBox(height: 8),
                Text(
                  _fetchFailed ? '网络异常，拿不到这个歌单的曲目' : '该歌单暂无可播放的曲目',
                  style: TextStyle(fontSize: 12.5, color: c.muted),
                ),
              ],
            ),
          );
        }
        return ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          itemCount: tracks.length,
          itemBuilder: (context, i) {
            final t = tracks[i];
            return ListTile(
              dense: true,
              leading: SizedBox(
                width: 28,
                child: Text(
                  '${i + 1}'.padLeft(2, '0'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ),
              title: Text(
                t.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                t.artist.isEmpty ? '未知歌手' : t.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
              trailing: Text(_fmtMs(t.durationMs),
                  style: TextStyle(fontSize: 11.5, color: c.muted)),
              onTap: () => _searchTrack(t),
            );
          },
        );
      },
    );
  }

  String _fmtMs(int ms) {
    if (ms <= 0) return '--:--';
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// 曲目元数据来自网易，音源里没有网易直链，不能直接解析播放。
  /// 点击 = 把「歌名 歌手」交给主页搜索：关键词进搜索框、结果列表直接
  /// 替换主区，平台命中带徽章可见，用户挑一个能用的源点「试听」。
  /// search() 同步置 keyword + searching，弹窗一关结果骨架就在主区了。
  void _searchTrack(RecommendTrack t) {
    ref.read(musicSearchProvider.notifier).search(t.searchKeyword);
    Navigator.of(context).pop();
  }
}
