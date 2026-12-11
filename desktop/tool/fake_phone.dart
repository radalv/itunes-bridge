// ignore_for_file: avoid_print
// A stand-in for the phone app, following docs/sync-protocol.md, to test the
// PC side end to end.
//   dart run tool/fake_phone.dart pair <code> <state.json> [host]
//   dart run tool/fake_phone.dart sync <state.json> <music folder> [--play <trackId> [--at <iso date>]] [--max N]
import 'dart:convert';
import 'dart:io';
import 'dart:math';

late String base;
final http = HttpClient();

Future<(int, Object?)> call(String method, String path, {Object? body, String? token}) async {
  final req = await http.openUrl(method, Uri.parse('$base$path'));
  req.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
  if (token != null) req.headers.set('Authorization', 'Bearer $token');
  if (body != null) {
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
  }
  final res = await req.close();
  final text = await utf8.decoder.bind(res).join();
  return (res.statusCode, text.isEmpty ? null : jsonDecode(text));
}

Future<void> main(List<String> args) async {
  try {
    if (args.length >= 3 && args[0] == 'pair') {
      base = 'http://${args.length > 3 ? args[3] : '127.0.0.1'}:47800/api/v1';
      print('hello: ${(await call('GET', '/hello')).$2}');
      final r = await call('POST', '/pair', body: {'code': args[1], 'name': 'Test phone', 'model': 'fake_phone.dart'});
      print('pair: ${r.$1} ${r.$2}');
      if (r.$1 == 200) File(args[2]).writeAsStringSync(jsonEncode({...(r.$2 as Map), 'host': args.length > 3 ? args[3] : '127.0.0.1'}));
    } else if (args.length >= 3 && args[0] == 'sync') {
      await sync(args);
    } else {
      print('usage: pair <code> <state.json> [host] | sync <state.json> <folder> [--play id] [--max N]');
    }
  } finally {
    http.close(force: true);
  }
}

Future<void> sync(List<String> args) async {
  final state = jsonDecode(File(args[1]).readAsStringSync()) as Map;
  final token = state['token'] as String;
  base = 'http://${state['host']}:47800/api/v1';
  final root = Directory(args[2])..createSync(recursive: true);
  String? opt(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final max = int.tryParse(opt('--max') ?? '') ?? 1 << 30;
  final ws = await WebSocket.connect('${base.replaceFirst('http', 'ws')}/events?token=$token');
  ws.listen((m) => print('PC says: $m'));
  void progress(String stage, int done, int total, [String? current]) =>
      ws.add(jsonEncode({'type': 'progress', 'stage': stage, 'done': done, 'total': total, 'current': current}));
  final watch = Stopwatch()..start();

  // 1. stats first, so the manifest already has the merged counts
  final play = opt('--play');
  if (play != null) {
    progress('stats', 0, 1);
    final batch = {
      'batchId': 'fake-${Random().nextInt(1 << 32)}',
      'changes': [
        {'id': play, 'plays': 1, 'lastPlayed': opt('--at') ?? DateTime.now().toUtc().toIso8601String()},
      ],
    };
    final r = await call('POST', '/stats', token: token, body: batch);
    print('stats: ${r.$1} ${r.$2}');
    final again = await call('POST', '/stats', token: token, body: batch);
    print('stats re-sent: ${again.$1} ${again.$2}');
  }

  // 2. manifest
  final m = await call('GET', '/manifest', token: token);
  if (m.$1 != 200) throw 'manifest: ${m.$1} ${m.$2}';
  final manifest = m.$2 as Map;
  final tracks = (manifest['tracks'] as List).cast<Map>();
  final options = manifest['options'] as Map;
  print('manifest: ${tracks.length} songs, ${(manifest['playlists'] as List).length} playlists, '
      'skipped ${manifest['skipped']}, ${watch.elapsedMilliseconds} ms');
  if (play != null) {
    final t = tracks.where((t) => t['id'] == play).firstOrNull;
    print('played song now: ${t == null ? 'not in selection' : '${t['name']}: ${t['playCount']} plays, last ${t['playDate']}'}');
  }

  // 3. copy only what's missing or changed
  final todo = [
    for (final t in tracks)
      if (!File('${root.path}/${t['path']}').existsSync() || File('${root.path}/${t['path']}').lengthSync() != t['size']) t,
  ].take(max).toList();
  var bytes = 0;
  for (var i = 0; i < todo.length; i++) {
    final t = todo[i];
    progress('files', i, todo.length, '${t['artist']} - ${t['name']}');
    final req = await http.getUrl(Uri.parse('$base/file/${t['id']}'));
    req.headers.set('Authorization', 'Bearer $token');
    final res = await req.close();
    if (res.statusCode != 200) throw 'file ${t['id']}: ${res.statusCode}';
    final f = File('${root.path}/${t['path']}')..parent.createSync(recursive: true);
    final sink = f.openWrite();
    await res.pipe(sink);
    final got = f.lengthSync();
    if (got != t['size']) throw 'size mismatch for ${t['path']}: $got vs ${t['size']}';
    bytes += got;
  }
  print('copied ${todo.length} songs (${(bytes / 1048576).toStringAsFixed(1)} MB) in ${watch.elapsedMilliseconds} ms; '
      '${tracks.length - todo.length} already there');

  // 4. remove songs this PC put here that are no longer selected
  final index = File('${root.path}/.musicsync-index.json');
  final before = index.existsSync() ? (jsonDecode(index.readAsStringSync()) as List).cast<String>() : <String>[];
  final now = {for (final t in tracks) t['path'] as String};
  if (options['deleteRemoved'] == true) {
    for (final p in before.where((p) => !now.contains(p))) {
      final f = File('${root.path}/$p');
      if (f.existsSync()) f.deleteSync();
      print('removed $p');
    }
  }
  index.writeAsStringSync(jsonEncode(now.toList()));

  // 5. playlists
  if (options['writeM3u'] == true) {
    for (final p in (manifest['playlists'] as List).cast<Map>()) {
      File('${root.path}/${p['file']}').writeAsStringSync(p['m3u'] as String);
    }
  }
  progress('playlists', 1, 1);

  // 6. done
  final have = tracks.where((t) => File('${root.path}/${t['path']}').existsSync()).length;
  final r = await call('POST', '/report',
      token: token, body: {'result': 'ok', 'songsOnPhone': have, 'freeBytes': 20 << 30, 'totalBytes': 64 << 30});
  print('report: ${r.$1}; ${watch.elapsedMilliseconds} ms total');
  await ws.close();
}
