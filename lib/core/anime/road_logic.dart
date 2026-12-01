/// 动漫「线路 × 集号」纯逻辑。
///
/// 从 UI 层抽出来是刻意的：这部分最容易出反人类 bug——
/// 扁平 episodes 里所有线路的集混在一起，用全局下标做「上一集/下一集」
/// 就会串到别的线路；换线路时集号对不上又会让用户以为集数被重置。
/// 抽成纯函数后这些边界都能被单元测试覆盖，不必靠肉眼看 Widget。
library;

import '../models/media.dart' show Episode;

/// 按首次出现顺序收集线路名（去重）。
List<String> collectLines(List<Episode> episodes) {
  final lines = <String>[];
  for (final ep in episodes) {
    if (!lines.contains(ep.line)) lines.add(ep.line);
  }
  return lines;
}

/// 每条线路的名字与集数（顺序与 [collectLines] 一致）。
List<(String, int)> lineSummaries(List<Episode> episodes) =>
    [for (final line in collectLines(episodes)) (line, lineCount(episodes, line))];

/// 一次遍历同时得到「每条线路的集数」和「该线路首集」。
///
/// 详情页曾经对每条线路各跑一遍 [lineCount]（N 条线路 × M 集），
/// 千集番剧上是近万次比较。线路测速还需要首集地址，顺手一起收。
Map<String, ({int count, Episode first})> lineBrief(List<Episode> episodes) {
  final out = <String, ({int count, Episode first})>{};
  for (final ep in episodes) {
    final old = out[ep.line];
    out[ep.line] = (count: (old?.count ?? 0) + 1, first: old?.first ?? ep);
  }
  return out;
}

/// 某线路的集数。
int lineCount(List<Episode> episodes, String line) {
  var n = 0;
  for (final ep in episodes) {
    if (ep.line == line) n++;
  }
  return n;
}

/// 某线路所有集在扁平列表里的全局下标（按播放顺序）。
List<int> lineIndices(List<Episode> episodes, String line) {
  final indices = <int>[];
  for (var i = 0; i < episodes.length; i++) {
    if (episodes[i].line == line) indices.add(i);
  }
  return indices;
}

/// 全局下标对应的线内序号（1 起）；越界返回 0。
int lineOrdinal(List<Episode> episodes, int globalIndex) {
  if (globalIndex < 0 || globalIndex >= episodes.length) return 0;
  final line = episodes[globalIndex].line;
  var ordinal = 0;
  for (var i = 0; i <= globalIndex; i++) {
    if (episodes[i].line == line) ordinal++;
  }
  return ordinal;
}

/// 按 Episode 对象找线内序号（1 起）；找不到返回 1（UI 至少要显示一个集号）。
int lineOrdinalOf(List<Episode> episodes, Episode episode) {
  for (var i = 0, ordinal = 0; i < episodes.length; i++) {
    if (episodes[i].line == episode.line) ordinal++;
    if (episodes[i] == episode) return ordinal < 1 ? 1 : ordinal;
  }
  return 1;
}

/// 线内上/下一集的全局下标；本线路到头返回 -1（UI 应禁用按钮）。
///
/// [delta] 只接受 -1 / +1；其它值返回 -1。
int siblingInLine(List<Episode> episodes, int globalIndex, int delta) {
  if ((delta != -1 && delta != 1) ||
      globalIndex < 0 ||
      globalIndex >= episodes.length) {
    return -1;
  }
  final indices = lineIndices(episodes, episodes[globalIndex].line);
  final pos = indices.indexOf(globalIndex);
  if (pos < 0) return -1;
  final next = pos + delta;
  if (next < 0 || next >= indices.length) return -1;
  return indices[next];
}

/// 换线路后的目标集全局下标。
///
/// 保留线内集号（Kazumi 的 Road.data 各线路独立但用户预期看同一集），
/// 新线路集数不足时回退到它的首集；新线路无集返回 -1。
int targetInLine(List<Episode> episodes, String line, int ordinal) {
  final indices = lineIndices(episodes, line);
  if (indices.isEmpty) return -1;
  if (ordinal > 0 && ordinal <= indices.length) return indices[ordinal - 1];
  return indices.first;
}

/// 历史续播目标：记录的下标若属于所选线路就续播，否则落回该线路首集。
int resumeInLine(
  List<Episode> episodes,
  String line,
  int? startEpisode,
) {
  final lineStart = lineIndices(episodes, line);
  if (lineStart.isEmpty) return -1;
  if (startEpisode != null &&
      startEpisode >= 0 &&
      startEpisode < episodes.length &&
      episodes[startEpisode].line == line) {
    return startEpisode;
  }
  return lineStart.first;
}

/// 地址是否像 HLS（m3u8）。
///
/// 只用来给地址贴标签（播放源列表展示、日志排查），**不要拿它去设 mpv 属性**。
///
/// ⚠️ 历史上这里被当成"必须显式指定 `demuxer-lavf-format=hls`，否则打不开"的依据，
/// 实测正好相反：本机 libmpv 上 `demuxer=lavf` + `demuxer-lavf-format=hls`
/// 会让 HLS 永远卡在 buffering（时长恒 0、连错误都不报），是"动漫全都播不了"的
/// 直接原因。ffmpeg 处理 HLS 时会自己读 `#EXTM3U` 嗅探，不需要也不应该手动指定。
bool looksLikeHls(String url) {
  final lower = url.toLowerCase();
  return lower.contains('m3u8') || lower.contains('.m3u');
}
