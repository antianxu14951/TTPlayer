/// Headless WebView2 播放地址嗅探（Kazumi 同款方案）。
///
/// 大部分采集站的播放地址由站点 JS 动态构造，静态 HTML 里拿不到 m3u8/mp4。
/// Kazumi 的做法：用 headless WebView2 真实加载分集页，让页面自带的播放器跑起来，
/// 在原生层 hook 媒体资源请求（fork 版 webview_windows 的 onM3USourceLoaded /
/// onVideoSourceLoaded），URL 一出现立即截获。
///
/// 与 Kazumi `video_webview_windows_impl.dart` 对齐的两个关键点：
///
/// 1. **格式来自原生事件的种类，不靠 URL 形状猜。**
///    原生侧（`windows/webview.cc`）的判定是：
///      · 响应头 `content-type` 含 `video/`，或 `content-disposition` 是视频文件名
///        → `onVideoSourceLoaded`（mp4/mkv/webm 直链）；
///      · 否则读响应体前 8KB，以 `#EXTM3U` 开头 → `onM3USourceLoaded`（HLS）。
///    这是**内容级判定**，签名串、无扩展名、`/hls/index` 这类地址都认得出来。
///
///    注意：[SniffedMedia.isHls] **只作信息保留，不要拿它去设 mpv 属性**。
///    曾经照抄 Kazumi 设 `demuxer-lavf-format=hls`，在本机 libmpv 上实测会把
///    HLS 直接卡死（永远 buffering、时长恒 0、连错误都不报）。
///    详见 `anime_view.dart` 里那段实测矩阵。
///
/// 2. **第一条媒体一出现就收工并释放页面。**
///    Kazumi 在回调里立刻 `unloadPage()` 然后开播，不等第二个候选。
///    以前这里命中后还要再等 900ms 的"安静窗口"、最多凑 6 条，
///    结果是每集都白等 1 秒以上，慢站还会拖到超时上限才返回。
///    需要多候选时用播放源面板的「重新探测」，不该让首次开播为此买单。
///
/// WebView 实例在服务生命周期内复用，切集时跳到 about:blank 释放页面资源。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:webview_windows/webview_windows.dart';

/// 一条被嗅探到的媒体地址，以及原生层判定的格式。
class SniffedMedia {
  const SniffedMedia({required this.url, required this.isHls});

  final String url;

  /// 原生层确认是 HLS（响应体以 `#EXTM3U` 开头）。
  ///
  /// ⚠️ 仅作信息保留。**不要**据此设置 `demuxer-lavf-format`：
  /// 本机 libmpv 实测 `demuxer=lavf` + `demuxer-lavf-format=hls` 会让 HLS
  /// 永远停在缓冲（时长恒 0、无报错）。ffmpeg 靠 `#EXTM3U` 自行嗅探反而正常。
  final bool isHls;

  @override
  String toString() => 'SniffedMedia($url, hls=$isHls)';
}

class WebviewVideoResolver {
  WebviewVideoResolver._();

  static final WebviewVideoResolver instance = WebviewVideoResolver._();

  HeadlessWebview? _webview;
  bool _initFailed = false;
  Future<void>? _initFuture;
  Future<void> _resolveTail = Future.value();

  /// 请求代际：只有最新一次嗅探值得跑，排队中的旧请求直接作废。
  int _generation = 0;

  /// WebView2 运行时不可用（init 失败 / 版本获取失败）时永久降级。
  bool get available => !_initFailed;

  /// 并发调用共享同一个初始化 Future：原先 `_initializing` 时直接返回 false，
  /// 会让与其它通道同时跑的嗅探静默拿到空列表。
  Future<bool> _ensureReady() async {
    if (_initFailed) return false;
    final webview = _webview;
    if (webview != null) return true;
    final init = _initFuture ??= _doInit();
    await init;
    return !_initFailed && _webview != null;
  }

  Future<void> _doInit() async {
    try {
      final version = await WebviewController.getWebViewVersion();
      if (version == null || version.isEmpty) {
        _initFailed = true;
        return;
      }
      // 采集站 iframe 播放器依赖自动播放；无手势默认被 Chromium 策略拦截。
      // fork 版内部会再拼上 Kazumi 要求的三个 flag（disable-site-isolation-trials
      // / disable-web-security / ApplyWebResourceRequestedFilterForOOPIFs），
      // 缺少它们时 OOPIF iframe 里的媒体请求可能根本不上报。
      await WebviewController.initializeEnvironment(
        additionalArguments: '--autoplay-policy=no-user-gesture-required',
      );
      final headless = HeadlessWebview();
      // 必须带超时：`HeadlessWebview.run()` 内部只 catch PlatformException，
      // 抛别的异常时它的 completer 永不完成 → 这里 `await run()` 永远挂着
      // → 嗅探通道永不返回 → `_pairSources` 的通道计数永远不归零
      // → 播放页永久停在"解析中"，也不会给任何失败提示。实测过这个坑。
      await headless.run().timeout(const Duration(seconds: 20));
      await headless.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      _webview = headless;
    } catch (e) {
      debugPrint('[anime-sniff] init 失败 ${e.runtimeType}: $e');
      _initFailed = true;
    }
  }

  /// 加载 [url] 并等待页面发出**第一条**媒体请求，返回该地址。
  /// 超时 / 失败 / WebView2 不可用返回 null（上层回退 HTTP 解析）。
  Future<String?> resolve(
    String url, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final urls = await resolveMany(url, timeout: timeout);
    return urls.isEmpty ? null : urls.first.url;
  }

