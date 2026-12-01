/// 视频 / 动漫媒体模型 —— 对应 Python 版 core/media/models.py。
import 'package:equatable/equatable.dart';

enum MediaKind { music, video, anime }

String mediaKindName(MediaKind kind) {
  switch (kind) {
    case MediaKind.music:
      return 'music';
    case MediaKind.video:
      return 'video';
    case MediaKind.anime:
      return 'anime';
  }
}

/// 源健康度状态：连续失败阶梯停用（30min → 24h → 长期）。
enum HealthState { ok, cooling30m, cooling24h, disabled }

/// 视频源（Apple CMS V10 API）。
class VideoSource extends Equatable {
  const VideoSource({
    required this.id,
    required this.name,
    required this.url,
    this.detail = '',
    this.enabled = true,
    this.isAdult = false,
    this.health = HealthState.ok,
    this.failures = 0,
    this.disabledUntil = 0.0,
    this.createdAt = '',
  });

  factory VideoSource.fromMap(Map<String, Object?> m) => VideoSource(
        id: m['id'] as String,
        name: (m['name'] ?? '') as String,
        url: (m['url'] ?? '') as String,
        detail: (m['detail'] ?? '') as String,
        enabled: (m['enabled'] ?? 0) == 1,
        isAdult: (m['is_adult'] ?? 0) == 1,
        failures: (m['failures'] ?? 0) as int,
        disabledUntil: ((m['disabled_until'] ?? 0) as num).toDouble(),
        createdAt: (m['created_at'] ?? '') as String,
      );

  final String id;
  final String name;
  final String url;

