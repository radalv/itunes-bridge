// itunes-bridge: a small helper process that talks to iTunes for Windows through
// its official COM scripting interface, so the Flutter app never touches the .itl file.
//
// Protocol: one JSON request per line on stdin, one JSON response per line on stdout.
//   request:  {"id": 1, "cmd": "get_track", "args": {"id": "0123456789ABCDEF"}}
//   response: {"id": 1, "ok": true, "result": {...}}  or  {"id": 1, "ok": false, "error": "..."}
//
// Track and playlist ids are iTunes persistent ids as 16 hex digits, the same
// format as "Persistent ID" in "iTunes Music Library.xml".

using System.Diagnostics;
using System.Globalization;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace ItunesBridge;

static class Com
{
    public static object? Get(object o, string name, params object?[] args) =>
        Unwrap(() => o.GetType().InvokeMember(name, BindingFlags.GetProperty, null, o, args));

    public static object? TryGet(object o, string name)
    {
        try { return Get(o, name); } catch { return null; }
    }

    public static void Set(object o, string name, object? value) =>
        Unwrap(() => o.GetType().InvokeMember(name, BindingFlags.SetProperty, null, o, new[] { value }));

    public static object? Call(object o, string name, params object?[] args) =>
        Unwrap(() => o.GetType().InvokeMember(name, BindingFlags.InvokeMethod, null, o, args));

    static object? Unwrap(Func<object?> f)
    {
        try { return f(); }
        catch (TargetInvocationException e) when (e.InnerException != null) { throw e.InnerException; }
    }
}

sealed class BridgeException(string message) : Exception(message);

sealed class Itunes
{
    object? _app;
    bool _backedUpThisSession;
    string? _lastBackupPath;

    // iTunes enums (from the iTunes COM SDK)
    const int TrackKindFile = 1;
    static readonly string[] PlaylistKinds = ["unknown", "library", "user", "cd", "device", "radio"];
    static readonly Dictionary<int, string> SpecialKinds = new()
    {
        [0] = "none", [1] = "purchased", [2] = "party_shuffle", [3] = "podcasts", [4] = "folder",
        [5] = "videos", [6] = "music", [7] = "movies", [8] = "tv_shows", [9] = "audiobooks", [11] = "genius",
    };

    public bool Connected => _app != null;

    object App => _app ?? throw new BridgeException("Not connected to iTunes. Send \"connect\" first.");

    public JsonObject Connect()
    {
        if (_app == null)
        {
            var type = Type.GetTypeFromProgID("iTunes.Application")
                       ?? throw new BridgeException("iTunes is not installed, or its scripting interface is not registered.");
            _app = Activator.CreateInstance(type) ?? throw new BridgeException("Could not start iTunes.");
        }
        return Status();
    }

    public void Disconnect()
    {
        if (_app != null)
        {
            Marshal.FinalReleaseComObject(_app);
            _app = null;
            GC.Collect();
            GC.WaitForPendingFinalizers();
        }
    }

    public JsonObject Status()
    {
        var running = Process.GetProcessesByName("iTunes").Length > 0;
        var o = new JsonObject { ["connected"] = Connected, ["itunesRunning"] = running };
        if (_app != null)
        {
            o["version"] = Com.Get(_app, "Version") as string;
            o["libraryXmlPath"] = Com.Get(_app, "LibraryXMLPath") as string;
            o["libraryItlPath"] = LibraryItlPath();
            o["trackCount"] = (int)Com.Get(Com.Get(LibraryPlaylist(), "Tracks")!, "Count")!;
        }
        return o;
    }

    // ---- ids -------------------------------------------------------------

    string PersistentId(object obj)
    {
        var hi = (int)Com.Get(App, "ITObjectPersistentIDHigh", obj)!;
        var lo = (int)Com.Get(App, "ITObjectPersistentIDLow", obj)!;
        return (((ulong)(uint)hi << 32) | (uint)lo).ToString("X16");
    }

