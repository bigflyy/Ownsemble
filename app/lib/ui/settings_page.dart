import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../backup/backup_remote.dart';
import '../backup/library_backup.dart';
import '../devices/sync_engine.dart' show SyncState;
import '../library/library_records.dart';
import '../library/search_text.dart';
import '../platform/auto_start.dart';
import '../platform/platform_features.dart';
import '../storage/audio_storage.dart';
import '../storage/offline_mode.dart';
import '../storage/readable_files.dart';
import 'accounts_dialog.dart';
import 'catalog_search.dart';
import 'devices_controller.dart';
import 'devices_screens.dart';
import 'shell_settings.dart';
import 'source_editor.dart';
import 'sources_scope.dart';
import 'sync_controller.dart';
import 'theme.dart';
import 'vk_accounts.dart';

part 'settings_devices.dart';

/// Widest the column of settings grows (the mock-up's 720 px).
const settingsColumnWidth = 720.0;

/// Below this width a setting's control goes under its name.
const settingsRowStackWidth = 520.0;

/// Every choice the app keeps, in one scroll (plan 13; the user picked "a
/// page, one column", mock-up frame 1 with the rows of the Sections frame).
///
/// It holds no values of its own: each row reads and changes the object the
/// rest of the app uses ([ShellSettings], [SourceEditor], [CatalogSearch]),
/// so a quick button elsewhere and this page always show the same value.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    this.sync,
    this.accounts,
    this.sources,
    this.catalog,
    this.storage,
    this.offline,
    this.readable,
    this.pickFolder,
    this.inUse,
    this.openFolder,
    this.backup,
    this.openLink,
    this.clock,
    this.search,
    this.autoStart,
    this.features,
    this.devices,
    this.phoneGroups = false,
    this.group,
  });

  final ShellSettings settings;

  /// The phone's new layout (plan 17 B13, Design 2): the page lists the
  /// groups (Your devices, VK accounts, Look, Lyrics, Storage), one row each
  /// with an icon and a line saying where it stands, and each opens a page
  /// of its own. Its rows put switches at their end and a setting of a few
  /// choices as a row with the chosen one, which opens them in a dialog.
  final bool phoneGroups;

  /// With [phoneGroups]: the group this page shows ([SettingsGroup.id]);
  /// null is the list of groups.
  final String? group;

  /// Your devices (plan 15); no such section without it.
  final DevicesController? devices;

  /// The library's accounts as synced; no Library section without it.
  final SyncController? sync;

  /// The VK logins, for "logged in" and Manage accounts.
  final VkAccounts? accounts;

  /// Merges likely copies; no such row without it.
  final SourceEditor? sources;

  /// Where + adds a found song; no such row without it.
  final CatalogSearch? catalog;

  /// The stored audio; no Storage section without it.
  final AudioStorage? storage;

  /// Offline mode (plan 20): its switch is in Storage.
  final OfflineMode? offline;

  /// Readable copies of downloaded songs; no such rows without it.
  final ReadableFiles? readable;

  /// Asks the user for a folder, starting at the one given; null when
  /// canceled. The system's folder dialog when null.
  final Future<String?> Function(String initial)? pickFolder;

  /// The songs the cache must keep now: the one playing keeps playing, and
  /// the ones Hear the words, Fit or a karaoke video are reading.
  final Set<int> Function()? inUse;

  /// Opens a folder in the file manager; the system's own when null.
  final void Function(String folder)? openFolder;

  /// The library's backup to GitHub; no Backup section without it.
  final LibraryBackup? backup;

  /// Opens a web page in the browser; the system's own when null.
  final void Function(String url)? openLink;

  /// The time now, for "today" and "yesterday"; the clock's when null.
  final DateTime Function()? clock;

  /// The words typed in the search box at the top while Settings is open:
  /// only the settings whose name, hint, choices or buttons hold every word
  /// show (the user, 2026-12-05: "it should be a settings search").
  final ValueListenable<TextEditingValue>? search;

  /// Start at sign-in; no Windows (Desktop on Linux) section without it.
  final AutoStart? autoStart;

  /// What the platform offers; null for the one this process runs on. Rows
  /// for parts it lacks are left out (plan 14 C2).
  final PlatformFeatures? features;

  PlatformFeatures get _offered => features ?? PlatformFeatures.current;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// The merge value asked for while the library merges again.
  bool? _mergeAsked;

  Future<void> _setMerge(SourceEditor sources, bool on) async {
    setState(() => _mergeAsked = on);
    await sources.setMergeLikely(on);
    if (mounted) setState(() => _mergeAsked = null);
  }

  /// This page showing only [group]: the page a group's row opens.
  SettingsPage _withGroup(String group) => SettingsPage(
    settings: widget.settings,
    sync: widget.sync,
    accounts: widget.accounts,
    sources: widget.sources,
    catalog: widget.catalog,
    storage: widget.storage,
    offline: widget.offline,
    readable: widget.readable,
    pickFolder: widget.pickFolder,
    inUse: widget.inUse,
    openFolder: widget.openFolder,
    backup: widget.backup,
    openLink: widget.openLink,
    clock: widget.clock,
    autoStart: widget.autoStart,
    features: widget.features,
    devices: widget.devices,
    phoneGroups: true,
    group: group,
  );

  /// Every section, in the page's order.
  List<_Section> _sections(BuildContext context) => [
    ?_devices(context),
    _look(),
    _lyrics(),
    ?_library(context),
    ?_storage(context),
    ?_backup(context),
    ?_windows(context),
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.settings,
      ?widget.sync,
      ?widget.accounts,
      ?widget.sources,
      ?widget.catalog,
      ?widget.storage,
      ?widget.readable,
      ?widget.backup,
      ?widget.search,
      ?widget.devices,
    ]),
    builder: (context, _) {
      final typed = widget.search?.value.text.trim() ?? '';
      if (widget.phoneGroups && typed.isEmpty) {
        return _PhoneRows(
          child: widget.group == null
              ? _phoneGroups(context)
              : _phoneGroup(context, widget.group!),
        );
      }
      final words = searchWords(typed);
      final shown = [
        for (final section in _sections(context)) ?section.found(words),
      ];
      return ListView(
        key: const ValueKey('settings-page'),
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 32),
        children: [
          Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: settingsColumnWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ...shown,
                  if (widget._offered.phoneLayout && typed.isEmpty)
                    Padding(
                      key: const ValueKey('settings-phone-note'),
                      padding: const EdgeInsets.only(top: 24),
                      child: Text(
                        'Not on the phone in the first version: Hear the '
                        'words, karaoke videos, readable song files, Backup, '
                        'the tray and Start with Windows.',
                        style: TextStyle(
                          fontSize: 13,
                          color: OwnColors.of(context).dim,
                        ),
                      ),
                    ),
                  if (shown.isEmpty)
                    Padding(
                      key: const ValueKey('settings-no-match'),
                      padding: const EdgeInsets.only(top: 24),
                      child: Text(
                        'No settings match "$typed"',
                        style: TextStyle(
                          fontSize: 14,
                          color: OwnColors.of(context).dim,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  /// The phone's list of groups: icon, name and where it stands.
  Widget _phoneGroups(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(
      key: const ValueKey('settings-page'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        for (final section in _sections(context))
          ListTile(
            key: ValueKey('settings-group-${section.id}'),
            minTileHeight: 72,
            contentPadding: const EdgeInsets.symmetric(horizontal: 24),
            leading: Icon(section.icon, color: scheme.onSurfaceVariant),
            title: Text(
              section.title,
              style: TextStyle(fontSize: 16, color: scheme.onSurface),
            ),
            subtitle: switch (_summary(context, section.id)) {
              final line? => Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
              ),
              null => null,
            },
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  appBar: AppBar(
                    // The title where every place's title is (56 dp in).
                    titleSpacing: 0,
                    leading: const BackButton(
                      key: ValueKey('settings-group-back'),
                    ),
                    title: Text(section.title),
                  ),
                  body: _withGroup(section.id),
                ),
              ),
            ),
          ),
        if (widget._offered.phoneLayout)
          Padding(
            key: const ValueKey('settings-phone-note'),
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Text(
              'Not on the phone in the first version: Hear the words, '
              'karaoke videos, readable song files, Backup, the tray and '
              'Start with Windows.',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  /// The line under a group's name on the phone: where it stands.
  String? _summary(BuildContext context, String id) {
    final s = widget.settings;
    switch (id) {
      case 'devices':
        final devices = widget.devices;
        if (devices == null || !devices.loaded) return null;
        if (!devices.on && !devices.rolledBack && !devices.unreadable) {
          return 'Off';
        }
        return devicesStatus(devices, phone: widget._offered.phoneLayout).title;
      case 'look':
        return [
          s.dark ? 'Dark' : 'Light',
          s.thumbnails ? 'covers in lists' : 'no covers',
        ].join(' · ');
      case 'lyrics':
        return 'Follow the singing ${s.lyricsByWord ? 'by word' : 'by line'}';
      case 'library':
        final sync = widget.sync;
        if (sync == null) return null;
        final n = sync.syncedSources.length;
        return [
          n == 0 ? 'No account yet' : (n == 1 ? '1 account' : '$n accounts'),
          if (sync.syncing) 'syncing',
        ].join(' · ');
      case 'storage':
        final storage = widget.storage;
        if (storage == null) return null;
        final limit = storage.limitBytes;
        return 'Song cache ${sizeText(storage.cachedBytes)} of '
            '${limit == null ? 'no limit' : sizeText(limit)}';
      default:
        return null;
    }
  }

  /// One group's page on the phone: its rows, and for VK accounts the
  /// accounts themselves (the PC's dialog, here a page: plan 17 B8/B13).
  Widget _phoneGroup(BuildContext context, String id) {
    final section = _sections(context).where((s) => s.id == id).firstOrNull;
    final accounts = widget.accounts;
    final sync = widget.sync;
    final panel = id == 'library' && accounts != null && sync != null;
    final rows = [
      for (final row in section?.rows ?? const <_SettingRow>[])
        // The panel lists the accounts and has the merge switch.
        if (!panel ||
            (row.label != 'VK accounts' &&
                row.label != 'Also merge likely copies'))
          row,
    ];
    return ListView(
      key: ValueKey('settings-group-page-$id'),
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (panel)
          AccountsPanel(
            accounts: accounts,
            sync: sync,
            sources: widget.sources,
          ),
        ...rows,
      ],
    );
  }

  _Section _look() {
    final s = widget.settings;
    return _Section(
      title: 'Look',
      rows: [
        _SettingRow(
          label: 'Theme',
          control: _Choices(
            label: 'Theme',
            options: [
              _Option('theme-dark', 'Dark', s.dark, () => s.setDark(true)),
              _Option('theme-light', 'Light', !s.dark, () => s.setDark(false)),
            ],
          ),
        ),
        _SettingRow(
          label: 'Song covers in lists',
          hint:
              'Off shows plain rows, a little faster on old '
              '${widget._offered.phoneLayout ? 'phones' : 'computers'}',
          control: Switch(
            key: const ValueKey('setting-covers'),
            value: s.thumbnails,
            onChanged: s.setThumbnails,
          ),
        ),
        // The phone has tabs and its own player, not these (plan 14 C2).
        if (!widget._offered.phoneLayout) ...[
          _SettingRow(
            label: 'Sidebar',
            hint: 'A narrow window always shows icons only',
            control: _Choices(
              label: 'Sidebar',
              options: [
                _Option(
                  'sidebar-full',
                  'Full',
                  !s.rail,
                  () => s.setRail(false),
                ),
                _Option(
                  'sidebar-icons',
                  'Icons only',
                  s.rail,
                  () => s.setRail(true),
                ),
              ],
            ),
          ),
          _SettingRow(
            label: 'Player',
            hint: 'A narrow window always puts it at the bottom',
            control: _Choices(
              label: 'Player',
              options: [
                _Option(
                  'player-side',
                  'At the side',
                  s.dock == PlayerDock.side,
                  () => s.dockTo(PlayerDock.side),
                ),
                _Option(
                  'player-bottom',
                  'At the bottom',
                  s.dock == PlayerDock.bottom,
                  () => s.dockTo(PlayerDock.bottom),
                ),
              ],
            ),
          ),
        ],
        _SettingRow(
          label: 'Listening in calendars',
          hint: 'How the period picker marks days you listened',
          control: _Choices(
            label: 'Listening in calendars',
            options: [
              for (final (mode, text) in const [
                (CalendarListening.line, 'Line'),
                (CalendarListening.color, 'Color'),
                (CalendarListening.off, 'Off'),
              ])
                _Option(
                  'calendar-${mode.name}',
                  text,
                  s.calendarListening == mode,
                  () => s.setCalendarListening(mode),
                ),
            ],
          ),
        ),
      ],
    );
  }

  _Section _lyrics() {
    final s = widget.settings;
    final auto = s.hearThreads == s.autoHearThreads;
    // A number stored earlier that the list no longer offers still shows.
    final numbers = {...s.hearThreadChoices, if (!auto) s.hearThreads}.toList()
      ..sort();
    return _Section(
      title: 'Lyrics',
      rows: [
        _SettingRow(
          label: 'Follow the singing',
          hint: 'For lyrics that have word times',
          control: _Choices(
            label: 'Follow the singing',
            options: [
              _Option(
                'follow-words',
                'By word',
                s.lyricsByWord,
                () => s.setLyricsByWord(true),
              ),
              _Option(
                'follow-lines',
                'By line',
                !s.lyricsByWord,
                () => s.setLyricsByWord(false),
              ),
            ],
          ),
        ),
        // Hear the words needs its tools beside the app (not on Android).
        if (widget._offered.lyricsTools) ...[
          _SettingRow(
            label: 'Hear the words on',
            control: _Choices(
              label: 'Hear the words on',
              options: [
                _Option(
                  'hear-gpu',
                  'GPU when it works',
                  s.hearOnGpu,
                  () => s.setHearOnGpu(true),
                ),
                _Option(
                  'hear-cpu',
                  'CPU only',
                  !s.hearOnGpu,
                  () => s.setHearOnGpu(false),
                ),
              ],
            ),
          ),
          _SettingRow(
            label: 'CPU threads for Hear',
            hint:
                'Auto uses ${s.autoHearThreads} on this computer. More is '
                'faster but slows other apps meanwhile.',
            control: _Choices(
              label: 'CPU threads for Hear',
              options: [
                _Option(
                  'threads-auto',
                  'Auto',
                  auto,
                  () => s.setHearThreads(null),
                ),
                for (final n in numbers)
                  _Option(
                    'threads-$n',
                    '$n',
                    !auto && s.hearThreads == n,
                    () => s.setHearThreads(n),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  _Section? _library(BuildContext context) {
    final sync = widget.sync;
    final accounts = widget.accounts;
    final sources = widget.sources;
    final catalog = widget.catalog;
    if (sync == null && sources == null && catalog == null) return null;
    final known = sync?.syncedSources ?? const <SourceInfo>[];
    final colors = OwnColors.of(context);
    final targets = catalog?.accounts ?? const <SourceInfo>[];
    final several = known.length > 1;
    return _Section(
      title: 'Library and accounts',
      rows: [
        if (sync != null)
          _SettingRow(
            label: 'VK accounts',
            words: [
              for (final source in known) source.name,
              if (accounts != null) 'Manage accounts',
            ],
            below: known.isEmpty
                ? Text(
                    'No account yet.',
                    style: TextStyle(fontSize: 13, color: colors.dim),
                  )
                : Column(
                    key: const ValueKey('settings-accounts'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final source in known)
                        _AccountLine(
                          source: source,
                          loggedIn: accounts?.hasSession(source.account),
                        ),
                    ],
                  ),
            control: accounts == null
                ? null
                : OutlinedButton(
                    key: const ValueKey('settings-manage-accounts'),
                    onPressed: () => showAccountsDialog(
                      context,
                      accounts: accounts,
                      sync: sync,
                      sources: sources,
                    ),
                    child: const Text('Manage accounts'),
                  ),
          ),
        if (sources != null)
          _SettingRow(
            label: 'Also merge likely copies',
            hint:
                'One row for the same song on two accounts even when VK '
                'lists it as two different uploads.'
                '${several ? '' : ' This needs a second account.'}',
            control: Switch(
              key: const ValueKey('setting-merge-likely'),
              value: _mergeAsked ?? sources.mergeLikely,
              onChanged: _mergeAsked != null || !several
                  ? null
                  : (on) => _setMerge(sources, on),
            ),
          ),
        if (catalog != null && targets.length > 1)
          _SettingRow(
            label: '+ adds a found song to',
            hint: 'You can still change it on each + button',
            control: _Choices(
              label: '+ adds a found song to',
              options: [
                for (final source in targets)
                  _Option(
                    'add-to-${source.id}',
                    source.name,
                    !catalog.allTicked &&
                        catalog.targets.length == 1 &&
                        catalog.targets.single.id == source.id,
                    () => catalog.onlyTarget(source.id),
                  ),
                _Option(
                  'add-to-all',
                  targets.length == 2 ? 'Both' : 'All',
                  catalog.allTicked,
                  () {
                    if (!catalog.allTicked) catalog.toggleAll();
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }

  _Section? _storage(BuildContext context) {
    final storage = widget.storage;
    if (storage == null) return null;
    final colors = OwnColors.of(context);
    final used = storage.cachedBytes;
    final limit = storage.limitBytes;
    final keep = widget.inUse ?? () => const <int>{};
    final shown = [for (final gb in cacheLimitChoices) gb * _gb];
    final offline = widget.offline;
    return _Section(
      title: 'Storage',
      rows: [
        if (offline != null)
          _SettingRow(
            label: 'Offline mode',
            hint:
                'Show and play only songs that play without internet: '
                'downloaded or cached. It also turns on by itself while VK '
                'cannot be reached.',
            control: ListenableBuilder(
              listenable: offline,
              builder: (context, _) => Switch(
                key: const ValueKey('setting-offline'),
                value: offline.on,
                onChanged: offline.setByHand,
              ),
            ),
          ),
        _SettingRow(
          label: 'Song cache',
          hint:
              'Songs saved while they play. Downloaded songs '
              '(${sizeText(storage.downloadedBytes)}) never count and are '
              'never removed.',
          below: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      key: const ValueKey('settings-cache-bar'),
                      minHeight: 8,
                      value: limit == null || limit == 0
                          ? 0
                          : (used / limit).clamp(0.0, 1.0),
                      backgroundColor: colors.raised,
                      color: colors.accent,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '${sizeText(used)} used of '
                  '${limit == null ? 'no limit' : sizeText(limit)}',
                  style: TextStyle(fontSize: 12, color: colors.text),
                ),
              ],
            ),
          ),
          control: null,
        ),
        _SettingRow(
          label: 'Cache limit',
          hint: 'The cached songs played longest ago go first when it is full',
          control: _Choices(
            label: 'Cache limit',
            options: [
              for (final bytes in shown)
                _Option(
                  'limit-${bytes ~/ _gb}',
                  sizeText(bytes),
                  limit == bytes,
                  () => storage.setLimit(bytes, keep: keep()),
                ),
              // A limit set some other way still shows.
              if (limit != null && !shown.contains(limit))
                _Option('limit-other', sizeText(limit), true, () {}),
              _Option(
                'limit-none',
                'No limit',
                limit == null,
                () => storage.setLimit(null, keep: keep()),
              ),
            ],
          ),
        ),
        _SettingRow(
          label: 'Clear cache',
          hint:
              'Removes cached songs now (asks first). The song playing keeps '
              'playing.',
          control: OutlinedButton(
            key: const ValueKey('settings-clear-cache'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: used == 0
                ? null
                : () => _clearCache(context, storage, keep),
            child: const Text('Clear cache'),
          ),
        ),
        if (widget._offered.openFolders)
          _SettingRow(
            label: 'Data folder',
            hint: storage.dataDir,
            words: const ['Open folder'],
            control: OutlinedButton(
              key: const ValueKey('settings-open-folder'),
              onPressed: () =>
                  (widget.openFolder ?? openInFileManager)(storage.dataDir),
              child: const Text('Open folder'),
            ),
          ),
        ...?_readable(context),
      ],
    );
  }

  /// The readable song files rows: the switch, and while on the folder
  /// with how far the copies are.
  List<_SettingRow>? _readable(BuildContext context) {
    final readable = widget.readable;
    if (readable == null) return null;
    final colors = OwnColors.of(context);
    final on = readable.on;
    final error = readable.error;
    final written = readable.written;
    final status = readable.running
        ? 'Writing ${readable.done + 1} of ${readable.total}...'
        : '${written.songs} ${written.songs == 1 ? 'song' : 'songs'}, '
              '${sizeText(written.bytes)}';
    return [
      _SettingRow(
        label: 'Readable song files',
        hint:
            'Also keep downloaded songs as "Artist - Title.mp3" with tags and '
            'cover in a folder, for other players and phones',
        control: Switch(
          key: const ValueKey('setting-readable'),
          value: on,
          onChanged: readable.setOn,
        ),
      ),
      if (on)
        _SettingRow(
          key: const ValueKey('settings-readable-folder'),
          label: 'Song files folder',
          hint: readable.folder,
          words: const ['Open folder', 'Change'],
          below: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  status,
                  style: TextStyle(fontSize: 12, color: colors.text),
                ),
                if (error != null)
                  Text(
                    error,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
          control: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                key: const ValueKey('settings-readable-open'),
                onPressed: () => _openReadableFolder(readable),
                child: const Text('Open folder'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const ValueKey('settings-readable-change'),
                onPressed: () => _changeReadableFolder(readable),
                child: const Text('Change...'),
              ),
            ],
          ),
        ),
    ];
  }

  void _openReadableFolder(ReadableFiles readable) {
    final folder = readable.folder;
    try {
      Directory(folder).createSync(recursive: true);
    } on FileSystemException {
      // The file manager says what is wrong with it.
    }
    (widget.openFolder ?? openInFileManager)(folder);
  }

  Future<void> _changeReadableFolder(ReadableFiles readable) async {
    final pick = widget.pickFolder ?? pickFolderWithDialog;
    final folder = await pick(readable.folder);
    if (folder == null || folder == readable.folder) return;
    readable.setFolder(folder);
  }

  Future<void> _clearCache(
    BuildContext context,
    AudioStorage storage,
    Set<int> Function() keep,
  ) async {
    final (:songs, :bytes) = storage.clearable(keep: keep());
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear the cache?'),
        content: Text(
          'Removes $songs cached ${songs == 1 ? 'song' : 'songs'} '
          '(${sizeText(bytes)}) from this computer; they '
          'stream again when played. Downloaded songs stay, and the song '
          'playing keeps playing.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('clear-cache-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Clear cache'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    final cleared = storage.clearCache(keep: keep());
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Cache cleared: ${sizeText(cleared.bytes)} freed.'),
        ),
      );
  }

  _Section? _backup(BuildContext context) {
    final backup = widget.backup;
    if (backup == null) return null;
    final colors = OwnColors.of(context);
    final error = Theme.of(context).colorScheme.error;
    final now = (widget.clock ?? DateTime.now)();
    final done = backup.lastDone;
    final failed = backup.error;
    final next = backup.nextAuto;
    final expires = backup.tokenExpires;
    final status = backup.running
        ? 'Backing up...'
        : done == null
        ? 'Not backed up yet'
        : 'Last backup: ${backupTimeText(done, now)}';
    final soon =
        expires != null &&
        backup.hasToken &&
        expires.difference(now) < const Duration(days: 14);
    Widget line(String text, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          height: 1.45,
          color: color ?? colors.dim,
        ),
      ),
    );
    return _Section(
      title: 'Backup',
      rows: [
        _SettingRow(
          label: 'Back up the library to GitHub',
          hint:
              'History, stats, favourites, Stacks and your playlists, to your '
              'private repository $backupRepoName. Never logins or audio.',
          control: Switch(
            key: const ValueKey('setting-backup'),
            value: backup.on,
            onChanged: (on) => _setBackupOn(context, backup, on),
          ),
        ),
        _SettingRow(
          label: 'How often',
          control: _Choices(
            label: 'How often',
            options: [
              for (final (often, text) in const [
                (BackupOften.day, 'Every day'),
                (BackupOften.week, 'Every week'),
                (BackupOften.hand, 'Only by hand'),
              ])
                _Option(
                  'backup-${often.name}',
                  text,
                  backup.often == often,
                  () => backup.setOften(often),
                ),
            ],
          ),
        ),
        _SettingRow(
          label: status,
          words: const ['Back up now', 'Token'],
          hint: backup.hasToken
              ? 'To the private repository ${backup.place ?? backupRepoName}'
              : 'Needs a GitHub token: press Token... to set one up',
          below: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (failed != null)
                line(
                  next == null || !next.isAfter(now)
                      ? failed
                      : '$failed Tries again at ${_laterText(next, now)}.',
                  color: error,
                ),
              if (expires != null && backup.hasToken)
                soon
                    ? line(
                        'The token stops working on '
                        '${dateText(expires.toLocal())}: '
                        'make a new one and paste it with Token...',
                        color: error,
                      )
                    : line(
                        'The token works until '
                        '${dateText(expires.toLocal())}.',
                      ),
            ],
          ),
          control: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                key: const ValueKey('settings-backup-now'),
                onPressed: !backup.hasToken || backup.running
                    ? null
                    : () => _backUpNow(context, backup),
                child: const Text('Back up now'),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                key: const ValueKey('settings-backup-token'),
                onPressed: () => _askToken(context, backup),
                child: const Text('Token...'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  _Section? _windows(BuildContext context) {
    final autoStart = widget.autoStart;
    if (autoStart == null) return null;
    final s = widget.settings;
    final starts = _startsWithWindows ??= autoStart.on;
    // Linux: the icon sits in GNOME's top bar and the entry is an autostart
    // file (plan 23 C1); the rows and what they do are the same.
    final linux = widget._offered.platform == AppPlatform.linux;
    return _Section(
      title: linux ? 'Desktop' : 'Windows',
      rows: [
        _SettingRow(
          label: 'The close button',
          hint: linux
              ? 'In the tray: the icon in the top bar plays, pauses, skips '
                    'and quits'
              : 'In the tray: the icon by the clock plays, pauses, skips and '
                    'quits',
          control: _Choices(
            label: 'The close button',
            options: [
              _Option(
                'close-quit',
                'Quits the app',
                !s.closeToTray,
                () => s.setCloseToTray(false),
              ),
              _Option(
                'close-tray',
                'Keeps playing in the tray',
                s.closeToTray,
                () => s.setCloseToTray(true),
              ),
            ],
          ),
        ),
        _SettingRow(
          label: linux ? 'Start at login' : 'Start with Windows',
          hint: 'Opens minimized, so nothing pops up at login',
          control: Switch(
            key: const ValueKey('setting-startup'),
            value: starts,
            onChanged: (on) => _setStartup(context, autoStart, on),
          ),
        ),
      ],
    );
  }

  /// Whether the start-up entry is there, as last read from the system.
  bool? _startsWithWindows;

  void _setStartup(BuildContext context, AutoStart autoStart, bool on) {
    final done = autoStart.setOn(on);
    setState(() => _startsWithWindows = autoStart.on);
    if (done) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            widget._offered.platform == AppPlatform.linux
                ? 'Ownsemble could not change its file in '
                      '~/.config/autostart.'
                : 'Windows did not let Ownsemble change its start-up entry.',
          ),
        ),
      );
  }

  Future<void> _setBackupOn(
    BuildContext context,
    LibraryBackup backup,
    bool on,
  ) async {
    if (on && !backup.hasToken) {
      if (!await _askToken(context, backup)) return;
    }
    backup.setOn(on);
  }

  Future<void> _backUpNow(BuildContext context, LibraryBackup backup) async {
    final outcome = await backup.backUpNow();
    if (!context.mounted || outcome == BackupOutcome.failed) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            outcome == BackupOutcome.stored
                ? 'Library backed up.'
                : 'The backup was already up to date.',
          ),
        ),
      );
  }

  /// Asks for the token; true when one was checked and kept.
  Future<bool> _askToken(BuildContext context, LibraryBackup backup) async {
    final kept = await showDialog<bool>(
      context: context,
      builder: (context) => _TokenDialog(
        backup: backup,
        openLink: widget.openLink ?? openInBrowser,
      ),
    );
    return kept == true;
  }
}

const _gb = 1024 * 1024 * 1024;

/// The cache limits Settings offers, in GB, besides No limit.
const cacheLimitChoices = [1, 2, 5, 10, 20];

/// A size as people read it: "350 MB", "1.2 GB", "5 GB".
String sizeText(int bytes) {
  const mb = 1024 * 1024;
  if (bytes < _gb) return '${(bytes / mb).round()} MB';
  if (bytes % _gb == 0) return '${bytes ~/ _gb} GB';
  return '${(bytes / _gb).toStringAsFixed(1)} GB';
}

/// Opens [folder] in the system's file manager; nothing happens when there
/// is none to start.
Future<void> openInFileManager(String folder) async {
  final path = p.absolute(folder);
  final (command, arguments) = Platform.isWindows
      ? ('explorer.exe', [path])
      : Platform.isMacOS
      ? ('open', [path])
      : ('xdg-open', [path]);
  try {
    await Process.run(command, arguments);
  } on ProcessException {
    // No file manager here: the path is on the page to copy.
  }
}

/// Asks for a folder in the system's folder dialog, starting at [initial]
/// (or its nearest parent that exists); null when canceled.
Future<String?> pickFolderWithDialog(String initial) {
  var start = initial;
  while (!Directory(start).existsSync() && p.dirname(start) != start) {
    start = p.dirname(start);
  }
  return getDirectoryPath(
    initialDirectory: start,
    confirmButtonText: 'Use this folder',
  );
}

/// One account in the VK accounts row: its color, name and song count.
class _AccountLine extends StatelessWidget {
  const _AccountLine({required this.source, required this.loggedIn});

  final SourceInfo source;

  /// Null when the logins are not known (no VK accounts given).
  final bool? loggedIn;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: colorOfSource(context, source),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              source.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              [
                source.songCount == 1 ? '1 song' : '${source.songCount} songs',
                if (loggedIn != null) loggedIn! ? 'logged in' : 'logged out',
              ].join(', '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.dim),
            ),
          ),
        ],
      ),
    );
  }
}

/// A titled group of settings.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.rows});

  final String title;
  final List<_SettingRow> rows;

  /// The group's name in keys: devices, look, lyrics, library, storage,
  /// backup, windows.
  String get id => switch (title) {
    'Your devices' => 'devices',
    'Library and accounts' => 'library',
    _ => title.toLowerCase(),
  };

  /// The group's icon in the phone's list of groups.
  IconData get icon => switch (id) {
    'devices' => Icons.devices_outlined,
    'look' => Icons.palette_outlined,
    'lyrics' => Icons.lyrics_outlined,
    'library' => Icons.person_outline,
    'storage' => Icons.storage_outlined,
    'backup' => Icons.cloud_upload_outlined,
    _ => Icons.settings_outlined,
  };

  /// This section with only the rows that hold every word of [words]; all
  /// of it when there are none or its title holds them; null when nothing
  /// is left.
  _Section? found(List<String> words) {
    if (words.isEmpty || matchesAllWords(normalizeForSearch(title), words)) {
      return this;
    }
    final kept = [
      for (final row in rows)
        if (row.matches(words)) row,
    ];
    return kept.isEmpty ? null : _Section(title: title, rows: kept);
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    if (_PhoneRows.on(context)) {
      // A group of the phone's search results: a small heading.
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 4),
            child: Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          ...rows,
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 18, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              title.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.96,
                color: colors.dim,
              ),
            ),
          ),
          ...rows,
        ],
      ),
    );
  }
}

