// Windows shell features implemented in the app's own runner
// (windows/runner/flutter_window.cpp), so no plugins are needed.

import 'dart:io';

import 'package:flutter/services.dart';

import 'sync/pc_network.dart';

class Shell {
  static const _channel = MethodChannel('music_sync/shell');

  /// Events from the runner: ("trayMenu", "scan" | "quit"), ("hiddenToTray", "").
  static void Function(String event, String arg)? onEvent;

  static void init() {
    _channel.setMethodCallHandler((call) async {
      onEvent?.call(call.method, call.arguments is String ? call.arguments as String : '');
      return null;
    });
  }

  static Future<String?> pickFolder(String title) =>
      _channel.invokeMethod<String>('pickFolder', {'title': title});

  static Future<String?> pickMusicFile(String title) => _channel.invokeMethod<String>('pickFile', {
        'title': title,
        'filterName': 'Music files',
        'filterSpec': '*.mp3;*.m4a;*.m4b;*.aac;*.wav;*.aif;*.aiff;*.mp4;*.m4v',
      });

  static Future<bool> setTray(bool enabled, {String tooltip = 'iTunes Bridge'}) async =>
      await _channel.invokeMethod<bool>('setTray', {'enabled': enabled, 'tooltip': tooltip}) ?? false;

  static Future<void> setCloseToTray(bool enabled) =>
      _channel.invokeMethod('setCloseToTray', {'enabled': enabled});

  static Future<void> showWindow() => _channel.invokeMethod('showWindow');

  /// Whether a program with this exe name is running, e.g. 'iTunes.exe'.
  static Future<bool> isRunning(String exe) async =>
      await _channel.invokeMethod<bool>('isRunning', {'exe': exe}) ?? false;

  /// This PC's IPv4 addresses, with what Windows knows about each network.
  static Future<List<PcAddress>> pcAddresses() async {
    final list = await _channel.invokeListMethod<Map<Object?, Object?>>('pcAddresses') ?? const [];
    return [
      for (final m in list)
        PcAddress(m['address'] as String, hasGateway: m['hasGateway'] == true, isPublic: m['category'] == 0),
    ];
  }

  /// Windows Settings, where a network is switched to Private.
  static Future<void> openNetworkSettings() => Process.run('explorer.exe', ['ms-settings:network']);

  static Future<bool> startedHidden() async => await _channel.invokeMethod<bool>('startedHidden') ?? false;

  /// Closes the app for real (bypasses close-to-tray).
  static Future<void> quit() => _channel.invokeMethod('quit');

  static const _runKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  /// Adds or removes the app from the current user's Windows startup list.
  static Future<String?> setStartWithWindows(bool on) async {
    final r = on
        ? await Process.run('reg', [
            'add', _runKey, '/v', 'MusicSync', '/t', 'REG_SZ', //
            '/d', '"${Platform.resolvedExecutable}" --minimized', '/f',
          ])
        : await Process.run('reg', ['delete', _runKey, '/v', 'MusicSync', '/f']);
    if (r.exitCode == 0) return null;
    final err = '${r.stderr}'.trim();
    // Deleting a value that isn't there is fine.
    return !on && err.contains('unable to find') ? null : err;
  }
}
