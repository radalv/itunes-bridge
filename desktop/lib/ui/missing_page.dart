import 'package:material_ui/material_ui.dart';

import '../folder_scan.dart';
import '../folder_watch_controller.dart';
import '../models.dart';
import '../shell.dart';
import 'format.dart';
import 'stars.dart';

/// Songs whose file is gone, plus possible moves waiting for a yes/no.
class MissingPage extends StatefulWidget {
  const MissingPage({super.key, required this.watch});
  final FolderWatchController watch;

  @override
  State<MissingPage> createState() => _MissingPageState();
}

class _MissingPageState extends State<MissingPage> {
  final _selected = <String>{};
  bool _busy = false;

  FolderWatchController get w => widget.watch;

  Future<void> _remove() async {
    final ids = _selected.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${ids.length} song${ids.length == 1 ? '' : 's'} from iTunes?'),
        content: const Text(
            'Their entries, with plays, ratings and playlist places, are removed from your iTunes library. '
            'No files are deleted (the files are already gone).\n\n'
            'This can\'t be undone here. The backup made before the first change lets you go back if needed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove from iTunes')),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await w.removeFromItunes(ids);
      _selected.removeWhere((id) => !w.missingIds.contains(id));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _locate(Track t) async {
    final path = await Shell.pickMusicFile('Where is "${t.displayName}" now?');
    if (path == null) return;
    setState(() => _busy = true);
    try {
      await w.locate(t.id, path);
      _selected.remove(t.id);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: w,
      builder: (context, _) {
        final theme = Theme.of(context);
        final lib = w.lib.library;
        final tracks = [for (final id in w.missingIds) ?lib?.byId[id]];
        _selected.removeWhere((id) => !w.missingIds.contains(id));
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                  tracks.isEmpty ? 'No missing files' : '${fmtInt(tracks.length)} songs whose file is missing',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              if (tracks.isNotEmpty) ...[
                TextButton(
                  onPressed: () => setState(() =>
                      _selected.length == tracks.length ? _selected.clear() : _selected.addAll(tracks.map((t) => t.id))),
                  child: Text(_selected.length == tracks.length ? 'Select none' : 'Select all'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _selected.isEmpty || _busy ? null : _remove,
                  icon: const Icon(Icons.playlist_remove, size: 18),
                  label: Text('Remove ${_selected.isEmpty ? '' : '${_selected.length} '}from iTunes'),
                ),
              ],
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: w.scanning ? null : () => w.scanNow(),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Check again'),
              ),
            ]),
          ),
          if (w.unavailableRoots.isNotEmpty)
            _Banner(
              icon: Icons.usb_off,
              text: 'Not connected: ${w.unavailableRoots.map((r) => r.toUpperCase()).join(', ')}. '
                  'Songs stored there are not counted as missing.',
            ),
          if (w.lastScanAt == null)
            const _Banner(icon: Icons.info_outline, text: 'Run a scan (Folder watch → Scan now) to check your library.'),
          for (final r in w.pendingRelinks) _RelinkTile(watch: w, relink: r),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              itemCount: tracks.length,
              itemBuilder: (context, i) {
                final t = tracks[i];
                return CheckboxListTile(
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _selected.contains(t.id),
                  onChanged: (v) => setState(() => v == true ? _selected.add(t.id) : _selected.remove(t.id)),
                  title: Row(children: [
                    Expanded(child: Text('${t.displayName} — ${t.artist ?? ''}', overflow: TextOverflow.ellipsis)),
                    StarRating(value: t.rating, computed: t.ratingComputed, size: 13),
                    const SizedBox(width: 12),
                    Text('${t.playCount} plays', style: theme.textTheme.bodySmall),
                  ]),
                  subtitle: Text(t.location ?? '(no location)', overflow: TextOverflow.ellipsis),
                  secondary: TextButton(onPressed: _busy ? null : () => _locate(t), child: const Text('Locate…')),
                );
              },
            ),
          ),
        ]);
      },
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: scheme.secondaryContainer, borderRadius: BorderRadius.circular(8)),
      child: Row(children: [
        Icon(icon, size: 18, color: scheme.onSecondaryContainer),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(color: scheme.onSecondaryContainer))),
      ]),
    );
  }
}

class _RelinkTile extends StatelessWidget {
  const _RelinkTile({required this.watch, required this.relink});
  final FolderWatchController watch;
  final Relink relink;
  @override
  Widget build(BuildContext context) {
    final t = watch.lib.library?.byId[relink.trackId];
    if (t == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.tertiary),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(children: [
        Icon(Icons.drive_file_move_outline, color: scheme.tertiary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Is "${t.displayName}" (${t.playCount} plays) now this file?',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Text('Was: ${t.location ?? '?'}', overflow: TextOverflow.ellipsis),
            Text('Now: ${relink.newPath}', overflow: TextOverflow.ellipsis),
            Text('Same size and type, different name.', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
        TextButton(onPressed: () => watch.rejectRelink(relink), child: const Text('No')),
        FilledButton(onPressed: () => watch.acceptRelink(relink), child: const Text('Yes, relink')),
      ]),
    );
  }
}
