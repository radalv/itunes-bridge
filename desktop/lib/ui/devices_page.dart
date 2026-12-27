import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../shell.dart';
import '../sync/adb.dart';
import '../sync/manifest.dart';
import '../sync/pc_network.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_models.dart';
import 'format.dart';

/// Phone sync: the server switches, pairing, and per-phone choices.
class DevicesPage extends StatelessWidget {
  const DevicesPage({super.key, required this.sync});
  final SyncController sync;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _ServerCard(sync: sync),
          const SizedBox(height: 16),
          if (sync.config.devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text('No phones paired yet. Press "Pair a phone" and enter the code in the phone app.',
                    style: Theme.of(context).textTheme.bodyMedium),
              ),
            ),
          for (final d in sync.config.devices) ...[
            _DeviceCard(key: ValueKey(d.id), sync: sync, device: d),
            const SizedBox(height: 16),
          ],
          _LogCard(sync: sync),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.trailing});
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
            ?trailing,
          ]),
          const SizedBox(height: 10),
          child,
        ]),
      ),
    );
  }
}

class _ServerCard extends StatefulWidget {
  const _ServerCard({required this.sync});
  final SyncController sync;

  @override
  State<_ServerCard> createState() => _ServerCardState();
}

class _ServerCardState extends State<_ServerCard> {
  List<PcAddress> _networks = const [];
  late final Timer _networkCheck;

  List<String> get _addresses => [for (final a in _networks) a.address];

  @override
  void initState() {
    super.initState();
    _checkNetwork();
    // Follows changes made in Windows Settings while the tab is open.
    _networkCheck = Timer.periodic(const Duration(seconds: 5), (_) => _checkNetwork());
  }

  @override
  void dispose() {
    _networkCheck.cancel();
    super.dispose();
  }

  Future<void> _checkNetwork() async {
    final a = await readPhoneAddresses();
    if (mounted) setState(() => _networks = a);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.sync;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final c = s.config;
    // A phone connected over Wi-Fi right now proves Windows lets it through.
    final publicNetwork = c.enabled &&
        c.wifi &&
        s.running &&
        _networks.any((a) => a.isPublic) &&
        !s.sessions.values.any((l) => !l.viaUsb);

    final String status;
    if (!c.enabled) {
      status = 'Sync is off';
    } else if (s.serverError != null) {
      status = s.serverError!;
    } else if (!s.running) {
      status = 'Starting…';
    } else if (c.wifi) {
      status = 'Ready for phones on Wi-Fi (${_addresses.isEmpty ? 'this PC' : _addresses.join(', ')}, port ${c.port}) and USB';
    } else {
      status = 'Ready for phones on USB. Turn on Wi-Fi sync to sync without a cable.';
    }

    final usb = switch (s.adb.status) {
      AdbStatus.off => 'USB: off',
      AdbStatus.notInstalled => 'USB: needs Android platform-tools (adb), which wasn\'t found',
      AdbStatus.starting => 'USB: starting adb…',
      AdbStatus.error => 'USB: ${s.adb.error}',
      AdbStatus.watching => s.adb.phones.isEmpty
          ? 'USB: no phone plugged in (USB debugging must be on)'
          : 'USB: ${s.adb.phones.values.map((p) => switch (p.state) {
                'device' => p.error ?? '${p.label}${p.reversed ? ' connected' : ' connecting…'}',
                'unauthorized' => '${p.label}: allow USB debugging on the phone',
                _ => '${p.label}: ${p.state}',
              }).join(' · ')}',
    };

    return _Section(
      title: 'Phone sync',
      trailing: FilledButton.icon(
        onPressed: c.enabled && s.running ? () => _pair(context) : null,
        icon: const Icon(Icons.add_link, size: 18),
        label: const Text('Pair a phone'),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(
            s.serverError != null ? Icons.error_outline : (s.running ? Icons.check_circle_outline : Icons.pause_circle_outline),
            size: 18,
            color: s.serverError != null ? theme.colorScheme.error : theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(status)),
        ]),
        const SizedBox(height: 4),
        Padding(padding: const EdgeInsets.only(left: 26), child: Text(usb, style: muted)),
        if (publicNetwork) ...[const SizedBox(height: 12), const _PublicNetworkWarning()],
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: c.enabled,
          onChanged: (v) => s.setEnabled(v),
          title: const Text('Let phones sync with this PC'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: c.wifi,
          onChanged: c.enabled ? (v) => s.setWifi(v) : null,
          title: const Text('Wi-Fi sync'),
          subtitle: const Text('The first time, Windows asks whether iTunes Bridge may use the network: '
              'allow it on private networks. USB sync works without this.'),
        ),
      ]),
    );
  }

  Future<void> _pair(BuildContext context) async {
    widget.sync.startPairing();
    await showDialog<void>(
      context: context,
      builder: (_) => _PairDialog(sync: widget.sync, addresses: _addresses),
    );
    widget.sync.stopPairing();
  }
}

