import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_sync/bridge.dart';
import 'package:music_sync/library_controller.dart';
import 'package:music_sync/sync/sync_controller.dart';
import 'package:music_sync/sync/sync_models.dart';
import 'package:music_sync/ui/devices_page.dart';

/// Looks started without opening a port.
class _RunningSync extends SyncController {
  _RunningSync(super.lib) : super(config: SyncConfig(wifi: true), useAdb: false);
  @override
  bool get running => true;
}

void main() {
  testWidgets('warns about a Public network and clears once it is Private', (tester) async {
    var category = 0; // public
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('music_sync/shell'),
      (call) async => call.method == 'pcAddresses'
          ? [
              {'address': '172.24.80.1', 'hasGateway': false, 'category': 0},
              {'address': '10.0.0.19', 'hasGateway': true, 'category': category},
            ]
          : null,
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DevicesPage(sync: _RunningSync(LibraryController(bridge: ItunesBridge(exePath: 'none'), xmlPath: 'none'))))));
    await tester.pumpAndSettle();
    expect(find.textContaining('set as Public'), findsOneWidget);
    expect(find.text('Open settings'), findsOneWidget);
    expect(find.textContaining('10.0.0.19'), findsOneWidget);
    expect(find.textContaining('172.24.80.1'), findsNothing);

    category = 1; // private
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(find.textContaining('set as Public'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
