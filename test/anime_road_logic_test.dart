// 动漫线路 × 集号纯逻辑单元测试。
//
// 覆盖 UI 里最容易出错、且肉眼验证不了的边界：
// 跨线路切集、换线路集号对齐、历史续播落点、空列表。
//
// 运行：flutter test test/anime_road_logic_test.dart
import 'package:flutter_test/flutter_test.dart';

import 'package:tt_player/core/anime/road_logic.dart';
import 'package:tt_player/core/models/media.dart';

Episode _ep(String id, String line) => Episode(
      id: id,
      mediaId: 'm',
      title: '第 $id 集',
      url: 'https://example.com/$id',
      line: line,
    );

void main() {
  // 扁平列表：A 三集（下标 0/1/2）、B 两集（3/4）、C 一集（5）。
  // 这正是采集站规则返回的形态：所有线路混在一个列表里。
  final eps = <Episode>[
    _ep('a1', 'A'),
    _ep('a2', 'A'),
    _ep('a3', 'A'),
    _ep('b1', 'B'),
    _ep('b2', 'B'),
    _ep('c1', 'C'),
  ];

  group('线路收集与统计', () {
    test('按首次出现顺序去重', () {
      expect(collectLines(eps), ['A', 'B', 'C']);
      expect(collectLines(const <Episode>[]), isEmpty);
    });

    test('每条线路集数独立', () {
      expect(lineCount(eps, 'A'), 3);
      expect(lineCount(eps, 'B'), 2);
      expect(lineCount(eps, 'C'), 1);
      expect(lineSummaries(eps), [
        ('A', 3),
        ('B', 2),
        ('C', 1),
      ]);
    });

    test('线路下标连续且属于本线路', () {
      expect(lineIndices(eps, 'A'), [0, 1, 2]);
      expect(lineIndices(eps, 'B'), [3, 4]);
      expect(lineIndices(eps, '不存在'), isEmpty);
    });
  });

  group('线内集号', () {
    test('跨线路后从 1 重新编号（不取全局下标）', () {
      expect(lineOrdinal(eps, 0), 1);
      expect(lineOrdinal(eps, 2), 3);
      expect(lineOrdinal(eps, 3), 1); // B 的第 1 集，不是第 4 集
      expect(lineOrdinal(eps, 4), 2);
      expect(lineOrdinal(eps, 5), 1);
    });

    test('越界返回 0', () {
      expect(lineOrdinal(eps, -1), 0);
      expect(lineOrdinal(eps, eps.length), 0);
    });

    test('按 Episode 对象查找也得到线内序号', () {
      expect(lineOrdinalOf(eps, eps[3]), 1);
      expect(lineOrdinalOf(eps, eps[2]), 3);
      expect(lineOrdinalOf(eps, _ep('ghost', 'Z')), 1);
    });
  });

  group('上一集 / 下一集不得跨线路', () {
    test('本线路内正常相邻', () {
      expect(siblingInLine(eps, 0, 1), 1);
      expect(siblingInLine(eps, 1, 1), 2);
      expect(siblingInLine(eps, 4, -1), 3);
    });

    test('A 最后一集的下一集是禁用，而不是跳到 B', () {
      expect(siblingInLine(eps, 2, 1), -1);
    });

    test('B 第一集的上一集是禁用，而不是跳到 A', () {
      expect(siblingInLine(eps, 3, -1), -1);
    });

    test('越界与非法步进返回 -1', () {
      expect(siblingInLine(eps, -1, 1), -1);
      expect(siblingInLine(eps, 99, 1), -1);
      expect(siblingInLine(eps, 0, 0), -1);
      expect(siblingInLine(eps, 0, 2), -1);
    });

    test('单线路时首尾同样禁用', () {
      final one = [_ep('x1', 'S'), _ep('x2', 'S')];
      expect(siblingInLine(one, 0, -1), -1);
      expect(siblingInLine(one, 1, 1), -1);
    });
  });

  group('换线路目标集', () {
    test('保留线内集号', () {
      expect(targetInLine(eps, 'A', 2), 1); // A 第 2 集
      expect(targetInLine(eps, 'B', 2), 4); // B 第 2 集
      expect(targetInLine(eps, 'C', 1), 5);
    });

    test('新线路集数不足时回退首集', () {
      expect(targetInLine(eps, 'C', 3), 5);
      expect(targetInLine(eps, 'B', 99), 3);
    });

    test('无集线路返回 -1', () {
      expect(targetInLine(eps, '不存在', 1), -1);
      expect(targetInLine(const <Episode>[], 'A', 1), -1);
    });
  });

  group('历史续播落点', () {
    test('记录的集属于所选线路则原样续播', () {
      expect(resumeInLine(eps, 'A', 2), 2);
      expect(resumeInLine(eps, 'B', 4), 4);
    });

    test('记录的集属于别的线路则落回所选线路首集', () {
      expect(resumeInLine(eps, 'B', 0), 3);
      expect(resumeInLine(eps, 'C', 1), 5);
    });

    test('无记录 / 越界记录落回首集', () {
      expect(resumeInLine(eps, 'A', null), 0);
      expect(resumeInLine(eps, 'A', 99), 0);
      expect(resumeInLine(eps, '不存在', 0), -1);
    });
  });

  group('HLS 地址识别（决定是否强制 demuxer-lavf-format=hls）', () {
    test('常见 m3u8 形态都认得出来', () {
      expect(looksLikeHls('https://cdn.x.com/a/index.m3u8'), isTrue);
      expect(looksLikeHls('https://cdn.x.com/a/index.M3U8'), isTrue);
      // 采集站最典型的形态：无扩展名 + 一长串 query。
      expect(
        looksLikeHls('https://v.x.com/hls/9f2a?sign=abc&t=1700000000&m3u8=1'),
        isTrue,
      );
      expect(looksLikeHls('https://v.x.com/play/abc.m3u'), isTrue);
    });

    test('直链 mp4 / 非媒体地址不会被误判', () {
      expect(looksLikeHls('https://cdn.x.com/v/1.mp4'), isFalse);
      expect(looksLikeHls('https://x.com/ep/12'), isFalse);
      expect(looksLikeHls(''), isFalse);
    });
  });
}
