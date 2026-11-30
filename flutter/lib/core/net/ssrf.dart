/// SSRF 防护 —— 对应 Python 版 core/net/ssrf.py。
///
/// 拒绝本地 / 内网 / 链路本地地址，防 DNS rebinding（解析后再验）。
import 'dart:io';

/// 允许本机地址的场景：本地代理回连自身（仅测试开关打开时）。
bool allowLocalOverride = false;

const List<List<int>> _privateNets = [
  [10, 0, 0, 0, 8],
  [172, 16, 0, 0, 12],
  [192, 168, 0, 0, 16],
  [169, 254, 0, 0, 16],
  [127, 0, 0, 0, 8],
  [100, 64, 0, 0, 10],
];

bool _isPrivateV4(List<int> bytes) {
  for (final net in _privateNets) {
    final base = net.sublist(0, 4);
    final bits = net[4];
    // 逐字节前缀比较（/8 /12 /16 /10 均为整字节或半字节掩码）。
    var fullBytes = bits ~/ 8;
    var ok = true;
    for (var i = 0; i < fullBytes && i < 4; i++) {
      if (bytes[i] != base[i]) ok = false;
    }
    final rem = bits % 8;
    if (rem != 0 && fullBytes < 4) {
      final maskB = (0xFF << (8 - rem)) & 0xFF;
      if ((bytes[fullBytes] & maskB) != (base[fullBytes] & maskB)) ok = false;
      fullBytes += 1;
    }
    if (ok) return true;
  }
  return false;
}

bool _isPrivateV6(InternetAddress addr) {
  final s = addr.address.toLowerCase();
  return s == '::1' ||
      s.startsWith('fe80') ||
      s.startsWith('fc') ||
      s.startsWith('fd') ||
      s.startsWith('::ffff:127.');
}

bool _addrIsPrivate(InternetAddress addr) {
  if (addr.isLoopback || addr.isLinkLocal) return true;
  if (addr.type == InternetAddressType.IPv4) {
    return _isPrivateV4(addr.rawAddress);
  }
  return _isPrivateV6(addr);
}

bool hostIsLocal(String host) {
  final h = host.trim().toLowerCase();
  if (h.isEmpty) return false;
  if (h == 'localhost' ||
      h.endsWith('.localhost') ||
      h.endsWith('.local') ||
      h.endsWith('.internal')) {
    return true;
  }
  final addr = InternetAddress.tryParse(h);
  if (addr != null) return _addrIsPrivate(addr);
  return false;
}

/// 校验 URL 可安全请求，否则抛 [UnsafeUrlException]。
Future<Uri> validatePublicUrl(String raw, {bool allowLocal = false}) async {
  final uri = Uri.tryParse(raw);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw UnsafeUrlException('仅支持 http/https：$raw');
  }
  final host = uri.host;
  if (host.isEmpty) throw UnsafeUrlException('缺少主机名：$raw');

  if ((allowLocal || allowLocalOverride) && hostIsLocal(host)) {
    return uri;
  }

  // 字面量 IP 先查；域名解析后再查（防 localtest.me 类绕过）。
  final literal = InternetAddress.tryParse(host);
  if (literal != null) {
    if (_addrIsPrivate(literal)) {
      throw UnsafeUrlException('拒绝内网地址：$host');
    }
    return uri;
  }

  final List<InternetAddress> resolved;
  try {
    resolved = await InternetAddress.lookup(host);
  } on SocketException {
    throw UnsafeUrlException('域名解析失败：$host');
  }
  for (final addr in resolved) {
    if (_addrIsPrivate(addr)) {
      throw UnsafeUrlException('域名解析到内网地址：$host');
    }
  }
  return uri;
}

class UnsafeUrlException implements Exception {
  UnsafeUrlException(this.message);
  final String message;

  @override
  String toString() => 'UnsafeUrlException: $message';
}
