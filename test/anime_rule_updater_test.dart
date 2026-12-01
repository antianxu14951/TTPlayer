/// KazumiRules 在线更新的回归用例。
///
/// 重点守住四条，都是在真实站点上踩过的坑：
/// 1. 版本号必须按数字段比较（`1.10` > `1.2`，字符串比较会反）；
/// 2. 在线更新**不能删除**远端没列的规则（官方 index 只列在用规则，
///    本地还有几十条 deprecated 历史规则，删了就是数据丢失）；
/// 3. 用户手动关掉的规则，更新后必须还是关着；
/// 4. 用户自定义的同名规则永不被官方规则覆盖。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:tt_player/core/anime/rule_bundle.dart';
import 'package:tt_player/core/anime/rule_updater.dart';
import 'package:tt_player/core/db/app_database.dart';
import 'package:tt_player/core/models/anime_rule.dart';

AnimeRule _rule(
  String name, {
  String version = '',
  bool enabled = true,
  String origin = 'kazumi',
}) =>
    AnimeRule(
      name: name,
      baseURL: 'https://$name.example/',
      searchURL: 'https://$name.example/search?wd=@keyword',
      searchList: '//div',
      searchName: '//a',
      searchResult: '//a/@href',
      chapterResult: '//a',
      enabled: enabled,
      origin: origin,
      version: version,
    );

