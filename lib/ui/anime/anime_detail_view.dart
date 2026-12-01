/// 动漫详情页（对齐 Kazumi 的 InfoPage + 视频源列表）。
///
/// 交互链路是「搜索/推荐 → 详情页 → 选源 → 观看页」：
/// 详情页把所有命中同一部番的**规则**并列成一张源列表，每个源可展开看
/// 线路与集数，点某一集才真正进播放器。这样用户看到的是"这部番有几个站能看、
/// 每个站多少集"，而不是被程序替他在第一条命中的规则里挑一条线路。
///
/// 顶部是番剧信息（封面 / 标题 / 原名 / 评分 / 年份 / 标签 / 简介）：
/// 这一块曾经在重做源列表时被漏掉，用户直接反馈"动漫信息没有了"。信息与
/// 源列表必须同屏 —— 用户要一边看这是哪部番、一边决定去哪个站看。
///
/// 设计约束（与项目其它页面一致）：
/// - 源数量可能十几二十条，列表必须自己滚动，不撑破窗口；
/// - 信息卡也放进同一个滚动容器：简介展开、源条目展开集数网格都不会
///   把下面的列表挤扁；
/// - 分集是懒加载的：进页面先出源名，集数在后台逐个补上（见 AnimeSourceEntry.count）；
/// - 主题色统一走 [ttColors]，不写死颜色。
library;

import 'package:flutter/material.dart';

import '../../core/anime/anime_info.dart';
import '../../core/models/anime_rule.dart';
import '../../core/models/media.dart';
import '../../core/theme/app_theme.dart';
import '../common/widgets.dart';

/// 一个「源」= 某条规则搜到的这部番。
///
/// 与 Kazumi 的差异：Kazumi 的源就是 plugin，集数点开才拉；这里同样是懒加载，
/// 但把加载状态（loading / error / count）都挂在条目上，列表里能直接显示
/// 「12 集」「无分集」「失败」。
class AnimeSourceEntry {
  AnimeSourceEntry({
    required this.rule,
    required this.name,
    required this.sourceId,
  });

  final AnimeRule rule;

  /// 该规则下命中的番剧名（各站命名略有差异，展示用）。
  final String name;

  /// 分集请求参数（章节页地址或详情 id）。
  final String sourceId;

  List<Episode>? episodes;
  bool loading = false;
  String error = '';

  /// 是否已经做过「能不能直接取到媒体地址」的预检。
  bool probed = false;

  /// 预检结论：这条源的分集页能直接解析出 m3u8/mp4。
  ///
  /// 只代表「网页正则拿得到地址」，拿不到不等于不能播（有的站要 webview
  /// 嗅探），所以 false 只是不标"可播"，不做任何负面标记。
  bool playable = false;

  String get ruleName => rule.name;

  /// 站点域名（详情页副标题用）：规则名是 `7sefun` / `DM84` 这种内部代号，
  /// 用户靠域名才认得出是哪个站。
  String get domain {
    final host = Uri.tryParse(rule.baseURL)?.host ?? '';
    return host.replaceFirst(RegExp(r'^www\.'), '');
  }

  int get count => episodes?.length ?? 0;

  /// 单条线路最多多少集（详情页摘要用：8 条线路 × 1280 集，说"9841 集"没意义）。
  int get maxLineCount {
    final eps = episodes;
    if (eps == null || eps.isEmpty) return 0;
    final per = <String, int>{};
    for (final e in eps) {
      per[e.line] = (per[e.line] ?? 0) + 1;
    }
    return per.values.reduce((a, b) => a > b ? a : b);
  }

  /// 线路数（同一集在多个 CDN / 多个播放列表里出现时 >1）。
  int get lineCount => episodes == null
      ? 0
      : episodes!.map((e) => e.line).toSet().length;

  bool get ready => episodes != null && episodes!.isNotEmpty;
}

class AnimeDetailView extends StatefulWidget {
  const AnimeDetailView({
    super.key,
    required this.info,
    required this.sources,
    required this.onLoadEpisodes,
    required this.onPlay,
    required this.onBack,
    this.searching = 0,
    this.searchTotal = 0,
    this.unavailable = 0,
  });

  /// 番剧展示信息（封面 / 标题 / 原名 / 评分 / 年份 / 简介 / 标签）。
  final AnimeInfo info;

  final List<AnimeSourceEntry> sources;

