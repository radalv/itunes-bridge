// App state: the loaded library, what the user is looking at, and the link to iTunes.
//
// "Live" library: the XML file is watched, and whenever iTunes rewrites it the
// library is reloaded in the background and every view updates without a refresh.
// Changes the app makes go through iTunes and show up immediately; they are kept
// as overrides until an XML export newer than the change arrives.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'bridge.dart';
import 'models.dart';
import 'xml_library.dart';

enum SortField { name, artist, album, genre, time, rating, plays, lastPlayed, skips, dateAdded }

enum ItunesLink { disconnected, connecting, connected }

/// A change made through iTunes that the XML file may not show yet.
/// [fields] is the full track as iTunes reported it after the change.
class _Override {
  _Override(this.fields, this.at, {this.deleted = false});
  final Map<String, Object?> fields;
  final DateTime at; // UTC
  final bool deleted;
}

/// A playlist change made through iTunes that the XML file may not show yet.
class _PlaylistOverride {
  _PlaylistOverride(this.fields, this.at, {this.deleted = false});

  /// id, name, parentId, trackIds as iTunes reported them after the change.
  final Map<String, Object?> fields;
  final DateTime at; // UTC
  final bool deleted;

  Map<String, Object?> toJson() => {'at': at.toIso8601String(), 'fields': fields, 'deleted': deleted};
}

enum MainView { library, folderWatch, missing, duplicates, devices }

/// Result of adding files to iTunes.
class AddResult {
  AddResult(this.added, this.failed);
  final List<Track> added;
  final Map<String, String> failed; // path -> reason
}

class LibraryController extends ChangeNotifier {
  LibraryController({required this.bridge, String? xmlPath}) : xmlPath = xmlPath ?? defaultXmlPath();

  final ItunesBridge bridge;
  String xmlPath;

  static String defaultXmlPath() =>
      '${Platform.environment['USERPROFILE']}\\Music\\iTunes\\iTunes Music Library.xml';

  // Library --------------------------------------------------------------
  Library? library;
  Object? loadError;
  bool loading = false;
  DateTime? loadedAt;

  // iTunes link ------------------------------------------------------------
  ItunesLink link = ItunesLink.disconnected;
  String? itunesVersion;
  String? lastBackupPath;

  /// How far iTunes' scripting interface is off when it converts dates to and
  /// from local time (iTunes 10.7 on UTC-4 reports times one hour late).
  /// Measured on connect by comparing it with the XML, which stores UTC.
  Duration comClockSkew = Duration.zero;
  int comClockSamples = 0;

  // View -------------------------------------------------------------------
  String? selectedPlaylistId; // null = whole library
  String? selectedTrackId;

  /// All selected songs (Ctrl- and Shift-click); [selectedTrackId] is the last clicked.
  Set<String> selectedIds = {};
  String search = '';
  SortField? sortField = SortField.artist; // null = playlist order
  bool sortAscending = true;
  List<Track> view = const [];

  final _overrides = <String, _Override>{};
  final _playlistOverrides = <String, _PlaylistOverride>{};
  StreamSubscription<FileSystemEvent>? _watch;
  Timer? _debounce;
  bool _reloadQueued = false;
  bool _disposed = false;

  Playlist? get selectedPlaylist => selectedPlaylistId == null ? null : library?.playlistById[selectedPlaylistId];
  Track? get selectedTrack => selectedTrackId == null ? null : library?.byId[selectedTrackId];

  // Waiting for iTunes ---------------------------------------------------------
  // Work nobody is watching (a phone's plays, new files in a watched folder)
  // never starts iTunes: it waits until iTunes is open. And the app lets go of
  // iTunes when it has nothing to do, so quitting iTunes doesn't warn about
  // a program using its scripting interface.

  /// Whether iTunes is running, as last checked by the app (null = not known;
  /// treated as open so nothing waits forever).
  bool? itunesOpen;

  /// Called each time iTunes opens.
  final itunesOpenedListeners = <void Function()>[];

