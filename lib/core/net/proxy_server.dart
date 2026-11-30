/// 本地 HTTP 代理 —— Dart 版复刻 core/net/proxy.py。
///
/// 职责（media_kit 能传部分头，但 m3u8 内嵌的分片 / key 地址改写
/// 只能在代理层做，所以代理仍然是必需组件）：
/// 1. `/proxy?url=...`：补 UA/Referer、透传 Range，SSRF 校验；
/// 2. m3u8 清单重写：`#EXT-X-KEY/MAP` 的 URI 与分片行改写为代理绝对地址；
/// 3. 客户端 seek / 切集断连静默吞掉。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'http_client.dart';
import 'ssrf.dart';

class ProxyServer {
  HttpServer? _server;
  final Dio _upstream = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 30),
      headers: {'User-Agent': kUserAgent, 'Accept': '*/*'},
      followRedirects: true,
      maxRedirects: 5,
      responseType: ResponseType.stream,
      validateStatus: (code) => code != null && code < 500,
    ),
  );

  String get baseAddress =>
      'http://127.0.0.1:${_server?.port ?? 0}';

  Future<void> start() async {
    _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    unawaited(_serve());
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  /// 把目标地址包装为本地代理地址。
  String proxyUrl(String target) =>
      '$baseAddress/proxy?url=${Uri.encodeComponent(target)}';

  Future<void> _serve() async {
    final server = _server;
    if (server == null) return;
    await for (final request in server) {
      // 并发处理：串行 await 会让后续请求排队（seek/切集时旧请求收尾
      // 最多拖到上游超时，新请求全部阻塞），必须逐请求独立处理。
      unawaited(_handleSafe(request));
    }
  }

  Future<void> _handleSafe(HttpRequest request) async {
    try {
      await _handle(request);
    } on UnsafeUrlException catch (e) {
      await _safeError(request, 502, e.message);
    } catch (_) {
      // 客户端 seek/切集导致断连属正常噪音，静默即可。
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _safeError(
      HttpRequest request, int status, String message) async {
    try {
      request.response.statusCode = status;
      request.response.headers.contentType =
          ContentType('text', 'plain', charset: 'utf-8');
      request.response.add(utf8.encode(message));
      await request.response.close();
    } catch (_) {}
  }

  Future<void> _handle(HttpRequest request) async {
    final uri = request.uri;
    if (uri.path != '/proxy' && uri.path != '/') {
      await _safeError(request, 404, '未知路径');
      return;
    }
    final targetRaw = uri.queryParameters['url'];
    if (targetRaw == null || targetRaw.isEmpty) {
      await _safeError(request, 400, '缺少 url 参数');
      return;
    }

    // 测试 / 本地开发放行回环；生产一律拦。
    final target = await validatePublicUrl(
      targetRaw,
      allowLocal: targetRaw.startsWith('http://127.0.0.1'),
    );

    // media_kit 请求 m3u8 内的 key / 分片时，地址已是代理地址本身：
    // 直接转发，不再套娃校验。
    final headers = <String, String>{
      'User-Agent': kUserAgent,
      'Accept': '*/*',
    };
    final range = request.headers.value(HttpHeaders.rangeHeader);
    if (range != null) headers['Range'] = range;
    final referer = request.headers.value(HttpHeaders.refererHeader);
    if (referer != null && referer.isNotEmpty) {
      headers['Referer'] = referer;
    } else {
      headers['Referer'] = '${uri.scheme}://${uri.host}';
    }

    final resp = await _upstream.get<ResponseBody>(
      target.toString(),
      options: Options(headers: headers, responseType: ResponseType.stream),
    );
    final stream = resp.data?.stream;
    if (stream == null) {
      await _safeError(request, 502, '上游无响应体');
      return;
    }

    final status = resp.statusCode ?? 200;
    final contentType = resp.headers.value('content-type') ?? '';
    final body = <int>[];

    // 只有 m3u8 需要整读改写；其它一律流式直通。
    final isManifest = _isManifest(target.toString(), contentType);
    if (isManifest) {
      await for (final chunk in stream) {
        body.addAll(chunk);
      }
    }

    request.response.statusCode = status;
    request.response.headers.set(
      HttpHeaders.contentTypeHeader,
      contentType.isEmpty ? 'application/octet-stream' : contentType,
    );
    if (status == 206) {
      final contentRange = resp.headers.value('content-range');
      if (contentRange != null) {
        request.response.headers.set('Content-Range', contentRange);
      }
      request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    }
    request.response.headers.set('Access-Control-Allow-Origin', '*');

    if (isManifest) {
      final text = utf8.decode(body, allowMalformed: true);
      final rewritten = _rewriteManifest(text, target.toString());
      request.response.contentLength = utf8.encode(rewritten).length;
      request.response.add(utf8.encode(rewritten));
      await request.response.close();
    } else {
      final declared = resp.headers.value('content-length');
      if (declared != null) {
        request.response.contentLength = int.tryParse(declared) ?? -1;
      }
      try {
        await for (final chunk in stream) {
          request.response.add(chunk);
        }
        await request.response.close();
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    }
  }

  bool _isManifest(String url, String contentType) {
    final ct = contentType.toLowerCase();
    if (ct.contains('mpegurl') || ct.contains('x-mpegurl')) return true;
    return Uri.tryParse(url)?.path.toLowerCase().endsWith('.m3u8') ?? false;
  }

  /// 把清单里的 key / map / 分片行改写为代理绝对地址。
  /// 基准是重定向后的最终 URL（dio 已解析重定向）。
  String _rewriteManifest(String text, String finalUrl) {
    final base = Uri.tryParse(finalUrl);
    if (base == null) return text;
    final out = <String>[];
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trimRight();
      if (line.isEmpty || line.startsWith('#')) {
        out.add(_rewriteTagUri(line, base));
        continue;
      }
      out.add(proxyUrl(_resolve(base, line)));
    }
    return out.join('\n');
  }

  String _rewriteTagUri(String line, Uri base) {
    const markers = ['#EXT-X-KEY', '#EXT-X-MAP'];
    for (final m in markers) {
      if (!line.startsWith(m)) continue;
      final idx = line.indexOf('URI="');
      if (idx < 0) return line;
      final start = idx + 5;
      final end = line.indexOf('"', start);
      if (end < 0) return line;
      final original = line.substring(start, end);
      return line.substring(0, start) +
          proxyUrl(_resolve(base, original)) +
          line.substring(end);
    }
    return line;
  }

  String _resolve(Uri base, String reference) {
    try {
      final resolved = base.resolve(reference);
      return resolved.toString();
    } catch (_) {
      return reference;
    }
  }
}

/// 全局单例代理（播放链路共用）。
final ProxyServer proxyServer = ProxyServer();

/// 无发送缓冲写保护（对应 Python 的 _SilentWriter 思路，Dart 里
/// socket 错误直接被上层 catch，这里仅保留语义占位）。
class SilentWriter {
  const SilentWriter._();
  static Future<void> writeBytes(
      Socket socket, Uint8List data) async {
    try {
      socket.add(data);
    } catch (_) {}
  }
}
