/// 三模式外壳：音乐 / 视频 / 动漫 顶部胶囊切换 + 逐页切换动画。
library;
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/settings_store.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/update_providers.dart';
import '../../core/update/version.dart';
import '../anime/anime_view.dart';
import '../music/music_view.dart';
import '../settings/settings_page.dart';
import '../video/video_view.dart';
import 'watch_bar.dart';
import 'window_state.dart';

/// 当前激活模式（music / video / anime）。
class ActiveModeController extends Notifier<String> {
  @override
  String build() {
    final saved = ref.read(settingsProvider).value?.activeMode ?? 'music';
    return saved;
  }

  Future<void> setMode(String mode) async {
    state = mode;
    await ref.read(settingsProvider.notifier).save(
          (s) => s.copyWith(activeMode: mode),
        );
  }
}

final activeModeProvider =
    NotifierProvider<ActiveModeController, String>(ActiveModeController.new);

/// Windows 引擎的无障碍桥存在上游 bug（flutter/flutter#182444 等）：
/// 语义节点脱离/重挂时序列化不完整，切换模式时刷
/// "Failed to update ui::AXTree, error: Nodes left pending" 错误。
/// 桌面播放器无屏幕阅读器需求，在 Windows 上直接关闭语义树，
/// 从源头消除该噪音；其他平台保持语义不变。
Widget _suppressWindowsSemantics({required Widget child}) {
  if (!Platform.isWindows) return child;
  return ExcludeSemantics(child: child);
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  /// 会话内只提示一次：启动检查可能在用户操作任意页面时才有结果。
  bool _updateHintShown = false;

  @override
  void initState() {
    super.initState();
    // 应用更新检查放首帧之后：不阻塞窗口出现，失败也完全静默。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(appUpdateProvider.notifier).autoCheck());
    });
  }

  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(activeModeProvider);
    // 发现新版本只给一条可忽略的提示，绝不打断播放（旧 update.py 是
    // 启动即强制升级，用户没有选择权，这里刻意不做成弹窗）。
    ref.listen<AppUpdateState>(appUpdateProvider, (previous, next) {
      final info = next.info;
      if (info == null || _updateHintShown) return;
      _updateHintShown = true;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text('发现新版本 ${info.tag}'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: '查看',
            onPressed: () => openSettingsSheet(context),
          ),
        ),
      );
    });
    return Scaffold(
      body: ValueListenableBuilder<bool>(
        valueListenable: windowFullscreen,
        builder: (context, fullscreen, _) => Column(
          children: [
            // ⚠️ 顶栏/底栏不能用 if 条件插拔：Column 按位置匹配 Element，
            // 一旦少了一个槽，Expanded 整棵子树（含播放器/观看页状态）会被
            // 销毁重建 —— 表现为一点全屏就退回推荐页。Offstage 只隐藏
            // 不卸载，槽位永远稳定。
            Offstage(offstage: fullscreen, child: _TopBar(mode: mode)),
            Expanded(
              // IndexedStack 保持三页状态（切回音乐不重置队列页）。
              child: _suppressWindowsSemantics(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: KeyedSubtree(
                    key: ValueKey(mode),
                    child: switch (mode) {
                      'video' => const VideoView(),
                      'anime' => const AnimeView(),
                      _ => const MusicView(),
                    },
                  ),
                ),
              ),
            ),
            // 版权栏：固定在最下方，任何模式/任何页面状态下都常驻可见。
            Offstage(offstage: fullscreen, child: const _FooterBar()),
          ],
        ),
      ),
    );
  }
}

/// 固定版权栏：细条不占空间，左侧合规声明（可截断），右侧版本号。
class _FooterBar extends StatelessWidget {
  const _FooterBar();

  static const _compliance =
      '正版平台不易，请尊重版权，支持正版。本项目仅供技术交流，不接受任何商业'
      '（包括但不限于广告等）合作及捐赠。禁止以任何方式售卖或转售代码以及打包文件。';

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return Container(
      height: 26,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _compliance,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ),
          const SizedBox(width: 16),
          Text(
            '© 2026 TT播放器 · $kAppVersionString',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends ConsumerWidget {
  const _TopBar({required this.mode});

  final String mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    final watch = ref.watch(watchBarProvider);
    return Container(
      height: 60,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          const _BrandBadge(),
          const SizedBox(width: 18),
          _ModeSwitcher(mode: mode),
          const Spacer(),
          // 视频观看态：返回键 + 片名信息内嵌在标题栏，紧挨设置左侧。
          if (watch != null) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '返回搜索',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back, size: 20),
                    onPressed: watch.onBack,
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 250,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          watch.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          watch.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: c.accentTint,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${watch.episodeCount} 集',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFF5513A),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
          ],
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined, size: 22),
            onPressed: () => openSettingsSheet(context),
          ),
        ],
      ),
    );
  }
}

/// 设置入口：底部弹层承载设置页。
///
/// 提成顶层函数是为了让启动时的"发现新版本"提示也能直接打开它。
void openSettingsSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => SizedBox(
      height: MediaQuery.of(context).size.height * 0.85,
      child: const SettingsSheet(),
    ),
  );
}

/// 设置入口（底部弹层承载设置页）。
class SettingsSheet extends StatelessWidget {
  const SettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return const SettingsPage();
  }
}

class _BrandBadge extends StatelessWidget {
  const _BrandBadge();

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Image.asset(
            'assets/logo.png',
            width: 30,
            height: 30,
            fit: BoxFit.cover,
          ),
        ),
        const SizedBox(width: 9),
        Text(
          'TT播放器',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: c.muted,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(width: 6),
        // 左上角品牌旁的小号版本徽章，与窗口标题一致。
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: c.accentTint,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            kAppVersionString,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: c.accent,
            ),
          ),
        ),
      ],
    );
  }
}

class _ModeSwitcher extends ConsumerWidget {
  const _ModeSwitcher({required this.mode});

  final String mode;

  static const _items = [
    ('music', Icons.music_note_rounded, '音乐'),
    ('video', Icons.smart_display_outlined, '视频'),
    ('anime', Icons.animation_outlined, '动漫'),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ttColors(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (id, icon, label) in _items)
            _ModeSegment(
              label: label,
              icon: icon,
              selected: mode == id,
              onTap: () =>
                  ref.read(activeModeProvider.notifier).setMode(id),
            ),
        ],
      ),
    );
  }
}

class _ModeSegment extends StatelessWidget {
  const _ModeSegment({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
      decoration: BoxDecoration(
        color: selected ? c.accent : Colors.transparent,
        borderRadius: BorderRadius.circular(999),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Row(
          children: [
            Icon(
              icon,
              size: 16,
              color: selected ? Colors.white : c.muted,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : c.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