  /// 与 [resolve] 同路，但把超时窗口内截获到的地址**全部**收回来。
  ///
  /// [settle] 为 0（默认）时**第一条媒体命中即刻返回**，和 Kazumi 一致 ——
  /// 首次开播不该为"多收几条候选"多等一个安静窗口。
  /// 播放源面板的「重新探测」可以传一个正的 settle 来多收几条。
  Future<List<SniffedMedia>> resolveMany(
    String url, {
    Duration timeout = const Duration(seconds: 15),
    Duration settle = Duration.zero,
    int max = 6,
  }) async {
    if (!await _ensureReady()) return const <SniffedMedia>[];
    final webview = _webview!;
    final myGen = ++_generation;
    // 解析任务按实例串行执行，避免并发抢同一个 webview。
    final tail = _resolveTail;
    final completer = Completer<void>();
    _resolveTail = completer.future.then((_) {}, onError: (_) {});

    await tail;
    // 排队期间若已有更新的请求进来，这次就是过时的（用户切集 / 换线路了）：
    // 立刻放行下一个，别让它前面白等一个完整超时。
    if (myGen != _generation) {
      if (!completer.isCompleted) completer.complete();
      return const <SniffedMedia>[];
    }

    // 原生**确认过内容**的媒体（`#EXTM3U` / `video/*`）与「只是 URL 形状像媒体」
    // 的兜底候选必须分开存：前者一到就能开播，后者可能是 hls.min.js 这类脚本。
    // 曾经混在一个列表里并且「第一条即收工」，结果是 moonci / aafun / DM84 /
    // dalvdm 全部只拿到一个 `hls-prefetch.js` 就收工，真地址还没来就被丢掉。
    final verified = <SniffedMedia>[];
    final guessed = <SniffedMedia>[];
    final collected = Completer<List<SniffedMedia>>();
    final subs = <StreamSubscription<dynamic>>[];
    Timer? settleTimer;

    List<SniffedMedia> snapshot() => <SniffedMedia>[...verified, ...guessed];

    void finish() {
      if (collected.isCompleted) return;
      collected.complete(List<SniffedMedia>.unmodifiable(snapshot()));
      debugPrint('[anime-sniff] $url → ${verified.length} 条(确认) '
          '+ ${guessed.length} 条(形状)');
    }

    void add(String captured, {bool? isHls, required bool strong}) {
      if (captured.isEmpty || !captured.startsWith('http')) return;
      final lower = captured.toLowerCase();
      // 脚本/样式永远不是媒体，哪怕名字里带 hls（`hls.min.js`、`hls-prefetch.js`）。
      if (lower.contains('.js') || lower.contains('.css')) return;
      final target = strong ? verified : guessed;
      for (final m in target) {
        if (m.url == captured) return;
      }
      final hls = isHls ??
          (lower.contains('.m3u8') ||
              lower.contains('.m3u') ||
              lower.contains('/hls/'));
      target.add(SniffedMedia(url: captured, isHls: hls));
    }

    void hit(String captured, {bool? isHls, bool strong = false}) {
      if (collected.isCompleted) return;
      add(captured, isHls: isHls, strong: strong);
      // 只有原生确认过的媒体才算「命中」；形状猜测继续等真地址。
      if (!strong) return;
      // settle 为 0：确认命中即收工（Kazumi 同样节奏）。
      if (settle <= Duration.zero || verified.length >= max) {
        finish();
        return;
      }
      settleTimer?.cancel();
      settleTimer = Timer(settle, finish);
    }

    // onM3USourceLoaded：原生已确认响应体以 #EXTM3U 开头 —— 这是最可靠的 HLS 判据。
    subs.add(webview.onM3USourceLoaded.listen((d) {
      hit((d['url'] ?? '').toString(), isHls: true, strong: true);
    }));
    // onVideoSourceLoaded：content-type 是 video/*，属于 mp4/mkv/webm 直链。
    subs.add(webview.onVideoSourceLoaded.listen((d) {
      hit((d['url'] ?? '').toString(), isHls: false, strong: true);
    }));
    // onSourceLoaded 会回调所有资源（图片 / 脚本），只留形状像媒体的兜底。
    subs.add(webview.onSourceLoaded.listen((d) {
      final captured = (d['url'] ?? '').toString();
      final lower = captured.toLowerCase();
      final looksMedia = lower.contains('.m3u8') ||
          lower.contains('.mp4') ||
          lower.contains('.m4v') ||
          lower.contains('.webm') ||
          lower.contains('.flv') ||
          lower.contains('.ts?') ||
          lower.contains('mime=video') ||
          // `/hls/` 这种路径形态才留；裸 `hls` 会命中 hls.min.js / hls-prefetch.js。
          lower.contains('/hls/');
      if (!looksMedia) return;
      hit(captured, strong: false);
    }));
    try {
      await webview.loadUrl(url);
      return await collected.future.timeout(timeout, onTimeout: () {
        finish();
        return snapshot();
      });
    } catch (e) {
      debugPrint('[anime-sniff] $url 异常 ${e.runtimeType}: $e');
      return const <SniffedMedia>[];
    } finally {
      settleTimer?.cancel();
      for (final s in subs) {
        await s.cancel();
      }
      try {
        await webview.executeScript("window.location.href = 'about:blank';");
      } catch (_) {}
      if (!completer.isCompleted) completer.complete();
      finish();
    }
  }
}
