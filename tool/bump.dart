/// 版本号一键递增 —— 替代旧 `version.py` 的"手动改三个整数"工作流。
///
/// 用法（项目根目录）：
/// ```
/// dart run tool/bump.dart patch "修复动漫选集翻页错位"
/// dart run tool/bump.dart minor "新增歌词页"
/// dart run tool/bump.dart major "重构播放内核"
/// ```
///
/// 一次改三处，保证不会漂移：
///   1. `pubspec.yaml` 的 `version:`（构建系统认这个，build number 自动 +1）
///   2. `lib/core/update/version.dart` 的 `kAppVersion` / `kReleaseDate`
///   3. `kReleases` 顶部插入一条发布记录（锚点 `// bump:insert`）
///
/// 语义化版本规则（项目约定）：只 +1 一位，其余低位归零。
library;

import 'dart:io';

const String _pubspec = 'pubspec.yaml';
const String _versionFile = 'lib/core/update/version.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty || !const {'patch', 'minor', 'major'}.contains(args[0])) {
    stderr.writeln(
      '用法：dart run tool/bump.dart <patch|minor|major> "更新说明" ["说明2" ...]',
    );
    exit(64);
  }
  final kind = args[0];
  final notes = args.skip(1).where((e) => e.trim().isNotEmpty).toList();
  if (notes.isEmpty) {
    stderr.writeln('至少给一条更新说明，写进更新日志里。');
    exit(64);
  }

  final pubspec = File(_pubspec);
  final versionFile = File(_versionFile);
  for (final f in [pubspec, versionFile]) {
    if (!f.existsSync()) {
      stderr.writeln('找不到 ${f.path}，请在项目根目录运行。');
      exit(66);
    }
  }

  final pubText = await pubspec.readAsString();
  final current = _readVersion(pubText);
  final next = _bump(current.version, kind);
  final nextBuild = current.build + 1;
  final today = _today();

  // 1) pubspec：整行替换，保留原有注释。
  final pubNext = pubText.replaceFirst(
    RegExp(r'^version:\s*\d+\.\d+\.\d+\+\d+\s*$', multiLine: true),
    'version: $next+$nextBuild',
  );
  if (pubNext == pubText) {
    stderr.writeln('pubspec.yaml 里的 version 行没有匹配到，已中止。');
    exit(65);
  }

  // 2) version.dart：常量 + 发布记录。
  final verText = await versionFile.readAsString();
  var verNext = _replaceConst(verText, 'kAppVersion', next);
  verNext = _replaceConst(verNext, 'kReleaseDate', today);
  verNext = _prependRelease(verNext, next, today, notes);
  if (verNext == verText) {
    stderr.writeln('version.dart 没有发生变化，检查 kAppVersion / bump:insert 是否还在。');
    exit(65);
  }

  await pubspec.writeAsString(pubNext);
  await versionFile.writeAsString(verNext);

  stdout
    ..writeln('版本：${current.version}+${current.build} → $next+$nextBuild')
    ..writeln('发布日：$today')
    ..writeln('更新日志已插入 ${notes.length} 条')
    ..writeln('下一步：flutter build windows --release → 快速打包.bat → '
        'dart run tool/release.dart');
}

class _Version {
  const _Version(this.version, this.build);

  final String version;
  final int build;
}

_Version _readVersion(String text) {
  final m = RegExp(r'^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$', multiLine: true)
      .firstMatch(text);
  if (m == null) {
    stderr.writeln('pubspec.yaml 的 version 不是 x.y.z+n 形式，已中止。');
    exit(65);
  }
  return _Version('${m.group(1)}.${m.group(2)}.${m.group(3)}', int.parse(m.group(4)!));
}

String _bump(String version, String kind) {
  final parts = version.split('.').map(int.parse).toList();
  var major = parts[0];
  var minor = parts[1];
  var patch = parts[2];
  switch (kind) {
    case 'major':
      major += 1;
      minor = 0;
      patch = 0;
    case 'minor':
      minor += 1;
      patch = 0;
    default:
      patch += 1;
  }
  return '$major.$minor.$patch';
}

String _today() {
  final now = DateTime.now();
  final mm = now.month.toString().padLeft(2, '0');
  final dd = now.day.toString().padLeft(2, '0');
  return '${now.year}-$mm-$dd';
}

String _replaceConst(String text, String name, String value) {
  final re = RegExp("const String $name = '[^']*';");
  if (!re.hasMatch(text)) {
    stderr.writeln('version.dart 里找不到 const String $name，已中止。');
    exit(65);
  }
  return text.replaceFirst(re, "const String $name = '$value';");
}

/// 在 `// bump:insert` 之后插入一条新记录。
String _prependRelease(
  String text,
  String version,
  String date,
  List<String> notes,
) {
  const anchor = '  // bump:insert\n';
  final at = text.indexOf(anchor);
  if (at < 0) {
    stderr.writeln('version.dart 里的 // bump:insert 锚点丢了，已中止。');
    exit(65);
  }
  final body = StringBuffer()
    ..writeln('  AppRelease(')
    ..writeln("    version: '$version',")
    ..writeln('    codename: kAppCodename,')
    ..writeln("    date: '$date',")
    ..writeln('    notes: [');
  for (final note in notes) {
    body.writeln("      '${_escape(note)}',");
  }
  body
    ..writeln('    ],')
    ..writeln('  ),')
    ..writeln();

  final insertAt = at + anchor.length;
  final head = text.substring(0, insertAt);
  final tail = text.substring(insertAt);
  // 新条目放在旧条目之前；anchor 后面原本紧跟一条旧记录。
  return '$head$body$tail';
}

/// Dart 单引号字符串转义：反斜杠、单引号、`$`。
String _escape(String text) => text
    .replaceAll(r'\', r'\\')
    .replaceAll("'", r"\'")
    .replaceAll(r'$', r'\$');
