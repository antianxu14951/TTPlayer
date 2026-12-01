/// 应用自更新 —— 对应旧 Python 版 `update.py` 的职能，但**换了一套安装机制**。
///
/// 【为什么不能照搬 update.py】
/// 旧版是 PyInstaller onedir：exe 只嵌引导器，业务代码是纯源码放在
/// `_internal/app/`，升级 = 整体替换那个目录，进程锁不到任何被加载的模块。
///
/// Flutter 产物没有这个东西：Dart 代码被 AOT 编译进 `data/flutter_assets/
/// kernel_blob.bin`（debug）或 `app.so`（release），和资源、插件 DLL 一起
/// 构成一个整体。**不存在"只换业务源码"的增量包**，只能整包替换。
///
/// 所以这里的流程是：
///   检查 Release → 下载 windows zip 到临时目录 → 写一个替换脚本
///   → 退出应用 → 脚本等进程消失后解压覆盖 → 重新拉起 exe
///
/// 替换脚本用 PowerShell，且**脚本本体只含 ASCII**：中文路径通过同目录的
/// `plan.json`（UTF-8）传入，由 PowerShell 用 `-Encoding UTF8` 读。
/// 这样可以彻底绕开 cmd/PowerShell 的代码页问题（本项目 bat 必须 GBK 的教训）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../net/http_client.dart';
import 'version.dart';

/// 发布仓库（与旧 update.py 保持一致）。
const String kUpdateRepoApi =
    'https://api.github.com/repos/antianxu14951/TTPlayer/releases/latest';

const String _kUserAgent = 'TTPlayer-Updater';

/// 检查更新的失败原因（网络 / 限流 / 包缺失）。UI 直接展示 message。
class UpdateException implements Exception {
  const UpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个可安装的新版本。
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.tag,
    required this.notes,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.assetName,
  });

  final String version;
  final String tag;
  final String notes;
  final String downloadUrl;
  final int sizeBytes;
  final String assetName;

  /// `12.3 MB`
  String get sizeLabel {
    if (sizeBytes <= 0) return '未知大小';
    final mb = sizeBytes / (1024 * 1024);
    return mb >= 1024
        ? '${(mb / 1024).toStringAsFixed(2)} GB'
        : '${mb.toStringAsFixed(1)} MB';
  }
}

/// 从 Release 资产列表里挑出可安装的 Windows 整包。
///
/// 规则（按优先级）：
/// 1. 名字同时含 `windows` 且以 `.zip` 结尾 —— 新命名 `TTPlayer-v3.1.0-windows.zip`；
/// 2. 否则含 `full` 的 zip —— 兼容旧的 `-full.zip` 命名；
/// 3. `lite` 一律跳过：Flutter 版没有可热替换的源码目录，lite 包装不上。
///
/// 抽成纯函数是为了能脱网测（真实 Release 只有发版时才有）。
Map<String, Object?>? pickUpdateAsset(List<dynamic> assets) {
  Map<String, Object?>? full;
  for (final raw in assets) {
    if (raw is! Map) continue;
    final name = (raw['name'] ?? '').toString();
    final url = (raw['browser_download_url'] ?? '').toString();
    if (url.isEmpty) continue;
    final lower = name.toLowerCase();
    if (!lower.endsWith('.zip')) continue;
    if (lower.contains('lite')) continue;
    final item = <String, Object?>{
      'name': name,
      'url': url,
      'size': raw['size'] is int ? raw['size'] as int : 0,
    };
    if (lower.contains('windows')) return item;
    if (lower.contains('full')) full ??= item;
  }
  return full;
}

class UpdateService {
  const UpdateService();

  /// 查询最新 Release；有更新返回 [UpdateInfo]，已是最新返回 null。
  ///
  /// 超时按旧版铁律压到 5 秒：检查更新**永远不能**拖慢启动或卡住设置页。
  Future<UpdateInfo?> check() async {
    final dio = httpOnce(
      headers: const {
        'Accept': 'application/vnd.github+json',
        'User-Agent': _kUserAgent,
      },
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 8),
    );

    Response<dynamic> resp;
    try {
      resp = await dio.get<dynamic>(kUpdateRepoApi);
    } on DioException catch (e) {
      throw UpdateException(_describe(e));
    }

