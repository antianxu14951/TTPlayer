/// LX 音源脚本桥接 —— Node 子进程 + JSON 行协议。
///
/// 协议与 Python 版 core/lx_proc.py 完全一致，`core/js/lx_host.js`
/// 沙箱宿主 100% 复用（混淆脚本零改动）：
///   stdin  → {"cmd":"load","code":...,"info":{"sourceUrl":...}}
///            {"cmd":"call","id":N,"source":...,"action":"musicUrl","info":{...}}
///   stdout → {"t":"inited|meta|log|fatal|result|error","data":...}
import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _startupTimeout = Duration(seconds: 20);
const _callTimeout = Duration(seconds: 25);

class LxScriptException implements Exception {
  LxScriptException(this.message);
  final String message;
  @override
  String toString() => 'LxScriptException: $message';
}

class LxInited {
  LxInited(this.status, this.sources, this.meta);
  final bool status;

  /// 平台 id -> 能力表（name/type/actions/qualitys）。
  /// LX 协议里 sources 是**对象**不是数组（`sources[kw] = {...}`）。
  final Map<String, Map<String, Object?>> sources;
  final Map<String, String> meta;
}

/// 一个源一个常驻 Node 进程。
class LxProcess {
  LxProcess(this.nodePath) : hostJsPath = _locateHostJs();

  final String nodePath;

  /// core/js/lx_host.js 沙箱宿主路径（向上逐级查找，开发/打包目录均兼容）。
  final String hostJsPath;

  static String _locateHostJs() {
    for (var dir = Directory.current;; dir = dir.parent) {
      final candidate = File(
          '${dir.path}${Platform.pathSeparator}core${Platform.pathSeparator}'
          'js${Platform.pathSeparator}lx_host.js');
      if (candidate.existsSync()) return candidate.path;
      if (dir.path == dir.parent.path) break;
    }
    return 'core${Platform.pathSeparator}js${Platform.pathSeparator}lx_host.js';
  }

  Process? _proc;
  StreamSubscription<String>? _outSub;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  Completer<Map<String, Object?>>? _initedCompleter;
  int _nextId = 1;
  bool _fatal = false;
  final List<String> logs = [];

  bool get running => _proc != null;

  Future<void> start() async {
    if (_proc != null) return;
    _proc = await Process.start(nodePath, [hostJsPath]);
    final lines = _proc!.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .asBroadcastStream();
    _outSub = lines.listen(_onLine, cancelOnError: true);
    unawaited(_proc!.exitCode.then((_) {
      _failPending('音源进程已退出');
      _initedCompleter?.completeError(
          LxScriptException('音源进程意外退出'));
      _initedCompleter = null;
      _proc = null;
    }));
    // stderr 仅收集日志。
    unawaited(_proc!.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
      if (logs.length > 200) logs.removeRange(0, 100);
      logs.add(line);
    }));
  }

  void _onLine(String line) {
    if (line.trim().isEmpty) return;
    Map<String, Object?> msg;
    try {
      msg = jsonDecode(line) as Map<String, Object?>;
    } catch (_) {
      return;
    }
    final kind = msg['t'];
    if (kind == 'log') {
      if (logs.length > 200) logs.removeRange(0, 100);
      logs.add(msg['msg']?.toString() ?? '');
      return;
    }
    if (kind == 'inited') {
      _initedCompleter?.complete(msg);
      _initedCompleter = null;
      return;
    }
    if (kind == 'fatal') {
      _fatal = true;
      _initedCompleter?.complete(msg);
      _initedCompleter = null;
      return;
    }
    // meta / log 只记录，不结束初始化等待。
    if (kind == 'result' || kind == 'error') {
      final id = msg['id'];
      if (id is int) {
        _pending.remove(id)?.complete(msg);
      }
    }
  }

  void _failPending(String reason) {
    for (final c in _pending.values) {
      c.completeError(LxScriptException(reason));
    }
    _pending.clear();
  }

  Future<void> _send(Map<String, Object?> payload) async {
    final proc = _proc;
    if (proc == null) throw LxScriptException('音源进程不可用');
    proc.stdin.writeln(jsonEncode(payload));
    await proc.stdin.flush();
  }

  /// 执行脚本并等待 inited 公告。
  Future<LxInited> load(String code, {String sourceUrl = ''}) async {
    await start();
    _fatal = false;
    _initedCompleter = Completer<Map<String, Object?>>();
    await _send({
      'cmd': 'load',
      'code': code,
      'info': {'sourceUrl': sourceUrl},
    });
    try {
      final msg = await _initedCompleter!.future.timeout(_startupTimeout);
      if (_fatal) {
        throw LxScriptException(msg['message']?.toString() ?? '脚本异常');
      }
      // jsonDecode 出来的 Map 是 Map<String, dynamic>，而 `const {}` 兜底
      // 字面量是 Map<dynamic, dynamic> —— 后者 `as Map<String, Object?>`
      // 运行时必炸（泛型实参不匹配）。统一走 Map.from 复制，别裸 cast。
      final dataObj = msg['data'];
      final data = dataObj is Map
          ? Map<String, Object?>.from(dataObj)
          : const <String, Object?>{};
      final status = (data['status'] ?? true) == true;
      if (!status) {
        throw LxScriptException(data['message']?.toString() ?? '脚本初始化失败');
      }
      // ⚠️ 协议里 sources 是「平台 id -> 能力表」的对象（脚本源码
      // `const sources = {}; sources[p] = {...}`），不是数组。
      // 之前按 List 强转，19 个音源 init 全灭、试听全挂 —— 教训：
      // 跨进程协议字段先看宿主/脚本的真实形状再写 cast。
      final rawSources = data['sources'];
      final Map<String, Map<String, Object?>> sources;
      if (rawSources is Map) {
        sources = rawSources.map((k, v) => MapEntry(
            k.toString(),
            v is Map ? Map<String, Object?>.from(v) : <String, Object?>{}));
      } else if (rawSources is List) {
        // 数组形状兜底（个别脚本变体），按每项的 id 键入。
        sources = {
          for (final s in rawSources.whereType<Map>())
            (s['id'] ?? '').toString(): Map<String, Object?>.from(s),
        }..removeWhere((k, _) => k.isEmpty);
      } else {
        sources = const {};
      }
      final metaObj = data['meta'];
      final metaRaw =
          metaObj is Map ? Map<String, Object?>.from(metaObj) : const <String, Object?>{};
      return LxInited(
        status,
        sources,
        metaRaw.map((k, v) => MapEntry(k.toString(), v.toString())),
      );
    } on TimeoutException {
      throw LxScriptException('脚本未返回初始化信息（接口不可达或脚本不兼容）');
    } finally {
      _initedCompleter = null;
    }
  }

  /// 调用脚本 request handler，返回播放地址等数据。
  Future<Object?> call(
    String source,
    String action,
    Map<String, Object?> info,
  ) async {
    if (!running) throw LxScriptException('音源进程未运行');
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    await _send({
      'cmd': 'call',
      'id': id,
      'source': source,
      'action': action,
      'info': info,
    });
    try {
      final msg =
          await completer.future.timeout(_callTimeout, onTimeout: () {
        throw LxScriptException('脚本响应超时');
      });
      if (msg['t'] == 'error') {
        throw LxScriptException(msg['message']?.toString() ?? '脚本调用失败');
      }
      return msg['data'];
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> dispose() async {
    _outSub?.cancel();
    _failPending('音源进程已关闭');
    _proc?.kill();
    _proc = null;
  }
}
