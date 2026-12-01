/// 打发布包 —— 替代旧 `tools/release.py`。
///
/// 旧脚本依赖两个已经不存在的东西：`version.py`（版本 + 发布记录）和
/// `dist/TT播放器/_internal/app/main.py`（PyInstaller 业务目录）。Flutter 版
/// 产物是 `TT播放器.exe + data/ + runtime/ + sources/`，所以这里只做三件事：
///
///   1. 把 `dist/TT播放器/` 压成 `dist/TTPlayer-v{版本}-windows.zip`；
///   2. 从 `lib/core/update/version.dart` 生成 Release Notes；
///   3. 打印（或执行）`gh release create`，把 zip 传上去。
///
/// 用法：
/// ```
/// dart run tool/release.dart              # 只打包 + 打印 gh 命令
/// dart run tool/release.dart --gh         # 打包并真的创建 Release
/// dart run tool/release.dart --skip-zip   # 只生成 notes / 打印命令
/// ```
///
/// 前置：先跑 `快速打包.bat`，`dist/TT播放器/` 是最新产物。
library;

import 'dart:io';

import 'package:tt_player/core/update/version.dart' as v;

Future<void> main(List<String> args) async {
  final doGh = args.contains('--gh');
  final skipZip = args.contains('--skip-zip');
  final version = v.kAppVersion;
  final tag = 'v$version';

  final distApp = Directory('dist${Platform.pathSeparator}TT播放器');
  if (!distApp.existsSync()) {
    stderr.writeln('缺少 ${distApp.path}，请先运行「快速打包.bat」生成产物。');
    exit(1);
  }
  final exe = File(
    '${distApp.path}${Platform.pathSeparator}TT播放器.exe',
  );
  if (!exe.existsSync()) {
    stderr.writeln('${exe.path} 不存在，打包目录不完整。');
    exit(1);
  }

  final zip = File(
    'dist${Platform.pathSeparator}TTPlayer-$tag-windows.zip',
  );
  if (!skipZip) {
    if (zip.existsSync()) await zip.delete();
    stdout.writeln('[1/3] 压缩 ${distApp.path} → ${zip.path}（体积大，耐心等）');
    final rc = await Process.run(
      _powershell(),
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        'Compress-Archive -LiteralPath \'${distApp.path}\' '
            '-DestinationPath \'${zip.path}\' -Force',
      ],
    );
    if (rc.exitCode != 0) {
      stderr
        ..writeln('压缩失败：')
        ..writeln(rc.stdout)
        ..writeln(rc.stderr);
      exit(1);
    }
    final mb = (await zip.length()) / (1024 * 1024);
    stdout.writeln('      完成：${mb.toStringAsFixed(1)} MB');
  }

  stdout.writeln('[2/3] 生成 Release Notes');
  final notesFile = File('dist${Platform.pathSeparator}release-notes-$tag.md');
  await notesFile.writeAsString(_notes(version));
  stdout.writeln('      ${notesFile.path}');

  final cmd = 'gh release create $tag "${zip.path}" '
      '--title "$tag ${v.kAppCodename}" --notes-file "${notesFile.path}"';
  stdout.writeln('[3/3] 发布命令：');
  stdout.writeln('      $cmd');

  if (!doGh) {
    stdout.writeln('\n需要自动发布就加 --gh 重跑（要求本机已登录 gh）。');
    return;
  }
  if (!_hasGh()) {
    stderr.writeln('未找到 gh 命令，请安装 GitHub CLI 或手动执行上面的命令。');
    exit(1);
  }
  stdout.writeln('\n执行 gh ...');
  final rc = await Process.run(
    'gh',
    [
      'release',
      'create',
      tag,
      zip.path,
      '--title',
      '$tag ${v.kAppCodename}',
      '--notes-file',
      notesFile.path,
    ],
  );
  stdout.write(rc.stdout);
  stderr.write(rc.stderr);
  exit(rc.exitCode);
}

String _notes(String version) {
  final release = v.kReleases.where((r) => r.version == version).toList();
  final b = StringBuffer()
    ..writeln('## ${v.kAppCodename} · v$version')
    ..writeln();
  if (release.isEmpty) {
    b.writeln('（该版本还没有写更新日志，先跑 tool/bump.dart 或手动补一条。）');
  } else {
    for (final note in release.first.notes) {
      b.writeln('- $note');
    }
  }
  b
    ..writeln()
    ..writeln('### 安装说明')
    ..writeln()
    ..writeln('下载 `TTPlayer-v$version-windows.zip`，解压到任意目录，'
        '运行 `TT播放器.exe`。')
    ..writeln()
    ..writeln('程序内「设置 → 关于 → 检查更新」会自动下载升级包并在退出后替换文件，'
        '无需手动重新下载。');
  return b.toString();
}

String _powershell() {
  final win = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final ps = File('$win\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
  return ps.existsSync() ? ps.path : 'powershell.exe';
}

bool _hasGh() {
  final path = Platform.environment['PATH'] ?? '';
  for (final dir in path.split(';')) {
    if (dir.trim().isEmpty) continue;
    for (final name in ['gh.exe', 'gh.cmd', 'gh.bat']) {
      if (File('${dir.trim()}\\$name').existsSync()) return true;
    }
  }
  return false;
}
