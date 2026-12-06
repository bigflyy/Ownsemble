// Widget tests for the phone layout (plan 14 C1), the layout the user chose
// on 2026-12-05 (docs/mockups/14-android, layout 1): bottom tabs For you,
// Library, Search and History; Settings behind a gear at the top of For you
// and Library; Library's chips; the mini player bar above the tabs that opens
// into the full player with Up next, Lyrics and Similar; the system Back
// button going back like Alt+Left; and the Windows-only parts absent.
//
// The screen is LibraryScreen given Android's PlatformFeatures, as main.dart
// gives it on Android, at phone sizes in portrait and landscape.

import 'dart:async';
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
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/cover_store.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/lyrics_page.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sidebar.dart';
import 'package:ownsemble/ui/theme.dart';

/// A player that takes songs without opening any audio, so the mini player
/// and the full player show a song as they do in the app. It never reports
/// sound: a playing song starts the controller's 5 s save timer, which would
/// outlive the test.
class _PhonePlayer extends PlayerService {
  _PhonePlayer({super.storage}) : super(muted: true, dataDir: '.');

  Track? _track;
  final _changes = StreamController<Track?>.broadcast();
  final played = <int>[];
  var pauseToggles = 0;

  @override
  bool get isReady => true;
  @override
  Track? get current => _track;
  @override
  bool get currentLoaded => _track != null;
  @override
  Stream<Duration> get positions => const Stream.empty();
  @override
  Duration get position => const Duration(seconds: 20);
  @override
  Duration get duration => const Duration(seconds: 200);
  @override
  Stream<Track?> get currentStream => _changes.stream;

  @override
  Future<PlayTiming> play(Track track, {Duration? from}) async {
    _track = track;
    played.add(track.id);
    _changes.add(track);
    return const PlayTiming(ok: true, cached: true, resolveMs: 0, toSoundMs: 1);
  }

  @override
  Future<void> playOrPause() async => pauseToggles++;

  @override
  Future<void> seekBy(Duration offset) async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool mute) async {}
}

/// A cover store with nothing stored that never answers: no network.
class _SilentCovers extends CoverStore {
  _SilentCovers() : super(dataDir: '.');

  @override
  String? storedPath(String url) => null;

