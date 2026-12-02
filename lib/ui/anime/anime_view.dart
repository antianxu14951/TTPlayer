/// 动漫界面：主页（推荐 / 分类 / 搜索结果 / 观看历史）↔ 观看态。
///
/// 页面结构对齐视频模块：推荐与分类来自 Bangumi（缓存优先、按天更新），
/// 历史来自本地 anime_history 表；点卡片自动聚合规则搜索并进入观看态。
library;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/anime/anime_info.dart';
import '../../core/anime/line_quality.dart';
import '../../core/anime/road_logic.dart';
import '../../core/anime/rule_config.dart';
import '../../core/anime/rule_engine.dart';
import '../../core/anime/service.dart';
import '../../core/anime/video_resolver.dart'
    show
        ResolvedAnimeVideo,
        AnimePlaySource,
        httpAnimePlaySources,
        webviewAnimePlaySources;
import '../../core/db/app_database.dart';
import '../../core/db/settings_store.dart';
import '../../core/models/anime_rule.dart';
import '../../core/models/media.dart';
import '../../core/theme/app_theme.dart';
import '../common/search_history_bar.dart';
import '../common/widgets.dart';
import '../shell/background_layer.dart';
import '../shell/watch_bar.dart';
import 'anime_detail_view.dart';
import 'anime_player_controls.dart' show kAnimeVolumeSettingKey;
import 'anime_road_sheet.dart';
import 'anime_watch_stage.dart';


/// 「这条候选试播的结果」。
///
/// 之前 `onCandidate` 只回 bool，[_pairSources] 只能靠实例字段 `_lastPlayerError`
/// 推断「是不是刚试过就失败」—— 那是个**全局**字段，于是第一条失败之后，
/// 同批剩下的、乃至后面嗅探到的正片地址，全被顺手盖章「播不了」，连试都不试。
/// 用户看到的就是「选了线路/选了源，还是播不出来」。
enum _CandidateOutcome {
  /// 播上了。
  played,

  /// 刚刚亲自试过，播不上（此刻的 `_lastPlayerError` 才是这条的错误）。
  failed,
}

/// 探测通道的结果分发刻意不用 `Future.any` + `List.remove`：
/// `Future.any` 只返回解析值（不是 Future 本身），`List.remove(结果)` 是 no-op，
/// 已完成的 Future 会永远留在列表里被反复选中，形成紧循环饿死 UI 帧，
/// 表现就是"点进去一直转圈 / 整个界面卡死"。
/// 两条探测链路统一用 StreamController 逐条推送：每条 Future 的 then 只触发一次，
/// 全部完成后关闭流，天然收敛。

const List<String> _weekdayNames = [
  '', '周一', '周二', '周三', '周四', '周五', '周六', '周日',
];

class AnimeView extends ConsumerStatefulWidget {
  const AnimeView({super.key});

  @override
  ConsumerState<AnimeView> createState() => _AnimeViewState();
}

class _AnimeViewState extends ConsumerState<AnimeView> {
  _HomeTab _tab = _HomeTab.recommend;
  bool _inWatch = false;

  /// 详情页（Kazumi 的 InfoPage）：番剧信息 + 所有命中该番的规则，可展开选集。
  bool _inDetail = false;

  /// 详情页展示的番剧信息：入口自带的封面/评分先显示，Bangumi 的简介/
  /// 年份/标签异步补上（见 [_loadDetailInfo]）。
  AnimeInfo _detailInfo = const AnimeInfo(name: '');

  List<AnimeSourceEntry> _detailSources = const <AnimeSourceEntry>[];

  /// 源搜索进度：还剩几条规则在搜 / 一共几条。
  int _detailSearching = 0;
  int _detailTotal = 0;

  /// 搜索阶段就没响应的站点数（站点挂了/被墙/改版），
  /// 详情页底部如实说明，避免用户以为"源就只有这么多"。
  int _detailUnavailable = 0;

  String _title = '';
  String _cover = '';
  String _mediaId = '';
  AnimeHit? _currentHit;
  List<Episode> _episodes = [];
  List<String> _lines = const <String>[];

  /// 当前生效线路（等于 Kazumi 的 selectedEpisode.road）。
  /// 连播、选集、换线路都以它为准，不再跨线路串集。
  String _currentLine = '';

  int _currentIndex = -1;
  String _hint = '';

  /// 播放地址解析中（与 [_hint] 分开：解析中要显示转圈，失败只显示文案）。
  bool _resolving = false;

  /// 正在播的源地址；空串表示还没定。
  String _playingUrl = '';

  /// mpv 最近一次报的错误原文。
  ///
  /// 对齐 Kazumi 的 `player.stream.error` + `PlayerErrorMapper`：播不了的时候
  /// 必须说清楚是 403 还是解不动，否则用户只看到"播不了"三个字，
  /// 分不清是线路死了、还是地址对但被防盗链挡了。
  String _lastPlayerError = '';

  /// 解析代际：快速连点切集时，旧请求的结果必须丢弃，
  /// 否则后返回的慢请求会把先点的集覆盖掉。
  int _playToken = 0;

  /// 进播放页前的准备进度（搜索规则 + 解析分集 + 探测线路）：此时仍留在首页，
  /// 用这条文案告诉用户正在做什么，避免"点了没反应"。
  String _preparing = '';

  /// 全局防重入开关，对齐 Kazumi 的 `dialogs.isRunning`：
  /// 点击任一动漫的第一时间置 true 并弹全屏 loading 遮罩，拦截所有点击，
  /// 直到线路加载完（含推荐卡片的 findHit 前置搜索）才复位。
  bool _busy = false;

  /// 打开代际：连续点不同番剧时，旧请求的解析/探测结果必须整批丢弃。
  int _openToken = 0;

  /// 本集已自动换过几次站点（防无限兜底）。
  ///
  /// 用户点的是「这部番」，不是某个具体站点。当前站点取不到地址时替他换站，
  /// 比丢一句"没有解析出可播放地址"有用得多 —— 后者正是本模块长期
  /// "动漫播不了"的观感来源：规则表里死站占多数，点到死站就等于播不了。
  ///
  /// 上限 2 次：再多就是拿用户的等待时间赌一个大概率同样死掉的站。
  int _fallbackDepth = 0;

  /// 本轮播放里已确认取不到内容的规则名，换站时不再重复尝试。
  final Set<String> _deadRules = <String>{};

  /// 线路测速会话缓存（key = mediaId，含规则名，换站就是另一条源）。
  ///
  /// 缓存的理由：播放中反复开关「线路」面板时不该重复打请求；
  /// 同一条源的分集页响应速度一分钟内不会变。
  final Map<String, AnimeLineProbe> _lineProbes = <String, AnimeLineProbe>{};

  /// 最多保留几条源的测速结论（再多也没人回头看）。
  static const int _lineProbeCacheLimit = 4;

  /// 拿到（或新建并启动）某条源的线路测速会话。
  ///
  /// 立即返回、后台跑：面板先出线路列表，结论流式回填。
  AnimeLineProbe _lineProbeFor(String mediaId, List<Episode> episodes, AnimeRule rule) {
    final cached = _lineProbes[mediaId];
    if (cached != null) return cached;
    final cfg = RuleExecutionConfig.fromAnimeRule(rule);
    final probe = AnimeLineProbe(
      episodes: episodes,
      ruleHeaders: cfg.headers,
      userAgent: cfg.userAgent,
      referer: cfg.referer.isEmpty ? '${cfg.baseUrl}/' : cfg.referer,
    );
    // 简单的容量控制：超了就先丢掉最早的一条（它可能还在跑，dispose 会静默它）。
    if (_lineProbes.length >= _lineProbeCacheLimit) {
      final oldest = _lineProbes.keys.first;
      _lineProbes.remove(oldest)?.dispose();
    }
    _lineProbes[mediaId] = probe;
    unawaited(probe.start());
    return probe;
  }


  // 播放地址解析：_play 里 HTTP 正则与 webview 嗅探并行跑，谁先出可用地址谁上。

