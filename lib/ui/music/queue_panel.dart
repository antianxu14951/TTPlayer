/// 播放队列弹出面板（QQ音乐式浮层）。
library;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/track.dart';
import '../../core/music/player_controller.dart';
import '../../core/theme/app_theme.dart';

/// 统一行高，用于精确滚动定位当前曲目。
const double _kRowHeight = 52;

class QueuePanel extends ConsumerStatefulWidget {
  const QueuePanel({super.key});

  @override
  ConsumerState<QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends ConsumerState<QueuePanel> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // 打开面板时定位到正在播放的曲目。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final index = ref.read(playerProvider).index;
      if (index >= 0 && _scroll.hasClients) {
        final max = _scroll.position.maxScrollExtent;
        _scroll.jumpTo((index * _kRowHeight - 100).clamp(0.0, max));
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = ref.watch(playerProvider);
    final c = ttColors(context);
    final theme = Theme.of(context);

    // 本面板经 OverlayEntry 插入，不在 MaterialApp 的 Material 子树里；
    // 行内 InkWell 需要 Material 祖先，缺了就整面板红色错误条。
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: 380,
        height: 420,
        decoration: BoxDecoration(
          color: Theme.of(context).cardTheme.color,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
            child: Row(
              children: [
                Text(
                  '播放队列',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(width: 8),
                Text('${player.queue.length} 首',
                    style: theme.textTheme.bodySmall),
                const Spacer(),
                TextButton(
                  onPressed: () =>
                      ref.read(playerProvider.notifier).clearQueue(),
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Expanded(
            child: player.queue.isEmpty
                ? const Center(
                    child: Text('队列为空', style: TextStyle(fontSize: 13)),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemExtent: _kRowHeight,
                    itemCount: player.queue.length,
                    itemBuilder: (context, i) {
                      final track = player.queue[i];
                      final isCurrent = i == player.index;
                      return _QueueRow(
                        track: track,
                        index: i,
                        isCurrent: isCurrent,
                      );
                    },
                  ),
          ),
        ],
      ),
      ),
    );
  }
}

class _QueueRow extends ConsumerWidget {
  const _QueueRow({
    required this.track,
    required this.index,
    required this.isCurrent,
  });

  final Track track;
  final int index;
  final bool isCurrent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return InkWell(
      hoverColor: c.surfaceHover,
      onTap: () => ref.read(playerProvider.notifier).playAt(index),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              // 当前曲目用音波图标替代序号。
              child: isCurrent
                  ? Icon(
                      Icons.graphic_eq_rounded,
                      size: 16,
                      color: c.accent,
                    )
                  : Text(
                      '${index + 1}',
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.textTheme.bodyMedium?.color,
                      ),
                    ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      // 正在播放红色，未播放黑色。
                      color: isCurrent
                          ? c.accent
                          : theme.textTheme.bodyMedium?.color,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${track.artist}${track.source.isEmpty ? '' : ' · ${track.source}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: isCurrent
                          ? c.accent
                          : theme.textTheme.bodyMedium?.color,
                    ),
                  ),
                ],
              ),
            ),
            if (isCurrent)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(
                  Icons.play_arrow_rounded,
                  size: 14,
                  color: c.accent,
                ),
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close, size: 16, color: c.muted),
              onPressed: () =>
                  ref.read(playerProvider.notifier).removeFromQueue(index),
            ),
          ],
        ),
      ),
    );
  }
}
