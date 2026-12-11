// Real check of plan 14 D1 on the Android emulator: the real app (phone
// layout, its own data folder, the test account's kept session sealed by the
// Android Keystore after the user typed the login once), used by taps inside
// the app, muted:
//
//   1. it opens logged in with the kept session and syncs the test account;
//   2. Search finds library songs and VK's songs for a word of a title;
//   3. a playlist opens from Library's Playlists chip and lists its songs;
//   4. 20 random library songs play from a tap on their row, each with
//      decoded audio that keeps playing;
//   5. the full player opens from the mini bar and Lyrics shows a song's words;
//   6. the screen goes off and on while a song plays (the host script presses
//      the power key when this test asks for it, see checks-91.sh d1): the
//      song keeps playing with the screen off and the app draws again after.
//
// Screenshots of each step go to files/d1-shots in the app's folder (the
// host script pulls them). Prints counts, row ids and times only: no titles,
// lyrics, links or cookies.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/vk/vk_sync.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';

/// How many songs must play from a tap, and how many tries that may take
/// (VK withholds some songs from streaming; each failure is printed).
const wantPlayed = 20;
const maxTries = 30;

/// How long the screen stays off, at most, while the host script holds it.
const screenOffWait = Duration(seconds: 120);

void say(String line) {
  // ignore: avoid_print
  print('d1: $line');
}

double median(List<int> values) {
  if (values.isEmpty) return double.nan;
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid].toDouble()
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

