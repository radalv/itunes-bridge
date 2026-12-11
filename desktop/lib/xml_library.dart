// Reads "iTunes Music Library.xml" (an Apple property list) into a [Library].
//
// This is read-only and never touches the .itl file. It is much faster than
// asking iTunes track by track (seconds instead of minutes), so the app uses it
// for all bulk reads and only goes through iTunes to change things.

import 'dart:io';
import 'dart:isolate';

import 'package:xml/xml_events.dart';

import 'models.dart';

/// Parses the library XML on a background isolate so the UI stays responsive.
Future<Library> loadLibraryXml(String path) =>
    Isolate.run(() => libraryFromXmlString(File(path).readAsStringSync()), debugName: 'library-xml');

Library libraryFromXmlString(String text) {
  final root = parsePlist(text);
  if (root is! Map<String, Object?>) {
    throw const FormatException('Not an iTunes library file (no top-level dictionary).');
  }
  return libraryFromPlist(root);
}

Library libraryFromPlist(Map<String, Object?> root) {
  final tracksDict = root['Tracks'];
  if (tracksDict is! Map<String, Object?>) {
    throw const FormatException('Not an iTunes library file (no "Tracks").');
  }

  final tracks = <Track>[];
  final idByXmlId = <int, String>{};
  for (final v in tracksDict.values) {
    if (v is! Map<String, Object?>) continue;
    final t = Track.fromPlist(v);
    if (t.id.isEmpty) continue;
    tracks.add(t);
    idByXmlId[t.xmlId] = t.id;
  }

  final playlists = <Playlist>[];
  for (final v in (root['Playlists'] as List<Object?>? ?? const [])) {
    if (v is! Map<String, Object?>) continue;
    final trackIds = <String>[];
    for (final item in (v['Playlist Items'] as List<Object?>? ?? const [])) {
      if (item is! Map<String, Object?>) continue;
      final id = idByXmlId[item['Track ID']];
      if (id != null) trackIds.add(id);
    }
    playlists.add(Playlist(
      id: v['Playlist Persistent ID'] as String? ?? '',
      name: v['Name'] as String? ?? '(unnamed)',
      parentId: v['Parent Persistent ID'] as String?,
      isFolder: v['Folder'] == true,
      isSmart: v.containsKey('Smart Info'),
      isMaster: v['Master'] == true,
      visible: v['Visible'] != false,
      distinguishedKind: v['Distinguished Kind'] as int?,
      trackIds: trackIds,
    ));
  }

  final musicFolder = root['Music Folder'] as String?;
  return Library(
    tracks: tracks,
    playlists: playlists,
    exportedAt: root['Date'] as DateTime?,
    musicFolder: musicFolder == null ? null : fileUrlToPath(musicFolder),
    applicationVersion: root['Application Version'] as String?,
  );
}

/// Minimal streaming plist parser: dict -> Map, array -> List, string/key -> String,
/// integer -> int, real -> double, date -> DateTime (UTC), true/false -> bool,
/// data -> base64 String.
Object? parsePlist(String text) {
  final stack = <Object>[]; // open Map<String, Object?> or List<Object?> containers
  final keys = <String?>[]; // pending key for each open container
  Object? root;
  String? leaf; // name of the scalar element whose text we are collecting
  final buf = StringBuffer();

  void add(Object? value) {
    if (stack.isEmpty) {
      root = value;
      return;
    }
    final top = stack.last;
    if (top is Map<String, Object?>) {
      final key = keys.last;
      if (key != null) top[key] = value;
      keys[keys.length - 1] = null;
    } else {
      (top as List<Object?>).add(value);
    }
  }

  void finishLeaf(String name, String text) {
    switch (name) {
      case 'key':
        if (stack.isNotEmpty) keys[keys.length - 1] = text;
      case 'string':
        add(text);
      case 'integer':
        add(int.tryParse(text.trim()) ?? 0);
      case 'real':
        add(double.tryParse(text.trim()) ?? 0.0);
      case 'date':
        add(DateTime.tryParse(text.trim()));
      case 'data':
        add(text.replaceAll(RegExp(r'\s'), ''));
      default:
        add(text);
    }
  }

  for (final e in parseEvents(text)) {
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'plist':
          break;
        case 'dict':
          if (e.isSelfClosing) {
            add(<String, Object?>{});
          } else {
            stack.add(<String, Object?>{});
            keys.add(null);
          }
        case 'array':
          if (e.isSelfClosing) {
            add(<Object?>[]);
          } else {
            stack.add(<Object?>[]);
            keys.add(null);
          }
        case 'true':
          add(true);
        case 'false':
          add(false);
        default:
          if (e.isSelfClosing) {
            finishLeaf(e.name, '');
          } else {
            leaf = e.name;
            buf.clear();
          }
      }
    } else if (e is XmlTextEvent) {
      if (leaf != null) buf.write(e.value);
    } else if (e is XmlCDATAEvent) {
      if (leaf != null) buf.write(e.value);
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'dict' || 'array':
          if (stack.isNotEmpty) {
            final v = stack.removeLast();
            keys.removeLast();
            add(v);
          }
        case 'plist' || 'true' || 'false':
          break;
        default:
          if (leaf == e.name) {
            finishLeaf(e.name, buf.toString());
            leaf = null;
          }
      }
    }
  }
  return root;
}