/// One setting: its name and hint on the left, its control on the right;
/// in a narrow column the control goes under them.
class _SettingRow extends StatelessWidget {
  const _SettingRow({
    super.key,
    required this.label,
    this.hint,
    this.below,
    this.words = const [],
    required this.control,
    this.dot,
  });

  final String label;
  final String? hint;

  /// A status dot before the label (Your devices).
  final Color? dot;

  /// More text the settings search finds this row by: its buttons and the
  /// names it lists. The options of a [_Choices] control count by themselves.
  final List<String> words;

  /// Whether the row's text holds every word of [words].
  bool matches(List<String> words) {
    final control = this.control;
    final text = [
      label,
      ?hint,
      ...this.words,
      if (control is _Choices)
        for (final option in control.options) option.text,
    ].join(' ');
    return matchesAllWords(normalizeForSearch(text), words);
  }

  /// More under the hint (the accounts' list).
  final Widget? below;
  final Widget? control;

  @override
  Widget build(BuildContext context) {
    if (_PhoneRows.on(context)) return _phone(context);
    final colors = OwnColors.of(context);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (dot case final dot?)
              Container(
                width: 9,
                height: 9,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
            Flexible(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (hint case final hint?)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              hint,
              style: TextStyle(fontSize: 12, height: 1.45, color: colors.dim),
            ),
          ),
        ?below,
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.line)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final control = this.control;
          if (control == null) return text;
          if (box.maxWidth < settingsRowStackWidth) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text,
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: control,
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: text),
              const SizedBox(width: 20),
              control,
            ],
          );
        },
      ),
    );
  }
}

