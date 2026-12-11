import 'package:material_ui/material_ui.dart';

import '../folder_watch_controller.dart';
import '../models.dart';
import 'format.dart';
import 'stars.dart';

/// Groups of songs with the same artist and title and about the same length.
/// You pick which copy to keep; the others are removed from iTunes (files stay).
class DuplicatesPage extends StatefulWidget {
  const DuplicatesPage({super.key, required this.watch});
  final FolderWatchController watch;

  @override
  State<DuplicatesPage> createState() => _DuplicatesPageState();
}

class _DuplicatesPageState extends State<DuplicatesPage> {
  final _keep = <String, String>{}; // group key (first id) -> id to keep
  bool _merge = true;
  bool _busy = false;

  FolderWatchController get w => widget.watch;

  /// Suggested copy to keep: most plays, then highest bit rate, then oldest.
  static Track _best(List<Track> group) {
    final sorted = [...group]..sort((a, b) {
        var c = b.playCount.compareTo(a.playCount);
        if (c == 0) c = (b.bitRate ?? 0).compareTo(a.bitRate ?? 0);
        if (c == 0) c = (a.dateAdded ?? DateTime(3000)).compareTo(b.dateAdded ?? DateTime(3000));
        return c;
      });
    return sorted.first;
  }

  Future<bool> _confirm(int groups, int removing) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Remove $removing duplicate${removing == 1 ? '' : 's'} from iTunes?'),
          content: Text(
              'In ${groups == 1 ? 'this group' : 'each of the $groups groups'}, the selected copy is kept'
              '${_merge ? ' and gets the others\' plays and skips added, the highest rating and the latest dates' : ''}. '
              'The other entries are removed from your iTunes library; their files stay on disk.\n\n'
              'This can\'t be undone here. The backup made before the first change lets you go back if needed.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove duplicates')),
          ],
        ),
      ) ==
      true;

  Future<void> _resolve(List<List<Track>> groups) async {
    final removing = groups.fold<int>(0, (n, g) => n + g.length - 1);
    if (!await _confirm(groups.length, removing)) return;
    setState(() => _busy = true);
    try {
      for (final g in groups) {
        final keepId = _keep[g.first.id] ?? _best(g).id;
        await w.resolveDuplicates(keepId, [for (final t in g) if (t.id != keepId) t.id], mergeStats: _merge);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Stopped: $e')));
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
        final groups = [
          for (final g in w.duplicateGroups ?? const <List<String>>[])
            [for (final id in g) ?lib?.byId[id]],
        ].where((g) => g.length > 1).toList();

        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                  w.duplicateGroups == null
                      ? 'Duplicate songs'
                      : groups.isEmpty
                          ? 'No duplicates found'
                          : '${fmtInt(groups.length)} groups of duplicates',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              if (groups.isNotEmpty) ...[
                Checkbox(value: _merge, onChanged: (v) => setState(() => _merge = v ?? true)),
                const Text('Merge plays, skips and rating into the kept copy'),
                const SizedBox(width: 12),
                FilledButton.tonal(
                  onPressed: _busy ? null : () => _resolve(groups),
                  child: Text('Resolve all ${groups.length}'),
                ),
                const SizedBox(width: 8),
              ],
              OutlinedButton.icon(
                onPressed: w.findingDuplicates || _busy ? null : w.findDuplicateSongs,
                icon: w.findingDuplicates
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.search, size: 18),
                label: Text(w.duplicateGroups == null ? 'Find duplicates' : 'Search again'),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                  'Same artist and title (ignoring case, accents and punctuation), lengths within 3 seconds'
                  '${w.duplicatesAcrossAlbums ? '' : ', on the same album'}. '
                  'Live versions and remixes usually differ in length and are not grouped.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
              Checkbox(
                value: w.duplicatesAcrossAlbums,
                onChanged: w.findingDuplicates || _busy
                    ? null
                    : (v) {
                        w.duplicatesAcrossAlbums = v ?? false;
                        _keep.clear();
                        w.findDuplicateSongs();
                      },
              ),
              const Text('Include copies on different albums'),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(12),
              itemCount: groups.length,
              itemBuilder: (context, i) {
                final g = groups[i];
                final keepId = _keep[g.first.id] ?? _best(g).id;
                return Card.outlined(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Column(children: [
                      Row(children: [
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('${g.first.displayName} — ${g.first.artist ?? ''}',
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () {
                                  _keep.remove(g.first.id);
                                  w.markNotDuplicates([for (final t in g) t.id]);
                                },
                          child: const Text('Not duplicates'),
                        ),
                        TextButton(
                          onPressed: _busy ? null : () => _resolve([g]),
                          child: const Text('Keep selected, remove others'),
                        ),
                      ]),
                      for (final t in g)
                        InkWell(
                          onTap: () => setState(() => _keep[g.first.id] = t.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(children: [
                              Icon(t.id == keepId ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                                  size: 18, color: theme.colorScheme.primary),
                              const SizedBox(width: 8),
                              SizedBox(width: 56, child: Text(t.id == keepId ? 'Keep' : 'Remove')),
                              StarRating(value: t.rating, computed: t.ratingComputed, size: 13),
                              SizedBox(width: 70, child: Text('  ${t.playCount} plays')),
                              SizedBox(width: 60, child: Text(fmtDuration(t.durationMs))),
                              SizedBox(width: 72, child: Text(t.bitRate == null ? '' : '${t.bitRate} kbps')),
                              Expanded(
                                child: Text('${t.album ?? ''}  ·  ${t.location ?? ''}',
                                    overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
                              ),
                            ]),
                          ),
                        ),
                    ]),
                  ),
                );
              },
            ),
          ),
        ]);
      },
    );
  }
}
