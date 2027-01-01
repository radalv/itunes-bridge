// What goes on a phone: the songs of the selected playlists, where each one
// lives on the phone, the playlists as .m3u, and how phone stats merge back.
// No Flutter imports, so this runs in isolates and unit tests.

import 'dart:io';
import 'dart:isolate';

import '../folder_scan.dart' show extensionOf;
import '../models.dart';

/// Types an Android player can play. iTunes can't hold FLAC/OGG, but they
/// are harmless here. Protected AAC (.m4p) and videos are left out.
const syncAudioExtensions = {'mp3', 'm4a', 'm4b', 'aac', 'wav', 'aif', 'aiff', 'flac', 'ogg', 'opus'};

class ManifestEntry {
  ManifestEntry(this.track, this.source, this.path, this.size);
  final Track track;

  /// The file on the PC.
  final String source;

  /// Where it goes on the phone, relative to the music folder, with '/'.
  final String path;
  int size;
  int modifiedMs = 0;

  Map<String, Object?> toJson() => {
        'id': track.id,
        'path': path,
        'size': size,
        'modified': modifiedMs,
        'name': track.name,
        'artist': track.artist,
        'albumArtist': track.albumArtist,
        'album': track.album,
        'genre': track.genre,
        'sortName': ?track.sortName,
        'sortArtist': ?track.sortArtist,
        'sortAlbumArtist': ?track.sortAlbumArtist,
        'sortAlbum': ?track.sortAlbum,
        'year': track.year,
        'trackNumber': track.trackNumber,
        'discNumber': track.discNumber,
        'durationMs': track.durationMs,
        'rating': track.rating,
        'ratingComputed': track.ratingComputed,
        'playCount': track.playCount,
        'playDate': track.playDate?.toUtc().toIso8601String(),
        'skipCount': track.skipCount,
        'skipDate': track.skipDate?.toUtc().toIso8601String(),
      };
}

class ManifestPlaylist {
  ManifestPlaylist(this.playlist, this.file, this.trackIds);
  final Playlist playlist;
  final String file;
  final List<String> trackIds;

  String m3u(Map<String, ManifestEntry> byId) {
    final b = StringBuffer('#EXTM3U\n');
    for (final id in trackIds) {
      final e = byId[id];
      if (e == null) continue;
      final t = e.track;
      b.write('#EXTINF:${(t.durationMs / 1000).round()},${t.artist ?? ''} - ${t.displayName}\n${e.path}\n');
    }
    return b.toString();
  }

  Map<String, Object?> toJson(Map<String, ManifestEntry> byId) => {
        'id': playlist.id,
        'name': playlist.name,
        'smart': playlist.isSmart,
        'file': file,
        'trackIds': trackIds,
        'm3u': m3u(byId),
      };
}

class Manifest {
  Manifest(this.entries, this.playlists, this.skipped);
  final List<ManifestEntry> entries;
  final List<ManifestPlaylist> playlists;

  /// Reason -> number of songs left out.
  final Map<String, int> skipped;

  late final Map<String, ManifestEntry> byId = {for (final e in entries) e.track.id: e};

  int get totalBytes => entries.fold(0, (n, e) => n + e.size);
  int get skippedCount => skipped.values.fold(0, (n, v) => n + v);

  Map<String, Object?> toJson({required Map<String, Object?> header}) => {
        ...header,
        'tracks': [for (final e in entries) e.toJson()],
        'playlists': [for (final p in playlists) p.toJson(byId)],
        'skipped': skipped,
      };
}

/// Playlists to sync, with folders opened up into the playlists inside them.
List<Playlist> expandPlaylists(Library lib, List<String> ids) {
  final out = <Playlist>[];
  final seen = <String>{};
  void add(Playlist p) {
    if (!seen.add(p.id)) return;
    if (p.isFolder) {
      for (final c in lib.playlists.where((c) => c.parentId == p.id)) {
        add(c);
      }
    } else {
      out.add(p);
    }
  }

  for (final id in ids) {
    final p = lib.playlistById[id];
    if (p != null) add(p);
  }
  return out;
}

/// Builds the manifest from the library alone (sizes from iTunes' XML).
/// [statManifest] then checks the files on disk.
Manifest buildManifest(Library lib, List<String> playlistIds) {
  final playlists = expandPlaylists(lib, playlistIds);
  final ids = <String>{for (final p in playlists) ...p.trackIds};
  final skipped = <String, int>{};
  void skip(String why) => skipped[why] = (skipped[why] ?? 0) + 1;

  final chosen = <Track>[];
  for (final id in ids) {
    final t = lib.byId[id];
    if (t == null) continue;
    final loc = t.location;
    if (!t.isFile || loc == null || loc.isEmpty) {
      skip('not a file (stream or cloud)');
      continue;
    }
    final ext = extensionOf(loc);
    if (!syncAudioExtensions.contains(ext)) {
      skip('unsupported type (.$ext)');
      continue;
    }
    chosen.add(t);
  }

  // Paths are given out in id order so they stay the same from sync to sync.
  chosen.sort((a, b) => a.id.compareTo(b.id));
  final taken = <String>{};
  final entries = <ManifestEntry>[];
  for (final t in chosen) {
    final path = _unique(devicePathFor(t, extensionOf(t.location!)), taken);
    entries.add(ManifestEntry(t, t.location!, path, t.size ?? 0));
  }

  final included = {for (final e in entries) e.track.id};
  final files = <String>{};
  final lists = <ManifestPlaylist>[
    for (final p in playlists)
      if (!p.isMaster)
        ManifestPlaylist(p, _unique('${cleanName(p.name, 'Playlist')}.m3u', files),
            [for (final id in p.trackIds) if (included.contains(id)) id]),
  ];
  return Manifest(entries, lists, skipped);
}

