/// 播放线路选择面板 —— 对齐 Kazumi 的 `EpisodeRoadPickerSheet`，但多了一层
/// 「网络质量」：默认选中最快的那条，并给它打上「推荐」。
///
/// 触发时机：点番剧后、进播放器前；播放器内点「线路」也用它。
///
/// ## 这里的「测速」测的是什么
///
/// 不是「能不能播」，而是**网通不通、通得有多快**（见 `line_quality.dart`）。
/// 这条边界必须守住：旧版曾对每条线路跑纯 HTTP 正则找 m3u8 做「预检」，
/// 而采集站的地址是页面 JS 运行时拼的，结论必然全部失败 —— 每条线路都被盖章
/// 「预检未通过」，用户以为线路全坏。**假信号比没有信号更糟。**
///
/// 现在的规则：
/// - 测到分集页响应 → 显示「流畅 128ms」这类真实耗时；
/// - 测到媒体首包 → 耗时更准，优先参与推荐；
/// - 什么都没测到（站点拦了 / 超时）→ 显示「未测出」，**不显示任何负面结论**，
///   也不参与推荐。
/// - 没有任何测速数据时（`quality == null`）面板回到最朴素的样子：
///   只有线路名与集数，不预设选中。
///
/// ## 位置与尺寸
///
/// 居中浮层，不是底部弹出。宽 min(560, 窗口宽−48)，高 min(窗口高−96, 620)，
/// 内容少时按内容收缩，内容多时封顶并在面板内滚动。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/anime/line_quality.dart';