  /// 详情页根地址（HTML 兜底解析用），可空。
  final String detail;
  final bool enabled;
  final bool isAdult;
  final HealthState health;
  final int failures;
  final double disabledUntil;
  final String createdAt;

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'url': url,
        'detail': detail,
        'enabled': enabled ? 1 : 0,
        'is_adult': isAdult ? 1 : 0,
        'failures': failures,
        'disabled_until': disabledUntil,
        'created_at': createdAt,
      };

  VideoSource copyWith({
    String? id,
    String? name,
    String? url,
    String? detail,
    bool? enabled,
    bool? isAdult,
    HealthState? health,
    int? failures,
    double? disabledUntil,
    String? createdAt,
  }) {
    return VideoSource(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      detail: detail ?? this.detail,
      enabled: enabled ?? this.enabled,
      isAdult: isAdult ?? this.isAdult,
      health: health ?? this.health,
      failures: failures ?? this.failures,
      disabledUntil: disabledUntil ?? this.disabledUntil,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  List<Object?> get props => [id, name, url, enabled];
}

/// 影片条目（搜索结果 / 详情）。
class MediaItem extends Equatable {
  const MediaItem({
    required this.id,
    required this.kind,
    required this.title,
    required this.source,
    this.category = '',
    this.year = '',
    this.area = '',
    this.remarks = '',
    this.cover = '',
    this.content = '',
    this.rawId = '',
    this.lineNames = const [],
  });

  final String id;
  final MediaKind kind;
  final String title;
  final String source;
  final String category;
  final String year;
  final String area;
  final String remarks;
  final String cover;
  final String content;

  /// 源站内的原始 id（详情接口用）。
  final String rawId;

  /// 播放线路名（详情后填充）。
  final List<String> lineNames;

  MediaItem copyWith({List<String>? lineNames}) => MediaItem(
        id: id,
        kind: kind,
        title: title,
        source: source,
        category: category,
        year: year,
        area: area,
        remarks: remarks,
        cover: cover,
        content: content,
        rawId: rawId,
        lineNames: lineNames ?? this.lineNames,
      );

  @override
  List<Object?> get props => [id, kind, title, source, rawId];
}

/// 单集。
class Episode extends Equatable {
  const Episode({
    required this.id,
    required this.mediaId,
    required this.title,
    required this.url,
    this.index = 0,
    this.line = '',
    this.headers = const {},
  });

  final String id;
  final String mediaId;
  final String title;
  final String url;
  final int index;
  final String line;
  final Map<String, String> headers;

  @override
  List<Object?> get props => [id, mediaId, title, url, index, line];
}

/// 跨源分组后的影片组（LibreTV 对齐：片名+年份一桶）。
class MediaGroup extends Equatable {
  const MediaGroup({
    required this.title,
    required this.year,
    required this.items,
    this.remarks = '',
    this.cover = '',
    this.score = 0,
  });

  final String title;
  final String year;
  final List<MediaItem> items;
  final String remarks;
  final String cover;

  /// 相关性得分，越大越相关。
  final int score;

  @override
  List<Object?> get props => [title, year, items.length, score];
}

/// 续播进度。
class MediaProgress extends Equatable {
  const MediaProgress({
    required this.kind,
    required this.mediaId,
    required this.episodeId,
    this.positionMs = 0,
    this.durationMs = 0,
    this.status = 'watching',
    this.updatedAt = '',
  });

  final MediaKind kind;
  final String mediaId;
  final String episodeId;
  final int positionMs;
  final int durationMs;
  final String status;
  final String updatedAt;

  @override
  List<Object?> get props => [kind, mediaId, episodeId, positionMs];
}

/// 视频观看历史条目（完整展示信息，便于首页"继续观看"直接出卡片）。
class VideoHistoryEntry extends Equatable {
  const VideoHistoryEntry({
    required this.mediaId,
    required this.title,
    required this.source,
    required this.rawId,
    this.cover = '',
    this.year = '',
    this.category = '',
    this.remarks = '',
    this.episodeId = '',
    this.episodeTitle = '',
    this.positionMs = 0,
    this.durationMs = 0,
    this.updatedAt = 0,
  });

  final String mediaId;
  final String title;
  final String source;
  final String rawId;
  final String cover;
  final String year;
  final String category;
  final String remarks;
  final String episodeId;
  final String episodeTitle;
  final int positionMs;
  final int durationMs;
  final double updatedAt;

  /// 观看进度百分比（0~100），无时长时返回 0。
  double get progress => durationMs > 0
      ? (positionMs / durationMs * 100).clamp(0.0, 100.0)
      : 0.0;

  /// 转成可点击的影片条目（复用搜索结果的 VideoGroup 展示）。
  MediaItem toMediaItem() => MediaItem(
        id: mediaId,
        kind: MediaKind.video,
        title: title,
        source: source,
        cover: cover,
        year: year,
        category: category,
        remarks: remarks,
        rawId: rawId,
      );

  @override
  List<Object?> get props => [mediaId, episodeId, updatedAt];
}

/// 动漫观看历史条目（对齐 VideoHistoryEntry：可从历史页直接续播）。
class AnimeHistoryEntry extends Equatable {
  const AnimeHistoryEntry({
    required this.name,
    required this.ruleName,
    required this.sourceId,
    this.cover = '',
    this.episodeId = '',
    this.episodeTitle = '',
    this.episodeIndex = 0,
    this.positionMs = 0,
    this.durationMs = 0,
    this.updatedAt = 0,
  });

  /// 番剧名（与规则名一起构成唯一键，跨集更新同一条记录）。
  final String name;

  /// 命中的规则名，续播时按名找回规则。
  final String ruleName;

  /// 分集请求参数（AnimeHit.sourceId）。
  final String sourceId;
  final String cover;
  final String episodeId;
  final String episodeTitle;
  final int episodeIndex;
  final int positionMs;
  final int durationMs;
  final double updatedAt;

  /// 观看进度百分比（0~100），无时长时返回 0。
  double get progress => durationMs > 0
      ? (positionMs / durationMs * 100).clamp(0.0, 100.0)
      : 0.0;

  @override
  List<Object?> get props => [name, ruleName, episodeId, updatedAt];
}