/// Shown while Windows has the network as Public, where phones can't get in.
class _PublicNetworkWarning extends StatelessWidget {
  const _PublicNetworkWarning();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(8)),
      child: Row(children: [
        Icon(Icons.warning_amber, size: 20, color: scheme.onErrorContainer),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'Phones may not find this PC on Wi-Fi: Windows has this network set as Public and usually blocks them. '
            'If this is your home network, open its properties in Windows Settings and choose "Private network".',
            style: TextStyle(color: scheme.onErrorContainer),
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: Shell.openNetworkSettings,
          style: TextButton.styleFrom(foregroundColor: scheme.onErrorContainer),
          child: const Text('Open settings'),
        ),
      ]),
    );
  }
}

class _PairDialog extends StatefulWidget {
  const _PairDialog({required this.sync, required this.addresses});
  final SyncController sync;
  final List<String> addresses;

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.sync;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final paired = s.lastPairedId == null ? null : s.config.devices.where((d) => d.id == s.lastPairedId).firstOrNull;
        final left = s.pairingUntil?.difference(DateTime.now());
        final Widget body;
        if (paired != null) {
          body = Text('${paired.name} is paired. Now choose what to put on it.');
        } else if (!s.pairingOpen) {
          body = const Text('The code expired. Close this and press "Pair a phone" again.');
        } else {
          body = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('In the phone app, choose "Pair with PC" and enter this code:'),
            const SizedBox(height: 16),
            Center(
              child: SelectableText(
                '${s.pairingCode!.substring(0, 3)} ${s.pairingCode!.substring(3)}',
                style: theme.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w600, letterSpacing: 4),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              s.config.wifi
                  ? 'On Wi-Fi the phone finds this PC by itself. If it doesn\'t, enter '
                      '${widget.addresses.isEmpty ? 'this PC\'s address' : widget.addresses.join(' or ')} and port ${s.config.port}.'
                  : 'Plug the phone in with USB debugging on, or turn on Wi-Fi sync first.',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Text('Code valid for ${left == null ? 0 : left.inMinutes}:${((left?.inSeconds ?? 0) % 60).toString().padLeft(2, '0')}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ]);
        }
        return AlertDialog(
          title: Text(paired != null ? 'Phone paired' : 'Pair a phone'),
          content: SizedBox(width: 380, child: body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(paired != null ? 'Done' : 'Cancel')),
          ],
        );
      },
    );
  }
}

class _DeviceCard extends StatefulWidget {
  const _DeviceCard({super.key, required this.sync, required this.device});
  final SyncController sync;
  final SyncDevice device;