  /// 与视频模块完全一致的 libmpv 配置：直连 HLS 需要 httpproxy 白名单 + lavf demuxer。
  ///
  /// 【2026-12-01 复盘】这里曾额外加 `demuxer-lavf-probe-info=nostreams`
  /// （本意是"不等探测流信息，起播更快"），实际后果是 libavformat 不再解析
  /// 流信息：HLS 的时长恒为 0、流类型判不出来，而 [_tryPlay] 恰恰拿时长当
  /// 唯一判据 —— 于是**每条线路都被判定"播不了"**，用户看到的就是
  /// "线路加载出来了但一个都放不出来"。视频模块从来没设这个属性，
  /// 一直正常。配置必须与已验证可播的视频模块保持一致，不要再自作聪明优化。
  ///
  /// 【同样禁止】照抄 Kazumi 的 `demuxer-lavf-format=hls`：
  /// 在它的自编译 libmpv 上成立，在 pub 版 `media_kit_libs_windows_video`
  /// 装的 libmpv 上会让 HLS 永远 buffering（时长恒 0、无报错、不超时）。
  /// 地址格式一律交给 lavf 自己按 `#EXTM3U` 嗅探。
  Player _createPlayer() {
    final p = Player(
      configuration: const PlayerConfiguration(
        protocolWhitelist: [
          'udp', 'rtp', 'tcp', 'tls', 'data', 'file',
          'http', 'https', 'crypto', 'httpproxy',
        ],
      ),
    );
    final native = p.platform;
    if (native is NativePlayer) {
      const props = <String, String>{
        'cache': 'yes',
        'demuxer': 'lavf',
        'cache-on-disk': 'no',
        'demuxer-readahead-secs': '10',
        'cache-secs': '30',
      };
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
  void initState() {
    super.initState();
    unawaited(_restoreAnimeVolume());
    // 把 mpv 的错误留下来：判失败时要能告诉用户是 403 / 404 / 解不动。
    _player.stream.error.listen((e) {
      if (e.isEmpty) return;
      _lastPlayerError = e;
      debugPrint('[anime-play] mpv error: $e');
    });
    _player.stream.completed.listen((completed) {
      if (!completed || _currentIndex < 0) return;
      // 连播只走当前线路的下一集，本线路最后一集就停，绝不串到别的线路。
      final next = siblingInLine(_episodes, _currentIndex, 1);
      if (next >= 0) _play(next);
    });
  }

  /// mpv 错误原文 → 一句人话（Kazumi `PlayerErrorMapper` 的最小版）。
  ///
  /// 只做"能定位问题"的归类，不追求把 mpv 日志翻全：
  /// 用户真正需要区分的是「地址取不到」「被站点挡了」「拿到的不是视频」。
  static String _friendlyPlayerError(String raw) {
    if (raw.isEmpty) return '';
    final s = raw.toLowerCase();
    if (s.contains('403') || s.contains('forbidden')) {
      return '被站点拒绝（403），通常是 Referer/UA 不对或需要登录';
    }
    if (s.contains('404') || s.contains('not found')) {
      return '地址已失效（404）';
    }
    if (s.contains('timed out') || s.contains('timeout')) {
      return '连接超时';
    }
    if (s.contains('failed to open') ||
        s.contains('unrecognized file format') ||
        s.contains('could not open')) {
      return '拿到的地址不是可解析的视频流';
    }
    // 其它错误只截取首行，避免把整段 mpv 日志糊到界面。
    final first = raw.split('\n').first.trim();
    return first.length <= 48 ? first : '${first.substring(0, 48)}…';
  }

  /// 恢复上次的动漫音量（media_kit 范围 0~100）。
  ///
  /// 与视频模块分开存（`anime_volume` / `video_volume`）：两者内容类型不同，
  /// 用户很可能给动漫留一个更低的音量。读不到就用默认 100，不阻塞播放。
  Future<void> _restoreAnimeVolume() async {
    try {
      final raw = await AppDatabase.instance.loadSettings();
      final saved = raw[kAnimeVolumeSettingKey];
      final v = saved is num ? saved.toDouble().clamp(0.0, 100.0) : 100.0;
      if (!mounted) return;
      await _player.setVolume(v);
    } catch (_) {
      // 忽略：读不到设置就用默认音量。
    }
  }

  @override
  void dispose() {
    unawaited(_saveProgress());
    if (_currentHit != null && _currentIndex >= 0) {
      unawaited(_saveHistory(_currentIndex));
    }
    // 兜底：从观看态直接切走时恢复背景层、清空标题栏观看信息。
    ref.read(backgroundHiddenProvider.notifier).state = false;
    ref.read(watchBarProvider.notifier).state = null;
    for (final probe in _lineProbes.values) {
      probe.dispose();
    }
    _lineProbes.clear();
    _player.dispose();
    super.dispose();
  }

  /// 所有动漫点击的统一入口，对齐 Kazumi 的 `dialogs.run` + `dialogs.isRunning`：
  ///
  /// - 点击第一时间置 [_busy] 并弹全屏 loading 遮罩，拦截一切重复点击；
  /// - [resolveHit] 负责把"推荐卡片 / 搜索结果 / 历史记录"解析成 [AnimeHit]
  ///   （Bangumi 推荐要 findHit，历史要 loadAnimeRules，都在遮罩内进行）；
  /// - 拿到 hit 后解析分集 + 探测线路，全程遮罩不消失；
  /// - 加载完成 → 关闭遮罩 → 弹线路框 → 用户选定后才进播放页；
  /// - [try/finally] 保证任何失败路径都复位 [_busy]、清空 [_preparing]。
  Future<void> _beginOpen({
    required Future<AnimeHit?> Function() resolveHit,
    required String busyLabel,
    String cover = '',
    int? startEpisode,
  }) async {
    if (_busy) return; // Kazumi: if (dialogs.isRunning) return;
    final token = ++_openToken;
    // 切番即销毁旧播放：上一部番可能还有在飞的取址/试播任务（或被
    // 后台换站重试拉起来的播放）。这里再作废一次 _playToken 并卸载
    // 媒体，双保险保证新番加载期间绝不会响起旧番的声音。
    // 正常路径 _back() 已 stop 过；这两行兜住绕过 _back 的路径。
    // 用 stop() 而不是 dispose 重建：卸载媒体 + 断网络流的语义已等同
    // "销毁当前播放内容"，而 dispose 会连 VideoController / libmpv
    // 一起重来，成本高且无必要。
    ++_playToken;
    unawaited(_player.stop());
    bool stale() => !mounted || token != _openToken;

    setState(() {
      _busy = true;
      _preparing = busyLabel;
    });
    try {
      final hit = await resolveHit();
      if (stale()) return;
      if (hit == null) return; // resolveHit 自己负责失败提示
      await _loadAndPickRoad(
        hit,
        cover: cover,
        startEpisode: startEpisode,
        token: token,
        stale: stale,
      );
    } finally {
      // 无论成功/失败/取消，遮罩与防重入开关都必须复位。
      if (mounted) {
        setState(() {
          _busy = false;
          _preparing = '';
        });
      }
    }
  }

  /// 已知 hit：解析分集 + 探测线路 + 弹线路框 + 进播放页。
  /// 由 [_beginOpen] 调用，遮罩在整个过程中保持可见。
  Future<void> _loadAndPickRoad(
    AnimeHit hit, {
    required String cover,
    required int? startEpisode,
    required int token,
    required bool Function() stale,
  }) async {
    final ctrl = ref.read(animeSearchProvider.notifier);
    // 新番开启：兜底计数与"死站"名单都归零，否则上一部番试过的站会被误封。
    _fallbackDepth = 0;
    _deadRules.clear();
    // 这条链路（历史续播）不经过详情页，清空详情来源，
    // 否则从播放页返回会落到上一部番的详情列表上。
    _detailSources = const <AnimeSourceEntry>[];
    setState(() {
      _title = hit.name;
      _cover = cover;
      _mediaId = 'anime_${hit.name}_${hit.rule.name}';
      _currentHit = hit;
      _episodes = const <Episode>[];
      _lines = const <String>[];
      _currentIndex = -1;
      _preparing = '正在解析「${hit.name}」的分集…';
    });
    final episodes = await ctrl.fetchEpisodes(hit, _mediaId);
    if (stale()) return;

    final lines = collectLines(episodes);
    final brief = lineBrief(episodes);
    final counts = <int>[
      for (final line in lines) brief[line]?.count ?? 0,
    ];
    final episodeError = ref.read(animeSearchProvider).episodeError;
    if (episodes.isEmpty) {
      setState(() {
        _episodes = const <Episode>[];
        _lines = const <String>[];
        _hint = episodeError.isNotEmpty ? episodeError : '该规则未解析到分集';
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_hint.isEmpty ? '未解析到分集' : _hint)),
        );
      }
      return;
    }

    if (!mounted) return;
    // 线路已解析完毕。面板**不再**先弹出来让用户干等测速 —— 但也不直接进播放页。
    //
    // 先跑一轮线路测速（见 line_quality.dart：只测网通不通、多久，不判能不能播），
    // 给它 1.4 秒预算：多数站的分集页 1s 内就回来，面板一打开「推荐」已经挂上，
    // 用户按回车就走；超时也照常弹，结论后续流式回填，绝不把用户锁在遮罩里。
    final probe = _lineProbeFor(_mediaId, episodes, hit.rule);
    setState(() => _preparing = '正在测速，为你挑最快的线路…');
    await probe.lead();
    if (stale() || !mounted) return;
    setState(() => _preparing = '');

    // 无论几条线路都必须由用户确认：加载完线路直接进播放页，
    // 用户既看不到加载结果也没有选择权（单线路时尤其像"自己跳进去了"）。
    // 唯一例外是"默认高亮"——那不是替用户决定，而是把测速结论摆到他手边：
    // 没有测速数据时不预选任何线路，有结论时预选最快的那条。
    final picked = await showAnimeRoadSheet(
      context: context,
      title: hit.name,
      lines: lines,
      counts: counts,
      quality: probe,
    );
    if (stale()) return;
    // 取消 = 留在首页，不进入播放页。
    if (picked == null) return;
    final chosenLine = picked;

    // 用户已定线路，此刻才进入观看态。
    setState(() {
      _episodes = episodes;
      _lines = lines;
      _currentLine = chosenLine;
      _hint = '';
      _inWatch = true;
    });
    ref.read(backgroundHiddenProvider.notifier).state = true;
    ref.read(watchBarProvider.notifier).state = WatchBarInfo(
      title: hit.name,
      subtitle: hit.rule.name,
      episodeCount: episodes.length,
      onBack: _back,
    );

    // 历史续播：若记录的集正好属于所选线路就直接续播，否则落回该线路首集。
    final resolved = resumeInLine(episodes, chosenLine, startEpisode);
    if (resolved >= 0) _play(resolved);
  }

  /// 搜索结果点击：进详情页，并把用户点的这条规则作为首选项。
  ///
  /// 之前这里是「拿到一条命中就解析它自己的分集、弹线路框、直接开播」——
  /// 用户看到的"源"只有那条规则内部的 2 条线路，同一个番在别的站上有多少、
  /// 各多少集完全看不到（Kazumi 的 InfoPage 是把所有规则并列成源列表）。
  Future<void> _openHit(
    AnimeHit hit, {
    String cover = '',
    int? startEpisode,
  }) =>
      _openDetail(
        name: hit.name,
        cover: cover,
        preset: hit,
      );

