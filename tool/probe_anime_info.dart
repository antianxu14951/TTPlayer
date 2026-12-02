/// 探针：验证 fetchAnimeInfo 在真实网络下能否拿到封面。
/// 用法：dart run tool/probe_anime_info.dart
library;
import 'package:tt_player/core/anime/anime_info.dart';

Future<void> main() async {
  for (final kw in ['名侦探柯南', '进击的巨人', '葬送的芙莉莲']) {
    final sw = Stopwatch()..start();
    final info = await fetchAnimeInfo(kw);
    sw.stop();
    if (info == null) {
      print('$kw -> null (${sw.elapsedMilliseconds}ms)');
    } else {
      print('$kw -> cover=${info.cover.isEmpty ? '(empty)' : info.cover} '
          'score=${info.score} (${sw.elapsedMilliseconds}ms)');
    }
  }
}
