// Widget tests for the phone's layout (plan 14 C1, plan 17): the places as
// scrolling top tabs (For you, Songs, Favorites, Stacks, Downloads, History,
// Stats), with Search and the Settings gear at the end of the tab row; the
// mini player bar at the bottom that opens into the full player with Up
// next, Lyrics and Similar; the system Back button going back like Alt+Left;
// and the Windows-only parts absent. The look of each part (plan 17 B3-B14)
// is tested in phone_material_test.dart; this file keeps the phone sizes,
// the navigation between places and what the phone leaves out.
//
// The screen is LibraryScreen given Android's PlatformFeatures, as main.dart
// gives it on Android, at phone sizes in portrait and landscape.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/play_queue.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/lyrics_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sidebar.dart';
import 'package:ownsemble/ui/theme.dart';

import 'phone_support.dart';

/// A phone size: the logical size and the pixel ratio of a real phone, with
/// its status bar on top and the gesture bar below.
class _Phone {
  const _Phone(this.name, this.width, this.height, this.ratio);

  final String name;
  final double width;
  final double height;
  final double ratio;

  bool get landscape => width > height;

  @override
  String toString() => name;
}

/// Small and large phones, each upright and turned on its side.
const _phones = [
  _Phone('small portrait', 360, 640, 2),
  _Phone('large portrait', 412, 915, 2.625),
  _Phone('small landscape', 640, 360, 2),
  _Phone('large landscape', 915, 412, 2.625),
];

const _portrait = _Phone('portrait', 412, 915, 2.625);

/// The status bar's and the gesture bar's height, in logical pixels.
const _statusBar = 24.0;
const _gestureBar = 16.0;

/// A song name long enough to need cutting on every phone.
const _longTitle =
    'Всё, что я никогда не говорил тебе о том лете, когда мы были молоды';