  /// 聚合搜索：所有启用规则并行搜同一部番，命中的各自成为详情页里的一条「源」。
  ///
  /// [preset] 是用户点进来的那条命中（搜索页已经知道规则 + sourceId），
  /// 直接放在列表第一位，避免"点了却因为该规则这次搜索失败而从列表消失"。
  Future<void> _openDetail({
    required String name,
    String cover = '',
    String altName = '',
    double score = 0,
    AnimeHit? preset,
  }) async {
    if (_busy) return;
    final kw = name.trim();
    if (kw.isEmpty) return;
    final token = ++_openToken;
    bool stale() => !mounted || token != _openToken;

    setState(() {
      _busy = true;
      _preparing = '正在搜索「$kw」的全部来源…';
    });
    try {
      final rules = (await AppDatabase.instance.loadAnimeRules())
          .where((r) => r.enabled)
          .toList();
      if (stale()) return;

      final entries = <AnimeSourceEntry>[];
      if (preset != null) {
        entries.add(AnimeSourceEntry(
          rule: preset.rule,
          name: preset.name,
          sourceId: preset.sourceId,
        ));
      }
      setState(() {
        // 入口信息先上屏：推荐页/搜索页已经知道封面与评分，
        // 简介等 Bangumi 返回后再补，不让用户对着空卡片等网络。
        _detailInfo = AnimeInfo(
          name: kw,
          cover: cover,
          altName: altName,
          score: score,
        );
        _detailSources = List<AnimeSourceEntry>.of(entries);
        _detailTotal = rules.length;
        _detailSearching = rules.length;
        _detailUnavailable = 0;
        // 立刻进详情页：源是边搜边往上冒的，用户不该对着全屏遮罩干等
        // 十几条规则挨个超时。页面顶部自带「正在搜索来源… 3/18」进度。
        _inDetail = true;
        _inWatch = false;
        _busy = false;
        _preparing = '';
      });
      // 番剧简介/年份/标签：独立请求，失败只是少一段简介，不影响源列表。
      unawaited(_loadDetailInfo(kw, token));

      final engine = AnimeRuleEngine();
      final lower = kw.toLowerCase();
      var done = 0;
      void tick() {
        done++;
        if (!stale()) setState(() => _detailSearching = rules.length - done);
      }

      // 【2026-12-02 用户反馈「线路加载太慢」】原来是「每批 8 条、批间 await
      // 串行」：只要某一批里有一个死站，整批都要等满 10 秒超时才放下一批，
      // 18 条规则最坏 3×10=30 秒，点的还是同一个番，用户只看到顶部进度条
      // 一点点爬。
      //
      // 改成一次把全部规则放出去（上限 16 条同时在飞）。每条规则打的是
      // 各自不同的域名，互相不抢同一个站点的连接和 WAF 配额，串行分批
      // 纯属自残；上限只是防止启用规则特别多时一次打出上百个 socket。
      // 单条超时也从 10s 收到 7s —— 真慢的站（tvtfun / sbdl 首包 5~25s）
      // 本来就走下面的后台续搜，不该让它们把所有快站一起拖住。
      const maxInFlight = 16;
      const searchTimeout = Duration(seconds: 7);
      final slow = <AnimeRule>[];
      final queue = List<AnimeRule>.of(rules);
      Future<void> worker() async {
        while (queue.isNotEmpty) {
          if (stale()) return;
          final rule = queue.removeAt(0);
          if (preset != null && rule.name == preset.rule.name) {
            tick();
            continue;
          }
          try {
            final cfg = RuleExecutionConfig.fromAnimeRule(rule);
            final res = await engine.search(cfg, kw).timeout(searchTimeout);
            if (stale()) return;
            _addDetailSource(rule, res.items, lower);
          } on TimeoutException {
            slow.add(rule);
          } catch (_) {
            // 单条规则搜不到 / 站点挂了不该影响其它源，只记个数。
            if (!stale()) setState(() => _detailUnavailable++);
          }
          tick();
        }
      }

      await Future.wait(<Future<void>>[
        for (var i = 0; i < maxInFlight && i < rules.length; i++) worker(),
      ]);
      if (stale()) return;

      setState(() => _detailSearching = 0);
      if (_detailSources.isEmpty && slow.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('「$kw」在所有已启用规则里都没搜到')),
        );
        return;
      }
      // 分集数量在后台逐个补，用户不必等全部解析完才能看到源列表。
      unawaited(_preloadDetailEpisodes(token));
      // 慢站续搜：并发 2、单条 30 秒。命中后直接插进列表并补分集，
      // 用户会看到来源数从 11 慢慢长到 13，而不是一开始就少两个。
      if (slow.isNotEmpty) {
        unawaited(_searchSlowRules(slow, kw, lower, token));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _preparing = '';
        });
      }
    }
  }

  /// 用 Bangumi 条目补全详情页的简介 / 年份 / 标签。
  ///
  /// 独立于源搜索：慢一点没关系，失败只是少一段简介。代际不符（用户已经
  /// 退出去点了别的番）直接丢弃，避免把上一部番的简介填到新页面上。
  Future<void> _loadDetailInfo(String keyword, int token) async {
    final info = await fetchAnimeInfo(
      keyword,
      // 推荐页进来的条目自带日文原名：中文名在 AniList 上搜不到时用它兜底。
      altName: _detailInfo.altName,
    );
    if (info == null || !mounted || token != _openToken) return;
    setState(() => _detailInfo = _detailInfo.merged(info));
  }

  /// 把一条规则的搜索结果并进详情页（同规则已存在则跳过，避免慢站续搜重复插入）。
  void _addDetailSource(
    AnimeRule rule,
    List<AnimeSearchItem> items,
    String lowerKeyword,
  ) {
    if (items.isEmpty || !mounted) return;
    if (_detailSources.any((e) => e.ruleName == rule.name)) return;
    final item = items.firstWhere(
      (e) => e.name.toLowerCase() == lowerKeyword,
      orElse: () => items.first,
    );
    final entry = AnimeSourceEntry(rule: rule, name: item.name, sourceId: item.src);
    setState(() => _detailSources = <AnimeSourceEntry>[
          ..._detailSources,
          entry,
        ]);
    // 命中就立刻排队补分集：等全部规则搜完再统一补，快站的集数要白等
    // 十几秒才出现，用户会以为这个源是空的。
    unawaited(_fillEpisodes(entry));
  }

  /// 第一轮 10 秒超时的慢站，用 30 秒再搜一次。
  Future<void> _searchSlowRules(
    List<AnimeRule> rules,
    String keyword,
    String lower,
    int token,
  ) async {
    bool stale() => !mounted || token != _openToken || !_inDetail;
    final engine = AnimeRuleEngine();
    final queue = List<AnimeRule>.of(rules);
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        if (stale()) return;
        final rule = queue.removeAt(0);
        try {
          final cfg = RuleExecutionConfig.fromAnimeRule(rule);
          final res = await engine
              .search(cfg, keyword)
              .timeout(const Duration(seconds: 30));
          if (stale()) return;
          if (res.items.isEmpty) {
            setState(() => _detailUnavailable++);
          } else {
            _addDetailSource(rule, res.items, lower);
          }
        } catch (_) {
          if (!stale()) setState(() => _detailUnavailable++);
        }
      }
    }

    // 慢站通常只剩两三条，3 并发足够；再多就是拿用户的等待时间赌死站。
    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    if (stale()) return;
    // 新补进来的源也要拿分集，否则列表里一直是"待解析"。
    unawaited(_preloadDetailEpisodes(token));
  }

  /// 兜底预加载：等所有源的分集都有结论后，按可用性重排列表。
  ///
  /// 搜索阶段已经「命中即补」（[_addDetailSource] → [_fillEpisodes]），
  /// 这里不再自己拉，只负责等 —— 包括 preset 第一条、慢站续搜新插进来的源。
  Future<void> _preloadDetailEpisodes(int token) async {
    bool stale() => !mounted || token != _openToken || !_inDetail;
    for (final entry in List<AnimeSourceEntry>.of(_detailSources)) {
      if (stale()) return;
      unawaited(_fillEpisodes(entry));
    }
    // 分集还在跑就先别排序：排一次跳一次，用户手指刚放上去卡片就换位置了。
    while (_filling.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (stale()) return;
    }
    if (stale()) return;
    // 分集齐了再判一次「能不能直接取到媒体地址」。
    //
    // 【2026-12-02】内置规则里能出片的站是少数（13 个命中里通常只有 1~2 个），
    // 而列表只能按"有没有分集"排 —— 用户第一眼看到的常是"1281 集但播不了"
    // 的站，点了就黑屏。这一步并发 6、实测 4 秒，能把真正能播的那条挑出来。
    await _probeDetailPlayable(token);
    if (stale()) return;
    // 全部补完后按可用性重排：能播的源排前面，失败/无分集的沉到最后。
    // 搜索顺序由并发完成先后决定，不排的话用户第一眼看到的常是坏源。
    setState(() {
      final good = _goodRules;
      final order = <AnimeSourceEntry, int>{
        for (var i = 0; i < _detailSources.length; i++) _detailSources[i]: i,
      };
      int rank(AnimeSourceEntry e) {
        // 真正播出过画面的站永远第一：本地规则里能播的就那么一两个，
        // 让它们沉在"1281 集"的死站后面等于每次都要用户重新踩一遍坑。
        if (good.contains(e.ruleName) && e.ready) return -1;
        // 预检能直接取到地址的排第二：点下去大概率能出画面。
        if (e.playable) return 0;
        if (e.ready) return 1;
        if (e.loading) return 2;
        if (e.episodes == null) return 3;
        return 4;
      }

      // 同档内保持搜索命中顺序（List.sort 不稳定，用原始下标兜底）。
      _detailSources.sort((a, b) {
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : order[a]!.compareTo(order[b]!);
      });
    });
  }

  /// 详情页可播性预检：对每条已出分集的源，试一次能否解析出媒体地址。
  ///
  /// 只走 HTTP 通道（6 秒），拿不到不代表不能播（有的站要 webview 嗅探），
  /// 所以结论只用来"标可播 + 提前"，绝不判死。
  Future<void> _probeDetailPlayable(int token) async {
    final pending =
        _detailSources.where((e) => e.ready && !e.probed).toList(growable: false);
    if (pending.isEmpty) return;
    const batchSize = 6;
    for (var start = 0; start < pending.length; start += batchSize) {
      if (!mounted || token != _openToken || !_inDetail) return;
      final batch = pending.skip(start).take(batchSize).toList(growable: false);
      final results = await Future.wait(batch.map((entry) async {
        final eps = entry.episodes;
        if (eps == null || eps.isEmpty) return false;
        try {
          final cfg = RuleExecutionConfig.fromAnimeRule(entry.rule);
          final list = await httpAnimePlaySources(
            eps.first.url,
            ruleHeaders: cfg.headers,
            userAgent: cfg.userAgent,
            referer: cfg.referer.isEmpty ? '${cfg.baseUrl}/' : cfg.referer,
            timeout: const Duration(seconds: 6),
          ).timeout(const Duration(seconds: 9));
          return list.isNotEmpty;
        } catch (_) {
          return false;
        }
      }));
      if (!mounted || token != _openToken || !_inDetail) return;
      setState(() {
        for (var i = 0; i < batch.length; i++) {
          batch[i].probed = true;
          batch[i].playable = results[i];
        }
      });
    }
  }

  // -------------------------------------------------------------------------
  // 分集解析：并发闸门（搜索边出源边补，别让用户等全部规则搜完才看到集数）
  // -------------------------------------------------------------------------

  /// 正在解析分集的源。
  ///
  /// 三条路径可能同时指向同一条源：搜索命中即补（[_addDetailSource]）、
  /// 详情页手动展开、兜底预加载（[_preloadDetailEpisodes]）。用集合挡住重复，
  /// 不能靠 `entry.loading` —— 详情页自己也会置它，那样会把加载直接短路掉。
  final Set<AnimeSourceEntry> _filling = <AnimeSourceEntry>{};

  /// 分集请求同时在飞的条数。
  ///
  /// 一命中就全放出去会同时打十几个站，慢站互相拖超时、也容易触发限流
  /// （baimao / MXdm 都敏感）；纯串行又让队尾的源半分钟停在"待解析"。
  static const int _episodeConcurrency = 6;
  int _episodeActive = 0;
  final List<Completer<void>> _episodeWaiters = <Completer<void>>[];

  Future<void> _acquireEpisodeSlot() async {
    if (_episodeActive < _episodeConcurrency) {
      _episodeActive++;
      return;
    }
    final waiter = Completer<void>();
    _episodeWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseEpisodeSlot() {
    if (_episodeWaiters.isNotEmpty) {
      // 名额直接转交给下一个等待者，_episodeActive 不变。
      _episodeWaiters.removeAt(0).complete();
    } else {
      _episodeActive--;
    }
  }

  /// 给一条源补分集（带并发闸门 + 防重复）。
  Future<void> _fillEpisodes(AnimeSourceEntry entry) async {
    if (entry.episodes != null || _filling.contains(entry)) return;
    _filling.add(entry);
    if (mounted) setState(() => entry.loading = true);
    await _acquireEpisodeSlot();
    try {
      await _loadEntryEpisodes(entry);
    } finally {
      _releaseEpisodeSlot();
      _filling.remove(entry);
      if (mounted) setState(() => entry.loading = false);
    }
  }

  /// 拉一条源的分集，结论写回条目（不抛异常，失败标在条目上）。
  ///
  /// 30 秒上限：tvtfun 的分集页是 560KB HTML，实测下载要 25 秒，
  /// 12 秒的超时会把这种"慢但活着"的站直接判死。
  Future<void> _loadEntryEpisodes(AnimeSourceEntry entry) async {
    try {
      final hit = AnimeHit(entry.rule, entry.name, entry.sourceId);
      final eps = await ref
          .read(animeSearchProvider.notifier)
          .fetchEpisodes(hit, 'anime_${entry.name}_${entry.rule.name}')
          .timeout(const Duration(seconds: 30));
      entry.episodes = eps;
      entry.error = eps.isEmpty ? '该源没有可用分集' : '';
    } on TimeoutException {
      entry.episodes = const <Episode>[];
      entry.error = '站点响应超时（30s）';
    } catch (_) {
      entry.episodes = const <Episode>[];
      entry.error = '分集解析失败';
    }
  }

  /// 详情页点了某一集：切到观看态并开播。
  void _playFromDetail(AnimeSourceEntry entry, int episodeIndex) {
    final eps = entry.episodes;
    if (eps == null || episodeIndex < 0 || episodeIndex >= eps.length) return;
    setState(() {
      _inDetail = false;
      _inWatch = true;
      _title = _detailInfo.name.isEmpty ? entry.name : _detailInfo.name;
      _cover = _detailInfo.cover;
      _currentHit = AnimeHit(entry.rule, entry.name, entry.sourceId);
      _mediaId = 'anime_${entry.name}_${entry.rule.name}';
      _episodes = eps;
      _lines = collectLines(eps);
      _currentLine = eps[episodeIndex].line;
      _currentIndex = -1;
      _hint = '';
      _playingUrl = '';
    });
    _fallbackDepth = 0;
    _deadRules.clear();
    ref.read(backgroundHiddenProvider.notifier).state = true;
    ref.read(watchBarProvider.notifier).state = WatchBarInfo(
      title: entry.name,
      subtitle: entry.rule.name,
      episodeCount: eps.length,
      onBack: _back,
    );
    _play(episodeIndex);
  }

  void _backToHome() {
    setState(() {
      _inDetail = false;
      _inWatch = false;
      _detailInfo = const AnimeInfo(name: '');
      _detailSources = const <AnimeSourceEntry>[];
    });
  }

  /// 推荐页 / 分类页卡片点击：从点击第一时间就弹全屏 loading。
  /// 与搜索一致，先进详情页把该番在所有规则里的来源列出来，再选源观看。
  Future<void> _openRecommend(RecommendEntry entry) async {
    final entryName = entry.name.trim();
    if (entryName.isEmpty) return;
    await _openDetail(
      name: entryName,
      cover: entry.cover,
      // 推荐数据来自 Bangumi，本来就有原名与评分，没必要等第二次请求。
      altName: entry.altName,
      score: entry.score,
      preset: entry.hit,
    );
  }

  /// 历史页续播：按规则名找回规则（在遮罩内进行），跳到上次观看的集。
  Future<void> _openHistory(AnimeHistoryEntry entry) async {
    await _beginOpen(
      busyLabel: '正在加载「${entry.name}」的播放线路…',
      cover: entry.cover,
      startEpisode: entry.episodeIndex,
      resolveHit: () async {
        final rules = await AppDatabase.instance.loadAnimeRules();
        final rule = rules
            .where((r) => r.name == entry.ruleName)
            .cast<AnimeRule?>()
            .firstWhere((_) => true, orElse: () => null);
        if (rule == null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('规则「${entry.ruleName}」已不存在，无法续播')),
          );
        }
        return rule == null ? null : AnimeHit(rule, entry.name, entry.sourceId);
      },
    );
  }

  Future<void> _saveProgress() async {
    if (_currentIndex < 0 || _currentIndex >= _episodes.length) return;
    await AppDatabase.instance.saveProgress(MediaProgress(
      kind: MediaKind.anime,
      mediaId: _mediaId,
      episodeId: _episodes[_currentIndex].id,
      positionMs: _player.state.position.inMilliseconds,
      durationMs: _player.state.duration.inMilliseconds,
    ));
  }

  /// 写入/更新观看历史（番剧展示信息 + 当前集 + 进度）。
  Future<void> _saveHistory(int index) async {
    final hit = _currentHit;
    if (hit == null || index < 0 || index >= _episodes.length) return;
    await AppDatabase.instance.saveAnimeHistory(AnimeHistoryEntry(
      name: _title,
      ruleName: hit.rule.name,
      sourceId: hit.sourceId,
      cover: _cover,
      episodeId: _episodes[index].id,
      episodeTitle: _episodes[index].title,
      episodeIndex: index,
      positionMs: _player.state.position.inMilliseconds,
      durationMs: _player.state.duration.inMilliseconds,
      updatedAt: DateTime.now().millisecondsSinceEpoch / 1000.0,
    ));
  }

  /// 等着播放器"真的动起来"。
  ///
  /// 判据两条**任一成立**：
  /// - 解出时长且 ≥ 3 秒（点播 HLS / mp4）；
  /// - 播放位置**相对基线真的前进了** ≥ 600ms。
  ///
  /// 后者的基线必须能重置：切集时上一集残留的 position 事件可能晚到，
  /// 若简单用 `pos >= 600ms` 判断，一个坏地址会被上一集的位置误判成"能播"。
  /// 所以位置回退（说明换媒体了）时重建基线，只有真正往前走才算数。
  ///
  /// 为什么需要位置判据：直播型 / 时长未知的 HLS 总时长恒为 0，
  /// 只看时长会把这类源全部判死 —— 采集站里相当常见。
  /// 也不看 HTTP 状态码、不看扩展名：广告 / 预卷 / 封面伪流都能 200 返回，
  /// 但既解不出时长也走不动位置，这是唯一可靠的判据。
  ///
  /// **必须在 open 之前调用**：订阅要先挂上才不会漏掉起播事件。
  /// [grace] 是「还在缓冲就别判死」的宽限：慢站第一个分片要十几秒很常见，
  /// 一到点就判失败会把好源全枪毙（用户看到的就是"线路都加载出来了却一个都
  /// 放不出来"）。到 deadline 时若 mpv 仍处于 buffering，再往后等，最多到
  /// `timeout + grace` —— Kazumi 干脆不判，等播放器自己报错；这里保留判据
  /// 但给它一条活路。
  Future<({bool ok, Duration duration})> _waitPlayable(
    Player p,
    Duration timeout, {
    Duration grace = Duration.zero,
    String failFastUrl = '',
  }) async {
    final got = Completer<bool>();
    var seen = Duration.zero;
    Duration? base;
    var buffering = false;
    Timer? timer;
    final deadline = DateTime.now().add(timeout + grace);

    final durSub = p.stream.duration.listen((d) {
      if (d > seen) seen = d;
      if (!got.isCompleted && d.inSeconds >= 3) got.complete(true);
    });
    final posSub = p.stream.position.listen((pos) {
      if (got.isCompleted) return;
      if (base == null || pos < base!) base = pos;
      if (pos - base! >= const Duration(milliseconds: 600)) got.complete(true);
    });
    final bufSub = p.stream.buffering.listen((b) => buffering = b);

    // 打开级错误立刻判死，不再干等到超时。
    //
    // 【2026-12-01】之前坏地址要等满 12s + 12s 宽限才放过，用户看到的是
    // 二十多秒黑屏。只认「错误里点名了我们刚 open 的这个 URL」——分片级的
    // 偶发 404 也带 URL，但它通常发生在已经出过时长之后，此时 got 已完成，
    // 不会被这里误伤；真正卡死的场景永远是顶层 open 失败。
    final errSub = p.stream.error.listen((e) {
      if (got.isCompleted || e.isEmpty) return;
      if (failFastUrl.isEmpty || !e.contains(failFastUrl)) return;
      final s = e.toLowerCase();
      if (s.contains('failed to open') ||
          s.contains('recognize') ||
          s.contains('could not open') ||
          s.contains('no video or audio streams')) {
        got.complete(false);
      }
    });

    void arm(Duration d) {
      timer?.cancel();
      timer = Timer(d, () {
        if (got.isCompleted) return;
        final now = DateTime.now();
        // 到点但还在缓冲：继续等，直到硬上限。
        if (buffering && now.isBefore(deadline)) {
          arm(const Duration(milliseconds: 400));
          return;
        }
        got.complete(false);
      });
    }

    arm(timeout);
    try {
      final ok = await got.future;
      return (ok: ok, duration: seen);
    } finally {
      timer?.cancel();
      await durSub.cancel();
      await posSub.cancel();
      await bufSub.cancel();
      await errSub.cancel();
    }
  }

  /// 试播一个候选地址（主播放器此刻空闲）。
  ///
  /// 只有一条路径：直接在**主播放器**上开播验证。后台补候选（[_pairSources]）
  /// 是在画面已经播起来之后继续跑的，此时 [_playingUrl] 非空、根本不会再走到
  /// 这里，所以不需要"独立 prober 先验一遍再切"的两段式。
  /// 旧实现两段式：探针先加载一遍、主播放器再加载一遍，同一个地址下载两次，
  /// 慢站上等于自己跟自己抢带宽，还额外维护一个 Player 实例。
  Future<bool> _tryPlay(
    String url,
    Map<String, String> headers,
  ) async {
    var attempt = headers;
    for (var i = 0; i < 2; i++) {
      _lastPlayerError = '';
      if (await _directOnce(url, attempt)) return true;
      // 403 是防盗链的典型症状：多数站点"不带 Referer"反而放行
      // （Kazumi 默认就只发 UA + 规则声明的 Referer）。
      // 只在这种明确信号下换头重试一次，别把每个坏地址都白试两遍。
      final forbidden = _lastPlayerError.toLowerCase().contains('403');
      if (!forbidden || !attempt.containsKey('Referer')) return false;
      attempt = Map<String, String>.of(attempt)..remove('Referer');
    }
    return false;
  }

  /// 在主播放器上试开一次（主播放器此刻空闲）。
  Future<bool> _directOnce(
    String url,
    Map<String, String> headers,
  ) async {
    // 先挂订阅再 open，起播瞬间的事件才不会漏。
    final waiter = _waitPlayable(
      _player,
      const Duration(milliseconds: 12000),
      grace: const Duration(seconds: 12),
      failFastUrl: url,
    );
    try {
      await _player.open(Media(url, httpHeaders: headers));
      await _player.play();
    } catch (_) {
      await waiter; // 等订阅自行收尾
      return false;
    }
    return (await waiter).ok;
  }

  /// 收集当前集的候选源：网页正则一批、webview 嗅探一批，两边并行。
  ///
  /// 用 StreamController 逐批推送完成结果，而不是 `Future.wait` 等齐：
  /// 嗅探要几秒，网页正则几百毫秒就该先试，用户不必等最慢的那条。
  ///
  /// 每收到一批就**立刻**逐条试播，并通过 [onCandidate] 把候选交给调用方；
  /// 调用方播上就返回 [played]，后续候选直接丢弃。
  Future<void> _pairSources(
    Episode ep, {
    required bool Function() stale,
    required Future<_CandidateOutcome> Function(
      ResolvedAnimeVideo resolved,
      String label,
    ) onCandidate,
  }) async {
    final headers = ep.headers;
    final maybeUa = headers['User-Agent'] ?? headers['user-agent'] ?? '';
    final maybeRef = headers['Referer'] ?? headers['referer'] ?? '';

    final httpFuture = httpAnimePlaySources(
      ep.url,
      ruleHeaders: headers,
      userAgent: maybeUa,
      referer: maybeRef,
      timeout: const Duration(seconds: 6),
    ).catchError((_) => const <AnimePlaySource>[]);
    final webviewFuture = webviewAnimePlaySources(
      ep.url,
      maybeUa,
      maybeRef,
      // 15s：实测 dalvdm 要 10.1s、MXdm 7.9s 才发出媒体请求，12s 会踩线。
      // 而 HTTP 通道对多数站已经无效，嗅探是主力，不能给太紧的预算。
      timeout: const Duration(seconds: 15),
    ).catchError((_) => const <AnimePlaySource>[]);

    // 每条通道完成时只 add 一次，全部完成关闭流；await for 自然收敛。
    // 批次带一个「是不是嗅探来的」标记 —— 试播优先级靠它决定（见下）。
    final batches = StreamController<(List<AnimePlaySource>, bool)>();
    var remaining = 2;
    void oneDone() {
      if (--remaining == 0 && !batches.isClosed) batches.close();
    }
    for (final (f, isSniff) in <(Future<List<AnimePlaySource>>, bool)>[
      (httpFuture, false),
      (webviewFuture, true),
    ]) {
      unawaited(f.then((v) {
        if (!batches.isClosed) batches.add((v, isSniff));
        oneDone();
      }, onError: (_) => oneDone()));
    }

    final seen = <String>{};

    Future<bool> attempt(AnimePlaySource source) async {
      final outcome = await onCandidate(source.toResolved(), source.label);
      if (outcome == _CandidateOutcome.played) return true;
      // 代际已变（切集 / 退出）：停止继续试剩下的候选。
      // 注意失败结论只属于当前这条，不能拿 `_lastPlayerError` 连坐后面的候选
      // （曾经就是这么错的：第一条失败之后，同批的正片地址全被盖章「播不了」）。
      if (stale()) return true;
      return false;
    }

    try {
      var sniffArrived = false;
      // 网页正则挖到、但形状不像媒体的候选先挂起。
      //
      // 这类多半是 iframe 播放页 / 广告位：丢给主播放器后它要占满整个判定窗口
      // （12s 起 + 缓冲宽限），而嗅探出来的正片地址排在它后面 —— 用户看到的就是
      // 「进了播放页一直转圈」，等垃圾候选被否掉时早已失去耐心。
      // 嗅探批先试，试不出来再回头处理这些。
      final deferred = <AnimePlaySource>[];

      await for (final (batch, isSniff) in batches.stream) {
        if (isSniff) sniffArrived = true;
        if (stale()) break;

        final added = <AnimePlaySource>[];
        for (final source in batch) {
          if (!seen.add(source.key)) continue;
          added.add(source);
        }
        if (added.isNotEmpty) {
          debugPrint('[anime-sources] +${added.length} '
              '(sniff=$isSniff) ep=${ep.title}');
        }

        for (final source in added) {
          if (!isSniff && !sniffArrived && !_looksLikeMediaUrl(source.url)) {
            deferred.add(source);
            continue;
          }
          if (await attempt(source)) return;
        }

        // 嗅探批处理完还没播上：把挂起的网页候选补上。
        if (isSniff && deferred.isNotEmpty) {
          final pending = <AnimePlaySource>[...deferred];
          deferred.clear();
          for (final source in pending) {
            if (await attempt(source)) return;
          }
        }
      }

      // 通道全部结束仍未播上，且嗅探始终没出现过：挂起的候选也要试掉，
      // 否则「网页里有直链、但嗅探超时」的站会一条都不试。
      for (final source in deferred) {
        if (await attempt(source)) return;
      }
    } finally {
      if (!batches.isClosed) batches.close();
    }
  }

  /// 地址形状是否明确是媒体文件（用于决定「要不要立刻占用主播放器试」）。
  static bool _looksLikeMediaUrl(String url) {
    final l = url.toLowerCase();
    return looksLikeHls(url) ||
        l.contains('.mp4') ||
        l.contains('.m4v') ||
        l.contains('.webm') ||
        l.contains('.flv');
  }

  /// 进集 / 切集的主链路（对齐 Kazumi 的 playEpisode）。
  ///
  /// Kazumi 的节奏是：解析出一条地址 → 立刻交给 mpv 开播 → 失败才报错；
  /// 全程只有**一次**解析，不会为了"多收几个候选"重复抓页。
  /// 这里同样只跑一次 [_pairSources]（网页正则 + webview 嗅探两条通道并行），
  /// 候选**到一条试一条**，播上即收工。
  ///
  /// 旧实现先用 [_autoPlay] 跑一遍两条通道，再让 [_pairSources] 跑第二遍 ——
  /// webview 是串行复用的，第二遍必然排在后面白等十几秒，首播因此奇慢，
  /// 而且两遍都会 open 主播放器，互相打断。
  Future<void> _play(int index) async {
    if (index < 0 || index >= _episodes.length) return;
    final token = ++_playToken;
    bool stale() => !mounted || token != _playToken;

    if (_currentIndex >= 0 && _currentIndex != index) await _saveProgress();
    if (stale()) return;
    final ep = _episodes[index];
    setState(() {
      _currentIndex = index;
      // 选集抽屉里点别线路的集 = 切线路，同步当前线路供连播/抽屉高亮用。
      _currentLine = ep.line;
      _resolving = true;
      _hint = '';
      _playingUrl = '';
      _lastPlayerError = '';
    });
    if (!mounted) return;

    debugPrint('[anime-play] ep="${ep.title}" page=${ep.url}');

    // 所有通道跑完才允许判死：中途就写"播不了"会出现
    // "先提示失败、几秒后又自己播起来"（曾经的真实 bug）。
    void settle() {
      if (!mounted || stale()) return;
      if (_playingUrl.isNotEmpty) {
        if (_hint.isNotEmpty || _resolving) {
          setState(() {
            _hint = '';
            _resolving = false;
          });
        }
        return;
      }
      // 这条线路一个能播的地址都没有 → 先自动换站点重试，别急着报失败。
      // 上限 4 次：内置规则里能出片的站是少数（实测 18 条常只有 1~2 条），
      // 只换 2 次等于赌运气；每次换站都走详情页已抓好的源，成本比重新搜索低。
      if (_fallbackDepth < 4 && _currentHit != null && _episodes.isNotEmpty) {
        _fallbackDepth++;
        unawaited(_autoSwitchRule(stale));
        return;
      }
      final err = _friendlyPlayerError(_lastPlayerError);
      setState(() {
        _resolving = false;
        _hint = '当前线路「$_currentLine」没有解析出可播放地址'
            '${err.isEmpty ? '' : '（$err）'}，可换一条线路或换一集重试';
      });
    }

    unawaited(
      _pairSources(
        ep,
        stale: stale,
        onCandidate: (resolved, _) async {
          if (stale()) return _CandidateOutcome.played;
          // 已经播上了：后面的候选一律不再试 —— 否则会把正在看的画面切走，
          // 还会被 seek 回续播点。
          if (_playingUrl.isNotEmpty) return _CandidateOutcome.played;
          final ok = await _tryPlay(
            resolved.url,
            resolved.headers,
          );
          if (stale()) return _CandidateOutcome.played;
          if (!ok) return _CandidateOutcome.failed;
          setState(() {
            _playingUrl = resolved.url;
            _resolving = false;
            _hint = '';
          });
          await _afterPlayStarted(index, token, stale);
          return _CandidateOutcome.played;
        },
        // 通道本身抛错也要走结算，否则会永远停在"解析中"。
      ).catchError((Object _) {}).whenComplete(settle),
    );
  }

  /// 实测能出播放地址的规则名（最近成功的在前）。
  ///
  /// 内置规则里能播的站常年只有一两个（2026-12-02 实测 18 条里 MXdm、TvTFun
  /// 能出片，其余要么域名停、要么播放器加密解不开），而详情页只能按"有没有
  /// 分集"排序 —— 用户第一眼看到的常是"1281 集但播不了"的站。
  /// 把真正播成功过的站记下来，下次把它的源排到最前。
  Set<String> get _goodRules =>
      ref.read(settingsProvider).value?.animeGoodRules.toSet() ??
      const <String>{};

  /// 记录一个真正播出画面的站（只在新站或名次变化时写库）。
  void _markRuleGood(String ruleName) {
    if (ruleName.isEmpty) return;
    final settings = ref.read(settingsProvider).value;
    if (settings == null) return;
    final rules = settings.animeGoodRules;
    if (rules.isNotEmpty && rules.first == ruleName) return;
    final next = <String>[
      ruleName,
      ...rules.where((r) => r != ruleName),
    ].take(12).toList(growable: false);
    unawaited(ref
        .read(settingsProvider.notifier)
        .save((s) => s.copyWith(animeGoodRules: next)));
  }

  /// 用详情页已抓好的源换站：先并发取址，只把「真的能出地址」的站切过去。
  ///
  /// 【为什么不能挨个切】内置规则里取不到地址的站占绝大多数（2026-12-02
  /// 实测 18 条里只有 2 条能出片）。按顺序一个个切过去，每个都要等满
  /// 「取址 6s + 试播 12s」，四五个站就是一分多钟，用户早关了。
  /// 并发取址（最多 5 站）6 秒内就能筛出能播的那一个，再切过去开播。
  ///
  /// 返回 true 表示已经切过去并开播（调用方不要再走兜底路径）。
  Future<bool> _switchToDetailEntry(
    List<AnimeSourceEntry> entries,
    bool Function() stale,
  ) async {
    // 能播出过画面的站排前面：详情页排序可能还没跑完（用户点得快），
    // 这里再排一次，保证换站第一站就是最可能成功的那条。
    final good = _goodRules;
    final ordered = List<AnimeSourceEntry>.of(entries)
      ..sort((a, b) {
        final ga = good.contains(a.ruleName) ? 0 : 1;
        final gb = good.contains(b.ruleName) ? 0 : 1;
        return ga.compareTo(gb);
      });
    final candidates = ordered;
    if (candidates.isEmpty) return false;

    setState(() => _hint = '当前站点取不到播放地址，正在尝试其它站点…');

    // 逐批扫描**全部**源。实测（2026-12-02 名侦探柯南）能出片的站排在
    // 搜索返回顺序的第 11、16 位，只试前 5 个必然找不到；而每个站单独
    // 串行试要 6s，13 个站就是一分多钟。分批并发（6 个一批）两三轮就能
    // 扫完，总耗时压到十几秒。
    const batchSize = 6;
    for (var start = 0; start < candidates.length; start += batchSize) {
      if (!mounted || stale()) return true;
      final batch =
          candidates.skip(start).take(batchSize).toList(growable: false);
      final probed = await Future.wait(batch.map((entry) async {
        final eps = entry.episodes;
        if (eps == null || eps.isEmpty) return null;
        // 同一集序号：各站集数不一定齐，越界就回到第一集，总比不播强。
        final idx =
            _currentIndex >= 0 && _currentIndex < eps.length ? _currentIndex : 0;
        try {
          final cfg = RuleExecutionConfig.fromAnimeRule(entry.rule);
          final list = await httpAnimePlaySources(
            eps[idx].url,
            ruleHeaders: cfg.headers,
            userAgent: cfg.userAgent,
            referer: cfg.referer.isEmpty ? '${cfg.baseUrl}/' : cfg.referer,
            timeout: const Duration(seconds: 6),
          ).timeout(const Duration(seconds: 9));
          if (list.isEmpty) return null;
          return (entry: entry, index: idx);
        } catch (_) {
          return null;
        }
      }));

      if (!mounted || stale()) return true;
      final picked = probed.firstWhere((r) => r != null, orElse: () => null);
      if (picked == null) {
        // 这一批都取不到地址：记进死站名单，后面换站不再挑到它们。
        for (var i = 0; i < batch.length; i++) {
          if (probed[i] == null) _deadRules.add(batch[i].ruleName);
        }
        continue;
      }

      final entry = picked.entry;
      final idx = picked.index;
      final eps = entry.episodes!;
      final newHit = AnimeHit(entry.rule, entry.name, entry.sourceId);
      setState(() {
        _currentHit = newHit;
        // mediaId 带规则名：换站必须一起换，否则两个站的进度会串。
        _mediaId = 'anime_${entry.name}_${entry.ruleName}';
        _episodes = eps;
        _lines = collectLines(eps);
        _currentLine = eps[idx].line;
        _currentIndex = -1; // 让 _play 正常写入新集的索引
        _hint = '';
        _playingUrl = '';
        _lastPlayerError = '';
      });
      ref.read(watchBarProvider.notifier).state = WatchBarInfo(
        title: entry.name,
        subtitle: entry.ruleName,
        episodeCount: eps.length,
        onBack: _back,
      );
      debugPrint('[anime-fallback] → ${entry.ruleName} (${eps.length} 集)');
      unawaited(_play(idx));
      return true;
    }
    return false;
  }

  /// 当前站点取不到地址时，自动换另一个规则重试同一部番。
  ///
  /// 为什么必须这么做：内置规则里能正常出片源的站点是少数（实测 18 条里
  /// 当天只有一条能解析出可播 m3u8），用户从推荐/搜索点进来时程序挑中的
  /// 往往恰好是死站。对用户来说"点了不能播"和"程序坏了"没有区别，
  /// 所以这里替他把剩下的站点挨个试一遍，成功就无缝切过去。
  ///
  /// 命中后整份状态（hit / 分集 / 线路 / 标题栏）都换成新站点的，
  /// 选集、连播才不会继续指向旧站的地址。
  Future<void> _autoSwitchRule(bool Function() stale) async {
    final failedName = _currentHit?.rule.name ?? '';
    final keyword = _currentHit?.name ?? '';
    if (keyword.isEmpty) return;
    if (failedName.isNotEmpty) _deadRules.add(failedName);

    // 首选：详情页已经抓到的源。
    //
    // 它们的 sourceId 和分集都在内存里，换过去直接 `_play` 即可；
    // 而下面那条兜底路径每换一个站都要重新搜索（8s）+ 抓分集（15s），
    // 十几条死站排下来用户早就关窗口了。详情页点进来的正常链路都走这里。
    final fromDetail = _detailSources
        .where((e) => e.ready && e.ruleName != failedName)
        .where((e) => !_deadRules.contains(e.ruleName))
        .toList(growable: false);
    if (fromDetail.isNotEmpty) {
      if (await _switchToDetailEntry(fromDetail, stale)) return;
      // 详情页的源已经筛过一轮：能出地址的会直接播，一个都出不来就是真的
      // 没得播。此时再拿规则表挨个重新搜索（每站 8s + 抓分集 15s），
      // 只是把用户多晾一两分钟，不如直接结算、摊开播放源面板让他看清楚。
      if (mounted && !stale()) setState(() => _resolving = false);
      return;
    }

    final rules = (await AppDatabase.instance.loadAnimeRules())
        .where((r) => r.enabled && !_deadRules.contains(r.name))
        .toList();
    if (rules.isEmpty || !mounted || stale()) {
      if (mounted && !stale()) setState(() => _resolving = false);
      return;
    }

    final ctrl = ref.read(animeSearchProvider.notifier);
    final engine = AnimeRuleEngine();
    final lower = keyword.toLowerCase();

    for (final rule in rules) {
      if (!mounted || stale()) return;
      setState(() => _hint = '「$failedName」取不到播放地址，'
          '正在换「${rule.name}」重试…');
      try {
        final cfg = RuleExecutionConfig.fromAnimeRule(rule);
        final res = await engine
            .search(cfg, keyword)
            .timeout(const Duration(seconds: 8));
        if (res.items.isEmpty) {
          _deadRules.add(rule.name);
          continue;
        }
        final item = res.items.firstWhere(
          (e) => e.name.toLowerCase() == lower,
          orElse: () => res.items.first,
        );
        final newHit = AnimeHit(rule, item.name, item.src);
        // mediaId 里带规则名，换站后必须一起换：历史/续播进度是按
        // mediaId + 集 id 存的，沿用旧 id 会把两个站点的进度串到一起。
        final newMediaId = 'anime_${newHit.name}_${rule.name}';
        final eps = await ctrl
            .fetchEpisodes(newHit, newMediaId)
            .timeout(const Duration(seconds: 15));
        final lines = collectLines(eps);
        if (eps.isEmpty || lines.isEmpty) {
          _deadRules.add(rule.name);
          continue;
        }
        if (!mounted || stale()) return;
        final line = lines.first;
        final indices = lineIndices(eps, line);
        if (indices.isEmpty) continue;
        setState(() {
          _currentHit = newHit;
          _mediaId = newMediaId;
          _episodes = eps;
          _lines = lines;
          _currentLine = line;
          _hint = '';
        });
        ref.read(watchBarProvider.notifier).state = WatchBarInfo(
          title: newHit.name,
          subtitle: rule.name,
          episodeCount: eps.length,
          onBack: _back,
        );
        debugPrint('[anime-fallback] $failedName → ${rule.name} '
            '(${eps.length} 集)');
        unawaited(_play(indices.first));
        return;
      } catch (_) {
        _deadRules.add(rule.name);
      }
    }

    if (mounted && !stale()) setState(() => _resolving = false);
  }

  /// 开播后的收尾：写历史、续播进度。
  Future<void> _afterPlayStarted(
    int index,
    int token,
    bool Function() stale,
  ) async {
    final ep = _episodes[index];
    // 真出画面了才敢记：这条规则下次排到详情页最前。
    final hit = _currentHit;
    if (hit != null) _markRuleGood(hit.rule.name);
    await _saveHistory(index);
    final saved = await AppDatabase.instance.loadProgress(
      MediaKind.anime,
      _mediaId,
      ep.id,
    );
    if (stale() || !mounted || token != _playToken) return;
    if (saved != null && saved.positionMs > 5000) {
      await _player.seek(Duration(milliseconds: saved.positionMs));
    }
    await _player.play();
  }

  /// 播放失败提示里的「换个线路」：弹线路框，选完直接用新线路重播。
  ///
  /// 此前这里误绑了 [_back]，用户一点就退回动漫首页 —— 与按钮语义完全不符。
  /// 各线路集数独立（Kazumi 的 Road.data），换线后尽量保留线内集号，
  /// 新线路集数不足时回退到它的首集。
  Future<void> _switchRoad() async {
    // 弹框期间用户可能已退回首页或切集；代际变化后丢弃这次选择。
    final token = _playToken;
    final counts = <int>[
      for (final line in _lines) lineCount(_episodes, line),
    ];
    final ordinal = lineOrdinal(_episodes, _currentIndex);
    // 测速结论按源缓存：从进播放页那次测过的话，这里开面板就是瞬间出数。
    final hit = _currentHit;
    final probe =
        hit == null ? null : _lineProbeFor(_mediaId, _episodes, hit.rule);
    final picked = await showAnimeRoadSheet(
      context: context,
      title: _title,
      lines: _lines,
      counts: counts,
      quality: probe,
      // 正在播：默认高亮当前线路（用户是来看看还有别的什么线路）；
      // 播不出来（_playingUrl 为空）才把默认位让给推荐线路 —— 这时候
      // 用户要的正是"换一条能用的"，而不是继续停在失败的那条上。
      initialLine: _playingUrl.isEmpty ? '' : _currentLine,
    );
    if (!mounted || picked == null || token != _playToken) return;
    if (picked == _currentLine) {
      // 选了当前线路 = 重试当前集，别让用户觉得点了没反应。
      if (_currentIndex >= 0) _play(_currentIndex);
      return;
    }
    final target = targetInLine(_episodes, picked, ordinal);
    if (target >= 0) _play(target);
  }

  bool _backing = false;

  Future<void> _back() async {
    // _back 内有多次 await（暂停/写进度/写历史），连点返回键会重入，
    // 造成重复写库、甚至两个 setState 交错。
    if (_backing) return;
    _backing = true;
    try {
      await _player.pause();
      await _saveProgress();
      if (_currentIndex >= 0) await _saveHistory(_currentIndex);
      if (_currentHit != null) ref.invalidate(animeHistoryProvider);
      // 从详情页进来的，退出观看态要回到详情页（对齐 Kazumi：播放页返回=番剧详情），
      // 只有历史续播这类没有详情来源的入口才直接回首页。
      if (mounted) {
        setState(() {
          _inWatch = false;
          _inDetail = _detailSources.isNotEmpty;
        });
      }
      // 切走即作废：退出观看态后，取址/试播循环若还在跑（它看的是
      // _playToken，pause 并不会让它停下），某个候选试播"成功"就会在
      // 后台重新 open + play —— 用户已经回到首页/详情页，突然响起
      // 上一部番的声音。stop() 卸载当前媒体并终止它的网络流，同时
      // 终止 mpv 对这条 HLS 的继续缓冲。必须在 saveProgress 之后：
      // stop 会把 position 清零。
      ++_playToken;
      unawaited(_player.stop());
    } finally {
      _backing = false;
      // 退出沉浸态：无论是否 mounted 都要恢复背景层、清空标题栏观看信息，
      // 否则 dispose 竞态下会遗留一个永远显示片名的标题栏。
      ref.read(backgroundHiddenProvider.notifier).state = false;
      ref.read(watchBarProvider.notifier).state = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: _inWatch
          // 观看态 = 播放器本身：选集与选线路都在播放器内部，
          // 不再跳"线路页"，也没有外挂侧栏。
          ? AnimeWatchStage(
              key: const ValueKey('anime_watch'),
              player: _player,
              controller: _videoController,
              title: _title,
              ruleName: _currentHit?.rule.name ?? '',
              episodes: _episodes,
              lines: _lines,
              activeLine: _currentLine,
              currentIndex: _currentIndex,
              resolving: _resolving,
              hint: _hint,
              onSwitchRoad: _switchRoad,
              // 各线路独立编号：Kazumi 的 Road.data 每条线路都有自己的集序列，
              // 集号 = 该集在本线路内的序号（1 起），不取标题里的数字（线路间常错开）。
              episodeNumber: (episode) => lineOrdinalOf(_episodes, episode),
              onBack: _back,
              onPlay: _play,
            )
          : _inDetail
          ? AnimeDetailView(
              key: const ValueKey('anime_detail'),
              info: _detailInfo,
              sources: _detailSources,
              searching: _detailSearching,
              searchTotal: _detailTotal,
              unavailable: _detailUnavailable,
              onLoadEpisodes: (entry) async {
                await _fillEpisodes(entry);
                if (mounted) setState(() {});
              },
              onPlay: _playFromDetail,
              onBack: _backToHome,
            )
          : _AnimeHome(
              key: const ValueKey('anime_home'),
              tab: _tab,
              onTab: (t) => setState(() => _tab = t),
              onOpenHit: _openHit,
              onOpenRecommend: _openRecommend,
              onOpenHistory: _openHistory,
            ),
        ),
        // 解析分集 / 探测线路期间盖一层全屏遮罩：拦截所有点击，
        // 防止用户连点不同卡片触发多个 _openHit（后端流程本身也有代际保护，
        // 但视觉上必须先挡住，否则用户会以为"点了很多次都没反应"）。
        if (_preparing.isNotEmpty)
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black.withValues(alpha: 0.32),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 18,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 26,
                        height: 26,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _preparing,
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 主页：推荐 / 分类 / 搜索结果 / 观看历史
// ---------------------------------------------------------------------------

enum _HomeTab { recommend, category, search, history }

class _AnimeHome extends ConsumerStatefulWidget {
  const _AnimeHome({
    super.key,
    required this.tab,
    required this.onTab,
    required this.onOpenHit,
    required this.onOpenRecommend,
    required this.onOpenHistory,
  });

  final _HomeTab tab;
  final void Function(_HomeTab) onTab;
  final void Function(AnimeHit) onOpenHit;
  final void Function(RecommendEntry) onOpenRecommend;
  final void Function(AnimeHistoryEntry) onOpenHistory;

  @override
  ConsumerState<_AnimeHome> createState() => _AnimeHomeState();
}

class _AnimeHomeState extends ConsumerState<_AnimeHome> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  String _lastQuery = '';
  bool _refreshing = false;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _doSearch() {
    final kw = _controller.text.trim();
    if (kw.isEmpty) return;
    // 搜索按钮在 searching 时已禁用，但输入框回车不会走那个 disabled 判断：
    // 这里再挡一次，避免搜索中反复回车叠加请求。
    if (ref.read(animeSearchProvider).searching) return;
    _lastQuery = kw;
    // 收起搜索历史下拉面板；记录历史（去重置顶 + 裁剪）。
    _focus.unfocus();
    unawaited(SearchHistoryStore.of('anime').add(kw));
    widget.onTab(_HomeTab.search);
    ref.read(animeSearchProvider.notifier).search(kw);
  }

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
          // 搜索历史下拉：聚焦输入框弹出，失焦/Esc/选中收起。
          SearchHistoryDropdown(
            scope: 'anime',
            focusNode: _focus,
            onSearch: (kw) {
              _controller.text = kw;
              _doSearch();
            },
            child: TextField(
              controller: _controller,
              focusNode: _focus,
              decoration: const InputDecoration(
                hintText: '搜索番剧（聚合全部规则，按回车搜索）',
                prefixIcon: Icon(Icons.search, size: 20),
              ),
              onSubmitted: (_) => _doSearch(),
            ),
          ),
          const SizedBox(height: 12),
          // 四 Tab：推荐 / 分类 / 搜索结果 / 观看历史（历史在最右，与视频一致）。
          Row(
            children: [
              _TabChip(
                label: '推荐',
                icon: Icons.auto_awesome_outlined,
                selected: widget.tab == _HomeTab.recommend,
                onTap: () => widget.onTab(_HomeTab.recommend),
              ),
              const SizedBox(width: 8),
              _TabChip(
                label: '分类',
                icon: Icons.category_outlined,
                selected: widget.tab == _HomeTab.category,
                onTap: () => widget.onTab(_HomeTab.category),
              ),
              const SizedBox(width: 8),
              _TabChip(
                label: '搜索结果',
                icon: Icons.search_rounded,
                selected: widget.tab == _HomeTab.search,
                onTap: () => widget.onTab(_HomeTab.search),
              ),
              const SizedBox(width: 8),
              _TabChip(
                label: '观看历史',
                icon: Icons.history_rounded,
                selected: widget.tab == _HomeTab.history,
                onTap: () => widget.onTab(_HomeTab.history),
              ),
              const Spacer(),
              if (widget.tab == _HomeTab.recommend ||
                  widget.tab == _HomeTab.category)
                IconButton(
                  tooltip:
                      widget.tab == _HomeTab.recommend ? '刷新推荐' : '刷新分类',
                  visualDensity: VisualDensity.compact,
                  icon: _refreshing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 18),
                  onPressed: _refreshing
                      ? null
                      : () async {
                          // 防重入 + 可见反馈：删缓存是异步的，之前连点会
                          // 起一堆重复 invalidate，按钮还毫无反应。
                          setState(() => _refreshing = true);
                          try {
                            await BangumiCache.delete(kBangumiRecommendKey);
                            for (final (label, _) in kAnimeCategories) {
                              await BangumiCache.delete('anime_tag_$label');
                            }
                            if (!mounted) return;
                            ref.invalidate(bangumiRecommendProvider);
                            ref.invalidate(bangumiTagProvider);
                          } finally {
                            if (mounted) {
                              setState(() => _refreshing = false);
                            }
                          }
                        },
                ),
              if (widget.tab == _HomeTab.history)
                IconButton(
                  tooltip: '清空历史',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () async {
                    // 清空是不可逆操作，必须先确认 —— 之前一点就全没了。
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('清空观看历史？'),
                        content: const Text(
                          '所有动漫观看记录与播放进度将被删除，且无法恢复。',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('确认清空'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true || !mounted) return;
                    await AppDatabase.instance.clearAnimeHistory();
                    if (mounted) ref.invalidate(animeHistoryProvider);
                  },
                ),
            ],
          ),
          const SizedBox(height: 10),
          // 进播放页前的进度统一由 AnimeView 的全屏遮罩承担（会拦截重复点击），
          // 首页本身不再单独渲染任何"准备中"提示。
          if (widget.tab == _HomeTab.search && state.searching)
            Text(
              '聚合搜索中 ${state.results.length} 条 · '
              '${state.ruleStatus.values.where((s) => s != 'pending').length}/${state.ruleStatus.length} 条规则完成',
              style: TextStyle(fontSize: 12.5, color: c.muted),
            ),
          Expanded(
            child: switch (widget.tab) {
              _HomeTab.recommend =>
                _RecommendGrid(onOpen: widget.onOpenRecommend),
              _HomeTab.category =>
                _CategoryBrowse(onOpen: widget.onOpenRecommend),
              _HomeTab.history =>
                _AnimeHistoryGrid(onOpen: widget.onOpenHistory),
              _HomeTab.search => _buildSearchResults(state, theme, c),
            },
          ),
        ],
      ),
    );
  }

  /// 搜索结果：与推荐/分类页**同一套封面卡片网格**（用户要求一致）。
  ///
  /// AnimeHit 本身没有封面，封面与评分按番名走 fetchAnimeInfo
  /// （Bangumi→AniList，与详情页同一条链路），会话级缓存 + 并发闸门，
  /// 拿不到就显示与规则兜底命中同款的占位封面，不阻塞列表。
  Widget _buildSearchResults(
      AnimeState state, ThemeData theme, TTColors c) {
    if (state.error.isNotEmpty && state.results.isEmpty && !state.searching) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 40, color: Colors.grey),
            const SizedBox(height: 12),
            Text(
              '搜索失败：${state.error}',
              style: const TextStyle(fontSize: 14),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            // 失败后给一个直达的重试出口，不必用户自己重新敲关键词点搜索。
            if (_lastQuery.isNotEmpty)
              FilledButton.tonalIcon(
                onPressed: () =>
                    ref.read(animeSearchProvider.notifier).search(_lastQuery),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: Text('重试「$_lastQuery」'),
              ),
          ],
        ),
      );
    }
    if (state.results.isEmpty) {
      return EmptyState(
        icon: Icons.animation_outlined,
        title: state.searching ? '正在聚合搜索…' : '搜索番剧开始观看',
        subtitle:
            state.searching ? null : '基于 Kazumi 规则聚合，可在设置中启用或停用规则',
      );
    }
    // 按番剧名归并：同一条目在十几个规则里各有一次命中，
    // 逐个列出来会变成一屏「名侦探柯南」，看不出到底有几个站能看。
    // 归并后直接显示「N 个来源」，点进去就是详情页的完整源列表（对齐 Kazumi）。
    final grouped = <String, List<AnimeHit>>{};
    for (final hit in state.results) {
      grouped.putIfAbsent(hit.name, () => <AnimeHit>[]).add(hit);
    }
    final entries = grouped.entries.toList();

    return GridView.builder(
      padding: const EdgeInsets.only(top: 6, bottom: 20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 190,
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        childAspectRatio: 0.62,
      ),
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final name = entries[i].key;
        final hits = entries[i].value;
        return _SearchResultCard(
          name: name,
          sourceCount: hits.length,
          rulesText: hits.map((h) => h.rule.name).join('、'),
          onTap: () => widget.onOpenHit(hits.first),
        );
      },
    );
  }
}

