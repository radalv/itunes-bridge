import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/folder_scan.dart';

void main() {
  test('path helpers', () {
    expect(normPath(r'E:\Musica\A\'), r'e:\musica\a');
    expect(normPath('E:/Musica/x.MP3'), r'e:\musica\x.mp3');
    expect(driveRoot(r'E:\Musica\x.mp3'), r'e:\');
    expect(driveRoot(r'\\nas\music\a\b.mp3'), r'\\nas\music');
    expect(isUnder(r'E:\Musica\Rock\a.mp3', r'e:\musica'), isTrue);
    expect(isUnder(r'E:\MusicaVieja\a.mp3', r'E:\Musica'), isFalse);
    expect(extensionOf(r'C:\a.b\Song.M4A'), 'm4a');
    expect(extensionOf(r'C:\a\.hidden'), '');
  });

  test('scan walks folders, filters types and skips excluded folders', () {
    final tmp = Directory.systemTemp.createTempSync('scan_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    void file(String rel, int size) =>
        (File('${tmp.path}\\$rel')..createSync(recursive: true)).writeAsBytesSync(List.filled(size, 0));
    file(r'a\one.mp3', 10);
    file(r'a\b\two.M4A', 20);
    file(r'a\cover.jpg', 5);
    file(r'skip\three.mp3', 30);
    file(r'.hidden\four.mp3', 40);

    final r = scanFoldersSync([tmp.path, '${tmp.path}\\nope'], ['mp3', 'm4a'], ['${tmp.path}\\skip']);
    final names = r.files.map((f) => baseName(f.path)).toSet();
    expect(names, {'one.mp3', 'two.M4A'});
    expect(r.files.firstWhere((f) => f.path.endsWith('two.M4A')).size, 20);
    expect(r.missingRoots, ['${tmp.path}\\nope']);
  });

  test('missing check separates unavailable drives from missing files', () {
    final tmp = Directory.systemTemp.createTempSync('missing_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final here = File('${tmp.path}\\here.mp3')..writeAsStringSync('x');
    final r = checkMissingSync([
      TrackRef('A', here.path, 1),
      TrackRef('B', '${tmp.path}\\gone.mp3', 1),
      TrackRef('C', r'Q:\NotADrive\x.mp3', 1),
      const TrackRef('D', null, 1),
    ]);
    expect(r.missingIds, ['B', 'D']);
    expect(r.unavailableIds, ['C']);
    expect(r.unavailableRoots, [r'q:\']);
  });

  test('relinks: same name+size is sure, same size+type alone is a suggestion', () {
    final relinks = matchRelinks([
      const TrackRef('A', r'E:\Old\Song.mp3', 100),
      const TrackRef('B', r'E:\Old\Other.mp3', 200),
      const TrackRef('C', r'E:\Old\Third.mp3', 300),
      const TrackRef('D', r'E:\Old\Fourth.mp3', 400),
    ], const [
      ScanFile(r'E:\New\Song.mp3', 100),
      ScanFile(r'E:\New\Renamed.mp3', 200),
      ScanFile(r'E:\New\x.mp3', 300),
      ScanFile(r'E:\New\y.mp3', 300), // two candidates for C: ambiguous, skipped
      ScanFile(r'E:\New\Fourth.m4a', 400), // different type: not matched
    ]);
    expect(relinks.map((r) => '${r.trackId}:${baseName(r.newPath)}:${r.sure}'),
        ['A:Song.mp3:true', 'B:Renamed.mp3:false']);
  });

  test('duplicates: same artist and title, close length, accents ignored', () {
    final groups = findDuplicatesSync(const [
      DupRef('1', 'Canción', 'Señor', 200000),
      DupRef('2', 'cancion', 'SENOR', 201500),
      DupRef('3', 'Cancion', 'Senor', 260000), // live version: much longer
      DupRef('4', 'Other', 'Senor', 200000),
    ]);
    expect(groups, [
      ['1', '2']
    ]);
  });

  test('duplicates: optionally only on the same album', () {
    const refs = [
      DupRef('1', 'Rocker', 'AC/DC', 170000, 'T.N.T.'),
      DupRef('2', 'Rocker', 'AC/DC', 171000, 'High Voltage'),
      DupRef('3', 'Rocker', 'AC/DC', 170500, 'T.N.T.'),
    ];
    expect(findDuplicatesSync(refs), [
      ['1', '3', '2']
    ]);
    expect(findDuplicatesSync(refs, acrossAlbums: false), [
      ['1', '3']
    ]);
  });
}