  /// 展开 / 预加载某个源的分集；返回后条目自身会被写回 episodes。
  final Future<void> Function(AnimeSourceEntry) onLoadEpisodes;

  /// 点了某一集：进入观看页。
  final void Function(AnimeSourceEntry, int episodeIndex) onPlay;

  final VoidCallback onBack;

  /// 还在搜索的规则数（0 表示搜索已结束），用于顶部进度提示。
  final int searching;
  final int searchTotal;

  /// 搜索阶段就没响应的站点数（站点侧不可用）。
  final int unavailable;

  @override
  State<AnimeDetailView> createState() => _AnimeDetailViewState();
}

class _AnimeDetailViewState extends State<AnimeDetailView> {
  /// 已展开的源（按 sourceId+rule 作键，规则名唯一即可）。
  final Set<String> _open = <String>{};

  /// 每个源当前查看的线路（多线路时切换网格用）。
  final Map<String, String> _line = <String, String>{};

  /// 每个源当前展示的集数上限。
  ///
  /// 《柯南》单条线路 1200+ 集，一次性铺 1200 个 chip 会让展开动画明显卡顿；
  /// 先给一屏够用的量，需要再点"显示全部"。
  final Map<String, int> _shown = <String, int>{};

  static const int _pageSize = 120;

  Future<void> _toggle(AnimeSourceEntry entry) async {
    final key = entry.ruleName;
    if (_open.contains(key)) {
      setState(() => _open.remove(key));
      return;
    }
    setState(() => _open.add(key));
    if (entry.episodes == null && !entry.loading) {
      setState(() => entry.loading = true);
      await widget.onLoadEpisodes(entry);
      if (mounted) setState(() => entry.loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final ready = widget.sources.where((s) => s.ready).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶栏只留返回与位置标识：番名在下面信息卡里，重复一遍会抢视线。
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 2),
          child: Row(
            children: [
              _RoundIconButton(
                icon: Icons.arrow_back_rounded,
                onTap: widget.onBack,
                tooltip: '返回',
              ),
              const SizedBox(width: 10),
              Text('番剧详情', style: TextStyle(fontSize: 12, color: c.muted)),
            ],
          ),
        ),
        // 信息卡与源列表共用一个滚动容器：简介展开、源展开集数网格都只是
        // 把内容往下推，不会把下面的列表挤成一条缝。
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
            itemCount: widget.sources.length + 1,
            itemBuilder: (_, i) {
              if (i == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _AnimeInfoCard(info: widget.info),
                    _sourceHeader(c, ready),
                    if (widget.sources.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 22),
                        child: Center(
                          child: Text(
                            widget.searching > 0 ? '正在搜索…' : '没有找到可用的来源',
                            style: TextStyle(fontSize: 13, color: c.muted),
                          ),
                        ),
                      ),
                  ],
                );
              }
              final entry = widget.sources[i - 1];
              final key = entry.ruleName;
              return _SourceCard(
                entry: entry,
                open: _open.contains(key),
                activeLine: _line[key] ?? '',
                shown: _shown[key] ?? _pageSize,
                onToggle: () => _toggle(entry),
                onLine: (line) => setState(() => _line[key] = line),
                onMore: () => setState(
                  () => _shown[key] = (_shown[key] ?? _pageSize) + _pageSize,
                ),
                onPlay: (idx) => widget.onPlay(entry, idx),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 「可用来源」小标题 + 右侧统计。
  ///
  /// 统计原本在顶部标题下面，现在标题让给了信息卡，这里正好是它该在的位置：
  /// 紧贴源列表，说明"下面这些条是什么、有多少能用"。
  Widget _sourceHeader(TTColors c, int ready) {
    final parts = <String>['${widget.sources.length} 个来源'];
    if (ready > 0) parts.add('$ready 个已就绪');
    if (widget.unavailable > 0) parts.add('${widget.unavailable} 个站点未响应');
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 10),
      child: Row(
        children: [
          Text(
            '可用来源',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: c.muted,
            ),
          ),
          const Spacer(),
          Text(
            widget.searching > 0
                ? '正在搜索来源… ${widget.searchTotal - widget.searching}'
                    '/${widget.searchTotal}'
                : parts.join(' · '),
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
        ],
      ),
    );
  }
}

