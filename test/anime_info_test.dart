/// 番剧信息（详情页顶部）的解析与合并规则。
///
/// 守两件事：
/// 1. Bangumi v0 搜索响应能被正确挑条 + 提取（响应体既可能是 String 也可能
///    已经是 Map，见 rule_engine 里 `ResponseType.plain` 的复盘）；
/// 2. [AnimeInfo.merged] 只补空字段 —— 入口自带的封面/评分绝不能被网络结果
///    覆盖掉（否则推荐页明明有封面，进详情页反而变成占位图）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/anime_info.dart';

Map<String, Object?> _subject({
  required String name,
  String nameCn = '',
  String summary = '',
  String date = '',
  num score = 0,
  List<String> tags = const [],
}) =>
    <String, Object?>{
      'name': name,
      'name_cn': nameCn,
      'summary': summary,
      'date': date,
      'rating': {'score': score},
      'images': {'large': 'https://img.example/$name.jpg'},
      'tags': [
        for (final t in tags) {'name': t, 'count': 100},
      ],
    };

void main() {
  test('中文名优先，原名不同时作为副标题', () {
    final info = parseAnimeSearch({
      'data': [
        _subject(
          name: '名探偵コナン',
          nameCn: '名侦探柯南',
          summary: '江户川柯南的故事。',
          date: '1996-01-08',
          score: 8.6,
          tags: ['推理', '悬疑', '漫画改'],
        ),
      ],
    }, '名侦探柯南');

    expect(info, isNotNull);
    expect(info!.name, '名侦探柯南');
    expect(info.altName, '名探偵コナン');
    expect(info.score, 8.6);
    expect(info.year, '1996');
    expect(info.summary, '江户川柯南的故事。');
    expect(info.tags, ['推理', '悬疑', '漫画改']);
    expect(info.cover, 'https://img.example/名探偵コナン.jpg');
  });

  test('中文名与原名相同则不重复显示副标题', () {
    final info = parseAnimeSearch({
      'data': [_subject(name: '进击的巨人', nameCn: '进击的巨人')],
    }, '进击的巨人');
    expect(info!.name, '进击的巨人');
    expect(info.altName, isEmpty);
  });

  test('优先选名字完全相等的条目，而不是排序第一条的续作/剧场版', () {
    final info = parseAnimeSearch({
      'data': [
        _subject(name: '名探偵コナン 劇場版', nameCn: '名侦探柯南 剧场版', score: 7.1),
        _subject(name: '名探偵コナン', nameCn: '名侦探柯南', score: 8.6),
      ],
    }, '名侦探柯南');
    expect(info!.name, '名侦探柯南');
    expect(info.score, 8.6);
  });

  test('响应体是 JSON 字符串也能解析（plain 未生效的情形）', () {
    final raw = jsonEncode({
      'data': [_subject(name: 'CLANNAD', nameCn: 'CLANNAD', score: 8.9)],
    });
    final info = parseAnimeSearch(raw, 'CLANNAD');
    expect(info!.score, 8.9);
  });

  test('空响应 / 坏 JSON / 无 data 一律返回 null，不抛异常', () {
    expect(parseAnimeSearch('', 'x'), isNull);
    expect(parseAnimeSearch('not json', 'x'), isNull);
    expect(parseAnimeSearch({'data': null}, 'x'), isNull);
    expect(parseAnimeSearch(null, 'x'), isNull);
  });

  test('空关键词直接返回 null，不发请求也不解析', () {
    expect(parseAnimeSearch({'data': [_subject(name: 'a')]}, '   '), isNull);
  });

  test('merged 只补空字段：入口封面/评分不被网络结果覆盖', () {
    const entry = AnimeInfo(
      name: '名侦探柯南',
      cover: 'https://local/cover.jpg',
      score: 8.6,
    );
    final net = parseAnimeSearch({
      'data': [
        _subject(
          name: '名探偵コナン',
          nameCn: '名侦探柯南',
          summary: '简介正文',
          date: '1996-01-08',
          score: 9.9,
        ),
      ],
    }, '名侦探柯南');

    final merged = entry.merged(net);
    expect(merged.cover, 'https://local/cover.jpg', reason: '已有封面不能被换掉');
    expect(merged.score, 8.6, reason: '入口评分优先');
    expect(merged.summary, '简介正文', reason: '空简介要被补上');
    expect(merged.altName, '名探偵コナン', reason: '空副标题要被补上');
    expect(merged.year, '1996');
  });

  test('merged(null) 原样返回，网络失败不影响已有信息', () {
    const entry = AnimeInfo(name: '某番', cover: 'c.jpg');
    expect(entry.merged(null).cover, 'c.jpg');
  });

  test('year 从各种日期格式里取四位年份，取不到返回空串', () {
    expect(const AnimeInfo(name: 'a', date: '2006-01-07').year, '2006');
    expect(const AnimeInfo(name: 'a', date: '2006').year, '2006');
    expect(const AnimeInfo(name: 'a').year, isEmpty);
  });

  group('AniList 兜底（Bangumi 被 DNS 污染时唯一可用的源）', () {
    Map<String, Object?> aniList(Map<String, Object?> media) =>
        {'data': {'Media': media}};

    test('取日文原名作副标题，评分 0-100 折算 10 分制，genres 中文化', () {
      final info = parseAniListSearch(
        aniList({
          'title': {'native': '名探偵コナン', 'romaji': 'Meitantei Conan'},
          'description': 'Kudo Shinichi is a high school detective.',
          'averageScore': 86,
          'startDate': {'year': 1996},
          'genres': ['Mystery', 'Action', 'Comedy'],
          'coverImage': {'extraLarge': 'https://img.example/conan.jpg'},
        }),
        fallbackName: '名侦探柯南',
      );

      expect(info, isNotNull);
      expect(info!.name, '名侦探柯南', reason: '主标题用入口的中文名，不能被替换');
      expect(info.altName, '名探偵コナン');
      expect(info.score, 8.6);
      expect(info.year, '1996');
      expect(info.tags, ['悬疑', '动作', '喜剧']);
      expect(info.cover, 'https://img.example/conan.jpg');
      expect(info.summary, 'Kudo Shinichi is a high school detective.');
    });

    test('description 里的 HTML 标签被清掉，连续空行压缩', () {
      final info = parseAniListSearch(
        aniList({
          'title': {'native': 'テスト'},
          'description': '第一行<br>第二行<br/><br/><br/>第三行 <i>斜体</i>',
        }),
        fallbackName: '测试',
      );
      expect(info!.summary.contains('<'), isFalse);
      expect(info.summary, contains('第一行\n第二行'));
      expect(info.summary.contains('\n\n\n'), isFalse);
    });

    test('Media 为 null（查无此条）返回 null', () {
      expect(parseAniListSearch({'data': {'Media': null}}, fallbackName: 'x'), isNull);
      expect(parseAniListSearch('{"data":{}}', fallbackName: 'x'), isNull);
      expect(parseAniListSearch('not json', fallbackName: 'x'), isNull);
    });

    test('没有日文名时副标题退回罗马音；averageScore 缺失记 0', () {
      final info = parseAniListSearch(
        aniList({
          'title': {'native': 'CLANNAD', 'romaji': 'CLANNAD'},
          'startDate': {'year': null},
          'genres': const <String>[],
        }),
        fallbackName: 'CLANNAD',
      );
      expect(info!.altName, isEmpty, reason: '与入口名相同不重复显示');
      expect(info.score, 0);
      expect(info.year, isEmpty);
    });
  });

  group('Kitsu 兜底（AniList 对中文名索引为空时的封面来源）', () {
    Map<String, Object?> kitsu({
      required String id,
      Map<String, String> titles = const {
        'en_jp': 'Sousou no Frieren',
        'ja_jp': '葬送のフリーレン',
        'zh_cn': '葬送的芙莉莲',
      },
      List<Object?> synonyms = const [],
      String poster = 'https://media.kitsu.app/anime/x/poster_image/medium-x.jpg',
      String rating = '88.85',
      String startDate = '2023-09-29',
      String synopsis = '<br>Synopsis <i>text</i>',
    }) =>
        {
          'data': [
            {
              'id': id,
              'attributes': {
                'titles': titles,
                'synonyms': synonyms,
                'posterImage': {'medium': poster, 'original': poster},
                'coverImage': {'original': 'https://media.kitsu.app/cov.jpg'},
                'averageRating': rating,
                'startDate': startDate,
                'synopsis': synopsis,
              },
            },
          ],
        };

    test('取 zh_cn 命中 + 海报 + 百分制评分折 10 分制 + synopsis 去 HTML', () {
      final info = parseKitsuSearch(kitsu(id: '46474'), fallbackName: '葬送的芙莉莲');
      expect(info, isNotNull);
      expect(info!.name, '葬送的芙莉莲');
      expect(info.altName, '葬送のフリーレン', reason: '副标题优先日文原名');
      expect(info.cover, 'https://media.kitsu.app/anime/x/poster_image/medium-x.jpg');
      expect(info.score, closeTo(8.885, 0.001), reason: '88.85 百分制折 10 分制');
      expect(info.date, '2023-09-29');
      expect(info.year, '2023');
      expect(info.summary, 'Synopsis text', reason: 'HTML 标签被清掉');
    });

    test('候选打分：标题精确相等的条目优先于排序第一条', () {
      final raw = {
        'data': [
          {
            'attributes': {
              'titles': {'en_jp': 'Frieren Special'},
              'posterImage': {'medium': 'https://media.kitsu.app/a.jpg'},
              'averageRating': '70',
            },
          },
          {
            'attributes': {
              'titles': {'zh_cn': '葬送的芙莉莲', 'en_jp': 'Sousou no Frieren'},
              'posterImage': {'medium': 'https://media.kitsu.app/b.jpg'},
              'averageRating': '88.85',
            },
          },
        ],
      };
      final info = parseKitsuSearch(raw, fallbackName: '葬送的芙莉莲');
      expect(info!.cover, 'https://media.kitsu.app/b.jpg');
    });

    test('海报缺失时回退 coverImage；rating 坏值记 0；空数据返回 null', () {
      final raw = {
        'data': [
          {
            'attributes': {
              'titles': {'en_jp': 'X'},
              'coverImage': {'original': 'https://media.kitsu.app/c.jpg'},
              'averageRating': 'bad',
            },
          },
        ],
      };
      final info = parseKitsuSearch(raw, fallbackName: 'X');
      expect(info!.cover, 'https://media.kitsu.app/c.jpg');
      expect(info.score, 0);
      expect(parseKitsuSearch({'data': []}, fallbackName: 'x'), isNull);
      expect(parseKitsuSearch('not json', fallbackName: 'x'), isNull);
      expect(parseKitsuSearch(null, fallbackName: 'x'), isNull);
    });

    test('响应体是 JSON 字符串也能解析', () {
      final info = parseKitsuSearch(
        jsonEncode(kitsu(id: '46474')),
        fallbackName: '葬送的芙莉莲',
      );
      expect(info, isNotNull);
      expect(info!.score, closeTo(8.885, 0.001));
    });
  });
}
