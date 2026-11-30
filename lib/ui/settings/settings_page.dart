/// 设置页：外观（四主题）/ 背景层 / 播放 / 聚合搜索 / 关于。
library;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/settings_store.dart';
import '../../core/theme/palette.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          _SectionTitle('外观'),
          const SizedBox(height: 12),
          // 四主题预览卡
          Row(
            children: [
              for (final p in kPalettes)
                Expanded(
                  child: _ThemeCard(
                    palette: p,
                    selected: settings.theme == p.id,
                    onTap: () => ref
                        .read(settingsProvider.notifier)
                        .save((s) => s.copyWith(theme: p.id)),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 24),
          _SectionTitle('背景层'),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.wallpaper_rounded),
            title: Text(
              settings.backgroundPath.isEmpty
                  ? '未设置背景（支持图片或视频，20% 透明度全窗铺陈）'
                  : settings.backgroundPath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton.icon(
                  onPressed: () => _pickBackground(context, ref),
                  icon: const Icon(Icons.file_open_outlined, size: 18),
                  label: const Text('选择文件'),
                ),
                if (settings.backgroundPath.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => ref
                        .read(settingsProvider.notifier)
                        .save((s) => s.copyWith(backgroundPath: '')),
                    icon: const Icon(Icons.clear_outlined, size: 18),
                    label: const Text('清除'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          _SectionTitle('播放'),
          const SizedBox(height: 8),
          SwitchListTile(
            title: const Text('视频自动连播'),
            value: settings.playerAutoplay,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .save((s) => s.copyWith(playerAutoplay: v)),
          ),
          SwitchListTile(
            title: const Text('过滤成人内容（视频搜索）'),
            value: settings.videoFilterAdult,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .save((s) => s.copyWith(videoFilterAdult: v)),
          ),
          SwitchListTile(
            title: const Text('启用本地媒体代理（补 UA/Referer、重写 m3u8）'),
            value: settings.proxyEnabled,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .save((s) => s.copyWith(proxyEnabled: v)),
          ),
          const SizedBox(height: 24),
          _SectionTitle('聚合搜索'),
          const SizedBox(height: 8),
          ListTile(
            title: const Text('单源超时'),
            subtitle: Slider(
              min: 2000,
              max: 60000,
              divisions: 29,
              label: '${settings.videoSourceTimeoutMs} ms',
              value: settings.videoSourceTimeoutMs.toDouble(),
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .save((s) => s.copyWith(videoSourceTimeoutMs: v.round())),
            ),
          ),
          ListTile(
            title: const Text('最大搜索页数'),
            subtitle: Slider(
              min: 1,
              max: 50,
              divisions: 49,
              label: '${settings.videoSearchMaxPages} 页',
              value: settings.videoSearchMaxPages.toDouble(),
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .save((s) => s.copyWith(videoSearchMaxPages: v.round())),
            ),
          ),
          const SizedBox(height: 24),
          _SectionTitle('关于'),
          const SizedBox(height: 8),
          ListTile(
            title: const Text('TT播放器'),
            subtitle: const Text(
              'v3.0.0 · Flutter 重构版\n'
              '版本号以 version.py 为发布事实源；update.py 引导器保留',
              style: TextStyle(height: 1.5),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '© 2026 TT播放器 · 三色：底色 / 墨色 / 朱红',
            style: theme.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      title,
      style: theme.textTheme.headlineMedium?.copyWith(fontSize: 20),
    );
  }
}

/// 选择背景素材（图片/视频），对应 Python 版背景层设置。
Future<void> _pickBackground(BuildContext context, WidgetRef ref) async {
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: '选择背景图片或视频',
    type: FileType.custom,
    allowedExtensions: const [
      'png', 'jpg', 'jpeg', 'bmp', 'webp', 'gif',
      'mp4', 'm4v', 'avi', 'mov', 'mkv', 'webm',
    ],
  );
  final path = result?.files.single.path;
  if (path != null && path.isNotEmpty) {
    await ref
        .read(settingsProvider.notifier)
        .save((s) => s.copyWith(backgroundPath: path));
  }
}

class _ThemeCard extends StatelessWidget {
  const _ThemeCard({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final Palette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        margin: const EdgeInsets.only(right: 12),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected
                ? const Color(0xFFF5513A)
                : palette.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          children: [
            Column(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: palette.bg,
                    shape: BoxShape.circle,
                    border: Border.all(color: palette.border),
                  ),
                  child: Center(
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: const BoxDecoration(
                        color: Color(0xFFF5513A),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    palette.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: palette.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    selected ? '使用中' : '点击应用',
                    style: TextStyle(
                      fontSize: 11,
                      color: selected
                          ? const Color(0xFFF5513A)
                          : palette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
