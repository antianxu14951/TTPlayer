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
  final List<Map<String, Object?>> sources;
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
      final data = (msg['data'] ?? const {}) as Map<String, Object?>;
      final status = (data['status'] ?? true) == true;
      if (!status) {
        throw LxScriptException(data['message']?.toString() ?? '脚本初始化失败');
      }
      final sources = (data['sources'] as List? ?? const [])
          .whereType<Map>()
          .map((s) => Map<String, Object?>.from(s))
          .toList();
      final metaRaw = (data['meta'] ?? const {}) as Map<String, Object?>;
      return LxInited(
        status,
        sources,
        metaRaw.map((k, v) => MapEntry(k, v.toString())),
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
