// The PC side of phone sync: an HTTP server the phone pulls from (Wi-Fi, or
// USB through adb reverse), pairing, discovery on the local network, and
// merging the phone's plays, skips and ratings into iTunes.
// Protocol: docs/sync-protocol.md.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../library_controller.dart';
import 'adb.dart';
import 'manifest.dart';
import 'sync_models.dart';

const protocolVersion = 1;
const discoveryPort = 47801;

class SyncLogEntry {
  SyncLogEntry(this.message, {this.error = false}) : at = DateTime.now();
  final DateTime at;
  final String message;
  final bool error;
}

/// A phone that has the events channel open right now.
class LiveSession {
  LiveSession(this.socket, this.address);
  final WebSocket socket;
  final String address;
  String? stage, current;
  int done = 0, total = 0;

  bool get viaUsb => address == '127.0.0.1' || address == '::1';
}

class SyncController extends ChangeNotifier {
  SyncController(this.lib, {SyncConfig? config, File? configFile, this.useAdb = true})
      : config = config ?? SyncConfig.load(configFile),
        _configFile = configFile {
    adb.onChange = _notify;
    lib.itunesOpenedListeners.add(_saveWaitingStats);
  }

  /// iTunes just opened: write the plays and ratings that waited for it.
  Future<void> _saveWaitingStats() async {
    if (lib.queuedCount == 0) return;
    final done = await _statsQueue.then((_) => lib.flushQueued());
    if (done > 0) _log('iTunes opened: saved the waiting plays and ratings of $done song${done == 1 ? '' : 's'}');
    if (lib.queuedCount > 0) {
      _log('${lib.queuedCount} songs still wait for iTunes', error: true);
    }
  }

  final LibraryController lib;
  final SyncConfig config;
  final File? _configFile;
  final adb = AdbWatcher();

  /// Off in tests, which must not start the adb server.
  final bool useAdb;

  HttpServer? _server;
  RawDatagramSocket? _udp;
  String? serverError;
  bool get running => _server != null;
  int? get boundPort => _server?.port;

  String? pairingCode;
  DateTime? pairingUntil;
  int _badCodes = 0;
  Timer? _pairingTimer;

  /// Set when a phone pairs, so the pairing dialog can close itself.
  String? lastPairedId;

  final sessions = <String, LiveSession>{};
  final log = <SyncLogEntry>[];

  /// deviceId -> trackId -> file on the PC, from the last manifest sent.
  final _served = <String, Map<String, String>>{};
  Future<void> _statsQueue = Future.value();

  /// deviceId -> its smart playlists' songs just before its plays were saved.
  final _beforeStats = <String, Map<String, Set<String>>>{};
  final _recheckAfterSync = <String>{};
  final _recheckTimers = <String, Timer>{};

  /// How long to give iTunes to update smart playlists after new plays.
  /// Shorter in tests.
  Duration smartPoll = const Duration(seconds: 1);
  Duration smartWait = const Duration(seconds: 15);
  Duration smartRecheck = const Duration(minutes: 1);
  bool _disposed = false;

  String get pcName => Platform.localHostname;

  // Server ---------------------------------------------------------------

  Future<void> start() async {
    if (config.enabled) await _startServer();
  }

  Future<void> _startServer() async {
    await _stopServer();
    serverError = null;
    try {
      final address = config.wifi ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4;
      final server = await HttpServer.bind(address, config.port);
      server.idleTimeout = const Duration(seconds: 30);
      _server = server;
      server.listen(_handle, onError: (Object e) => _log('Server error: $e', error: true));
      _log('Sync server on port ${config.port} (${config.wifi ? 'Wi-Fi and USB' : 'USB only'})');
      if (config.wifi) await _startDiscovery();
      if (useAdb) adb.start(config.port);
    } on SocketException catch (e) {
      serverError = e.osError?.errorCode == 10048
          ? 'Port ${config.port} is already in use by another program.'
          : 'Could not start the sync server: ${e.message}';
      _log(serverError!, error: true);
    }
    _notify();
  }

  Future<void> _stopServer() async {
    adb.stop();
    for (final t in _recheckTimers.values) {
      t.cancel();
    }
    _recheckTimers.clear();
    _udp?.close();
    _udp = null;
    // Closing one takes it out of sessions, so go through a copy.
    final open = sessions.values.toList();
    sessions.clear();
    for (final s in open) {
      await s.socket.close();
    }
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _startDiscovery() async {
    try {
      final udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort);
      _udp = udp;
      udp.listen((event) {
        if (event != RawSocketEvent.read) return;
        final d = udp.receive();
        if (d == null || utf8.decode(d.data, allowMalformed: true).trim() != 'MUSICSYNC?') return;
        udp.send(utf8.encode(jsonEncode(_hello())), d.address, d.port);
      });
    } on SocketException catch (e) {
      _log('Phones can\'t find this PC automatically (port $discoveryPort busy: ${e.message}). '
          'They can still connect by address.', error: true);
    }
  }

