/// 诊断探针：只读检查真实数据库里的 search_history 行。
/// 用法：dart run tool/probe_search_history.dart
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path/path.dart' as p;
import 'dart:io';

void main() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final appdata = Platform.environment['APPDATA'] ?? '.';
  final dbPath = p.join(appdata, 'MusicPlayer', 'media', 'musicplayer.db');
  stdout.writeln('db: $dbPath exists=${File(dbPath).existsSync()}');
  final db = await databaseFactory.openDatabase(dbPath, options: OpenDatabaseOptions(readOnly: true));
  try {
    final tables = await db.rawQuery(
      "SELECT name, sql FROM sqlite_master WHERE name='search_history'");
    stdout.writeln('search_history master: $tables');
    final cols = await db.rawQuery('PRAGMA table_info(search_history)');
    stdout.writeln('columns: ${cols.map((c) => c['name']).toList()}');
    final rows = await db.rawQuery(
      'SELECT scope, keyword, updated_at FROM search_history ORDER BY updated_at DESC LIMIT 30');
    stdout.writeln('rows (${rows.length}):');
    for (final r in rows) {
      stdout.writeln('  [${r['scope']}] ${r['keyword']} @${r['updated_at']}');
    }
  } finally {
    await db.close();
  }
}
