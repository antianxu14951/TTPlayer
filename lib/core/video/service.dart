/// 视频多源并发搜索服务 —— 对应 core/video/service.py。
/// 源级并发（Future.wait）+ 单源死线 + 增量刷新 + 健康度上报。
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/app_database.dart';
import '../db/settings_store.dart';
import '../models/media.dart';
import '../net/http_client.dart';
import 'catalog_cache.dart';
import 'cms.dart';
import 'grouping.dart';

class VideoSearchState {
  const VideoSearchState({
    this.groups = const [],
    this.totalSources = 0,
    this.doneSources = 0,
    this.searching = false,
    this.keyword = '',
    this.error = '',
  });

  final List<VideoGroup> groups;
  final int totalSources;
  final int doneSources;
  final bool searching;
  final String keyword;
  final String error;

  bool get isEmpty => !searching && groups.isEmpty && error.isEmpty;

  VideoSearchState copyWith({
    List<VideoGroup>? groups,
    int? totalSources,
    int? doneSources,
    bool? searching,
    String? keyword,
    String? error,
  }) {
    return VideoSearchState(
      groups: groups ?? this.groups,
      totalSources: totalSources ?? this.totalSources,
      doneSources: doneSources ?? this.doneSources,
      searching: searching ?? this.searching,
      keyword: keyword ?? this.keyword,
      error: error ?? this.error,
    );
  }
}

class VideoSearchController extends Notifier<VideoSearchState> {
  final Map<String, List<MediaItem>> _bySource = {};
  List<VideoSource> _sources = [];
  Timer? _refreshDebounce;
  String _keyword = '';
  bool _filterAdult = true;
  int _generation = 0;

  @override
  VideoSearchState build() => const VideoSearchState();

  Future<void> search(String keyword, {bool filterAdult = true}) async {
    if (keyword.trim().isEmpty) return;
    final db = AppDatabase.instance;
    final settings = ref.read(settingsProvider).value;
    final timeoutMs = settings?.videoSourceTimeoutMs ?? 10000;
    final maxPages = settings?.videoSearchMaxPages ?? 5;
    _keyword = keyword;
    _filterAdult = filterAdult;
    _generation++;
    final gen = _generation;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    _sources = (await db.loadVideoSources())
        .where((s) =>
            s.enabled &&
            !(s.isAdult && filterAdult) &&
            (s.disabledUntil < now))
        .toList();

    _bySource.clear();
    state = VideoSearchState(
      totalSources: _sources.length,
      searching: true,
      keyword: keyword,
    );

    // 源级并发：每源独立死线，慢源不拖住整轮。
    await Future.wait(
      _sources.map((s) => _searchOne(s, keyword, timeoutMs, maxPages, gen)),
    );

    if (gen != _generation) return;
    state = VideoSearchState(
      groups: _aggregate(),
      totalSources: _sources.length,
      doneSources: _sources.length,
      searching: false,
      keyword: keyword,
    );
  }

  Future<void> _searchOne(VideoSource source, String keyword, int timeoutMs,
      int maxPages, int gen) async {
    try {
      final resp = await http
          .get(_cmsUrl(source.url, keyword, 1))
          .timeout(Duration(milliseconds: timeoutMs));
      if (gen != _generation) return;
      final items = parseSearchList(
        resp.data,
        source.id,
        filterAdult: _filterAdult,
        query: keyword,
      );
      if (items.isEmpty) return;

      // 首页成功后读 pagecount 并并行抓剩余页。
      final pagecount = parsePagecount(resp.data).clamp(1, maxPages);
      if (pagecount > 1) {
        await Future.wait([
          for (var pg = 2; pg <= pagecount; pg++)
            _fetchPage(source, keyword, pg, timeoutMs, gen),
        ]);
      }

      if (gen != _generation) return;
      _bySource[source.id] = items;
      await AppDatabase.instance.reportSourceSuccess(source.id);
      _scheduleRefresh(gen);
    } on DioException {
      _markFailure(source, gen);
    } catch (_) {
      _markFailure(source, gen);
    }
  }

  Future<void> _fetchPage(VideoSource source, String keyword, int page,
      int timeoutMs, int gen) async {
    try {
      final resp = await http
          .get(_cmsUrl(source.url, keyword, page))
          .timeout(Duration(milliseconds: timeoutMs));
      final items = parseSearchList(
        resp.data,
        source.id,
        filterAdult: _filterAdult,
        query: keyword,
      );
      if (gen == _generation && items.isNotEmpty) {
        final list = _bySource.putIfAbsent(source.id, () => []);
        list.addAll(items);
      }
    } catch (_) {
      // 后续页失败只丢页，不影响整源。
    }
  }

  String _cmsUrl(String base, String keyword, int page) {
    final sep = base.contains('?') ? '&' : '?';
    return '$base${sep}ac=videolist'
        '&wd=${Uri.encodeComponent(keyword)}&pg=$page';
  }