  Future<void> setEnabled(bool on) async {
    config.enabled = on;
    _save();
    if (on) {
      await _startServer();
    } else {
      await _stopServer();
      _log('Sync server stopped');
      _notify();
    }
  }

  Future<void> setWifi(bool on) async {
    config.wifi = on;
    _save();
    if (config.enabled) await _startServer();
  }

  // Pairing --------------------------------------------------------------

  void startPairing() {
    pairingCode = randomCode();
    pairingUntil = DateTime.now().add(const Duration(minutes: 5));
    _badCodes = 0;
    lastPairedId = null;
    _pairingTimer?.cancel();
    _pairingTimer = Timer(const Duration(minutes: 5), stopPairing);
    _notify();
  }

  void stopPairing() {
    _pairingTimer?.cancel();
    pairingCode = null;
    pairingUntil = null;
    _notify();
  }

  bool get pairingOpen => pairingCode != null && DateTime.now().isBefore(pairingUntil!);

  // Devices --------------------------------------------------------------

  void updateDevice(SyncDevice d, void Function(SyncDevice d) change) {
    change(d);
    _save();
    _notify();
  }

  Future<void> forgetDevice(SyncDevice d) async {
    await sessions.remove(d.id)?.socket.close();
    config.devices.remove(d);
    _served.remove(d.id);
    _save();
    _log('Forgot ${d.name}. It has to be paired again to sync.');
    _notify();
  }

  /// Asks a connected phone to sync now. False when it isn't connected.
  bool requestSync(SyncDevice d) {
    final s = sessions[d.id];
    if (s == null) return false;
    s.socket.add(jsonEncode({'type': 'syncRequest'}));
    _log('Asked ${d.name} to sync');
    return true;
  }

  /// The manifest for a phone's current selection, with files checked on disk.
  Future<Manifest?> manifestFor(SyncDevice d) async {
    final library = lib.library;
    if (library == null) return null;
    return statManifest(buildManifest(library, d.playlistIds));
  }

  // Smart playlists after new plays ----------------------------------------
  // iTunes updates smart playlists a moment after plays are saved. A phone
  // asks for its songs right after sending plays, so it has to wait for that.

  /// The phone's smart playlists read from iTunes; null when there are none
  /// or iTunes is closed.
  Future<Map<String, Set<String>>?> _smartSongs(SyncDevice d) async {
    List<String> smartIds() => [
          for (final p in expandPlaylists(lib.library!, d.playlistIds))
            if (p.isSmart) p.id,
        ];
    if (lib.library == null || smartIds().isEmpty) return null;
    final ids = smartIds();
    if (await lib.refreshSmartPlaylists(ids) < ids.length) return null;
    return {for (final id in ids) id: {...?lib.library!.playlistById[id]?.trackIds}};
  }

  static bool _sameSongs(Map<String, Set<String>> a, Map<String, Set<String>> b) =>
      a.length == b.length && a.keys.every((k) => setEquals(a[k], b[k]));

  /// Returns once the playlists changed and stopped changing, or after
  /// [smartWait] (the plays may not matter to these playlists).
  Future<void> _waitForSmartPlaylists(SyncDevice d, Map<String, Set<String>> before) async {
    final clock = Stopwatch()..start();
    Map<String, Set<String>>? last;
    var same = 0;
    while (true) {
      final now = await _smartSongs(d);
      if (now == null || _disposed) return;
      same = last != null && _sameSongs(now, last) ? same + 1 : 0;
      last = now;
      if (same >= 2 && !_sameSongs(now, before)) return;
      if (clock.elapsed >= smartWait) return;
      await Future<void>.delayed(smartPoll);
    }
  }

  /// In case iTunes took longer than that: look once more after the sync, and
  /// have the phone sync again if its songs are different now.
  Future<void> _checkAgain(SyncDevice d) async {
    if (_disposed || !d.autoSync || !config.devices.contains(d)) return;
    final served = _served[d.id];
    if (served == null || await _smartSongs(d) == null) return;
    final m = await manifestFor(d);
    if (m == null || _disposed || setEquals({for (final e in m.entries) e.track.id}, served.keys.toSet())) return;
    _log('iTunes changed the songs for ${d.name} after its sync');
    requestSync(d);
  }

