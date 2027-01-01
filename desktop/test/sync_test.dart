import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/bridge.dart';
import 'package:music_sync/library_controller.dart';
import 'package:music_sync/models.dart';
import 'package:music_sync/sync/manifest.dart';
import 'package:music_sync/sync/sync_controller.dart';
import 'package:music_sync/sync/sync_models.dart';

const idA = '00000000000000AA', idB = '00000000000000BB', idC = '00000000000000CC', idD = '00000000000000DD';

Track track(String id, String loc, {String name = 'Song', int? n, int? disc, int size = 10, String? artist, String? album}) => Track(
      id: id,
      xmlId: 1,
      name: name,
      artist: artist ?? 'AC/DC',
      album: album ?? 'T.N.T.',
      trackNumber: n,
      discNumber: disc,
      location: loc,
      size: size,
      durationMs: 200000,
      playCount: 5,
      playDate: DateTime.utc(2026, 1, 1),
    );

Library makeLibrary(List<Track> tracks) => Library(tracks: tracks, playlists: [
      Playlist(id: 'MASTER', name: 'Library', isMaster: true, trackIds: [for (final t in tracks) t.id]),
      Playlist(id: 'FOLDER', name: 'Rock', isFolder: true),
      Playlist(id: 'P1', name: 'Best: of', parentId: 'FOLDER', trackIds: [idA, idB]),
      Playlist(id: 'P2', name: 'Best: of', isSmart: true, trackIds: [idC, idD]),
    ]);

/// Writes stats onto the in-memory track instead of going through iTunes.
class FakeLibrary extends LibraryController {
  FakeLibrary(Library lib) : super(bridge: ItunesBridge()) {
    library = lib;
  }
  final writes = <String>[];
  String? failOn;

  @override
  Future<void> updateTrack(String id, Map<String, Object?> fields) async {
    if (id == failOn) throw Exception('iTunes closed');
    writes.add(id);
    library!.byId[id]!.applyBridge(fields);
    readsUntilUpdate = updateAfterReads;
  }

  /// Like iTunes: the smart playlist P2 follows new plays only a bit later.
  int updateAfterReads = 0;
  int? readsUntilUpdate;
  List<String>? smartAfter;

  @override
  Future<int> refreshSmartPlaylists(Iterable<String> ids) async {
    if (readsUntilUpdate case final n? when smartAfter != null) {
      if (n == 0) library!.playlistById['P2']!.trackIds = smartAfter!;
      readsUntilUpdate = n - 1;
    }
    return ids.where((id) => library!.playlistById[id]!.isSmart).length;
  }
}

