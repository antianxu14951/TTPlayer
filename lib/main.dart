library;
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'core/anime/rule_bundle.dart';
import 'core/anime/rule_updater.dart';
import 'core/db/app_database.dart';
import 'core/db/settings_store.dart';
import 'core/music/lx_source.dart';
import 'core/net/proxy_server.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/palette.dart';
import 'core/update/version.dart';
import 'core/video/source_bundle.dart';
import 'ui/shell/app_shell.dart';
import 'ui/shell/background_layer.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  await windowManager.ensureInitialized();
  const windowOptions = WindowOptions(
    size: Size(1280, 820),
    // 标题带版本号：kAppVersionString 由 tool/bump.dart 随发版统一更新。
    title: 'TT播放器 $kAppVersionString',
    center: true,
    backgroundColor: Colors.transparent,
    titleBarStyle: TitleBarStyle.normal,
  );
  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    // 固定窗口尺寸，禁止用户拉伸。
    await windowManager.setResizable(false);
    await windowManager.show();
    await windowManager.focus();
  });

  await AppDatabase.initialize();
  // Kazumi 规则是内置资产，同步是纯本地 IO，先导入再进入 UI 避免搜索空窗。
  await syncBundledAnimeRules();
  // 在线增量更新放后台：受「自动检查更新」开关控制，并按 6 小时节流，
  // 失败静默（用户没主动点，不该被弹窗打扰）。
  unawaited(autoCheckAnimeRuleUpdate());
  // 本地代理、LX 音源脚本、sources/video 采集源订阅均不阻塞 UI。
  unawaited(proxyServer.start());
  unawaited(bootstrapLxSources());
  unawaited(syncBundledVideoSources());

  // Windows 引擎的无障碍桥（accessibility_bridge.cc）有上游 bug：
  // 语义节点脱离/重挂时会刷 "Failed to update ui::AXTree" 错误噪音。
  // 桌面播放器无屏幕阅读器需求，在 Windows 上直接排除整棵语义树。
  // 必须在最外层包住（含 TopBar / 背景层 / AnimatedSwitcher 切换的子树），
  // 只包内容区时，顶栏与过渡期的节点脱离仍会触发报错。
  final app = const ProviderScope(child: TTPlayerApp());
  runApp(Platform.isWindows ? ExcludeSemantics(child: app) : app);
}

class TTPlayerApp extends ConsumerWidget {
  const TTPlayerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final palette = paletteById(settings.value?.theme ?? 'daylight');
    return MaterialApp(
      title: 'TT播放器 $kAppVersionString',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(palette),
      builder: (context, child) {
        // 色板扩展色挂进主题，业务代码经 ttColors(context) 取色。
        final base = Theme.of(context);
        return Theme(
          data: base.copyWith(extensions: [ttColorsFrom(palette)]),
          child: BackgroundHost(child: child),
        );
      },
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      locale: const Locale('zh', 'CN'),
      home: const AppShell(),
    );
  }
}

/// 根级背景层：盖在全部 UI 之上（与 Python 版一致），鼠标事件穿透。
class BackgroundHost extends StatelessWidget {
  const BackgroundHost({super.key, required this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child ?? const SizedBox.shrink(),
        const Positioned.fill(child: BackgroundLayer()),
      ],
    );
  }
}
