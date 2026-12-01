/// 应用更新状态（Riverpod）—— 启动静默检查与设置页手动检查共用一份状态。
///
/// 为什么不做成全局弹窗：旧 update.py 是在启动引导壳里"先升级再进主程序"，
/// 用户没有选择权。应用内更新更礼貌：启动时后台查一次，有新版只在设置页
/// 显示入口 + 一条可忽略的提示；真正重启安装必须由用户点按钮触发。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/settings_store.dart';
import 'update_service.dart';

class AppUpdateState {
  const AppUpdateState({
    this.checking = false,
    this.info,
    this.error = '',
    this.checkedAt = 0,
  });

  final bool checking;
  final UpdateInfo? info;
  final String error;

  /// 上次**成功**检查的时间（毫秒时间戳，0 = 从未成功）。
  final int checkedAt;

  bool get hasUpdate => info != null;

  /// 检查过、没报错、也没有新版本。
  bool get upToDate => !checking && info == null && error.isEmpty && checkedAt > 0;

  AppUpdateState copyWith({
    bool? checking,
    UpdateInfo? info,
    bool clearInfo = false,
    String? error,
    int? checkedAt,
  }) {
    return AppUpdateState(
      checking: checking ?? this.checking,
      info: clearInfo ? null : (info ?? this.info),
      error: error ?? this.error,
      checkedAt: checkedAt ?? this.checkedAt,
    );
  }
}

class AppUpdateController extends Notifier<AppUpdateState> {
  /// 启动自动检查节流：与动漫规则更新一致，6 小时最多一次。
  static const Duration checkInterval = Duration(hours: 6);

  @override
  AppUpdateState build() => const AppUpdateState();

  /// 启动时调用：受开关控制 + 按时间戳节流，失败完全静默。
  Future<void> autoCheck() async {
    // 启动首帧时设置可能还在异步读库（`.value` 为 null）。必须 await，
    // 否则这里会直接 return，自动检查永远不执行。
    AppSettings settings;
    try {
      settings = await ref.read(settingsProvider.future);
    } catch (_) {
      return;
    }
    if (!settings.appAutoUpdate) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final last = settings.appUpdateCheckedAt;
    if (last > 0 && now - last < checkInterval.inMilliseconds) return;
    // 自动检查不覆盖用户刚手动查到的结果。
    if (state.checkedAt > 0) return;
    await _run();
  }

  /// 设置页「检查更新」：无论是否到节流时间都真的查一次。
  Future<void> manualCheck() async {
    if (state.checking) return;
    await _run();
  }

  Future<void> _run() async {
    if (state.checking) return;
    state = state.copyWith(checking: true, error: '');
    final now = DateTime.now().millisecondsSinceEpoch;
    try {
      final info = await const UpdateService().check();
      state = AppUpdateState(
        checking: false,
        info: info,
        checkedAt: now,
      );
      await _persistCheckedAt(now);
    } on UpdateException catch (e) {
      state = AppUpdateState(
        checking: false,
        error: e.message,
        checkedAt: state.checkedAt,
      );
    } catch (e) {
      state = AppUpdateState(
        checking: false,
        error: '检查更新失败：$e',
        checkedAt: state.checkedAt,
      );
    }
  }

  /// 记录检查时间。用 `save` 走统一的设置落库路径，避免另开一条写库逻辑。
  ///
  /// 必须先 await 设置加载完成：`SettingsController.save()` 是用内存里的
  /// `AppSettings` 整体回写的，若在加载完成前调用，会把其余设置全刷成默认值。
  Future<void> _persistCheckedAt(int at) async {
    try {
      await ref.read(settingsProvider.future);
      await ref
          .read(settingsProvider.notifier)
          .save((s) => s.copyWith(appUpdateCheckedAt: at));
    } catch (_) {
      // 落库失败只影响节流，下次启动会再查一次，不影响功能。
    }
  }
}

final appUpdateProvider =
    NotifierProvider<AppUpdateController, AppUpdateState>(
  AppUpdateController.new,
);
