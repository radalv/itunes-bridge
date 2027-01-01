// Plain data classes for the iTunes library. No Flutter imports, so they can be
// built in a background isolate and used from command-line tools.

class Track {
  Track({
    required this.id,
    required this.xmlId,
    this.name,
    this.artist,
    this.albumArtist,
    this.album,
    this.genre,
    this.sortName,
    this.sortArtist,
    this.sortAlbumArtist,
    this.sortAlbum,
    this.kind,
    this.year,
    this.trackNumber,
    this.discNumber,
    this.durationMs = 0,
    this.rating = 0,
    this.ratingComputed = false,
    this.albumRating = 0,
    this.albumRatingComputed = false,
    this.playCount = 0,
    this.playDate,
    this.skipCount = 0,
    this.skipDate,
    this.dateAdded,
    this.location,
    this.isFile = true,
    this.enabled = true,
    this.bitRate,
    this.size,
  });

  /// iTunes persistent id, 16 hex digits. Stable across restarts; the key we use everywhere.
  final String id;

  /// "Track ID" in the XML. Only valid within one XML export; used to resolve playlist items.
  final int xmlId;

  String? name, artist, albumArtist, album, genre, kind;

  /// Get Info > Sorting in iTunes. Null when it sorts by the shown name.
  String? sortName, sortArtist, sortAlbumArtist, sortAlbum;
  int? year, trackNumber, discNumber, bitRate;

  /// File size in bytes; with the file name it identifies a moved file.
  int? size;
  int durationMs;

  /// 0-100, 20 per star.
  int rating;

  /// True when iTunes derived [rating] from the album rating rather than the user setting it.
  bool ratingComputed;
  int albumRating;
  bool albumRatingComputed;

  int playCount;
  DateTime? playDate;
  int skipCount;
  DateTime? skipDate;
  DateTime? dateAdded;

  /// Windows file path, decoded from the XML's file:// URL.
  String? location;
  bool isFile;

  /// The checkbox next to the song in iTunes.
  bool enabled;

  String get displayName => (name == null || name!.isEmpty) ? '(no title)' : name!;

  factory Track.fromPlist(Map<String, Object?> d) {
    final location = d['Location'] as String?;
    return Track(
      id: d['Persistent ID'] as String? ?? '',
      xmlId: d['Track ID'] as int? ?? -1,
      name: d['Name'] as String?,
      artist: d['Artist'] as String?,
      albumArtist: d['Album Artist'] as String?,
      album: d['Album'] as String?,
      genre: d['Genre'] as String?,
      sortName: d['Sort Name'] as String?,
      sortArtist: d['Sort Artist'] as String?,
      sortAlbumArtist: d['Sort Album Artist'] as String?,
      sortAlbum: d['Sort Album'] as String?,
      kind: d['Kind'] as String?,
      year: d['Year'] as int?,
      trackNumber: d['Track Number'] as int?,
      discNumber: d['Disc Number'] as int?,
      durationMs: d['Total Time'] as int? ?? 0,
      rating: d['Rating'] as int? ?? 0,
      ratingComputed: d['Rating Computed'] == true,
      albumRating: d['Album Rating'] as int? ?? 0,
      albumRatingComputed: d['Album Rating Computed'] == true,
      playCount: d['Play Count'] as int? ?? 0,
      playDate: d['Play Date UTC'] as DateTime?,
      skipCount: d['Skip Count'] as int? ?? 0,
      skipDate: d['Skip Date'] as DateTime?,
      dateAdded: d['Date Added'] as DateTime?,
      location: location == null ? null : fileUrlToPath(location),
      isFile: (d['Track Type'] as String? ?? 'File') == 'File',
      enabled: d['Disabled'] != true,
      bitRate: d['Bit Rate'] as int?,
      size: d['Size'] as int?,
    );
  }

  /// Builds a track from the iTunes bridge's answer (e.g. right after adding a file).
  factory Track.fromBridge(Map<String, Object?> b) {
    final t = Track(
      id: b['id'] as String,
      xmlId: -1,
      kind: b['kind'] as String?,
      year: b['year'] as int?,
      trackNumber: b['trackNumber'] as int?,
      discNumber: b['discNumber'] as int?,
      durationMs: ((b['duration'] as num?) ?? 0).round() * 1000,
      bitRate: b['bitRate'] as int?,
      size: b['size'] as int?,
      isFile: b['isFile'] != false,
      dateAdded: b['dateAdded'] is String ? DateTime.tryParse(b['dateAdded'] as String) : null,
    );
    t.applyBridge(b);
    return t;
  }

