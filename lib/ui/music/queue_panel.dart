/// 播放队列弹出面板（QQ音乐式浮层）。
library;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/music/player_controller.dart';
import '../../core/theme/app_theme.dart';

class QueuePanel extends ConsumerWidget {
  const QueuePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final player = ref.watch(playerProvider);
    final c = ttColors(context);
    final theme = Theme.of(context);

    return Container(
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
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: player.queue.length,
                    itemBuilder: (context, i) {
                      final track = player.queue[i];
                      final isCurrent = i == player.index;
                      return ListTile(
                        dense: true,
                        selected: isCurrent,
                        selectedColor: c.accent,
                        leading: Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontSize: 12,
                            color: isCurrent ? c.accent : c.muted,
                          ),
                        ),
                        title: Text(
                          track.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                        subtitle: Text(
                          track.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          onPressed: () => ref
                              .read(playerProvider.notifier)
                              .removeFromQueue(i),
                        ),
                        onTap: () =>
                            ref.read(playerProvider.notifier).playAt(i),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