void main() {
  group('版本号比较', () {
    test('1.10 比 1.2 新（字符串比较会判反）', () {
      expect(isNewerRuleVersion('1.10', '1.2'), isTrue);
      expect(isNewerRuleVersion('1.2', '1.10'), isFalse);
    });

    test('补零等价：1.3 与 1.3.0 不算更新', () {
      expect(isNewerRuleVersion('1.3', '1.3.0'), isFalse);
      expect(isNewerRuleVersion('1.3.0', '1.3'), isFalse);
    });

    test('主版本升级', () {
      expect(isNewerRuleVersion('2.0', '1.9'), isTrue);
      expect(isNewerRuleVersion('1.9', '2.0'), isFalse);
    });

    test('本地无版本 / 远端无版本', () {
      expect(isNewerRuleVersion('1.3', ''), isTrue);
      expect(isNewerRuleVersion('', '1.3'), isFalse);
    });

    test('预发布后缀只比数字段，不会反复重装', () {
      expect(isNewerRuleVersion('1.3-beta', '1.3'), isFalse);
    });
  });

  group('目录解析', () {
    test('官方 index.json 是对象数组', () {
      final entries = parseRuleCatalog(jsonEncode([
        {'name': '7sefun', 'version': '1.3'},
        {'name': 'AGE', 'version': '1.6'},
      ]));
      expect(entries.map((e) => e.name), ['7sefun', 'AGE']);
      expect(entries.first.version, '1.3');
    });

    test('兼容 {"rules": [...]} 包裹', () {
      final entries = parseRuleCatalog(jsonEncode({
        'rules': [
          {'name': '站点A', 'version': '1.0'},
        ],
      }));
      expect(entries.single.name, '站点A');
    });

    test('坏 JSON / 缺名字 / 重名都被吸收', () {
      expect(parseRuleCatalog('not json'), isEmpty);
      expect(parseRuleCatalog(jsonEncode({'name': 'x'})), isEmpty);
      final entries = parseRuleCatalog(jsonEncode([
        {'version': '1.0'},
        {'name': 'A', 'version': '1.0'},
        {'name': 'A', 'version': '2.0'},
      ]));
      expect(entries.length, 1);
      expect(entries.single.version, '1.0', reason: '同名只留第一条');
    });

    test('规则文件名对非 ASCII / 空格做编码', () {
      const e = RuleCatalogEntry(name: '站点 A', version: '1');
      expect(e.fileName, '${Uri.encodeComponent('站点 A')}.json');
      expect(e.fileName.contains(' '), isFalse);
    });
  });

  group('合并计划（纯函数）', () {
    test('本地没有的规则 → 新增', () {
      final plan = planRuleMerge(const [], [_rule('A', version: '1.0')]);
      expect(plan.inserts.length, 1);
      expect(plan.updates, isEmpty);
    });

    test('版本更新的 kazumi 规则 → 更新，且保留用户的关闭状态', () {
      final local = [_rule('A', version: '1.0', enabled: false)];
      final remote = [_rule('A', version: '2.0')];
      final plan = planRuleMerge(local, remote);
      expect(plan.updates.length, 1);
      expect(plan.updates.single.version, '2.0');
      expect(plan.updates.single.enabled, isFalse,
          reason: '用户手动关掉的规则，更新后必须还是关着');
    });

    test('内容完全一致 → 不产生写库动作', () {
      final local = [_rule('A', version: '1.0')];
      final plan = planRuleMerge(local, [_rule('A', version: '1.0')]);
      expect(plan.isEmpty, isTrue);
    });

    test('用户自定义同名规则永不被覆盖', () {
      final local = [_rule('A', version: '1.0', origin: 'manual')];
      final plan = planRuleMerge(local, [_rule('A', version: '9.9')]);
      expect(plan.isEmpty, isTrue);
      expect(plan.kept, 0, reason: '远端有这条，不算被保留');
    });

    test('远端没列的本地规则（deprecated）保留并计入 kept', () {
      final local = [
        _rule('A', version: '1.0'),
        _rule('老站', version: '1.0', enabled: false),
      ];
      final plan = planRuleMerge(local, [_rule('A', version: '1.0')]);
      expect(plan.kept, 1);
      expect(plan.isEmpty, isTrue);
    });
  });

  group('仓库地址归一化', () {
    test('目录补斜杠', () {
      expect(normalizeRuleRepoBase('https://x.test/rules'),
          'https://x.test/rules/');
    });

    test('index.json 完整地址去掉文件名', () {
      expect(normalizeRuleRepoBase('https://x.test/rules/index.json'),
          'https://x.test/rules/');
    });

    test('非 http(s) 直接拒绝', () {
      expect(() => normalizeRuleRepoBase('ftp://x.test/rules'),
          throwsFormatException);
      expect(() => normalizeRuleRepoBase('随便写的'), throwsFormatException);
    });
  });

  group('相对时间文案', () {
    final base = DateTime(2026, 12, 2, 12, 0);
    test('从未检查', () {
      expect(describeRuleUpdateAge(null, now: base), '从未在线检查');
    });
    test('分钟 / 小时 / 天', () {
      expect(
        describeRuleUpdateAge(base.subtract(const Duration(seconds: 20)),
            now: base),
        '刚刚检查过',
      );
      expect(
        describeRuleUpdateAge(base.subtract(const Duration(minutes: 7)),
            now: base),
        '7 分钟前检查',
      );
      expect(
        describeRuleUpdateAge(base.subtract(const Duration(hours: 5)),
            now: base),
        '5 小时前检查',
      );
      expect(
        describeRuleUpdateAge(base.subtract(const Duration(days: 3)),
            now: base),
        '3 天前检查',
      );
    });
  });

  group('端到端：目录 → 增量下载 → 合并入库', () {
    late Directory tmp;
    late List<String> hits;

    const catalog = [
      {'name': 'siteA', 'version': '2.0'},
      {'name': 'siteB', 'version': '2.0'},
    ];

    String ruleJson(String name, String version) => jsonEncode({
          'name': name,
          'version': version,
          'baseURL': 'https://$name.example/',
          'searchURL': 'https://$name.example/search?wd=@keyword',
          'searchList': '//div',
          'searchName': '//a',
          'searchResult': '//a/@href',
          'chapterResult': '//a',
        });

    setUpAll(() async {
      tmp = await Directory.systemTemp.createTemp('tt_rule_updater_test');
      await AppDatabase.initialize(dbPath: p.join(tmp.path, 'test.db'));
    });

    tearDownAll(() async {
      await AppDatabase.instance.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    setUp(() async {
      hits = <String>[];
      final db = AppDatabase.instance;
      for (final r in await db.loadAnimeRules()) {
        await db.deleteAnimeRule(r.name);
      }
    });

    test('直连被墙时自动落到镜像；单条失败只计数；本地规则不被删除',
        () async {
      final db = AppDatabase.instance;
      // 本地：siteB 已存在且被用户关掉；「老站」是 deprecated 历史规则。
      await db.upsertAnimeRule(_rule('siteB', version: '1.0', enabled: false));
      await db.upsertAnimeRule(
          _rule('老站', version: '1.0', enabled: false));

      Future<String> fetch(String url) async {
        hits.add(url);
        if (url.endsWith('index.json')) {
          // 直连必挂，第二个候选（镜像）才通。
          if (url.startsWith(kKazumiRulesRepos.first)) {
            throw const SocketException('blocked');
          }
          return jsonEncode(catalog);
        }
        if (url.contains('siteA.json')) return ruleJson('siteA', '2.0');
        // siteB 单条下载失败：必须只计数，不中断整次更新。
        throw const SocketException('404');
      }

      final result = await KazumiRuleUpdater(fetch: fetch).run();

      expect(result.ok, isTrue);
      expect(result.catalogSize, 2);
      expect(result.added, 1, reason: 'siteA 是新增');
      expect(result.updated, 0, reason: 'siteB 没下载成功');
      expect(result.failed, 1);
      expect(result.source, kKazumiRulesRepos[1],
          reason: '目录命中镜像后，单条规则也要走同一个基址');
      expect(hits.any((u) => u.startsWith(kKazumiRulesRepos[1])), isTrue);

      final rules = {for (final r in await db.loadAnimeRules()) r.name: r};
      expect(rules['siteA']?.version, '2.0');
      expect(rules['siteB']?.enabled, isFalse, reason: '下载失败不改本地');
      expect(rules.containsKey('老站'), isTrue, reason: '在线更新绝不删本地规则');

      // 元信息落库，设置页才有「什么时候检查过」。
      final meta = await loadAnimeRuleUpdateMeta();
      expect(meta.checkedAt, isNotNull);
      expect(meta.source, kKazumiRulesRepos[1]);
    });

    test('全部最新时结论是「已是最新」，且不发起单条下载', () async {
      final db = AppDatabase.instance;
      await db.upsertAnimeRule(_rule('siteA', version: '2.0'));
      await db.upsertAnimeRule(_rule('siteB', version: '2.0'));

      final ruleRequests = <String>[];
      Future<String> fetch(String url) async {
        if (url.endsWith('index.json')) return jsonEncode(catalog);
        ruleRequests.add(url);
        return ruleJson('x', '1');
      }

      final result = await KazumiRuleUpdater(fetch: fetch).run();
      expect(result.added, 0);
      expect(result.updated, 0);
      expect(result.unchanged, 2);
      expect(result.message.contains('已是最新'), isTrue);
      expect(ruleRequests, isEmpty, reason: '版本一致就不该再拉正文');
    });

    test('所有镜像都不通时给可读结论，不抛异常', () async {
      Future<String> fetch(String url) async =>
          throw const SocketException('offline');

      final result = await KazumiRuleUpdater(fetch: fetch).run();
      expect(result.ok, isFalse);
      expect(result.message.contains('无法连接规则仓库'), isTrue);
      expect(result.detail.isNotEmpty, isTrue);
    });

    test('内置规则解析仍走同一份 parse（远端单条文件格式一致）', () {
      final parsed = KazumiRuleBundle.parse(ruleJson('siteA', '2.0'));
      expect(parsed.single.name, 'siteA');
      expect(parsed.single.origin, 'kazumi');
      expect(parsed.single.enabled, isTrue);
    });
  });
}
