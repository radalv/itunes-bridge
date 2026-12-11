// Client for itunes-bridge.exe, the helper that talks to iTunes through its
// COM scripting interface. One JSON request per line in, one response per line out.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class BridgeException implements Exception {
  BridgeException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ItunesBridge {
  ItunesBridge({this.exePath});

  /// Overrides where to find itunes-bridge.exe (otherwise: MUSIC_SYNC_BRIDGE,
  /// then "bridge\itunes-bridge.exe" next to the app).
  final String? exePath;

  Process? _process;
  Future<Process>? _starting;
  int _nextId = 1;
  final _pending = <int, Completer<Object?>>{};
  final _log = StreamController<String>.broadcast();

  /// Diagnostic lines from the bridge (stderr) and process events.
  Stream<String> get log => _log.stream;

  bool get isRunning => _process != null;

  /// No command waiting for an answer.
  bool get idle => _pending.isEmpty;

  static String? locate() {
    final env = Platform.environment['MUSIC_SYNC_BRIDGE'];
    if (env != null && File(env).existsSync()) return env;
    final dir = File(Platform.resolvedExecutable).parent.path;
    final candidate = '$dir\\bridge\\itunes-bridge.exe';
    return File(candidate).existsSync() ? candidate : null;
  }

  Future<Process> _ensureStarted() {
    final running = _process;
    if (running != null) return Future.value(running);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<Process> _start() async {
    final exe = exePath ?? locate();
    if (exe == null) {
      throw BridgeException('The iTunes helper (itunes-bridge.exe) was not found. Expected it in a "bridge" folder next to the app.');
    }
    final p = await Process.start(exe, const []);
    _process = p;
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(_onLine);
    p.stderr.transform(utf8.decoder).listen((s) => _log.add(s.trimRight()));
    unawaited(p.exitCode.then((code) {
      if (identical(_process, p)) _process = null;
      _log.add('bridge exited ($code)');
      final error = BridgeException('The iTunes helper stopped unexpectedly (exit code $code).');
      for (final c in _pending.values) {
        if (!c.isCompleted) c.completeError(error);
      }
      _pending.clear();
    }));
    return p;
  }

  void _onLine(String line) {
    Map<String, Object?> msg;
    try {
      msg = jsonDecode(line) as Map<String, Object?>;
    } catch (_) {
      _log.add('unreadable line from bridge: $line');
      return;
    }
    final id = msg['id'];
    final c = id is int ? _pending.remove(id) : null;
    if (c == null) {
      _log.add('response with no request: $line');
      return;
    }
    if (msg['ok'] == true) {
      c.complete(msg['result']);
    } else {
      c.completeError(BridgeException(msg['error'] as String? ?? 'Unknown error from the iTunes helper.'));
    }
  }

  /// Sends one command and waits for its answer.
  Future<Object?> call(String cmd, [Map<String, Object?>? args, Duration timeout = const Duration(minutes: 2)]) async {
    final p = await _ensureStarted();
    final id = _nextId++;
    final c = Completer<Object?>();
    _pending[id] = c;
    p.stdin.add(utf8.encode('${jsonEncode({'id': id, 'cmd': cmd, 'args': args ?? const {}})}\n'));
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw BridgeException('iTunes did not answer in time ("$cmd"). It may be showing a dialog.');
    });
  }

  // Typed helpers -------------------------------------------------------

  Future<Map<String, Object?>> connect() async => (await call('connect')) as Map<String, Object?>;

  Future<Map<String, Object?>> status() async => (await call('status')) as Map<String, Object?>;

  /// Changes fields on one track through iTunes; returns the track as iTunes now has it.
  Future<Map<String, Object?>> setTrack(String id, Map<String, Object?> fields) async =>
      (await call('set_track', {'id': id, 'fields': fields})) as Map<String, Object?>;

  Future<Map<String, Object?>> getTrack(String id) async =>
      (await call('get_track', {'id': id})) as Map<String, Object?>;

  /// Releases iTunes and stops the helper. Safe to call when not running.
  Future<void> shutdown() async {
    final p = _process;
    if (p == null) return;
    try {
      await call('quit', null, const Duration(seconds: 5));
      await p.exitCode.timeout(const Duration(seconds: 3));
    } catch (_) {
      p.kill();
    }
    _process = null;
  }
}