  /// Stat changes waiting for iTunes: song id -> fields (bridge names, final values).
  final _queued = <String, Map<String, Object?>>{};
  int get queuedCount => _queued.length;

  /// How long the link to iTunes stays up with nothing to do.
  static const idleRelease = Duration(seconds: 20);
  Timer? _idle;

  static File? queueFileForTests;
  static File get _queueFile =>
      queueFileForTests ?? File('${Platform.environment['APPDATA']}\\MusicSync\\waiting-for-itunes.json');

  void _loadQueued() {
    try {
      final f = _queueFile;
      if (!f.existsSync()) return;
      (jsonDecode(f.readAsStringSync()) as Map<String, Object?>)
          .forEach((id, v) => _queued[id] = Map<String, Object?>.from(v as Map));
    } catch (_) {}
  }

  void _saveQueued() {
    try {
      final f = _queueFile;
      if (_queued.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(_queued));
    } catch (_) {}
  }

  /// The app's iTunes check reports here.
  void setItunesOpen(bool open) {
    if (open == itunesOpen) return;
    final wasKnown = itunesOpen != null;
    itunesOpen = open;
    if (!open) {
      _idle?.cancel();
      link = ItunesLink.disconnected;
      if (bridge.isRunning) unawaited(bridge.call('disconnect').then((_) {}, onError: (Object _) {}));
    }
    _notify();
    if (open && (wasKnown || _queued.isNotEmpty)) {
      for (final l in List.of(itunesOpenedListeners)) {
        l();
      }
    }
  }

  /// Like [updateTrack], but when iTunes is closed the change waits for it
  /// (shown in the app at once, written when iTunes opens).
  Future<void> updateTrackWhenOpen(String id, Map<String, Object?> fields) async {
    if (itunesOpen != false) return updateTrack(id, fields);
    _queued[id] = {...?_queued[id], ...fields};
    _saveQueued();
    library?.byId[id]?.applyBridge(fields);
    _rebuildView();
    _notify();
  }

  /// Writes the waiting changes to iTunes; returns how many songs were saved.
  /// Stops at the first failure (the rest keep waiting).
  Future<int> flushQueued() async {
    var done = 0;
    for (final id in _queued.keys.toList()) {
      if (library?.byId[id] == null) {
        _queued.remove(id);
        continue;
      }
      try {
        await updateTrack(id, _queued[id]!);
      } catch (e) {
        debugPrint('Waiting change for $id not saved yet: $e');
        break;
      }
      _queued.remove(id);
      done++;
    }
    _saveQueued();
    _notify();
    return done;
  }

  /// Restarts the countdown to letting go of iTunes.
  void _touchLink() {
    _idle?.cancel();
    _idle = Timer(idleRelease, () async {
      if (link != ItunesLink.connected) return;
      if (!bridge.idle) return _touchLink();
      try {
        await bridge.call('disconnect');
      } catch (_) {}
      link = ItunesLink.disconnected;
      _notify();
    });
  }

  Future<void> start() async {
    _loadQueued();
    _loadSavedOverrides();
    _loadSavedPlaylistOverrides();
    await load();
    _startWatching();
  }

  // Changes made through iTunes are remembered on disk until iTunes writes an
  // XML file that includes them (iTunes 10.7 can take minutes), so restarting
  // the app never shows older values.

  /// Tests point this elsewhere so they never touch the real file.
  static File? overridesFileForTests;

  static File get _overridesFile =>
      overridesFileForTests ?? File('${Platform.environment['APPDATA']}\\MusicSync\\pending-changes.json');

  void _loadSavedOverrides() {
    try {
      final f = _overridesFile;
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      data.forEach((id, v) {
        final m = v as Map<String, Object?>;
        final at = DateTime.tryParse(m['at'] as String? ?? '');
        if (at != null) {
          _overrides[id] = _Override(Map<String, Object?>.from(m['fields'] as Map), at, deleted: m['deleted'] == true);
        }
      });
    } catch (_) {
      // A damaged file only means slightly stale values until the next XML export.
    }
  }

  static File? playlistOverridesFileForTests;

