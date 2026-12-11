// Folder-watch logic with no Flutter or iTunes dependencies, so it can run in a
// background isolate and be unit tested:
//  * walking watched folders for music files
//  * finding library songs whose file is gone (and telling those apart from
//    songs on a drive that just isn't connected)
//  * matching moved/renamed files to their old library entries
//  * finding duplicate songs

import 'dart:io';
import 'dart:isolate';

import 'models.dart';

/// Lower-case, backslashes, no trailing backslash: the form used for comparisons.
String normPath(String p) {
  var s = p.replaceAll('/', r'\').toLowerCase();
  while (s.length > 3 && s.endsWith(r'\')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

String baseName(String p) => p.replaceAll('/', r'\').split(r'\').last;

String extensionOf(String p) {
  final name = baseName(p);
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? '' : name.substring(dot + 1).toLowerCase();
}

/// "E:\Musica\x.mp3" -> "e:\"; "\\server\share\x" -> "\\server\share"
String driveRoot(String p) {
  final s = normPath(p);
  if (s.startsWith(r'\\')) {
    final parts = s.substring(2).split(r'\');
    return parts.length >= 2 ? '\\\\${parts[0]}\\${parts[1]}' : s;
  }
  return s.length >= 2 && s[1] == ':' ? '${s.substring(0, 2)}\\' : s;
}

bool isUnder(String path, String folder) {
  final p = normPath(path), f = normPath(folder);
  return p == f || p.startsWith(f.endsWith(r'\') ? f : '$f\\');
}

class ScanFile {
  const ScanFile(this.path, this.size);
  final String path;
  final int size;
}

class ScanResult {
  ScanResult(this.files, this.errors, this.folderCount, this.missingRoots);
  final List<ScanFile> files;
  final List<String> errors;
  final int folderCount;

  /// Watched folders that don't exist right now (e.g. drive not connected).
  final List<String> missingRoots;
}

/// Walks the watched folders. One unreadable sub-folder doesn't stop the scan.
Future<ScanResult> scanFolders(List<String> roots, List<String> extensions, List<String> excludes) =>
    Isolate.run(() => scanFoldersSync(roots, extensions, excludes), debugName: 'folder-scan');

ScanResult scanFoldersSync(List<String> roots, List<String> extensions, List<String> excludes) {
  final exts = extensions.map((e) => e.toLowerCase()).toSet();
  final excluded = excludes.map(normPath).toList();
  bool isExcluded(String p) => excluded.any((x) => isUnder(p, x));

  final files = <ScanFile>[];
  final errors = <String>[];
  final missing = <String>[];
  final seen = <String>{};
  var folders = 0;

  for (final root in roots) {
    if (!Directory(root).existsSync()) {
      missing.add(root);
      continue;
    }
    final stack = <Directory>[Directory(root)];
    while (stack.isNotEmpty) {
      final dir = stack.removeLast();
      if (isExcluded(dir.path) || !seen.add(normPath(dir.path))) continue;
      folders++;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (e) {
        errors.add('${dir.path}: $e');
        continue;
      }
      for (final e in entries) {
        final name = baseName(e.path);
        if (name.startsWith('.') || name.startsWith(r'$')) continue; // hidden, $RECYCLE.BIN
        if (e is Directory) {
          stack.add(e);
        } else if (e is File && exts.contains(extensionOf(name)) && !isExcluded(e.path)) {
          try {
            files.add(ScanFile(e.path, e.lengthSync()));
          } catch (_) {
            // vanished or locked between listing and stat: picked up next time
          }
        }
      }
    }
  }
  return ScanResult(files, errors, folders, missing);
}

/// Minimal track info passed into isolates.
class TrackRef {
  const TrackRef(this.id, this.location, this.size);
  final String id;
  final String? location;
  final int? size;
}

List<TrackRef> fileTrackRefs(Library lib) => [
      for (final t in lib.tracks)
        if (t.isFile) TrackRef(t.id, t.location, t.size),
    ];

class MissingCheck {
  MissingCheck(this.missingIds, this.unavailableIds, this.unavailableRoots);

  /// Songs whose file is gone although its drive is connected.
  final List<String> missingIds;

  /// Songs on a drive or network share that isn't available right now.
  /// These are never treated as missing.
  final List<String> unavailableIds;
  final List<String> unavailableRoots;
}

Future<MissingCheck> checkMissing(List<TrackRef> refs) =>
    Isolate.run(() => checkMissingSync(refs), debugName: 'missing-check');

MissingCheck checkMissingSync(List<TrackRef> refs) {
  final rootOk = <String, bool>{};
  final missing = <String>[], unavailable = <String>[];
  for (final r in refs) {
    final loc = r.location;
    if (loc == null || loc.isEmpty) {
      missing.add(r.id);
      continue;
    }
    final root = driveRoot(loc);
    final ok = rootOk.putIfAbsent(root, () => Directory(root).existsSync());
    if (!ok) {
      unavailable.add(r.id);
    } else if (!File(loc).existsSync()) {
      missing.add(r.id);
    }
  }
  return MissingCheck(missing, unavailable, [for (final e in rootOk.entries) if (!e.value) e.key]);
}

class Relink {
  const Relink(this.trackId, this.newPath, {required this.sure});
  final String trackId;
  final String newPath;

  /// Same file name and size: safe to do automatically. Otherwise (same size,
  /// same type, only candidate) it is shown for review.
  final bool sure;
}

/// Pairs missing songs with files not yet in the library.
List<Relink> matchRelinks(List<TrackRef> missing, List<ScanFile> candidates) {
  final bySize = <int, List<ScanFile>>{};
  for (final f in candidates) {
    bySize.putIfAbsent(f.size, () => []).add(f);
  }
  final used = <String>{};
  final out = <Relink>[];
  for (final t in missing) {
    final size = t.size, loc = t.location;
    if (size == null || size <= 0) continue;
    final same = (bySize[size] ?? const <ScanFile>[]).where((f) => !used.contains(normPath(f.path))).toList();
    if (same.isEmpty) continue;
    final oldName = loc == null ? null : baseName(loc).toLowerCase();
    final byName = oldName == null ? <ScanFile>[] : same.where((f) => baseName(f.path).toLowerCase() == oldName).toList();
    if (byName.length == 1) {
      out.add(Relink(t.id, byName.single.path, sure: true));
      used.add(normPath(byName.single.path));
      continue;
    }
    final oldExt = loc == null ? null : extensionOf(loc);
    final sameType = same.where((f) => oldExt == null || extensionOf(f.path) == oldExt).toList();
    if (sameType.length == 1) {
      out.add(Relink(t.id, sameType.single.path, sure: false));
      used.add(normPath(sameType.single.path));
    }
  }
  return out;
}

// Duplicates ---------------------------------------------------------------

class DupRef {
  const DupRef(this.id, this.name, this.artist, this.durationMs, [this.album]);
  final String id;
  final String? name, artist, album;
  final int durationMs;
}

/// "Señor (Remastered) [feat. X]" -> "senor remastered feat x" style key:
/// lower case, letters and digits only, single spaces.
String normText(String? s) => (s ?? '')
    .toLowerCase()
    .replaceAll(RegExp(r'[áàäâã]'), 'a')
    .replaceAll(RegExp(r'[éèëê]'), 'e')
    .replaceAll(RegExp(r'[íìïî]'), 'i')
    .replaceAll(RegExp(r'[óòöôõ]'), 'o')
    .replaceAll(RegExp(r'[úùüû]'), 'u')
    .replaceAll('ñ', 'n')
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim();

/// Groups songs with the same artist and title whose lengths are within
/// [toleranceMs] of each other. With [acrossAlbums] false, only copies on the
/// same album count (the same song on an album and a compilation is kept apart).
/// Returns groups of 2+ track ids.
Future<List<List<String>>> findDuplicates(List<DupRef> refs, {int toleranceMs = 3000, bool acrossAlbums = true}) =>
    Isolate.run(() => findDuplicatesSync(refs, toleranceMs: toleranceMs, acrossAlbums: acrossAlbums),
        debugName: 'duplicates');

List<List<String>> findDuplicatesSync(List<DupRef> refs, {int toleranceMs = 3000, bool acrossAlbums = true}) {
  final byKey = <String, List<DupRef>>{};
  for (final r in refs) {
    final name = normText(r.name), artist = normText(r.artist);
    if (name.isEmpty) continue;
    final album = acrossAlbums ? '' : normText(r.album);
    byKey.putIfAbsent('$artist\u0001$name\u0001$album', () => []).add(r);
  }
  final groups = <List<String>>[];
  for (final list in byKey.values) {
    if (list.length < 2) continue;
    list.sort((a, b) => a.durationMs.compareTo(b.durationMs));
    var current = <DupRef>[list.first];
    for (final r in list.skip(1)) {
      if (r.durationMs - current.last.durationMs <= toleranceMs) {
        current.add(r);
      } else {
        if (current.length > 1) groups.add([for (final c in current) c.id]);
        current = [r];
      }
    }
    if (current.length > 1) groups.add([for (final c in current) c.id]);
  }
  return groups;
}
