/// 应用设置 —— 默认值与 Python 版 config/settings.py 完全一致。
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_database.dart';

class AppSettings {
  const AppSettings({
    this.theme = 'daylight',
    this.activeMode = 'music',
    this.volume = 0.7,
    this.playbackMode = 'list_loop',
    this.requestTimeoutSeconds = 45,
    this.videoSearchMaxPages = 5,
    this.videoSourceTimeoutMs = 10000,
    this.videoFilterAdult = true,
    this.proxyEnabled = true,
    this.playerAutoplay = true,
    this.playerSpeed = 1.0,
    this.playerDanmaku = false,
    this.playerAdFilter = false,
    this.searchLimitPerSource = 20,
    this.searchTimeoutSeconds = 15,
    this.animeRuleAutoUpdate = false,
    this.backgroundPath = '',
  });

  factory AppSettings.fromMap(Map<String, Object?> raw) {
    Object? get(String k, [String? alt]) => raw[k] ?? (alt != null ? raw[alt] : null);
    T asT<T>(Object? v, T fallback) => v is T ? v : fallback;
    return AppSettings(
      theme: asT(get('theme'), 'daylight'),
      activeMode: asT(get('active_mode'), 'music'),
      volume: asT(get('volume'), 0.7).toDouble(),
      playbackMode: asT(get('playback_mode'), 'list_loop'),
      requestTimeoutSeconds: asT(get('request_timeout_seconds'), 45),
      videoSearchMaxPages: asT(get('video_search_max_pages'), 5),
      videoSourceTimeoutMs: asT(get('video_source_timeout_ms'), 10000),
      videoFilterAdult: asT(get('video_filter_adult'), true),
      proxyEnabled: asT(get('proxy_enabled'), true),
      playerAutoplay: asT(get('player_autoplay'), true),
      playerSpeed: asT(get('player_speed'), 1.0).toDouble(),
      playerDanmaku: asT(get('player_danmaku'), false),
      playerAdFilter: asT(get('player_ad_filter'), false),
      searchLimitPerSource: asT(get('search_limit_per_source'), 20),
      searchTimeoutSeconds: asT(get('search_timeout_seconds'), 15),
      animeRuleAutoUpdate: asT(get('anime_rule_auto_update'), false),
      backgroundPath: asT(get('background_image'), ''),
    );
  }

  final String theme;
  final String activeMode;
  final double volume;
  final String playbackMode;
  final int requestTimeoutSeconds;
  final int videoSearchMaxPages;
  final int videoSourceTimeoutMs;
  final bool videoFilterAdult;
  final bool proxyEnabled;
  final bool playerAutoplay;
  final double playerSpeed;
  final bool playerDanmaku;
  final bool playerAdFilter;
  final int searchLimitPerSource;
  final int searchTimeoutSeconds;
  final bool animeRuleAutoUpdate;

  /// 背景层素材路径（图片/视频，与 Python 版 background_image 同键）。
  final String backgroundPath;

  AppSettings copyWith({
    String? theme,
    String? activeMode,
    double? volume,
    String? playbackMode,
    int? videoSearchMaxPages,
    int? videoSourceTimeoutMs,
    bool? videoFilterAdult,
    bool? proxyEnabled,
    bool? playerAutoplay,
    double? playerSpeed,
    bool? playerDanmaku,
    bool? playerAdFilter,
    int? searchLimitPerSource,
    int? searchTimeoutSeconds,
    bool? animeRuleAutoUpdate,
    String? backgroundPath,
  }) {
    return AppSettings(
      theme: theme ?? this.theme,
      activeMode: activeMode ?? this.activeMode,
      volume: volume ?? this.volume,
      playbackMode: playbackMode ?? this.playbackMode,
      requestTimeoutSeconds: requestTimeoutSeconds,
      videoSearchMaxPages: videoSearchMaxPages ?? this.videoSearchMaxPages,
      videoSourceTimeoutMs: videoSourceTimeoutMs ?? this.videoSourceTimeoutMs,
      videoFilterAdult: videoFilterAdult ?? this.videoFilterAdult,
      proxyEnabled: proxyEnabled ?? this.proxyEnabled,
      playerAutoplay: playerAutoplay ?? this.playerAutoplay,
      playerSpeed: playerSpeed ?? this.playerSpeed,
      playerDanmaku: playerDanmaku ?? this.playerDanmaku,
      playerAdFilter: playerAdFilter ?? this.playerAdFilter,
      searchLimitPerSource: searchLimitPerSource ?? this.searchLimitPerSource,
      searchTimeoutSeconds: searchTimeoutSeconds ?? this.searchTimeoutSeconds,
      animeRuleAutoUpdate: animeRuleAutoUpdate ?? this.animeRuleAutoUpdate,
      backgroundPath: backgroundPath ?? this.backgroundPath,
    );
  }
}

/// 设置加载 / 修改 Provider。
class SettingsController extends AsyncNotifier<AppSettings> {
  @override
  Future<AppSettings> build() async {
    final raw = await AppDatabase.instance.loadSettings();
    return AppSettings.fromMap(raw);
  }

  Future<void> save(AppSettings Function(AppSettings) fn) async {
    final current = state.value ?? const AppSettings();
    final next = fn(current);
    state = AsyncData(next);
    final db = AppDatabase.instance;
    await db.saveSetting('theme', next.theme);
    await db.saveSetting('active_mode', next.activeMode);
    await db.saveSetting('volume', next.volume);
    await db.saveSetting('playback_mode', next.playbackMode);
    await db.saveSetting('video_search_max_pages', next.videoSearchMaxPages);
    await db.saveSetting('video_source_timeout_ms', next.videoSourceTimeoutMs);
    await db.saveSetting('video_filter_adult', next.videoFilterAdult);
    await db.saveSetting('proxy_enabled', next.proxyEnabled);
    await db.saveSetting('player_autoplay', next.playerAutoplay);
    await db.saveSetting('player_speed', next.playerSpeed);
    await db.saveSetting('player_danmaku', next.playerDanmaku);
    await db.saveSetting('player_ad_filter', next.playerAdFilter);
    await db.saveSetting('background_image', next.backgroundPath);
  }
}

final settingsProvider =
    AsyncNotifierProvider<SettingsController, AppSettings>(
        SettingsController.new);
