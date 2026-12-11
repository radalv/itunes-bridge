# iTunes Bridge

A Windows companion for iTunes 10.7. It watches your music folders the way
iTunes Folder Watch does, keeps the library tidy, and syncs your music and
play counts with an Android phone running
[Classipod Sync](https://github.com/radalv/classipod-sync).

It never edits the iTunes library file (`.itl`) and never opens iTunes by
itself. Changes go through iTunes, and only while iTunes is open.

## What it does

- **Watch folders:** new music in your folders (and their sub-folders) is
  added to iTunes. If iTunes is closed, the files wait until you open it.
- **Moved or renamed files** are relinked, so plays, ratings and playlists
  are kept.
- **Missing files:** lists songs whose file is gone, with possible new
  locations to confirm.
- **Duplicates:** finds songs that are in the library twice. Merging keeps one
  copy, adds the plays and skips of both, and keeps the higher rating. Songs
  that only look alike can be marked "Not duplicates".
- **Phones:** syncs with Classipod Sync over Wi-Fi or USB. The phone copies
  the music it is missing; its plays, skips and ratings go back into iTunes.
  See [docs/sync-protocol.md](docs/sync-protocol.md).
- Runs in the tray and can start with Windows.

## Download

Get the latest build from the [Releases](../../releases) page. Unzip it
anywhere and run `music_sync.exe`.

You need:
- Windows 10 or 11
- iTunes for Windows (made for 10.7)
- the [.NET 8 Desktop Runtime](https://dotnet.microsoft.com/download/dotnet/8.0)

## Build it yourself

You need Flutter, the .NET 8 SDK and Visual Studio's "Desktop development
with C++" tools.

```powershell
.\build.ps1          # builds the iTunes helper, then the app
.\build.ps1 -Test    # runs the tests
```

The phone app lives in its own repo. To build it from here, clone it as
`classipod` next to these folders and run `.\build-phone.ps1` (it needs the
Android SDK and a JDK 17).

## Layout

- `desktop/`: the Windows app (Flutter)
- `itunes-bridge/`: a small C# helper that talks to iTunes over COM
- `docs/`: the phone sync protocol
- `tool/make_icons.py`: draws the app icon for both apps

Made by Radalv.
