import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/file_print.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/search_index.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/auto_start.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/catalog_search.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/source_editor.dart';
import 'package:ownsemble/ui/sync_controller.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:ownsemble/ui/vk_accounts.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_login_window.dart';
import 'package:ownsemble/vk/vk_session.dart';

/// Plan 13 B1: the Settings page shows every choice the app keeps, changes
/// it at once, and stays in step with the other places that change it.

class _NoWindow implements LoginWindow {
  @override
  set onClosed(void Function() listener) {}

  @override
  Future<void> open() async {}

  @override
  Future<List<SessionCookie>> cookies() async => const [];

  @override
  Future<void> close() async {}
}

class _Sessions implements VkSessionVault {
  final saved = <String, SavedSession>{};

  @override
  List<SavedSession> load() => saved.values.toList();

  @override
  String save(String account, List<SessionCookie> cookies) {
    saved[account] = SavedSession(account, account, cookies);
    return account;
  }

  @override
  String adopt(SavedSession session, String account) => session.id;

  @override
  void remove(String id) => saved.remove(id);
}

NewTrack _song(String key, String title, {int trackId = 0}) => NewTrack(
  sourceKey: key,
  artist: 'Земфира',
  title: title,
  durationSec: 200,
  addedAt: 0,
  vkTrackId: trackId == 0 ? null : trackId,
);

/// The Run key entry, kept in memory.
class _FakeAutoStart implements AutoStart {
  _FakeAutoStart({this.works = true});

  /// Whether a change can be written.
  final bool works;
  bool _on = false;
  final asked = <bool>[];

  @override
  bool get on => _on;

  @override
  bool setOn(bool on) {
    asked.add(on);
    if (works) _on = on;
    return works;
  }
}

/// A VK call that is never made in these tests.
Future<Object?> _noCall(String method, Map<String, String> params) =>
    throw StateError('no VK in this test');

