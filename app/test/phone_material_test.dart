// Widget tests for the phone's new layout (plan 17, Design 2 the user picked
// on 2026-12-10): the stored "Phone layout" choice and the screen it picks.
// Classic, today's bottom tabs, keeps its own tests in phone_layout_test.dart.
//
// The screen is LibraryScreen given Android's PlatformFeatures, as main.dart
// gives it on Android, at a phone's size.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/listening_stats.dart';
import 'package:ownsemble/library/play_period.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/artists.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/filter_bar.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/menu_sheet.dart';
import 'package:ownsemble/ui/outside_songs.dart';
import 'package:ownsemble/ui/phone_player.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sidebar.dart';
import 'package:ownsemble/ui/song_filters.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:ownsemble/ui/wavy_seek.dart';

import 'phone_support.dart';

void main() {
  group('the Phone layout setting', () {
    /// Settings read from [stored], with every write kept in [written].
    ShellSettings settingsWith(
      Map<String, String> stored,
      Map<String, String?> written,
    ) => ShellSettings(
      read: (key) => stored[key],
      write: (key, value) => written[key] = value,
      cores: 8,
    );

    test('is New when nothing or something unknown is stored (C1); a '
        'stored Classic stays', () {
      expect(settingsWith({}, {}).phoneStyle, PhoneStyle.material);
      expect(
        settingsWith({'ui.phone_layout': 'tiles'}, {}).phoneStyle,
        PhoneStyle.material,
      );
      expect(
        settingsWith({'ui.phone_layout': 'classic'}, {}).phoneStyle,
        PhoneStyle.classic,
      );
    });

    test('reads and writes ui.phone_layout and tells its listeners', () {
      final written = <String, String?>{};
      final settings = settingsWith({'ui.phone_layout': 'material'}, written);
      expect(settings.phoneStyle, PhoneStyle.material);
      var told = 0;
      settings.addListener(() => told++);
      settings.setPhoneStyle(PhoneStyle.material);
      expect(told, 0, reason: 'the same choice again changes nothing');
      expect(written, isEmpty);
      settings.setPhoneStyle(PhoneStyle.classic);
      expect(told, 1);
      expect(written, {'ui.phone_layout': 'classic'});
      expect(
        settingsWith({...written.cast<String, String>()}, {}).phoneStyle,
        PhoneStyle.classic,
        reason: 'the next run reads what was written',
      );
    });
  });

  group('the colors (B3)', () {
    test('Material 3 violet tones, dark as in the mock-ups and light', () {
      final dark = buildPhoneTheme(dark: true);
      expect(dark.colorScheme.surface, const Color(0xFF141218));
      expect(dark.colorScheme.primary, const Color(0xFFD0BCFF));
      expect(dark.colorScheme.secondaryContainer, const Color(0xFF4A4458));
      expect(dark.colorScheme.surfaceContainer, const Color(0xFF211F26));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF141218));
      final light = buildPhoneTheme(dark: false);
      expect(light.colorScheme.brightness, Brightness.light);
      expect(light.colorScheme.surface, const Color(0xFFFEF7FF));
      expect(light.colorScheme.primary, const Color(0xFF6750A4));
    });

    test("the app's color names follow the scheme; sources stay", () {
      for (final dark in [true, false]) {
        final theme = buildPhoneTheme(dark: dark);
        final own = theme.extension<OwnColors>()!;
        final scheme = theme.colorScheme;
        final app = dark ? OwnColors.dark : OwnColors.light;
        expect(own.isDark, dark);
        expect(own.bg, scheme.surface);
        expect(own.text, scheme.onSurface);
        expect(own.dim, scheme.onSurfaceVariant);
        expect(own.accent, scheme.primary);
        expect(own.line, scheme.outlineVariant);
        expect(own.source1, app.source1);
        expect(own.source6, app.source6);
      }
    });

    test("the PC's and Classic's colors are unchanged", () {
      final dark = buildTheme(OwnColors.dark);
      expect(dark.extension<OwnColors>(), same(OwnColors.dark));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF0F1115));
      expect(dark.colorScheme.primary, const Color(0xFFA594FF));
      final light = buildTheme(OwnColors.light);
      expect(light.scaffoldBackgroundColor, const Color(0xFFF4F5F8));
      expect(light.colorScheme.primary, const Color(0xFF5B45D6));
    });
  });

  group("History's days and times (B11)", () {
    final now = DateTime(2026, 12, 11, 15);
    test('Today, Yesterday, a weekday, then the date', () {
      expect(historyDayLabel(DateTime(2026, 12, 11, 0, 5), now), 'Today');
      expect(historyDayLabel(DateTime(2026, 12, 10, 23), now), 'Yesterday');
      expect(historyDayLabel(DateTime(2026, 12, 7), now), 'Monday');
      expect(historyDayLabel(DateTime(2026, 12, 4), now), 'Friday, 4 Dec');
      expect(
        historyDayLabel(DateTime(2025, 12, 31), now),
        'Wednesday, 31 Dec 2025',
      );
    });

    test('times are 24-hour with two digits', () {
      expect(historyClock(DateTime(2026, 12, 11, 9, 5)), '09:05');
      expect(historyClock(DateTime(2026, 12, 11, 22, 15)), '22:15');
    });
  });

  group('the screen', () {
    late Directory dir;
    late LibraryStore store;
    late CollectionsController collections;
    late LibraryController library;
    late ShellSettings settings;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('phone_material_');
      store = LibraryStore.open(':memory:');
      final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      store.upsertAll(vk, [
        for (var i = 0; i < 6; i++)
          NewTrack(
            sourceKey: '1_$i',
            artist: 'Артист $i',
            title: 'Песня $i',
            durationSec: 200,
            addedAt: 100 - i,
          ),
      ]);
      collections = CollectionsController(store);
      library = LibraryController(store.loadAll(), collections: collections);
      settings = ShellSettings.inMemory()..setPhoneStyle(PhoneStyle.material);
    });
    tearDown(() {
      store.close();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // A file still open on Windows; the temp folder is cleared later.
      }
    });

    Future<PlaybackController> pumpScreen(
      WidgetTester tester, {
      AppPlatform platform = AppPlatform.android,
      bool sideways = false,
      LyricsController? lyrics,
      LibraryArtists? artists,
    }) async {
      if (platform == AppPlatform.android) {
        tester.view.devicePixelRatio = 2.625;
        tester.view.physicalSize = sideways
            ? const Size(915 * 2.625, 412 * 2.625)
            : const Size(412 * 2.625, 915 * 2.625);
        // The status bar on top and the gesture bar below, as on a phone.
        tester.view.padding = const FakeViewPadding(
          top: 24 * 2.625,
          bottom: _gestureBar * 2.625,
        );
      } else {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1400, 900);
      }
      addTearDown(tester.view.reset);
      final playback = PlaybackController(
        player: PhonePlayer(
          storage: AudioStorage(dataDir: dir.path, store: store),
        ),
        plays: collections,
      );
      await tester.pumpWidget(
        CoverScope(
          store: SilentCovers(),
          child: MaterialApp(
            theme:
                platform == AppPlatform.android &&
                    settings.phoneStyle == PhoneStyle.material
                ? buildPhoneTheme(dark: true)
                : buildTheme(OwnColors.dark),
            home: LibraryScreen(
              library: library,
              playback: playback,
              collections: collections,
              settings: settings,
              features: PlatformFeatures.of(platform),
              lyrics: lyrics,
              artists: artists,
            ),
          ),
        ),
      );
      await tester.pump();
      return playback;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('switching the layout keeps the place and the song', (
      tester,
    ) async {
      final playback = await pumpScreen(tester);
      await playback.playFrom(library.visible, 2);
      library.goTo(const LibraryView(ViewKind.favorites));
      await settle(tester);
      expect(find.byKey(const ValueKey('phone-top-row')), findsOneWidget);
      final song = playback.player.current;

      settings.setPhoneStyle(PhoneStyle.classic);
      await settle(tester);
      expect(library.view.kind, ViewKind.favorites);
      expect(playback.player.current, song);
      expect(find.byKey(const ValueKey('phone-title')), findsOneWidget);

      settings.setPhoneStyle(PhoneStyle.material);
      await settle(tester);
      expect(library.view.kind, ViewKind.favorites);
      expect(playback.player.current, song);
      expect(tester.takeException(), isNull);
    });

    /// Taps the widget with [key] and lets it finish.
    Future<void> tapKey(WidgetTester tester, String key) async {
      // A top tab may be past the edge of its row, as on a real phone.
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(ValueKey(key)));
      await settle(tester);
    }

    /// Presses the system Back button; true when the app used it.
    Future<bool> pressBack(WidgetTester tester) async {
      final used = await tester.binding.handlePopRoute();
      await settle(tester);
      return used;
    }

    /// Whether the top tab [key] shows as the place on screen.
    bool tabOn(WidgetTester tester, String key) =>
        tester
            .widget<Semantics>(
              find
                  .descendant(
                    of: find.byKey(ValueKey('chip-$key')),
                    matching: find.byType(Semantics),
                  )
                  .first,
            )
            .properties
            .selected ??
        false;

    testWidgets('B4: the top tabs with Search and Settings at their end, no '
        'title row (session 115), no bottom tab bar', (tester) async {
      await pumpScreen(tester);
      expect(find.text('Ownsemble'), findsNothing);
      expect(find.byKey(const ValueKey('phone-title')), findsNothing);
      final row = tester.getRect(find.byKey(const ValueKey('phone-top-row')));
      expect(row.height, 56);
      for (final key in ['phone-tabs', 'phone-open-search', 'phone-settings']) {
        final part = tester.getRect(find.byKey(ValueKey(key)));
        expect(
          part.top >= row.top && part.bottom <= row.bottom,
          isTrue,
          reason: '$key is on the one top row',
        );
      }
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byKey(const ValueKey('tab-library')), findsNothing);
      for (final key in [
        'forYou',
        'songs',
        'favorites',
        'stacks',
        'downloads',
        'history',
      ]) {
        expect(find.byKey(ValueKey('chip-$key')), findsOneWidget, reason: key);
      }
      expect(library.view.kind, ViewKind.songs);
      expect(tabOn(tester, 'songs'), isTrue);
      expect(tabOn(tester, 'favorites'), isFalse);

      // Every tab 48 dp tall to touch, its pill 32 dp.
      expect(
        tester.getSize(find.byKey(const ValueKey('chip-songs'))).height,
        48,
      );

      await tapKey(tester, 'chip-favorites');
      expect(library.view.kind, ViewKind.favorites);
      expect(tabOn(tester, 'favorites'), isTrue);
      expect(tabOn(tester, 'songs'), isFalse);
      expect(await pressBack(tester), isTrue);
      expect(
        library.view.kind,
        ViewKind.songs,
        reason: 'Back to the tab before',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('B4: the last tab scrolls into sight and lights', (
      tester,
    ) async {
      await pumpScreen(tester);
      library.goTo(const LibraryView(ViewKind.history));
      await settle(tester);
      // The row scrolls over a few frames.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final row = tester.getRect(find.byKey(const ValueKey('phone-tabs')));
      final tab = tester.getRect(find.byKey(const ValueKey('chip-history')));
      expect(tab.right, lessThanOrEqualTo(row.right + 0.5));
      expect(tab.left, greaterThanOrEqualTo(row.left - 0.5));
      expect(tabOn(tester, 'history'), isTrue);
    });

    testWidgets('Stats has its own tab after History, as on the PC; '
        'History has no Played / Stats switch (user, session 115)', (
      tester,
    ) async {
      await pumpScreen(tester);
      await tapKey(tester, 'chip-history');
      expect(library.view.kind, ViewKind.history);
      expect(find.byKey(const ValueKey('history-switch')), findsNothing);
      final stats = find.byKey(const ValueKey('chip-stats'));
      await tester.ensureVisible(stats);
      await settle(tester);
      expect(
        tester.getRect(stats).left,
        greaterThan(
          tester.getRect(find.byKey(const ValueKey('chip-history'))).left,
        ),
        reason: 'Stats comes after History',
      );
      await tapKey(tester, 'chip-stats');
      expect(library.view.kind, ViewKind.stats);
      expect(tabOn(tester, 'stats'), isTrue);
      expect(tabOn(tester, 'history'), isFalse);
      await tapKey(tester, 'chip-history');
      expect(library.view.kind, ViewKind.history);
    });

    testWidgets('B4: Search opens a search bar; Back returns to the tab', (
      tester,
    ) async {
      await pumpScreen(tester);
      await tapKey(tester, 'chip-favorites');
      await tapKey(tester, 'phone-open-search');
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-tabs')), findsNothing);
      expect(find.text('Ownsemble'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('phone-search')),
        'Песня 3',
      );
      await settle(tester);
      expect(library.visible.map((t) => t.title), ['Песня 3']);
      await tapKey(tester, 'phone-search-clear');
      expect(library.searchText.text, isEmpty);
      // Back leaves Search for the tab it was opened from.
      await tapKey(tester, 'phone-back');
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
      expect(library.view.kind, ViewKind.favorites);
    });

    testWidgets('B4: Settings and inner places have Back and their name', (
      tester,
    ) async {
      await pumpScreen(tester);
      await tapKey(tester, 'phone-settings');
      expect(library.view.kind, ViewKind.settings);
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('Settings'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('phone-tabs')), findsNothing);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.songs);
      expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);

      // A Stack, opened from the Stacks tab.
      final stack = collections.createStack('Вечер');
      library.goTo(LibraryView(ViewKind.stack, stackId: stack));
      await settle(tester);
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-tabs')), findsNothing);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('B4: the gesture bar has its room with no song loaded', (
      tester,
    ) async {
      await pumpScreen(tester);
      expect(
        tester.getSize(find.byKey(const ValueKey('phone-bottom'))).height,
        _gestureBar,
      );
      final screen = tester.getSize(find.byType(Scaffold).first);
      expect(
        tester.getRect(find.byKey(const ValueKey('phone-bottom'))).bottom,
        screen.height,
      );
    });

    testWidgets('B4: on its side the app bar and tabs share one line', (
      tester,
    ) async {
      await pumpScreen(tester, sideways: true);
      expect(find.text('Ownsemble'), findsNothing);
      expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-open-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-settings')), findsOneWidget);
      final tabs = tester.getRect(find.byKey(const ValueKey('phone-tabs')));
      final search = tester.getRect(
        find.byKey(const ValueKey('phone-open-search')),
      );
      expect(search.center.dy, closeTo(tabs.center.dy, 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'B5: the mini player is a flush tonal bar over the gesture bar',
      (tester) async {
        final playback = await pumpScreen(tester);
        final player = playback.player as PhonePlayer;
        await playback.playFrom(library.visible, 1);
        await settle(tester);
        final mini = find.byKey(const ValueKey('mini-player'));
        expect(mini, findsOneWidget);
        expect(tester.getSize(mini).height, 64);
        final screen = tester.getSize(find.byType(Scaffold).first);
        // Edge to edge, right above the gesture bar's room in its tone.
        expect(tester.getRect(mini).left, 0);
        expect(tester.getRect(mini).width, screen.width);
        expect(tester.getRect(mini).bottom, screen.height - _gestureBar);
        expect(
          tester.getSize(find.byKey(const ValueKey('phone-bottom'))).height,
          64 + _gestureBar,
        );
        expect(
          find.descendant(of: mini, matching: find.text('Песня 1')),
          findsOneWidget,
        );

        await tapKey(tester, 'mini-play-pause');
        expect(player.pauseToggles, 1);
        final before = player.played.length;
        await tapKey(tester, 'mini-next');
        expect(player.played.length, before + 1);

        await tester.tap(mini);
        await settle(tester);
        expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
        expect(await pressBack(tester), isTrue);
        expect(find.byKey(const ValueKey('full-player')), findsNothing);

        // A swipe up opens the player too.
        await tester.fling(mini, const Offset(0, -120), 800);
        await settle(tester);
        expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('B10: the tonal player: Now playing, Design 2\'s button '
        'order, the wavy seek bar and the bottom panel', (tester) async {
      final playback = await pumpScreen(tester);
      await playback.playFrom(library.visible, 1);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      expect(find.byType(TonalFullPlayer), findsOneWidget);
      expect(find.byType(FullPlayer), findsNothing);
      expect(find.text('Now playing'), findsOneWidget);
      expect(find.byType(WavySeekBar), findsOneWidget);
      // Repeat, Previous, Pause, Next, Shuffle from left to right.
      final order = [
        'full-repeat',
        'full-previous',
        'full-play-pause',
        'full-next',
        'full-shuffle',
      ].map((key) => tester.getCenter(find.byKey(ValueKey(key))).dx).toList();
      expect([...order]..sort(), order);
      // The big Pause is the largest button.
      expect(
        tester.getSize(find.byKey(const ValueKey('full-play-pause'))).width,
        greaterThan(
          tester.getSize(find.byKey(const ValueKey('full-next'))).width,
        ),
      );
      await tapKey(tester, 'full-shuffle');
      expect(playback.shuffle, isTrue);
      // A tap on the bar seeks without trouble.
      await tester.tap(find.byKey(const ValueKey('seek')));
      await settle(tester);
      // Swiping the panel up opens Up next.
      await tester.fling(
        find.byKey(const ValueKey('full-panel')),
        const Offset(0, -150),
        900,
      );
      await settle(tester);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'B6: 64 dp rows: cover, two lines, one menu; no heart, length or cloud',
      (tester) async {
        // One song downloaded: only it carries a mark.
        final kept = library.all[1];
        final file = File('${dir.path}/kept.mp3')..writeAsBytesSync([1, 2, 3]);
        store.saveAudioFile(kept.id, file.path, 3, pinned: true);
        library = LibraryController(store.loadAll(), collections: collections);
        await pumpScreen(tester);
        final first = library.visible.first;
        final row = find.byKey(ValueKey('song-${first.id}'));
        expect(row, findsOneWidget);
        expect(tester.getSize(row).height, 64);
        expect(tester.getRect(row).left, 0, reason: 'rows run edge to edge');
        expect(find.byKey(ValueKey('row-more-${first.id}')), findsOneWidget);
        expect(find.byKey(ValueKey('heart-${first.id}')), findsNothing);
        expect(
          find.descendant(of: row, matching: find.text('3:20')),
          findsNothing,
        );
        expect(
          find.descendant(of: row, matching: find.byIcon(Icons.cloud_outlined)),
          findsNothing,
        );
        final keptRow = find.byKey(ValueKey('song-${kept.id}'));
        expect(
          find.descendant(
            of: keptRow,
            matching: find.byIcon(Icons.download_done),
          ),
          findsOneWidget,
        );
        // 16 dp margin, 48 dp cover.
        final cover = find.descendant(
          of: row,
          matching: find.byType(TrackTile),
        );
        expect(tester.getRect(cover).left, 16);
        expect(tester.getSize(cover), const Size(48, 48));
        expect(library.rowExtent, phoneRowHeight);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('B6: going to song 1,000 lands on its row', (tester) async {
      final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      store.upsertAll(vk, [
        for (var i = 6; i < 1206; i++)
          NewTrack(
            sourceKey: '1_$i',
            artist: 'Артист $i',
            title: 'Песня $i',
            durationSec: 200,
            addedAt: 100 - i,
          ),
      ]);
      library = LibraryController(store.loadAll(), collections: collections);
      final playback = await pumpScreen(tester);
      await playback.playFrom(library.visible, 1000);
      final target = library.visible[1000];
      library.goToSong(target);
      await settle(tester);
      final row = find.byKey(ValueKey('song-${target.id}'));
      expect(row, findsOneWidget);
      final list = tester.getRect(find.byType(ListView).first);
      final rect = tester.getRect(row);
      expect(rect.top, greaterThanOrEqualTo(list.top - 0.5));
      expect(rect.bottom, lessThanOrEqualTo(list.bottom + 0.5));
      // A third of the way down, as on the PC.
      expect(rect.top - list.top, closeTo(list.height / 3, phoneRowHeight));
    });

    testWidgets(
      'B6: Songs has one line with Filter and Shuffle; the filters are in a sheet',
      (tester) async {
        final filters = SongFilters(
          store,
          readSetting: (_) => null,
          writeSetting: (_, _) {},
          clock: () => DateTime(2026, 12, 10, 14),
        );
        library = LibraryController(
          store.loadAll(),
          collections: collections,
          filters: filters,
        );
        final playback = await pumpScreen(tester);
        final line = find.byKey(const ValueKey('phone-list-line'));
        expect(line, findsOneWidget);
        expect(
          find.descendant(
            of: line,
            matching: find.text('6 songs · Recently added'),
          ),
          findsOneWidget,
        );
        // Nothing else above the first row: no period picker or filter bar.
        expect(find.byType(FilterBar), findsNothing);
        final first = find.byKey(ValueKey('song-${library.visible.first.id}'));
        expect(tester.getRect(first).top, tester.getRect(line).bottom);

        await tapKey(tester, 'list-filter');
        expect(find.byKey(const ValueKey('filter-sheet')), findsOneWidget);
        expect(find.byType(FilterBar), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('sort-title')));
        await settle(tester);
        expect(filters.sort, SongSort.title);
        expect(library.visible.first.title, 'Песня 0');
        await tester.tapAt(const Offset(200, 60));
        await settle(tester);
        expect(find.byKey(const ValueKey('filter-sheet')), findsNothing);
        expect(
          find.descendant(of: line, matching: find.text('6 songs · Title')),
          findsOneWidget,
        );

        await tapKey(tester, 'list-shuffle');
        expect(playback.shuffle, isTrue);
        expect(playback.player.current, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('B7: a song menu is a bottom sheet; Stacks open a second one', (
      tester,
    ) async {
      await pumpScreen(tester);
      final first = library.visible.first;
      await tapKey(tester, 'row-more-${first.id}');
      final sheet = find.byKey(const ValueKey('menu-sheet'));
      expect(sheet, findsOneWidget);
      expect(find.byType(PopupMenuItem<Object>), findsNothing);
      final head = find.byKey(const ValueKey('menu-sheet-song'));
      expect(
        find.descendant(of: head, matching: find.text(first.title)),
        findsOneWidget,
      );
      // The sheet sits on the bottom edge, its rows 56 dp.
      final screen = tester.getSize(find.byType(Scaffold).first);
      expect(
        tester.getRect(find.byType(BottomSheet)).bottom,
        closeTo(screen.height, 1),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('menu-play-next'))).height,
        56,
      );
      expect(find.byKey(const ValueKey('new-stack')), findsNothing);
      await tapKey(tester, 'menu-stack');
      expect(find.byKey(const ValueKey('new-stack')), findsOneWidget);
      expect(find.byKey(const ValueKey('menu-play-next')), findsNothing);
      // Closing the second sheet leaves nothing open.
      await tester.tapAt(const Offset(200, 80));
      await settle(tester);
      expect(find.byType(BottomSheet), findsNothing);

      // A choice in the sheet does what the PC's menu does.
      await tapKey(tester, 'row-more-${first.id}');
      await tapKey(tester, 'menu-favorite');
      expect(collections.isFavorite(first.id), isTrue);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('C1: the song menu sheet has an icon on each row and Remove '
        'from library in the error colour; other menus stay text only', (
      tester,
    ) async {
      final theme = buildPhoneTheme(dark: true);
      Future<void> pumpSheet(List<PopupMenuEntry<String>> items) =>
          tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(body: MenuSheet<String>(items: items)),
            ),
          );
      await pumpSheet(const [
        PopupMenuItem(
          key: ValueKey('menu-play-next'),
          value: 'a',
          child: Text('Play next'),
        ),
        PopupMenuItem(
          key: ValueKey('menu-something-new'),
          value: 'b',
          child: Text('Something new'),
        ),
        PopupMenuItem(
          key: ValueKey('menu-add-to-7'),
          value: 'c',
          child: Text('Add to VK on VK'),
        ),
        PopupMenuItem(
          key: ValueKey('menu-remove-from-library'),
          value: 'd',
          child: Text('Remove from library'),
        ),
      ]);
      Finder iconIn(String key) => find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(Icon),
      );
      expect(iconIn('menu-play-next'), findsOneWidget);
      expect(iconIn('menu-add-to-7'), findsOneWidget);
      expect(iconIn('menu-remove-from-library'), findsOneWidget);
      // A row the table does not know keeps the room, so the text lines up.
      expect(iconIn('menu-something-new'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Something new')).dx,
        tester.getTopLeft(find.text('Play next')).dx,
      );
      final remove = tester.widget<Text>(find.text('Remove from library'));
      final style = DefaultTextStyle.of(
        tester.element(find.text('Remove from library')),
      ).style.merge(remove.style);
      expect(style.color, theme.colorScheme.error);

      // A menu with no known row (the Stack choice) has no icons at all.
      await pumpSheet(const [
        PopupMenuItem(
          key: ValueKey('new-stack'),
          value: 'a',
          child: Text('New'),
        ),
      ]);
      expect(iconIn('new-stack'), findsNothing);
      // Its text starts at the row's 24 dp padding, no room kept.
      expect(tester.getTopLeft(find.text('New')).dx, 24);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B8: a place has its name in the app bar and its count '
        'line under it', (tester) async {
      await pumpScreen(tester);
      final stack = collections.createStack('Вечер');
      for (final track in library.visible.take(3)) {
        collections.addToStack(stack, track);
      }
      library.goTo(LibraryView(ViewKind.stack, stackId: stack));
      await settle(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('Вечер'),
        ),
        findsOneWidget,
      );
      final line = find.byKey(const ValueKey('phone-list-line'));
      expect(
        find.descendant(of: line, matching: find.text('3 songs')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: line,
          matching: find.byKey(const ValueKey('list-shuffle')),
        ),
        findsOneWidget,
      );
      // The name is said once: in the bar, not again in a heading.
      expect(find.text('Вечер'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B8: a place opened from the search results has Back and '
        'its name, not the search bar', (tester) async {
      await pumpScreen(tester);
      await tapKey(tester, 'phone-open-search');
      await tester.enterText(
        find.byKey(const ValueKey('phone-search')),
        'Песня',
      );
      await settle(tester);
      final stack = collections.createStack('Ночь');
      library.goTo(LibraryView(ViewKind.stack, stackId: stack));
      await settle(tester);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('Ночь'),
        ),
        findsOneWidget,
      );
      // Back goes back to the search, its text kept.
      await tapKey(tester, 'phone-back');
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(library.searchText.text, 'Песня');
    });

    testWidgets('B8: Lyrics has Choose in the app bar; Edit, Timing and '
        'Lines / Words behind the overflow dots', (tester) async {
      final lyrics = LyricsController(
        load: (source, ref) => (
          lyrics: source == 'lrclib'
              ? Lyrics(
                  source: 'lrclib',
                  lines: [
                    LyricLine(
                      'Первая строка',
                      startMs: 1000,
                      endMs: 3000,
                      words: const [WordTime(1000, 2000), WordTime(2000, 3000)],
                    ),
                    const LyricLine('Вторая строка', startMs: 4000),
                  ],
                )
              : null,
          md5: null,
          fetchedAtMs: 0,
          meta: null,
        ),
        save: (source, ref, lyrics, {md5, meta}) {},
        routeOf: (track) =>
            (key: track.sourceKey!, accessKey: null, call: null),
        sources: [_KeptOnly()],
      );
      final playback = await pumpScreen(tester, lyrics: lyrics);
      await playback.playFrom(library.visible, 0);
      lyrics.show(library.visible.first);
      library.toggleLyrics();
      await settle(tester);
      expect(library.view.kind, ViewKind.lyrics);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('Lyrics'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('lyrics-choose')), findsOneWidget);
      // Nothing else of the PC's heading on the line: it is behind the dots.
      expect(find.byKey(const ValueKey('lyrics-earlier')), findsNothing);
      expect(find.byKey(const ValueKey('lyrics-edit')), findsNothing);
      await tapKey(tester, 'phone-overflow');
      expect(find.byKey(const ValueKey('lyrics-edit')), findsOneWidget);
      expect(find.byKey(const ValueKey('lyrics-follow')), findsOneWidget);
      await tapKey(tester, 'lyrics-timing');
      expect(find.byKey(const ValueKey('lyrics-timing-sheet')), findsOneWidget);
      await tapKey(tester, 'lyrics-later');
      expect(lyrics.shownOffset, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('B9: search shows chips, the artists that match and your '
        'songs under their headings', (tester) async {
      final artists = LibraryArtists(
        library: library,
        credits: store.songArtistCredits,
        outside: OutsideSongs(libraryCopyOfSong: (_) => null),
        accounts: () => const [],
        apiOfSource: (_) => null,
      );
      addTearDown(artists.dispose);
      await pumpScreen(tester, artists: artists);
      await tapKey(tester, 'phone-open-search');
      expect(find.byKey(const ValueKey('search-scopes')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('search-scope-everywhere')),
        findsOneWidget,
      );
      // No VK chip without VK search.
      expect(find.byKey(const ValueKey('search-scope-vk')), findsNothing);
      expect(find.byKey(const ValueKey('phone-list-line')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('phone-search')),
        'Артист 3',
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('search-artists')), findsOneWidget);
      expect(find.byKey(const ValueKey('own-header')), findsOneWidget);
      final song = library.visible.single;
      expect(find.byKey(ValueKey('song-${song.id}')), findsOneWidget);
      // Scrolling to the song counts the headings and the artist above it.
      expect(library.rowOffset!(0), 40 + 64 + 40);
      // Your library alone keeps both.
      await tapKey(tester, 'search-scope-library');
      expect(find.byKey(const ValueKey('search-artists')), findsOneWidget);
      // An artist opens their page, with Back and not the search bar.
      final artist = find.byWidgetPredicate(
        (widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'search-artist-',
            ),
      );
      expect(artist, findsOneWidget);
      await tester.tap(artist);
      await settle(tester);
      expect(library.view.kind, ViewKind.artist);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      await tapKey(tester, 'phone-back');
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B11: History lists plays under day headings with their '
        'times; a play that did not count says skipped', (tester) async {
      final songs = library.visible;
      final today = DateTime.now();
      final earlier = DateTime(today.year, today.month, today.day, 0, 30);
      final yesterday = DateTime(
        today.year,
        today.month,
        today.day - 1,
        22,
        15,
      );
      void listen(Track track, DateTime at, int heardMs) {
        final play = store.beginPlay(
          track.id,
          start: PlayStart.chosen,
          shuffle: false,
          atMs: at.millisecondsSinceEpoch,
        );
        store.updatePlay(
          play,
          listenedMs: heardMs,
          ended: heardMs > 60000 ? PlayEnd.finished : PlayEnd.skipped,
        );
      }

      listen(songs[0], earlier, 200000);
      listen(songs[1], yesterday, 10000); // too short to count
      await pumpScreen(tester);
      library.goTo(const LibraryView(ViewKind.history));
      await settle(tester);
      String day(DateTime at) =>
          '${at.year}-${at.month.toString().padLeft(2, '0')}-'
          '${at.day.toString().padLeft(2, '0')}';
      expect(
        find.byKey(ValueKey('history-day-${day(earlier)}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey('history-day-${day(yesterday)}')),
        findsOneWidget,
      );
      expect(find.text('Today'), findsOneWidget);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.text('00:30'), findsOneWidget);
      expect(find.text('22:15'), findsOneWidget);
      expect(find.text(' · skipped'), findsOneWidget);
      // No count and Shuffle line over the plays.
      expect(find.byKey(const ValueKey('phone-list-line')), findsNothing);
      // Yesterday's heading and row sit below today's heading and row.
      expect(library.rowOffset!(0), 40);
      expect(library.rowOffset!(1), 40 + 64 + 40);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B12: Stats is tonal cards: the time heard, plays, songs, '
        'artists and days; See all opens the full lists, Back returns', (
      tester,
    ) async {
      final now = DateTime(2026, 12, 10, 14);
      final songs = library.visible;
      void listen(Track track, DateTime at, int heardMs) {
        final play = store.beginPlay(
          track.id,
          start: PlayStart.chosen,
          shuffle: false,
          atMs: at.millisecondsSinceEpoch,
        );
        store.updatePlay(play, listenedMs: heardMs, ended: PlayEnd.finished);
      }

      // December: song 0 three times on two days, song 1 once on a third
      // day; November (compared): one play.
      listen(songs[0], DateTime(2026, 12, 2, 9), 200000);
      listen(songs[0], DateTime(2026, 12, 2, 21), 200000);
      listen(songs[0], DateTime(2026, 12, 5, 9), 200000);
      listen(songs[1], DateTime(2026, 12, 8, 9), 700000);
      listen(songs[2], DateTime(2026, 11, 3, 9), 200000);
      final filters = SongFilters(
        store,
        readSetting: (_) => null,
        writeSetting: (_, _) {},
        clock: () => now,
      );
      library = LibraryController(
        store.loadAll(),
        collections: collections,
        filters: filters,
      );
      filters.setPeriod(const PlayPeriod.month());
      await pumpScreen(tester);
      await tapKey(tester, 'chip-stats');
      expect(library.view.kind, ViewKind.stats);
      String texts(String key) => find
          .descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.byType(Text),
            matchRoot: true,
          )
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .join(' ');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-period-line')),
          matching: find.text('December 2026'),
        ),
        findsOneWidget,
      );
      expect(texts('stats-tile-listened'), '22 min');
      // 1 - 10 November had 200 s against December's 1,300 s.
      expect(texts('stats-tile-plays'), startsWith('4 plays · +550% vs '));
      expect(texts('stats-tile-songs'), '2 songs');
      expect(texts('stats-tile-artists'), '2 artists');
      expect(texts('stats-tile-days'), '3 days you listened');
      // "Counting since" is said once, at the bottom, not in the card.
      expect(find.textContaining('Counting since'), findsOneWidget);
      expect(texts('stats-notes'), startsWith('Counting since 3 Nov 2026.'));
      // No outlined tiles: the cards are tones.
      final card = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const ValueKey('stats-summary')),
              matching: find.byType(Container),
            )
            .first,
      );
      final box = card.decoration! as BoxDecoration;
      expect(box.border, isNull);
      // The top songs, most played first, and See all.
      expect(texts('stats-row-0'), contains('Песня 0'));
      expect(texts('stats-row-0'), contains('3 plays'));
      expect(texts('stats-row-1'), contains('Песня 1'));
      await tapKey(tester, 'stats-see-all');
      expect(library.view.kind, ViewKind.statsTop);
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      expect(find.byKey(const ValueKey('stats-tabs')), findsOneWidget);
      expect(find.byKey(const ValueKey('history-switch')), findsNothing);
      // The order is in the app bar: Most time heard first puts song 1
      // (one play, 11 min 40 s) above song 0 (three plays, 10 min).
      expect(texts('stats-row-0'), contains('Песня 0'));
      await tapKey(tester, 'stats-sort');
      await tapKey(tester, 'stats-sort-listened');
      expect(filters.statsOrder, RankOrder.listened);
      expect(texts('stats-row-0'), contains('Песня 1'));
      expect(texts('stats-row-0'), endsWith('Песня 1 Артист 1 12 min 1 play'));
      await tapKey(tester, 'stats-tab-artists');
      expect(texts('stats-row-0'), contains('Артист 1'));
      await tapKey(tester, 'stats-tab-calendar');
      expect(find.byKey(const ValueKey('stats-row-0')), findsNothing);
      // Back returns to the cards.
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.stats);
      expect(find.byKey(const ValueKey('stats-summary')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B12: a period with no plays says so; the period sheet '
        'picks All time', (tester) async {
      final filters = SongFilters(
        store,
        readSetting: (_) => null,
        writeSetting: (_, _) {},
        clock: () => DateTime(2026, 12, 10, 14),
      );
      library = LibraryController(
        store.loadAll(),
        collections: collections,
        filters: filters,
      );
      filters.setPeriod(const PlayPeriod.month());
      await pumpScreen(tester);
      library.goTo(const LibraryView(ViewKind.stats));
      await settle(tester);
      expect(find.byKey(const ValueKey('stats-nothing')), findsOneWidget);
      expect(find.byKey(const ValueKey('stats-see-all')), findsNothing);
      await tapKey(tester, 'period-menu');
      await tapKey(tester, 'period-all');
      expect(filters.period.kind, PeriodKind.all);
      expect(find.byKey(const ValueKey('period-back')), findsNothing);
      expect(find.text('Nothing played yet.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('B13: Settings lists its groups; a group opens a page with '
        'switches at the end and choices in a dialog', (tester) async {
      await pumpScreen(tester);
      await tapKey(tester, 'phone-settings');
      expect(library.view.kind, ViewKind.settings);
      // Groups with where they stand; no Playback group.
      for (final group in ['look', 'lyrics']) {
        expect(
          find.byKey(ValueKey('settings-group-$group')),
          findsOneWidget,
          reason: group,
        );
      }
      expect(find.text('Playback'), findsNothing);
      expect(find.text('Dark · covers in lists · new layout'), findsOneWidget);
      expect(find.text('Follow the singing by word'), findsOneWidget);
      // No PC-style form on the list of groups.
      expect(find.byKey(const ValueKey('setting-covers')), findsNothing);
      await tapKey(tester, 'settings-group-look');
      expect(find.byKey(const ValueKey('settings-group-page-look')), findsOne);
      // The switch is at the row's end and the whole row flips it.
      final covers = find.byKey(const ValueKey('setting-covers'));
      final row = find.text('Song covers in lists');
      expect(
        tester.getCenter(covers).dx,
        greaterThan(tester.getCenter(row).dx + 150),
      );
      expect(settings.thumbnails, isTrue);
      await tester.tap(row);
      await settle(tester);
      expect(settings.thumbnails, isFalse);
      // A setting of a few choices shows the chosen one and opens a dialog.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('setting-choices-Theme')),
          matching: find.text('Dark'),
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'setting-choices-Theme');
      expect(find.byType(AlertDialog), findsOneWidget);
      await tapKey(tester, 'setting-theme-light');
      expect(settings.dark, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      // Back returns to the list of groups, which says so.
      await tapKey(tester, 'settings-group-back');
      expect(find.text('Light · no covers · new layout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Settings switches the layout both ways', (tester) async {
      await pumpScreen(tester);
      await tapKey(tester, 'phone-settings');
      await tapKey(tester, 'settings-group-look');
      await tapKey(tester, 'setting-choices-Phone layout');
      await tapKey(tester, 'setting-phone-layout-classic');
      expect(settings.phoneStyle, PhoneStyle.classic);
      // Back from the group's page shows Classic's Settings.
      expect(await pressBack(tester), isTrue);
      expect(find.byKey(const ValueKey('tab-library')), findsOneWidget);
      expect(library.view.kind, ViewKind.settings);
      final again = find.byKey(const ValueKey('setting-phone-layout-new'));
      await tester.scrollUntilVisible(
        again,
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('settings-page')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(again);
      await settle(tester);
      expect(settings.phoneStyle, PhoneStyle.material);
      expect(find.byKey(const ValueKey('tab-library')), findsNothing);
      expect(find.byKey(const ValueKey('settings-group-look')), findsOne);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the PC ignores the phone layout', (tester) async {
      await pumpScreen(tester, platform: AppPlatform.windows);
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-title')), findsNothing);
      expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    });
  });
}

/// The gesture bar's height, in logical pixels.
const _gestureBar = 16.0;

/// LRCLIB with nothing new to say: the tests use the lines kept before.
class _KeptOnly implements OutsideLyricsSource {
  @override
  String get id => 'lrclib';

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}
