# Music Sync protocol, version 1

The phone (the Classipod fork) talks to the PC app over HTTP. The PC never
pushes files; the phone pulls what it is missing. The same protocol runs over
both connections:

* **Wi-Fi:** the phone connects to `http://<pc-address>:47800`.
* **USB:** the PC app runs `adb reverse tcp:47800 tcp:47800` for every phone
  plugged in with USB debugging on, so the phone connects to
  `http://127.0.0.1:47800`. If that answers, the phone prefers it (faster).

All paths below start with `/api/v1`. Bodies are JSON (UTF-8). Every call
except `hello` and `pair` needs `Authorization: Bearer <token>` (or
`?token=<token>` on the query string, for the WebSocket).

## Finding the PC on Wi-Fi

The phone sends the UDP datagram `MUSICSYNC?` to the broadcast address,
port 47801. Each PC answers with JSON:
`{"app":"MusicSync","version":1,"pcId":"…","name":"DESKTOP-1","port":47800}`.
The phone remembers the PC by `pcId` and its last address.

## Calls

| Call | What it does |
|---|---|
| `GET /hello` | `{"app":"MusicSync","version":1,"pcId","name","pairing":bool}`. No token needed. |
| `POST /pair` | `{"code":"123456","name":"Pixel 7","model":"…","phoneId":"…","deviceId":"…","token":"…"}` → `{"deviceId","token","pcId","pcName"}`. The code is shown on the PC while its pairing window is open (5 minutes, 5 wrong tries close it). 403 otherwise. `phoneId` (Android's id for the app on that phone, kept across reinstalls) and, when pairing again with the same PC, the current `deviceId` and `token` are optional: when either matches a phone the PC already knows, the PC updates that phone (keeping its playlists, settings and token) instead of adding another. |
| `GET /manifest` | Everything that should be on the phone (below). Send `Accept-Encoding: gzip`; it is ~5 MB for a whole library. |
| `GET /file/<trackId>` | The song's file. Supports `Range: bytes=N-` to resume. 404 for songs not in this phone's manifest. |
| `POST /stats` | The phone's plays, skips and ratings since the last sync (below). |
| `POST /report` | End of a sync: `{"result":"ok"|"error","message","songsOnPhone","freeBytes","totalBytes"}`. |
| `GET /events` | WebSocket. PC → phone: `{"type":"syncRequest"}` ("Sync now" on the PC). Phone → PC: `{"type":"progress","stage":"stats"|"files"|"playlists","done":3,"total":40,"bytes":…,"current":"Artist - Title"}`. |

## Manifest

```json
{
  "version": 1, "pcId": "…", "pcName": "…", "generatedAt": "2026-12-02T20:00:00Z",
  "options": {"twoWayStats": true, "deleteRemoved": true, "writeM3u": true,
              "autoSync": true, "scheduleHours": 0},
  "tracks": [{
    "id": "6BE32EF282281660", "path": "Artist/Album/01 Title.mp3",
    "size": 4123456, "modified": 1733000000000,
    "name": "…", "artist": "…", "albumArtist": "…", "album": "…", "genre": "…",
    "year": 1990, "trackNumber": 1, "discNumber": 1, "durationMs": 215000,
    "rating": 80, "ratingComputed": false,
    "playCount": 9, "playDate": "…Z", "skipCount": 0, "skipDate": null
  }],
  "playlists": [{"id": "…", "name": "Rock", "smart": false, "file": "Rock.m3u",
                 "trackIds": ["…"], "m3u": "#EXTM3U\n…"}],
  "skipped": {"file missing": 2, "unsupported type (.m4p)": 1}
}
```

* `sortName`, `sortArtist`, `sortAlbumArtist` and `sortAlbum` are iTunes' own
  sort names (Get Info > Sorting), only sent for songs that have them. The
  phone sorts by them, with iTunes' rules (`name_order.dart`).
* `path` is relative to the music folder the user chose on the phone, always
  with `/`. It is stable between syncs.
* A song needs copying when the phone has no file at `path` or its size
  differs from `size`.
* With `deleteRemoved`, files the phone got from this PC that are no longer in
  `tracks` are deleted. Files the phone did not get from this PC are never touched.
* With `writeM3u`, each playlist's `m3u` text is written to `file` in the
  music folder (paths inside are relative to it). Smart playlists are a
  snapshot of their current contents.

## Stats (two-way)

The phone keeps a log of what happened since the last successful upload:

```json
{"batchId": "random, new per upload",
 "changes": [{"id": "6BE32EF282281660", "plays": 2, "lastPlayed": "…Z",
              "skips": 1, "lastSkipped": "…Z", "rating": 80}]}
```

* Dates are UTC ISO-8601; iTunes keeps whole seconds, so fractions are dropped.
* `plays` and `skips` are **counts since the last upload**, added to iTunes'
  counts. Dates are kept when newer than iTunes'. `rating` (0–100, steps of
  20) is only sent when the user changed it on the phone, and then wins.
* Answer: `{"applied": 1, "unknown": ["ids not in the library"]}`. Only clear
  the log after a 200. Re-sending the same `batchId` is safe: the PC remembers
  which batches (and which songs of an interrupted batch) it already applied.
* 503 means iTunes could not be reached: keep the log and try later.
* The phone shows `playCount`, `skipCount` and `playDate` from the manifest plus
  its own plays and skips that are not uploaded yet.

## The phone app (Classipod Sync)

The fork in `classipod/` implements this in `lib/core/sync/`:

* `sync_data.dart`: what the phone remembers (pairing, files it got from the
  PC, the stats log, the unconfirmed batch) and the play/skip rule: a play
  when a song ends or reaches its last 10 %, a skip when Next is pressed
  between 2 and 20 seconds in (iTunes' rule).
* `sync_engine.dart`: finding the PC (USB at 127.0.0.1 first, then the last
  Wi-Fi address, then broadcast), pairing, and the sync below.
* `pc_sync_controller.dart`: checks for the PC every 45 seconds while the app
  runs, syncs when it appears (if "Sync when the phone finds this PC" is on)
  or when the schedule is due, and answers "Sync now".
* Settings > Library > **PC Sync**: Sync Now, Music Folder, Pair with PC,
  Forget PC.

Music goes in a folder the user picks; the app asks for "All files access"
so it can write there. With a folder set, Classipod's library is that folder.
The PC's playlists appear as Classipod playlists, and its ratings as stars.

## Sync order on the phone

1. `POST /stats` (so the manifest that follows already has the merged counts)
2. `GET /manifest`. After new plays the PC first gives iTunes up to 15 seconds to
   update the phone's smart playlists, so this can take a while.
3. download what is missing or changed (`/file/<id>`), sending progress over `/events`
4. delete removed songs, write `.m3u` files
5. `POST /report`