/// 展示线路列表，返回用户选中的线路名；取消 / 无线路返回 null。
///
/// [counts] 与 [lines] 等长，值为每条线路的集数。
/// [quality] 是流式更新的测速结论（可为 null = 不测速）。
/// [initialLine] 打开时预选的线路（播放中换线路时传当前线路）。
Future<String?> showAnimeRoadSheet({
  required BuildContext context,
  required String title,
  required List<String> lines,
  required List<int> counts,
  ValueListenable<List<AnimeLineQuality>>? quality,
  String initialLine = '',
}) {
  // 单线路也弹层：进播放页必须由用户显式确认，
  // 早期为了"少打扰"直接返回唯一线路，结果用户感觉是点击后自己跳进了播放页。
  if (lines.isEmpty) return Future.value(null);
  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '选择播放线路',
    barrierColor: Colors.black.withValues(alpha: 0.5),
    transitionDuration: const Duration(milliseconds: 150),
    pageBuilder: (_, __, ___) => AnimeRoadSheet(
      title: title,
      lines: lines,
      counts: counts.length == lines.length
          ? counts
          : List<int>.filled(lines.length, 0),
      quality: quality,
      initialLine: initialLine,
    ),
    transitionBuilder: (context, anim, _, child) {
      final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class AnimeRoadSheet extends StatefulWidget {
  const AnimeRoadSheet({
    super.key,
    required this.title,
    required this.lines,
    required this.counts,
    this.quality,
    this.initialLine = '',
  });

  final String title;
  final List<String> lines;
  final List<int> counts;
  final ValueListenable<List<AnimeLineQuality>>? quality;
  final String initialLine;

  @override
  State<AnimeRoadSheet> createState() => _AnimeRoadSheetState();
}

class _AnimeRoadSheetState extends State<AnimeRoadSheet> {
  final _scroll = ScrollController();

  /// 当前高亮（Enter / 底部按钮会用它）。
  ///
  /// 没测速数据时为空 = 不预选任何线路（程序不替用户做决定）；
  /// 有测速数据时自动跟随推荐线路。
  String _selected = '';

  /// 是否已经因为"推荐线路出现"滚动过一次（只滚一次，别让列表自己动）。
  bool _scrolled = false;

  final Map<String, GlobalKey> _tileKeys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    if (widget.lines.contains(widget.initialLine)) {
      _selected = widget.initialLine;
    }
    widget.quality?.addListener(_onQuality);
    // 测速结论可能在面板打开前就已就绪（结论按源缓存，二次打开是瞬间的）：
    // 初始值不会触发 listener，这里补一次。此时还不能 setState。
    if (_selected.isEmpty && widget.quality != null) {
      final best = recommendLine(widget.quality!.value);
      if (best != null && widget.lines.contains(best)) _selected = best;
    }
  }

  @override
  void dispose() {
    widget.quality?.removeListener(_onQuality);
    _scroll.dispose();
    super.dispose();
  }

  /// 测速结论更新：还没人预选时，跟着推荐线路走。
  void _onQuality() {
    if (!mounted) return;
    final best = recommendLine(widget.quality!.value);
    if (best == null) return;
    if (_selected == best) return;
    // 调用方给了初始线路（播放中换线路）就尊重它，不去抢用户的选择。
    if (widget.initialLine.isNotEmpty) return;
    setState(() => _selected = best);
    _scrollToSelected();
  }

  /// 把推荐项滚进视野：线路多时（十几条）推荐的可能在屏幕外。
  void _scrollToSelected() {
    if (_scrolled) return;
    _scrolled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _tileKeys[_selected]?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  String _displayName(String line) => line.isEmpty ? '默认线路' : line;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final media = MediaQuery.of(context);
    final availH =
        media.size.height - media.padding.top - media.padding.bottom - 96;
    final maxHeight = math.max(220.0, math.min(availH, 620.0));
    final maxWidth = math.max(320.0, math.min(560.0, media.size.width - 48));

    final panel = Container(
      key: const ValueKey('anime_road_panel'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.42),
            blurRadius: 36,
            spreadRadius: -4,
            offset: const Offset(0, 16),
          ),
        ],
      ),
      // 外层 Material 不是为了水波纹，而是为了给整块面板一个默认文字样式：
      // 没有 Material 时，头部/底部条这些不在卡片里的文字会继承对话框
      // 路由的兜底 DefaultTextStyle，字族和主题对不上（实测标题会掉字形）。
      child: Material(
        color: scheme.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(scheme),
            Divider(height: 1, color: scheme.outlineVariant),
            if (widget.lines.length == 1) _singleLineHint(scheme),
            // Flexible + shrinkWrap：内容少时面板跟着缩，内容多时自身滚动。
            Flexible(
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                thickness: 4,
                radius: const Radius.circular(2),
                child: _list(context),
              ),
            ),
            _footer(scheme),
          ],
        ),
      ),
    );

    return CallbackShortcuts(
      bindings: {
        // 桌面端习惯：Esc 关掉，Enter 用当前选中的线路（默认就是推荐线路）。
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        if (_selected.isNotEmpty)
          const SingleActivator(LogicalKeyboardKey.enter): () =>
              Navigator.of(context).pop(_selected),
      },
      child: Focus(
        autofocus: true,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: maxWidth),
              child: panel,
            ),
          ),
        ),
      ),
    );
  }

  /// 列表：测速结果到达时重建（推荐标记/耗时/高亮都靠它）。
  Widget _list(BuildContext context) {
    final quality = widget.quality;
    if (quality == null) return _buildList(context, const {});
    return ValueListenableBuilder<List<AnimeLineQuality>>(
      valueListenable: quality,
      builder: (context, list, _) => _buildList(context, {
        for (final q in list) q.line: q,
      }),
    );
  }

  Widget _buildList(
    BuildContext context,
    Map<String, AnimeLineQuality> qualities,
  ) {
    final best = recommendLine(qualities.values.toList(growable: false));
    return ListView.separated(
      controller: _scroll,
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      itemCount: widget.lines.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, i) {
        final line = widget.lines[i];
        return _roadTile(
          context,
          i,
          quality: qualities[line],
          recommended: best != null && line == best,
          selected: line == _selected,
        );
      },
    );
  }

  /// 头部：朱红路线徽章 + 标题 + 副标题 + 关闭。
  Widget _header(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 10, 12),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: scheme.primary.withValues(alpha: 0.24),
              ),
            ),
            child: Icon(
              Icons.alt_route_rounded,
              size: 18,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '选择播放线路',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _subtitle(widget.title, widget.lines.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '关闭（Esc）',
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            style: IconButton.styleFrom(
              foregroundColor: scheme.onSurfaceVariant,
              hoverColor: scheme.primary.withValues(alpha: 0.10),
            ),
            icon: const Icon(Icons.close_rounded),
            onPressed: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _singleLineHint(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Row(
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 13,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '该番剧只解析出 1 条播放线路，点击线路进入播放',
              style: TextStyle(
                fontSize: 11.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 底部条：左提示、右侧「用推荐线路播放」。
  ///
  /// 按钮文案带上线路名，用户一眼知道回车/点击会播哪条 ——
  /// "默认选中"必须看得见，不能只在列表里偷偷高亮。
  Widget _footer(ColorScheme scheme) {
    final hasSelection = _selected.isNotEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
      decoration: BoxDecoration(
        color: scheme.onSurface.withValues(alpha: 0.025),
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.7)),
        ),
      ),
      child: Row(
        children: [
          Icon(
            hasSelection
                ? Icons.bolt_rounded
                : Icons.play_circle_outline_rounded,
            size: 13,
            color: hasSelection ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              hasSelection
                  ? '已按网络状态选出最快线路，Enter 直接播放'
                  : '点击线路开始播放 · 播不了可随时换线路',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (hasSelection) ...[
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(_selected),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                backgroundColor: scheme.primary,
                foregroundColor: scheme.onPrimary,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 16),
              label: Text(
                '播放「${_displayName(_selected)}」',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ] else ...[
            _escHint(scheme),
          ],
        ],
      ),
    );
  }

  Widget _escHint(ColorScheme scheme) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Text(
            'Esc',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          '关闭',
          style: TextStyle(
            fontSize: 10.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _roadTile(
    BuildContext context,
    int i, {
    AnimeLineQuality? quality,
    bool recommended = false,
    bool selected = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final line = widget.lines[i];
    final radius = BorderRadius.circular(12);
    final key = _tileKeys.putIfAbsent(line, () => GlobalKey());

    // 高亮只表达「默认选中」，不表达"这条能播" —— 所以只用描边与底色，
    // 不加任何成功/错误的颜色语义。
    final borderColor = selected
        ? scheme.primary.withValues(alpha: 0.55)
        : scheme.outlineVariant.withValues(alpha: 0.6);
    final fill = selected
        ? scheme.primary.withValues(alpha: 0.07)
        : scheme.onSurface.withValues(alpha: 0.025);

    return Material(
      key: key,
      color: fill,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        hoverColor: scheme.primary.withValues(alpha: 0.07),
        onTap: () => Navigator.of(context).pop(line),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: borderColor),
          ),
          child: Row(
            children: [
              // 序号牌：纯序号，不承载状态。
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: selected
                      ? scheme.primary.withValues(alpha: 0.16)
                      : scheme.onSurface.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${i + 1}'.padLeft(2, '0'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: selected
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Flexible(
                child: Text(
                  _displayName(line),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (recommended) ...[
                const SizedBox(width: 6),
                _badge(scheme, '推荐'),
              ],
              const SizedBox(width: 8),
              _speedChip(scheme, quality),
              const SizedBox(width: 8),
              Text(
                '${widget.counts[i]} 集',
                style: TextStyle(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.chevron_right_rounded,
                size: 16,
                color: selected
                    ? scheme.primary
                    : scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(ColorScheme scheme, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: scheme.primary,
        ),
      ),
    );
  }

  /// 耗时标签。测速中给转圈，未测出给灰字 —— 都不表达"好坏"。
  ///
  /// [q] 为 null 说明调用方根本没传测速数据（`quality == null`）：
  /// 此时**不渲染任何耗时位** —— 转圈是假信号（根本没在测），
  /// 「未测出」也是假信号（从没测过 ≠ 测了没测出）。
  Widget _speedChip(ColorScheme scheme, AnimeLineQuality? q) {
    if (q == null) return const SizedBox.shrink();
    if (q.state == AnimeLineState.probing) {
      return SizedBox(
        width: 62,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SizedBox(
              width: 9,
              height: 9,
              child: CircularProgressIndicator(
                strokeWidth: 1.4,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              '测速中',
              style: TextStyle(
                fontSize: 10,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
              ),
            ),
          ],
        ),
      );
    }
    if (q.state == AnimeLineState.unknown) {
      return SizedBox(
        width: 62,
        child: Text(
          '未测出',
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: 10,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
          ),
        ),
      );
    }
    final label = animeSpeedLabel(q.latencyMs);
    return Tooltip(
      message: q.mediaMs > 0
          ? '媒体首包 ${q.mediaMs}ms（分集页 ${q.pageMs}ms）'
              '${q.hls ? ' · HLS' : ''}'
          : '分集页响应 ${q.pageMs}ms（未测到媒体地址）',
      waitDuration: const Duration(milliseconds: 400),
      child: SizedBox(
        width: 62,
        child: Text(
          '$label ${q.latencyMs}ms',
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  static String _subtitle(String title, int lineCount) =>
      title.isEmpty ? '共 $lineCount 条线路' : '$title · 共 $lineCount 条线路';
}