  static File get _playlistOverridesFile =>
      playlistOverridesFileForTests ??
      File('${Platform.environment['APPDATA']}\\MusicSync\\pending-playlists.json');

  void _loadSavedPlaylistOverrides() {
    try {
      final f = _playlistOverridesFile;
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      data.forEach((id, v) {
        final m = v as Map<String, Object?>;
        final at = DateTime.tryParse(m['at'] as String? ?? '');
        if (at != null) {
          _playlistOverrides[id] =
              _PlaylistOverride(Map<String, Object?>.from(m['fields'] as Map), at, deleted: m['deleted'] == true);
        }
      });
    } catch (_) {}
  }

  void _savePlaylistOverrides() {
    try {
      final f = _playlistOverridesFile;
      if (_playlistOverrides.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({for (final e in _playlistOverrides.entries) e.key: e.value.toJson()}));
    } catch (_) {}
  }

  void _saveOverrides() {
    try {
      final f = _overridesFile;
      if (_overrides.isEmpty) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode({
        for (final e in _overrides.entries)
          e.key: {'at': e.value.at.toIso8601String(), 'fields': e.value.fields, 'deleted': e.value.deleted},
      }));
    } catch (_) {}
  }

  // Loading ----------------------------------------------------------------

  Future<void> load() async {
    if (loading) {
      _reloadQueued = true;
      return;
    }
    loading = true;
    _notify();
    try {
      Library lib;
      try {
        lib = await loadLibraryXml(xmlPath);
      } catch (_) {
        if (!File(xmlPath).existsSync()) rethrow;
        // iTunes may have been half-way through writing the file. Try once more.
        await Future<void>.delayed(const Duration(seconds: 2));
        lib = await loadLibraryXml(xmlPath);
      }
      _applyOverrides(lib);
      library = lib;
      loadError = null;
      loadedAt = DateTime.now();
      if (selectedPlaylistId != null && !lib.playlistById.containsKey(selectedPlaylistId)) {
        selectedPlaylistId = null;
      }
      if (selectedTrackId != null && !lib.byId.containsKey(selectedTrackId)) selectedTrackId = null;
      _rebuildView();
    } catch (e) {
      loadError = e;
    } finally {
      loading = false;
      _notify();
      if (_reloadQueued) {
        _reloadQueued = false;
        unawaited(load());
      }
    }
  }

  void _applyOverrides(Library lib) {
    final exported = lib.exportedAt;
    // Keep a change until an XML written after it arrives; give up after a week.
    final cutoff = DateTime.now().toUtc().subtract(const Duration(days: 7));
    final before = _overrides.length;
    _overrides.removeWhere((_, o) => o.at.isBefore(cutoff) || (exported != null && exported.isAfter(o.at)));
    if (_overrides.length != before) _saveOverrides();
    _overrides.forEach((id, o) {
      if (o.deleted) {
        lib.removeTrack(id);
      } else if (lib.byId[id] case final t?) {
        t.applyBridge(o.fields);
      } else if (o.fields['id'] == id) {
        lib.addTrack(Track.fromBridge(o.fields)); // added, not in the XML yet
      }
    });
    // Waiting changes are newer than anything iTunes has.
    _queued.forEach((id, fields) => lib.byId[id]?.applyBridge(fields));
    final pBefore = _playlistOverrides.length;
    _playlistOverrides.removeWhere((_, o) => o.at.isBefore(cutoff) || (exported != null && exported.isAfter(o.at)));
    if (_playlistOverrides.length != pBefore) _savePlaylistOverrides();
    _playlistOverrides.forEach((id, o) => _applyPlaylist(lib, id, o.fields, deleted: o.deleted));
  }

  static void _applyPlaylist(Library lib, String id, Map<String, Object?> fields, {bool deleted = false}) {
    if (deleted) {
      lib.removePlaylist(id);
      return;
    }
    final ids = (fields['trackIds'] as List?)?.cast<String>().toList();
    final existing = lib.playlistById[id];
    if (existing != null) {
      if (fields['name'] case final String name) existing.name = name;
      if (ids != null) existing.trackIds = ids;
    } else {
      lib.addPlaylist(Playlist(
        id: id,
        name: fields['name'] as String? ?? 'Playlist',
        parentId: fields['parentId'] as String?,
        trackIds: ids ?? [],
      ));
    }
  }

  void _startWatching() {
    _watch?.cancel();
    final file = File(xmlPath);
    final dir = file.parent;
    if (!dir.existsSync()) return;
    final name = xmlPath.split('\\').last.toLowerCase();
    bool matches(String path) => path.split('\\').last.toLowerCase() == name;
    _watch = dir.watch().listen((e) {
      if (matches(e.path) || (e is FileSystemMoveEvent && e.destination != null && matches(e.destination!))) {
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 1500), load);
      }
    }, onError: (_) {});
  }

  // View -------------------------------------------------------------------

  MainView mainView = MainView.library;

  void showView(MainView v) {
    if (mainView == v) return;
    mainView = v;
    _notify();
  }

  void selectPlaylist(String? id) {
    mainView = MainView.library;
    if (id == selectedPlaylistId) {
      _notify();
      return;
    }
    selectedPlaylistId = id;
    sortField = id == null ? SortField.artist : null;
    sortAscending = true;
    _rebuildView();
    _notify();
  }

  /// Plain click: just this song. [toggle] (Ctrl) adds or removes it;
  /// [range] (Shift) selects from the last clicked song to this one.
  void selectTrack(String? id, {bool toggle = false, bool range = false}) {
    if (id == null) {
      selectedIds = {};
    } else if (range && selectedTrackId != null) {
      final a = view.indexWhere((t) => t.id == selectedTrackId);
      final b = view.indexWhere((t) => t.id == id);
      if (a >= 0 && b >= 0) {
        final (lo, hi) = a < b ? (a, b) : (b, a);
        selectedIds = {...selectedIds, for (var i = lo; i <= hi; i++) view[i].id};
        _notify();
        return;
      }
      selectedIds = {id};
    } else if (toggle) {
      selectedIds = {...selectedIds};
      if (!selectedIds.remove(id)) selectedIds.add(id);
    } else {
      selectedIds = {id};
    }
    selectedTrackId = id;
    _notify();
  }

  void selectAll() {
    selectedIds = {for (final t in view) t.id};
    if (view.isNotEmpty) selectedTrackId ??= view.first.id;
    _notify();
  }

  /// Selected songs in the order they are shown.
  List<String> get selectedInViewOrder => [
        for (final t in view)
          if (selectedIds.contains(t.id)) t.id,
      ];

  /// Songs can be dragged into a new order only when the list shows the
  /// playlist's own order (not sorted, not filtered).
  bool get canReorder => selectedPlaylist?.editable == true && sortField == null && search.trim().isEmpty;

  void setSearch(String text) {
    search = text;
    _rebuildView();
    _notify();
  }

  /// Click on a column header: ascending, then descending, then (in a playlist) back to playlist order.
  void sortBy(SortField field) {
    if (sortField != field) {
      sortField = field;
      sortAscending = true;
    } else if (sortAscending) {
      sortAscending = false;
    } else if (selectedPlaylistId != null) {
      sortField = null;
    } else {
      sortAscending = true;
    }
    _rebuildView();
    _notify();
  }

  void _rebuildView() {
    final lib = library;
    if (lib == null) {
      view = const [];
      return;
    }
    final pl = selectedPlaylist;
    Iterable<Track> source = pl == null ? lib.tracks : pl.trackIds.map((id) => lib.byId[id]).whereType<Track>();

    final words = search.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isNotEmpty) {
      source = source.where((t) {
        final hay = '${t.name ?? ''}\u0001${t.artist ?? ''}\u0001${t.albumArtist ?? ''}\u0001'
                '${t.album ?? ''}\u0001${t.genre ?? ''}'
            .toLowerCase();
        return words.every(hay.contains);
      });
    }

    final list = source.toList();
    final field = sortField;
    if (field != null) {
      final cmp = _comparator(field);
      list.sort(sortAscending ? cmp : (a, b) => cmp(b, a));
    }
    view = list;
  }

  static int _str(String? a, String? b) {
    final ea = a == null || a.isEmpty, eb = b == null || b.isEmpty;
    if (ea || eb) return ea == eb ? 0 : (ea ? 1 : -1); // blanks last
    return a.toLowerCase().compareTo(b.toLowerCase());
  }

  static int _date(DateTime? a, DateTime? b) =>
      a == null ? (b == null ? 0 : -1) : (b == null ? 1 : a.compareTo(b));

  static int _albumOrder(Track a, Track b) {
    var c = _str(a.album, b.album);
    if (c == 0) c = (a.discNumber ?? 0).compareTo(b.discNumber ?? 0);
    if (c == 0) c = (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0);
    if (c == 0) c = _str(a.name, b.name);
    return c;
  }

  static int Function(Track, Track) _comparator(SortField f) => switch (f) {
        SortField.name => (a, b) => _str(a.name, b.name),
        SortField.artist => (a, b) {
            final c = _str(a.artist, b.artist);
            return c != 0 ? c : _albumOrder(a, b);
          },
        SortField.album => _albumOrder,
        SortField.genre => (a, b) {
            final c = _str(a.genre, b.genre);
            return c != 0 ? c : _str(a.artist, b.artist);
          },
        SortField.time => (a, b) => a.durationMs.compareTo(b.durationMs),
        SortField.rating => (a, b) => a.rating.compareTo(b.rating),
        SortField.plays => (a, b) => a.playCount.compareTo(b.playCount),
        SortField.lastPlayed => (a, b) => _date(a.playDate, b.playDate),
        SortField.skips => (a, b) => a.skipCount.compareTo(b.skipCount),
        SortField.dateAdded => (a, b) => _date(a.dateAdded, b.dateAdded),
      };

  // iTunes -----------------------------------------------------------------

  Future<void> ensureConnected() async {
    _touchLink();
    if (link == ItunesLink.connected && bridge.isRunning) return;
    link = ItunesLink.connecting;
    _notify();
    try {
      final s = await bridge.connect();
      itunesVersion = s['version'] as String?;
      final reported = s['libraryXmlPath'];
      if (reported is String && reported.toLowerCase() != xmlPath.toLowerCase()) {
        xmlPath = reported;
        _startWatching();
        unawaited(load());
      }
      if (comClockSamples == 0) await _calibrateClock();
      link = ItunesLink.connected;
      _touchLink();
    } catch (_) {
      link = ItunesLink.disconnected;
      rethrow;
    } finally {
      _notify();
    }
  }

  /// Compares last-played times from iTunes (COM) with the XML for a spread of
  /// songs and keeps the most common difference, rounded to 15 minutes.
  Future<void> _calibrateClock() async {
    final lib = library;
    if (lib == null) return;
    final played = lib.tracks.where((t) => t.playDate != null).toList();
    if (played.isEmpty) return;
    final step = (played.length / 30).ceil().clamp(1, played.length);
    final sample = [for (var i = 0; i < played.length; i += step) played[i]];
    final result = (await bridge.call('get_tracks', {'ids': [for (final t in sample) t.id]})) as List;
    final counts = <int, int>{};
    for (final raw in result) {
      final m = raw as Map<String, Object?>;
      final com = DateTime.tryParse(m['playedDate'] as String? ?? '');
      final xml = lib.byId[m['id']]?.playDate;
      if (com == null || xml == null) continue;
      final quarter = (com.difference(xml).inMinutes / 15).round() * 15;
      counts[quarter] = (counts[quarter] ?? 0) + 1;
    }
    if (counts.isEmpty) return;
    final best = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
    final total = counts.values.fold<int>(0, (s, n) => s + n);
    // Trust it only if most songs agree (songs played since the XML was written won't).
    if (best.value * 2 > total) {
      comClockSkew = Duration(minutes: best.key);
      comClockSamples = best.value;
    }
  }

  String? _shiftIso(Object? iso, Duration by) {
    final d = iso is String ? DateTime.tryParse(iso) : null;
    return d?.add(by).toUtc().toIso8601String();
  }

  /// iTunes' date setters don't use the same clock as its getters, so writes
  /// get their own correction, checked by reading each written date back.
  Duration comWriteSkew = Duration.zero;

  /// Dates going to iTunes: add the write correction so iTunes stores the intended time.
  Map<String, Object?> _toItunes(Map<String, Object?> fields) => {
        for (final e in fields.entries)
          e.key: (e.key == 'playedDate' || e.key == 'skippedDate') ? _shiftIso(e.value, comWriteSkew) : e.value,
      };

  /// How far each written date landed from the intended one (after the read
  /// correction). Only whole quarter hours under a day count as clock errors.
  Duration? _dateError(Map<String, Object?> intended, Map<String, Object?> stored) {
    for (final key in const ['playedDate', 'skippedDate']) {
      final want = intended[key] is String ? DateTime.tryParse(intended[key] as String) : null;
      final got = stored[key] is String ? DateTime.tryParse(stored[key] as String) : null;
      if (want == null || got == null) continue;
      // iTunes keeps whole seconds, so round to minutes before judging.
      final minutes = (got.difference(want).inSeconds / 60).round();
      if (minutes != 0 && minutes % 15 == 0 && minutes.abs() <= 14 * 60) return Duration(minutes: minutes);
    }
    return null;
  }

  /// Dates coming from iTunes: remove the skew.
  Map<String, Object?> _fromItunes(Map<String, Object?> track) => {
        for (final e in track.entries)
          e.key: (e.key == 'playedDate' || e.key == 'skippedDate' || e.key == 'dateAdded')
              ? _shiftIso(e.value, -comClockSkew)
              : e.value,
      };

  /// Writes stat fields to iTunes (bridge field names: rating, playedCount,
  /// playedDate, skippedCount, skippedDate, enabled). Updates views at once.
  Future<void> updateTrack(String id, Map<String, Object?> fields) async {
    await ensureConnected();
    Map<String, Object?> result;
    try {
      result = await bridge.setTrack(id, _toItunes(fields));
    } on BridgeException catch (e) {
      if (!_lostItunes(e)) rethrow;
      // iTunes was closed since we connected: reconnect once and retry.
      link = ItunesLink.disconnected;
      try {
        await bridge.call('disconnect');
      } catch (_) {}
      await ensureConnected();
      result = await bridge.setTrack(id, _toItunes(fields));
    }
    result = _fromItunes(result);
    // iTunes' setter shifts dates by a season-dependent amount (an hour in some
    // months, none in others), so check where the date landed and write again
    // with the difference taken off. The last correction is the next first guess.
    for (var attempt = 0; attempt < 2; attempt++) {
      final error = _dateError(fields, result);
      if (error == null) break;
      comWriteSkew -= error;
      debugPrint('iTunes stored the date $error off; write correction is now $comWriteSkew');
      final backup = result['backupPath'];
      result = _fromItunes(await bridge.setTrack(id, _toItunes(fields)));
      if (backup != null) result['backupPath'] ??= backup;
    }
    library?.byId[id]?.applyBridge(result);
    _overrides[id] = _Override(Map.of(result), DateTime.now().toUtc());
    _saveOverrides();
    if (result['backupPath'] case final String path) lastBackupPath = path;
    _rebuildView();
    _notify();
  }

  /// Runs a bridge call, reconnecting once if iTunes was closed meanwhile.
  Future<T> _withItunes<T>(Future<T> Function() action) async {
    await ensureConnected();
    try {
      return await action();
    } on BridgeException catch (e) {
      if (!_lostItunes(e)) rethrow;
      link = ItunesLink.disconnected;
      try {
        await bridge.call('disconnect');
      } catch (_) {}
      await ensureConnected();
      return action();
    }
  }

  void _remember(String id, Map<String, Object?> track, {bool deleted = false}) {
    _overrides[id] = _Override(Map.of(track), DateTime.now().toUtc(), deleted: deleted);
    if (track['backupPath'] case final String path) lastBackupPath = path;
  }

  /// Adds files to iTunes. Songs appear in the app right away.
  Future<AddResult> addFiles(List<String> paths) async {
    final added = <Track>[];
    final failed = <String, String>{};
    if (paths.isEmpty) return AddResult(added, failed);
    final results = await _withItunes(() => bridge.call('add_files', {'paths': paths}, const Duration(minutes: 10)));
    final ids = <String>[];
    for (final raw in results as List) {
      final r = raw as Map<String, Object?>;
      final path = r['path'] as String? ?? '?';
      final trackIds = (r['trackIds'] as List?)?.cast<String>() ?? const [];
      if (r['error'] != null) {
        failed[path] = r['error'] as String;
      } else if (trackIds.isEmpty) {
        failed[path] = 'iTunes did not add it (unsupported or damaged file?)';
      } else {
        ids.addAll(trackIds);
      }
    }
    if (ids.isNotEmpty) {
      final tracks = await bridge.call('get_tracks', {'ids': ids}) as List;
      for (final raw in tracks) {
        final m = _fromItunes(raw as Map<String, Object?>);
        if (m['error'] != null || m['id'] is! String) continue;
        final t = Track.fromBridge(m);
        library?.addTrack(t);
        _remember(t.id, m);
        added.add(t);
      }
      _saveOverrides();
      _rebuildView();
      _notify();
    }
    return AddResult(added, failed);
  }

  /// Points a song at its file's new location, keeping its stats.
  Future<void> relocateTrack(String id, String newPath) async {
    final r = _fromItunes((await _withItunes(() => bridge.call('relocate_track', {'id': id, 'path': newPath})))
        as Map<String, Object?>);
    library?.byId[id]?.applyBridge(r);
    _remember(id, r);
    _saveOverrides();
    _rebuildView();
    _notify();
  }

  /// Removes songs from the iTunes library. Files on disk are not touched.
  /// Returns the ids that could not be removed, with the reason.
  Future<Map<String, String>> removeTracks(List<String> ids) async {
    final failed = <String, String>{};
    await ensureConnected();
    for (final id in ids) {
      try {
        await _withItunes(() => bridge.call('delete_track', {'id': id, 'confirm': true}));
        library?.removeTrack(id);
        _remember(id, {'id': id}, deleted: true);
        if (selectedTrackId == id) selectedTrackId = null;
      } on BridgeException catch (e) {
        failed[id] = e.message;
      }
    }
    _saveOverrides();
    _rebuildView();
    _notify();
    return failed;
  }

  // Playlists --------------------------------------------------------------

  /// Reads the current songs of smart playlists straight from iTunes, since
  /// its XML file can be minutes behind (a rating just sent from a phone
  /// changes them at once in iTunes). Only asks when iTunes is already open;
  /// otherwise, or if anything fails, the XML's lists stay. Returns how many
  /// playlists were refreshed.
  Future<int> refreshSmartPlaylists(Iterable<String> ids) async {
    final lib = library;
    if (lib == null) return 0;
    final smart = [
      for (final id in ids)
        if (lib.playlistById[id] case final p? when p.isSmart) p,
    ];
    if (smart.isEmpty) return 0;
    var refreshed = 0;
    try {
      if (link != ItunesLink.connected) {
        final s = await bridge.status();
        if (s['itunesRunning'] != true) return 0;
      }
      await ensureConnected();
      for (final p in smart) {
        final r = await bridge.call('playlist_tracks', {'id': p.id}) as Map;
        p.trackIds = (r['ids'] as List).cast<String>().toList();
        refreshed++;
      }
    } catch (e) {
      debugPrint('Could not read smart playlists from iTunes: $e');
    }
    if (refreshed > 0) {
      _rebuildView();
      _notify();
    }
    return refreshed;
  }

  void _rememberPlaylist(Map<String, Object?> r, {bool deleted = false}) {
    final id = r['id'] as String;
    _playlistOverrides[id] = _PlaylistOverride(
      {for (final e in r.entries) if (e.key != 'backupPath') e.key: e.value},
      DateTime.now().toUtc(),
      deleted: deleted,
    );
    _savePlaylistOverrides();
    if (r['backupPath'] case final String path) lastBackupPath = path;
    final lib = library;
    if (lib != null) _applyPlaylist(lib, id, r, deleted: deleted);
    if (deleted && selectedPlaylistId == id) selectedPlaylistId = null;
    _rebuildView();
    _notify();
  }

  /// Makes the playlist hold exactly [trackIds], in that order.
  Future<void> setPlaylistTracks(String playlistId, List<String> trackIds) async {
    final r = await _withItunes(() => bridge.call('playlist_set', {'id': playlistId, 'trackIds': trackIds}));
    _rememberPlaylist(Map<String, Object?>.from(r as Map));
  }

  /// Adds songs at the end, skipping ones already in the playlist (like
  /// iTunes' "Skip" when it asks about duplicates). Returns how many were added.
  Future<int> addToPlaylist(String playlistId, List<String> ids) async {
    final p = library?.playlistById[playlistId];
    if (p == null) return 0;
    final have = p.trackIds.toSet();
    final add = [for (final id in ids.toSet()) if (!have.contains(id)) id];
    if (add.isEmpty) return 0;
    await setPlaylistTracks(playlistId, [...p.trackIds, ...add]);
    return add.length;
  }

  /// Takes songs out of the playlist. They stay in the library.
  Future<void> removeFromPlaylist(String playlistId, Iterable<String> ids) async {
    final p = library?.playlistById[playlistId];
    if (p == null) return;
    final gone = ids.toSet();
    await setPlaylistTracks(playlistId, [for (final id in p.trackIds) if (!gone.contains(id)) id]);
    selectedIds = selectedIds.difference(gone);
    if (gone.contains(selectedTrackId)) selectedTrackId = null;
    _notify();
  }

  /// Moves songs so they sit just before [beforeId] (or at the end when null).
  Future<void> movePlaylistTracks(String playlistId, List<String> ids, String? beforeId) async {
    final p = library?.playlistById[playlistId];
    if (p == null) return;
    final moving = ids.toSet();
    if (beforeId != null && moving.contains(beforeId)) return;
    final rest = [for (final id in p.trackIds) if (!moving.contains(id)) id];
    final at = beforeId == null ? rest.length : rest.indexOf(beforeId);
    final ordered = [for (final id in p.trackIds) if (moving.contains(id)) id];
    rest.insertAll(at < 0 ? rest.length : at, ordered);
    await setPlaylistTracks(playlistId, rest);
  }

  /// Creates a playlist (inside [parentId] when that is a folder), optionally
  /// with songs. Returns its id.
  Future<String> createPlaylist(String name, {String? parentId, List<String> trackIds = const []}) async {
    final r = Map<String, Object?>.from(await _withItunes(
        () => bridge.call('playlist_create', {'name': name, 'parentId': parentId})) as Map);
    _rememberPlaylist(r);
    final id = r['id'] as String;
    if (trackIds.isNotEmpty) await setPlaylistTracks(id, trackIds.toSet().toList());
    return id;
  }

  Future<void> renamePlaylist(String id, String name) async {
    final r = await _withItunes(() => bridge.call('playlist_rename', {'id': id, 'name': name}));
    _rememberPlaylist(Map<String, Object?>.from(r as Map));
  }

  /// Deletes the playlist. Its songs stay in the library.
  Future<void> deletePlaylist(String id) async {
    final r = await _withItunes(() => bridge.call('playlist_delete', {'id': id, 'confirm': true}));
    _rememberPlaylist(Map<String, Object?>.from(r as Map), deleted: true);
  }

  static bool _lostItunes(BridgeException e) =>
      const ['0x800706BA', '0x800706BE', '0x80010108', '0x80010012', 'Not connected']
          .any(e.message.contains);

  // Lifecycle --------------------------------------------------------------

  Future<void> shutdown() async {
    _debounce?.cancel();
    _idle?.cancel();
    await _watch?.cancel();
    await bridge.shutdown();
    link = ItunesLink.disconnected;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _idle?.cancel();
    _watch?.cancel();
    super.dispose();
  }
}