  // Requests -------------------------------------------------------------

  Map<String, Object?> _hello() => {
        'app': 'MusicSync',
        'version': protocolVersion,
        'pcId': config.pcId,
        'name': pcName,
        'port': config.port,
        'pairing': pairingOpen,
      };

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    try {
      final seg = req.uri.pathSegments;
      if (seg.length < 3 || seg[0] != 'api' || seg[1] != 'v1') return await _json(res, 404, {'error': 'not found'});
      final route = seg[2];
      if (route == 'hello' && req.method == 'GET') return await _json(res, 200, _hello());
      if (route == 'pair' && req.method == 'POST') return await _pair(req);

      final device = config.byToken(_token(req));
      if (device == null) return await _json(res, 401, {'error': 'not paired'});
      device.lastSeen = DateTime.now();
      device.lastAddress = req.connectionInfo?.remoteAddress.address;

      switch ((req.method, route)) {
        case ('GET', 'manifest'):
          return await _manifest(req, device);
        case ('GET' || 'HEAD', 'file') when seg.length == 4:
          return await _file(req, device, seg[3]);
        case ('POST', 'stats'):
          return await _stats(req, device);
        case ('POST', 'report'):
          return await _report(req, device);
        case ('GET', 'events'):
          return await _events(req, device);
      }
      return await _json(res, 404, {'error': 'not found'});
    } catch (e) {
      _log('Request ${req.uri.path} failed: $e', error: true);
      try {
        await _json(res, 500, {'error': '$e'});
      } catch (_) {}
    }
  }

  static String? _token(HttpRequest req) {
    final h = req.headers.value(HttpHeaders.authorizationHeader);
    if (h != null && h.startsWith('Bearer ')) return h.substring(7).trim();
    return req.uri.queryParameters['token'];
  }

  Future<void> _json(HttpResponse res, int status, Object? body, {bool gzipIt = false}) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    final bytes = utf8.encode(jsonEncode(body));
    if (gzipIt) {
      res.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      res.add(gzip.encode(bytes));
    } else {
      res.add(bytes);
    }
    await res.close();
  }

  static Future<Object?> _body(HttpRequest req, {int max = 20 << 20}) async {
    final b = BytesBuilder(copy: false);
    await for (final chunk in req) {
      b.add(chunk);
      if (b.length > max) throw const FormatException('request too large');
    }
    return b.isEmpty ? null : jsonDecode(utf8.decode(b.takeBytes()));
  }

  Future<void> _pair(HttpRequest req) async {
    final body = await _body(req, max: 64 << 10);
    final j = body is Map ? body : const {};
    if (!pairingOpen) return _json(req.response, 403, {'error': 'Pairing is not open on the PC'});
    if (j['code'] != pairingCode) {
      if (++_badCodes >= 5) {
        stopPairing();
        _log('Pairing closed after 5 wrong codes', error: true);
      }
      return _json(req.response, 403, {'error': 'Wrong code'});
    }
    var name = (j['name'] is String && (j['name'] as String).trim().isNotEmpty) ? (j['name'] as String).trim() : 'Phone';
    if (name.length > 60) name = name.substring(0, 60);
    final model = j['model'] is String ? j['model'] as String : null;
    final phoneId = j['phoneId'] is String && (j['phoneId'] as String).isNotEmpty ? j['phoneId'] as String : null;
    // The same phone pairing again (Pair Again, or the app reinstalled):
    // it shows its current pairing, or Android's id for the app on it.
    final existing = config.devices
        .where((d) =>
            (j['deviceId'] is String && d.id == j['deviceId'] && d.token == j['token']) ||
            (phoneId != null && d.phoneId == phoneId))
        .firstOrNull;
    final SyncDevice device;
    if (existing != null) {
      device = existing
        ..name = name
        ..model = model ?? existing.model
        ..phoneId = phoneId ?? existing.phoneId
        ..lastSeen = DateTime.now()
        ..lastAddress = req.connectionInfo?.remoteAddress.address;
    } else {
      device = SyncDevice(
        id: randomToken(9),
        name: name,
        model: model,
        phoneId: phoneId,
        token: randomToken(),
        pairedAt: DateTime.now(),
        lastSeen: DateTime.now(),
        lastAddress: req.connectionInfo?.remoteAddress.address,
      );
      config.devices.add(device);
    }
    _save();
    lastPairedId = device.id;
    stopPairing();
    _log(existing != null
        ? 'Paired ${device.name} again; it keeps its playlists and settings.'
        : 'Paired ${device.name}. Choose what to put on it below.');
    return _json(req.response, 200, {'deviceId': device.id, 'token': device.token, 'pcId': config.pcId, 'pcName': pcName});
  }

  Future<void> _manifest(HttpRequest req, SyncDevice device) async {
    // The phone has just sent its ratings and plays; smart playlists in
    // iTunes already reflect them, but its XML may not for minutes.
    final library = lib.library;
    if (library != null) {
      final n = await lib.refreshSmartPlaylists(expandPlaylists(library, device.playlistIds).map((p) => p.id));
      if (n > 0) _log('Read $n smart playlist${n == 1 ? '' : 's'} for ${device.name} from iTunes (up to the minute)');
    }
    final before = _beforeStats.remove(device.id);
    if (before != null) {
      await _waitForSmartPlaylists(device, before);
      _recheckAfterSync.add(device.id); // started when the phone reports it's done
    }
    final m = await manifestFor(device);
    if (m == null) return _json(req.response, 503, {'error': 'The iTunes library is still loading'});
    _served[device.id] = {for (final e in m.entries) e.track.id: e.source};
    final acceptsGzip = (req.headers.value(HttpHeaders.acceptEncodingHeader) ?? '').contains('gzip');
    _log('${device.name} asked what to sync: ${m.entries.length} songs, ${m.playlists.length} playlists'
        '${m.skippedCount > 0 ? ' (${m.skippedCount} left out)' : ''}');
    _notify();
    return _json(
      req.response,
      200,
      m.toJson(header: {
        'version': protocolVersion,
        'pcId': config.pcId,
        'pcName': pcName,
        'generatedAt': DateTime.now().toUtc().toIso8601String(),
        'options': device.options(),
      }),
      gzipIt: acceptsGzip,
    );
  }

  Future<void> _file(HttpRequest req, SyncDevice device, String trackId) async {
    final res = req.response;
    var served = _served[device.id];
    if (served == null) {
      final m = await manifestFor(device);
      served = _served[device.id] = {for (final e in m?.entries ?? const <ManifestEntry>[]) e.track.id: e.source};
    }
    final path = served[trackId.toUpperCase()];
    if (path == null) return _json(res, 404, {'error': 'not one of this phone\'s songs'});
    final file = File(path);
    if (!await file.exists()) return _json(res, 404, {'error': 'file missing on the PC'});

    final len = await file.length();
    var start = 0, end = len - 1;
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null) {
      final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(range.trim());
      if (m != null) {
        start = int.parse(m[1]!);
        if (m[2]!.isNotEmpty) end = int.parse(m[2]!).clamp(0, len - 1);
        if (start > end || start >= len) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
          return res.close();
        }
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$len');
      }
    }
    res.headers.contentType = ContentType.binary;
    res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    res.contentLength = len == 0 ? 0 : end - start + 1;
    if (req.method == 'HEAD' || len == 0) return res.close();
    await res.addStream(file.openRead(start, end + 1));
    await res.close();
  }

  Future<void> _stats(HttpRequest req, SyncDevice device) async {
    final body = await _body(req);
    final j = body is Map ? body : const {};
    final batchId = j['batchId'];
    final raw = j['changes'];
    if (batchId is! String || batchId.isEmpty || raw is! List) {
      return _json(req.response, 400, {'error': 'batchId and changes are required'});
    }
    if (!device.twoWayStats) return _json(req.response, 200, {'applied': 0, 'ignored': true});
    if (device.appliedBatches.contains(batchId)) return _json(req.response, 200, {'applied': 0, 'duplicate': true});

    // One upload at a time, so two phones can't interleave writes to the same song.
    final done = Completer<void>();
    final previous = _statsQueue;
    _statsQueue = done.future;
    await previous;
    try {
      final result = await _applyStats(device, batchId, [for (final c in raw) ?PhoneStat.fromJson(c)]);
      return await _json(req.response, result.$1, result.$2);
    } finally {
      done.complete();
    }
  }

  Future<(int, Map<String, Object?>)> _applyStats(SyncDevice device, String batchId, List<PhoneStat> changes) async {
    final library = lib.library;
    if (library == null) return (503, <String, Object?>{'error': 'The iTunes library is still loading'});
    if (device.openBatchId != batchId) {
      device.openBatchId = batchId;
      device.openBatchDone = [];
    }
    if (changes.isNotEmpty && !_beforeStats.containsKey(device.id)) {
      final before = await _smartSongs(device);
      if (before != null) _beforeStats[device.id] = before;
    }
    final already = device.openBatchDone.toSet();
    final unknown = <String>[];
    var applied = 0, plays = 0, skips = 0, ratings = 0;
    for (final c in changes) {
      if (already.contains(c.id)) continue;
      final t = library.byId[c.id];
      if (t == null) {
        unknown.add(c.id);
        continue;
      }
      final fields = mergePhoneStat(t, c);
      if (fields != null) {
        try {
          await lib.updateTrackWhenOpen(c.id, fields);
        } catch (e) {
          _save(); // keeps the songs done so far, so a retry doesn't add them twice
          _log('Could not save ${device.name}\'s plays to iTunes: $e', error: true);
          return (503, <String, Object?>{'error': 'iTunes could not be reached: $e'});
        }
        applied++;
        plays += c.plays;
        skips += c.skips;
        if (fields.containsKey('rating')) ratings++;
      }
      device.openBatchDone.add(c.id);
      if (device.openBatchDone.length % 25 == 0) _save();
    }
    device.appliedBatches.add(batchId);
    if (device.appliedBatches.length > 50) device.appliedBatches.removeAt(0);
    device.openBatchId = null;
    device.openBatchDone = [];
    _save();
    if (changes.isNotEmpty) {
      final waiting = lib.itunesOpen == false;
      _log('From ${device.name}: $plays play${plays == 1 ? '' : 's'}, $skips skip${skips == 1 ? '' : 's'}, '
          '$ratings rating${ratings == 1 ? '' : 's'} '
          '${waiting ? 'kept until iTunes opens' : 'added to iTunes'} ($applied songs)'
          '${unknown.isEmpty ? '' : '; ${unknown.length} songs no longer in iTunes'}');
    }
    return (200, <String, Object?>{'applied': applied, 'unknown': unknown});
  }

  Future<void> _report(HttpRequest req, SyncDevice device) async {
    final body = await _body(req, max: 64 << 10);
    final j = body is Map ? body : const {};
    int? n(Object? v) => v is int ? v : null;
    device
      ..lastSync = DateTime.now()
      ..lastResult = j['result'] == 'ok' ? 'ok' : 'error: ${j['message'] ?? 'unknown'}'
      ..songsOnPhone = n(j['songsOnPhone']) ?? device.songsOnPhone
      ..freeBytes = n(j['freeBytes']) ?? device.freeBytes
      ..totalBytes = n(j['totalBytes']) ?? device.totalBytes;
    _save();
    final s = sessions[device.id];
    if (s != null) s.stage = null;
    if (j['result'] == 'ok' && _recheckAfterSync.remove(device.id)) {
      _recheckTimers[device.id]?.cancel();
      _recheckTimers[device.id] = Timer(smartRecheck, () => unawaited(_checkAgain(device)));
    }
    _log(j['result'] == 'ok' ? '${device.name} finished syncing' : '${device.name}: sync failed (${j['message']})',
        error: j['result'] != 'ok');
    return _json(req.response, 200, {'ok': true});
  }

  Future<void> _events(HttpRequest req, SyncDevice device) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) return _json(req.response, 400, {'error': 'WebSocket expected'});
    final ws = await WebSocketTransformer.upgrade(req);
    ws.pingInterval = const Duration(seconds: 20);
    await sessions[device.id]?.socket.close();
    final session = LiveSession(ws, req.connectionInfo?.remoteAddress.address ?? '');
    sessions[device.id] = session;
    _save();
    _notify();
    ws.listen((msg) {
      if (msg is! String) return;
      try {
        final j = jsonDecode(msg);
        if (j is Map && j['type'] == 'progress') {
          session
            // "done" is the phone's last word; the sync is over, so no bar.
            ..stage = j['stage'] == 'done' ? null : j['stage'] as String?
            ..done = j['done'] as int? ?? 0
            ..total = j['total'] as int? ?? 0
            ..current = j['current'] as String?;
          _notify();
        }
      } catch (_) {}
    }, onDone: () {
      if (identical(sessions[device.id], session)) sessions.remove(device.id);
      _notify();
    }, onError: (_) {});
  }

  // Helpers --------------------------------------------------------------

  void _save() {
    try {
      config.save(_configFile);
    } catch (e) {
      debugPrint('Saving sync settings failed: $e');
    }
  }

  void _log(String message, {bool error = false}) {
    log.insert(0, SyncLogEntry(message, error: error));
    if (log.length > 200) log.removeLast();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> shutdown() => _stopServer();

  @override
  void dispose() {
    _disposed = true;
    lib.itunesOpenedListeners.remove(_saveWaitingStats);
    _pairingTimer?.cancel();
    unawaited(_stopServer());
    super.dispose();
  }
}
