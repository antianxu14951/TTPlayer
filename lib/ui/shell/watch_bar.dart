/// 视频观看态在全局标题栏展示的信息。
///
/// VideoView 进入观看态时写入，退出（含切走标签 dispose 兜底）时清空；
/// AppShell 的 _TopBar watch 该 provider，在设置按钮左侧显示返回键与片名。
/// 独立成文件避免 app_shell.dart ↔ video_view.dart 循环依赖。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class WatchBarInfo {
  const WatchBarInfo({
    required this.title,
    required this.subtitle,
    required this.episodeCount,
    required this.onBack,
  });

  final String title;
  final String subtitle;
  final int episodeCount;
  final VoidCallback onBack;
}

final watchBarProvider = StateProvider<WatchBarInfo?>((ref) => null);
