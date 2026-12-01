import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/music/playlist_recommend.dart';

void main() {
  group('parsePlaylistList（歌单广场）', () {
    test('标准 JSON → 卡片模型，封面统一缩放参数', () {
      final list = parsePlaylistList({
        'code': 200,
        'playlists': [
          {
            'id': 12345,
            'name': '怀旧金曲',
            'coverImgUrl':
                'http://p1.music.126.net/abc/cover.jpg?param=400y400',
            'trackCount': 100,
          },
          {
            'id': 67890,
            'name': '深夜学习',
            'coverImgUrl': 'http://p1.music.126.net/def/cover.jpg',
            'trackCount': 50,
          },
        ],
      });
      expect(list, hasLength(2));
      expect(list[0].id, '12345');
      expect(list[0].name, '怀旧金曲');
      // 已有的 param 参数被替换成统一的 300y300。
      expect(list[0].cover, endsWith('?param=300y300'));
      expect(list[0].cover, contains('/abc/cover.jpg'));
      // 裸 URL 追加 param。
      expect(list[1].cover, endsWith('cover.jpg?param=300y300'));
      expect(list[1].trackCount, 50);
    });

    test('limit 截断', () {
      final list = parsePlaylistList({
        'playlists': [
          for (var i = 1; i <= 20; i++)
            {'id': i, 'name': '歌单$i', 'trackCount': 1},
        ],
      }, limit: 12);
      expect(list, hasLength(12));
    });

    test('残缺条目跳过：宁可少一张卡片也不渲染残缺项', () {
      final list = parsePlaylistList({
        'playlists': [
          {'id': 1}, // 无 name
          {'name': '无 id'},
          {'id': '3', 'name': '', 'trackCount': 1}, // 空 name
          {'id': 4, 'name': '正常', 'trackCount': 9},
        ],
      });
      expect(list.map((e) => e.id).toList(), ['4']);
    });

    test('非 Map / 无 playlists 字段 → 空列表（不抛错）', () {
      expect(parsePlaylistList(null), isEmpty);
      expect(parsePlaylistList('html'), isEmpty);
      expect(parsePlaylistList({'code': 200}), isEmpty);
    });
  });

  group('parsePlaylistTracks（歌单详情）', () {
    test('标准 JSON → 曲目模型，多歌手用 / 拼接', () {
      final tracks = parsePlaylistTracks({
        'code': 200,
        'result': {
          'tracks': [
            {
              'name': '我不难过',
              'duration': 267000,
              'artists': [
                {'name': '孙燕姿'},
                {'name': '合作者'},
              ],
              'album': {'name': '未完成'},
            },
          ],
        },
      });
      expect(tracks, hasLength(1));
      expect(tracks[0].title, '我不难过');
      expect(tracks[0].artist, '孙燕姿/合作者');
      expect(tracks[0].album, '未完成');
      expect(tracks[0].durationMs, 267000);
      // 搜索关键词 = 歌名 + 歌手，喂给聚合搜索。
      expect(tracks[0].searchKeyword, '我不难过 孙燕姿/合作者');
    });

    test('result.tracks 缺失（歌单下架）→ 空列表不抛错', () {
      expect(parsePlaylistTracks({'code': 200, 'result': {}}), isEmpty);
      expect(parsePlaylistTracks({'code': -460}), isEmpty);
      expect(parsePlaylistTracks(null), isEmpty);
    });

    test('无名字的曲目跳过', () {
      final tracks = parsePlaylistTracks({
        'result': {
          'tracks': [
            {'duration': 1000}, // 无 name
            {'name': '正常', 'artists': <dynamic>[]},
          ],
        },
      });
      expect(tracks, hasLength(1));
      expect(tracks[0].artist, '');
    });
  });
}
