/// 规则引擎 API 模式的请求构造回归测试。
///
/// 背景（2026-12-01 实测）：很多站点规则在搜索阶段就抛异常，排查出两个真 bug：
/// 1. query 值被预先 `Uri.encodeComponent` 了一次，Dio 拿到 `queryParameters`
///    又编码一次，关键词变成 `%25E5%2590%258D…`，站点收到的是字面量 `%E5%90%8D`，
///    结果搜不到 / 直接 400；
/// 2. query 的键被 `toLowerCase()`，TvTFun 这类 API 的 `pageSize` 变成 `pagesize`，
///    服务端不认，回 400。
///
/// 这两条会让「搜索」整体塌方 —— 表现为用户在详情页只看到两三个源，
/// 而实际上十几个站点是活的。这里用假 executor 直接断言最终请求参数。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/rule_config.dart';
import 'package:tt_player/core/anime/rule_engine.dart';
import 'package:tt_player/core/models/anime_rule.dart';

class _CapturingExecutor implements AnimeRequestExecutor {
  PreparedRuleRequest? last;
  RuleExecutionConfig? config;

  @override
  Future<String> execute(
    PreparedRuleRequest request,
    RuleExecutionConfig config, {
    dynamic cancelToken,
  }) async {
    last = request;
    this.config = config;
    return '{"code":0,"data":{"list":[{"name":"名侦探柯南","id":"899"}]}}';
  }
}

AnimeRule _apiRule({
  required String url,
  Map<String, Object?> query = const <String, Object?>{},
}) =>
    AnimeRule.fromJson(<String, Object?>{
      'name': '测试站',
      'version': '1.0',
      'baseURL': 'https://www.example.com/',
      'searchMode': 'api',
      'chapterMode': 'xpath',
      'chapterRoads': '//div',
      'chapterResult': '//a',
      'searchApiConfig': <String, Object?>{
        'request': <String, Object?>{
          'method': 'GET',
          'url': url,
          'query': query,
        },
        'listPath': r'$.data.list[*]',
        'namePath': r'$.name',
        'sourcePath': r'$.id',
      },
    });

void main() {
  _responseBodyGroup();
  _tlsFallbackGuard();

  group('API 搜索请求构造', () {
    test('query 里的关键词只编码一次（交给 Dio，不能预编码）', () async {
      final exec = _CapturingExecutor();
      final engine = AnimeRuleEngine(executor: exec);
      final rule = _apiRule(
        url: 'https://www.example.com/index.php/ajax/suggest',
        query: const {'mid': '1', 'wd': '@keyword'},
      );
      await engine.search(
        RuleExecutionConfig.fromAnimeRule(rule),
        '名侦探柯南',
      );

      final q = exec.last!.query;
      // 关键断言：这里必须是原始中文。一旦出现 %E5 就说明被预编码，
      // Dio 会把它再编码成 %25E5，站点必然搜不到。
      expect(q['wd'], '名侦探柯南');
      expect(q['wd']!.contains('%'), isFalse);
      expect(q['mid'], '1');
    });

    test('query 键名保留原有大小写（pageSize 不能变成 pagesize）', () async {
      final exec = _CapturingExecutor();
      final engine = AnimeRuleEngine(executor: exec);
      final rule = _apiRule(
        url: 'https://www.example.com/api/client/anime',
        query: const {'keyword': '@keyword', 'pageSize': '24', 'pageNumber': 1},
      );
      await engine.search(
        RuleExecutionConfig.fromAnimeRule(rule),
        '名侦探柯南',
      );

      final q = exec.last!.query;
      expect(q.containsKey('pageSize'), isTrue, reason: '驼峰键名必须原样发出');
      expect(q.containsKey('pagesize'), isFalse);
      expect(q['pageSize'], '24');
      expect(q['pageNumber'], '1');
    });

    test('URL 模板里的 @keyword 仍然要编码（它拼在路径/查询串里）', () async {
      final exec = _CapturingExecutor();
      final engine = AnimeRuleEngine(executor: exec);
      final rule = _apiRule(
        url: 'https://www.example.com/search/@keyword',
      );
      await engine.search(
        RuleExecutionConfig.fromAnimeRule(rule),
        '名侦探柯南',
      );

      final url = exec.last!.url;
      expect(url, contains('%E5%90%8D'), reason: '路径内的关键词需要编码');
      expect(url, isNot(contains('名侦探柯南')));
    });

    test('请求头名大小写不敏感，规整为小写避免重复', () async {
      final exec = _CapturingExecutor();
      final engine = AnimeRuleEngine(executor: exec);
      final rule = AnimeRule.fromJson(<String, Object?>{
        'name': '带头的站',
        'version': '1.0',
        'baseURL': 'https://www.example.com/',
        'searchMode': 'api',
        'chapterMode': 'xpath',
        'chapterRoads': '//div',
        'chapterResult': '//a',
        'searchApiConfig': <String, Object?>{
          'request': <String, Object?>{
            'method': 'GET',
            'url': 'https://www.example.com/api',
            'headers': <String, Object?>{'X-Requested-With': 'XMLHttpRequest'},
          },
          'listPath': r'$.data.list[*]',
          'namePath': r'$.name',
          'sourcePath': r'$.id',
        },
      });
      await engine.search(
        RuleExecutionConfig.fromAnimeRule(rule),
        '柯南',
      );
      final headers = exec.last!.headers;
      expect(headers.containsKey('x-requested-with'), isTrue);
      expect(headers['x-requested-with'], 'XMLHttpRequest');
    });
  });
}

