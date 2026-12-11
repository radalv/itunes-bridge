// ignore_for_file: avoid_print
// Read-only: compares each track's last-played time as iTunes reports it over
// COM with the UTC time in the library XML, to find how iTunes converts dates.
//   dart run tool/date_probe.dart path\to\itunes-bridge.exe [path\to\iTunes Music Library.xml]
import 'dart:io';

import 'package:music_sync/bridge.dart';
import 'package:music_sync/xml_library.dart';

Future<void> main(List<String> args) async {
  final lib = await loadLibraryXml(args.length > 1
      ? args[1]
      : '${Platform.environment['USERPROFILE']}\\Music\\iTunes\\iTunes Music Library.xml');
  // One track per (year, month), across all years present.
  final picks = <String, String>{};
  for (final t in lib.tracks) {
    final d = t.playDate;
    if (d == null) continue;
    picks.putIfAbsent('${d.year}-${d.month.toString().padLeft(2, '0')}', () => t.id);
  }
  final keys = picks.keys.toList()..sort();
  final bridge = ItunesBridge(exePath: args.first);
  try {
    await bridge.connect();
    final tracks = (await bridge.call('get_tracks', {'ids': [for (final k in keys) picks[k]]})) as List;
    final byOffset = <int, List<String>>{};
    for (final raw in tracks) {
      final m = raw as Map<String, Object?>;
      final xml = lib.byId[m['id']]!.playDate!;
      final com = DateTime.tryParse(m['playedDate'] as String? ?? '');
      if (com == null) continue;
      final diffMin = com.difference(xml).inMinutes;
      byOffset.putIfAbsent(diffMin, () => []).add(xml.toIso8601String().substring(0, 10));
    }
    byOffset.forEach((k, v) => print('COM - XML = $k min: ${v.length} dates, e.g. ${v.take(40).join(' ')}'));
  } finally {
    await bridge.shutdown();
  }
}