void main() {
  late LibraryStore store;
  late Map<String, String?> saved;
  late ShellSettings settings;
  late _Sessions sessions;
  late VkAccounts accounts;
  late SyncController sync;
  late LibraryController library;
  late SourceEditor editor;
  late ValueNotifier<List<SourceInfo>> sources;
  late CatalogSearch catalog;
  late int first;
  late int second;

  ShellSettings restart() => ShellSettings(
    read: (key) => saved[key],
    write: (key, value) => saved[key] = value,
    cores: 16,
  );

  setUp(() {
    store = LibraryStore.open(':memory:');
    first = store.ensureSource(TrackSource.vk, account: '1', name: 'Анна');
    second = store.ensureSource(TrackSource.vk, account: '2', name: 'Борис');
    store.upsertAll(first, [_song('1_1', 'Общая', trackId: 7)]);
    store.upsertAll(second, [
      _song('2_1', 'Общая', trackId: 7),
      _song('2_2', 'Только вторая'),
    ]);
    // VK gives the two accounts' "Общая" two files that play 0.4 s apart:
    // only the likely rule merges them.
    final rows = [for (final row in store.printsToRead(nowMs: 1 << 50)) row];
    store.savePrints({
      rows.first.trackId: const FilePrint(bytes: 10, sample: 1, seconds: 200),
      rows.last.trackId: const FilePrint(bytes: 12, sample: 2, seconds: 200.4),
    });
    store.mergeSameSongs();
    saved = {};
    settings = restart();
    sessions = _Sessions()
      ..save('1', const [SessionCookie('remixsid', 'a', '.vk.ru')])
      ..save('2', const [SessionCookie('remixsid', 'b', '.vk.ru')]);
    accounts = VkAccounts(
      vault: sessions,
      window: _NoWindow(),
      clientFor: (cookies) => VkClient(cookies),
    );
    final tracks = store.loadAll();
    library = LibraryController(tracks);
    library.replaceTracks(tracks, SearchIndex(tracks));
    sync = SyncController(
      sources: store.sources(),
      runner: null,
      onLibraryChanged: (_) {},
    );
    editor = SourceEditor(
      store: store,
      sync: sync,
      library: library,
      dataDir: '.',
    );
    sources = ValueNotifier(store.sources());
    catalog = CatalogSearch(
      library: library,
      store: store,
      sources: sources,
      apiOfSource: (id) => _noCall,
      onLibraryChanged: ({required severalAccounts}) {},
      readSetting: (key) => saved[key],
      writeSetting: (key, value) => saved[key] = value,
    );
  });

  tearDown(() {
    catalog.dispose();
    store.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    bool withAccounts = true,
    AudioStorage? storage,
    Set<int> Function()? inUse,
    void Function(String folder)? openFolder,
    TextEditingController? search,
    AutoStart? autoStart,
    AppPlatform platform = AppPlatform.windows,
  }) async {
    // Tall enough for every section without scrolling.
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: SettingsPage(
            settings: settings,
            sync: withAccounts ? sync : null,
            accounts: withAccounts ? accounts : null,
            sources: withAccounts ? editor : null,
            catalog: withAccounts ? catalog : null,
            storage: storage,
            inUse: inUse,
            openFolder: openFolder,
            search: search,
            autoStart: autoStart,
            // The page as Windows shows it, wherever the tests run (CI runs
            // them on Linux too, where the Hear rows are not offered).
            features: PlatformFeatures.of(platform),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  bool picked(WidgetTester tester, String key) => tester
      .widget<SettingSegment>(find.byKey(ValueKey('setting-$key')))
      .selected;

  bool switchedOn(WidgetTester tester, String key) =>
      tester.widget<Switch>(find.byKey(ValueKey('setting-$key'))).value;

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(ValueKey('setting-$key')));
    await tester.pumpAndSettle();
  }

  testWidgets('with nothing stored every choice shows the default', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(picked(tester, 'theme-dark'), isTrue);
    expect(picked(tester, 'theme-light'), isFalse);
    expect(switchedOn(tester, 'covers'), isTrue);
    expect(picked(tester, 'sidebar-full'), isTrue);
    expect(picked(tester, 'player-side'), isTrue);
    expect(picked(tester, 'calendar-line'), isTrue);
    expect(picked(tester, 'follow-words'), isTrue);
    expect(picked(tester, 'hear-gpu'), isTrue);
    expect(picked(tester, 'threads-auto'), isTrue);
    expect(switchedOn(tester, 'merge-likely'), isFalse);
    expect(picked(tester, 'add-to-$first'), isTrue);
  });

  testWidgets('every choice shows the value stored', (tester) async {
    saved.addAll({
      'ui.theme': 'light',
      'ui.thumbnails': 'off',
      'ui.rail': 'on',
      'ui.dock': 'bottom',
      'ui.calendar_listening': 'color',
      'lyrics.follow': 'lines',
      'hear.device': 'cpu',
      'stt.threads': '4',
      'catalog.add_to': 'all',
    });
    store.writeSetting(LibraryStore.mergeLikelySetting, 'on');
    settings = restart();
    catalog.dispose();
    catalog = CatalogSearch(
      library: library,
      store: store,
      sources: sources,
      apiOfSource: (id) => _noCall,
      onLibraryChanged: ({required severalAccounts}) {},
      readSetting: (key) => saved[key],
      writeSetting: (key, value) => saved[key] = value,
    );
    await pumpPage(tester);
    expect(picked(tester, 'theme-light'), isTrue);
    expect(picked(tester, 'theme-dark'), isFalse);
    expect(switchedOn(tester, 'covers'), isFalse);
    expect(picked(tester, 'sidebar-icons'), isTrue);
    expect(picked(tester, 'player-bottom'), isTrue);
    expect(picked(tester, 'calendar-color'), isTrue);
    expect(picked(tester, 'follow-lines'), isTrue);
    expect(picked(tester, 'hear-cpu'), isTrue);
    expect(picked(tester, 'threads-4'), isTrue);
    expect(picked(tester, 'threads-auto'), isFalse);
    expect(switchedOn(tester, 'merge-likely'), isTrue);
    expect(picked(tester, 'add-to-all'), isTrue);
    expect(picked(tester, 'add-to-$first'), isFalse);
  });

  testWidgets('a change applies at once and survives a restart', (
    tester,
  ) async {
    await pumpPage(tester);
    await tap(tester, 'theme-light');
    await tap(tester, 'covers');
    await tap(tester, 'sidebar-icons');
    await tap(tester, 'player-bottom');
    await tap(tester, 'calendar-off');
    await tap(tester, 'follow-lines');
    await tap(tester, 'hear-cpu');
    await tap(tester, 'threads-2');

    // At once: the settings the app listens to have changed...
    expect(settings.dark, isFalse);
    expect(settings.thumbnails, isFalse);
    expect(settings.rail, isTrue);
    expect(settings.dock, PlayerDock.bottom);
    expect(settings.calendarListening, CalendarListening.off);
    expect(settings.lyricsByWord, isFalse);
    expect(settings.hearOnGpu, isFalse);
    expect(settings.hearThreads, 2);
    // ...and the page shows them.
    expect(picked(tester, 'theme-light'), isTrue);
    expect(switchedOn(tester, 'covers'), isFalse);
    expect(picked(tester, 'threads-2'), isTrue);

    // After a restart.
    final again = restart();
    expect(again.dark, isFalse);
    expect(again.thumbnails, isFalse);
    expect(again.rail, isTrue);
    expect(again.dock, PlayerDock.bottom);
    expect(again.calendarListening, CalendarListening.off);
    expect(again.lyricsByWord, isFalse);
    expect(again.hearOnGpu, isFalse);
    expect(again.hearThreads, 2);

    // And back to the defaults.
    await tap(tester, 'theme-dark');
    await tap(tester, 'covers');
    await tap(tester, 'sidebar-full');
    await tap(tester, 'player-side');
    expect(settings.dark, isTrue);
    expect(settings.thumbnails, isTrue);
    expect(settings.rail, isFalse);
    expect(settings.dock, PlayerDock.side);
    expect(restart().dark, isTrue);
  });

  testWidgets('Hear threads: Auto is half the cores, at most 8; a number '
      'chosen is kept', (tester) async {
    await pumpPage(tester);
    // 16 cores: Auto is 8, so no separate 8.
    expect(settings.autoHearThreads, 8);
    expect(settings.hearThreads, 8);
    expect(find.byKey(const ValueKey('setting-threads-8')), findsNothing);
    expect(find.byKey(const ValueKey('setting-threads-16')), findsOneWidget);
    expect(find.textContaining('8 on this computer'), findsOneWidget);

    await tap(tester, 'threads-4');
    expect(settings.hearThreads, 4);
    expect(saved['stt.threads'], '4');
    expect(restart().hearThreads, 4);

    await tap(tester, 'threads-auto');
    expect(settings.hearThreads, 8);
    expect(picked(tester, 'threads-auto'), isTrue);
    expect(restart().hearThreads, 8);
  });

  test('Hear threads offers no more threads than the computer has', () {
    final small = ShellSettings(read: (_) => null, write: (_, _) {}, cores: 4);
    expect(small.autoHearThreads, 2);
    expect(small.hearThreadChoices, [4]);
  });

  testWidgets('merge likely copies merges at once, and a change in the '
      'accounts dialog shows here', (tester) async {
    expect(library.all, hasLength(3));
    await pumpPage(tester);
    await tap(tester, 'merge-likely');
    expect(store.mergeLikely, isTrue);
    expect(library.all, hasLength(2));
    expect(switchedOn(tester, 'merge-likely'), isTrue);

    // The accounts dialog's switch goes through the same editor.
    await editor.setMergeLikely(false);
    await tester.pumpAndSettle();
    expect(switchedOn(tester, 'merge-likely'), isFalse);
    expect(library.all, hasLength(3));
  });

  testWidgets('+ adds to: one account or both, in step with the ticks on '
      'the + button', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(ValueKey('setting-add-to-$second')), findsOneWidget);
    expect(find.text('Both'), findsOneWidget);

    await tap(tester, 'add-to-$second');
    expect(catalog.targets.map((s) => s.id), [second]);
    expect(picked(tester, 'add-to-$second'), isTrue);

    await tap(tester, 'add-to-all');
    expect(catalog.allTicked, isTrue);

    // The + button's ticks change it too.
    catalog.toggleTarget(second);
    await tester.pumpAndSettle();
    expect(picked(tester, 'add-to-$first'), isTrue);
    expect(picked(tester, 'add-to-all'), isFalse);
  });

  testWidgets('the accounts are listed and Manage accounts opens the '
      'accounts dialog', (tester) async {
    await pumpPage(tester);
    Finder inList(Finder finder) => find.descendant(
      of: find.byKey(const ValueKey('settings-accounts')),
      matching: finder,
    );
    expect(inList(find.text('Анна')), findsOneWidget);
    expect(inList(find.text('Борис')), findsOneWidget);
    expect(inList(find.text('1 song, logged in')), findsOneWidget);
    expect(inList(find.text('2 songs, logged in')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-manage-accounts')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('accounts-close')), findsOneWidget);
    // The dialog's own link to Settings is not offered from Settings.
    expect(find.byKey(const ValueKey('accounts-settings')), findsNothing);
  });

  testWidgets('with one account merging is greyed out and + adds to is not '
      'offered', (tester) async {
    store.removeSource(second);
    sync.updateSources(store.sources());
    sources.value = store.sources();
    await pumpPage(tester);
    final merge = tester.widget<Switch>(
      find.byKey(const ValueKey('setting-merge-likely')),
    );
    expect(merge.onChanged, isNull);
    expect(find.textContaining('needs a second account'), findsOneWidget);
    expect(find.byKey(ValueKey('setting-add-to-$first')), findsNothing);
  });

  testWidgets('without accounts the page still shows Look and Lyrics', (
    tester,
  ) async {
    await pumpPage(tester, withAccounts: false);
    expect(find.byKey(const ValueKey('setting-theme-dark')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-hear-gpu')), findsOneWidget);
    expect(find.byKey(const ValueKey('setting-merge-likely')), findsNothing);
  });

  group('Storage (C1)', () {
    const gb = 1024 * 1024 * 1024;
    late Directory dir;
    late AudioStorage storage;
    late List<Track> tracks;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('ownsemble_settings');
      storage = AudioStorage(dataDir: dir.path, store: store);
      tracks = store.loadAll();
      // Rows only: the sizes are what the store recorded.
      store.saveAudioFile(
        tracks[0].id,
        'cache/a.mp3',
        gb * 6 ~/ 5,
        pinned: true,
      );
      store.saveAudioFile(tracks[1].id, 'cache/b.mp3', gb * 3 ~/ 2);
      store.saveAudioFile(tracks[2].id, 'cache/c.mp3', gb ~/ 2);
      // As loaded now, with their stored files.
      final loaded = {for (final t in store.loadAll()) t.id: t};
      tracks = [for (final t in tracks) loaded[t.id]!];
    });
    tearDown(() => dir.deleteSync(recursive: true));

    testWidgets('the cache shows its use and limit, downloads apart', (
      tester,
    ) async {
      await pumpPage(tester, storage: storage);
      expect(find.text('2 GB used of 5 GB'), findsOneWidget);
      expect(find.textContaining('Downloaded songs (1.2 GB)'), findsOneWidget);
      expect(picked(tester, 'limit-5'), isTrue);
    });

    testWidgets('a smaller limit trims the cache at once, downloads stay', (
      tester,
    ) async {
      await pumpPage(tester, storage: storage, inUse: () => const {});
      await tap(tester, 'limit-1');
      expect(storage.limitBytes, gb);
      expect(storage.cachedBytes, lessThanOrEqualTo(gb));
      expect(storage.downloadedBytes, gb * 6 ~/ 5);
      expect(picked(tester, 'limit-1'), isTrue);
      expect(find.textContaining('used of 1 GB'), findsOneWidget);

      await tap(tester, 'limit-none');
      expect(storage.limitBytes, isNull);
      expect(find.textContaining('no limit'), findsOneWidget);
    });

    testWidgets('a smaller limit keeps the song playing', (tester) async {
      await pumpPage(tester, storage: storage, inUse: () => {tracks[1].id});
      await tap(tester, 'limit-1');
      expect(storage.stateOf(tracks[1]).path, 'cache/b.mp3');
    });

    testWidgets('Clear cache asks first; the song playing keeps its file', (
      tester,
    ) async {
      await pumpPage(tester, storage: storage, inUse: () => {tracks[2].id});
      await tester.tap(find.byKey(const ValueKey('settings-clear-cache')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Downloaded songs stay'), findsOneWidget);
      // The song in use is not counted among the songs that go.
      expect(
        find.textContaining('Removes 1 cached song (1.5 GB)'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(storage.cachedBytes, 2 * gb);

      await tester.tap(find.byKey(const ValueKey('settings-clear-cache')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('clear-cache-confirm')));
      await tester.pumpAndSettle();
      expect(storage.stateOf(tracks[1]).path, isNull);
      expect(storage.stateOf(tracks[2]).path, 'cache/c.mp3');
      expect(storage.stateOf(tracks[0]).pinned, isTrue);
      expect(storage.cachedBytes, gb ~/ 2);
      expect(find.textContaining('1.5 GB freed'), findsOneWidget);
    });

    testWidgets('the data folder is shown and Open folder opens it', (
      tester,
    ) async {
      final opened = <String>[];
      await pumpPage(tester, storage: storage, openFolder: opened.add);
      expect(find.text(dir.path), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-open-folder')));
      await tester.pump();
      expect(opened, [dir.path]);
    });

    testWidgets('a search for "cache" shows only the cache rows', (
      tester,
    ) async {
      final search = TextEditingController();
      addTearDown(search.dispose);
      await pumpPage(tester, storage: storage, search: search);
      search.text = 'cache';
      await tester.pump();
      expect(find.text('Song cache'), findsOneWidget);
      expect(find.text('Cache limit'), findsOneWidget);
      expect(find.text('Clear cache'), findsWidgets);
      expect(find.text('Data folder'), findsNothing);
      expect(find.text('Theme'), findsNothing);
      expect(find.text('LOOK'), findsNothing);
      expect(find.text('LYRICS'), findsNothing);
      expect(find.text('STORAGE'), findsOneWidget);
    });

    testWidgets('a section name finds all its rows', (tester) async {
      final search = TextEditingController();
      addTearDown(search.dispose);
      await pumpPage(tester, storage: storage, search: search);
      search.text = 'Storage';
      await tester.pump();
      expect(find.text('Song cache'), findsOneWidget);
      expect(find.text('Data folder'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);
    });

    testWidgets('without storage there is no Storage section', (tester) async {
      await pumpPage(tester);
      expect(find.byKey(const ValueKey('settings-clear-cache')), findsNothing);
    });
  });

  group('Search (settings search)', () {
    late TextEditingController search;

    setUp(() => search = TextEditingController());
    tearDown(() => search.dispose());

    Future<void> type(WidgetTester tester, String text) async {
      search.text = text;
      await tester.pump();
    }

    testWidgets('an empty search shows every section', (tester) async {
      await pumpPage(tester, search: search);
      for (final title in ['LOOK', 'LYRICS', 'LIBRARY AND ACCOUNTS']) {
        expect(find.text(title), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('settings-no-match')), findsNothing);
    });

    testWidgets('a setting is found by its name, its hint or its choices, in '
        'any case and word order', (tester) async {
      await pumpPage(tester, search: search);

      await type(tester, 'THEME');
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Sidebar'), findsNothing);
      expect(find.text('LYRICS'), findsNothing);

      // A word of the hint only.
      await type(tester, 'old computers');
      expect(find.text('Song covers in lists'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);

      // A word on a choice only: "GPU when it works".
      await type(tester, 'gpu');
      expect(find.text('Hear the words on'), findsOneWidget);
      expect(find.text('CPU threads for Hear'), findsNothing);
      expect(find.text('LOOK'), findsNothing);

      // Every word must match, in any order.
      await type(tester, 'hear threads');
      expect(find.text('CPU threads for Hear'), findsOneWidget);
      expect(find.text('Hear the words on'), findsNothing);
    });

    testWidgets('a button and an account name find their row; Cyrillic '
        'matches in any case', (tester) async {
      await pumpPage(tester, search: search);

      await type(tester, 'manage');
      expect(find.text('VK accounts'), findsOneWidget);
      expect(find.text('Also merge likely copies'), findsNothing);

      await type(tester, 'БОРИС');
      expect(find.text('VK accounts'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);
    });

    testWidgets('no match says so, and clearing the search brings every row '
        'back', (tester) async {
      await pumpPage(tester, search: search);
      await type(tester, 'zzzz');
      expect(find.byKey(const ValueKey('settings-no-match')), findsOneWidget);
      expect(find.text('No settings match "zzzz"'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);

      await type(tester, '');
      expect(find.byKey(const ValueKey('settings-no-match')), findsNothing);
      expect(find.text('Theme'), findsOneWidget);
      expect(find.text('Follow the singing'), findsOneWidget);
    });

    testWidgets('a found setting still changes at once', (tester) async {
      await pumpPage(tester, search: search);
      await type(tester, 'theme');
      await tap(tester, 'theme-light');
      expect(settings.dark, isFalse);
      expect(picked(tester, 'theme-light'), isTrue);
    });
  });

  group('Windows (D4)', () {
    testWidgets('without a way to start with Windows there is no Windows '
        'section', (tester) async {
      await pumpPage(tester);
      expect(find.text('WINDOWS'), findsNothing);
      expect(find.byKey(const ValueKey('setting-close-tray')), findsNothing);
    });

    testWidgets('the close button quits by default; Keeps playing in the '
        'tray changes it at once', (tester) async {
      await pumpPage(tester, autoStart: _FakeAutoStart());
      expect(find.text('WINDOWS'), findsOneWidget);
      expect(find.text('The close button'), findsOneWidget);
      expect(picked(tester, 'close-quit'), isTrue);
      await tap(tester, 'close-tray');
      expect(settings.closeToTray, isTrue);
      expect(picked(tester, 'close-tray'), isTrue);
      expect(restart().closeToTray, isTrue);
      await tap(tester, 'close-quit');
      expect(settings.closeToTray, isFalse);
    });

    testWidgets('Start with Windows shows the entry and switches it', (
      tester,
    ) async {
      final start = _FakeAutoStart();
      await pumpPage(tester, autoStart: start);
      expect(switchedOn(tester, 'startup'), isFalse);
      await tap(tester, 'startup');
      expect(start.asked, [true]);
      expect(switchedOn(tester, 'startup'), isTrue);
      await tap(tester, 'startup');
      expect(start.asked, [true, false]);
      expect(switchedOn(tester, 'startup'), isFalse);
    });

    testWidgets('a change Windows refuses says so and the switch stays', (
      tester,
    ) async {
      final start = _FakeAutoStart(works: false);
      await pumpPage(tester, autoStart: start);
      await tap(tester, 'startup');
      expect(switchedOn(tester, 'startup'), isFalse);
      expect(
        find.text('Windows did not let Ownsemble change its start-up entry.'),
        findsOneWidget,
      );
    });

    testWidgets('the settings search finds them by tray and Windows', (
      tester,
    ) async {
      final search = TextEditingController();
      addTearDown(search.dispose);
      await pumpPage(tester, autoStart: _FakeAutoStart(), search: search);
      search.text = 'tray';
      await tester.pump();
      expect(find.text('The close button'), findsOneWidget);
      expect(find.text('Start with Windows'), findsNothing);
      search.text = 'login';
      await tester.pump();
      expect(find.text('Start with Windows'), findsOneWidget);
      expect(find.text('Theme'), findsNothing);
    });

    testWidgets('on Linux the same rows say Desktop, the top bar and Start '
        'at login', (tester) async {
      final start = _FakeAutoStart(works: false);
      await pumpPage(tester, autoStart: start, platform: AppPlatform.linux);
      expect(find.text('DESKTOP'), findsOneWidget);
      expect(find.text('WINDOWS'), findsNothing);
      expect(find.text('Start at login'), findsOneWidget);
      expect(find.text('Start with Windows'), findsNothing);
      expect(
        find.textContaining('the icon in the top bar plays'),
        findsOneWidget,
      );
      await tap(tester, 'close-tray');
      expect(settings.closeToTray, isTrue);
      await tap(tester, 'startup');
      expect(start.asked, [true]);
      expect(
        find.text(
          'Ownsemble could not change its file in ~/.config/autostart.',
        ),
        findsOneWidget,
      );
    });
  });
}
