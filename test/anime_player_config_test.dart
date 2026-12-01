import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tt_player/core/anime/road_logic.dart' show looksLikeHls;

/// 动漫播放器配置的回归护栏。
///
/// 背景（2026-12-01 实测）：动漫模块曾经照抄 Kazumi 的
/// `setProperty('demuxer-lavf-format','hls')`，配合 `demuxer=lavf` 之后，
/// 本机 libmpv（pub 版 media_kit_libs_windows_video 自带）会把 HLS
/// 永远卡在 buffering —— 时长恒 0、位置恒 0、连 error 都不报。
/// 表现就是"选了线路/选了源，画面一直不出现"，而视频模块从来没设这个属性，
/// 所以一直是好的。这组用例守住这个差异，不允许再被抄回来。
void main() {
  group('动漫播放器不得手动指定 lavf 格式', () {
    test('anime_view.dart 里不能出现 setProperty(demuxer-lavf-format)', () {
      // 注释里说明这个坑是允许的，真正禁止的是把属性名当参数**执行**。
      // 因此先剥掉注释行再匹配。
      final code = File('lib/ui/anime/anime_view.dart')
          .readAsLinesSync()
          .where((l) {
            final t = l.trimLeft();
            return !t.startsWith('//') && !t.startsWith('*');
          })
          .join('\n');
      final setting = RegExp(
        r"""setProperty\(\s*['"]demuxer-lavf-format""",
        multiLine: true,
      );
      expect(
        setting.hasMatch(code),
        isFalse,
        reason: 'demuxer-lavf-format 会让 HLS 永远缓冲（实测），'
            '格式交给 ffmpeg 自己按 #EXTM3U 嗅探即可',
      );
    });

    test('核心解析层也不再把 isHls 翻译成 mpv 属性', () {
      for (final path in <String>[
        'lib/core/anime/webview_resolver.dart',
        'lib/core/anime/video_resolver.dart',
      ]) {
        final src = File(path).readAsStringSync();
        expect(
          RegExp(r"""setProperty\(\s*['"]demuxer-lavf-format""").hasMatch(src),
          isFalse,
          reason: '$path 不应驱动 demuxer-lavf-format',
        );
      }
    });
  });

  group('HLS 形状判定保持宽松（仅用于贴标签与排序）', () {
    test('带 query 的 m3u8 仍判为 HLS', () {
      expect(looksLikeHls('https://a.example/x.m3u8?sign=1&t=2'), isTrue);
      expect(looksLikeHls('https://a.example/live/index.M3U8'), isTrue);
    });

    test('普通视频地址与无扩展名地址不误判', () {
      expect(looksLikeHls('https://a.example/v.mp4'), isFalse);
      expect(looksLikeHls('https://a.example/hls/index'), isFalse);
    });
  });
}
