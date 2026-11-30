/// 检查更新 —— 调 GitHub Releases API。
/// 实际的下载与替换仍由保留的 update.py 引导器完成（exe 入口）；
/// Flutter 端只做「发现新版本 → 提示用户走引导器/官网下载」。
import 'dart:convert';

import '../net/http_client.dart';

class UpdateInfo {
  const UpdateInfo({
    required this.latest,
    required this.downloadUrl,
    required this.notes,
  });

  final String latest;
  final String downloadUrl;
  final String notes;
}

class UpdateChecker {
  static const _api =
      'https://api.github.com/repos/antianxu14951/TTPlayer/releases/latest';

  /// 返回更新信息；无更新或网络失败返回 null。
  static Future<UpdateInfo?> check(String currentVersion) async {
    try {
      final resp = await http.get(_api);
      final data = resp.data is String
          ? jsonDecode(resp.data as String) as Map<String, Object?>
          : resp.data as Map<String, Object?>;
      final tag = (data['tag_name'] ?? '').toString().replaceFirst('v', '');
      if (!isNewer(currentVersion, tag)) return null;
      String? downloadUrl;
      final assets = (data['assets'] as List? ?? const [])
          .whereType<Map>()
          .toList();
      for (final asset in assets) {
        final name = (asset['name'] ?? '').toString();
        if (name.contains('full')) {
          downloadUrl = (asset['browser_download_url'] ?? '').toString();
          break;
        }
        downloadUrl ??= (asset['browser_download_url'] ?? '').toString();
      }
      return UpdateInfo(
        latest: tag,
        downloadUrl: downloadUrl ?? '',
        notes: (data['body'] ?? '').toString(),
      );
    } catch (_) {
      return null;
    }
  }

  /// 语义化版本比较：a > b 则 true。
  static bool isNewer(String a, String b) {
    final pa = _parts(a);
    final pb = _parts(b);
    for (var i = 0; i < 3; i++) {
      if (pb[i] > pa[i]) return true;
      if (pb[i] < pa[i]) return false;
    }
    return false;
  }

  static List<int> _parts(String v) {
    final cleaned = v.trim().replaceFirst(RegExp(r'^v'), '');
    final segs = cleaned.split('.');
    return [
      for (var i = 0; i < 3; i++)
        int.tryParse(i < segs.length ? segs[i] : '') ?? 0,
    ];
  }
}
