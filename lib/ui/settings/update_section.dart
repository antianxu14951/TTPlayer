/// 设置页「关于 / 更新」区块 —— 旧 update.py 的引导壳在这里变成了应用内入口。
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/settings_store.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update/update_providers.dart';
import '../../core/update/update_service.dart';
import '../../core/update/version.dart';

class AppVersionSection extends ConsumerStatefulWidget {
  const AppVersionSection({super.key});

  @override
  ConsumerState<AppVersionSection> createState() => _AppVersionSectionState();
}

class _AppVersionSectionState extends ConsumerState<AppVersionSection> {
  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final update = ref.watch(appUpdateProvider);

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.album_outlined, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'TT播放器 $kAppVersionString',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$kAppCodename · $kReleaseDate 发布',
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: update.checking
                      ? null
                      : () => ref
                          .read(appUpdateProvider.notifier)
                          .manualCheck(),
                  icon: update.checking
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 17),
                  label: Text(update.checking ? '检查中…' : '检查更新'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 26, right: 4, top: 2),
              child: Text(
                _statusText(update, settings.appUpdateCheckedAt),
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: update.error.isNotEmpty
                      ? const Color(0xFFF5513A)
                      : c.muted,
                ),
              ),
            ),
            if (update.hasUpdate) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: c.accentTint,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.system_update_alt_rounded,
                      size: 17,
                      color: Color(0xFFF5513A),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '新版本 ${update.info!.tag}（${update.info!.sizeLabel}）',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => showUpdateDialog(context, update.info!),
                      child: const Text('立即更新'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 4),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '启动时自动检查应用更新',
                style: TextStyle(fontSize: 12.5),
              ),
              subtitle: Text(
                '每 6 小时最多一次；发现新版本只在设置里提示，不会自行安装',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              value: settings.appAutoUpdate,
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .save((s) => s.copyWith(appAutoUpdate: v)),
            ),
            Divider(height: 16, color: c.border),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => showReleaseNotes(context),
                  icon: const Icon(Icons.history_rounded, size: 16),
                  label: const Text(
                    '更新日志',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                const Spacer(),
                Text(
                  '© 2026 TT播放器',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _statusText(AppUpdateState update, int checkedAt) {
    if (update.error.isNotEmpty) return update.error;
    if (update.hasUpdate) {
      return '当前 $kAppVersionString，最新 ${update.info!.tag}';
    }
    if (update.upToDate) {
      return '已是最新版本 · 上次检查 ${_relativeTime(update.checkedAt)}';
    }
    if (checkedAt > 0) {
      return '上次检查 ${_relativeTime(checkedAt)}';
    }
    return '尚未检查过更新';
  }
}

String _relativeTime(int millis) {
  if (millis <= 0) return '未知';
  final diff = DateTime.now().difference(
    DateTime.fromMillisecondsSinceEpoch(millis),
  );
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  return '${diff.inDays} 天前';
}

/// 更新日志：把 kReleases 渲染成可滚动的版本列表。
Future<void> showReleaseNotes(BuildContext context) {
  final c = ttColors(context);
  return showDialog<void>(
    context: context,
    builder: (context) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '更新日志',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                itemCount: kReleases.length,
                separatorBuilder: (_, __) =>
                    Divider(height: 22, color: c.border),
                itemBuilder: (context, i) {
                  final r = kReleases[i];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            r.title,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFFF5513A),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${r.codename} · ${r.date}',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      for (final note in r.notes)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Container(
                                  width: 4,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: c.muted,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  note,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 更新对话框：展示版本与说明 → 下载（带进度）→ 重启并安装。
Future<void> showUpdateDialog(BuildContext context, UpdateInfo info) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(info: info),
  );
}

class _UpdateDialog extends ConsumerStatefulWidget {
  const _UpdateDialog({required this.info});

  final UpdateInfo info;

  @override
  ConsumerState<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends ConsumerState<_UpdateDialog> {
  bool _downloading = false;
  bool _installing = false;
  double _progress = 0;
  String _error = '';
  File? _file;
  CancelToken? _cancel;

  @override
  void dispose() {
    _cancel?.cancel('dialog closed');
    super.dispose();
  }

  Future<void> _startDownload() async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _error = '';
    });
    _cancel = CancelToken();
    try {
      final file = await const UpdateService().download(
        widget.info,
        cancelToken: _cancel,
        onProgress: (received, total) {
          if (!mounted || total <= 0) return;
          setState(() => _progress = (received / total).clamp(0.0, 1.0));
        },
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _file = file;
        _progress = 1;
      });
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$e';
      });
    }
  }

  Future<void> _install() async {
    final file = _file;
    if (file == null) return;
    setState(() {
      _installing = true;
      _error = '';
    });
    try {
      await const UpdateService().install(file);
      // install() 正常情况下以 exit(0) 结束进程，走不到这里。
      if (mounted) setState(() => _installing = false);
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _error = '安装失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = ttColors(context);
    final info = widget.info;
    final downloaded = _file != null;

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 600),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.system_update_alt_rounded,
                    size: 20,
                    color: Color(0xFFF5513A),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '发现新版本 ${info.tag}',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    '当前 $kAppVersionString',
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '安装包 ${info.sizeLabel} · ${info.assetName}',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surfaceAlt,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.border),
                  ),
                  child: SingleChildScrollView(
                    child: Text(
                      info.notes.isEmpty ? '（该版本没有填写更新说明）' : info.notes,
                      style: const TextStyle(fontSize: 12, height: 1.6),
                    ),
                  ),
                ),
              ),
              if (_downloading) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: _progress == 0 ? null : _progress,
                  minHeight: 5,
                ),
                const SizedBox(height: 6),
                Text(
                  '正在下载 ${(_progress * 100).toStringAsFixed(0)}%',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ],
              if (downloaded) ...[
                const SizedBox(height: 10),
                Text(
                  '安装会关闭程序，替换文件后自动重新启动。',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ],
              if (_error.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  _error,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: Color(0xFFF5513A),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _downloading || _installing
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(downloaded ? '稍后' : '取消'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _downloading || _installing
                        ? null
                        : (downloaded ? _install : _startDownload),
                    child: Text(
                      _installing
                          ? '正在安装…'
                          : downloaded
                              ? '重启并安装'
                              : '下载更新',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
