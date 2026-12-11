import 'package:material_ui/material_ui.dart';

import '../folder_watch_controller.dart';
import '../library_controller.dart';
import '../sync/sync_controller.dart';
import 'devices_page.dart';
import 'duplicates_page.dart';
import 'folder_watch_page.dart';
import 'format.dart';
import 'missing_page.dart';

/// One window with tabs, laid out like iTunes Folder Watch: the tools on
/// tabs, a Check Now button and status line at the bottom. The song list is
/// not shown; iTunes is where songs are browsed and edited.
class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.controller, required this.watch, required this.sync});
  final LibraryController controller;
  final FolderWatchController watch;
  final SyncController sync;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([controller, watch, sync]),
        builder: (context, _) {
          final c = controller;
          if (c.library == null) return _EmptyState(controller: c);
          final s = watch.settings;
          String n(int count) => ' (${fmtInt(count)})';
          final tabs = <(IconData, String, Widget)>[
            (Icons.folder_open_outlined, 'Watch Folders${n(s.watchFolders.length)}', WatchFoldersTab(watch: watch)),
            (
              Icons.link_off,
              'Missing files${n(watch.missingIds.length + watch.pendingRelinks.length)}',
              MissingPage(watch: watch),
            ),
            (
              Icons.content_copy_outlined,
              'Duplicates${watch.duplicateGroups == null ? '' : n(watch.duplicateGroups!.length)}',
              DuplicatesPage(watch: watch),
            ),
            (Icons.smartphone_outlined, 'Phones${n(sync.config.devices.length)}', DevicesPage(sync: sync)),
            (
              Icons.settings_outlined,
              'Configuration',
              ConfigurationTab(watch: watch, libraryInfo: _LibraryInfo(controller: c)),
            ),
          ];
          return DefaultTabController(
            length: tabs.length,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Text('iTunes Bridge',
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                ),
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tabs: [
                    for (final (icon, label, _) in tabs)
                      Tab(
                        height: 40,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(icon, size: 18),
                          const SizedBox(width: 6),
                          Text(label),
                        ]),
                      ),
                  ],
                ),
                Expanded(
                  child: ColoredBox(
                    color: theme.colorScheme.surfaceContainerLow,
                    child: TabBarView(
                      physics: const NeverScrollableScrollPhysics(),
                      children: [for (final (_, _, page) in tabs) page],
                    ),
                  ),
                ),
                const Divider(height: 1),
                _StatusBar(controller: c, watch: watch),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Bottom line: Check Now, what the folder watch is doing, and the iTunes link.
class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller, required this.watch});
  final LibraryController controller;
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final open = c.itunesOpen;
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final pending = watch.pendingFiles.length;
    final String status;
    if (watch.scanning) {
      status = watch.scanStage ?? 'Scanning…';
    } else if (watch.settings.watchFolders.isEmpty) {
      status = 'Add a folder to watch.';
    } else {
      status = pending == 0
          ? 'No new tracks.'
          : '${fmtInt(pending)} new track${pending == 1 ? '' : 's'}'
              '${open == false ? ', added when iTunes opens' : ''}.';
    }
    final queued = c.queuedCount;

    final (IconData linkIcon, Color linkColor, String linkText) = switch (c.link) {
      ItunesLink.connected => (Icons.link, Colors.green, 'Linked to iTunes ${c.itunesVersion ?? ''}'),
      ItunesLink.connecting => (Icons.hourglass_top, theme.colorScheme.tertiary, 'Linking to iTunes…'),
      ItunesLink.disconnected => open == true
          ? (Icons.music_note, Colors.green, 'iTunes open')
          : (Icons.music_off_outlined, theme.colorScheme.outline, open == null ? '' : 'iTunes closed'),
    };

    return SizedBox(
      height: 44,
      child: Row(
        children: [
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: watch.scanning || watch.settings.watchFolders.isEmpty ? null : () => watch.scanNow(),
            child: const Text('Check Now'),
          ),
          const SizedBox(width: 12),
          if (watch.scanning) ...[
            const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
            const SizedBox(width: 8),
          ],
          Expanded(child: Text(status, style: style, overflow: TextOverflow.ellipsis)),
          if (queued > 0) ...[
            Tooltip(
              message: 'Plays, skips and ratings from your phone, saved into iTunes as soon as it opens.\n'
                  'iTunes Bridge never opens iTunes by itself.',
              child: Text('$queued song${queued == 1 ? '' : 's'} waiting for iTunes', style: style),
            ),
            const SizedBox(width: 16),
          ],
          if (c.loading) ...[
            const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
            const SizedBox(width: 6),
            Text('Reading library…', style: style),
            const SizedBox(width: 16),
          ],
          if (c.loadError != null) ...[
            Tooltip(
              message: '${c.loadError}',
              child: Text('Last reload failed', style: style?.copyWith(color: theme.colorScheme.error)),
            ),
            const SizedBox(width: 16),
          ],
          Tooltip(
            message: c.link == ItunesLink.connected
                ? (c.comClockSkew == Duration.zero
                    ? 'iTunes dates match the library file'
                    : 'iTunes reports times ${c.comClockSkew.inMinutes} min off; '
                        'corrected automatically (measured on ${c.comClockSamples} songs)')
                : 'The app links to iTunes only when it has something to change there '
                    '(adding new songs, phone plays and ratings, fixing moved files), '
                    'and lets go 20 seconds after, so you can quit iTunes any time.\n'
                    'It never opens iTunes by itself: that work waits until you open it.\n'
                    'Reading the library and syncing phones work without the link.',
            child: Row(children: [
              Icon(linkIcon, size: 14, color: linkColor),
              const SizedBox(width: 4),
              Text(linkText, style: style),
            ]),
          ),
          const SizedBox(width: 16),
        ],
      ),
    );
  }
}

/// The library file the app reads, shown on the Configuration tab.
class _LibraryInfo extends StatelessWidget {
  const _LibraryInfo({required this.controller});
  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final lib = c.library!;
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SelectableText(c.xmlPath, style: theme.textTheme.bodyMedium),
      const SizedBox(height: 4),
      Text('${fmtInt(lib.tracks.length)} songs · saved by iTunes ${fmtDayTime(lib.exportedAt)}', style: small),
      Text('Read again by itself whenever iTunes updates it.', style: small),
      if (c.lastBackupPath != null) ...[
        const SizedBox(height: 4),
        Text('Backed up before the first change: ${c.lastBackupPath}', style: small),
      ],
      const SizedBox(height: 8),
      TextButton.icon(
        onPressed: c.loading ? null : c.load,
        icon: const Icon(Icons.refresh, size: 18),
        label: const Text('Read it again now'),
      ),
    ]);
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.controller});
  final LibraryController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final theme = Theme.of(context);
    if (c.loadError == null) {
      return const Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          CircularProgressIndicator(),
          SizedBox(height: 16),
          Text('Reading your iTunes library…'),
        ]),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.library_music_outlined, size: 48, color: theme.colorScheme.outline),
          const SizedBox(height: 12),
          Text('Couldn\'t read the iTunes library', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          SelectableText('${c.loadError}', textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
          const SizedBox(height: 4),
          SelectableText(c.xmlPath, textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
          const SizedBox(height: 16),
          Wrap(spacing: 8, children: [
            FilledButton(onPressed: c.load, child: const Text('Try again')),
            OutlinedButton(
              onPressed: () async {
                try {
                  await c.ensureConnected();
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
                  }
                }
              },
              child: const Text('Ask iTunes where its library is'),
            ),
          ]),
        ]),
      ),
    );
  }
}
