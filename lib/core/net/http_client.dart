/// 统一 HTTP 客户端 —— 对应 Python 版 core/net/http.py。
import 'package:dio/dio.dart';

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
);

/// 每次调用级的临时 Dio（自定义头 / 独立超时用，不复用连接池）。
Dio httpOnce({
  Map<String, String> headers = const {},
  Duration? connectTimeout,
  Duration? receiveTimeout,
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
  );
}
