// USB sync: watches for Android phones through the adb server and runs
// "adb reverse tcp:PORT tcp:PORT" for each, so the phone reaches the sync
// server at 127.0.0.1 over the cable.
//
// It speaks the adb server's socket protocol (port 5037) instead of starting
// adb.exe over and over: console programs started from a window app flash a
// console window on Windows. adb.exe is only started (detached, no window)
// when the adb server isn't running yet.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class AdbException implements Exception {
  AdbException(this.message);
  final String message;
  @override
  String toString() => message;
}

class UsbPhone {
  UsbPhone(this.serial, this.state, this.model);
  final String serial;

  /// "device" when ready; "unauthorized" until the user allows USB debugging.
  final String state;
  final String? model;
  bool reversed = false;
  String? error;

  String get label => model?.replaceAll('_', ' ') ?? serial;
}

enum AdbStatus { off, notInstalled, starting, watching, error }

class AdbWatcher {
  AdbWatcher({this.onChange});
  void Function()? onChange;

  AdbStatus status = AdbStatus.off;
  String? error;
  String? adbPath;
  final phones = <String, UsbPhone>{};

  int _port = 47800;
  bool _running = false;
  bool _triedStart = false;
  _AdbConn? _conn;

  /// Where adb.exe is: PATH, ANDROID_HOME / ANDROID_SDK_ROOT, or the default SDK folder.
  static String? locate() {
    final env = Platform.environment;
    final dirs = <String>[
      ...(env['PATH'] ?? '').split(';').where((d) => d.trim().isNotEmpty),
      for (final k in ['ANDROID_HOME', 'ANDROID_SDK_ROOT'])
        if (env[k] != null) '${env[k]}\\platform-tools',
      if (env['LOCALAPPDATA'] != null) '${env['LOCALAPPDATA']}\\Android\\Sdk\\platform-tools',
    ];
    for (final d in dirs) {
      final f = File('${d.trim().replaceAll('"', '')}\\adb.exe');
      if (f.existsSync()) return f.path;
    }
    return null;
  }

  void start(int port) {
    _port = port;
    if (_running) return;
    _running = true;
    adbPath = locate();
    _loop();
  }

  void stop() {
    _running = false;
    _conn?.close();
    _conn = null;
    phones.clear();
    _set(AdbStatus.off);
  }

  void _set(AdbStatus s, [String? err]) {
    status = s;
    error = err;
    onChange?.call();
  }

  Future<void> _loop() async {
    while (_running) {
      try {
        final conn = await _AdbConn.open();
        _conn = conn;
        try {
          await _watch(conn);
        } finally {
          conn.close();
          _conn = null;
        }
      } on SocketException {
        // No adb server yet: start one (once), or report that adb is missing.
        if (adbPath == null) {
          _set(AdbStatus.notInstalled);
          return; // nothing to watch without adb; re-checked when sync restarts
        }
        if (!_triedStart) {
          _triedStart = true;
          _set(AdbStatus.starting);
          try {
            await Process.start(adbPath!, ['start-server'], mode: ProcessStartMode.detached);
          } catch (e) {
            _set(AdbStatus.error, 'Could not start adb: $e');
          }
          await Future<void>.delayed(const Duration(seconds: 3));
          continue;
        }
        _set(AdbStatus.error, 'The adb server is not running');
      } catch (e) {
        _set(AdbStatus.error, '$e');
      }
      if (!_running) break;
      phones.clear();
      await Future<void>.delayed(const Duration(seconds: 5));
      _triedStart = false;
    }
  }

  Future<void> _watch(_AdbConn conn) async {
    conn.send('host:track-devices-l');
    await conn.status();
    _set(AdbStatus.watching);
    while (_running) {
      final len = int.parse(await conn.readString(4), radix: 16);
      final text = len == 0 ? '' : await conn.readString(len);
      await _update(text);
    }
  }

  /// One line per device: "SERIAL  device usb:1-1 product:x model:Pixel_7 device:y transport_id:3"
  Future<void> _update(String listing) async {
    final seen = <String>{};
    for (final line in const LineSplitter().convert(listing)) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final serial = parts[0], state = parts[1];
      String? model;
      for (final p in parts.skip(2)) {
        if (p.startsWith('model:')) model = p.substring(6);
      }
      seen.add(serial);
      final old = phones[serial];
      if (old == null || old.state != state) phones[serial] = UsbPhone(serial, state, model);
    }
    phones.removeWhere((s, _) => !seen.contains(s));
    onChange?.call();

    for (final p in phones.values.where((p) => p.state == 'device' && !p.reversed && p.error == null).toList()) {
      try {
        await reverse(p.serial, _port);
        p.reversed = true;
      } catch (e) {
        p.error = 'Could not set up the USB connection: $e';
      }
      onChange?.call();
    }
  }

  /// Same as "adb -s SERIAL reverse tcp:PORT tcp:PORT".
  static Future<void> reverse(String serial, int port) async {
    final conn = await _AdbConn.open();
    try {
      conn.send('host:transport:$serial');
      await conn.status();
      conn.send('reverse:forward:tcp:$port;tcp:$port');
      await conn.status(); // the transport accepted the service
      await conn.status(); // the phone set up the reverse port
    } finally {
      conn.close();
    }
  }
}

/// One connection to the adb server: messages are a 4-digit hex length plus text.
class _AdbConn {
  _AdbConn(this._socket) {
    _sub = _socket.listen((d) {
      _buf.addAll(d);
      _wake();
    }, onDone: () {
      _closed = true;
      _wake();
    }, onError: (_) {
      _closed = true;
      _wake();
    });
  }

  static Future<_AdbConn> open() async =>
      _AdbConn(await Socket.connect(InternetAddress.loopbackIPv4, 5037, timeout: const Duration(seconds: 2)));

  final Socket _socket;
  late final StreamSubscription<List<int>> _sub;
  final _buf = <int>[];
  bool _closed = false;
  Completer<void>? _waiter;

  void _wake() {
    final w = _waiter;
    _waiter = null;
    w?.complete();
  }

  Future<List<int>> read(int n) async {
    while (_buf.length < n) {
      if (_closed) throw const SocketException('adb closed the connection');
      _waiter = Completer<void>();
      await _waiter!.future;
    }
    final out = _buf.sublist(0, n);
    _buf.removeRange(0, n);
    return out;
  }

  Future<String> readString(int n) async => utf8.decode(await read(n), allowMalformed: true);

  void send(String request) {
    final body = utf8.encode(request);
    _socket.add(ascii.encode(body.length.toRadixString(16).padLeft(4, '0')));
    _socket.add(body);
  }

  Future<void> status() async {
    final s = await readString(4);
    if (s == 'OKAY') return;
    if (s == 'FAIL') {
      final len = int.parse(await readString(4), radix: 16);
      throw AdbException(await readString(len));
    }
    throw AdbException('unexpected reply "$s"');
  }

  void close() {
    _sub.cancel();
    _socket.destroy();
  }
}