/// 搜索结果卡片：与推荐页 _RecommendCard 同视觉语言
/// （封面 + 左上评分红章 + 右上黑章 + 标题 + 副标题），
/// 黑章内容换成「N 源」，副标题是命中规则列表。
class _SearchResultCard extends ConsumerWidget {
  const _SearchResultCard({
    required this.name,
    required this.sourceCount,
    required this.rulesText,
    required this.onTap,
  });

  final String name;
  final int sourceCount;
  final String rulesText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final c = ttColors(context);
    final info = ref.watch(searchInfoProvider(name)).value;
    final cover = info?.cover ?? '';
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
                    child: cover.isNotEmpty
                        ? CoverImage(source: cover, radius: 12)
                        : Container(
                            // 信息还没回来/查不到：与规则兜底命中同款占位封面。
                            decoration: BoxDecoration(
                              color: c.surfaceAlt,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            alignment: Alignment.center,
                            child: Icon(Icons.animation_outlined,
                                size: 36, color: c.muted),
                          ),
                  ),
                  if ((info?.score ?? 0) > 0)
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
                          info!.score.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    right: 6,
                    top: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '$sourceCount 源',
                        style: const TextStyle(
                          fontSize: 10.5,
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
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              '$sourceCount 个来源 · $rulesText',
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

/// 首页 Tab 胶囊按钮（与视频模块同款）。
class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.accentTint : c.surfaceAlt,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? c.accent : c.muted),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.accent : c.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 推荐卡片：Bangumi（封面+评分+放送日）或规则命中（占位封面+来源标记）。
class _RecommendCard extends StatelessWidget {
  const _RecommendCard({required this.entry, required this.onTap});

