import 'package:material_ui/material_ui.dart';

import '../about.dart';
import '../folder_scan.dart';
import '../folder_watch_controller.dart';
import '../settings.dart';
import '../shell.dart';
import 'format.dart';

/// Padding and scrolling shared by the tabs.
Widget _tab(List<Widget> children) => ListView(
      padding: const EdgeInsets.all(20),
      children: [
        for (final (i, c) in children.indexed) ...[if (i > 0) const SizedBox(height: 16), c],
      ],
    );

/// Watch Folders tab: what is watched, a scan button and the activity log.
class WatchFoldersTab extends StatelessWidget {
  const WatchFoldersTab({super.key, required this.watch});
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: watch,
      builder: (context, _) {
        final s = watch.settings;
        return _tab([
          _StatusCard(watch: watch),
          _FolderListCard(
            title: 'Watched folders',
            help: 'New music in these folders (and their sub-folders) goes into iTunes.',
            folders: s.watchFolders,
            emptyText: 'No folders yet. Add the folder where you keep your music, for example E:\\Musica.',
            onAdd: () async {
              final p = await Shell.pickFolder('Choose a folder to watch');
              if (p != null && !s.watchFolders.any((f) => normPath(f) == normPath(p))) {
                watch.updateSettings((s) => s.watchFolders.add(p));
              }
            },
            onRemove: (p) => watch.updateSettings((s) => s.watchFolders.remove(p)),
          ),
          _LogCard(watch: watch),
        ]);
      },
    );
  }
}

/// Configuration tab: file types, automatic actions and the iTunes library file.
class ConfigurationTab extends StatelessWidget {
  const ConfigurationTab({super.key, required this.watch, required this.libraryInfo});
  final FolderWatchController watch;
  final Widget libraryInfo;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: watch,
      builder: (context, _) => _tab([
        Wrap(spacing: 16, runSpacing: 16, children: [
          _OptionsCard(watch: watch),
          Column(mainAxisSize: MainAxisSize.min, children: [
            _FileTypesCard(watch: watch),
            const SizedBox(height: 16),
            _Card(title: 'iTunes library file', child: libraryInfo),
            const SizedBox(height: 16),
            _Card(
              title: 'About iTunes Bridge',
              child: Text('Version $appVersion · made by $appAuthor\n$appCopyright'),
            ),
          ]),
        ]),
      ]),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, this.help, required this.child, this.trailing, this.width = 460});
  final String title;
  final String? help;
  final Widget child;
  final Widget? trailing;
  final double? width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final card = Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
            ?trailing,
          ]),
          if (help != null) ...[
            const SizedBox(height: 2),
            Text(help!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
          const SizedBox(height: 10),
          child,
        ]),
      ),
    );
    return width == null ? card : SizedBox(width: width, child: card);
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.watch});
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = watch.settings;
    final String headline;
    if (s.watchFolders.isEmpty) {
      headline = 'Not watching any folders yet';
    } else if (watch.watching) {
      headline = 'Watching ${s.watchFolders.length} folder${s.watchFolders.length == 1 ? '' : 's'}';
    } else {
      headline = 'Watched folders are not available';
    }
    final details = <String>[
      if (watch.lastScanAt != null)
        'Last scan ${fmtDayTime(watch.lastScanAt)}: ${fmtInt(watch.lastScanFiles)} music files'
      else
        'Not scanned yet',
      if (s.scanIntervalMinutes > 0) 'scans every ${_interval(s.scanIntervalMinutes)}',
      if (watch.missingIds.isNotEmpty) '${fmtInt(watch.missingIds.length)} missing',
      if (watch.pendingRelinks.isNotEmpty) '${watch.pendingRelinks.length} possible moves to confirm',
    ];
    return _Card(
      width: null,
      title: headline,
      child: Text(details.join(' · '), style: theme.textTheme.bodyMedium),
    );
  }
}

String _interval(int m) => m % 60 == 0 ? '${m ~/ 60} hour${m == 60 ? '' : 's'}' : '$m minutes';

