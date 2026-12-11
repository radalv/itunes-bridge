// Folder watch: keeps the iTunes library in step with the watched folders.
//
//  * Full scans (on startup, on a schedule, or on demand) find new files, songs
//    whose file is gone, and moved/renamed files.
//  * Between scans, file-system watchers react within seconds: a new file is
//    added, a renamed or moved file is relinked so its stats are kept.
//  * Nothing is ever removed from iTunes automatically. Missing songs and
//    uncertain matches wait in lists for the user to decide.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'folder_scan.dart';
import 'library_controller.dart';
import 'models.dart';
import 'settings.dart';

enum LogLevel { info, success, warning, error }

class LogEntry {
  LogEntry(this.message, [this.level = LogLevel.info]) : at = DateTime.now();
  final DateTime at;
  final String message;
  final LogLevel level;
}

class FolderWatchController extends ChangeNotifier {
  FolderWatchController(this.lib, this.settings) {
    lib.itunesOpenedListeners.add(_onItunesOpened);
  }

  /// New or moved files found while iTunes was closed (they wait for it).
  bool waitingForItunes = false;

  bool get _itunesClosed => lib.itunesOpen == false;

  void _onItunesOpened() {
    if (!waitingForItunes || settings.watchFolders.isEmpty) return;
    waitingForItunes = false;
    unawaited(scanNow(reason: 'iTunes opened'));
  }

  final LibraryController lib;
  AppSettings settings;

  bool scanning = false;
  String? scanStage;
  DateTime? lastScanAt;
  int lastScanFiles = 0;
  List<String> unavailableRoots = const [];
  final log = <LogEntry>[];

  /// New files found while auto-add is off (or that iTunes refused).
  final pendingFiles = <ScanFile>[];

  /// Possible moved/renamed files that need a yes/no.
  final pendingRelinks = <Relink>[];

  /// Library songs whose file is gone (drive connected).
  final missingIds = <String>[];

  /// Duplicate groups from the last duplicate check (null = not checked yet).
  List<List<String>>? duplicateGroups;
  bool findingDuplicates = false;

  /// Also group the same song on different albums (e.g. album + compilation).
  bool duplicatesAcrossAlbums = false;

  final _watchers = <StreamSubscription<FileSystemEvent>>[];
  final _created = <String>{};
  final _deleted = <String>{};
  final _moved = <String, String>{};
  Timer? _debounce;
  Timer? _schedule;
  bool _started = false;
  bool _disposed = false;

  bool get watching => _watchers.isNotEmpty;

  // Lifecycle ------------------------------------------------------------------