void main() {
  test('device paths are safe, stable and unique', () {
    expect(devicePathFor(track(idA, r'E:\x.mp3', name: 'Rocker', n: 3), 'mp3'), 'AC_DC/T.N.T/03 Rocker.mp3');
    expect(devicePathFor(track(idA, r'E:\x.mp3', name: 'Rocker', n: 3, disc: 2), 'mp3'), 'AC_DC/T.N.T/2-03 Rocker.mp3');
    expect(cleanName('...And Justice for All', 'x'), 'And Justice for All');
    expect(cleanName('  ', 'Unknown Album'), 'Unknown Album');

    final m = buildManifest(
      makeLibrary([
        track(idA, r'E:\a.mp3'),
        track(idB, r'E:\b.MP3'),
        track(idC, r'E:\c.m4p'),
        track(idD, r'E:\d.flac'),
      ]),
      ['FOLDER', 'P2'],
    );
    expect([for (final e in m.entries) e.path], ['AC_DC/T.N.T/Song.mp3', 'AC_DC/T.N.T/Song (2).mp3', 'AC_DC/T.N.T/Song.flac']);
    expect(m.skipped, {'unsupported type (.m4p)': 1});
    expect([for (final p in m.playlists) p.file], ['Best_ of.m3u', 'Best_ of (2).m3u']);
    expect(m.playlists[1].trackIds, [idD]); // the .m4p is left out of the playlist too
    expect(m.playlists[0].m3u(m.byId), '#EXTM3U\n#EXTINF:200,AC/DC - Song\nAC_DC/T.N.T/Song.mp3\n'
        '#EXTINF:200,AC/DC - Song\nAC_DC/T.N.T/Song (2).mp3\n');
  });

  test('iTunes sort names go to the phone, only where set', () {
    final t = Track.fromPlist({
      'Track ID': 1,
      'Persistent ID': idA,
      'Name': '100 Million Miles',
      'Sort Name': 'HUNDRED MILLION MILES',
      'Artist': 'THE KILLERS',
      'Sort Artist': 'KILLERS',
    });
    final json = ManifestEntry(t, r'E:\a.mp3', 'a.mp3', 1).toJson();
    expect((json['sortName'], json['sortArtist']), ('HUNDRED MILLION MILES', 'KILLERS'));
    expect(json.keys, isNot(contains('sortAlbum')));
  });

  test('phone stats: counts add up, newer dates win, phone rating wins', () {
    final t = track(idA, r'E:\a.mp3')..rating = 60;
    expect(
      mergePhoneStat(t, PhoneStat(idA, plays: 2, lastPlayed: DateTime.utc(2026, 2, 1), skips: 1, rating: 80)),
      {'playedCount': 7, 'playedDate': '2026-02-01T00:00:00.000Z', 'skippedCount': 1, 'rating': 80},
    );
    // An older play date doesn't move iTunes' date back; same rating is no change.
    expect(mergePhoneStat(t, PhoneStat(idA, lastPlayed: DateTime.utc(2025, 1, 1), rating: 60)), isNull);
    expect(PhoneStat.fromJson({'id': 'nothex', 'plays': 1}), isNull);
    expect(PhoneStat.fromJson({'id': idA, 'plays': -4, 'rating': 55})!.plays, 0);
    expect(PhoneStat.fromJson({'id': idA, 'rating': 55})!.rating, isNull);
  });

  group('server', () {
    late Directory tmp;
    late FakeLibrary lib;
    late SyncController sync;
    late HttpClient http;
    late String base;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('sync_test');
      final a = File('${tmp.path}\\a.mp3')..writeAsBytesSync(List.generate(1000, (i) => i % 256));
      final b = File('${tmp.path}\\b.mp3')..writeAsBytesSync([1, 2, 3]);
      lib = FakeLibrary(makeLibrary([track(idA, a.path, size: 1000), track(idB, b.path, size: 3)]));
      sync = SyncController(lib, config: SyncConfig(port: 0), configFile: File('${tmp.path}\\sync.json'), useAdb: false);
      await sync.start();
      base = 'http://127.0.0.1:${sync.boundPort}/api/v1';
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await sync.shutdown();
      tmp.deleteSync(recursive: true);
    });

    Future<(int, Object?)> call(String method, String path, {Object? body, String? token, Map<String, String>? headers}) async {
      final req = await http.openUrl(method, Uri.parse('$base$path'));
      if (token != null) req.headers.set('Authorization', 'Bearer $token');
      headers?.forEach(req.headers.set);
      if (body != null) req.write(jsonEncode(body));
      final res = await req.close();
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      final type = res.headers.contentType?.mimeType;
      return (res.statusCode, type == 'application/json' ? jsonDecode(utf8.decode(bytes)) : bytes);
    }

    Future<String> pairWithSmartPlaylist() async {
      lib.library!.playlistById['P2']!.trackIds = [idA];
      lib.smartAfter = [idB];
      sync.smartPoll = const Duration(milliseconds: 5);
      sync.startPairing();
      final paired = await call('POST', '/pair', body: {'code': sync.pairingCode, 'name': 'Test phone'});
      sync.config.devices.single.playlistIds.add('P2');
      return (paired.$2 as Map)['token'] as String;
    }

    Future<List<Object?>> songs(String token) async =>
        [for (final t in ((await call('GET', '/manifest', token: token)).$2 as Map)['tracks'] as List) (t as Map)['id']];

    const played = {
      'batchId': 'b1',
      'changes': [
        {'id': idA, 'plays': 1, 'lastPlayed': '2026-03-01T10:00:00Z'},
      ],
    };

    test('songs wait for iTunes to update the smart playlist after plays', () async {
      final token = await pairWithSmartPlaylist();
      expect(await songs(token), [idA]);
      lib.updateAfterReads = 6;
      await call('POST', '/stats', token: token, body: played);
      expect(await songs(token), [idB]);
    });

    test('a very late smart playlist update makes the phone sync again', () async {
      sync.smartWait = const Duration(milliseconds: 20);
      sync.smartRecheck = const Duration(milliseconds: 50);
      final token = await pairWithSmartPlaylist();
      final ws = await WebSocket.connect('${base.replaceFirst('http', 'ws')}/events?token=$token');
      final asked = ws.first;
      lib.updateAfterReads = 1000;
      await call('POST', '/stats', token: token, body: played);
      expect(await songs(token), [idA]);
      lib.readsUntilUpdate = 0;
      await call('POST', '/report', token: token, body: {'result': 'ok'});
      expect(jsonDecode(await asked.timeout(const Duration(seconds: 5)) as String), {'type': 'syncRequest'});
      await ws.close();
    });

    test('pair, manifest, download with resume, stats once', () async {
      expect((await call('GET', '/hello')).$1, 200);
      expect((await call('POST', '/pair', body: {'code': '000000'})).$1, 403); // not open

      sync.startPairing();
      expect((await call('POST', '/pair', body: {'code': 'wrong'})).$1, 403);
      final paired = await call('POST', '/pair', body: {'code': sync.pairingCode, 'name': 'Test phone'});
      expect(paired.$1, 200);
      final token = (paired.$2 as Map)['token'] as String;
      expect(sync.pairingOpen, isFalse);
      expect((await call('GET', '/manifest')).$1, 401);

      final device = sync.config.devices.single..playlistIds.add('P1');
      final m = await call('GET', '/manifest', token: token);
      expect(m.$1, 200);
      final tracks = (m.$2 as Map)['tracks'] as List;
      expect(tracks.map((t) => (t as Map)['size']), [1000, 3]);

      final full = await call('GET', '/file/$idA', token: token);
      expect((full.$2 as List).length, 1000);
      final part = await call('GET', '/file/$idA', token: token, headers: {'Range': 'bytes=990-'});
      expect(part.$1, 206);
      expect(part.$2, List.generate(10, (i) => (990 + i) % 256));
      expect((await call('GET', '/file/$idC', token: token)).$1, 404); // not this phone's song

      final stats = {
        'batchId': 'b1',
        'changes': [
          {'id': idA, 'plays': 2, 'lastPlayed': '2026-03-01T10:00:00Z'},
          {'id': idB, 'skips': 1},
        ],
      };
      lib.failOn = idB; // iTunes goes away half way
      expect((await call('POST', '/stats', token: token, body: stats)).$1, 503);
      lib.failOn = null;
      expect((await call('POST', '/stats', token: token, body: stats)).$1, 200); // retry
      expect((await call('POST', '/stats', token: token, body: stats)).$2, containsPair('duplicate', true));
      expect(lib.library!.byId[idA]!.playCount, 7); // added once, not three times
      expect(lib.library!.byId[idB]!.skipCount, 1);
      expect(lib.writes, [idA, idB]);

      await call('POST', '/report', token: token, body: {'result': 'ok', 'songsOnPhone': 2, 'freeBytes': 5000});
      expect(device.songsOnPhone, 2);
      expect(SyncConfig.load(File('${tmp.path}\\sync.json')).devices.single.appliedBatches, ['b1']);
    });
  });
}