    static (int hi, int lo) SplitId(string hex)
    {
        if (!ulong.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var v))
            throw new BridgeException($"Not a valid persistent id: {hex}");
        return ((int)(uint)(v >> 32), (int)(uint)(v & 0xFFFFFFFF));
    }

    object LibraryPlaylist() => Com.Get(App, "LibraryPlaylist")!;

    object FindTrack(string id)
    {
        var (hi, lo) = SplitId(id);
        var tracks = Com.Get(LibraryPlaylist(), "Tracks")!;
        return Com.Get(tracks, "ItemByPersistentID", hi, lo)
               ?? throw new BridgeException($"No track with id {id}");
    }

    object FindPlaylist(string id)
    {
        var (hi, lo) = SplitId(id);
        var playlists = Com.Get(Com.Get(App, "LibrarySource")!, "Playlists")!;
        return Com.Get(playlists, "ItemByPersistentID", hi, lo)
               ?? throw new BridgeException($"No playlist with id {id}");
    }

    // ---- reading ---------------------------------------------------------

    static JsonNode? Date(object? v) =>
        v is DateTime d && d.Year > 1900 ? d.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ") : null;

    static JsonNode? Val(object? v) => v switch
    {
        null => null,
        string s => s == "" ? null : s,
        bool b => b,
        int i => i,
        long l => l,
        double d => d,
        DateTime => Date(v),
        _ => v.ToString(),
    };

    JsonObject TrackJson(object t)
    {
        var o = new JsonObject { ["id"] = PersistentId(t) };
        foreach (var (key, prop) in ReadFields)
            o[key] = prop.EndsWith("Date") || prop == "DateAdded" ? Date(Com.TryGet(t, prop)) : Val(Com.TryGet(t, prop));
        var kind = Com.TryGet(t, "Kind") as int? ?? 0;
        o["isFile"] = kind == TrackKindFile;
        if (kind == TrackKindFile)
        {
            var loc = Com.TryGet(t, "Location") as string;
            o["location"] = string.IsNullOrEmpty(loc) ? null : loc;
            o["fileMissing"] = string.IsNullOrEmpty(loc) || !File.Exists(loc);
        }
        return o;
    }

    static readonly (string key, string prop)[] ReadFields =
    [
        ("name", "Name"), ("artist", "Artist"), ("album", "Album"), ("albumArtist", "AlbumArtist"),
        ("composer", "Composer"), ("genre", "Genre"), ("year", "Year"), ("trackNumber", "TrackNumber"),
        ("trackCount", "TrackCount"), ("discNumber", "DiscNumber"), ("duration", "Duration"),
        ("rating", "Rating"), ("ratingKind", "RatingKind"), ("albumRating", "AlbumRating"),
        ("albumRatingKind", "AlbumRatingKind"), ("playedCount", "PlayedCount"),
        ("playedDate", "PlayedDate"), ("skippedCount", "SkippedCount"), ("skippedDate", "SkippedDate"),
        ("enabled", "Enabled"), ("dateAdded", "DateAdded"), ("size", "Size"), ("bitRate", "BitRate"),
        ("comment", "Comment"),
    ];

    public JsonObject GetTrack(string id) => TrackJson(FindTrack(id));

    public JsonArray GetTracks(IEnumerable<string> ids)
    {
        var arr = new JsonArray();
        foreach (var id in ids)
        {
            try { arr.Add(TrackJson(FindTrack(id))); }
            catch (Exception e) { arr.Add(new JsonObject { ["id"] = id, ["error"] = e.Message }); }
        }
        return arr;
    }

    public JsonArray Playlists()
    {
        var arr = new JsonArray();
        var playlists = Com.Get(Com.Get(App, "LibrarySource")!, "Playlists")!;
        var count = (int)Com.Get(playlists, "Count")!;
        for (var i = 1; i <= count; i++)
        {
            var p = Com.Get(playlists, "Item", i)!;
            var kind = Com.TryGet(p, "Kind") as int? ?? 0;
            var special = Com.TryGet(p, "SpecialKind") as int? ?? 0;
            var parent = Com.TryGet(p, "Parent");
            arr.Add(new JsonObject
            {
                ["id"] = PersistentId(p),
                ["name"] = Com.TryGet(p, "Name") as string,
                ["kind"] = kind >= 0 && kind < PlaylistKinds.Length ? PlaylistKinds[kind] : "unknown",
                ["specialKind"] = SpecialKinds.GetValueOrDefault(special, special.ToString()),
                ["smart"] = Com.TryGet(p, "Smart") as bool? ?? false,
                ["parentId"] = parent != null ? PersistentId(parent) : null,
                ["trackCount"] = Com.TryGet(Com.Get(p, "Tracks")!, "Count") as int? ?? 0,
            });
        }
        return arr;
    }

    /// Track ids of a playlist, in playlist order. For a smart playlist this is
    /// what it contains right now.
    public JsonObject PlaylistTracks(string id, int offset, int limit)
    {
        var tracks = Com.Get(FindPlaylist(id), "Tracks")!;
        var count = (int)Com.Get(tracks, "Count")!;
        var ids = new JsonArray();
        var end = limit > 0 ? Math.Min(count, offset + limit) : count;
        for (var i = offset + 1; i <= end; i++)
            ids.Add(PersistentId(Com.Get(tracks, "Item", i)!));
        return new JsonObject { ["total"] = count, ["offset"] = offset, ["ids"] = ids };
    }

    /// File tracks whose file is gone. Walks the whole library through COM, so it
    /// is slow on big libraries; the app should prefer scanning the XML.
    public JsonObject FindDead(int offset, int limit)
    {
        var sw = Stopwatch.StartNew();
        var tracks = Com.Get(LibraryPlaylist(), "Tracks")!;
        var count = (int)Com.Get(tracks, "Count")!;
        var end = limit > 0 ? Math.Min(count, offset + limit) : count;
        var dead = new JsonArray();
        for (var i = offset + 1; i <= end; i++)
        {
            var t = Com.Get(tracks, "Item", i)!;
            if ((Com.TryGet(t, "Kind") as int? ?? 0) != TrackKindFile) continue;
            var loc = Com.TryGet(t, "Location") as string;
            if (string.IsNullOrEmpty(loc) || !File.Exists(loc))
                dead.Add(new JsonObject
                {
                    ["id"] = PersistentId(t),
                    ["name"] = Com.TryGet(t, "Name") as string,
                    ["artist"] = Com.TryGet(t, "Artist") as string,
                    ["location"] = string.IsNullOrEmpty(loc) ? null : loc,
                });
        }
        return new JsonObject
        {
            ["total"] = count, ["scanned"] = Math.Max(0, end - offset), ["dead"] = dead,
            ["elapsedMs"] = sw.ElapsedMilliseconds,
        };
    }

    // ---- writing ---------------------------------------------------------

    static readonly Dictionary<string, (string prop, Type type)> WriteFields = new()
    {
        ["name"] = ("Name", typeof(string)), ["artist"] = ("Artist", typeof(string)),
        ["album"] = ("Album", typeof(string)), ["albumArtist"] = ("AlbumArtist", typeof(string)),
        ["composer"] = ("Composer", typeof(string)), ["genre"] = ("Genre", typeof(string)),
        ["comment"] = ("Comment", typeof(string)), ["year"] = ("Year", typeof(int)),
        ["trackNumber"] = ("TrackNumber", typeof(int)), ["discNumber"] = ("DiscNumber", typeof(int)),
        ["rating"] = ("Rating", typeof(int)), ["albumRating"] = ("AlbumRating", typeof(int)),
        ["playedCount"] = ("PlayedCount", typeof(int)), ["playedDate"] = ("PlayedDate", typeof(DateTime)),
        ["skippedCount"] = ("SkippedCount", typeof(int)), ["skippedDate"] = ("SkippedDate", typeof(DateTime)),
        ["enabled"] = ("Enabled", typeof(bool)),
    };

    public JsonObject SetTrack(string id, JsonObject fields)
    {
        // Validate everything before changing anything.
        var changes = new List<(string prop, object value)>();
        foreach (var (key, node) in fields)
        {
            if (!WriteFields.TryGetValue(key, out var f))
                throw new BridgeException($"Field \"{key}\" can't be written. Writable: {string.Join(", ", WriteFields.Keys)}");
            // null clears a date (COM's empty date, which iTunes shows as never).
            if (node == null && f.type == typeof(DateTime)) { changes.Add((f.prop, new DateTime(1899, 12, 30))); continue; }
            if (node == null) throw new BridgeException($"Field \"{key}\" needs a value.");
            object value = f.type == typeof(string) ? node.GetValue<string>()
                : f.type == typeof(int) ? node.GetValue<int>()
                : f.type == typeof(bool) ? node.GetValue<bool>()
                // iTunes 10.7's setters take the date as UTC (unlike its getters,
                // which give local time), so the UTC clock time is passed as is.
                : DateTime.Parse(node.GetValue<string>(), CultureInfo.InvariantCulture,
                    DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal);
            if ((key == "rating" || key == "albumRating") && ((int)value < 0 || (int)value > 100))
                throw new BridgeException($"{key} must be 0-100 (20 per star).");
            if (f.type == typeof(int) && key != "rating" && key != "albumRating" && (int)value < 0)
                throw new BridgeException($"{key} can't be negative.");
            changes.Add((f.prop, value));
        }

        var track = FindTrack(id);
        EnsureBackup();
        foreach (var (prop, value) in changes) Com.Set(track, prop, value);
        var result = TrackJson(track);
        result["backupPath"] = _lastBackupPath;
        return result;
    }

    public JsonArray AddFiles(IEnumerable<string> paths)
    {
        var lib = LibraryPlaylist();
        var results = new JsonArray();
        foreach (var path in paths)
        {
            if (!File.Exists(path)) { results.Add(new JsonObject { ["path"] = path, ["error"] = "File not found" }); continue; }
            EnsureBackup();
            try
            {
                var status = Com.Call(lib, "AddFile", path);
                var added = new JsonArray();
                if (status != null)
                {
                    var waited = 0;
                    while (Com.TryGet(status, "InProgress") as bool? == true && waited < 30000) { Thread.Sleep(100); waited += 100; }
                    var tracks = Com.TryGet(status, "Tracks");
                    var n = tracks != null ? (int)Com.Get(tracks, "Count")! : 0;
                    for (var i = 1; i <= n; i++) added.Add(PersistentId(Com.Get(tracks!, "Item", i)!));
                }
                results.Add(new JsonObject { ["path"] = path, ["trackIds"] = added });
            }
            catch (Exception e) { results.Add(new JsonObject { ["path"] = path, ["error"] = e.Message }); }
        }
        return results;
    }

    /// Points a file track at a new location (moved or renamed file). The track
    /// keeps its plays, ratings, dates and playlist memberships.
    public JsonObject RelocateTrack(string id, string path)
    {
        if (!File.Exists(path)) throw new BridgeException($"File not found: {path}");
        var track = FindTrack(id);
        if ((Com.TryGet(track, "Kind") as int? ?? 0) != TrackKindFile)
            throw new BridgeException("Only file tracks can be relinked.");
        EnsureBackup();
        Com.Set(track, "Location", path);
        var result = TrackJson(track);
        result["backupPath"] = _lastBackupPath;
        return result;
    }

    /// Removes a track from the iTunes library (not the file on disk). Needs confirm: true.
    public JsonObject DeleteTrack(string id, bool confirm)
    {
        if (!confirm) throw new BridgeException("delete_track needs \"confirm\": true.");
        var track = FindTrack(id);
        var name = Com.TryGet(track, "Name") as string;
        EnsureBackup();
        Com.Call(track, "Delete");
        return new JsonObject { ["id"] = id, ["name"] = name, ["deleted"] = true };
    }

    // ---- playlists -------------------------------------------------------

    /// Regular playlists the user made: not smart, not a folder, not built in.
    object EditablePlaylist(string id)
    {
        var p = FindPlaylist(id);
        var kind = Com.TryGet(p, "Kind") as int? ?? 0;
        var special = Com.TryGet(p, "SpecialKind") as int? ?? 0;
        if (kind != 2 || special != 0) throw new BridgeException("Only your own (non-smart) playlists can be changed.");
        if (Com.TryGet(p, "Smart") as bool? == true) throw new BridgeException("Smart playlists can't be changed by hand.");
        return p;
    }

    List<string> TrackIdsOf(object playlist)
    {
        var tracks = Com.Get(playlist, "Tracks")!;
        var count = (int)Com.Get(tracks, "Count")!;
        var ids = new List<string>(count);
        for (var i = 1; i <= count; i++) ids.Add(PersistentId(Com.Get(tracks, "Item", i)!));
        return ids;
    }

    JsonObject PlaylistJson(object p) => new()
    {
        ["id"] = PersistentId(p),
        ["name"] = Com.TryGet(p, "Name") as string,
        ["parentId"] = Com.TryGet(p, "Parent") is { } parent ? PersistentId(parent) : null,
        ["trackIds"] = new JsonArray(TrackIdsOf(p).Select(t => (JsonNode)t).ToArray()),
    };

    /// Makes a playlist hold exactly [want], in that order, touching as little
    /// as possible: removals only, additions at the end only, or (to reorder)
    /// keeping what already matches at the start and rebuilding the rest.
    /// iTunes has no "move" command, so rebuilding is how it reorders.
    public JsonObject PlaylistSet(string id, List<string> want)
    {
        var p = EditablePlaylist(id);
        var have = TrackIdsOf(p);
        if (have.SequenceEqual(want)) return PlaylistJson(p);
        var tracks = Com.Get(p, "Tracks")!;
        var add = new List<string>();

        // Removals only: [want] is [have] with some songs taken out.
        var keep = new bool[have.Count];
        var w = 0;
        for (var i = 0; i < have.Count && w < want.Count; i++)
            if (have[i] == want[w]) { keep[i] = true; w++; }
        if (w < want.Count)
        {
            // Otherwise keep the part at the start that already matches.
            var prefix = 0;
            while (prefix < have.Count && prefix < want.Count && have[prefix] == want[prefix]) prefix++;
            for (var i = 0; i < have.Count; i++) keep[i] = i < prefix;
            add = want.Skip(prefix).ToList();
        }
        var library = Com.Get(LibraryPlaylist(), "Tracks")!;
        var toAdd = add.Select(t => FindTrackIn(library, t)).ToList(); // check all before changing
        EnsureBackup();
        for (var i = have.Count - 1; i >= 0; i--)
            if (!keep[i]) Com.Call(Com.Get(tracks, "Item", i + 1)!, "Delete");
        foreach (var t in toAdd) Com.Call(p, "AddTrack", t);
        var result = PlaylistJson(p);
        result["backupPath"] = _lastBackupPath;
        return result;
    }

    object FindTrackIn(object libraryTracks, string id)
    {
        var (hi, lo) = SplitId(id);
        return Com.Get(libraryTracks, "ItemByPersistentID", hi, lo) ?? throw new BridgeException($"No track with id {id}");
    }

    /// New empty playlist, at the top or inside a playlist folder.
    public JsonObject PlaylistCreate(string name, string? parentId)
    {
        if (string.IsNullOrWhiteSpace(name)) throw new BridgeException("The playlist needs a name.");
        object? folder = null;
        if (parentId != null)
        {
            folder = FindPlaylist(parentId);
            if ((Com.TryGet(folder, "SpecialKind") as int? ?? 0) != 4) throw new BridgeException("That is not a playlist folder.");
        }
        EnsureBackup();
        var p = folder != null ? Com.Call(folder, "CreatePlaylist", name.Trim())! : Com.Call(App, "CreatePlaylist", name.Trim())!;
        var result = PlaylistJson(p);
        result["backupPath"] = _lastBackupPath;
        return result;
    }

    public JsonObject PlaylistRename(string id, string name)
    {
        if (string.IsNullOrWhiteSpace(name)) throw new BridgeException("The playlist needs a name.");
        var p = FindPlaylist(id);
        var kind = Com.TryGet(p, "Kind") as int? ?? 0;
        var special = Com.TryGet(p, "SpecialKind") as int? ?? 0;
        if (kind != 2 || (special != 0 && special != 4)) throw new BridgeException("Only your own playlists and folders can be renamed.");
        EnsureBackup();
        Com.Set(p, "Name", name.Trim());
        var result = PlaylistJson(p);
        result["backupPath"] = _lastBackupPath;
        return result;
    }

    /// Deletes a playlist (smart or not, never a folder or a built-in one).
    /// Its songs stay in the library. Needs confirm: true.
    public JsonObject PlaylistDelete(string id, bool confirm)
    {
        if (!confirm) throw new BridgeException("playlist_delete needs \"confirm\": true.");
        var p = FindPlaylist(id);
        var kind = Com.TryGet(p, "Kind") as int? ?? 0;
        var special = Com.TryGet(p, "SpecialKind") as int? ?? 0;
        if (kind != 2 || special != 0) throw new BridgeException("Only your own playlists can be deleted here (not folders).");
        var name = Com.TryGet(p, "Name") as string;
        EnsureBackup();
        Com.Call(p, "Delete");
        return new JsonObject { ["id"] = id, ["name"] = name, ["deleted"] = true, ["backupPath"] = _lastBackupPath };
    }

    // ---- backups ---------------------------------------------------------

    string LibraryItlPath()
    {
        var xml = Com.Get(App, "LibraryXMLPath") as string
                  ?? throw new BridgeException("iTunes did not report its library location.");
        return Path.Combine(Path.GetDirectoryName(xml)!, "iTunes Library.itl");
    }

    /// Copies the .itl into iTunes' own "Previous iTunes Libraries" folder.
    public JsonObject Backup()
    {
        var itl = LibraryItlPath();
        if (!File.Exists(itl)) throw new BridgeException($"Library file not found: {itl}");
        var dir = Path.Combine(Path.GetDirectoryName(itl)!, "Previous iTunes Libraries");
        Directory.CreateDirectory(dir);
        var dest = Path.Combine(dir, $"iTunes Library {DateTime.Now:yyyy-MM-dd HHmmss} (sync app backup).itl");
        using (var src = new FileStream(itl, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        using (var dst = new FileStream(dest, FileMode.CreateNew, FileAccess.Write))
            src.CopyTo(dst);
        _backedUpThisSession = true;
        _lastBackupPath = dest;
        return new JsonObject { ["path"] = dest, ["bytes"] = new FileInfo(dest).Length };
    }

    void EnsureBackup()
    {
        if (!_backedUpThisSession) Backup();
    }
}

static class Program
{
    static StreamWriter? _out;

    [STAThread]
    static int Main()
    {
        // Read and write the std streams directly: as a WinExe there is no console
        // whose encoding could be set.
        using var input = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
        _out = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false)) { AutoFlush = true };
        var itunes = new Itunes();
        var json = new JsonSerializerOptions { WriteIndented = false };

        string? line;
        while ((line = input.ReadLine()) != null)
        {
            line = line.TrimStart('﻿', 'ï', '»', '¿'); // byte-order mark, decoded or not
            if (string.IsNullOrWhiteSpace(line)) continue;
            JsonNode? id = null;
            JsonObject response;
            try
            {
                var req = JsonNode.Parse(line) as JsonObject ?? throw new BridgeException("Request must be a JSON object.");
                id = req["id"]?.DeepClone();
                var cmd = req["cmd"]?.GetValue<string>() ?? throw new BridgeException("Missing \"cmd\".");
                var args = req["args"] as JsonObject ?? new JsonObject();
                string Str(string k) => args[k]?.GetValue<string>() ?? throw new BridgeException($"Missing \"{k}\".");
                int Int(string k, int d) => args[k]?.GetValue<int>() ?? d;
                IEnumerable<string> Strs(string k) =>
                    (args[k] as JsonArray ?? throw new BridgeException($"Missing \"{k}\" array.")).Select(n => n!.GetValue<string>());

                JsonNode? result = cmd switch
                {
                    "ping" => "pong",
                    "connect" => itunes.Connect(),
                    "disconnect" => Done(itunes.Disconnect),
                    "status" => itunes.Status(),
                    "playlists" => itunes.Playlists(),
                    "playlist_tracks" => itunes.PlaylistTracks(Str("id"), Int("offset", 0), Int("limit", 0)),
                    "get_track" => itunes.GetTrack(Str("id")),
                    "get_tracks" => itunes.GetTracks(Strs("ids")),
                    "set_track" => itunes.SetTrack(Str("id"), args["fields"] as JsonObject ?? throw new BridgeException("Missing \"fields\".")),
                    "add_files" => itunes.AddFiles(Strs("paths")),
                    "relocate_track" => itunes.RelocateTrack(Str("id"), Str("path")),
                    "delete_track" => itunes.DeleteTrack(Str("id"), args["confirm"]?.GetValue<bool>() ?? false),
                    "playlist_set" => itunes.PlaylistSet(Str("id"), Strs("trackIds").ToList()),
                    "playlist_create" => itunes.PlaylistCreate(Str("name"), args["parentId"]?.GetValue<string>()),
                    "playlist_rename" => itunes.PlaylistRename(Str("id"), Str("name")),
                    "playlist_delete" => itunes.PlaylistDelete(Str("id"), args["confirm"]?.GetValue<bool>() ?? false),
                    "find_dead" => itunes.FindDead(Int("offset", 0), Int("limit", 0)),
                    "backup" => itunes.Backup(),
                    "quit" => null,
                    _ => throw new BridgeException($"Unknown command \"{cmd}\"."),
                };
                response = new JsonObject { ["id"] = id, ["ok"] = true, ["result"] = result };
                if (cmd == "quit") { Write(response, json); break; }
            }
            catch (Exception e)
            {
                var msg = e is COMException ce ? $"iTunes error 0x{ce.HResult:X8}: {ce.Message}" : e.Message;
                response = new JsonObject { ["id"] = id, ["ok"] = false, ["error"] = msg };
            }
            Write(response, json);
        }

        itunes.Disconnect();
        return 0;
    }

    static JsonNode Done(Action a) { a(); return true; }

    static void Write(JsonObject o, JsonSerializerOptions opts)
    {
        _out!.WriteLine(o.ToJsonString());
    }
}