  final RecommendEntry entry;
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
                    child: entry.cover.isNotEmpty
                        ? CoverImage(source: entry.cover, radius: 12)
                        : Container(
                            // 规则兜底命中没有封面，用占位样式。
                            decoration: BoxDecoration(
                              color: c.surfaceAlt,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            alignment: Alignment.center,
                            child: Icon(Icons.animation_outlined,
                                size: 36, color: c.muted),
                          ),
                  ),
                  if (entry.score > 0)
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
                          entry.score.toStringAsFixed(1),
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  if (entry.fromRule)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          entry.ruleName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 10.5,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  if (entry.weekday >= 1 && entry.weekday <= 7)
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
                          _weekdayNames[entry.weekday],
                          style: const TextStyle(
                            fontSize: 10.5,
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
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              entry.altName.isNotEmpty
                  ? entry.altName
                  : (entry.fromRule ? '规则：${entry.ruleName}' : ''),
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

/// 推荐网格：本地缓存优先；无缓存先 Bangumi，不可达则从规则聚合加载。
class _RecommendGrid extends ConsumerWidget {
  const _RecommendGrid({required this.onOpen});

  final void Function(RecommendEntry) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(bangumiRecommendProvider);
    return async.when(
      loading: () => const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 14),
            Text('正在加载推荐…', style: TextStyle(fontSize: 13)),
          ],
        ),
      ),
      error: (e, _) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 40, color: Colors.grey),
            const SizedBox(height: 12),
            const Text('推荐加载失败', style: TextStyle(fontSize: 14)),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: () => ref.invalidate(bangumiRecommendProvider),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
      data: (entries) => entries.isEmpty
          ? const EmptyState(
              icon: Icons.auto_awesome_outlined,
              title: '暂无推荐',
              subtitle: 'Bangumi 与规则源均未加载到数据，可点击刷新重试',
            )
          : GridView.builder(
              padding: const EdgeInsets.only(top: 6, bottom: 20),
              gridDelegate:
                  const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 190,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.62,
              ),
              itemCount: entries.length,
              itemBuilder: (context, i) => _RecommendCard(
                entry: entries[i],
                onTap: () => onOpen(entries[i]),
              ),
            ),
    );
  }
}

