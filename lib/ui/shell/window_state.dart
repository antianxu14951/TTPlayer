/// 窗口级全屏状态（视频 / 动漫播放页共用）。
///
/// 壳层（AppShell）监听它：全屏时隐藏顶部标题栏与底部版权栏，让画面独占
/// 整个窗口；退出全屏自动恢复。用 ValueNotifier 而不是 Riverpod provider，
/// 是因为两个播放控件（_WatchPage / AnimePlayerControls）都是普通
/// StatefulWidget，避免为此把整条 widget 链改成 Consumer。
library;
import 'package:flutter/foundation.dart';

/// 是否处于播放全屏。写入点：
/// - 视频页按钮切换（video_view _toggleFullscreen）；
/// - 动漫控制栏切换与 WindowListener 同步（anime_player_controls）；
/// - 退出播放页时强制复位 false（video dispose / anime stage dispose）。
final ValueNotifier<bool> windowFullscreen = ValueNotifier<bool>(false);