/// Reads size and date of each file (in a background isolate) and drops songs
/// whose file is gone.
Future<Manifest> statManifest(Manifest m) async {
  final stats = await _statInIsolate([for (final e in m.entries) e.source]);
  final kept = <ManifestEntry>[];
  final skipped = Map.of(m.skipped);
  for (var i = 0; i < m.entries.length; i++) {
    final s = stats[i];
    if (s == null) {
      skipped['file missing'] = (skipped['file missing'] ?? 0) + 1;
      continue;
    }
    kept.add(m.entries[i]
      ..size = s[0]
      ..modifiedMs = s[1]);
  }
  final ids = {for (final e in kept) e.track.id};
  return Manifest(kept, [
    for (final p in m.playlists) ManifestPlaylist(p.playlist, p.file, [for (final id in p.trackIds) if (ids.contains(id)) id]),
  ], skipped);
}

Future<List<List<int>?>> _statInIsolate(List<String> sources) =>
    Isolate.run(() => statFiles(sources), debugName: 'sync-stat');

/// [size, modified ms] per file, or null when it isn't there.
List<List<int>?> statFiles(List<String> sources) => [
      for (final s in sources)
        () {
          try {
            final st = File(s).statSync();
            if (st.type != FileSystemEntityType.file) return null;
            return [st.size, st.modified.millisecondsSinceEpoch];
          } catch (_) {
            return null;
          }
        }(),
    ];

/// A name that is safe as one folder or file name on Android and Windows.
/// Leading dots are dropped too: Android hides those folders from players.
String cleanName(String? s, String fallback, {int max = 60}) {
  var v = (s ?? '').replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
  v = v.replaceAll(RegExp(r'^[. ]+'), '').replaceAll(RegExp(r'[. ]+$'), '');
  if (v.length > max) v = v.substring(0, max).trim();
  return v.isEmpty ? fallback : v;
}

/// "Album Artist/Album/1-03 Title.mp3" (disc only when > 1).
String devicePathFor(Track t, String ext) {
  final artistName = (t.albumArtist?.trim().isNotEmpty ?? false) ? t.albumArtist : t.artist;
  final artist = cleanName(artistName, 'Unknown Artist');
  final album = cleanName(t.album, 'Unknown Album');
  final n = t.trackNumber, d = t.discNumber;
  final prefix = n == null || n <= 0 ? '' : '${d != null && d > 1 ? '$d-' : ''}${n.toString().padLeft(2, '0')} ';
  final title = cleanName(t.name, 'Track ${t.id}', max: 80);
  return '$artist/$album/$prefix$title.$ext';
}

/// Adds " (2)", " (3)"... before the extension when the path is already used
/// (case-insensitive, as on Windows and most phone storage).
String _unique(String path, Set<String> taken) {
  var candidate = path;
  final dot = path.lastIndexOf('.');
  final stem = dot > path.lastIndexOf('/') ? path.substring(0, dot) : path;
  final ext = dot > path.lastIndexOf('/') ? path.substring(dot) : '';
  for (var i = 2; !taken.add(candidate.toLowerCase()); i++) {
    candidate = '$stem ($i)$ext';
  }
  return candidate;
}

// Phone stats --------------------------------------------------------------

class PhoneStat {
  const PhoneStat(this.id, {this.plays = 0, this.skips = 0, this.lastPlayed, this.lastSkipped, this.rating});
  final String id;
  final int plays, skips;
  final DateTime? lastPlayed, lastSkipped;

  /// Only set when the user rated the song on the phone.
  final int? rating;

  /// Returns null for a malformed entry.
  static PhoneStat? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'];
    if (id is! String || !RegExp(r'^[0-9A-Fa-f]{16}$').hasMatch(id)) return null;
    int count(Object? v) => v is int && v > 0 && v < 100000 ? v : 0;
    // iTunes keeps whole seconds.
    DateTime? date(Object? v) {
      final d = v is String ? DateTime.tryParse(v)?.toUtc() : null;
      return d?.subtract(Duration(microseconds: d.microsecondsSinceEpoch % Duration.microsecondsPerSecond));
    }
    final r = j['rating'];
    return PhoneStat(
      id.toUpperCase(),
      plays: count(j['plays']),
      skips: count(j['skips']),
      lastPlayed: date(j['lastPlayed']),
      lastSkipped: date(j['lastSkipped']),
      rating: r is int && r >= 0 && r <= 100 && r % 10 == 0 ? r : null,
    );
  }
}

/// The iTunes fields to write for one phone entry: counts are added, dates
/// kept when newer, a phone rating wins. Null when nothing changes.
Map<String, Object?>? mergePhoneStat(Track t, PhoneStat s) {
  final f = <String, Object?>{};
  final now = DateTime.now().toUtc().add(const Duration(days: 1));
  bool newer(DateTime? phone, DateTime? pc) => phone != null && phone.isBefore(now) && (pc == null || phone.isAfter(pc));

  if (s.plays > 0) f['playedCount'] = t.playCount + s.plays;
  if (newer(s.lastPlayed, t.playDate)) f['playedDate'] = s.lastPlayed!.toIso8601String();
  if (s.skips > 0) f['skippedCount'] = t.skipCount + s.skips;
  if (newer(s.lastSkipped, t.skipDate)) f['skippedDate'] = s.lastSkipped!.toIso8601String();
  if (s.rating != null && (s.rating != t.rating || t.ratingComputed)) f['rating'] = s.rating;
  return f.isEmpty ? null : f;
}
