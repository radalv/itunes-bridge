// ignore_for_file: avoid_print
// Loads a real "iTunes Music Library.xml" and prints a summary and timing.
//   dart run tool/parse_check.dart ["path\to\iTunes Music Library.xml"]
import 'dart:io';

import 'package:music_sync/xml_library.dart';

Future<void> main(List<String> args) async {
  final path = args.isNotEmpty
      ? args.first
      : '${Platform.environment['USERPROFILE']}\\Music\\iTunes\\iTunes Music Library.xml';
  final sw = Stopwatch()..start();
  final lib = await loadLibraryXml(path);
  final ms = sw.elapsedMilliseconds;

  final files = lib.tracks.where((t) => t.isFile && t.location != null).toList();
  var missing = 0;
  for (final t in files) {
    if (!File(t.location!).existsSync()) missing++;
  }
  final missingMs = sw.elapsedMilliseconds - ms;

  print('parsed in $ms ms (iTunes ${lib.applicationVersion}, exported ${lib.exportedAt})');
  print('tracks: ${lib.tracks.length}, file tracks: ${files.length}');
  print('playlists: ${lib.playlists.length} (smart ${lib.playlists.where((p) => p.isSmart).length}, '
      'folders ${lib.playlists.where((p) => p.isFolder).length})');
  print('rated: ${lib.tracks.where((t) => t.rating > 0 && !t.ratingComputed).length}, '
      'played: ${lib.tracks.where((t) => t.playCount > 0).length}, '
      'total plays: ${lib.tracks.fold<int>(0, (s, t) => s + t.playCount)}');
  print('files missing on disk: $missing (checked in $missingMs ms)');
  print('master playlist tracks: ${lib.master?.trackIds.length}');
}
