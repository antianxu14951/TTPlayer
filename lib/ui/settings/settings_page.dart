/// 设置页：外观（四主题）/ 背景层 / 播放 / 聚合搜索 / 关于。
library;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/anime/rule_bundle.dart';
import '../../core/anime/rule_updater.dart';
import '../../core/db/app_database.dart';
import '../../core/db/settings_store.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/palette.dart';
import 'update_section.dart';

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
          _SectionTitle('动漫规则'),
          const SizedBox(height: 8),
          const _AnimeRuleSection(),
          const SizedBox(height: 24),
          _SectionTitle('关于'),
          const SizedBox(height: 8),
          const AppVersionSection(),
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

/// KazumiRules 规则：在线更新（KazumiRules 官方仓库）+ 启用开关 + 内置重载。
///
/// 【2026-12-02】之前只有「重新同步」——那是把随包的 sources/anime/*.json
/// 重新导入一遍，规则内容永远不会变。站点改名或换域名后只能等新版本。
/// 现在接上官方仓库的 `index.json`：按版本号增量更新，启动时后台自动检查。
class _AnimeRuleSection extends ConsumerStatefulWidget {
  const _AnimeRuleSection();

  @override
  ConsumerState<_AnimeRuleSection> createState() => _AnimeRuleSectionState();
}

class _AnimeRuleSectionState extends ConsumerState<_AnimeRuleSection> {
  bool _checking = false;

  Future<void> _checkOnline() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final result = await KazumiRuleUpdater().run();
      ref.invalidate(animeRulesProvider);
      ref.invalidate(animeRuleUpdateMetaProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.ok
                ? result.message
                : '${result.message}：${result.detail}',
          ),
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('检查更新失败：$e')));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _reloadBundled() async {
    final result = await syncBundledAnimeRules();
    ref.invalidate(animeRulesProvider);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '内置规则重载完成：新增 ${result.added}，'
          '更新 ${result.updated}，共 ${result.total} 条',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final async = ref.watch(animeRulesProvider);
    final meta = ref.watch(animeRuleUpdateMetaProvider).value;

    final status = describeRuleUpdateAge(meta?.checkedAt);
    final lastMessage = (meta?.message ?? '').trim();

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_stories_outlined, size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'KazumiRules 在线规则',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
                TextButton.icon(
                  onPressed: _checking ? null : _checkOnline,
                  icon: _checking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_download_outlined, size: 17),
                  label: Text(_checking ? '检查中…' : '检查更新'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26, right: 4, bottom: 4),
              child: Text(
                lastMessage.isEmpty ? status : '$status · $lastMessage',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.4),
              ),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '启动时自动检查更新',
                style: TextStyle(fontSize: 12.5),
              ),
              subtitle: Text(
                '每 6 小时最多一次；站点改名或换域名后不用等新版本',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              value: settings.animeRuleAutoUpdate,
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .save((s) => s.copyWith(animeRuleAutoUpdate: v)),
            ),
            Divider(height: 18, color: c.border),
            async.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Text('正在读取规则…', style: TextStyle(fontSize: 12)),
              ),
              error: (e, _) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Text('规则读取失败：$e',
                    style: const TextStyle(fontSize: 12)),
              ),
              data: (rules) {
                final enabled = rules.where((r) => r.enabled).length;
                if (rules.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Text('暂无规则', style: TextStyle(fontSize: 12)),
                  );
                }
                return ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    '共 ${rules.length} 条，已启用 $enabled 条（点击展开）',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  children: [
                    for (final rule in rules)
                      SwitchListTile(
                        dense: true,
                        title: Text(
                          rule.name,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        subtitle: Text(
                          '${rule.origin == 'kazumi' ? 'Kazumi' : '自定义'}'
                          '${rule.version.isEmpty ? '' : ' · v${rule.version}'}',
                          style: const TextStyle(fontSize: 11),
                        ),
                        value: rule.enabled,
                        onChanged: (v) async {
                          await AppDatabase.instance
                              .upsertAnimeRule(rule.copyWith(enabled: v));
                          ref.invalidate(animeRulesProvider);
                        },
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: _reloadBundled,
                        icon: const Icon(Icons.restore_rounded, size: 16),
                        label: const Text(
                          '从内置文件重载',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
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
