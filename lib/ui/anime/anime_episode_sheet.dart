/// 播放器内嵌的选集抽屉：线路选择卡片 + 该线路剧集网格（对齐 Kazumi）。
///
/// 语义与 Kazumi 一致：
/// - 「查看的线路」（_visibleLine）与「正在播放的线路」（scope.currentLine）分开；
///   切换查看线路只换下方剧集网格，不动正在播的画面；
/// - 只有点某一集才真正切线路播放（onPlay），此时抽屉收起；
/// - 每条线路独立编号（Kazumi 的 Road.data），网格里始终从「第 1 集」开始。
library;

import 'package:flutter/material.dart';

import '../../core/anime/road_logic.dart' show lineCount;
import '../../core/models/media.dart';
import '../../core/theme/app_theme.dart';
import 'anime_road_sheet.dart' show showAnimeRoadSheet;
import 'anime_watch_view.dart';

class AnimeEpisodeSheet extends StatefulWidget {
  const AnimeEpisodeSheet({super.key, this.episodeNumber});

  /// 集号解析（第 N 集），由调用方注入；缺省取列表内序号。
  final int Function(Episode)? episodeNumber;

  @override
  State<AnimeEpisodeSheet> createState() => _AnimeEpisodeSheetState();
}

class _AnimeEpisodeSheetState extends State<AnimeEpisodeSheet> {
  String _visibleLine = '';
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _showRoadPicker(List<String> lines) async {
    if (lines.length <= 1) return;
    final episodes = AnimeWatchScope.of(context).episodes;
    final counts = <int>[for (final line in lines) lineCount(episodes, line)];
    final picked = await showAnimeRoadSheet(
      context: context,
      title: '',
      lines: lines,
      counts: counts,
    );
    if (!mounted || picked == null) return;
    setState(() => _visibleLine = picked);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  Widget build(BuildContext context) {
    final scope = AnimeWatchScope.of(context);
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;

    // 查看线路：本地选中优先，否则跟随正在播放的线路。
    final activeLine = _visibleLine.isNotEmpty
        ? _visibleLine
        : scope.currentLine;
    final lines = scope.lines;
    final visible = <MapEntry<int, Episode>>[
      for (var i = 0; i < scope.episodes.length; i++)
        if (scope.episodes[i].line == activeLine)
          MapEntry(i, scope.episodes[i]),
    ];

    // 每条线路内的线内序号（1 起），各线路独立编号。
    final ordinal = <int, int>{};
    for (final entry in visible) {
      ordinal[entry.key] = ordinal.length + 1;
    }

    return Material(
      color: const Color(0xF21A1A1C),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 6, 6),
            child: Row(
              children: [
                const Text(
                  '选集',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${visible.length} 集',
                  style: const TextStyle(fontSize: 11.5, color: Colors.white54),
                ),
                const Spacer(),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: '收起',
                  icon: const Icon(Icons.close, size: 17, color: Colors.white70),
                  onPressed: () => AnimeWatchPanel.close(context),
                ),
              ],
            ),
          ),
          // 线路选择卡片（Kazumi 风格）：点开弹层，显示每条线路集数。
          if (lines.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Material(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _showRoadPicker(lines),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.alt_route_rounded,
                          size: 17,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                activeLine.isEmpty ? '默认线路' : activeLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                              Text(
                                '播放线路 · 共 ${lines.length} 条',
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: Colors.white54,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: Colors.white54,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: GridView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                childAspectRatio: 1.5,
              ),
              itemCount: visible.length,
              itemBuilder: (context, i) {
                final entry = visible[i];
                final selected = entry.key == scope.currentIndex;
                return _EpisodeCell(
                  number: widget.episodeNumber?.call(entry.value) ??
                      ordinal[entry.key] ?? (i + 1),
                  selected: selected,
                  accent: c.accent,
                  onTap: () => scope.onPlay(entry.key),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 单集格子：只显示集数，长标题交给 tooltip（4721 集时标题必然被截断）。
class _EpisodeCell extends StatelessWidget {
  const _EpisodeCell({
    required this.number,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final int number;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '第 $number 集',
      waitDuration: const Duration(milliseconds: 400),
      child: Material(
        color: selected ? accent : Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: Colors.white24,
          onTap: onTap,
          child: Center(
            child: Text(
              '$number',
              maxLines: 1,
              style: TextStyle(
                fontSize: 12,
                fontWeight:
                    selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : Colors.white70,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
