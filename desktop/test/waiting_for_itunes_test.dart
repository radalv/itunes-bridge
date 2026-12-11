import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/bridge.dart';
import 'package:music_sync/library_controller.dart';
import 'package:music_sync/models.dart';

/// Counts what reaches iTunes.
class CountingItunes extends ItunesBridge {
  final writes = <String, Map<String, Object?>>{};
  int connects = 0;

  @override
  bool get isRunning => true;

  @override
  Future<Object?> call(String cmd, [Map<String, Object?>? args, Duration timeout = const Duration(minutes: 2)]) async {
    switch (cmd) {
      case 'connect':
        connects++;
        return <String, Object?>{'version': '10.7'};
      case 'disconnect':
        return null;
      case 'get_tracks':
        return const [];
      case 'set_track':
        final id = args!['id'] as String;
        final fields = Map<String, Object?>.from(args['fields'] as Map);
        writes[id] = fields;
        return <String, Object?>{'id': id, ...fields};
    }
    throw UnimplementedError(cmd);
  }
}

void main() {
  test('changes wait while iTunes is closed and are saved when it opens', () async {
    final tmp = Directory.systemTemp.createTempSync('waiting_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    LibraryController.overridesFileForTests = File('${tmp.path}/pending.json');
    LibraryController.queueFileForTests = File('${tmp.path}/waiting.json');

    final itunes = CountingItunes();
    final c = LibraryController(bridge: itunes)
      ..library = Library(tracks: [Track(id: 'A', xmlId: 1, playCount: 3)], playlists: []);
    var opened = 0;
    c.itunesOpenedListeners.add(() => opened++);

    c.setItunesOpen(false);
    await c.updateTrackWhenOpen('A', {'playedCount': 5, 'rating': 80});
    expect(itunes.connects, 0, reason: 'iTunes must not be started');
    expect(itunes.writes, isEmpty);
    expect(c.queuedCount, 1);
    expect(c.library!.byId['A']!.playCount, 5, reason: 'shown at once');
    expect(LibraryController.queueFileForTests!.existsSync(), isTrue, reason: 'kept on disk');

    c.setItunesOpen(true);
    expect(opened, 1);
    expect(await c.flushQueued(), 1);
    expect(itunes.writes['A'], {'playedCount': 5, 'rating': 80});
    expect(c.queuedCount, 0);
    expect(LibraryController.queueFileForTests!.existsSync(), isFalse);
    await c.shutdown();
  });
}
