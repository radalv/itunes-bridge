import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/bridge.dart';
import 'package:music_sync/library_controller.dart';
import 'package:music_sync/models.dart';

/// Behaves like iTunes 10.7 on the user's PC (measured 2026-12-03):
/// reads come back an hour ahead of the real time all year, and the date
/// setter stores an hour early from about April to October.
class FakeItunes extends ItunesBridge {
  final truth = <String, DateTime>{};
  int writes = 0;

  static bool _summer(DateTime d) => d.month >= 4 && d.month <= 10;
  String _read(DateTime t) => t.add(const Duration(hours: 1)).toIso8601String();

  @override
  bool get isRunning => true;

  @override
  Future<Object?> call(String cmd, [Map<String, Object?>? args, Duration timeout = const Duration(minutes: 2)]) async {
    switch (cmd) {
      case 'connect':
        return <String, Object?>{'version': '10.7'};
      case 'get_tracks':
        return [
          for (final id in (args!['ids'] as List).cast<String>())
            <String, Object?>{'id': id, 'playedDate': _read(truth[id]!)},
        ];
      case 'set_track':
        writes++;
        final id = args!['id'] as String;
        final w = DateTime.parse((args['fields'] as Map)['playedDate'] as String);
        truth[id] = _summer(w) ? w.subtract(const Duration(hours: 1)) : w;
        return <String, Object?>{'id': id, 'playedDate': _read(truth[id]!)};
    }
    throw UnimplementedError(cmd);
  }
}

void main() {
  test('dates written to iTunes land on the intended time in every season', () async {
    final tmp = Directory.systemTemp.createTempSync('dates_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    LibraryController.overridesFileForTests = File('${tmp.path}\\pending.json');

    final itunes = FakeItunes();
    final tracks = [
      for (var i = 0; i < 4; i++) Track(id: 'T$i', xmlId: i, playDate: DateTime.utc(2025, 3 + i * 3, 1, 10)),
    ];
    for (final t in tracks) {
      itunes.truth[t.id] = t.playDate!;
    }
    final c = LibraryController(bridge: itunes)..library = Library(tracks: tracks, playlists: []);

    for (final want in [
      DateTime.utc(2026, 7, 10, 12), // summer: needs the extra hour
      DateTime.utc(2026, 12, 3, 4, 13, 42), // winter right after: must drop it again
      DateTime.utc(2026, 12, 3, 5),
      DateTime.utc(2026, 1, 15, 23, 30),
      DateTime.utc(2026, 8, 1),
    ]) {
      await c.updateTrack('T0', {'playedDate': want.toIso8601String()});
      expect(itunes.truth['T0'], want, reason: 'stored date for $want');
      expect(c.library!.byId['T0']!.playDate, want, reason: 'shown date for $want');
    }
    expect(c.comClockSkew, const Duration(hours: 1));
  });
}
