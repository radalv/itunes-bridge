// User settings, stored as JSON in %APPDATA%\MusicSync\settings.json.

import 'dart:convert';
import 'dart:io';

/// File types iTunes for Windows can add. (No FLAC or OGG: iTunes can't play them.)
const supportedExtensions = ['mp3', 'm4a', 'm4b', 'aac', 'wav', 'aif', 'aiff', 'mp4', 'm4v'];
const defaultExtensions = ['mp3', 'm4a', 'm4b', 'aac', 'wav', 'aif', 'aiff'];

class AppSettings {
  AppSettings({
    List<String>? watchFolders,
    List<String>? excludeFolders,
    List<String>? extensions,
    List<String>? notDuplicates,
    this.autoAdd = true,
    this.autoRelink = true,
    this.scanOnStartup = true,
    this.scanIntervalMinutes = 0,
    this.closeToTray = true,
    this.startWithWindows = false,
  })  : watchFolders = watchFolders ?? [],
        excludeFolders = excludeFolders ?? [],
        extensions = extensions ?? [...defaultExtensions],
        notDuplicates = notDuplicates ?? [];

  List<String> watchFolders;
  List<String> excludeFolders;
  List<String> extensions;

  /// Song groups the user said are not duplicates: their iTunes ids, sorted, joined by commas.
  List<String> notDuplicates;

  /// Add new files in watched folders to iTunes without asking.
  bool autoAdd;

  /// When a song's file was moved or renamed and the new file is a sure match
  /// (same name and size), point iTunes at it so plays and ratings are kept.
  bool autoRelink;

  bool scanOnStartup;

  /// 0 = no scheduled scans.
  int scanIntervalMinutes;

  /// Closing the window keeps the app running in the tray.
  bool closeToTray;

  /// Start hidden in the tray when you sign in to Windows.
  bool startWithWindows;

  Map<String, Object?> toJson() => {
        'watchFolders': watchFolders,
        'excludeFolders': excludeFolders,
        'extensions': extensions,
        'notDuplicates': notDuplicates,
        'autoAdd': autoAdd,
        'autoRelink': autoRelink,
        'scanOnStartup': scanOnStartup,
        'scanIntervalMinutes': scanIntervalMinutes,
        'closeToTray': closeToTray,
        'startWithWindows': startWithWindows,
      };

  factory AppSettings.fromJson(Map<String, Object?> j) {
    List<String>? strs(Object? v) => v is List ? v.whereType<String>().toList() : null;
    return AppSettings(
      watchFolders: strs(j['watchFolders']),
      excludeFolders: strs(j['excludeFolders']),
      extensions: strs(j['extensions']),
      notDuplicates: strs(j['notDuplicates']),
      autoAdd: j['autoAdd'] as bool? ?? true,
      autoRelink: j['autoRelink'] as bool? ?? true,
      scanOnStartup: j['scanOnStartup'] as bool? ?? true,
      scanIntervalMinutes: j['scanIntervalMinutes'] as int? ?? 0,
      closeToTray: j['closeToTray'] as bool? ?? true,
      startWithWindows: j['startWithWindows'] as bool? ?? false,
    );
  }

  static File get file => File('${Platform.environment['APPDATA']}\\MusicSync\\settings.json');

  static AppSettings load() {
    try {
      final f = file;
      if (f.existsSync()) return AppSettings.fromJson(jsonDecode(f.readAsStringSync()) as Map<String, Object?>);
    } catch (_) {
      // Unreadable settings: start from defaults rather than failing to open.
    }
    return AppSettings();
  }

  void save() {
    final f = file;
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(toJson()));
    tmp.renameSync(f.path);
  }
}