class _FolderListCard extends StatelessWidget {
  const _FolderListCard({
    required this.title,
    required this.help,
    required this.folders,
    required this.emptyText,
    required this.onAdd,
    required this.onRemove,
  });
  final String title, help, emptyText;
  final List<String> folders;
  final VoidCallback onAdd;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Card(
      width: null,
      title: title,
      help: help,
      trailing: TextButton.icon(onPressed: onAdd, icon: const Icon(Icons.add, size: 18), label: const Text('Add')),
      child: folders.isEmpty
          ? Text(emptyText, style: theme.textTheme.bodySmall)
          : Column(children: [
              for (final f in folders)
                Row(children: [
                  Icon(Icons.folder_outlined, size: 18, color: theme.colorScheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(child: Text(f, overflow: TextOverflow.ellipsis)),
                  IconButton(
                    tooltip: 'Remove',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => onRemove(f),
                  ),
                ]),
            ]),
    );
  }
}

class _FileTypesCard extends StatelessWidget {
  const _FileTypesCard({required this.watch});
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    final exts = watch.settings.extensions;
    return _Card(
      title: 'File types',
      help: 'iTunes can\'t play FLAC or OGG, so they are not offered.',
      child: Wrap(spacing: 6, runSpacing: 6, children: [
        for (final e in supportedExtensions)
          FilterChip(
            label: Text('.$e'),
            selected: exts.contains(e),
            onSelected: (on) => watch.updateSettings((s) => on ? s.extensions.add(e) : s.extensions.remove(e)),
          ),
      ]),
    );
  }
}

class _OptionsCard extends StatelessWidget {
  const _OptionsCard({required this.watch});
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    final s = watch.settings;
    Widget sw(String title, String sub, bool value, void Function(AppSettings s, bool v) set) => SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          subtitle: Text(sub),
          value: value,
          onChanged: (v) => watch.updateSettings((s) => set(s, v)),
        );
    return _Card(
      title: 'Automatic actions',
      help: 'Songs are never removed from iTunes without asking you.',
      child: Column(children: [
        sw('Relink moved or renamed files', 'Same name and size: keeps plays, ratings and playlists', s.autoRelink,
            (s, v) => s.autoRelink = v),
        sw('Scan when the app starts', 'Catches changes made while it was closed', s.scanOnStartup,
            (s, v) => s.scanOnStartup = v),
        Row(children: [
          const Expanded(child: Text('Scheduled scan')),
          DropdownButton<int>(
            value: const [0, 15, 30, 60, 180, 360].contains(s.scanIntervalMinutes) ? s.scanIntervalMinutes : 0,
            items: const [
              DropdownMenuItem(value: 0, child: Text('Off')),
              DropdownMenuItem(value: 15, child: Text('Every 15 minutes')),
              DropdownMenuItem(value: 30, child: Text('Every 30 minutes')),
              DropdownMenuItem(value: 60, child: Text('Every hour')),
              DropdownMenuItem(value: 180, child: Text('Every 3 hours')),
              DropdownMenuItem(value: 360, child: Text('Every 6 hours')),
            ],
            onChanged: (v) => watch.updateSettings((s) => s.scanIntervalMinutes = v ?? 0),
          ),
        ]),
        sw('Keep running in the tray', 'Closing the window keeps watching folders', s.closeToTray,
            (s, v) => s.closeToTray = v),
        sw('Start with Windows', 'Starts hidden in the tray when you sign in', s.startWithWindows,
            (s, v) => s.startWithWindows = v),
      ]),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.watch});
  final FolderWatchController watch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    (IconData, Color) look(LogLevel l) => switch (l) {
          LogLevel.info => (Icons.info_outline, scheme.onSurfaceVariant),
          LogLevel.success => (Icons.check_circle_outline, Colors.green),
          LogLevel.warning => (Icons.warning_amber, Colors.orange),
          LogLevel.error => (Icons.error_outline, scheme.error),
        };
    return _Card(
      width: null,
      title: 'Activity',
      child: watch.log.isEmpty
          ? Text('Nothing yet.', style: theme.textTheme.bodySmall)
          : Column(children: [
              for (final e in watch.log.take(100))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 84, child: Text(fmtTime(e.at), style: theme.textTheme.bodySmall)),
                    Icon(look(e.level).$1, size: 16, color: look(e.level).$2),
                    const SizedBox(width: 8),
                    Expanded(child: SelectableText(e.message, style: theme.textTheme.bodySmall)),
                  ]),
                ),
            ]),
    );
  }
}