extension on _SettingRow {
  /// The row on the phone's new layout (plan 17 B13): 24 dp sides, no
  /// lines between rows; a switch at the row's end (the whole row flips
  /// it); a few choices as the chosen one under the name, opening the
  /// choices in a dialog; buttons under the text.
  Widget _phone(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final control = this.control;
    final title = Row(
      children: [
        if (dot case final dot?)
          Container(
            width: 9,
            height: 9,
            margin: const EdgeInsets.only(right: 8),
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
        Flexible(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 16,
              height: 24 / 16,
              color: scheme.onSurface,
            ),
          ),
        ),
      ],
    );
    final line = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      color: scheme.onSurfaceVariant,
    );
    if (control is _Choices) {
      final chosen = control.options.where((o) => o.selected).firstOrNull;
      return InkWell(
        key: ValueKey('setting-choices-$label'),
        onTap: () => _chooseIn(context, control),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              title,
              if (chosen != null) Text(chosen.text, style: line),
              ?below,
            ],
          ),
        ),
      );
    }
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        title,
        if (hint case final hint?) Text(hint, style: line),
        ?below,
      ],
    );
    if (control is Switch) {
      final flip = control.onChanged;
      return InkWell(
        onTap: flip == null ? null : () => flip(!control.value),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 16, 12),
          child: Row(
            children: [
              Expanded(child: text),
              const SizedBox(width: 16),
              control,
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          text,
          if (control != null) ...[
            const SizedBox(height: 12),
            Align(alignment: Alignment.centerLeft, child: control),
          ],
        ],
      ),
    );
  }

  /// The choices of [control] in a dialog, the chosen one marked; a tap
  /// picks one and closes it. Each choice keeps the segment's key.
  Future<void> _chooseIn(BuildContext context, _Choices control) =>
      showDialog<void>(
        context: context,
        builder: (dialog) {
          final scheme = Theme.of(dialog).colorScheme;
          return AlertDialog(
            title: Text(label),
            contentPadding: const EdgeInsets.only(top: 16, bottom: 8),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hint case final hint?)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                      child: Text(
                        hint,
                        style: TextStyle(
                          fontSize: 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  for (final option in control.options)
                    ListTile(
                      key: ValueKey('setting-${option.key}'),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 24,
                      ),
                      leading: Icon(
                        option.selected
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: option.selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      title: Text(option.text),
                      selected: option.selected,
                      onTap: () {
                        Navigator.of(dialog).pop();
                        if (!option.selected) option.onTap();
                      },
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: const Text('Cancel'),
              ),
            ],
          );
        },
      );
}

