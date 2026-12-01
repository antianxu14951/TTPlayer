/// 播放器内的小组件：线路标签 / 控制栏按钮。
library;

import 'package:flutter/material.dart';

/// 当前线路标签（播放器底部控制栏里，深色胶囊）。
class AnimeLineChip extends StatelessWidget {
  const AnimeLineChip({
    super.key,
    required this.line,
    required this.accent,
  });

  final String line;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white24),
      ),
      alignment: Alignment.center,
      child: Text(
        line,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11.5, color: Colors.white70),
      ),
    );
  }
}

/// 控制栏文字按钮（选集 / 线路）。
class AnimeBarButton extends StatelessWidget {
  const AnimeBarButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: Material(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          hoverColor: Colors.white.withValues(alpha: 0.12),
          onTap: onTap,
          child: Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: Colors.white),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: const TextStyle(fontSize: 11.5, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