/// Dio 的 `ResponseType.plain` 对 JSON 响应不生效，`data` 会是 Map/List。
/// 直接 toString() 得到的是不带引号的 Dart Map 字面量，jsonDecode 必炸 ——
/// 这曾让**所有 API 模式规则**在搜索阶段全灭。
void _responseBodyGroup() {
  group('响应体还原', () {
    test('已是 Map 时重新序列化成合法 JSON，而不是 Dart Map 字面量', () {
      final data = <String, dynamic>{
        'code': 0,
        'data': <String, dynamic>{
          'list': [
            {'name': '名侦探柯南', 'id': '899'},
          ],
        },
      };
      final body = ruleResponseBody(data);
      // 一定能被 jsonDecode 吃下，且内容等价。
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      expect(decoded['code'], 0);
      expect(
        (((decoded['data'] as Map)['list'] as List).first as Map)['name'],
        '名侦探柯南',
      );
      // 旧实现的产物长这样，带引号才算合法 JSON。
      expect(body.contains('"name"'), isTrue);
    });

    test('已经是字符串时原样返回（HTML 规则页不能被动过）', () {
      const html = '<html><body>没有播放器</body></html>';
      expect(ruleResponseBody(html), html);
    });

    test('null 返回空串', () {
      expect(ruleResponseBody(null), '');
    });
  });
}

/// 【2026-12-02 实测】agedm.io 只支持 TLS1.2，证书链由 SSL.com 2022 新根签发，
/// Dart 内置根库不认，握手直接失败；而 Windows TLS 栈 / curl / 浏览器都正常。
/// 这曾让 AGE 整个源在搜索阶段消失。护栏：必须捕获 HandshakeException
/// 并用 trustAll 通道重试一次。
void _tlsFallbackGuard() {
  test('规则 HTTP 执行器在 TLS 握手失败时用放宽证书的通道重试', () {
    final src = File('lib/core/anime/rule_engine.dart').readAsStringSync();
    // 剥掉注释再匹配，避免注释里提到也算通过。
    final code = src
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    expect(code.contains('HandshakeException'), isTrue,
        reason: '必须识别 TLS 握手失败');
    expect(code.contains('trustAllCertificates: true'), isTrue,
        reason: '握手失败后必须降级重试，否则证书链不完整的站整源消失');
  });

  test('验证码判定必须在解析之后，且只认强特征', () {
    final src = File('lib/core/anime/rule_engine.dart').readAsStringSync();
    final code = src
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    // 旧写法 `if (_looksLikeCaptcha(raw)) {` 直接抛，会把正常页面误杀。
    expect(code.contains('if (items.isEmpty && _looksLikeCaptcha(raw))'), isTrue,
        reason: '先解析出结果再判验证码，否则 recaptcha 脚本引用会被当成验证码墙');
  });
}