/// 详情页顶部的番剧信息卡：封面 + 标题 + 原名 + 评分/年份/标签 + 简介。
///
/// 对齐 Kazumi 的 InfoPage：进详情页第一眼要先认出"这是哪部番"，
/// 再去下面挑站。信息缺失时对应行整行不渲染，不留空档。
class _AnimeInfoCard extends StatefulWidget {
  const _AnimeInfoCard({required this.info});

  final AnimeInfo info;

  @override
  State<_AnimeInfoCard> createState() => _AnimeInfoCardState();
}

class _AnimeInfoCardState extends State<_AnimeInfoCard> {
  /// 简介是否已展开（默认 3 行，超出给「展开」）。
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant _AnimeInfoCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换了一部番（返回主页再点别的）：上一部番的展开状态不能带过来。
    if (oldWidget.info.name != widget.info.name) _expanded = false;
  }

  static const double _posterWidth = 106;
  static const double _posterHeight = 150;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    final info = widget.info;

    final metas = <Widget>[
      if (info.score > 0)
        _MetaChip(
          label: info.score.toStringAsFixed(1),
          icon: Icons.star_rounded,
          highlight: true,
        ),
      if (info.year.isNotEmpty) _MetaChip(label: info.year),
      for (final t in info.tags.take(3)) _MetaChip(label: t),
    ];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Poster(
            source: info.cover,
            width: _posterWidth,
            height: _posterHeight,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  info.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurface,
                  ),
                ),
                if (info.altName.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    info.altName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                ],
                if (metas.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Wrap(spacing: 6, runSpacing: 6, children: metas),
                ],
                if (info.summary.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, box) {
                      final style = TextStyle(
                        fontSize: 12,
                        height: 1.55,
                        color: scheme.onSurface.withValues(alpha: 0.72),
                      );
                      // 3 行放不下才给「展开」：短简介多一个按钮纯属噪音。
                      final painter = TextPainter(
                        text: TextSpan(text: info.summary, style: style),
                        maxLines: 3,
                        textDirection: TextDirection.ltr,
                      )..layout(maxWidth: box.maxWidth);
                      final overflow = painter.didExceedMaxLines;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            info.summary,
                            maxLines: _expanded ? null : 3,
                            overflow: _expanded
                                ? TextOverflow.clip
                                : TextOverflow.ellipsis,
                            style: style,
                          ),
                          if (overflow)
                            InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () =>
                                  setState(() => _expanded = !_expanded),
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                child: Text(
                                  _expanded ? '收起' : '展开简介',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: c.accent,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 封面（2:3 海报）。没有封面时给一个明确的占位图标，而不是音乐符号。
class _Poster extends StatelessWidget {
  const _Poster({
    required this.source,
    required this.width,
    required this.height,
  });

  final String source;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    if (source.isEmpty) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: c.surfaceHover,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
        child: Icon(Icons.live_tv_rounded, size: 26, color: c.border),
      );
    }
    return CoverImage(
      source: source,
      width: width,
      height: height,
      radius: 10,
    );
  }
}

