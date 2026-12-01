/// 播放器内的两个状态小挂件：解析中 / 失败提示。
library;

import 'package:flutter/material.dart';

/// 解析中：转圈 + 正在解析的集名。
class AnimeResolvingBadge extends StatelessWidget {
  const AnimeResolvingBadge({
    super.key,
    required this.accent,
    this.episode = '',
  });

  final Color accent;
  final String episode;

  @override
  Widget build(BuildContext context) {
    final label = episode.isEmpty ? '正在解析播放地址…' : '正在解析：$episode';
    return Container(
      padding:
          const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xCC000000),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2, color: accent),
          ),
          const SizedBox(width: 12),
          Text(
            label,
            style: const TextStyle(fontSize: 13, color: Colors.white),
          ),
        ],
      ),
    );
  }
}

/// 失败 / 无资源提示：图标 + 文案 + 重试。
class AnimeHintBadge extends StatelessWidget {
  const AnimeHintBadge({
    super.key,
    required this.text,
    required this.accent,
    required this.onRetry,
    this.onSwitchRoad,
  });

  final String text;
  final Color accent;
  final VoidCallback onRetry;

  /// 「换个线路」：弹线路选择框，选完直接用新线路重播，不退出播放页。
  final VoidCallback? onSwitchRoad;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 460),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xCC000000),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline_rounded,
              size: 26, color: Colors.white54),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: Colors.white),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('重试'),
              ),
              if (onSwitchRoad != null)
                TextButton(
                  onPressed: onSwitchRoad,
                  child: const Text('换个线路'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
