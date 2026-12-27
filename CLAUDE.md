# iTunes Bridge: notes for development

A Windows companion for iTunes 10.7 plus the phone app it syncs with.
README.md says what it does for users; this file holds the decisions and the
problems already solved.

## Parts

- `desktop/`: the Windows app (Flutter). Exe `music_sync.exe`.
- `itunes-bridge/`: C# helper that talks to iTunes over COM. The app runs it
  and exchanges JSON lines over stdin/stdout.
- `classipod/`: the phone app, Classipod Sync. **A separate git repo**
  (radalv/classipod-sync, branch `classipod-sync`), ignored by this one. Clone
  it here to work on it. Its `master` is the original Classipod, not our code.
- `docs/sync-protocol.md`: how the two talk. Both apps must follow it; change
  it together with the code.
- `tool/make_icons.py`: draws the icon for both apps. Rerun after changes.

## Rules (decided by the owner)

- iTunes stays the library and the player. No player and no song browser in
  the PC app; playlists are edited in iTunes.
- Never edit the `.itl`. Changes go through COM. Bulk reads come from
  "iTunes Music Library.xml", because COM takes about 30 ms per song.
- Never open iTunes unattended (phone sync, folder watch). That work waits
  until iTunes is open. Let go of the COM link when idle (20 s) so that iTunes
  can quit without a warning.
- New files in watched folders are always added: no switch, no New Tracks or
  Exclusions tab. Never remove songs from iTunes without asking.
- Merging duplicates adds up plays and skips and keeps the higher rating.
  "Not duplicates" choices are remembered.
- One "Check Now" button. The header is the name only, without an icon.
- Names: "iTunes Bridge" (PC), "Classipod Sync" (phone), author "Radalv".
- The phone app must keep the credit to Aditya R and the BSD-4-Clause licence
  text in About and Licences. No donate link and no ads.

Keep these internal names, or existing installs break: `music_sync.exe` (the
firewall rule is per path), `%APPDATA%\MusicSync`, the protocol's app id
`MusicSync`, and the Android id `com.wheelhouse.player`.

## Build and test

```powershell
.\build.ps1 -Test            # PC tests
.\build.ps1                  # PC release build; quit the app first
.\build-phone.ps1 -Test      # the phone app's sync tests
.\build-phone.ps1 -Install   # build the APK and install it over USB
```

- The C++ and Android tools fail in long paths. From a long path the scripts
  copy the sources to `%USERPROFILE%\MusicSyncBuild` and build there. Never
  edit that copy. Run `flutter analyze` there too.
- Don't run several `flutter test` at once in one folder; they hang.
- UI code imports `package:material_ui/material_ui.dart`, not
  `flutter/material.dart`.
- Avoid Flutter plugins with native Windows code: they need Developer Mode.
  Tray, pickers, network info and process checks are in
  `desktop/windows/runner`, on the channel `music_sync/shell`.
- The phone app's full suite has 4 known failures: a Windows path test, the
  50k queue test and 2 startup tests.

## Release

1. PC: set the version in `desktop/pubspec.yaml` and `desktop/lib/about.dart`.
   Phone: `pubspec.yaml` and `lib/core/constants/credits.dart`. A test checks
   that each pair matches. The phone's build number (`+N`) must always go up.
2. Run the tests, build, and try the build.
3. This repo is public: look for personal paths, emails, device and network
   names before committing.
4. Commit and push, then make a GitHub release `vX.Y.Z`. PC: a zip of the
   whole `Release` folder. Phone: the APK.

The APK is signed with the debug key of the PC that builds it. An APK built on
another PC can't update an installed app.

## Problems already solved

**iTunes**
- The XML is written late, sometimes 8 minutes or more. The app keeps its own
  changes as overrides until a newer XML arrives.
- COM dates can be an hour off, and reading and writing differ. The app
  measures reads against the XML, and corrects each written date by reading it
  back. Only the XML is the truth.
- Smart playlists change a moment after plays are saved. `_manifest` in
  `sync_controller.dart` waits for that (up to 15 s) and looks again a minute
  after the sync. Otherwise new songs only arrive on the next sync.

**Network**
- "No PC found" on Wi-Fi is usually Windows having the network as Public,
  where the firewall blocks the app. The Phones tab warns about it.
- Offer phones only addresses on a network with a router. Hyper-V and WSL
  addresses can't be reached from a phone.
- Ports: 47800 HTTP, 47801 UDP discovery. USB uses the same protocol through
  `adb reverse`.

**Windows**
- The taskbar kept a cached icon until the app got its own AppUserModelID
  (`main.cpp`) and set its window icons itself (`flutter_window.cpp`).
- An app started from a sandboxed shell may write to a virtual registry, so
  "Start with Windows" doesn't stick. Start it outside the sandbox:
  `Invoke-CimMethod Win32_Process -MethodName Create`.

**Phone**
- The launcher activity must extend `AudioServiceActivity`, so our native
  channels live in `MainActivity.kt`.
- `SyncStore.load` must return one shared Future. Two loads at once made two
  copies, and pairing was lost.
- Ratings are half stars (0-10); iTunes uses 0-100.
- Some phones (Honor) dim the screen for half of its timeout. `MainActivity`
  keeps it bright until the phone's own timeout.
- The place in a song is saved on pause and every 10 s while playing.