  /// Applies a track object returned by the iTunes bridge (camelCase keys).
  void applyBridge(Map<String, Object?> b) {
    DateTime? date(Object? v) => v is String ? DateTime.tryParse(v) : null;
    if (b.containsKey('name')) name = b['name'] as String?;
    if (b.containsKey('artist')) artist = b['artist'] as String?;
    if (b.containsKey('album')) album = b['album'] as String?;
    if (b.containsKey('albumArtist')) albumArtist = b['albumArtist'] as String?;
    if (b.containsKey('genre')) genre = b['genre'] as String?;
    if (b['rating'] is int) rating = b['rating'] as int;
    if (b['ratingKind'] is int) ratingComputed = b['ratingKind'] == 1;
    if (b['albumRating'] is int) albumRating = b['albumRating'] as int;
    if (b['albumRatingKind'] is int) albumRatingComputed = b['albumRatingKind'] == 1;
    if (b['playedCount'] is int) playCount = b['playedCount'] as int;
    if (b.containsKey('playedDate')) playDate = date(b['playedDate']);
    if (b['skippedCount'] is int) skipCount = b['skippedCount'] as int;
    if (b.containsKey('skippedDate')) skipDate = date(b['skippedDate']);
    if (b['enabled'] is bool) enabled = b['enabled'] as bool;
    if (b['location'] is String) location = b['location'] as String;
  }

  /// The stat fields the app can change, in the bridge's field names.
  Map<String, Object?> statSnapshot() => {
        'rating': rating,
        'playedCount': playCount,
        'playedDate': playDate?.toUtc().toIso8601String(),
        'skippedCount': skipCount,
        'skippedDate': skipDate?.toUtc().toIso8601String(),
        'enabled': enabled,
      };
}

/// "file://localhost/E:/Musica/a%20b.mp3" -> "E:\Musica\a b.mp3"
String fileUrlToPath(String url) {
  var rest = url;
  for (final prefix in const ['file://localhost/', 'file:///', 'file://']) {
    if (rest.startsWith(prefix)) {
      rest = rest.substring(prefix.length);
      break;
    }
  }
  String decoded;
  try {
    decoded = Uri.decodeComponent(rest);
  } catch (_) {
    decoded = rest;
  }
  // Network paths come through as "//server/share/..."
  return decoded.replaceAll('/', r'\');
}

class Playlist {
  Playlist({
    required this.id,
    required this.name,
    this.parentId,
    this.isFolder = false,
    this.isSmart = false,
    this.isMaster = false,
    this.visible = true,
    this.distinguishedKind,
    this.trackIds = const [],
  });

  final String id;
  String name;
  final String? parentId;
  final bool isFolder, isSmart, isMaster, visible;

  /// iTunes' built-in playlists (Music, Movies, Podcasts...) have a kind number.
  final int? distinguishedKind;

  /// Persistent ids of the tracks, in playlist order.
  List<String> trackIds;

  /// The user's own playlists can have songs added, removed and reordered.
  bool get editable => !isFolder && !isSmart && !isMaster && distinguishedKind == null;
}

class Library {
  Library({
    required this.tracks,
    required this.playlists,
    this.exportedAt,
    this.musicFolder,
    this.applicationVersion,
  })  : byId = {for (final t in tracks) t.id: t},
        playlistById = {for (final p in playlists) p.id: p};

  final List<Track> tracks;
  final List<Playlist> playlists;
  final Map<String, Track> byId;
  final Map<String, Playlist> playlistById;

  /// When iTunes wrote the XML file (its "Date" key).
  final DateTime? exportedAt;
  final String? musicFolder;
  final String? applicationVersion;

  Playlist? get master => playlists.where((p) => p.isMaster).firstOrNull;

  /// For tracks added through iTunes before its XML file catches up.
  void addTrack(Track t) {
    if (byId.containsKey(t.id)) return;
    tracks.add(t);
    byId[t.id] = t;
    try {
      master?.trackIds.add(t.id);
    } on UnsupportedError {
      // fixed-length list from a hand-built Playlist; the track still shows under Songs
    }
  }

  /// For tracks removed through iTunes before its XML file catches up.
  void removeTrack(String id) {
    if (byId.remove(id) == null) return;
    tracks.removeWhere((t) => t.id == id);
    for (final p in playlists) {
      try {
        p.trackIds.remove(id);
      } on UnsupportedError {
        // const empty list: nothing to remove
      }
    }
  }

  /// For playlists created or deleted through iTunes before its XML file catches up.
  void addPlaylist(Playlist p) {
    if (playlistById.containsKey(p.id)) return;
    playlists.add(p);
    playlistById[p.id] = p;
  }

  void removePlaylist(String id) {
    if (playlistById.remove(id) == null) return;
    playlists.removeWhere((p) => p.id == id);
  }

  List<Playlist> childrenOf(String? parentId) =>
      playlists.where((p) => p.parentId == parentId && !p.isMaster && p.visible).toList();
}