  @override
  CoverRequest? fetch(String url, void Function(String? path) onDone) => null;
}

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
  Future<_PhonePlayer> pumpPhone(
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
    final player = _PhonePlayer(
      storage: AudioStorage(dataDir: dir.path, store: store),
    );
    final playback = PlaybackController(player: player, plays: collections);
    await tester.pumpWidget(
      CoverScope(
        store: _SilentCovers(),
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

  /// Taps a chip; the chips scroll sideways, so it is scrolled to first.
  Future<void> tapChip(WidgetTester tester, String name) async {
    final chip = find.byKey(ValueKey('chip-$name'));
    await tester.ensureVisible(chip);
    await settle(tester);
    await tester.tap(chip);
    await settle(tester);
  }

  Finder tab(String name) => find.byKey(ValueKey('tab-$name'));

  Future<void> tapTab(WidgetTester tester, String name) async {
    await tester.tap(tab(name));
    await settle(tester);
  }

  group('bottom tabs', () {
    testWidgets('four tabs at the bottom, no sidebar and no desktop buttons, '
        'on every phone size', (tester) async {
      for (final phone in _phones) {
        await pumpPhone(tester, phone: phone);
        expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
        for (final (name, label) in const [
          ('forYou', 'For you'),
          ('library', 'Library'),
          ('search', 'Search'),
          ('history', 'History'),
        ]) {
          expect(
            find.descendant(of: tab(name), matching: find.text(label)),
            findsOneWidget,
            reason: '$phone: $label',
          );
        }
        // The tabs sit at the bottom, above the gesture bar.
        final tabs = tester.getRect(find.byKey(const ValueKey('phone-tabs')));
        expect(tabs.bottom, closeTo(phone.height, 0.5), reason: '$phone');
        final label = tester.getRect(
          find.descendant(of: tab('library'), matching: find.text('Library')),
        );
        expect(
          label.bottom,
          lessThanOrEqualTo(phone.height - _gestureBar),
          reason: '$phone: a label under the gesture bar',
        );
        // The heading starts below the status bar.
        final title = tester.getRect(find.byKey(const ValueKey('phone-title')));
        expect(title.top, greaterThanOrEqualTo(_statusBar), reason: '$phone');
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

    testWidgets('the app starts on Library: Songs, with the heading Library', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      expect(library.view.kind, ViewKind.songs);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('Library'),
        ),
        findsOneWidget,
      );
      expect(find.text('Песня 1'), findsOneWidget);
      final bar = tester.widget<NavigationBar>(
        find.byKey(const ValueKey('phone-tabs')),
      );
      expect(bar.selectedIndex, 1);
    });

    testWidgets('a tap on a song plays it: one tap, no double click', (
      tester,
    ) async {
      final player = await pumpPhone(tester, playing: false);
      await tester.tap(find.text('Песня 2'));
      await tester.pump();
      expect(player.played, [ids[2]]);
    });

    testWidgets('Library has chips for its pages; a chip opens its page', (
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

    testWidgets('the Stacks chip lists the Stacks; one opens as a list', (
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

    testWidgets('History shows the songs played', (tester) async {
      await pumpPhone(tester);
      await tapTab(tester, 'history');
      expect(library.view.kind, ViewKind.history);
      final bar = tester.widget<NavigationBar>(
        find.byKey(const ValueKey('phone-tabs')),
      );
      expect(bar.selectedIndex, 3);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('phone-title')),
          matching: find.text('History'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('Search opens a focused box over the songs; Library shows all '
        'songs again; Back brings the search back', (tester) async {
      await pumpPhone(tester, playing: false);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      await tapTab(tester, 'search');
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

      await tapTab(tester, 'library');
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(library.searchText.text, isEmpty);
      expect(find.text('Песня 1'), findsOneWidget);

      expect(await pressBack(tester), isTrue);
      final bar = tester.widget<NavigationBar>(
        find.byKey(const ValueKey('phone-tabs')),
      );
      expect(bar.selectedIndex, 2);
      expect(library.searchText.text, 'песня 3');
      expect(find.text('Песня 1'), findsNothing);
    });

    testWidgets('the gear opens Settings from Library and For you only', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      final gear = find.byKey(const ValueKey('phone-settings'));
      expect(gear, findsOneWidget);
      expect(tester.widget<IconButton>(gear).tooltip, 'Settings');
      await tapTab(tester, 'search');
      expect(gear, findsNothing);
      await tapTab(tester, 'history');
      expect(gear, findsNothing);
      await tapTab(tester, 'library');
      await tester.tap(gear);
      await settle(tester);
      expect(library.view.kind, ViewKind.settings);
      expect(find.byType(SettingsPage), findsOneWidget);
      // Settings is no page of Library: none of its chips (emulator, c2).
      expect(find.byKey(const ValueKey('chip-songs')), findsNothing);
      // Settings has its own Back arrow at the top left.
      expect(find.byKey(const ValueKey('phone-back')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('phone-back')));
      await settle(tester);
      expect(library.view.kind, ViewKind.songs);
    });
  });

  group('mini player', () {
    testWidgets('no bar before a song plays', (tester) async {
      await pumpPhone(tester, playing: false);
      expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    });

    testWidgets('the bar sits just above the tabs with the song, Pause and '
        'Next, a long name cut, on every phone size', (tester) async {
      for (final phone in _phones) {
        await pumpPhone(tester, phone: phone);
        final mini = find.byKey(const ValueKey('mini-player'));
        expect(mini, findsOneWidget, reason: '$phone');
        final bar = tester.getRect(mini);
        final tabs = tester.getRect(find.byKey(const ValueKey('phone-tabs')));
        expect(bar.bottom, lessThanOrEqualTo(tabs.top + 0.5), reason: '$phone');
        expect(bar.bottom, greaterThan(tabs.top - 12), reason: '$phone');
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

    testWidgets('the bar stays on every tab and on Settings', (tester) async {
      await pumpPhone(tester);
      for (final name in const ['forYou', 'search', 'history', 'library']) {
        await tapTab(tester, name);
        expect(
          find.byKey(const ValueKey('mini-player')),
          findsOneWidget,
          reason: name,
        );
      }
      await tester.tap(find.byKey(const ValueKey('phone-settings')));
      await settle(tester);
      expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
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
    testWidgets('goes back through places like Alt+Left: a chip, then a tab', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'favorites');
      await tapTab(tester, 'history');
      expect(library.view.kind, ViewKind.history);

      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.favorites);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.songs);
    });

    testWidgets('History has History and Stats chips; Back from Stats goes '
        'to History', (tester) async {
      // The chosen mock-up has no place for Stats; it sits beside History,
      // where the listening is (assumption, plan 14 C1).
      await pumpPhone(tester, playing: false);
      await tapTab(tester, 'history');
      expect(find.byKey(const ValueKey('chip-history')), findsOneWidget);
      await tapChip(tester, 'stats');
      expect(library.view.kind, ViewKind.stats);
      final bar = tester.widget<NavigationBar>(
        find.byKey(const ValueKey('phone-tabs')),
      );
      expect(bar.selectedIndex, 3);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.history);
    });

    testWidgets('Settings goes back to the tab it was opened from', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapTab(tester, 'forYou');
      await tapTab(tester, 'library');
      await tester.tap(find.byKey(const ValueKey('phone-settings')));
      await settle(tester);
      expect(await pressBack(tester), isTrue);
      expect(library.view.kind, ViewKind.songs);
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

    testWidgets('a search typed goes back to the empty box, then to the '
        'list without it', (tester) async {
      await pumpPhone(tester, playing: false);
      await tapTab(tester, 'search');
      await tester.enterText(find.byKey(const ValueKey('phone-search')), 'п');
      await settle(tester);
      expect(await pressBack(tester), isTrue);
      expect(library.searchText.text, isEmpty);
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(await pressBack(tester), isTrue);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
      expect(library.view.kind, ViewKind.songs);
    });

    // Review findings (session 89), each failing before its fix.

    testWidgets('a search started from For you goes back through the empty '
        'box to For you, never to Library', (tester) async {
      await pumpPhone(tester, playing: false);
      await tapTab(tester, 'forYou');
      await tapTab(tester, 'search');
      await tester.enterText(find.byKey(const ValueKey('phone-search')), 'п');
      await settle(tester);
      await pressBack(tester);
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
      expect(find.byKey(const ValueKey('chip-songs')), findsNothing);
      await pressBack(tester);
      expect(library.view.kind, ViewKind.forYou);
    });

    testWidgets('Back works after the place history changed without a '
        'rebuild', (tester) async {
      await pumpPhone(tester, playing: false);
      // Only canPop computed at the last build would know of none.
      await tapTab(tester, 'history');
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

    testWidgets('Playing from leaves the empty Search tab', (tester) async {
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
      await tapTab(tester, 'search');
      await tester.tap(find.byKey(const ValueKey('mini-player')));
      await settle(tester);
      await tester.tap(find.text('Все песни'));
      await settle(tester);
      expect(find.byKey(const ValueKey('full-player')), findsNothing);
      final bar = tester.widget<NavigationBar>(
        find.byKey(const ValueKey('phone-tabs')),
      );
      expect(bar.selectedIndex, 1);
      expect(find.byKey(const ValueKey('phone-search')), findsNothing);
    });

    testWidgets('the Search tab opens the box from a place opened while '
        'searching', (tester) async {
      await pumpPhone(tester, playing: false);
      await tapTab(tester, 'search');
      // A song's versions, as its menu opens them from the results.
      library.goTo(LibraryView(ViewKind.versions, versionsOf: ids[1]));
      await settle(tester);
      expect(
        tester
            .widget<NavigationBar>(find.byKey(const ValueKey('phone-tabs')))
            .selectedIndex,
        2,
      );
      await tapTab(tester, 'search');
      expect(library.view.kind, ViewKind.songs);
      expect(find.byKey(const ValueKey('phone-search')), findsOneWidget);
    });

    testWidgets('started again on Settings, Back goes to Library', (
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

    testWidgets('Library comes back to the page its gear was tapped on', (
      tester,
    ) async {
      await pumpPhone(tester, playing: false);
      await tapChip(tester, 'favorites');
      await tester.tap(find.byKey(const ValueKey('phone-settings')));
      await settle(tester);
      await tapTab(tester, 'library');
      expect(library.view.kind, ViewKind.favorites);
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
      await tester.tap(find.byKey(const ValueKey('phone-settings')));
      await settle(tester);
      final page = find.byType(SettingsPage);
      // Scroll through the whole page so every row was built once.
      final seen = <String>{};
      void collect() {
        for (final element
            in find
                .descendant(of: page, matching: find.byType(Text))
                .evaluate()) {
          final data = (element.widget as Text).data;
          if (data != null) seen.add(data);
        }
      }

      collect();
      for (var i = 0; i < 20; i++) {
        await tester.drag(page, const Offset(0, -300));
        await settle(tester);
        collect();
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
            playback: PlaybackController(player: _PhonePlayer()),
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