  /// Call once the library has loaded.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _restartWatchers();
    _restartSchedule();
    if (settings.watchFolders.isEmpty) {
      _log('Add a folder to watch to get started.');
    } else if (settings.scanOnStartup) {
      await scanNow(reason: 'startup');
    }
  }

  void updateSettings(void Function(AppSettings s) change) {
    change(settings);
    try {
      settings.save();
    } catch (e) {
      _log('Could not save settings: $e', LogLevel.error);
    }
    _restartWatchers();
    _restartSchedule();
    _notify();
  }

  void _restartWatchers() {
    for (final w in _watchers) {
      w.cancel();
    }
    _watchers.clear();
    for (final folder in settings.watchFolders) {
      final dir = Directory(folder);
      if (!dir.existsSync()) continue;
      try {
        _watchers.add(dir.watch(recursive: true).listen(_onEvent, onError: (Object e) {
          _log('Stopped watching $folder: $e', LogLevel.warning);
        }));
      } catch (e) {
        _log('Cannot watch $folder: $e', LogLevel.warning);
      }
    }
  }

  void _restartSchedule() {
    _schedule?.cancel();
    final minutes = settings.scanIntervalMinutes;
    if (minutes > 0) {
      _schedule = Timer.periodic(Duration(minutes: minutes), (_) => scanNow(reason: 'scheduled'));
    }
  }

  // Live events ----------------------------------------------------------------

  bool _wanted(String path) {
    if (!settings.extensions.contains(extensionOf(path))) return false;
    if (settings.excludeFolders.any((x) => isUnder(path, x))) return false;
    return settings.watchFolders.any((w) => isUnder(path, w));
  }

  void _onEvent(FileSystemEvent e) {
    switch (e) {
      case FileSystemMoveEvent(isDirectory: true) || FileSystemCreateEvent(isDirectory: true):
        // A whole folder appeared, was renamed or moved: easier to rescan.
        _rescanSoon = true;
      case FileSystemMoveEvent(:final path, :final destination?):
        _moved[path] = destination;
      case FileSystemMoveEvent():
        _rescanSoon = true;
      case FileSystemCreateEvent(:final path):
        if (_wanted(path)) _created.add(path);
      case FileSystemDeleteEvent(:final path):
        _deleted.add(path);
      default:
        return;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 4), _processEvents);
  }

  bool _rescanSoon = false;

  Future<void> _processEvents() async {
    if (scanning) {
      // A full scan is running; it will see these changes.
      _created.clear();
      _deleted.clear();
      _moved.clear();
      return;
    }
    final library = lib.library;
    if (library == null) return;
    final created = {..._created};
    final deleted = {..._deleted};
    final moved = {..._moved};
    _created.clear();
    _deleted.clear();
    _moved.clear();
    if (_rescanSoon) {
      _rescanSoon = false;
      await scanNow(reason: 'folder changed');
      return;
    }

    final byLocation = _locationIndex(library);

    // 1. Renames inside a watched folder: we know old and new path exactly.
    for (final MapEntry(key: from, value: to) in moved.entries) {
      final track = byLocation[normPath(from)];
      if (track != null && File(to).existsSync()) {
        await _relink(track, to, 'renamed');
        created.remove(to);
      } else if (_wanted(to)) {
        created.add(to);
      }
    }

    // 2. Deleted files that belong to songs: missing, unless the same file
    //    reappears elsewhere (a move between folders shows up as delete + create).
    final goneTracks = <Track>[];
    for (final path in deleted) {
      final t = byLocation[normPath(path)];
      if (t != null && !File(path).existsSync()) goneTracks.add(t);
    }

    // 3. New files: wait until they are completely written.
    final ready = <ScanFile>[];
    for (final path in created) {
      if (byLocation.containsKey(normPath(path))) continue; // already in iTunes
      final f = await _waitUntilStable(path);
      if (f != null) ready.add(f);
    }

    if (goneTracks.isNotEmpty && ready.isNotEmpty) {
      final relinks = matchRelinks([for (final t in goneTracks) TrackRef(t.id, t.location, t.size)], ready);
      for (final r in relinks) {
        final t = library.byId[r.trackId];
        if (t == null) continue;
        if (r.sure && settings.autoRelink) {
          await _relink(t, r.newPath, 'moved');
        } else {
          _addPendingRelink(r);
        }
        goneTracks.remove(t);
        ready.removeWhere((f) => normPath(f.path) == normPath(r.newPath));
      }
    }
    for (final t in goneTracks) {
      if (!missingIds.contains(t.id)) missingIds.add(t.id);
      _log('File removed: ${_label(t)}. It is listed under Missing files.', LogLevel.warning);
    }
    await _handleNewFiles(ready);
    _notify();
  }

  Future<ScanFile?> _waitUntilStable(String path) async {
    var last = -1;
    for (var i = 0; i < 30; i++) {
      final f = File(path);
      if (!f.existsSync()) return null;
      int size;
      try {
        size = f.lengthSync();
        // Still being copied if another program holds it open for writing.
        final raf = f.openSync(mode: FileMode.append);
        raf.closeSync();
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 2));
        continue;
      }
      if (size == last && size > 0) return ScanFile(path, size);
      last = size;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    _log('Gave up waiting for ${baseName(path)} to finish copying; the next scan will pick it up.',
        LogLevel.warning);
    return null;
  }

  // Full scan ------------------------------------------------------------------

  Future<void> scanNow({String reason = 'manual'}) async {
    if (scanning) return;
    final library = lib.library;
    if (library == null) return;
    if (settings.watchFolders.isEmpty) {
      _log('No watched folders yet.');
      return;
    }
    scanning = true;
    scanStage = 'Looking through folders…';
    _notify();
    final sw = Stopwatch()..start();
    try {
      final scan = await scanFolders(settings.watchFolders, settings.extensions, settings.excludeFolders);
      for (final root in scan.missingRoots) {
        _log('Watched folder not available: $root', LogLevel.warning);
      }
      for (final err in scan.errors.take(5)) {
        _log('Could not read $err', LogLevel.warning);
      }
      lastScanFiles = scan.files.length;

      scanStage = 'Checking library files…';
      _notify();
      final check = await checkMissing(fileTrackRefs(library));
      unavailableRoots = check.unavailableRoots;

      final known = _locationIndex(library);
      final newFiles = scan.files.where((f) => !known.containsKey(normPath(f.path))).toList();
      final missingRefs = [
        for (final id in check.missingIds)
          if (library.byId[id] case final t?) TrackRef(t.id, t.location, t.size),
      ];

      scanStage = 'Matching moved files…';
      _notify();
      final relinks = matchRelinks(missingRefs, newFiles);
      final relinkedPaths = <String>{};
      final relinkedIds = <String>{};
      pendingRelinks.clear();
      for (final r in relinks) {
        final t = library.byId[r.trackId];
        if (t == null) continue;
        if (r.sure && settings.autoRelink) {
          if (await _relink(t, r.newPath, 'moved')) {
            relinkedIds.add(t.id);
            relinkedPaths.add(normPath(r.newPath));
          }
        } else {
          pendingRelinks.add(r);
          relinkedPaths.add(normPath(r.newPath)); // don't also offer it as a new song
        }
      }

      missingIds
        ..clear()
        ..addAll(check.missingIds.where((id) => !relinkedIds.contains(id)));

      pendingFiles.clear();
      final toAdd = newFiles.where((f) => !relinkedPaths.contains(normPath(f.path))).toList();
      scanStage = toAdd.isEmpty ? null : 'Adding ${toAdd.length} songs…';
      _notify();
      await _handleNewFiles(toAdd);

      lastScanAt = DateTime.now();
      final secs = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
      _log(
          'Scan ($reason) done in ${secs}s: ${scan.files.length} music files, '
          '${toAdd.length} new, ${relinkedIds.length} relinked, '
          '${missingIds.length} missing${check.unavailableIds.isEmpty ? '' : ', ${check.unavailableIds.length} on unavailable drives'}.',
          LogLevel.success);
    } catch (e) {
      _log('Scan failed: $e', LogLevel.error);
    } finally {
      scanning = false;
      scanStage = null;
      _notify();
    }
  }

  // Actions --------------------------------------------------------------------

  Future<void> _handleNewFiles(List<ScanFile> files) async {
    if (files.isEmpty) return;
    // New files always go into iTunes, but never by starting iTunes:
    // when it is closed they wait for it.
    if (_itunesClosed) {
      for (final f in files) {
        if (!pendingFiles.any((p) => normPath(p.path) == normPath(f.path))) pendingFiles.add(f);
      }
      waitingForItunes = true;
      _log('${files.length} new file${files.length == 1 ? '' : 's'} will be added when iTunes opens.');
      return;
    }
    await addFiles(files);
  }

  /// Adds files to iTunes in batches, logging the outcome.
  Future<void> addFiles(List<ScanFile> files) async {
    const batch = 50;
    for (var i = 0; i < files.length; i += batch) {
      final chunk = files.sublist(i, (i + batch).clamp(0, files.length));
      try {
        final r = await lib.addFiles([for (final f in chunk) f.path]);
        pendingFiles.removeWhere((p) => chunk.any((c) => normPath(c.path) == normPath(p.path)));
        if (r.added.length == 1) {
          _log('Added to iTunes: ${_label(r.added.single)}', LogLevel.success);
        } else if (r.added.isNotEmpty) {
          _log('Added ${r.added.length} songs to iTunes.', LogLevel.success);
        }
        r.failed.forEach((path, why) {
          _log('Not added: ${baseName(path)} ($why)', LogLevel.error);
        });
      } catch (e) {
        for (final f in chunk) {
          if (!pendingFiles.any((p) => normPath(p.path) == normPath(f.path))) pendingFiles.add(f);
        }
        _log('Could not add files to iTunes: $e', LogLevel.error);
        break;
      }
      _notify();
    }
  }

  Future<bool> _relink(Track t, String newPath, String how) async {
    // Found by the watcher, not asked for: don't start iTunes for it.
    if ((how == 'moved' || how == 'renamed') && _itunesClosed) {
      waitingForItunes = true;
      _log('${_label(t)} was moved; it will be relinked when iTunes opens.');
      return false;
    }
    try {
      await lib.relocateTrack(t.id, newPath);
      missingIds.remove(t.id);
      _log('Relinked ${_label(t)} ($how; kept ${t.playCount} plays) → $newPath', LogLevel.success);
      return true;
    } catch (e) {
      _log('Could not relink ${_label(t)}: $e', LogLevel.error);
      return false;
    }
  }

  void _addPendingRelink(Relink r) {
    pendingRelinks.removeWhere((p) => p.trackId == r.trackId);
    pendingRelinks.add(r);
    final t = lib.library?.byId[r.trackId];
    _log('Possible move found for ${t == null ? r.trackId : _label(t)}; please confirm it.');
  }

  Future<void> acceptRelink(Relink r) async {
    final t = lib.library?.byId[r.trackId];
    pendingRelinks.remove(r);
    if (t != null) await _relink(t, r.newPath, 'confirmed');
    _notify();
  }

  void rejectRelink(Relink r) {
    pendingRelinks.remove(r);
    if (!missingIds.contains(r.trackId)) missingIds.add(r.trackId);
    if (File(r.newPath).existsSync() && settings.watchFolders.any((w) => isUnder(r.newPath, w))) {
      pendingFiles.add(ScanFile(r.newPath, File(r.newPath).lengthSync()));
    }
    _notify();
  }

  void dismissPendingFiles() {
    pendingFiles.clear();
    _notify();
  }

  /// Relink a missing song to a file the user picked.
  Future<bool> locate(String trackId, String path) async {
    final t = lib.library?.byId[trackId];
    if (t == null) return false;
    final ok = await _relink(t, path, 'located by you');
    _notify();
    return ok;
  }

  /// Removes songs from iTunes (files stay on disk). Only ever called after the user confirms.
  Future<int> removeFromItunes(List<String> ids) async {
    final names = {for (final id in ids) id: lib.library?.byId[id]};
    final failed = await lib.removeTracks(ids);
    final removed = ids.where((id) => !failed.containsKey(id)).toList();
    missingIds.removeWhere(removed.contains);
    duplicateGroups = duplicateGroups
        ?.map((g) => g.where((id) => !removed.contains(id)).toList())
        .where((g) => g.length > 1)
        .toList();
    if (removed.isNotEmpty) {
      _log('Removed ${removed.length} song${removed.length == 1 ? '' : 's'} from iTunes '
          '(files not touched).');
    }
    failed.forEach((id, why) {
      final t = names[id];
      _log('Could not remove ${t == null ? id : _label(t)}: $why', LogLevel.error);
    });
    _notify();
    return removed.length;
  }

  // Duplicates -------------------------------------------------------------------

  Future<void> findDuplicateSongs() async {
    final library = lib.library;
    if (library == null || findingDuplicates) return;
    findingDuplicates = true;
    _notify();
    try {
      duplicateGroups = await findDuplicates([
        for (final t in library.tracks) DupRef(t.id, t.name, t.artist, t.durationMs, t.album),
      ], acrossAlbums: duplicatesAcrossAlbums);
      final notDups = settings.notDuplicates.toSet();
      duplicateGroups!.removeWhere((g) => notDups.contains(_groupKey(g)));
      _log('Found ${duplicateGroups!.length} groups of duplicate songs.');
    } catch (e) {
      _log('Duplicate check failed: $e', LogLevel.error);
    } finally {
      findingDuplicates = false;
      _notify();
    }
  }

  static String _groupKey(List<String> ids) => ([...ids]..sort()).join(',');

  /// The user says these songs are different: forget the group, and don't
  /// show it again (unless another copy joins it).
  void markNotDuplicates(List<String> ids) {
    final key = _groupKey(ids);
    if (!settings.notDuplicates.contains(key)) {
      settings.notDuplicates.add(key);
      try {
        settings.save();
      } catch (e) {
        _log('Could not save settings: $e', LogLevel.error);
      }
    }
    duplicateGroups?.removeWhere((g) => _groupKey(g) == key);
    _notify();
  }

  /// Keeps [keepId], optionally folding the others' stats into it, and removes
  /// the others from iTunes.
  Future<void> resolveDuplicates(String keepId, List<String> removeIds, {required bool mergeStats}) async {
    final library = lib.library;
    final keep = library?.byId[keepId];
    if (library == null || keep == null) return;
    final others = [for (final id in removeIds) ?library.byId[id]];
    if (mergeStats && others.isNotEmpty) {
      DateTime? latest(DateTime? a, DateTime? b) => a == null ? b : (b == null || a.isAfter(b) ? a : b);
      var plays = keep.playCount, skips = keep.skipCount;
      var rating = keep.ratingComputed ? 0 : keep.rating;
      DateTime? played = keep.playDate, skipped = keep.skipDate;
      for (final o in others) {
        plays += o.playCount;
        skips += o.skipCount;
        if (!o.ratingComputed && o.rating > rating) rating = o.rating;
        played = latest(played, o.playDate);
        skipped = latest(skipped, o.skipDate);
      }
      final fields = <String, Object?>{
        if (plays != keep.playCount) 'playedCount': plays,
        if (skips != keep.skipCount) 'skippedCount': skips,
        if (rating > 0 && rating != keep.rating) 'rating': rating,
        if (played != null && played != keep.playDate) 'playedDate': played.toUtc().toIso8601String(),
        if (skipped != null && skipped != keep.skipDate) 'skippedDate': skipped.toUtc().toIso8601String(),
      };
      if (fields.isNotEmpty) {
        await lib.updateTrack(keepId, fields);
        _log('Merged stats into ${_label(keep)}: now $plays plays.', LogLevel.success);
      }
    }
    await removeFromItunes(removeIds);
  }

  // Helpers --------------------------------------------------------------------

  static Map<String, Track> _locationIndex(Library library) => {
        for (final t in library.tracks)
          if (t.location != null) normPath(t.location!): t,
      };

  static String _label(Track t) => '"${t.displayName}"${t.artist == null ? '' : ' by ${t.artist}'}';

  void _log(String message, [LogLevel level = LogLevel.info]) {
    log.insert(0, LogEntry(message, level));
    if (log.length > 300) log.removeLast();
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    lib.itunesOpenedListeners.remove(_onItunesOpened);
    _debounce?.cancel();
    _schedule?.cancel();
    for (final w in _watchers) {
      w.cancel();
    }
    super.dispose();
  }
}