  @override
  State<_DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<_DeviceCard> {
  String? _summaryKey;
  Manifest? _summary;

  /// Folders opened in the playlist list (all start closed).
  final _open = <String>{};
  String _filter = '';

  SyncDevice get d => widget.device;

  /// Songs and size of the selection, from iTunes' data (no disk access).
  Manifest? _selection(Library? lib) {
    if (lib == null) return null;
    final key = '${identityHashCode(lib)}|${lib.tracks.length}|${d.playlistIds.join(',')}';
    if (key != _summaryKey) {
      _summaryKey = key;
      _summary = buildManifest(lib, d.playlistIds);
    }
    return _summary;
  }

  void _toggle(String id, bool on) => widget.sync.updateDevice(d, (d) => on ? d.playlistIds.add(id) : d.playlistIds.remove(id));

  @override
  Widget build(BuildContext context) {
    final s = widget.sync;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final lib = s.lib.library;
    final live = s.sessions[d.id];
    final sel = _selection(lib);

    final connection = live != null
        ? (live.viaUsb ? 'Connected by USB' : 'Connected on Wi-Fi')
        : 'Not connected${d.lastSeen == null ? '' : ' · last seen ${fmtDayTime(d.lastSeen)}'}';
    final lastSync = d.lastSync == null
        ? 'Never synced'
        : 'Last sync ${fmtDayTime(d.lastSync)}${d.lastResult == 'ok' ? '' : ' (${d.lastResult})'}';
    final storage = [
      if (d.songsOnPhone != null) '${fmtInt(d.songsOnPhone!)} songs on the phone',
      if (d.freeBytes != null) '${fmtBytes(d.freeBytes!)} free${d.totalBytes == null ? '' : ' of ${fmtBytes(d.totalBytes!)}'}',
    ].join(' · ');
    final tooBig = sel != null && d.freeBytes != null && sel.totalBytes > d.freeBytes! + _onPhoneEstimate(sel);

    return _Section(
      title: '${d.name}${d.model == null || d.model == d.name ? '' : '  (${d.model})'}',
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        FilledButton.tonalIcon(
          onPressed: live == null ? null : () => s.requestSync(d),
          icon: const Icon(Icons.sync, size: 18),
          label: const Text('Sync now'),
        ),
        const SizedBox(width: 8),
        IconButton(tooltip: 'Forget this phone', icon: const Icon(Icons.link_off), onPressed: () => _forget(context)),
      ]),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$connection · $lastSync', style: muted),
        if (storage.isNotEmpty) Text(storage, style: muted),
        if (live?.stage != null) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: live!.total == 0 ? null : live.done / live.total),
          const SizedBox(height: 4),
          Text(
              '${switch (live.stage) {
                'stats' => 'Sending plays and ratings',
                'files' => 'Copying songs',
                'playlists' => 'Writing playlists',
                _ => live.stage,
              }} ${live.total == 0 ? '' : '${live.done} of ${live.total}'}${live.current == null ? '' : ' · ${live.current}'}',
              style: muted),
        ],
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            flex: 3,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('What to put on this phone', style: theme.textTheme.labelLarge)),
                SizedBox(
                  width: 220,
                  height: 34,
                  child: TextField(
                    decoration: const InputDecoration(
                      isDense: true,
                      prefixIcon: Icon(Icons.search, size: 18),
                      hintText: 'Find a playlist',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => _filter = v.trim().toLowerCase()),
                  ),
                ),
              ]),
              const SizedBox(height: 6),
              Container(
                height: 280,
                decoration: BoxDecoration(
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: lib == null ? const Center(child: Text('Loading the library…')) : _playlistList(lib),
              ),
              const SizedBox(height: 6),
              if (sel != null)
                Text(
                  d.playlistIds.isEmpty
                      ? 'Nothing selected yet'
                      : '${fmtInt(sel.entries.length)} songs · ${fmtBytes(sel.totalBytes)} · '
                          '${sel.playlists.length} playlist${sel.playlists.length == 1 ? '' : 's'}'
                          '${sel.skippedCount == 0 ? '' : ' · ${sel.skippedCount} left out (${sel.skipped.keys.join(', ')})'}',
                  style: tooBig ? muted?.copyWith(color: theme.colorScheme.error) : muted,
                ),
              if (tooBig) Text('That may not fit in the phone\'s free space.', style: muted?.copyWith(color: theme.colorScheme.error)),
            ]),
          ),
          const SizedBox(width: 20),
          Expanded(
            flex: 2,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Options', style: theme.textTheme.labelLarge),
              _switch('Send plays, skips and ratings back to iTunes', d.twoWayStats, (v) => d.twoWayStats = v),
              _switch('Remove songs from the phone when they\'re no longer selected', d.deleteRemoved,
                  (v) => d.deleteRemoved = v),
              _switch('Copy playlists as .m3u files', d.writeM3u, (v) => d.writeM3u = v),
              _switch('Sync when the phone finds this PC (Wi-Fi or USB)', d.autoSync, (v) => d.autoSync = v),
              const SizedBox(height: 4),
              Row(children: [
                const Expanded(child: Text('Also sync on a schedule')),
                DropdownButton<int>(
                  value: const [0, 1, 6, 12, 24].contains(d.scheduleHours) ? d.scheduleHours : 0,
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Off')),
                    DropdownMenuItem(value: 1, child: Text('Every hour')),
                    DropdownMenuItem(value: 6, child: Text('Every 6 hours')),
                    DropdownMenuItem(value: 12, child: Text('Every 12 hours')),
                    DropdownMenuItem(value: 24, child: Text('Once a day')),
                  ],
                  onChanged: (v) => s.updateDevice(d, (d) => d.scheduleHours = v ?? 0),
                ),
              ]),
              Text('Only changes are copied: songs already on the phone stay. '
                  'Options take effect at the phone\'s next sync.', style: muted),
            ]),
          ),
        ]),
      ]),
    );
  }

  /// Rough size of what's already on the phone from this selection (it gets
  /// freed or reused), so the "may not fit" warning isn't shown after the first sync.
  int _onPhoneEstimate(Manifest sel) =>
      d.songsOnPhone == null || sel.entries.isEmpty ? 0 : (sel.totalBytes * (d.songsOnPhone! / sel.entries.length)).round();

  Widget _switch(String label, bool value, void Function(bool) set) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        value: value,
        onChanged: (v) => widget.sync.updateDevice(d, (_) => set(v)),
        title: Text(label),
      );

  /// Built-in iTunes lists with nothing in them (Movies, Genius...) are left out.
  bool _listed(Playlist p) => p.isFolder || p.distinguishedKind == null || p.trackIds.isNotEmpty;

  String _note(Playlist p) => p.isFolder ? 'folder' : '${fmtInt(p.trackIds.length)}${p.isSmart ? ' · smart' : ''}';

  /// Folder path above a playlist ("Estadisticas / "), empty at the top level.
  String _pathOf(Library lib, Playlist p) {
    final parts = <String>[];
    var parent = p.parentId == null ? null : lib.playlistById[p.parentId];
    while (parent != null) {
      parts.insert(0, parent.name);
      parent = parent.parentId == null ? null : lib.playlistById[parent.parentId];
    }
    return parts.isEmpty ? '' : '${parts.join(' / ')} / ';
  }

  /// Whether a folder above this playlist is ticked (then it goes along anyway).
  bool _inTickedFolder(Library lib, Playlist p) {
    var parent = p.parentId == null ? null : lib.playlistById[p.parentId];
    while (parent != null) {
      if (d.playlistIds.contains(parent.id)) return true;
      parent = parent.parentId == null ? null : lib.playlistById[parent.parentId];
    }
    return false;
  }

  /// Ticked playlists inside a folder, at any depth.
  int _tickedInside(Library lib, String folderId) {
    var n = 0;
    for (final c in lib.childrenOf(folderId)) {
      if (d.playlistIds.contains(c.id)) n++;
      if (c.isFolder) n += _tickedInside(lib, c.id);
    }
    return n;
  }

  Widget _playlistList(Library lib) {
    final theme = Theme.of(context);
    final rows = <Widget>[];
    final master = lib.master;
    final whole = master != null && d.playlistIds.contains(master.id);
    Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
          child: Text(text,
              style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant, letterSpacing: 1)),
        );

    // Searching: every matching playlist or folder, with its folder path.
    if (_filter.isNotEmpty) {
      for (final p in lib.playlists) {
        if (p.isMaster || !_listed(p) || !p.name.toLowerCase().contains(_filter)) continue;
        final locked = whole || _inTickedFolder(lib, p);
        final on = d.playlistIds.contains(p.id);
        rows.add(_check('${_pathOf(lib, p)}${p.name}', _note(p), 0, on || locked, locked ? null : (v) => _toggle(p.id, v)));
      }
      if (rows.isEmpty) {
        rows.add(Padding(
          padding: const EdgeInsets.all(16),
          child: Text('No playlists match', style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
        ));
      }
      return ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: rows);
    }

    // Ticked first, so what goes to the phone is always in view.
    final ticked = [
      for (final p in lib.playlists)
        if (!p.isMaster && d.playlistIds.contains(p.id)) p,
    ];
    if (ticked.isNotEmpty || whole) {
      rows.add(heading('ON THIS PHONE'));
      if (whole) rows.add(_check('Whole library', '${fmtInt(lib.tracks.length)} songs', 0, true, (v) => _toggle(master.id, v)));
      for (final p in ticked) {
        rows.add(_check('${_pathOf(lib, p)}${p.name}', _note(p), 0, true, (v) => _toggle(p.id, v)));
      }
      rows.add(heading('ALL PLAYLISTS'));
    }

    if (master != null && !whole) {
      rows.add(_check('Whole library', '${fmtInt(lib.tracks.length)} songs', 0, false, (v) => _toggle(master.id, v)));
    }
    void walk(String? parent, int depth, bool parentOn) {
      for (final p in lib.childrenOf(parent).where(_listed)) {
        final on = d.playlistIds.contains(p.id);
        final open = _open.contains(p.id);
        final inside = p.isFolder && !open ? _tickedInside(lib, p.id) : 0;
        rows.add(_check(
          p.name,
          inside > 0 ? 'folder · $inside ticked' : _note(p),
          depth,
          on || parentOn || whole,
          parentOn || whole ? null : (v) => _toggle(p.id, v),
          folderOpen: p.isFolder ? open : null,
          onFolder: () => setState(() => open ? _open.remove(p.id) : _open.add(p.id)),
        ));
        if (p.isFolder && open) walk(p.id, depth + 1, on || parentOn);
      }
    }

    walk(null, 0, false);
    return ListView(padding: const EdgeInsets.symmetric(vertical: 4), children: rows);
  }

  Widget _check(String label, String note, int depth, bool value, void Function(bool)? onChanged,
      {bool? folderOpen, VoidCallback? onFolder}) {
    final theme = Theme.of(context);
    return InkWell(
      // On a folder, clicking the name opens it; the box ticks it.
      onTap: folderOpen != null ? onFolder : (onChanged == null ? null : () => onChanged(!value)),
      child: SizedBox(
        height: 30,
        child: Row(children: [
          SizedBox(width: 4.0 + depth * 18),
          SizedBox(
            width: 22,
            child: folderOpen == null
                ? null
                : InkWell(onTap: onFolder, child: Icon(folderOpen ? Icons.expand_more : Icons.chevron_right, size: 18)),
          ),
          Checkbox(value: value, onChanged: onChanged == null ? null : (v) => onChanged(v ?? false)),
          Expanded(child: Text(label, overflow: TextOverflow.ellipsis)),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(note, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
        ]),
      ),
    );
  }

  Future<void> _forget(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Forget ${d.name}?'),
        content: const Text('The phone can no longer sync with this PC until you pair it again. '
            'Music already on the phone stays there.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Forget')),
        ],
      ),
    );
    if (ok == true) await widget.sync.forgetDevice(d);
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.sync});
  final SyncController sync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Section(
      title: 'Activity',
      child: sync.log.isEmpty
          ? Text('Nothing yet.', style: theme.textTheme.bodySmall)
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final e in sync.log.take(40))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1),
                  child: Text('${fmtTime(e.at)}  ${e.message}',
                      style: theme.textTheme.bodySmall?.copyWith(color: e.error ? theme.colorScheme.error : null)),
                ),
            ]),
    );
  }
}
