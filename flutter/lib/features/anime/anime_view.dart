/// 动漫界面：搜索态（规则命中 + Bangumi 放送日历）↔ 观看态。
library;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/anime/service.dart';
import '../../core/db/app_database.dart';
import '../../core/models/media.dart';
import '../../core/net/proxy_server.dart';
import '../../core/theme/app_theme.dart';
import '../../shared/widgets.dart';

class AnimeView extends ConsumerStatefulWidget {
  const AnimeView({super.key});

  @override
  ConsumerState<AnimeView> createState() => _AnimeViewState();
}

class _AnimeViewState extends ConsumerState<AnimeView> {
  bool _inWatch = false;
  String _title = '';
  String _mediaId = '';
  List<Episode> _episodes = [];
  int _currentIndex = -1;
  String _hint = '';

  final Player _player = Player();
  late final VideoController _videoController = VideoController(_player);

  @override
  void initState() {
    super.initState();
    _player.stream.completed.listen((completed) {
      // 连播下一集。
      if (completed &&
          _currentIndex >= 0 &&
          _currentIndex + 1 < _episodes.length) {
        _play(_currentIndex + 1);
      }
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _openHit(AnimeHit hit) async {
    final ctrl = ref.read(animeSearchProvider.notifier);
    setState(() {
      _title = hit.name;
      _mediaId = 'anime_${hit.name}_${hit.rule.name}';
      _hint = '正在解析分集…';
      _inWatch = true;
    });
    final episodes = await ctrl.fetchEpisodes(hit, _mediaId);
    if (!mounted) return;
    setState(() {
      _episodes = episodes;
      _hint = episodes.isEmpty ? '该规则未解析到分集' : '';
    });
    if (episodes.isNotEmpty) {
      _play(0);
    }
  }

  Future<void> _play(int index) async {
    if (index < 0 || index >= _episodes.length) return;
    final ep = _episodes[index];
    setState(() {
      _currentIndex = index;
      _hint = '正在加载：${ep.title}';
    });
    await _player.open(Media(proxyServer.proxyUrl(ep.url)));
    await _player.play();
    if (mounted) setState(() => _hint = '');
  }

  Future<void> _back() async {
    await _player.pause();
    if (_currentIndex >= 0 && _episodes.isNotEmpty) {
      await AppDatabase.instance.saveProgress(MediaProgress(
        kind: MediaKind.anime,
        mediaId: _mediaId,
        episodeId: _episodes[_currentIndex].id,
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
          ? _AnimeWatch(
              key: ValueKey('anime_watch'),
              title: _title,
              episodes: _episodes,
              currentIndex: _currentIndex,
              controller: _videoController,
              hint: _hint,
              onPlay: _play,
              onBack: _back,
            )
          : _AnimeSearch(
              key: ValueKey('anime_search'),
              onOpen: _openHit,
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// 搜索态
// ---------------------------------------------------------------------------

class _AnimeSearch extends ConsumerStatefulWidget {
  const _AnimeSearch({super.key, required this.onOpen});

  final void Function(AnimeHit) onOpen;

  @override
  ConsumerState<_AnimeSearch> createState() => _AnimeSearchState();
}

class _AnimeSearchState extends ConsumerState<_AnimeSearch> {
  final _controller = TextEditingController();
  List<List<BangumiItem>>? _calendar;
  bool _calendarLoading = true;

  @override
  void initState() {
    super.initState();
    BangumiCalendar.instance.calendar().then((weeks) {
      if (mounted) {
        setState(() {
          _calendar = weeks;
          _calendarLoading = false;
        });
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static const _weekdayNames = [
    '周一', '周二', '周三', '周四', '周五', '周六', '周日',
  ];

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(animeSearchProvider);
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
                    hintText: '搜索番剧（Kazumi 规则）',
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                  onSubmitted: (v) => ref
                      .read(animeSearchProvider.notifier)
                      .search(v),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: state.searching
                    ? null
                    : () => ref
                        .read(animeSearchProvider.notifier)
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
          const SizedBox(height: 8),
          if (state.error.isNotEmpty)
            Text('搜索失败：${state.error}',
                style: TextStyle(fontSize: 12.5, color: c.accent)),
          Expanded(
            child: state.results.isNotEmpty
                ? ListView.builder(
                    itemCount: state.results.length,
                    itemBuilder: (context, i) {
                      final hit = state.results[i];
                      return ListTile(
                        leading: Icon(
                          Icons.animation_outlined,
                          size: 22,
                          color: c.accent,
                        ),
                        title: Text(
                          hit.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                        subtitle: Text(
                          '来源：${hit.rule.name}',
                          style: theme.textTheme.bodySmall,
                        ),
                        trailing: const Icon(Icons.chevron_right, size: 18),
                        onTap: () => widget.onOpen(hit),
                      );
                    },
                  )
                : _calendarLoading
                    ? ListView(
                        children: const [
                          Padding(
                            padding: EdgeInsets.symmetric(vertical: 6),
                            child: SkeletonBlock(height: 120),
                          ),
                          Padding(
                            padding: EdgeInsets.symmetric(vertical: 6),
                            child: SkeletonBlock(height: 120),
                          ),
                        ],
                      )
                    : (_calendar == null || _calendar!.isEmpty)
                        ? EmptyState(
                            icon: Icons.animation_outlined,
                            title: '搜索番剧，或查看放送日历',
                            subtitle: '在设置中导入 Kazumi 规则后即可聚合搜索',
                          )
                        : _BangumiCalendarView(
                            weeks: _calendar!,
                            weekdayNames: _weekdayNames,
                          ),
          ),
        ],
      ),
    );
  }
}

class _BangumiCalendarView extends StatelessWidget {
  const _BangumiCalendarView({
    required this.weeks,
    required this.weekdayNames,
  });

  final List<List<BangumiItem>> weeks;
  final List<String> weekdayNames;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = DateTime.now().weekday;
    return ListView.separated(
      itemCount: weeks.length,
      separatorBuilder: (_, __) => const SizedBox(height: 14),
      itemBuilder: (context, i) {
        final items = weeks[i];
        if (items.isEmpty) return const SizedBox.shrink();
        final isToday = (i + 1) == today;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  weekdayNames[i.clamp(0, 6)],
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: isToday ? const Color(0xFFF5513A) : null,
                  ),
                ),
                if (isToday) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF5513A),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      '今天',
                      style: TextStyle(
                          fontSize: 10,
                          color: Colors.white,
                          fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (context, j) {
                  final item = items[j];
                  return Container(
                    width: 110,
                    decoration: BoxDecoration(
                      color: Theme.of(context).cardTheme.color,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: ttColors(context).border),
                    ),
                    child: Column(
                      children: [
                        Expanded(
                          child: CoverImage(
                            source: item.cover,
                            width: double.infinity,
                            radius: 12,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: Text(
                            item.nameCn.isEmpty
                                ? item.name
                                : item.nameCn,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11, height: 1.25),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// 观看态
// ---------------------------------------------------------------------------

class _AnimeWatch extends StatelessWidget {
  const _AnimeWatch({
    super.key,
    required this.title,
    required this.episodes,
    required this.currentIndex,
    required this.controller,
    required this.hint,
    required this.onPlay,
    required this.onBack,
  });

  final String title;
  final List<Episode> episodes;
  final int currentIndex;
  final VideoController controller;
  final String hint;
  final void Function(int) onPlay;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final theme = Theme.of(context);
    return Column(
      children: [
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration:
              BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back, size: 20),
                onPressed: onBack,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      theme.textTheme.titleMedium?.copyWith(fontSize: 15),
                ),
              ),
              Text(
                episodes.isEmpty
                    ? '无分集'
                    : '${currentIndex + 1}/${episodes.length} 集',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
              Container(
                width: 250,
                decoration:
                    BoxDecoration(border: Border(left: BorderSide(color: c.border))),
                child: GridView.builder(
                  padding: const EdgeInsets.all(10),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 1.7,
                  ),
                  itemCount: episodes.length,
                  itemBuilder: (context, i) {
                    final selected = i == currentIndex;
                    return FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor:
                            selected ? c.accent : c.surfaceAlt,
                        foregroundColor: selected ? Colors.white : null,
                        padding: EdgeInsets.zero,
                      ),
                      onPressed: () => onPlay(i),
                      child: Text(
                        episodes[i].title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