/// Marks the rows under it as the phone's new layout's (see
/// [SettingsPage.phoneGroups]).
class _PhoneRows extends InheritedWidget {
  const _PhoneRows({required super.child});

  static bool on(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PhoneRows>() != null;

  @override
  bool updateShouldNotify(_PhoneRows oldWidget) => false;
}

/// One option of a [_Choices] row.
class _Option {
  const _Option(this.key, this.text, this.selected, this.onTap);

  final String key;
  final String text;
  final bool selected;
  final VoidCallback onTap;
}

/// Options side by side in one rounded outline; the chosen one is lit.
class _Choices extends StatelessWidget {
  const _Choices({required this.label, required this.options});

  /// The setting's name, for screen readers.
  final String label;
  final List<_Option> options;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return Semantics(
      label: label,
      container: true,
      child: Container(
        height: 34,
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: BorderSide(color: colors.line)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (i, option) in options.indexed) ...[
              if (i > 0) VerticalDivider(width: 1, color: colors.line),
              SettingSegment(
                key: ValueKey('setting-${option.key}'),
                text: option.text,
                selected: option.selected,
                onTap: option.onTap,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One option of a setting with a few choices.
class SettingSegment extends StatelessWidget {
  const SettingSegment({
    super.key,
    required this.text,
    required this.selected,
    required this.onTap,
  });

  final String text;

  /// Whether this is the setting's value now.
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? colors.accentBg : Colors.transparent,
        child: InkWell(
          onTap: selected ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Center(
              widthFactor: 1,
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: selected ? colors.currentText : colors.text,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for the GitHub token, says where to make it, and checks it with
/// GitHub before keeping it.
class _TokenDialog extends StatefulWidget {
  const _TokenDialog({required this.backup, required this.openLink});

  final LibraryBackup backup;
  final void Function(String url) openLink;

  @override
  State<_TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<_TokenDialog> {
  final _field = TextEditingController();
  String? _error;
  bool _checking = false;

  /// Cancel pressed while GitHub was checking: keep nothing (review 2).
  bool _cancelled = false;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    final why = await widget.backup.setToken(
      _field.text,
      stillWanted: () => mounted && !_cancelled,
    );
    if (!mounted) return;
    if (why == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _checking = false;
      _error = why;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final style = TextStyle(fontSize: 13, height: 1.5, color: colors.text);
    return AlertDialog(
      title: const Text('GitHub token'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '1. On github.com, make a private repository named '
              '$backupRepoName.',
              style: style,
            ),
            const SizedBox(height: 6),
            Text(
              '2. Make a fine-grained token for that repository only, with '
              'the permission Contents: Read and write.',
              style: style,
            ),
            TextButton(
              key: const ValueKey('backup-token-page'),
              onPressed: () => widget.openLink(backupTokenPage),
              child: const Text('Open the token page'),
            ),
            Text(
              '3. Paste the token here. It is kept encrypted on this computer '
              'and never goes into a backup.',
              style: style,
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('backup-token-field'),
              controller: _field,
              obscureText: true,
              autofocus: true,
              // Read-only, not disabled, while GitHub checks: the field
              // keeps the focus, so a refused token can be replaced with a
              // new paste at once.
              readOnly: _checking,
              decoration: InputDecoration(
                hintText: 'github_pat_...',
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.backup.hasToken)
          TextButton(
            key: const ValueKey('backup-token-forget'),
            onPressed: _checking
                ? null
                : () {
                    widget.backup.forgetToken();
                    Navigator.of(context).pop(false);
                  },
            child: const Text('Forget token'),
          ),
        TextButton(
          onPressed: () {
            _cancelled = true;
            Navigator.of(context).pop(false);
          },
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('backup-token-save'),
          onPressed: _checking ? null : _save,
          child: Text(_checking ? 'Checking...' : 'Check and save'),
        ),
      ],
    );
  }
}

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

String _two(int n) => n.toString().padLeft(2, '0');

/// "4 Dec 2027".
String dateText(DateTime t) => '${t.day} ${_months[t.month - 1]} ${t.year}';

/// "today 09:05", "yesterday 23:00" or "20 Nov 2026 08:00", against [now].
String backupTimeText(DateTime t, DateTime now) {
  final clock = '${_two(t.hour)}:${_two(t.minute)}';
  final day = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  if (day == today) return 'today $clock';
  if (day == DateTime(today.year, today.month, today.day - 1)) {
    return 'yesterday $clock';
  }
  return '${dateText(t)} $clock';
}

/// A later time: "13:30" today, else as [backupTimeText] says it.
String _laterText(DateTime t, DateTime now) {
  final text = backupTimeText(t, now);
  return text.startsWith('today ') ? text.substring(6) : text;
}

/// Opens [url] in the default browser; nothing happens when none starts.
Future<void> openInBrowser(String url) async {
  final (command, arguments) = Platform.isWindows
      ? ('rundll32', ['url.dll,FileProtocolHandler', url])
      : Platform.isMacOS
      ? ('open', [url])
      : ('xdg-open', [url]);
  try {
    await Process.run(command, arguments);
  } on ProcessException {
    // No browser to start: the steps name the page.
  }
}