    dynamic body = resp.data;
    if (body is String) {
      try {
        body = jsonDecode(body);
      } on FormatException {
        throw const UpdateException('发布信息格式异常（不是合法 JSON）');
      }
    }
    if (body is! Map) {
      throw const UpdateException('发布信息格式异常');
    }

    final tag = (body['tag_name'] ?? '').toString().trim();
    final version = parseAppVersion(tag);
    if (tag.isEmpty || version == null) {
      throw const UpdateException('发布信息里没有可识别的版本号');
    }
    if (!isNewerVersion(tag)) return null;

    final assets = body['assets'];
    final asset = pickUpdateAsset(assets is List ? assets : const []);
    if (asset == null) {
      throw const UpdateException('新版本没有附带 Windows 安装包');
    }

    return UpdateInfo(
      version: '${version.$1}.${version.$2}.${version.$3}',
      tag: tag,
      notes: (body['body'] ?? '').toString().trim(),
      downloadUrl: asset['url'] as String,
      sizeBytes: (asset['size'] as int?) ?? 0,
      assetName: asset['name'] as String,
    );
  }

  String _describe(DioException e) {
    final status = e.response?.statusCode;
    if (status == 403 || status == 429) {
      return '检查过于频繁，GitHub 暂时限流，请稍后再试';
    }
    if (status != null && status >= 500) {
      return 'GitHub 服务暂时不可用（HTTP $status）';
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '连接 GitHub 超时，请检查网络或代理';
      case DioExceptionType.badCertificate:
        return '与 GitHub 建立安全连接失败';
      case DioExceptionType.connectionError:
        return '无法连接 GitHub，请检查网络或代理';
      default:
        return '检查更新失败：${e.message ?? e.type.name}';
    }
  }

  /// 下载整包到临时目录，返回本地文件。
  Future<File> download(
    UpdateInfo info, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final dir = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}tt_update')
      ..createSync(recursive: true);
    final target = File(
      '${dir.path}${Platform.pathSeparator}${_safeName(info.assetName)}',
    );
    if (await target.exists()) {
      try {
        await target.delete();
      } on FileSystemException {
        // 上一个残留文件被占用：换名重下，别让用户看到"下载失败"。
      }
    }

    final dio = httpOnce(
      headers: const {'User-Agent': _kUserAgent},
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
    );
    try {
      await dio.download(
        info.downloadUrl,
        target.path,
        onReceiveProgress: onProgress,
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      throw UpdateException('下载失败：${e.message ?? e.type.name}');
    }
    if (!await target.exists() || await target.length() == 0) {
      throw const UpdateException('下载完成但文件为空，请重试');
    }
    return target;
  }

  /// 启动替换脚本并退出当前进程。正常情况下本函数不会返回。
  ///
  /// 约束：
  /// - 开发态（debug / build 目录）直接拒绝，避免 `flutter run` 时把构建
  ///   目录覆盖成安装包内容；
  /// - 安装目录不可写（装在 Program Files 且无权限）时提前报错，不写脚本；
  /// - 替换失败时脚本会重新拉起旧 exe，最坏结果是"这次没升成"，
  ///   绝不出现"程序打不开"。
  Future<void> install(File package) async {
    if (kDebugMode) {
      throw const UpdateException('开发模式下不执行自动安装，请手动替换安装包');
    }
    final target = File(Platform.resolvedExecutable).parent;
    if (target.path.toLowerCase().contains('${Platform.pathSeparator}build'
        '${Platform.pathSeparator}windows${Platform.pathSeparator}')) {
      throw const UpdateException('当前运行在构建目录，自动安装已跳过');
    }
    await _assertWritable(target);

    final work = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}tt_update'
      '${Platform.pathSeparator}run_$pid',
    )..createSync(recursive: true);

    final job = <String, Object?>{
      'waitPid': pid,
      'zip': package.path,
      'stage': '${work.path}${Platform.pathSeparator}stage',
      'target': target.path,
      'exe': Platform.resolvedExecutable,
      'log': '${work.path}${Platform.pathSeparator}apply.log',
    };
    final planFile = File('${work.path}${Platform.pathSeparator}plan.json');
    await planFile.writeAsString(jsonEncode(job), encoding: utf8);

    final script = File('${work.path}${Platform.pathSeparator}apply.ps1');
    await script.writeAsString(_kApplyScript, encoding: ascii);

    final powershell = _powershellPath();
    await Process.start(
      powershell,
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-WindowStyle',
        'Hidden',
        '-File',
        script.path,
      ],
      mode: ProcessStartMode.detached,
      workingDirectory: work.path,
    );

    // 给脚本一点时间真正起来，再交还控制权。
    await Future<void>.delayed(const Duration(milliseconds: 250));
    exit(0);
  }

  Future<void> _assertWritable(Directory dir) async {
    final probe = File('${dir.path}${Platform.pathSeparator}.tt_write_probe');
    try {
      await probe.writeAsString('ok');
      await probe.delete();
    } on FileSystemException {
      throw UpdateException('没有写入权限：${dir.path}\n请用管理员身份运行后再更新');
    }
  }

  String _safeName(String name) {
    final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return cleaned.isEmpty ? 'update.zip' : cleaned;
  }

  String _powershellPath() {
    final win = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final ps = File('$win\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
    return ps.existsSync() ? ps.path : 'powershell.exe';
  }
}

