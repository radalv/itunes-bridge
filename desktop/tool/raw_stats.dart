// ignore_for_file: avoid_print
// Reads or restores a song's raw play stats through the bridge (no clock
// correction), for undoing test plays.
//   dart run tool/raw_stats.dart <bridge.exe> get <trackId> <save.json>
//   dart run tool/raw_stats.dart <bridge.exe> restore <trackId> <save.json>
import 'dart:convert';
import 'dart:io';

import 'package:music_sync/bridge.dart';

const fields = ['playedCount', 'playedDate', 'skippedCount', 'skippedDate', 'rating'];

Future<void> main(List<String> args) async {
  final bridge = ItunesBridge(exePath: args[0]);
  try {
    await bridge.connect();
    final id = args[2];
    if (args[1] == 'get') {
      final t = await bridge.getTrack(id);
      final keep = {for (final f in fields) f: t[f]};
      File(args[3]).writeAsStringSync(jsonEncode(keep));
      print('${t['name']}: $keep');
    } else {
      final saved = (jsonDecode(File(args[3]).readAsStringSync()) as Map).cast<String, Object?>();
      final write = {
        for (final e in saved.entries)
          if (e.value != null || e.key.endsWith('Date')) e.key: e.value,
      };
      await bridge.setTrack(id, write);
      final t = await bridge.getTrack(id);
      print('restored ${t['name']}: ${{for (final f in fields) f: t[f]}}');
    }
  } finally {
    await bridge.shutdown();
  }
}
