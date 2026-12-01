/// 统一 HTTP 客户端 —— 对应 Python 版 core/net/http.py。
///
/// 【2026-12-02 复盘】两条真实站点失败的原因都在这一层：
/// 1. `www.agedm.io` 的证书链用的是 SSL.com 2022 新根，**Dart 内置的根证书库
///    里没有它**，BoringSSL 直接 HandshakeException；而 Windows 自带 TLS 栈
///    （curl / 浏览器）能验证通过。用户看到的就是"这个源一直搜不到"。
///    → [createRuleHttpClient] 提供 trustAll 通道，规则抓取在严格校验失败后
///    降级重试一次（只放宽证书，不改协议）。
/// 2. Kazumi 会跟随 **Windows 系统代理**（读注册表 WinINET），我们完全没有；
///    用户开着代理时十几个站能通，我们全直连就全超时。
///    → [systemProxy] 读注册表，`ProxyEnable=1` 时走 `PROXY host:port`。
library;

import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Chrome UA，与旧版保持一致以获得相同的反爬待遇。
const String kUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// 进程级共享 Dio：连接复用 + 统一 UA + 超时。
final Dio http = Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 45),
    headers: {'User-Agent': kUserAgent, 'Accept': '*/*'},
    followRedirects: true,
    maxRedirects: 5,
    validateStatus: (code) => code != null && code < 400,
  ),
)..httpClientAdapter = IOHttpClientAdapter(createHttpClient: createSystemHttpClient);

/// 每次调用级的临时 Dio（自定义头 / 独立超时用，不复用连接池）。
///
/// [trustAllCertificates] 只给规则抓取用：站点证书链缺中间证书时
/// Dart 会握手失败而浏览器正常，降级重试能救回一整个源。
Dio httpOnce({
  Map<String, String> headers = const {},
  Duration? connectTimeout,
  Duration? receiveTimeout,
  bool trustAllCertificates = false,
}) {
  return Dio(
    BaseOptions(
      connectTimeout: connectTimeout ?? const Duration(seconds: 15),
      receiveTimeout: receiveTimeout ?? const Duration(seconds: 45),
      headers: {'User-Agent': kUserAgent, ...headers},
      followRedirects: true,
      maxRedirects: 5,
      validateStatus: (code) => code != null && code < 400,
    ),
  )..httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () =>
          createRuleHttpClient(trustAll: trustAllCertificates),
    );
}

/// 通用客户端（跟随系统代理、严格校验证书）。
HttpClient createSystemHttpClient() => _build(trustAll: false);

/// 规则抓取用客户端。
HttpClient createRuleHttpClient({bool trustAll = false}) =>
    _build(trustAll: trustAll);

HttpClient _build({required bool trustAll}) {
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..idleTimeout = const Duration(seconds: 20);
  final proxy = systemProxy;
  client.findProxy = proxy == null ? (_) => 'DIRECT' : (_) => 'PROXY $proxy';
  if (trustAll) client.badCertificateCallback = (_, __, ___) => true;
  return client;
}

/// Windows 系统代理 `host:port`；未开启返回 null。
///
/// 只认注册表（WinINET），与浏览器 / Kazumi 行为一致。不读环境变量：
/// 开发机上的 `HTTP_PROXY`（沙箱代理）不该影响真实用户链路。
String? get systemProxy {
  if (!Platform.isWindows) return null;
  if (_proxyResolved) return _proxyCache;
  _proxyResolved = true;
  _proxyCache = _readWindowsProxy();
  return _proxyCache;
}

bool _proxyResolved = false;
String? _proxyCache;

String? _readWindowsProxy() {
  try {
    final enabled = _readRegDword('ProxyEnable');
    if (enabled != 1) return null;
    final raw = _readRegString('ProxyServer')?.trim() ?? '';
    if (raw.isEmpty) return null;
    // `http=h:p;https=h:p` 取 https（规则站基本都是 https）。
    if (raw.contains('=')) {
      String? fallback;
      for (final part in raw.split(';')) {
        final i = part.indexOf('=');
        if (i <= 0) continue;
        final v = part.substring(i + 1).trim();
        if (v.isEmpty) continue;
        if (part.substring(0, i).toLowerCase() == 'https') return v;
        fallback ??= v;
      }
      return fallback;
    }
    return raw;
  } catch (_) {
    return null;
  }
}

// -------------------------------------------------------------------------
// 注册表读取（纯 FFI，不启子进程）
//
// 早期实现用 `Process.runSync('reg', …)`，在受限环境里 reg.exe 会被安全策略
// 拦下（启动失败），而且拉起进程本身有几十毫秒开销。改用 advapi32 直接读。
// -------------------------------------------------------------------------

const String _regPath =
    r'Software\Microsoft\Windows\CurrentVersion\Internet Settings';

String? _readRegString(String name) {
  final subKey = TEXT(_regPath);
  final hKeyPtr = calloc<IntPtr>();
  try {
    if (RegOpenKeyEx(HKEY_CURRENT_USER, subKey, 0, KEY_READ, hKeyPtr) !=
        ERROR_SUCCESS) {
      return null;
    }
    final hKey = hKeyPtr.value;
    final type = calloc<Uint32>();
    final size = calloc<Uint32>();
    try {
      var rc = RegQueryValueEx(hKey, TEXT(name), nullptr, type, nullptr, size);
      if (rc != ERROR_SUCCESS || size.value == 0) return null;
      final buf = calloc<Uint8>(size.value);
      try {
        rc = RegQueryValueEx(hKey, TEXT(name), nullptr, type, buf, size);
        if (rc != ERROR_SUCCESS) return null;
        if (type.value != REG_SZ && type.value != REG_EXPAND_SZ) return null;
        return buf.cast<Utf16>().toDartString();
      } finally {
        calloc.free(buf);
      }
    } finally {
      calloc..free(type)..free(size);
      RegCloseKey(hKey);
    }
  } finally {
    calloc.free(subKey);
    calloc.free(hKeyPtr);
  }
}

int? _readRegDword(String name) {
  final subKey = TEXT(_regPath);
  final hKeyPtr = calloc<IntPtr>();
  try {
    if (RegOpenKeyEx(HKEY_CURRENT_USER, subKey, 0, KEY_READ, hKeyPtr) !=
        ERROR_SUCCESS) {
      return null;
    }
    final hKey = hKeyPtr.value;
    final type = calloc<Uint32>();
    final size = calloc<Uint32>();
    try {
      final rc =
          RegQueryValueEx(hKey, TEXT(name), nullptr, type, nullptr, size);
      if (rc != ERROR_SUCCESS || size.value < 4) return null;
      final buf = calloc<Uint32>();
      try {
        final rc2 =
            RegQueryValueEx(hKey, TEXT(name), nullptr, type, buf.cast<Uint8>(), size);
        if (rc2 != ERROR_SUCCESS) return null;
        return buf.value;
      } finally {
        calloc.free(buf);
      }
    } finally {
      calloc..free(type)..free(size);
      RegCloseKey(hKey);
    }
  } finally {
    calloc.free(subKey);
    calloc.free(hKeyPtr);
  }
}