/// 替换脚本：**纯 ASCII**，路径全部从 plan.json 读。
///
/// 逻辑顺序（每一步失败都能回退）：
/// 1. 等旧进程退出（最多 60 秒）；
/// 2. 解压到 stage，校验包结构里有 `data/`；
/// 3. 备份当前 exe 为 `.old`；
/// 4. robocopy 覆盖（退出码 < 8 视为成功）；
/// 5. 拉起新 exe；
/// 6. 任何异常 → 记日志 → 恢复 `.old` → 拉起旧 exe。
const String _kApplyScript = r'''
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$job = Get-Content -LiteralPath (Join-Path $root 'plan.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$log = $job.log
function Write-Log([string]$m) {
  try { Add-Content -LiteralPath $log -Value ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) -Encoding UTF8 } catch {}
}
function Start-App {
  if (Test-Path -LiteralPath $job.exe) {
    Start-Process -FilePath $job.exe -WorkingDirectory $job.target
  }
}
Write-Log "begin, waiting for pid $($job.waitPid)"
$oldExe = "$($job.exe).old"
try {
  $deadline = (Get-Date).AddSeconds(60)
  while ((Get-Date) -lt $deadline) {
    if (-not (Get-Process -Id $job.waitPid -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 300
  }
  Start-Sleep -Milliseconds 600

  if (Test-Path -LiteralPath $job.stage) {
    Remove-Item -LiteralPath $job.stage -Recurse -Force -ErrorAction SilentlyContinue
  }
  Write-Log "expand $($job.zip)"
  Expand-Archive -LiteralPath $job.zip -DestinationPath $job.stage -Force

  $src = $job.stage
  if (-not (Test-Path -LiteralPath (Join-Path $src 'data'))) {
    $dirs = @(Get-ChildItem -LiteralPath $job.stage -Directory)
    if ($dirs.Count -eq 1) { $src = $dirs[0].FullName }
  }
  if (-not (Test-Path -LiteralPath (Join-Path $src 'data'))) {
    throw "package layout check failed: data folder not found in $src"
  }

  if (Test-Path -LiteralPath $job.exe) {
    Copy-Item -LiteralPath $job.exe -Destination $oldExe -Force
  }
  Write-Log "robocopy $src -> $($job.target)"
  & robocopy $src $job.target /E /IS /IT /R:2 /W:1 /NFL /NDL /NJH /NJS | Out-Null
  $rc = $LASTEXITCODE
  Write-Log "robocopy exit $rc"
  if ($rc -ge 8) { throw "robocopy failed with exit code $rc" }

  Write-Log "start new build"
  Start-App
  if (Test-Path -LiteralPath $oldExe) { Remove-Item -LiteralPath $oldExe -Force -ErrorAction SilentlyContinue }
} catch {
  Write-Log ("ERROR " + $_.Exception.Message)
  if (Test-Path -LiteralPath $oldExe) {
    Copy-Item -LiteralPath $oldExe -Destination $job.exe -Force -ErrorAction SilentlyContinue
  }
  Start-App
} finally {
  Remove-Item -LiteralPath $job.stage -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $job.zip -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath (Join-Path $root 'plan.json') -Force -ErrorAction SilentlyContinue
}
''';
