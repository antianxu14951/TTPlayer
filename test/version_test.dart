/// 版本单一事实源与更新包选择的回归测试。
///
/// 这些用例守的是"设备上看起来正常、升级时才发现"的一类问题：
/// 版本号漂移、`v3.1.0-rc1` 这种 tag 解析不出来、把 lite 包当整包下载。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/update/update_service.dart';
import 'package:tt_player/core/update/version.dart';

void main() {
  group('语义化版本', () {
    test('解析常规与带前缀的版本号', () {
      expect(parseAppVersion('3.1.2'), (3, 1, 2));
      expect(parseAppVersion('v3.1.2'), (3, 1, 2));
      expect(parseAppVersion('  v10.0.1  '), (10, 0, 1));
    });

    test('预发布 tag 取主版本数字，不因为后缀失效', () {
      // 旧 Python 版用 ^v?x.y.z$ 锚定结尾，v3.1.0-rc1 会解析失败 →
      // 整个更新检查静默不报错。这里必须能取到 3.1.0。
      expect(parseAppVersion('v3.1.0-rc1'), (3, 1, 0));
      expect(parseAppVersion('3.0.0-beta.2'), (3, 0, 0));
    });

    test('非法输入返回 null', () {
      expect(parseAppVersion(''), isNull);
      expect(parseAppVersion('latest'), isNull);
      expect(parseAppVersion('3.1'), isNull);
    });

    test('按数值而非字符串比较', () {
      expect(isNewerVersion('3.10.0', than: '3.9.9'), isTrue);
      expect(isNewerVersion('3.0.1', than: '3.0.0'), isTrue);
      expect(isNewerVersion('3.0.0', than: '3.0.0'), isFalse);
      expect(isNewerVersion('2.9.9', than: '3.0.0'), isFalse);
    });

    test('无法解析时一律判定不更新', () {
      expect(isNewerVersion('garbage', than: '3.0.0'), isFalse);
      expect(isNewerVersion('3.1.0', than: 'garbage'), isFalse);
    });
  });

  group('发布事实源一致性', () {
    test('pubspec.yaml 的 version 与 kAppVersion 一致', () {
      // 这是防漂移的核心断言：构建系统认 pubspec，UI/更新检查认
      // version.dart，两边不一致会出现"设置页显示 3.1.0、实际装的是 3.0.0"。
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final m = RegExp(r'^version:\s*(\d+\.\d+\.\d+)\+\d+', multiLine: true)
          .firstMatch(pubspec);
      expect(m, isNotNull, reason: 'pubspec.yaml 缺少 x.y.z+n 形式的 version');
      expect(m!.group(1), kAppVersion);
    });

    test('发布历史最新一条与当前版本一致', () {
      expect(kReleases, isNotEmpty);
      expect(kReleases.first.version, kAppVersion);
    });

    test('发布历史按版本倒序排列', () {
      for (var i = 1; i < kReleases.length; i++) {
        expect(
          isNewerVersion(kReleases[i - 1].version, than: kReleases[i].version),
          isTrue,
          reason: '${kReleases[i - 1].version} 应比 ${kReleases[i].version} 新',
        );
      }
    });

    test('每条发布记录都有说明', () {
      for (final r in kReleases) {
        expect(r.notes, isNotEmpty, reason: 'v${r.version} 没有更新说明');
      }
    });
  });

  group('更新包选择', () {
    test('优先选 windows 命名的整包', () {
      final picked = pickUpdateAsset([
        {'name': 'TTPlayer-v3.1.0-full.zip', 'browser_download_url': 'u1', 'size': 1},
        {'name': 'TTPlayer-v3.1.0-windows.zip', 'browser_download_url': 'u2', 'size': 2},
      ]);
      expect(picked?['url'], 'u2');
    });

    test('没有 windows 命名时回退到 full 包', () {
      final picked = pickUpdateAsset([
        {'name': 'TTPlayer-v3.1.0-lite.zip', 'browser_download_url': 'lite', 'size': 1},
        {'name': 'TTPlayer-v3.1.0-full.zip', 'browser_download_url': 'full', 'size': 2},
      ]);
      expect(picked?['url'], 'full');
    });

    test('绝不选 lite 包（Flutter 版无法增量替换）', () {
      final picked = pickUpdateAsset([
        {'name': 'TTPlayer-v3.1.0-lite.zip', 'browser_download_url': 'lite', 'size': 1},
      ]);
      expect(picked, isNull);
    });

    test('忽略非 zip 资产与缺失下载地址的条目', () {
      final picked = pickUpdateAsset([
        {'name': 'TTPlayer-v3.1.0-windows.txt', 'browser_download_url': 'txt'},
        {'name': 'TTPlayer-v3.1.0-windows.zip', 'browser_download_url': ''},
      ]);
      expect(picked, isNull);
    });
  });
}
