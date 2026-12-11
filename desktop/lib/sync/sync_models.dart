// Paired phones and sync settings, stored in %APPDATA%\MusicSync\sync.json.
// The protocol is described in docs/sync-protocol.md.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

final _rng = Random.secure();

String randomToken([int bytes = 24]) =>
    base64Url.encode(List.generate(bytes, (_) => _rng.nextInt(256))).replaceAll('=', '');

String randomCode() => (_rng.nextInt(900000) + 100000).toString();

class SyncDevice {
  SyncDevice({
    required this.id,
    required this.name,
    required this.token,
    this.model,
    this.phoneId,
    List<String>? playlistIds,
    this.twoWayStats = true,
    this.deleteRemoved = true,
    this.writeM3u = true,
    this.autoSync = true,
    this.scheduleHours = 0,
    this.pairedAt,
    this.lastSeen,
    this.lastSync,
    this.lastResult,
    this.lastAddress,
    this.songsOnPhone,
    this.freeBytes,
    this.totalBytes,
    List<String>? appliedBatches,
    this.openBatchId,
    List<String>? openBatchDone,
  })  : playlistIds = playlistIds ?? [],
        appliedBatches = appliedBatches ?? [],
        openBatchDone = openBatchDone ?? [];

  final String id;
  String name;
  String? model;
  final String token;

  /// Android's id for this app on that phone (kept across reinstalls), so
  /// pairing the same phone again reuses this entry.
  String? phoneId;

  /// Playlists (or folders) to put on the phone. The library's master
  /// playlist id means the whole library.
  List<String> playlistIds;

  /// Add the phone's plays, skips and ratings to iTunes.
  bool twoWayStats;

  /// Delete songs from the phone that are no longer selected.
  bool deleteRemoved;

  /// Write .m3u files for the selected playlists.
  bool writeM3u;

  /// The phone syncs by itself whenever it finds this PC (Wi-Fi or USB).
  bool autoSync;

  /// The phone syncs every N hours when it can reach the PC; 0 = off.
  int scheduleHours;

  DateTime? pairedAt, lastSeen, lastSync;
  String? lastResult, lastAddress;
  int? songsOnPhone, freeBytes, totalBytes;

  /// Stats uploads already applied (newest last), so a retry isn't counted twice.
  List<String> appliedBatches;

  /// An upload that was interrupted part way: the songs already applied.
  String? openBatchId;
  List<String> openBatchDone;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'model': model,
        'phoneId': phoneId,
        'token': token,
        'playlistIds': playlistIds,
        'twoWayStats': twoWayStats,
        'deleteRemoved': deleteRemoved,
        'writeM3u': writeM3u,
        'autoSync': autoSync,
        'scheduleHours': scheduleHours,
        'pairedAt': pairedAt?.toUtc().toIso8601String(),
        'lastSeen': lastSeen?.toUtc().toIso8601String(),
        'lastSync': lastSync?.toUtc().toIso8601String(),
        'lastResult': lastResult,
        'lastAddress': lastAddress,
        'songsOnPhone': songsOnPhone,
        'freeBytes': freeBytes,
        'totalBytes': totalBytes,
        'appliedBatches': appliedBatches,
        'openBatchId': openBatchId,
        'openBatchDone': openBatchDone,
      };

  factory SyncDevice.fromJson(Map<String, Object?> j) {
    DateTime? date(Object? v) => v is String ? DateTime.tryParse(v) : null;
    List<String> strings(Object? v) => v is List ? [for (final e in v) if (e is String) e] : [];
    return SyncDevice(
      id: j['id'] as String,
      name: j['name'] as String? ?? 'Phone',
      token: j['token'] as String,
      model: j['model'] as String?,
      phoneId: j['phoneId'] as String?,
      playlistIds: strings(j['playlistIds']),
      twoWayStats: j['twoWayStats'] as bool? ?? true,
      deleteRemoved: j['deleteRemoved'] as bool? ?? true,
      writeM3u: j['writeM3u'] as bool? ?? true,
      autoSync: j['autoSync'] as bool? ?? true,
      scheduleHours: j['scheduleHours'] as int? ?? 0,
      pairedAt: date(j['pairedAt']),
      lastSeen: date(j['lastSeen']),
      lastSync: date(j['lastSync']),
      lastResult: j['lastResult'] as String?,
      lastAddress: j['lastAddress'] as String?,
      songsOnPhone: j['songsOnPhone'] as int?,
      freeBytes: j['freeBytes'] as int?,
      totalBytes: j['totalBytes'] as int?,
      appliedBatches: strings(j['appliedBatches']),
      openBatchId: j['openBatchId'] as String?,
      openBatchDone: strings(j['openBatchDone']),
    );
  }

  Map<String, Object?> options() => {
        'twoWayStats': twoWayStats,
        'deleteRemoved': deleteRemoved,
        'writeM3u': writeM3u,
        'autoSync': autoSync,
        'scheduleHours': scheduleHours,
      };
}

class SyncConfig {
  SyncConfig({this.enabled = true, this.wifi = false, this.port = 47800, String? pcId, List<SyncDevice>? devices})
      : pcId = pcId ?? randomToken(9),
        devices = devices ?? [];

  /// Run the sync server at all (USB needs it too).
  bool enabled;

  /// Listen on the network, not just on this PC. USB-only sync works without
  /// it, and then Windows never asks about the firewall.
  bool wifi;
  int port;

  /// Lets a phone tell this PC apart from others on the same network.
  final String pcId;
  final List<SyncDevice> devices;

  static File defaultFile() => File('${Platform.environment['APPDATA']}\\MusicSync\\sync.json');

  static SyncConfig load([File? file]) {
    final f = file ?? defaultFile();
    try {
      if (!f.existsSync()) return SyncConfig();
      final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      return SyncConfig(
        enabled: j['enabled'] as bool? ?? true,
        wifi: j['wifi'] as bool? ?? false,
        port: j['port'] as int? ?? 47800,
        pcId: j['pcId'] as String?,
        devices: [
          for (final d in (j['devices'] as List? ?? const []))
            if (d is Map<String, Object?>) SyncDevice.fromJson(d),
        ],
      );
    } catch (_) {
      return SyncConfig();
    }
  }

  void save([File? file]) {
    final f = file ?? defaultFile();
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'enabled': enabled,
      'wifi': wifi,
      'port': port,
      'pcId': pcId,
      'devices': [for (final d in devices) d.toJson()],
    }));
    tmp.renameSync(f.path);
  }

  SyncDevice? byToken(String? token) {
    if (token == null || token.isEmpty) return null;
    for (final d in devices) {
      if (_same(d.token, token)) return d;
    }
    return null;
  }

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
