// ignore_for_file: avoid_print
// Talks to iTunes through the bridge the same way the app does. Read-only.
//   dart run tool/bridge_check.dart path\to\itunes-bridge.exe
import 'package:music_sync/bridge.dart';

Future<void> main(List<String> args) async {
  final bridge = ItunesBridge(exePath: args.isNotEmpty ? args.first : null);
  bridge.log.listen((l) => print('[log] $l'));
  try {
    print('ping: ${await bridge.call('ping')}');
    final s = await bridge.connect();
    print('connected: iTunes ${s['version']}, ${s['trackCount']} tracks');
    final t = await bridge.getTrack('9274F08A9FECDF0E');
    print('track: ${t['name']} - rating ${t['rating']} (kind ${t['ratingKind']}), plays ${t['playedCount']}');
    try {
      await bridge.call('nope');
    } on BridgeException catch (e) {
      print('error path ok: $e');
    }
  } finally {
    await bridge.shutdown();
    print('shut down, running=${bridge.isRunning}');
  }
}
