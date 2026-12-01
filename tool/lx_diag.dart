/// 临时诊断：走 LxResolver 生产路径实测「试听」链路（含缓存与排序）。
import 'dart:io';

import 'package:tt_player/core/db/app_database.dart';
import 'package:tt_player/core/music/lx_source.dart';
import 'package:tt_player/core/music/native_search.dart';

Future<void> main() async {
  await AppDatabase.initialize();
  final hits = await searchMany('跨过山海 张杰', 3);
  stdout.writeln(
      'search hits: ${hits.length}, platforms: ${hits.map((h) => h.source).toSet().toList()}');
  if (hits.isEmpty) exit(1);
  final hit = hits.first;
  stdout.writeln('resolve target: [${hit.source}] ${hit.title} / ${hit.artist}');

  // 第一次点「试听」：19 个源冷启动（init + 逐个尝试）
  var sw = Stopwatch()..start();
  try {
    final url = await LxResolver.instance.resolveUrl(hit);
    sw.stop();
    stdout.writeln('click 1 OK ${sw.elapsedMilliseconds}ms -> ${(url?.toString() ?? '')}...');
  } catch (e) {
    sw.stop();
    stdout.writeln('click 1 FAIL ${sw.elapsedMilliseconds}ms: $e');
  }

  // 第二次点「试听」： preferred 源 + 已 init 进程，应显著变快
  sw = Stopwatch()..start();
  try {
    final url = await LxResolver.instance.resolveUrl(hit);
    sw.stop();
    stdout.writeln('click 2 OK ${sw.elapsedMilliseconds}ms -> ${(url?.toString() ?? '')}...');
  } catch (e) {
    sw.stop();
    stdout.writeln('click 2 FAIL ${sw.elapsedMilliseconds}ms: $e');
  }
  exit(0);
}
