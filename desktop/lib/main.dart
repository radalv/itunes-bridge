import 'dart:async';
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'bridge.dart';
import 'folder_watch_controller.dart';
import 'library_controller.dart';
import 'settings.dart';
import 'shell.dart';
import 'sync/sync_controller.dart';
import 'ui/home_page.dart';

void main() {
  runApp(const MusicSyncApp());
}

class MusicSyncApp extends StatefulWidget {
  const MusicSyncApp({super.key});

  @override
  State<MusicSyncApp> createState() => _MusicSyncAppState();
}

class _MusicSyncAppState extends State<MusicSyncApp> {
  final AppSettings _settings = AppSettings.load();
  late final LibraryController _controller = LibraryController(bridge: ItunesBridge());
  late final FolderWatchController _watch = FolderWatchController(_controller, _settings);
  late final SyncController _sync = SyncController(_controller);
  late final AppLifecycleListener _lifecycle;

  bool? _appliedTray, _appliedCloseToTray, _appliedStartup;
  bool _startedHidden = false;
  Timer? _itunesCheck;
  bool _quitting = false;

  @override
  void initState() {
    super.initState();
    Shell.init();
    Shell.onEvent = _onShellEvent;

    // Is iTunes open? Work nobody asked for waits until it is (see LibraryController).
    _checkItunes();
    _itunesCheck = Timer.periodic(const Duration(seconds: 5), (_) => _checkItunes());

    _controller.addListener(_startWatchWhenLoaded);
    _controller.start();
    _sync.start();
    _watch.addListener(_applyShellSettings);
    _initShell();

    // Let go of iTunes cleanly on exit, so iTunes doesn't warn that a program
    // is still using its scripting interface.
    _lifecycle = AppLifecycleListener(onExitRequested: () async {
      await _sync.shutdown();
      await _controller.shutdown();
      return AppExitResponse.exit;
    });
  }

  Future<void> _checkItunes() async {
    try {
      _controller.setItunesOpen(await Shell.isRunning('iTunes.exe'));
    } catch (_) {}
  }

  Future<void> _initShell() async {
    _startedHidden = await Shell.startedHidden();
    await _applyShellSettings();
    // Started hidden but no tray to come back from: show the window after all.
    if (_startedHidden && _appliedTray != true) await Shell.showWindow();
  }

  void _startWatchWhenLoaded() {
    if (_controller.library != null) {
      _controller.removeListener(_startWatchWhenLoaded);
      _watch.start();
    }
  }

  /// Keeps the tray icon, close-to-tray and Windows startup entry in line with settings.
  Future<void> _applyShellSettings() async {
    final s = _settings;
    final wantTray = s.closeToTray || _startedHidden;
    final folders = s.watchFolders.length;
    final tooltip = folders == 0
        ? 'iTunes Bridge'
        : 'iTunes Bridge: watching $folders folder${folders == 1 ? '' : 's'}${_watch.scanning ? ' (scanning)' : ''}';
    if (_appliedTray != wantTray || wantTray) {
      _appliedTray = await Shell.setTray(wantTray, tooltip: tooltip) && wantTray;
    }
    if (_appliedCloseToTray != s.closeToTray) {
      _appliedCloseToTray = s.closeToTray;
      await Shell.setCloseToTray(s.closeToTray);
    }
    // Only touch the registry when the setting changes (or to refresh the path when on).
    if (_appliedStartup != s.startWithWindows && (_appliedStartup != null || s.startWithWindows)) {
      _appliedStartup = s.startWithWindows;
      final err = await Shell.setStartWithWindows(s.startWithWindows);
      if (err != null) debugPrint('Start with Windows: $err');
    }
    _appliedStartup ??= s.startWithWindows;
  }

  void _onShellEvent(String event, String arg) {
    if (event == 'trayMenu' && arg == 'scan') _watch.scanNow(reason: 'tray');
    if (event == 'trayMenu' && arg == 'quit') _quit();
  }

  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    await _sync.shutdown();
    await _controller.shutdown();
    await Shell.quit();
  }

  @override
  void dispose() {
    _itunesCheck?.cancel();
    _lifecycle.dispose();
    _watch.dispose();
    _sync.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3F51B5), brightness: b),
          visualDensity: VisualDensity.compact,
        );
    return MaterialApp(
      title: 'iTunes Bridge',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: HomePage(controller: _controller, watch: _watch, sync: _sync),
    );
  }
}