  Future<void> _markFailure(VideoSource source, int gen) async {
    if (gen != _generation) return;
    final failures = source.failures + 1;
    // 健康度阶梯：3 次停 30min → 6 次停 24h → 9 次长期停用。
    final nowMs = DateTime.now().millisecondsSinceEpoch.toDouble();
    double until = 0;
    if (failures >= 9) {
      until = 1e12;
    } else if (failures >= 6) {
      until = nowMs + const Duration(hours: 24).inMilliseconds;
    } else if (failures >= 3) {
      until = nowMs + const Duration(minutes: 30).inMilliseconds;
    }
    await AppDatabase.instance
        .reportSourceFailure(source.id, failures, disabledUntil: until);
    _scheduleRefresh(gen);
  }

  /// 250ms 防抖增量刷新：新源到达时卡片原地更新，不整页重建。
  void _scheduleRefresh(int gen) {
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(milliseconds: 250), () {
      final s = state;
      if (gen != _generation || !s.searching) return;
      state = s.copyWith(groups: _aggregate());
    });
  }

  List<VideoGroup> _aggregate() {
    final all = <MediaItem>[];
    _bySource.forEach((_, items) => all.addAll(items));
    return aggregateResults(all, keyword: _keyword);
  }

  /// 详情接口：返回 (条目, 线路名列表, 推荐线路分集)；HTML 兜底解析。
  Future<(MediaItem, List<String>, List<Episode>)?> fetchDetail(
      MediaItem item) async {
    var source =
        _sources.cast<VideoSource?>().firstWhere((s) => s!.id == item.source,
            orElse: () => null);
    if (source == null) {
      // 推荐/历史入口未经过 search()，_sources 为空 —— 从库补载后再找，
      // 否则点开推荐卡片会因找不到源而播放失败。
      final all = await AppDatabase.instance.loadVideoSources();
      _sources = all;
      source = all.cast<VideoSource?>().firstWhere(
            (s) => s!.id == item.source,
            orElse: () => null,
          );
    }
    if (source == null) return null;
    try {
      final sep = source.url.contains('?') ? '&' : '?';
      final endpoint =
          '${source.url}${sep}ac=videolist&ids=${Uri.encodeComponent(item.rawId)}';
      final resp = await http.get(endpoint);
      final detail = parseDetail(resp.data, source.id);
      if (detail != null) return detail;
      // vod_play_url 为空 → 抓详情页 HTML。
      final page = await http.get(source.detail.isEmpty ? source.url : source.detail);
      final eps = parseDetailPageHtml(page.data.toString(), endpoint, item.id);
      if (eps.isNotEmpty) return (item, <String>['详情页'], eps);
    } catch (_) {}
    return null;
  }
}

final videoSearchProvider =
    NotifierProvider<VideoSearchController, VideoSearchState>(
        VideoSearchController.new);

// ---------------------------------------------------------------------------
// 视频目录：缓存优先 + 每日更新；分类直接使用条目自带的 category 字段。
// ---------------------------------------------------------------------------

const String kVideoCatalogKey = 'latest';

/// 从条目 category 字段（CMS type_name）统计出的分类。
class VideoCategoryInfo {
  const VideoCategoryInfo({
    required this.key,
    required this.label,
    required this.count,
  });

  /// 分类键与展示名都直接用数据里的类型名，不再做人为映射。
  final String key;
  final String label;
  final int count;
}

/// 目录状态：[items] 来自缓存或最新网络结果，[refreshing] 表示后台更新中。
class VideoCatalog {
  const VideoCatalog({
    this.items = const <MediaItem>[],
    this.updatedAt = 0,
    this.refreshing = false,
  });

  final List<MediaItem> items;
  final double updatedAt;
  final bool refreshing;

  VideoCatalog copyWith({
    List<MediaItem>? items,
    double? updatedAt,
    bool? refreshing,
  }) {
    return VideoCatalog(
      items: items ?? this.items,
      updatedAt: updatedAt ?? this.updatedAt,
      refreshing: refreshing ?? this.refreshing,
    );
  }

  /// 按数据自带的 category 字段统计所有类型，数量多的排前面。
  List<VideoCategoryInfo> categories() {
    final counts = <String, int>{};
    for (final item in items) {
      final c = item.category.trim();
      if (c.isEmpty) continue;
      counts[c] = (counts[c] ?? 0) + 1;
    }
    final list = counts.entries
        .map((e) => VideoCategoryInfo(key: e.key, label: e.key, count: e.value))
        .toList();
    list.sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : a.label.compareTo(b.label);
    });
    return list;
  }

  List<MediaItem> itemsOf(String category) =>
      items.where((e) => e.category.trim() == category).toList();
}