/// 信息小标签（评分 / 年份 / 类型）。
class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    this.icon,
    this.highlight = false,
  });

  final String label;
  final IconData? icon;

  /// 评分用强调色，其余用中性色 —— 一眼能看出哪个是评分。
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    final color = highlight ? c.accent : scheme.onSurface.withValues(alpha: 0.6);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: highlight
            ? c.accent.withValues(alpha: 0.12)
            : c.surfaceHover,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 2),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  const _RoundIconButton({
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    final btn = InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          shape: BoxShape.circle,
          border: Border.all(color: c.border),
        ),
        child: Icon(icon, size: 18, color: scheme.onSurface),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({
    required this.entry,
    required this.open,
    required this.activeLine,
    required this.shown,
    required this.onToggle,
    required this.onLine,
    required this.onMore,
    required this.onPlay,
  });

  final AnimeSourceEntry entry;
  final bool open;
  final String activeLine;
  final int shown;
  final VoidCallback onToggle;
  final void Function(String line) onLine;
  final VoidCallback onMore;
  final void Function(int episodeIndex) onPlay;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    // 站点首字母：中文取首字（"哔咪" → "哔"），英文取前两位大写（"age" → "AG"）。
    final name = entry.ruleName;
    final badge = name.isEmpty
        ? '?'
        : (RegExp(r'^[A-Za-z]').hasMatch(name)
            ? name.substring(0, name.length >= 2 ? 2 : 1).toUpperCase()
            : name.substring(0, 1));

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: open ? c.accent.withValues(alpha: 0.55) : c.border),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  // 来源标识：旧版这里是 1/2/3… 的大序号，用户扫一眼只看到
                  // "1、2、3、4、5、6"，误以为源就叫这个名字。改成站点徽章。
                  Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text(
                      badge,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: c.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                        if (entry.domain.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            entry.domain,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  _StatusChip(entry: entry),
                  const SizedBox(width: 6),
                  AnimatedRotation(
                    turns: open ? 0.25 : 0,
                    duration: const Duration(milliseconds: 160),
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: c.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open) _buildEpisodes(context),
        ],
      ),
    );
  }

  Widget _buildEpisodes(BuildContext context) {
    final c = ttColors(context);
    final episodes = entry.episodes;
    if (entry.loading && episodes == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
        child: Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Text('正在解析分集…', style: TextStyle(fontSize: 12, color: c.muted)),
          ],
        ),
      );
    }
    if (episodes == null || episodes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
        child: Text(
          entry.error.isEmpty ? '这个源没有解析到分集' : entry.error,
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
      );
    }

    final lines = <String>[];
    for (final e in episodes) {
      if (!lines.contains(e.line)) lines.add(e.line);
    }
    final showLine = lines.isNotEmpty && !(lines.length == 1 && lines.first.isEmpty);
    final current = activeLine.isNotEmpty && lines.contains(activeLine)
        ? activeLine
        : lines.first;
    final visible = <int>[
      for (var i = 0; i < episodes.length; i++)
        if (!showLine || episodes[i].line == current) i,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showLine && lines.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final line in lines)
                    _LineChip(
                      label: line.isEmpty ? '默认线路' : line,
                      count: episodes.where((e) => e.line == line).length,
                      active: line == current,
                      onTap: () => onLine(line),
                    ),
                ],
              ),
            ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < visible.length && i < shown; i++)
                _EpisodeChip(
                  // 用站点给的剧集名（"第001集" / "第1集" / "1281"），
                  // 而不是行号：Kazumi 的剧集列表也是 identifier 原文。
                  // 旧版只显示 1、2、3…，看起来像"源编号"。
                  label: episodes[visible[i]].title,
                  ordinal: i + 1,
                  onTap: () => onPlay(visible[i]),
                ),
            ],
          ),
          if (visible.length > shown)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton(
                onPressed: onMore,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '还有 ${visible.length - shown} 集 · 显示全部',
                  style: TextStyle(fontSize: 12, color: c.accent),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.entry});

  final AnimeSourceEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final String label;
    final Color color;
    if (entry.loading) {
      label = '解析中';
      color = c.muted;
    } else if (entry.error.isNotEmpty) {
      // 不写"失败"：多半是站点自己慢/被墙，不是用户操作错。
      label = '暂不可用';
      color = c.muted;
    } else if (entry.episodes == null) {
      label = '待解析';
      color = c.muted;
    } else if (entry.count == 0) {
      label = '无分集';
      color = c.muted;
    } else {
      final countLabel = entry.lineCount > 1
          ? '${entry.lineCount} 线路 · 最多 ${entry.maxLineCount} 集'
          : '${entry.maxLineCount} 集';
      // 「可播」是预检真取到媒体地址才打的标：内置规则里能出片的站是少数，
      // 这行小字就是用户选站的唯一依据。
      label = entry.playable ? '可播 · $countLabel' : countLabel;
      color = c.accent;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _LineChip extends StatelessWidget {
  const _LineChip({
    required this.label,
    required this.count,
    required this.active,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active ? c.accent.withValues(alpha: 0.16) : c.surfaceHover,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? c.accent.withValues(alpha: 0.6) : Colors.transparent,
          ),
        ),
        child: Text(
          '$label · $count',
          style: TextStyle(
            fontSize: 11,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? c.accent : scheme.onSurface.withValues(alpha: 0.75),
          ),
        ),
      ),
    );
  }
}

class _EpisodeChip extends StatelessWidget {
  const _EpisodeChip({
    required this.label,
    required this.ordinal,
    required this.onTap,
  });

  /// 剧集显示名（站点原文）；为空时退回序号。
  final String label;
  final int ordinal;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final scheme = Theme.of(context).colorScheme;
    final text = label.trim().isEmpty ? '$ordinal' : label.trim();
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minWidth: 40, maxWidth: 108),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.surfaceHover,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
      ),
    );
  }
}