/// 分类浏览：Bangumi 常用标签胶囊 + 对应番剧网格。
class _CategoryBrowse extends ConsumerStatefulWidget {
  const _CategoryBrowse({required this.onOpen});

  final void Function(RecommendEntry) onOpen;

  @override
  ConsumerState<_CategoryBrowse> createState() => _CategoryBrowseState();
}

class _CategoryBrowseState extends ConsumerState<_CategoryBrowse> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final tag = _selected ?? kAnimeCategories.first.$1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 40,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: kAnimeCategories.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (context, i) {
              final t = kAnimeCategories[i].$1;
              return _TabChip(
                label: t,
                icon: Icons.category_outlined,
                selected: t == tag,
                onTap: () => setState(() => _selected = t),
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Expanded(child: _TagGrid(tag: tag, onOpen: widget.onOpen)),
      ],
    );
  }
}

/// 单个标签的番剧网格（规则兜底与推荐页一致）。
class _TagGrid extends ConsumerWidget {
  const _TagGrid({required this.tag, required this.onOpen});

  final String tag;
  final void Function(RecommendEntry) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(bangumiTagProvider(tag));
    return async.when(
      loading: () => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            Text('正在加载$tag…', style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
      error: (e, _) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 40, color: Colors.grey),
            const SizedBox(height: 12),
            Text('$tag加载失败', style: const TextStyle(fontSize: 14)),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: () => ref.invalidate(bangumiTagProvider(tag)),
              child: const Text('重试'),
            ),
          ],
        ),
      ),
      data: (entries) => entries.isEmpty
          ? EmptyState(
              icon: Icons.category_outlined,
              title: '暂无$tag',
              subtitle: 'Bangumi 与规则源均未加载到数据，可刷新重试',
            )
          : GridView.builder(
              padding: const EdgeInsets.only(top: 6, bottom: 20),
              gridDelegate:
                  const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 190,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.62,
              ),
              itemCount: entries.length,
              itemBuilder: (context, i) => _RecommendCard(
                entry: entries[i],
                onTap: () => onOpen(entries[i]),
              ),
            ),
    );
  }
}

