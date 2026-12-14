import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/offline_mode.dart';
import 'package:ownsemble/ui/artists.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/outside_songs.dart';

/// Offline mode (plan 20): while it is on, only songs whose audio is stored
/// are shown.
void main() {
  late Directory dir;
  late LibraryStore store;
  late AudioStorage storage;
  late List<Track> songs; // songs[i] is "Song i"
  final settings = <String, String?>{};

  setUp(() {
    dir = Directory.systemTemp.createTempSync('offline_mode_test');
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final ids = store.upsertAll(vk, [
      for (var i = 0; i < 5; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Исполнитель $i',
          title: 'Song $i',
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    // Song 1 is downloaded, Song 3 cached; the others stream.
    store.saveAudioFile(ids[1], 'audio/1.mp3', 1, pinned: true);
    store.saveAudioFile(ids[3], 'audio/3.mp3', 1, pinned: false);
    final all = store.loadAll();
    songs = [
      for (var i = 0; i < 5; i++) all.firstWhere((t) => t.title == 'Song $i'),
    ];
    storage = AudioStorage(dataDir: dir.path, store: store);
    settings.clear();
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  OfflineMode offlineMode() => OfflineMode(
    isStored: (track) => storage.stateOf(track).path != null,
    readSetting: (key) => settings[key],
    writeSetting: (key, value) => settings[key] = value,
  );

  List<String> titles(LibraryController library) =>
      [for (final track in library.visible) track.title]..sort();

  group('OfflineMode', () {
    test('by hand is saved and read back; no internet is not saved', () {
      final mode = offlineMode();
      expect(mode.on, isFalse);
      expect(mode.reason, isNull);
      mode.setByHand(true);
      expect(mode.on, isTrue);
      expect(mode.reason, OfflineReason.byHand);
      expect(offlineMode().byHand, isTrue);
      mode.setByHand(false);
      expect(offlineMode().byHand, isFalse);

      mode.setNoInternet(true);
      expect(mode.reason, OfflineReason.noInternet);
      expect(offlineMode().on, isFalse);
    });

    test('by hand wins over the connection coming back', () {
      final mode = offlineMode()
        ..setNoInternet(true)
        ..setByHand(true)
        ..setNoInternet(false);
      expect(mode.on, isTrue);
      expect(mode.reason, OfflineReason.byHand);
    });

    test('turning it off by hand also ends a lost connection', () {
      final mode = offlineMode()..setNoInternet(true);
      var calls = 0;
      mode.addListener(() => calls++);
      mode.setByHand(false);
      expect(mode.on, isFalse);
      expect(calls, 1);
      mode.setByHand(false);
      expect(calls, 1);
    });

    test('keeps every song while off, only stored ones while on', () {
      final mode = offlineMode();
      expect(songs.where(mode.keeps).length, 5);
      mode.setByHand(true);
      expect(
        [for (final t in songs.where(mode.keeps)) t.title],
        ['Song 1', 'Song 3'],
      );
    });
  });

  group('song lists', () {
    late OfflineMode mode;
    late CollectionsController collections;
    late LibraryController library;

    setUp(() {
      mode = offlineMode();
      collections = CollectionsController(store);
      library = LibraryController(
        store.loadAll(),
        storage: storage,
        collections: collections,
        offline: mode,
      );
    });
    tearDown(() => library.dispose());

    test('Songs shows only stored songs while on, all again when off', () {
      expect(titles(library), hasLength(5));
      var changes = 0;
      library.addListener(() => changes++);
      mode.setByHand(true);
      expect(titles(library), ['Song 1', 'Song 3']);
      expect(changes, greaterThan(0));
      mode.setByHand(false);
      expect(titles(library), hasLength(5));
    });

    test('search keeps to stored songs, Cyrillic too', () {
      mode.setByHand(true);
      library.searchText.text = 'Исполнитель';
      expect(titles(library), ['Song 1', 'Song 3']);
      library.searchText.text = 'Song 2';
      expect(titles(library), isEmpty);
    });

    test('Favorites keeps to stored songs', () {
      collections.setFavorite(songs[0], true);
      collections.setFavorite(songs[1], true);
      library.showView(const LibraryView(ViewKind.favorites));
      expect(titles(library), ['Song 0', 'Song 1']);
      mode.setNoInternet(true);
      expect(titles(library), ['Song 1']);
    });

    test('a song stored or dropped while on joins or leaves the list', () {
      mode.setByHand(true);
      final path = storage.relativePathFor(songs[2]);
      storage.fileAt(path)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      storage.recordStored(songs[2], path, 3, pinned: false);
      expect(titles(library), ['Song 1', 'Song 2', 'Song 3']);
      storage.removeStored(songs[2]);
      expect(titles(library), ['Song 1', 'Song 3']);
    });

    test('a library opened with it on by hand starts with stored songs', () {
      mode.setByHand(true);
      final again = LibraryController(
        store.loadAll(),
        storage: storage,
        offline: offlineMode(),
      );
      addTearDown(again.dispose);
      expect(titles(again), ['Song 1', 'Song 3']);
    });
  });

  test('Artists keeps to artists with songs that play offline', () {
    final mode = offlineMode();
    final library = LibraryController(
      store.loadAll(),
      storage: storage,
      offline: mode,
    );
    addTearDown(library.dispose);
    final artists = LibraryArtists(
      library: library,
      credits: store.songArtistCredits,
      outside: OutsideSongs(libraryCopyOfSong: (_) => null),
      accounts: () => const [],
      apiOfSource: (_) => null,
    );
    addTearDown(artists.dispose);
    List<String> names() =>
        [for (final artist in artists.shown('')) artist.name]..sort();
    expect(names(), hasLength(5));
    mode.setByHand(true);
    expect(names(), ['Исполнитель 1', 'Исполнитель 3']);
    final key = artists.index.artists
        .firstWhere((artist) => artist.name == 'Исполнитель 2')
        .key;
    expect(artists.shownArtistOf(key), isNull);
    // Stored songs change while it is on (review): the list follows.
    final path = storage.relativePathFor(songs[2]);
    storage.fileAt(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3]);
    storage.recordStored(songs[2], path, 3, pinned: true);
    storage.removeStored(songs[1]);
    expect(names(), ['Исполнитель 2', 'Исполнитель 3']);
    expect(artists.shownArtistOf(key), isNotNull);
    mode.setByHand(false);
    expect(names(), hasLength(5));
    expect(artists.shownArtistOf(key), isNotNull);
  });

  group('the switch, the bar and Ctrl+O', () {
    late OfflineMode mode;
    late LibraryController library;

    setUp(() {
      mode = offlineMode();
      library = LibraryController(
        store.loadAll(),
        storage: storage,
        offline: mode,
      );
    });

    Future<void> pumpScreen(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1100, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryScreen(
            library: library,
            playback: PlaybackController(
              player: PlayerService(
                muted: true,
                dataDir: dir.path,
                storage: storage,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> pressCtrlO(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    final bar = find.byKey(const ValueKey('offline-bar'));

    testWidgets('Ctrl+O turns it on with the bar; Turn off ends it', (
      tester,
    ) async {
      await pumpScreen(tester);
      expect(bar, findsNothing);
      expect(find.text('Song 2'), findsOneWidget);

      await pressCtrlO(tester);
      expect(mode.byHand, isTrue);
      expect(bar, findsOneWidget);
      expect(
        find.text('Offline mode: only songs that play without internet'),
        findsOneWidget,
      );
      expect(find.text('Song 2'), findsNothing);
      expect(find.text('Song 3'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('offline-bar-off')));
      await tester.pump();
      expect(mode.on, isFalse);
      expect(bar, findsNothing);
      expect(find.text('Song 2'), findsOneWidget);

      await pressCtrlO(tester);
      await pressCtrlO(tester);
      expect(mode.on, isFalse, reason: 'Ctrl+O again turns it off');
      expect(tester.takeException(), isNull);
    });

    testWidgets('no internet has its own bar text', (tester) async {
      await pumpScreen(tester);
      mode.setNoInternet(true);
      await tester.pump();
      expect(
        find.text('No internet: only songs that play without it'),
        findsOneWidget,
      );
    });

    testWidgets('a slow connection: the bar offers it; Turn on, Not now', (
      tester,
    ) async {
      await pumpScreen(tester);
      mode.offer();
      await tester.pump();
      expect(find.byKey(const ValueKey('offline-offer')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('offline-offer-on')));
      await tester.pump();
      expect(mode.byHand, isTrue);
      expect(find.byKey(const ValueKey('offline-offer')), findsNothing);
      expect(bar, findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('offline-bar-off')));
      await tester.pump();
      mode.offer();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('offline-offer-no')));
      await tester.pump();
      expect(mode.on, isFalse);
      expect(find.byKey(const ValueKey('offline-offer')), findsNothing);
      mode.offer();
      await tester.pump();
      expect(find.byKey(const ValueKey('offline-offer')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the switch in Settings > Storage', (tester) async {
      await pumpScreen(tester);
      library.showView(const LibraryView(ViewKind.settings));
      await tester.pump();
      final toggle = find.byKey(const ValueKey('setting-offline'));
      await tester.ensureVisible(toggle);
      await tester.pump();
      expect(tester.widget<Switch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pump();
      expect(mode.byHand, isTrue);
      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(bar, findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(mode.on, isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