/// 目录控制器：先给出缓存，缓存过期时再后台刷新并写回数据库。
class VideoCatalogController extends AsyncNotifier<VideoCatalog> {
  bool _refreshing = false;
  bool _disposed = false;
  VideoCatalog _last = const VideoCatalog();

  @override
  Future<VideoCatalog> build() async {
    ref.onDispose(() => _disposed = true);
    final entry =
        await AppDatabase.instance.loadVideoCatalog(kVideoCatalogKey);
    final catalog = VideoCatalog(
      items: entry?.items ?? const <MediaItem>[],
      updatedAt: entry?.updatedAt ?? 0,
    );
    _last = catalog;
    // 微任务里再触发刷新，避免 build 尚未完成时触碰 state。
    if (entry == null || entry.items.isEmpty || !entry.isToday()) {
      unawaited(Future.microtask(() => refresh(force: true)));
    }
    return catalog;
  }

  /// [force] 用于用户手动刷新：即使当天缓存也算过期。
  Future<void> refresh({bool force = false}) async {
    if (_refreshing) return;
    if (!force) {
      final cached =
          await AppDatabase.instance.loadVideoCatalog(kVideoCatalogKey);
      if (cached != null && cached.items.isNotEmpty && cached.isToday()) {
        return;
      }
    }
    _refreshing = true;
    _setRefreshing(true);
    try {
      final items = await _fetchLatest();
      if (items.isEmpty) return; // 拉取失败保留旧缓存，不写空数据。
      final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
      await AppDatabase.instance.saveVideoCatalog(VideoCatalogEntry(
        key: kVideoCatalogKey,
        items: items,
        updatedAt: now,
      ));
      _last = VideoCatalog(items: items, updatedAt: now);
      if (!_disposed) state = AsyncData(_last);
    } finally {
      _refreshing = false;
      _setRefreshing(false);
    }
  }

  /// 用字段记录最新状态，避免 build 期间读取尚未初始化的 state。
  void _setRefreshing(bool value) {
    if (_disposed) return;
    _last = _last.copyWith(refreshing: value);
    state = AsyncData(_last);
  }

  /// 从健康源并发抓最新两页，供推荐与分类共用。
  Future<List<MediaItem>> _fetchLatest() async {
    final settings = ref.read(settingsProvider).value;
    final timeoutMs = settings?.videoSourceTimeoutMs ?? 10000;
    final filterAdult = settings?.videoFilterAdult ?? true;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final sources = (await AppDatabase.instance.loadVideoSources())
        .where((s) =>
            s.enabled &&
            !(s.isAdult && filterAdult) &&
            (s.disabledUntil < now))
        .take(6)
        .toList();
    if (sources.isEmpty) return const <MediaItem>[];

    final lists = await Future.wait(sources.map((s) async {
      final items = <MediaItem>[];
      for (final page in const [1, 2]) {
        try {
          final sep = s.url.contains('?') ? '&' : '?';
          final resp = await http
              .get('${s.url}${sep}ac=videolist&pg=$page')
              .timeout(Duration(milliseconds: timeoutMs));
          items.addAll(
              parseSearchList(resp.data, s.id, filterAdult: filterAdult));
        } catch (_) {
          // 单页失败不影响其它源 / 页。
        }
      }
      return items;
    }));
    return [for (final list in lists) ...list];
  }
}

final videoCatalogProvider =
    AsyncNotifierProvider<VideoCatalogController, VideoCatalog>(
        VideoCatalogController.new);

/// 推荐：从缓存/最新目录聚合取前 24 部（多源命中优先）。
final videoRecommendProvider = Provider<List<VideoGroup>>((ref) {
  final catalog = ref.watch(videoCatalogProvider).valueOrNull;
  if (catalog == null || catalog.items.isEmpty) return const <VideoGroup>[];
  return aggregateResults(catalog.items).take(24).toList();
});

/// 分类列表：直接取数据里 category 字段的全部取值。
final videoCategoriesProvider = Provider<List<VideoCategoryInfo>>((ref) {
  return ref.watch(videoCatalogProvider).valueOrNull?.categories() ??
      const <VideoCategoryInfo>[];
});

/// 某分类的片单：按 category 字段过滤后聚合。
final videoCategoryItemsProvider =
    Provider.family<List<VideoGroup>, String>((ref, key) {
  final catalog = ref.watch(videoCatalogProvider).valueOrNull;
  if (catalog == null) return const <VideoGroup>[];
  final items = catalog.itemsOf(key);
  if (items.isEmpty) return const <VideoGroup>[];
  return aggregateResults(items).take(48).toList();
});

/// 观看历史：读本地 video_history 表（由播放链路写入）。
final videoHistoryProvider = FutureProvider<List<VideoHistoryEntry>>((ref) async {
  return AppDatabase.instance.loadVideoHistory();
});