/// 观看历史网格：本地记录，带进度条（与视频历史同款交互）。
class _AnimeHistoryGrid extends ConsumerWidget {
  const _AnimeHistoryGrid({required this.onOpen});

  final void Function(AnimeHistoryEntry) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(animeHistoryProvider);
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => const Center(child: Text('历史读取失败')),
      data: (entries) => entries.isEmpty
          ? const EmptyState(
              icon: Icons.history_rounded,
              title: '还没有观看记录',
              subtitle: '播放过的番剧会自动记录在这里',
            )
          : GridView.builder(
              padding: const EdgeInsets.only(top: 6, bottom: 20),
              gridDelegate:
                  const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 190,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.62,
              ),
              itemCount: entries.length,
              itemBuilder: (context, i) {
                final e = entries[i];
                return _AnimeHistoryCard(
                  entry: e,
                  onTap: () => onOpen(e),
                );
              },
            ),
    );
  }
}

/// 历史卡片：封面 + 进度条 +「继续观看」角标。
class _AnimeHistoryCard extends StatelessWidget {
  const _AnimeHistoryCard({required this.entry, required this.onTap});

  final AnimeHistoryEntry entry;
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
                      source: entry.cover,
                      radius: 12,
                    ),
                  ),
                  if (entry.progress > 0)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(12)),
                        child: LinearProgressIndicator(
                          value: entry.progress / 100,
                          minHeight: 3,
                          backgroundColor: Colors.black54,
                          color: const Color(0xFFF5513A),
                        ),
                      ),
                    ),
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
                      child: const Text(
                        '继续观看',
                        style: TextStyle(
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
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              [
                if (entry.episodeTitle.isNotEmpty) entry.episodeTitle,
                if (entry.progress > 0) '已看 ${entry.progress.round()}%',
              ].where((s) => s.isNotEmpty).join(' · '),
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


/// 番名 → 番剧信息（封面/评分）的会话级缓存与去重在飞请求。
///
/// 搜索结果网格每张卡都要按番名查一次 Bangumi/AniList；没有这层的话，
/// 滚动网格时 autoDispose provider 反复重建就是反复打网络。
final Map<String, AnimeInfo?> _searchInfoCache = <String, AnimeInfo?>{};
final Map<String, Future<AnimeInfo?>> _searchInfoInflight =
    <String, Future<AnimeInfo?>>{};

/// 并发闸门：一次聚合搜索可能归并出几十部番，全部同时打信息接口会被
/// AniList 限流。最多 6 个在飞，其余排队。
int _infoGateRunning = 0;
final List<void Function()> _infoGateQueue = <void Function()>[];

Future<T> _gatedInfo<T>(Future<T> Function() task) {
  void pump() {
    while (_infoGateRunning < 6 && _infoGateQueue.isNotEmpty) {
      _infoGateRunning++;
      _infoGateQueue.removeAt(0)();
    }
  }

  final completer = Completer<T>();
  void run() {
    task().then(completer.complete, onError: completer.completeError)
        .whenComplete(() {
      _infoGateRunning--;
      pump();
    });
  }

  _infoGateQueue.add(run);
  pump();
  return completer.future;
}

/// 搜索结果卡的番剧信息：缓存命中即时返回，否则进闸门查
/// fetchAnimeInfo（Bangumi→AniList）。查不到也缓存 null，
/// 会话内不反复重试同一部番。
final searchInfoProvider =
    FutureProvider.autoDispose.family<AnimeInfo?, String>((ref, name) async {
  if (_searchInfoCache.containsKey(name)) return _searchInfoCache[name];
  final fut = _searchInfoInflight.putIfAbsent(
    name,
    () => _gatedInfo(() => fetchAnimeInfo(name)).then((v) {
      _searchInfoCache[name] = v;
      _searchInfoInflight.remove(name);
      return v;
    }),
  );
  return fut;
});
