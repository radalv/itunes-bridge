import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/models.dart';
import 'package:music_sync/xml_library.dart';

const sample = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Date</key><date>2026-11-28T11:46:11Z</date>
	<key>Application Version</key><string>10.7</string>
	<key>Music Folder</key><string>file://localhost/C:/Users/me/Music/iTunes/iTunes%20Media/</string>
	<key>Tracks</key>
	<dict>
		<key>101</key>
		<dict>
			<key>Track ID</key><integer>101</integer>
			<key>Name</key><string>Rock &#38; Roll</string>
			<key>Artist</key><string>Señor &amp; Co</string>
			<key>Total Time</key><integer>294713</integer>
			<key>Play Count</key><integer>11</integer>
			<key>Play Date UTC</key><date>2026-02-19T18:07:21Z</date>
			<key>Rating</key><integer>80</integer>
			<key>Album Rating</key><integer>60</integer>
			<key>Album Rating Computed</key><true/>
			<key>Persistent ID</key><string>9274F08A9FECDF0E</string>
			<key>Track Type</key><string>File</string>
			<key>Location</key><string>file://localhost/E:/Musica/A%20B/Se%C3%B1or%20-%20Song.mp3</string>
		</dict>
		<key>102</key>
		<dict>
			<key>Track ID</key><integer>102</integer>
			<key>Name</key><string>Unchecked</string>
			<key>Disabled</key><true/>
			<key>Rating</key><integer>60</integer>
			<key>Rating Computed</key><true/>
			<key>Persistent ID</key><string>3A9A196BA85DC56E</string>
		</dict>
	</dict>
	<key>Playlists</key>
	<array>
		<dict>
			<key>Name</key><string>Library</string>
			<key>Master</key><true/>
			<key>Visible</key><false/>
			<key>Playlist Persistent ID</key><string>E145406A9FCCA087</string>
			<key>Playlist Items</key>
			<array>
				<dict><key>Track ID</key><integer>101</integer></dict>
				<dict><key>Track ID</key><integer>102</integer></dict>
			</array>
		</dict>
		<dict>
			<key>Name</key><string>Folder</string>
			<key>Folder</key><true/>
			<key>Playlist Persistent ID</key><string>8180478F2B520FDE</string>
		</dict>
		<dict>
			<key>Name</key><string>*****</string>
			<key>Playlist Persistent ID</key><string>8C6F53B2A810143D</string>
			<key>Parent Persistent ID</key><string>8180478F2B520FDE</string>
			<key>Smart Info</key><data>
			AQEAAwAAAAIAAAAZAAAAAAAAAAcAAAABAAAAAAAAAAAAAAAAAAAAAAAA
			</data>
			<key>Playlist Items</key>
			<array>
				<dict><key>Track ID</key><integer>102</integer></dict>
				<dict><key>Track ID</key><integer>999</integer></dict>
			</array>
		</dict>
		<dict>
			<key>Name</key><string>Empty</string>
			<key>Playlist Persistent ID</key><string>0000000000000001</string>
			<key>Playlist Items</key><array/>
		</dict>
	</array>
</dict>
</plist>
''';

void main() {
  test('parses tracks, decoding entities, dates and locations', () {
    final lib = libraryFromXmlString(sample);
    expect(lib.tracks, hasLength(2));
    expect(lib.applicationVersion, '10.7');
    expect(lib.exportedAt, DateTime.utc(2026, 11, 28, 11, 46, 11));
    expect(lib.musicFolder, r'C:\Users\me\Music\iTunes\iTunes Media\');

    final a = lib.byId['9274F08A9FECDF0E']!;
    expect(a.name, 'Rock & Roll');
    expect(a.artist, 'Señor & Co');
    expect(a.durationMs, 294713);
    expect(a.playCount, 11);
    expect(a.playDate, DateTime.utc(2026, 2, 19, 18, 7, 21));
    expect(a.rating, 80);
    expect(a.ratingComputed, isFalse);
    expect(a.albumRatingComputed, isTrue);
    expect(a.location, r'E:\Musica\A B\Señor - Song.mp3');
    expect(a.enabled, isTrue);

    final b = lib.byId['3A9A196BA85DC56E']!;
    expect(b.enabled, isFalse);
    expect(b.ratingComputed, isTrue);
    expect(b.playCount, 0);
    expect(b.playDate, isNull);
  });

  test('parses playlists, folders and smart flags, skipping unknown items', () {
    final lib = libraryFromXmlString(sample);
    expect(lib.master!.trackIds, ['9274F08A9FECDF0E', '3A9A196BA85DC56E']);
    final top = lib.childrenOf(null);
    expect(top.map((p) => p.name), ['Folder', 'Empty']);
    expect(top.first.isFolder, isTrue);
    final smart = lib.childrenOf('8180478F2B520FDE').single;
    expect(smart.isSmart, isTrue);
    expect(smart.trackIds, ['3A9A196BA85DC56E']);
    expect(lib.playlistById['0000000000000001']!.trackIds, isEmpty);
  });

  test('applyBridge updates stats from a bridge response', () {
    final t = Track(id: 'X', xmlId: 1);
    t.applyBridge({
      'rating': 60,
      'ratingKind': 0,
      'playedCount': 12,
      'playedDate': '2026-12-02T10:00:00Z',
      'skippedCount': 3,
      'skippedDate': null,
      'enabled': false,
    });
    expect(t.rating, 60);
    expect(t.playCount, 12);
    expect(t.playDate, DateTime.utc(2026, 12, 2, 10));
    expect(t.skipCount, 3);
    expect(t.skipDate, isNull);
    expect(t.enabled, isFalse);
  });
}