void main() {
  late Directory dir;
  late LibraryStore store;
  late CollectionsController collections;
  late LibraryController library;
  late ShellSettings settings;
  late List<int> ids;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('phone_layout_');
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    ids = store.upsertAll(vk, [
      for (var i = 0; i < 6; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: i == 0 ? 'Оркестр с очень длинным названием' : 'Артист $i',
          title: i == 0 ? _longTitle : 'Песня $i',
          album: i.isEven ? 'Альбом' : null,
          durationSec: 200,
          addedAt: 100 - i,
        ),
    ]);
    collections = CollectionsController(store);
    library = LibraryController(store.loadAll(), collections: collections);
    settings = ShellSettings.inMemory();
  });
  tearDown(() {
    store.close();
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // A file still open on Windows; the temp folder is cleared later.
    }
  });

  /// Lets taps and openings finish. Not pumpAndSettle: the playing song's
  /// mark moves as long as it plays, so nothing ever settles.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// Pumps the screen as main.dart builds it on Android: Android's features
  /// and none of the parts Android lacks (Hear the words, Fit, karaoke,
  /// readable files, Backup, Start with Windows).
  Future<PhonePlayer> pumpPhone(
    WidgetTester tester, {
    _Phone phone = _portrait,
    bool playing = true,
    LyricsController? lyrics,
  }) async {
    tester.view.devicePixelRatio = phone.ratio;
    tester.view.physicalSize = Size(
      phone.width * phone.ratio,
      phone.height * phone.ratio,
    );
    tester.view.padding = FakeViewPadding(
      top: _statusBar * phone.ratio,
      bottom: _gestureBar * phone.ratio,
    );
    addTearDown(tester.view.reset);
    final player = PhonePlayer(
      storage: AudioStorage(dataDir: dir.path, store: store),
    );
    final playback = PlaybackController(player: player, plays: collections);
    await tester.pumpWidget(
      CoverScope(
        store: SilentCovers(),
        child: ListenableBuilder(
          listenable: settings,
          builder: (context, _) => MaterialApp(
            theme: buildTheme(settings.dark ? OwnColors.dark : OwnColors.light),
            home: LibraryScreen(
              key: ValueKey(phone),
              library: library,
              playback: playback,
              collections: collections,
              lyrics: lyrics,
              settings: settings,
              features: PlatformFeatures.of(AppPlatform.android),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    if (playing) {
      await playback.playFrom(library.visible, 0);
      await tester.pump();
    }
    return player;
  }

  /// Presses the system Back button; true when the app used it, false when
  /// it was left to Android (which then puts the app away).
  Future<bool> pressBack(WidgetTester tester) async {
    final used = await tester.binding.handlePopRoute();
    await settle(tester);
    return used;
  }

  /// Taps the widget with [key] and lets it finish; it is scrolled into
  /// sight first, as a top tab may be past the edge of its row.
  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await settle(tester);
    await tester.tap(target);
    await settle(tester);
  }

  /// Taps the top tab keyed `chip-<name>`.
  Future<void> tapChip(WidgetTester tester, String name) =>
      tapKey(tester, 'chip-$name');

  group('top tabs', () {
    testWidgets('the top tabs below the status bar, no sidebar and no '
        'desktop buttons, on every phone size', (tester) async {
      for (final phone in _phones) {
        await pumpPhone(tester, phone: phone);
        final tabs = find.byKey(const ValueKey('phone-tabs'));
        expect(tabs, findsOneWidget, reason: '$phone');
        for (final (name, label) in const [
          ('forYou', 'For you'),
          ('songs', 'Songs'),
          ('history', 'History'),
        ]) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('chip-$name')),
              matching: find.text(label),
            ),
            findsOneWidget,
            reason: '$phone: $label',
          );
        }
        // The tab row and its Search and Settings start below the status
        // bar; no bar of tabs at the bottom.
        for (final key in const [
          'phone-tabs',
          'phone-open-search',
          'phone-settings',
        ]) {
          final rect = tester.getRect(find.byKey(ValueKey(key)));
          expect(
            rect.top,
            greaterThanOrEqualTo(_statusBar),
            reason: '$phone: $key',
          );
          expect(rect.right, lessThanOrEqualTo(phone.width), reason: '$phone');
        }
        expect(find.byType(NavigationBar), findsNothing, reason: '$phone');
        // None of the desktop's chrome.
        expect(find.byType(Sidebar), findsNothing, reason: '$phone');
        for (final key in const [
          'toggle-thumbnails',
          'keyboard-help',
          'toggle-theme',
        ]) {
          expect(find.byKey(ValueKey(key)), findsNothing, reason: '$phone');
        }
        expect(tester.takeException(), isNull, reason: '$phone');
      }
    });

    testWidgets('a tap on a song plays it: one tap, no double click', (
      tester,
    ) async {
      final player = await pumpPhone(tester, playing: false);
      await tester.tap(find.text('Песня 2'));
      await tester.pump();
      expect(player.played, [ids[2]]);
    });

    testWidgets('the library\'s pages are tabs; a tab opens its page', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      for (final (key, label) in const [
        ('songs', 'Songs'),
        ('favorites', 'Favorites'),
        ('stacks', 'Stacks'),
        ('downloads', 'Downloads'),
      ]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('chip-$key')),
            matching: find.text(label),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      // Artists and Playlists come with their parts; none here.
      expect(find.byKey(const ValueKey('chip-artists')), findsNothing);
      expect(find.byKey(const ValueKey('chip-playlists')), findsNothing);

      await tapChip(tester, 'favorites');
      expect(library.view.kind, ViewKind.favorites);
      await tapChip(tester, 'downloads');
      expect(library.view.kind, ViewKind.downloads);
      await tapChip(tester, 'songs');
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('the Stacks tab lists the Stacks; one opens as a list', (
      tester,
    ) async {
      final id = collections.createStack('Вечер');
      collections.addToStack(id, library.all[3]);
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'stacks');
      expect(find.text('Вечер'), findsOneWidget);
      await tester.tap(find.text('Вечер'));
      await settle(tester);
      expect(library.view.kind, ViewKind.stack);
      expect(library.view.stackId, id);
      expect(find.text('Песня 3'), findsOneWidget);
    });

    testWidgets('Search opens a focused box that finds the songs typed', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      await tapKey(tester, 'phone-open-search');
      final box = find.byKey(const ValueKey('phone-search'));
      expect(box, findsOneWidget);
      final field = tester.widget<EditableText>(
        find.descendant(of: box, matching: find.byType(EditableText)),
      );
      expect(field.focusNode.hasFocus, isTrue);

      await tester.enterText(box, 'песня 3');
      await settle(tester);
      expect(find.text('Песня 3'), findsOneWidget);
      expect(find.text('Песня 1'), findsNothing);
    });
  });

  group('mini player', () {
    testWidgets('no bar before a song plays', (tester) async {
      await pumpPhone(tester, playing: false);
      expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    });

    testWidgets('the bar sits at the bottom, just above the gesture bar, with '
        'the song, Pause and Next, a long name cut, on every phone size', (
      tester,
    ) async {
      for (final phone in _phones) {
        await pumpPhone(tester, phone: phone);
        final mini = find.byKey(const ValueKey('mini-player'));
        expect(mini, findsOneWidget, reason: '$phone');
        final bar = tester.getRect(mini);
        expect(
          bar.bottom,
          closeTo(phone.height - _gestureBar, 0.5),
          reason: '$phone',
        );
        expect(bar.width, closeTo(phone.width, 0.5), reason: '$phone');
        expect(
          find.descendant(of: mini, matching: find.text(_longTitle)),
          findsOneWidget,
          reason: '$phone',
        );
        expect(
          find.descendant(
            of: mini,
            matching: find.text('Оркестр с очень длинным названием'),
          ),
          findsOneWidget,
          reason: '$phone',
        );
        expect(
          find.byKey(const ValueKey('mini-play-pause')),
          findsOneWidget,
          reason: '$phone',
        );
        expect(
          find.byKey(const ValueKey('mini-next')),
          findsOneWidget,
          reason: '$phone',
        );
        // The buttons stay inside the screen, beside the cut name.
        final next = tester.getRect(find.byKey(const ValueKey('mini-next')));
        expect(next.right, lessThanOrEqualTo(phone.width), reason: '$phone');
        expect(tester.takeException(), isNull, reason: '$phone');
      }
    });

    testWidgets('Pause and Next work from the bar', (tester) async {
      final player = await pumpPhone(tester);
      await tester.tap(find.byKey(const ValueKey('mini-play-pause')));
      await tester.pump();
      expect(player.pauseToggles, 1);
      await tester.tap(find.byKey(const ValueKey('mini-next')));
      await tester.pump();
      expect(player.played, [ids[0], ids[1]]);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('mini-player')),
          matching: find.text('Песня 1'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the bar stays on every tab, on Search and on Settings', (
      tester,
    ) async {
      await pumpPhone(tester);
      final mini = find.byKey(const ValueKey('mini-player'));
      for (final name in const [
        'forYou',
        'favorites',
        'stacks',
        'downloads',
        'history',
        'stats',
        'songs',
      ]) {
        await tapChip(tester, name);
        expect(mini, findsOneWidget, reason: name);
      }
      await tapKey(tester, 'phone-open-search');
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(mini, findsOneWidget, reason: 'Search');
      await pressBack(tester);
      await tapKey(tester, 'phone-settings');
      expect(library.view.kind, ViewKind.settings);
      expect(mini, findsOneWidget, reason: 'Settings');
      expect(tester.takeException(), isNull);
    });
  });

  group('full player', () {
    Future<void> openPlayer(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
    }

    testWidgets('a tap on the bar opens the full player over the tabs; the '
        'arrow closes it', (tester) async {
      await pumpPhone(tester);
      await openPlayer(tester);
      final full = find.byKey(const ValueKey('full-player'));
      expect(full, findsOneWidget);
      expect(
        find.descendant(of: full, matching: find.text(_longTitle)),
        findsOneWidget,
      );
      for (final key in const [
        'full-play-pause',
        'full-next',
        'full-previous',
        'full-shuffle',
        'full-repeat',
        'full-seek',
        'full-up-next',
        'full-lyrics',
        'full-similar',
      ]) {
        expect(
          find.descendant(of: full, matching: find.byKey(ValueKey(key))),
          findsOneWidget,
          reason: key,
        );
      }
      expect(find.text('Up next'), findsOneWidget);
      expect(find.text('Lyrics'), findsOneWidget);
      expect(find.text('Similar'), findsOneWidget);
      // The full player covers the tabs and the bar.
      expect(
        find.byKey(const ValueKey('phone-tabs')).hitTestable(),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('mini-player')).hitTestable(),
        findsNothing,
      );

      final close = find.byKey(const ValueKey('full-player-close'));
      expect(tester.widget<IconButton>(close).tooltip, 'Close the player');
      await tester.tap(close);
      await settle(tester);
      expect(find.byKey(const ValueKey('full-player')), findsNothing);
      expect(find.byKey(const ValueKey('phone-tabs')).hitTestable(), findsOne);
    });

    testWidgets('the full player fits every phone size, a long name cut', (
      tester,
    ) async {
      for (final phone in _phones) {
        await pumpPhone(tester, phone: phone);
        await openPlayer(tester);
        final full = tester.getRect(find.byKey(const ValueKey('full-player')));
        expect(full.width, closeTo(phone.width, 0.5), reason: '$phone');
        expect(full.height, closeTo(phone.height, 0.5), reason: '$phone');
        for (final key in const [
          'full-play-pause',
          'full-up-next',
          'full-lyrics',
          'full-similar',
          'full-player-close',
        ]) {
          final rect = tester.getRect(find.byKey(ValueKey(key)));
          expect(
            rect.top,
            greaterThanOrEqualTo(_statusBar),
            reason: '$phone: $key',
          );
          expect(
            rect.bottom,
            lessThanOrEqualTo(phone.height - _gestureBar),
            reason: '$phone: $key',
          );
          expect(rect.right, lessThanOrEqualTo(phone.width), reason: '$phone');
        }
        if (phone.landscape) {
          // On its side the cover stands beside the controls, not above.
          final cover = tester.getRect(
            find.byKey(const ValueKey('full-cover')),
          );
          final play = tester.getRect(
            find.byKey(const ValueKey('full-play-pause')),
          );
          expect(cover.right, lessThanOrEqualTo(play.left), reason: '$phone');
        }
        expect(tester.takeException(), isNull, reason: '$phone');
      }
    });

    testWidgets('Play/Pause and Next in the full player', (tester) async {
      final player = await pumpPhone(tester);
      await openPlayer(tester);
      await tester.tap(find.byKey(const ValueKey('full-play-pause')));
      await tester.pump();
      expect(player.pauseToggles, 1);
      await tester.tap(find.byKey(const ValueKey('full-next')));
      await settle(tester);
      expect(player.played, [ids[0], ids[1]]);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('full-player')),
          matching: find.text('Песня 1'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Up next lists the queued songs', (tester) async {
      await pumpPhone(tester);
      final playback = tester
          .widget<LibraryScreen>(find.byType(LibraryScreen))
          .playback;
      await playback.addToQueue(library.all[4]);
      await tester.pump();
      await openPlayer(tester);
      await tester.tap(find.byKey(const ValueKey('full-up-next')));
      await settle(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('queued-0')),
          matching: find.text('Песня 4'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Lyrics opens the words of the song playing; Back returns to '
        'the full player, Back again closes it', (tester) async {
      final lyrics = LyricsController(
        load: (source, ref) => null,
        save: (source, ref, lyrics, {md5, meta}) {},
        routeOf: lyricsRouteBySource((sourceId) => null),
      );
      await pumpPhone(tester, lyrics: lyrics);
      await openPlayer(tester);
      await tester.tap(find.byKey(const ValueKey('full-lyrics')));
      await settle(tester);
      expect(find.byType(LyricsPage), findsOneWidget);
      expect(library.view.kind, ViewKind.lyrics);
      // No Fit and no Hear the words on the phone.
      expect(find.textContaining('Hear the words'), findsNothing);
      expect(find.textContaining('Fit to this recording'), findsNothing);

      expect(await pressBack(tester), isTrue);
      expect(find.byType(LyricsPage), findsNothing);
      expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
      expect(await pressBack(tester), isTrue);
      expect(find.byKey(const ValueKey('full-player')), findsNothing);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('Similar is there but off without For you', (tester) async {
      await pumpPhone(tester);
      await openPlayer(tester);
      final similar = tester.widget<TextButton>(
        find.descendant(
          of: find.byKey(const ValueKey('full-similar')),
          matching: find.byType(TextButton),
        ),
      );
      expect(similar.onPressed, isNull);
    });
  });

  group('system Back', () {
    testWidgets('goes back through places like Alt+Left: tab after tab', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'favorites');
      await tapChip(tester, 'history');
      expect(library.view.kind, ViewKind.history);

      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.favorites);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('Settings goes back to the tab it was opened from', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'favorites');
      await tapChip(tester, 'forYou');
      await tapKey(tester, 'phone-settings');
      expect(library.view.kind, ViewKind.settings);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.forYou);
      // Settings' own Back arrow does the same.
      await tapChip(tester, 'favorites');
      await tapKey(tester, 'phone-settings');
      await tapKey(tester, 'phone-back');
      expect(library.view.kind, ViewKind.favorites);
    });

    testWidgets('the full player closes first, the place stays', (
      tester,
    ) async {
      await pumpPhone(tester);
      await tapChip(tester, 'favorites');
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      expect(await pressBack(tester), isTrue);
      expect(find.byKey(const ValueKey('full-player')), findsNothing);
      expect(library.view.kind, ViewKind.favorites);
    });

    testWidgets('with nowhere to go back to, Android gets Back (the app goes '
        'to the background, the music keeps playing)', (tester) async {
      final player = await pumpPhone(tester);
      final calls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call.method);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // The app hands Back on itself, whether or not the route did.
      await pressBack(tester);
      expect(calls, contains('SystemNavigator.pop'));
      // Back does not pause.
      expect(player.pauseToggles, 0);
    });

    // Review findings (session 89), each failing before its fix.

    testWidgets('a search typed and started from For you: Back closes it, '
        'its text cleared, and goes back to For you, never to Songs', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'forYou');
      await tapKey(tester, 'phone-open-search');
      await tester.enterText(find.byKey(const ValueKey('phone-search')), 'п');
      await settle(tester);
      expect(await pressBack(tester), isTrue);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(library.searchText.text, isEmpty);
      expect(library.view.kind, ViewKind.forYou);
      expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
    });

    testWidgets('Back works after the place history changed without a '
        'rebuild', (tester) async {
      await pumpPhone(tester, playing: false);
      // Only canPop computed at the last build would know of none.
      await tapChip(tester, 'history');
      library.goTo(const LibraryView(ViewKind.favorites));
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.history);
    });

    testWidgets('Lyrics from the full player keeps the chooser open and '
        'Back from the chooser keeps the way back to the player', (
      tester,
    ) async {
      final lyrics = LyricsController(
        load: (source, ref) => null,
        save: (source, ref, lyrics, {md5, meta}) {},
        routeOf: lyricsRouteBySource((sourceId) => null),
      );
      await pumpPhone(tester, lyrics: lyrics);
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('full-lyrics')));
      await settle(tester);
      library.openLyricsChoices();
      await settle(tester);
      // Back from the chooser: Lyrics, then the player that opened them.
      await pressBack(tester);
      expect(library.view.kind, ViewKind.lyrics);
      await pressBack(tester);
      expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
      // Lyrics again with the chooser open: it stays open.
      await tester.tap(find.byKey(const ValueKey('full-lyrics')));
      await settle(tester);
      library.openLyricsChoices();
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('full-lyrics')));
      await settle(tester);
      expect(library.view.kind, ViewKind.lyricsChoices);
    });

    testWidgets('Playing from leaves the empty search box', (tester) async {
      await pumpPhone(tester, playing: false);
      final playback = tester
          .widget<LibraryScreen>(find.byType(LibraryScreen))
          .playback;
      await playback.playFrom(
        library.visible,
        1,
        from: const PlayedFrom(label: 'Все песни', key: 'songs'),
      );
      library.notePlayedFrom();
      await tapChip(tester, 'favorites');
      await tapKey(tester, 'phone-open-search');
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      await tester.tap(find.text('Все песни'));
      await settle(tester);
      expect(find.byKey(const ValueKey('full-player')), findsNothing);
      // The list's own tab shows, not the empty search box.
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('started again on Settings, Back goes to Songs', (
      tester,
    ) async {
      // As after a restart: the saved view, no place before it.
      library = LibraryController(
        store.loadAll(),
        collections: collections,
        readSetting: (key) =>
            key == LibraryController.viewSetting ? 'settings' : null,
      );
      expect(library.view.kind, ViewKind.settings);
      await pumpPhone(tester, playing: false);
      await tester.tap(find.byKey(const ValueKey('phone-back')));
      await settle(tester);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('Back ends picking songs first', (tester) async {
      await pumpPhone(tester, playing: false);
      library.picks.toggle(library.all[1]);
      await settle(tester);
      await pressBack(tester);
      expect(library.picks.active, isFalse);
      expect(library.view.kind, ViewKind.songs);
    });
  });

  group('parts the phone does not have', () {
    testWidgets('Settings: no Hear the words, Open folder, sidebar, player '
        'dock, Windows, readable files or Backup; a note says what is left '
        'out', (tester) async {
      await pumpPhone(tester, playing: false);
      await tapKey(tester, 'phone-settings');
      // Settings is a list of groups, each opening a page of its own: every
      // group is opened and scrolled through, so every row was built once.
      final seen = <String>{};
      void collect(Finder of) {
        for (final element
            in find
                .descendant(of: of, matching: find.byType(Text))
                .evaluate()) {
          final data = (element.widget as Text).data;
          if (data != null) seen.add(data);
        }
      }

      Future<void> scrollThrough(Finder list, void Function() each) async {
        each();
        for (var i = 0; i < 8; i++) {
          await tester.drag(list, const Offset(0, -300));
          await settle(tester);
          each();
        }
      }

      final groupList = find.byKey(const ValueKey('settings-page'));
      final groups = <String>[];
      await scrollThrough(groupList, () {
        collect(groupList);
        for (final element
            in find
                .descendant(
                  of: groupList,
                  matching: find.byWidgetPredicate((widget) {
                    final key = widget.key;
                    return key is ValueKey<String> &&
                        key.value.startsWith('settings-group-');
                  }),
                )
                .evaluate()) {
          final key = (element.widget.key! as ValueKey<String>).value;
          if (!groups.contains(key)) groups.add(key);
        }
      });
      expect(groups, isNotEmpty);
      for (final group in groups) {
        await tapKey(tester, group);
        final id = group.substring('settings-group-'.length);
        final page = find.byKey(ValueKey('settings-group-page-$id'));
        expect(page, findsOneWidget, reason: group);
        await scrollThrough(page, () => collect(page));
        await tapKey(tester, 'settings-group-back');
        expect(page, findsNothing, reason: group);
      }
      expect(seen, contains('Song covers in lists'));
      expect(seen, contains('Song cache'));
      for (final text in const [
        'Hear the words on',
        'Open folder',
        'Sidebar',
        'Player',
        'Windows',
        'The close button',
        'Start with Windows',
        'Readable song files',
        'Backup',
        'Back up now',
      ]) {
        expect(seen, isNot(contains(text)), reason: text);
      }
      expect(
        seen.any((t) => t.startsWith('Not on the phone in the first version')),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a song\'s menu has no Karaoke video, Hear the words or '
        'folder items', (tester) async {
      await pumpPhone(tester, playing: false);
      // Each row has its own menu button: a phone has no right click.
      await tester.tap(find.byKey(ValueKey('row-more-${ids[1]}')));
      await settle(tester);
      expect(find.textContaining('Karaoke'), findsNothing);
      expect(find.textContaining('Hear the words'), findsNothing);
      expect(find.textContaining('folder'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the Windows layout is unchanged: sidebar, no tabs', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryScreen(
            library: library,
            playback: PlaybackController(player: PhonePlayer()),
            settings: settings,
            features: PlatformFeatures.of(AppPlatform.windows),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-tabs')), findsNothing);
      expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    });
  });
}