String spread(List<int> values) => values.isEmpty
    ? 'none'
    : 'median ${median(values).round()}, min ${values.reduce(min)}, '
          'max ${values.reduce(max)} ms (n=${values.length})';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LibraryController library;
  late PlayerService player;
  late String shotsDir;

  /// Pumps frames until [condition] holds; fails after [timeout].
  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 20),
    String what = 'condition',
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > timeout) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  /// The app's own picture of the screen, as a PNG in [shotsDir].
  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 500));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    // The root layer is in physical pixels (the phone's density).
    final image = await layer.toImage(
      Offset.zero & view.flutterView.physicalSize,
      pixelRatio: 1 / 2,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(p.join(shotsDir, 'd1-$name.png'))
      ..writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot ${p.basename(file.path)}');
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    expect(target, findsOneWidget, reason: 'one $key on screen');
    // The chips scroll sideways: one may be past the edge.
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Scrolls [track] into view in the shown list and taps its title.
  Future<void> tapSong(WidgetTester tester, Track track) async {
    final index = library.visible.indexWhere((t) => t.id == track.id);
    expect(index, isNonNegative, reason: 'row ${track.id} is in the list');
    final position = library.scroll.position;
    library.scroll.jumpTo(
      (
          // The shown layout's row height (the phone's new layout: 64).
          (library.rowOffset?.call(index) ??
                  (index + library.rowsAbove) * library.rowExtent) -
              position.viewportDimension / 3)
          .clamp(0, position.maxScrollExtent),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final title = find.descendant(
      of: find.byKey(ValueKey('song-${track.id}')),
      matching: find.text(track.title),
    );
    expect(title, findsWidgets, reason: 'row ${track.id} is built');
    await tester.tap(title.first);
    await tester.pump();
  }

  /// Taps [track]'s row and waits for that play request's result.
  Future<PlayTiming> playByTap(WidgetTester tester, Track track) async {
    final result = player.timings.first;
    await tapSong(tester, track);
    PlayTiming? timing;
    unawaited(result.then((t) => timing = t));
    await waitUntil(
      tester,
      () => timing != null,
      timeout: const Duration(seconds: 30),
      what: 'the play result of row ${track.id}',
    );
    return timing!;
  }

  /// Whether the position still moves a second after the sound started:
  /// mpv advances it only while decoded audio is being played.
  Future<bool> keepsPlaying(WidgetTester tester) async {
    final before = player.position;
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < 1000) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
    return player.position - before >= const Duration(milliseconds: 500);
  }

  testWidgets('the real app on the emulator: login, sync, search, a list, '
      '20 songs, lyrics, screen off and on', (tester) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    expect(PlatformFeatures.current.phoneLayout, isTrue);
    // The playing mark's bars stand still, so frames settle while a song
    // plays.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final dataDir = await defaultDataDir();
    shotsDir = p.join(p.dirname(dataDir), 'd1-shots');
    final shots = Directory(shotsDir);
    if (shots.existsSync()) shots.deleteSync(recursive: true);
    shots.createSync(recursive: true);
    final screenMarker = File(p.join(p.dirname(dataDir), 'd1-screen-on'));
    if (screenMarker.existsSync()) screenMarker.deleteSync();

    // 1. Logged in with the kept session (no --vk-session: the sealed
    // sessions in the data folder), then the start sync.
    final sealed = Directory(p.join(dataDir, 'sessions'))
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.sealed'))
        .length;
    say('data folder $dataDir, sealed sessions $sealed');
    expect(sealed, greaterThan(0), reason: 'no kept session: type the login');
    final startClock = Stopwatch()..start();
    await app.main(['--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    library = screen.library;
    player = screen.player;
    final sync = screen.sync!;
    final catalog = screen.catalog;
    final lyrics = screen.lyrics;
    expect(catalog, isNotNull, reason: 'Search asks VK');
    expect(lyrics, isNotNull, reason: 'Lyrics is offered');
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    expect(find.byKey(const ValueKey('phone-tabs')), findsOneWidget);
    expect(find.text('Log in to VK'), findsNothing, reason: 'logged in');
    final progressSeen = <SyncStage>{};
    sync.addListener(() {
      if (sync.progress case final progress?) progressSeen.add(progress.stage);
    });
    await waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 4),
      what: 'the start sync',
    );
    final outcome = sync.lastOutcome!;
    expect(outcome.error, isNull, reason: 'the start sync works');
    final synced = outcome.result!;
    final source = sync.syncedSources.single;
    say(
      'start sync done ${startClock.elapsedMilliseconds} ms after main(): VK '
      'listed ${synced.listed} of ${synced.declared}, added ${synced.added}, '
      'updated ${synced.updated}, newly gone ${synced.newlyGone}; library '
      '${library.all.length} songs, source ${source.songCount} songs, '
      '${source.goneCount} gone, stages ${progressSeen.map((s) => s.name)}',
    );
    expect(synced.listed, synced.declared, reason: 'VK listed every song');
    expect(source.lastSyncError, isNull);
    expect(library.all.length, greaterThanOrEqualTo(100));
    await openPhoneSongs(tester, tapKey);
    await waitUntil(
      tester,
      () => library.visible.isNotEmpty,
      what: 'the library songs shown',
    );
    say('phone layout: ${classicPhoneLayout ? 'classic' : 'new'}');
    await shot(tester, '1-library');

    // 2. Search: a word of a random song's title (often Cyrillic) finds that
    // song in the library and songs on VK.
    final random = Random(DateTime.now().millisecondsSinceEpoch % 100000);
    final withWord = library.all
        .where((t) => !t.isGone && t.title.split(' ').any((w) => w.length >= 4))
        .toList();
    final searched = withWord[random.nextInt(withWord.length)];
    final word = searched.title.split(' ').firstWhere((w) => w.length >= 4);
    await openPhoneSearch(tester, tapKey);
    final searchClock = Stopwatch()..start();
    await tester.enterText(find.byKey(const ValueKey('phone-search')), word);
    await waitUntil(
      tester,
      () => library.visible.any((t) => t.id == searched.id),
      what: 'the searched song in the results',
    );
    final libraryMs = searchClock.elapsedMilliseconds;
    await waitUntil(
      tester,
      () => catalog!.active && !catalog.searching && catalog.total != null,
      timeout: const Duration(seconds: 30),
      what: 'VK search results',
    );
    say(
      'search for a ${word.length}-letter word of row ${searched.id} '
      '(${RegExp('[а-яё]', caseSensitive: false).hasMatch(word) ? 'Cyrillic' : 'Latin'}): '
      '${library.visible.length} library songs in $libraryMs ms, VK '
      '${catalog!.songs.length} shown of ${catalog.total} in '
      '${searchClock.elapsedMilliseconds} ms, error ${catalog.error}',
    );
    expect(catalog.error, isNull);
    expect(catalog.songs, isNotEmpty, reason: 'VK finds songs for the word');
    await shot(tester, '2-search');

    // 3. A playlist: Library's Playlists chip, the first list card.
    await openPhonePage(tester, tapKey, 'playlists');
    final cards = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('list-card-'),
    );
    await waitUntil(
      tester,
      () => cards.evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      what: 'the playlist cards',
    );
    final cardCount = cards.evaluate().length;
    await shot(tester, '3a-playlists');
    await tester.tap(cards.first);
    await tester.pump();
    await waitUntil(
      tester,
      () => library.view.kind == ViewKind.vkList && library.visible.isNotEmpty,
      timeout: const Duration(seconds: 30),
      what: 'the playlist songs',
    );
    say(
      'playlists: $cardCount cards; the first opened with '
      '${library.visible.length} songs, '
      '${library.visible.where((t) => t.inLibrary).length} in the library',
    );
    await shot(tester, '3b-list');
    // Back leads to the Playlists chip's page (a tab page: no arrow).
    await tapKey(tester, 'phone-back');
    expect(library.view.kind, isNot(ViewKind.vkList));
    expect(cards.evaluate(), isNotEmpty, reason: 'back on Playlists');

    // 4. 20 random library songs from a tap on their row.
    await openPhoneSongs(tester, tapKey);
    await waitUntil(
      tester,
      () =>
          library.view.kind == ViewKind.songs &&
          library.visible.length == library.all.length,
      what: 'all songs shown',
    );
    final candidates =
        library.visible
            .where((t) => t.source == TrackSource.vk && !t.isGone)
            .toList()
          ..shuffle(random);
    final toSound = <int>[];
    final cachedToSound = <int>[];
    final overhead = <int>[];
    final rates = <int>{};
    final failures = <String>[];
    var played = 0;
    var tries = 0;
    for (final track in candidates) {
      if (played == wantPlayed || tries == maxTries) break;
      tries++;
      final timing = await playByTap(tester, track);
      final still = timing.ok && await keepsPlaying(tester);
      say(
        'row ${track.id}: ok ${timing.ok}, cached ${timing.cached}, to '
        'sound ${timing.toSoundMs} ms, first chunk '
        '${timing.networkFirstChunkMs} ms, app overhead '
        '${timing.appOverheadMs} ms, rate ${timing.sampleRate}, still '
        'playing after 1 s $still'
        '${timing.error == null ? '' : ', error: ${timing.error}'}',
      );
      if (timing.ok && still && (timing.sampleRate ?? 0) > 0) {
        played++;
        (timing.cached ? cachedToSound : toSound).add(timing.toSoundMs);
        if (timing.appOverheadMs != null) overhead.add(timing.appOverheadMs!);
        rates.add(timing.sampleRate!);
        expect(player.current?.id, track.id, reason: 'the tapped song plays');
      } else {
        failures.add(
          'row ${track.id}: ${timing.error ?? (timing.ok ? 'stopped after the start' : 'no sound')}',
        );
      }
      if (played == 1) {
        expect(find.byKey(const ValueKey('mini-player')), findsOneWidget);
        await shot(tester, '4-playing');
      }
    }
    say('played: $played of $tries tapped songs with decoded audio');
    say('  streamed tap to sound: ${spread(toSound)}');
    say('  cached tap to sound: ${spread(cachedToSound)}');
    say('  app overhead: ${spread(overhead)}');
    say('  sample rates: $rates');
    for (final failure in failures) {
      say('  failed $failure');
    }
    expect(played, wantPlayed, reason: failures.join('; '));

    // 5. The full player from the mini bar, then Lyrics. Songs are tried
    // until one has words (the test library has songs with and without).
    await tapKey(tester, 'mini-player');
    expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
    await shot(tester, '5a-full-player');
    var lyricsShown = false;
    final lyricsStates = <String>[];
    for (var attempt = 0; attempt < 8 && !lyricsShown; attempt++) {
      if (attempt > 0) {
        // The next song, from the full player, then its Lyrics.
        await tapKey(tester, 'full-player-close');
        final next = candidates
            .skip(tries + attempt)
            .firstWhere((t) => !t.isGone);
        final timing = await playByTap(tester, next);
        if (!timing.ok) {
          lyricsStates.add('row ${next.id}: did not play');
          continue;
        }
        await tapKey(tester, 'mini-player');
      }
      final row = player.current!.id;
      final clock = Stopwatch()..start();
      await tapKey(tester, 'full-lyrics');
      expect(library.view.kind, ViewKind.lyrics);
      await waitUntil(
        tester,
        () => lyrics!.state is! LyricsLoading,
        timeout: const Duration(seconds: 30),
        what: 'the lyrics of row $row',
      );
      final state = lyrics!.state;
      lyricsStates.add(
        'row $row: ${state.runtimeType} in ${clock.elapsedMilliseconds} ms'
        '${state is LyricsShown ? ', ${state.lyrics.lines.length} lines, timed ${state.lyrics.timed}' : ''}',
      );
      if (state is LyricsShown) {
        lyricsShown = true;
        await shot(tester, '5b-lyrics');
      }
      // Back from Lyrics leads to the full player.
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('full-player')), findsOneWidget);
    }
    for (final line in lyricsStates) {
      say('lyrics $line');
    }
    expect(lyricsShown, isTrue, reason: 'one song showed its words');
    await tapKey(tester, 'full-player-close');

    // 6. The screen off and on while a song plays. The host script waits
    // for the line below, presses the power key, keeps the screen off, wakes
    // it and then writes the marker file. No frames are pumped meanwhile
    // (with the screen off no frame comes); the position is read once a
    // second from the player.
    expect(player.playing.value, isTrue, reason: 'a song plays');
    say('SCREEN-OFF-NOW');
    final samples = <(int, int?, int)>[];
    final offClock = Stopwatch()..start();
    while (!screenMarker.existsSync() && offClock.elapsed < screenOffWait) {
      await Future<void>.delayed(const Duration(seconds: 1));
      samples.add((
        offClock.elapsedMilliseconds,
        player.current?.id,
        player.position.inMilliseconds,
      ));
    }
    expect(screenMarker.existsSync(), isTrue, reason: 'the host woke it');
    // Heard time: the position's forward steps while the same song plays.
    var heardMs = 0;
    final songs = <int?>{};
    for (var i = 1; i < samples.length; i++) {
      songs.add(samples[i].$2);
      if (samples[i].$2 == samples[i - 1].$2 &&
          samples[i].$3 > samples[i - 1].$3) {
        heardMs += samples[i].$3 - samples[i - 1].$3;
      }
    }
    final window = offClock.elapsedMilliseconds;
    say(
      'screen off and on: $window ms waited, position moved $heardMs ms '
      'over ${songs.length} song(s), still playing ${player.playing.value}',
    );
    expect(heardMs, greaterThan(window * 0.7), reason: 'played on');
    // The app draws again: frames come and the mini bar shows the song.
    await waitUntil(
      tester,
      () => find.byKey(const ValueKey('mini-player')).evaluate().isNotEmpty,
      what: 'the mini bar after waking',
    );
    await shot(tester, '6-after-wake');
    final before = player.position;
    await keepsPlaying(tester);
    expect(player.position > before, isTrue, reason: 'plays after waking');
    await player.stop();
    await tester.pump();
  }, timeout: const Timeout(Duration(minutes: 20)));
}
