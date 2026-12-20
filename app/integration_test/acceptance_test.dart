// Acceptance test: runs the real app on the real test library (VK test
// account, real mpv playback, muted) and uses it the way the user does, with
// taps and key presses delivered inside the app. Run before every handover:
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test integration_test -d windows \
//       --dart-define=OWNSEMBLE_DATA=<data dir> \
//       --dart-define=OWNSEMBLE_SESSION=<session file>
//
// The app runs on a fresh copy of the data folder ("<data dir>-acceptance"),
// with one made-up song the VK library does not have, so the start sync must
// mark exactly that song gone; the data folder itself is never written.
//
// The background window opens off-screen without focus, so the user's screen,
// mouse and keyboard stay untouched. Prints counts and the titles of songs that
// failed, never links.

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer;
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/playback/version_book.dart' show versionMark;
import 'package:ownsemble/library/day_range.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/play_period.dart';
import 'package:ownsemble/library/play_stats.dart';
import 'package:ownsemble/library/song_filter.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/library/search_text.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/play_queue.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/playback/stream_proxy.dart'
    show LostSave, ProxyRequestLog;
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/cover_store.dart';
import 'package:ownsemble/storage/stored_check.dart'
    show storedCheckDoneSetting;
import 'package:ownsemble/ui/catalog_search.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/filter_bar.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/stat_text.dart';
import 'package:ownsemble/ui/stats_calendar.dart';
import 'package:ownsemble/ui/sync_controller.dart';
import 'package:ownsemble/vk/vk_catalog.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_sync.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const sessionFile = String.fromEnvironment('OWNSEMBLE_SESSION');

/// OWNSEMBLE_QUICK=true plays only the first songs instead of every song,
/// for iterating on the test; never for the check before a handover.
const quick = bool.fromEnvironment('OWNSEMBLE_QUICK');

/// OWNSEMBLE_MPV_LOG=true writes mpv's log (links removed) to mpv.log in the
/// copied data folder, for finding playback problems.
const mpvLog = bool.fromEnvironment('OWNSEMBLE_MPV_LOG');

/// Song key of the made-up song put into the copy: no such song exists on VK.
const fakeAudioId = '999999999';

/// Copies [from] (library and stored audio) into a fresh [to] and adds one
/// made-up song to its VK source. Returns that song's key.
String prepareCopy(String from, String to) {
  final target = Directory(to);
  if (target.existsSync()) target.deleteSync(recursive: true);
  target.createSync(recursive: true);
  // VACUUM INTO makes a consistent copy even while another app has the
  // library open.
  final source = sqlite3.open(
    p.join(from, 'library.db'),
    mode: OpenMode.readOnly,
  );
  source.execute('VACUUM INTO ?', [p.join(to, 'library.db')]);
  source.close();
  // Stage M2: as on a first run, no file checked and no version chosen, so
  // the check after the start sync has to find the swapped songs itself.
  // Opening the store first brings an older library to the current schema.
  LibraryStore.open(p.join(to, 'library.db')).close();
  final copy = sqlite3.open(p.join(to, 'library.db'));
  copy.execute('DELETE FROM vk_file_prints');
  copy.execute('DELETE FROM song_versions');
  copy.close();
  final cache = Directory(p.join(from, 'cache'));
  if (cache.existsSync()) {
    Directory(p.join(to, 'cache')).createSync();
    for (final file in cache.listSync().whereType<File>()) {
      file.copySync(p.join(to, 'cache', p.basename(file.path)));
    }
  }
  final store = LibraryStore.open(p.join(to, 'library.db'));
  try {
    // The VK source of a library migrated from the gate build has no account
    // until its first sync, so the owner id comes from the songs' keys.
    final vk = store.sources().firstWhere((s) => s.kind == TrackSource.vk);
    final owner = store.trackKeys(vk.id).keys.first.split('_').first;
    final key = '${owner}_$fakeAudioId';
    store.upsertAll(vk.id, [
      NewTrack(
        sourceKey: key,
        artist: 'Проверка',
        title: 'Песня, которой нет в VK',
        durationSec: 180,
        addedAt: 0,
      ),
    ]);
    return key;
  } finally {
    store.close();
  }
}

/// How a song is named in this test's output.
String songName(Track track) => '${track.artist} - ${track.title}';

/// How many decoded images of [size] logical pixels are on screen.
int shownCovers(double size) => find
    .byWidgetPredicate(
      (widget) =>
          widget is RawImage && widget.image != null && widget.width == size,
    )
    .evaluate()
    .length;

/// The plays this run recorded ([added], newest first, the newest still
/// playing) each say how they started, how long they were heard and, all
/// but the newest, how they ended (Stage A of plan 04).
void checkPlayDetails(List<HistoryEntry> added, Stopwatch runClock) {
  String count<T>(Iterable<T> values) {
    final counts = <T, int>{};
    for (final value in values) {
      counts[value] = (counts[value] ?? 0) + 1;
    }
    return [for (final e in counts.entries) '${e.key}: ${e.value}'].join(', ');
  }

  final heard = [for (final play in added) play.listenedMs ?? -1];
  final totalMs = heard.fold(0, (sum, ms) => sum + ms);
  // ignore: avoid_print
  print(
    'play details: started (${count(added.map((e) => e.started?.name))}); '
    'ended (${count(added.skip(1).map((e) => e.ended?.name))}); '
    'heard ${(totalMs / 1000).toStringAsFixed(1)} s in all, longest '
    '${(heard.reduce(max) / 1000).toStringAsFixed(1)} s, run '
    '${runClock.elapsed.inSeconds} s',
  );
  expect(added.where((e) => e.started == null), isEmpty, reason: 'started');
  expect(added.where((e) => e.listenedMs == null), isEmpty, reason: 'heard');
  expect(added.skip(1).where((e) => e.ended == null), isEmpty);
  expect(added.first.ended, isNull, reason: 'the newest still plays');
  expect(totalMs, lessThanOrEqualTo(runClock.elapsedMilliseconds));
  for (final kind in [
    PlayStart.chosen,
    PlayStart.next,
    PlayStart.previous,
    PlayStart.auto,
  ]) {
    expect(added.any((e) => e.started == kind), isTrue, reason: kind.name);
  }
  for (final end in [PlayEnd.finished, PlayEnd.skipped]) {
    expect(added.any((e) => e.ended == end), isTrue, reason: end.name);
  }
  // Every finished song was heard for some time (the test seeks near the
  // end, so not for its whole length).
  expect(
    added.where((e) => e.ended == PlayEnd.finished && e.listenedMs! <= 0),
    isEmpty,
  );
}

/// Number of History entries in the library of [dataDir].
int _historyLength(String dataDir) {
  final store = LibraryStore.open(p.join(dataDir, 'library.db'));
  try {
    return store.history(limit: 1 << 30).length;
  } finally {
    store.close();
  }
}

/// The VK access key of every song in the library at [dir].
Map<String, String?> accessKeys(String dir) {
  final db = sqlite3.open(p.join(dir, 'library.db'), mode: OpenMode.readOnly);
  try {
    return {
      for (final row in db.select('SELECT source_key, access_key FROM tracks'))
        row['source_key'] as String: row['access_key'] as String?,
    };
  } finally {
    db.close();
  }
}

/// Each song's album name and album link, by its VK key.
Map<String, (String?, String?)> albumNames(String dir) {
  final db = sqlite3.open(p.join(dir, 'library.db'), mode: OpenMode.readOnly);
  try {
    return {
      for (final row in db.select(
        'SELECT source_key, album, vk_album_key FROM tracks',
      ))
        row['source_key'] as String: (
          row['album'] as String?,
          row['vk_album_key'] as String?,
        ),
    };
  } finally {
    db.close();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LibraryController library;
  late PlayerService player;
  late SyncController sync;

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
      await tester.pump();
    }
  }

  /// Scrolls [track] into view and taps its row, like a mouse click.
  Future<void> tapSong(WidgetTester tester, Track track) async {
    final index = library.visible.indexWhere((t) => t.id == track.id);
    expect(index, isNonNegative, reason: 'song is in the visible list');
    library.scroll.jumpTo(
      (index * rowHeight).clamp(0, library.scroll.position.maxScrollExtent),
    );
    await tester.pump();
    // On the title (first: an album may have the same name): the row's
    // middle can be its album's name, which opens
    // the album instead (the play columns moved the Album column left).
    await tester.tap(
      find
          .descendant(
            of: find.byKey(ValueKey('song-${track.id}')),
            matching: find.text(track.title),
          )
          .first,
    );
    await tester.pump();
  }

  /// Taps [track] and waits for that play request's result.
  Future<PlayTiming> playByTap(
    WidgetTester tester,
    Track track, {
    String label = 'song',
  }) async {
    final result = player.timings.first;
    await tapSong(tester, track);
    PlayTiming? timing;
    unawaited(result.then((t) => timing = t));
    try {
      await waitUntil(
        tester,
        () => timing != null,
        timeout: const Duration(seconds: 25),
        what: 'play result of $label',
      );
    } on TestFailure {
      // Says where the tap went, so a play that never started is found.
      final row = find.byKey(ValueKey('song-${track.id}'));
      final center = row.evaluate().isEmpty ? null : tester.getCenter(row);
      final hits = center == null
          ? const <String>[]
          : [
              for (final entry in tester.hitTestOnBinding(center).path.take(12))
                entry.target.runtimeType.toString(),
            ];
      // ignore: avoid_print
      print(
        'No play result for ${songName(track)} (id ${track.id}): row '
        '${row.evaluate().isEmpty ? 'not built' : 'at $center'}, scroll '
        '${library.scroll.offset} of ${library.scroll.position.maxScrollExtent}'
        ', view ${library.view}, visible ${library.visible.length}, player '
        'current ${player.current?.id}, loaded ${player.currentLoaded}, '
        'hit ${hits.join(' < ')}, view kind ${library.view.kind.name}, '
        'search "${library.searchText.text}", filters active '
        '${library.filters?.active}, source ${library.sourceFilter}',
      );
      // The same play again, awaited, so an error it throws is seen.
      final playback = tester
          .widget<LibraryScreen>(find.byType(LibraryScreen))
          .playback;
      try {
        final again = await playback
            .playFrom(
              library.visible,
              library.visible.indexWhere((t) => t.id == track.id),
            )
            .timeout(const Duration(seconds: 40));
        // ignore: avoid_print
        print('Played again directly: ok ${again?.ok}, ${again?.error}');
      } catch (error, stack) {
        // ignore: avoid_print
        print(
          'Played again directly: $error | '
          '${stack.toString().split('\n').take(12).join(' | ')}',
        );
      }
      rethrow;
    }
    return timing!;
  }

  /// Length of the file mpv has loaded, in seconds. For streams mpv knows it
  /// shortly after sound starts, so this waits up to 3 s for it.
  Future<double?> loadedLength(WidgetTester tester) async {
    final mpv = player.player.platform as NativePlayer;
    for (var i = 0; i < 30; i++) {
      final length = double.tryParse(await mpv.getProperty('duration'));
      if (length != null && length > 0) return length;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
    return null;
  }

  /// Moves through the whole list so every song's cover is asked for, the way
  /// scrolling by hand does, then checks they were stored and are shown. The
  /// copied data folder starts without covers, so these are real downloads.
  Future<List<Track>> checkCovers(
    WidgetTester tester,
    CoverStore covers,
  ) async {
    final clock = Stopwatch()..start();
    final withCover = library.all.where((t) => t.coverUrl != null).toList();
    final position = library.scroll.position;
    // Right after a sync the list may not be laid out yet, and this scan
    // would end after one screen.
    await waitUntil(
      tester,
      () => position.maxScrollExtent > 0,
      what: 'the song list laid out',
    );
    final screen = position.viewportDimension;
    final songs = library.visible;
    for (var offset = 0.0; ; offset += screen) {
      final target = min(offset, position.maxScrollExtent);
      library.scroll.jumpTo(target);
      await tester.pump();
      final first = (target / rowHeight).floor();
      final last = min(((target + screen) / rowHeight).ceil(), songs.length);
      final onScreen = songs
          .sublist(first, last)
          .where((t) => t.coverUrl != null);
      await waitUntil(
        tester,
        () => onScreen.every(
          (t) =>
              t.smallCovers.any((url) => covers.storedPath(url) != null) ||
              t.smallCovers.every(covers.isUnavailable),
        ),
        timeout: const Duration(seconds: 30),
        what: 'covers of the rows on screen',
      );
      if (target >= position.maxScrollExtent) break;
    }
    final seconds = (clock.elapsedMilliseconds / 1000).toStringAsFixed(1);
    final missing = withCover
        .where((t) => !t.smallCovers.any((u) => covers.storedPath(u) != null))
        .toList();
    final otherSize = withCover
        .where(
          (t) => covers.storedPath(t.coverUrl!) == null && !missing.contains(t),
        )
        .toList();
    final stored = withCover.length - missing.length;
    // ignore: avoid_print
    print(
      'covers: $stored of ${withCover.length} stored in $seconds s, '
      '${library.all.length - withCover.length} songs without a cover show '
      'stand-ins; ${otherSize.length} came from another size because VK '
      'lacks the small one: ${otherSize.map(songName).join('; ')}; VK did not '
      'serve ${missing.length}: ${missing.map(songName).join('; ')}',
    );
    expect(
      missing.length,
      lessThanOrEqualTo(withCover.length ~/ 10),
      reason: 'a few covers may be missing on VK, not many',
    );
    // VK's generic placeholder is never used as a cover.
    for (final track in library.all) {
      if (track.album?.trim().isEmpty ?? true) {
        expect(track.coverUrl, isNull);
      }
    }

    // The rows at the top really show bitmaps, and a restart still knows the
    // covers without the network.
    library.scroll.jumpTo(0);
    await tester.pump();
    final shownOnTop = songs
        .take((screen / rowHeight).floor())
        .where(
          (t) => t.coverUrl != null && covers.storedPath(t.coverUrl!) != null,
        )
        .length;
    await waitUntil(
      tester,
      () => shownCovers(44) >= shownOnTop,
      timeout: const Duration(seconds: 5),
      what: 'stored covers shown in the rows',
    );
    expect(shownOnTop, greaterThan(0));
    final restarted = CoverStore(dataDir: '$dataDir-acceptance');
    await restarted.load();
    expect(restarted.storedCount, covers.storedCount);
    restarted.close();
    return missing;
  }

  testWidgets('the app works the way the user uses it', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    // The system's "reduce motion": the playing mark's bars stand still, so
    // pumpAndSettle can settle while a song plays (their motion is checked
    // in test/playing_mark_test.dart).
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final copyDir = '$dataDir-acceptance';
    final fakeKey = prepareCopy(dataDir, copyDir);
    // The copied library keeps the History of whoever used it before (the
    // user plays the same library), so only entries added now are counted.
    final historyBefore = _historyLength(copyDir);
    // Heard time of every play this run records cannot add up to more.
    final runClock = Stopwatch()..start();
    // The test's own layout, whatever the user last chose in that library.
    final copied = LibraryStore.open(p.join(copyDir, 'library.db'));
    ShellSettings(
      read: copied.readSetting,
      write: copied.writeSetting,
    ).dockTo(PlayerDock.bottom);
    // The one-time check of saved songs (stored_check.dart) runs after the
    // start sync unless an earlier run finished it.
    final storedCheckRuns = copied.readSetting(storedCheckDoneSetting) == null;
    copied.close();
    await app.main([
      '--data-dir',
      copyDir,
      '--vk-session',
      sessionFile,
      '--muted',
      if (mpvLog) '--mpv-log',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    library = screen.library;
    player = screen.player;
    final playback = screen.playback;
    sync = screen.sync!;
    // Every song that starts playing must get a History entry.
    var soundStarts = 0;
    player.timings.listen((timing) {
      if (timing.ok) soundStarts++;
    });
    final progressSeen = <SyncStage>{};
    sync.addListener(() {
      if (sync.progress case final progress?) progressSeen.add(progress.stage);
    });
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    expect(library.all, isNotEmpty);

    // B44: a library made on Windows stores `cache\vk_....mp3`. Copied to
    // another system, every stored song must still find its file, or it
    // streams and is saved again.
    final storage = player.storage!;
    final storedAtStart = {
      for (final t in library.all)
        if (storage.stateOf(t).path != null) t.id,
    };
    final windowsPaths = library.all
        .where((t) => storage.stateOf(t).path?.contains(r'\') ?? false)
        .length;
    final notFound = [
      for (final t in library.all)
        if (storedAtStart.contains(t.id) && !storage.hasFile(t)) songName(t),
    ];
    // ignore: avoid_print
    print(
      'stored songs at start: ${storedAtStart.length} '
      '($windowsPaths with Windows paths), file not found: '
      '${notFound.length} ${notFound.join('; ')}',
    );
    expect(notFound, isEmpty, reason: 'every stored song finds its file');

    // The app syncs itself on start, in the background, with progress. The
    // made-up song is marked gone and kept; every real song stays. On a slow
    // line one VK page can take 30 s and a dropped request is sent again,
    // so the wait is long.
    await waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 4),
      what: 'start sync',
    );
    await tester.pump();
    final startSync = sync.lastOutcome!;
    expect(startSync.error, isNull, reason: 'start sync succeeds');
    final synced = startSync.result!;
    final source = sync.syncedSources.single;
    final gone = library.all.where((t) => t.isGone).toList();
    // ignore: avoid_print
    print(
      'start sync: VK listed ${synced.listed} of ${synced.declared}, '
      'added ${synced.added}, updated ${synced.updated}, '
      'newly gone ${synced.newlyGone}; library ${library.all.length} songs, '
      '${gone.length} gone; progress stages seen: '
      '${progressSeen.map((s) => s.name).join(', ')}',
    );
    expect(progressSeen, contains(SyncStage.reading));
    expect(synced.newlyGone, 1);
    expect(gone.map((t) => t.sourceKey), [fakeKey]);
    expect(source.songCount, library.all.length);
    expect(source.goneCount, 1);
    expect(source.lastSyncError, isNull);
    expect(find.textContaining('1 gone from VK'), findsOneWidget);
    final fakeSong = gone.single;

    // Album titles VK leaves out of a song's reply come from the album itself.
    // A song still blank is named, so a blank is never just a number.
    expect(progressSeen, contains(SyncStage.albums));
    expect(
      library.all.where((t) => t.album == 'unnamed').map((t) => t.title),
      isEmpty,
      reason: '"unnamed" never reaches the list',
    );
    final albumOf = {for (final t in library.all) t.title: t.album};
    expect(albumOf['Молодость'], 'Молодость и панк-рок');
    expect(albumOf['дурень'], 'бесполезно, но красиво');
    expect(albumOf['Я и одиночество'], 'Байполар');
    // ignore: avoid_print
    print(
      'albums: ${library.all.where((t) => t.album != null).length} of '
      '${library.all.length} songs named; blank: '
      '${library.all.where((t) => t.album == null).map((t) => t.title).join(', ')}',
    );

    // Stage M2/M3: after the sync every song's VK file is checked in the
    // background; a swapped song gets its version before any play, and
    // Changed on VK lists it.
    await waitUntil(
      tester,
      () => sync.lastCheck != null,
      timeout: const Duration(minutes: 5),
      what: 'file check after the start sync',
    );
    await tester.pump();
    final check = sync.lastCheck!;
    final changedBeforePlay = [
      for (final track in library.all)
        if (player.versions?.choiceFor(track) case final choice?)
          '${songName(track)}: listed ${track.durationSec} s, VK file '
              '${choice.ownSeconds.toStringAsFixed(1)} s, ${choice.state.name}',
    ];
    // ignore: avoid_print
    print(
      'file check: ${check.checked} files in ${check.readMs} ms, '
      '${check.swapped} swapped, ${check.decided} decided, '
      '${check.failed} searches failed, search ${check.searchMs} ms; '
      'changed on VK before any play: '
      '${changedBeforePlay.isEmpty ? 'none' : changedBeforePlay.join('; ')}',
    );
    expect(check.checked, greaterThan(library.all.length ~/ 2));
    expect(changedBeforePlay, hasLength(check.decided));
    expect(library.changedCount, check.decided);

    // The column headers name what the rows show, on real rows.
    final listHeader = find.byKey(const ValueKey('list-header'));
    expect(listHeader, findsOneWidget);
    // The file check changes the library while no frame is drawn; wait for
    // the list to show its first row again (acceptance-09.log found none).
    final firstName = library.visible.first.title;
    for (var i = 0; i < 50 && find.text(firstName).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.text(firstName),
      findsWidgets,
      reason: 'the first row ("$firstName") is shown',
    );
    final firstTitle = find.text(firstName).first;
    expect(
      tester
          .getTopLeft(
            find.descendant(of: listHeader, matching: find.text('Title')),
          )
          .dx,
      tester.getTopLeft(firstTitle).dx,
      reason: 'Title sits above the titles',
    );

    final covers = CoverScope.maybeOf(
      tester.element(find.byType(LibraryScreen)),
    )!;
    final missingCovers = await checkCovers(tester, covers);

    // A click on a song's album name opens the album: the library's songs at
    // once, then VK's whole album (read-only), Back returns to All songs. A
    // song the library lacks streams with its listed length, and is neither
    // saved to the cache nor put in the History.
    final albumSong = library.all.firstWhere(
      (t) => t.title == 'Люди' && t.album == 'Человеко-часы',
    );
    final albumRow = library.visible.indexWhere((t) => t.id == albumSong.id);
    library.scroll.jumpTo(
      (albumRow * rowHeight).clamp(0, library.scroll.position.maxScrollExtent),
    );
    await tester.pump();
    final albumClock = Stopwatch()..start();
    // The name itself, not the empty rest of its column, is the link.
    await tester.tap(
      find.descendant(
        of: find.byKey(ValueKey('album-${albumSong.id}')),
        matching: find.text('Человеко-часы'),
      ),
    );
    await tester.pump();
    expect(library.view.kind, ViewKind.album, reason: 'the album opened');
    expect(player.current, isNot(albumSong), reason: 'no song started');
    final albumAtOnce = library.visible.length;
    expect(library.visible, contains(albumSong));
    expect(library.albumStatus?.load, AlbumLoad.loading);
    await waitUntil(
      tester,
      () => library.albumStatus?.load != AlbumLoad.loading,
      timeout: const Duration(seconds: 30),
      what: 'the whole album from VK',
    );
    final albumMs = albumClock.elapsedMilliseconds;
    final albumStatus = library.albumStatus!;
    expect(albumStatus.load, AlbumLoad.loaded, reason: albumStatus.reason);
    final outsideSongs = library.visible.where((t) => !t.inLibrary).toList();
    // ignore: avoid_print
    print(
      'album: "Человеко-часы" opened with $albumAtOnce of your songs at once; '
      'whole album after $albumMs ms: ${library.visible.length} songs, '
      '${outsideSongs.length} not in the library',
    );
    expect(outsideSongs, isNotEmpty);
    // Every row shows the album's cover, the library's songs too (user,
    // 2026-11-07): their own copy may be tied to a single with another one.
    final albumCovers = {for (final t in outsideSongs) ?t.coverUrl};
    final ownSongs = library.visible.where((t) => t.inLibrary).toList();
    final otherOwnCover = ownSongs
        .where((t) => t.coverUrl != library.rowCover(t).coverUrl)
        .length;
    var tilesChecked = 0;
    for (final song in ownSongs) {
      final shown = library.rowCover(song).coverUrl;
      expect(
        albumCovers,
        contains(shown),
        reason: '${song.title} shows the album cover',
      );
      final tile = find.descendant(
        of: find.byKey(ValueKey('song-${song.id}')),
        matching: find.byType(TrackTile),
      );
      if (tile.evaluate().isEmpty) continue;
      expect(tester.widget<TrackTile>(tile).track.coverUrl, shown);
      tilesChecked++;
    }
    expect(tilesChecked, greaterThan(0), reason: 'rows with tiles were built');
    // ignore: avoid_print
    print(
      'album covers: ${ownSongs.length} of your songs show the album cover '
      '(${albumCovers.length} distinct on VK), $otherOwnCover of them have '
      'another cover of their own; $tilesChecked row tiles checked',
    );
    expect(
      library.visible.where((t) => t.inLibrary).length,
      albumAtOnce,
      reason: 'the library songs stay when the whole album comes',
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('album-status'))).data,
      contains('album from VK'),
    );
    final outsideSong = outsideSongs.first;
    final outsideTiming = await playByTap(
      tester,
      outsideSong,
      label: 'album song outside the library',
    );
    expect(outsideTiming.ok, isTrue, reason: outsideTiming.error);
    final outsideLength = await loadedLength(tester);
    expect(outsideLength, isNotNull);
    expect(
      (outsideLength! - outsideSong.durationSec).abs(),
      lessThan(3),
      reason: 'the album song plays, with its listed length',
    );
    expect(player.storage!.isSaving(outsideSong), isFalse);
    expect(player.storage!.stateOf(outsideSong).path, isNull);
    // ignore: avoid_print
    print(
      'album song outside the library: sound in '
      '${outsideTiming.toSoundMs} ms, length ${outsideLength.round()} s '
      'of ${outsideSong.durationSec} s, not saved',
    );
    await tester.tap(find.byKey(const ValueKey('album-back')));
    await tester.pump();
    expect(library.view, LibraryView.songs, reason: 'Back leaves the album');

    // Every song: a click starts sound and the loaded audio has the song's
    // listed length (so it is this song, not another one). Songs VK blocks
    // must fail quickly with a message.
    var played = 0;
    var blocked = 0;
    var serverErrors = 0;
    var goneNotStored = 0;
    final playedOk = <int>{};
    final problems = <String>[];
    // Songs that did not play, named so a failure is never just a number.
    final notPlayed = <String>[];
    final playedMarked = <String>[];
    final foundAtPlay = <String>[];
    var slowRetries = 0;
    var playedFromFile = 0;
    final storedButStreamed = <String>[];
    // That check removes saved files it judges not the song's own, so the
    // B44 count waits for its last line and counts only songs still stored
    // when played. (Session 136: it removed 16 of 24 good files of the feel
    // library, judging by exact size; open check B45.)
    final perfLog = File(p.join(copyDir, 'perf.log'));
    final storedCheckEnd = RegExp(r' stored check( stopped)?: (?!song )');
    String storedCheckSummary() => !perfLog.existsSync()
        ? ''
        : perfLog.readAsLinesSync().lastWhere(
            storedCheckEnd.hasMatch,
            orElse: () => '',
          );
    if (storedCheckRuns) {
      await waitUntil(
        tester,
        () => storedCheckSummary().isNotEmpty,
        timeout: const Duration(seconds: 120),
        what: 'the one-time check of saved songs',
      );
    }
    final storedBeforePlays = storedAtStart
        .where(
          (id) => storage.hasFile(library.all.firstWhere((t) => t.id == id)),
        )
        .length;
    // ignore: avoid_print
    print(
      'saved songs check: ${storedCheckRuns ? storedCheckSummary().split(storedCheckEnd).last : 'done in an earlier run'}; '
      'stored at start and still stored: $storedBeforePlays of ${storedAtStart.length}',
    );
    for (final (index, track)
        in library.all.take(quick ? 15 : 1 << 30).indexed) {
      final storedNow = storage.hasFile(track);
      var timing = await playByTap(tester, track, label: 'song #$index');
      // On a congested line a stream can take longer than the player's 20 s
      // limit; a user clicks again. Only a second failure is a problem.
      if (!timing.ok && timing.error!.startsWith('no sound after 20 s')) {
        slowRetries++;
        timing = await playByTap(tester, track, label: 'song #$index again');
      }
      // Stage M2: a swap is found by the check after the sync, never by
      // a play (except a song whose search failed there).
      if (timing.versionNews != null) foundAtPlay.add(songName(track));
      // B44: a song stored at start, and still stored, plays from its file.
      if (timing.ok && storedAtStart.contains(track.id) && storedNow) {
        if (timing.cached) {
          playedFromFile++;
        } else {
          storedButStreamed.add(songName(track));
        }
      }
      if (track.id == fakeSong.id) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('song-${track.id}')),
            matching: find.byKey(const ValueKey('gone-tag')),
          ),
          findsOneWidget,
          reason: 'the gone song is marked in the list',
        );
      }
      if (!timing.ok) {
        if (track.isGone &&
            timing.error!.contains('gone from VK') &&
            timing.toSoundMs < 5000) {
          goneNotStored++;
          notPlayed.add('gone, not stored: ${songName(track)}');
        } else if (timing.error!.contains('unavailable on VK') &&
            timing.toSoundMs < 5000) {
          await waitUntil(
            tester,
            () => find
                .textContaining('Cannot play: the artist or their rep')
                .evaluate()
                .isNotEmpty,
            what: 'the message for a withdrawn song',
          );
          blocked++;
          notPlayed.add('withdrawn on VK: ${songName(track)}');
        } else if (timing.error!.contains('after its official release') &&
            timing.toSoundMs < 5000) {
          // VK hides some songs until their release (code 5, seen
          // 2026-11-06 on Shovel - Track 32); the app must say so quickly.
          blocked++;
          notPlayed.add('held back until release on VK: ${songName(track)}');
        } else if (timing.error!.contains("VK's server is not delivering") &&
            timing.toSoundMs < 5000) {
          // VK's own server failed; the app must say so quickly.
          serverErrors++;
          notPlayed.add('VK server error: ${songName(track)}');
        } else if (timing.error!.contains('refuses connections') &&
            timing.toSoundMs < 9000) {
          // VK's audio server for this one file refused the connection
          // (session 69: one song on every run, others played; Windows
          // takes 3 s to report a refusal, the app tries twice).
          serverErrors++;
          notPlayed.add('VK audio server refused: ${songName(track)}');
        } else if (timing.error!.contains('breaks off the connection') &&
            timing.toSoundMs < 13000) {
          // VK's audio server for this one file took the connection and
          // ended the TLS handshake at 5 s, on every try (sessions 82-84:
          // one song for days, also outside the app, while the rest
          // played; it played again on 2026-12-05). The app tries twice.
          serverErrors++;
          notPlayed.add('VK audio server broke off TLS: ${songName(track)}');
        } else {
          problems.add('${songName(track)}: ${timing.error}');
        }
        continue;
      }
      // Checked first: if the test stalls, the song ends and auto-advance
      // moves on, and the length below would be another song's.
      if (player.current?.id != track.id || !player.playing.value) {
        problems.add('${songName(track)}: not the current, playing song');
        continue;
      }
      // mpv estimates a stream's length from its bitrate, so allow 3% (at
      // least 3 s); another song would almost always be far off.
      final length = await loadedLength(tester);
      final tolerance = max(3.0, track.durationSec * 0.03);
      // VK lists a length no file of the song has (seen 2026-11-16 on
      // Shovel - Gap: 162 s listed, 336 s file, no other upload): the file
      // check marks it "different recording" before any play, and it plays
      // VK's file. The user, 2026-11-16: "we want to be able to listen to it
      // i guess but mark as you usually do".
      final choice = player.versions?.choiceFor(track);
      final mark = versionMark(choice);
      if (choice != null &&
          choice.state == VersionState.none &&
          mark != null &&
          length != null &&
          (length - choice.ownSeconds).abs() <=
              max(3.0, choice.ownSeconds * 0.03)) {
        playedMarked.add(
          '${songName(track)}: ${length.round()} s, listed '
          '${track.durationSec} s, marked "${mark.label}"',
        );
        played++;
        playedOk.add(track.id);
        continue;
      }
      if (length == null || (length - track.durationSec).abs() > tolerance) {
        problems.add(
          '${songName(track)}: loaded audio is ${length?.round()} s, '
          'list says ${track.durationSec} s',
        );
        continue;
      }
      played++;
      playedOk.add(track.id);
    }
    // ignore: avoid_print
    print(
      'songs: ${library.all.length}, played with matching length: $played, '
      'blocked by VK (failed fast): $blocked, '
      'VK server errors (failed fast): $serverErrors, '
      'gone from VK and not stored (failed fast): $goneNotStored, '
      'retried after no sound in 20 s (slow line): $slowRetries, '
      'problems: ${problems.length}',
    );
    // ignore: avoid_print
    print(
      'stored songs played from their file: $playedFromFile, streamed '
      'instead: ${storedButStreamed.length} ${storedButStreamed.join('; ')}',
    );
    expect(
      storedButStreamed,
      isEmpty,
      reason: 'a stored song plays from its file (B44)',
    );
    if (storedBeforePlays > 0 && !quick) {
      expect(playedFromFile, greaterThan(0), reason: 'B44 was exercised');
    }
    // ignore: avoid_print
    print('not played: ${notPlayed.isEmpty ? 'none' : notPlayed.join('; ')}');
    // ignore: avoid_print
    print(
      "played VK's only file, marked: "
      '${playedMarked.isEmpty ? 'none' : playedMarked.join('; ')}',
    );
    // Stage K: songs whose VK file was another recording, each named with
    // what plays instead, so a swap the length check above accepts (3%)
    // is still traced to its song.
    final swapped = [
      for (final track in library.all)
        if (player.versions?.choiceFor(track) case final choice?)
          '${songName(track)}: listed ${track.durationSec} s, VK file '
              '${choice.ownSeconds.toStringAsFixed(1)} s, ${choice.state.name}'
              '${choice.fileSeconds == null ? '' : ', plays ${choice.fileSeconds!.toStringAsFixed(1)} s'}',
    ];
    // ignore: avoid_print
    print(
      'VK file swapped for another recording: '
      '${swapped.isEmpty ? 'none' : swapped.join('; ')}',
    );
    // ignore: avoid_print
    print(
      'swap found only at play: '
      '${foundAtPlay.isEmpty ? 'none' : foundAtPlay.join('; ')}',
    );
    expect(foundAtPlay.length, lessThanOrEqualTo(check.failed));
    expect(problems, isEmpty);
    if (!quick) expect(goneNotStored, 1);
    // This copy's file was broken on VK's audio server (always 504 until
    // 2026-11-04 at least; that night VK sent it again). Either it plays its
    // own file (the length check above holds it to that) or it says VK's
    // server fails: VK's "official release" is never played instead, since
    // VK gives other recordings the same track_id (a live version came in
    // for a studio one, user, 2026-11-04).
    if (!quick) {
      final voila = library.all.firstWhere((t) => t.title == 'Вуаля');
      final ownFileWorks = playedOk.contains(voila.id);
      // ignore: avoid_print
      print('Вуаля own file on VK: ${ownFileWorks ? 'plays' : 'broken'}');
      if (!ownFileWorks) {
        expect(notPlayed, contains('VK server error: ${songName(voila)}'));
      }
    }

    // Clicking the playing song pauses it; clicking it again resumes.
    final song = library.all.firstWhere((t) => t.isCached);
    expect((await playByTap(tester, song)).ok, isTrue);
    await tapSong(tester, song);
    await waitUntil(tester, () => !player.playing.value, what: 'pause');
    // mpv reports the audio already in the output buffer once more (about
    // 0.1 s), then the position must stand still.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final pausedAt = player.player.state.position;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(player.player.state.position, pausedAt, reason: 'stays paused');
    await tapSong(tester, song);
    await waitUntil(tester, () => player.playing.value, what: 'resume');

    // Ctrl+F after clicking a song focuses search; typing filters with
    // matches inside words; Enter plays the first result; Esc clears.
    final field = find.byType(TextField);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
      reason: 'Ctrl+F focuses search',
    );
    // A query from inside a title whose first result is not the song that
    // is playing (Enter on that one would pause it instead).
    late Track target;
    for (final candidate in library.all.where(
      (t) => t.title.length >= 5 && !t.isGone,
    )) {
      await tester.enterText(field, candidate.title.substring(1, 5));
      await tester.pump();
      target = candidate;
      if (library.visible.first.id != player.current?.id) break;
    }
    expect(library.visible.map((t) => t.id), contains(target.id));
    expect(library.visible.length, lessThan(library.all.length));
    final first = library.visible.first;
    final result = player.timings.first;
    await tester.testTextInput.receiveAction(TextInputAction.done);
    PlayTiming? enterTiming;
    unawaited(result.then((t) => enterTiming = t));
    await waitUntil(tester, () => enterTiming != null, what: 'Enter plays');
    expect(enterTiming!.ok, isTrue);
    expect(player.current?.id, first.id, reason: 'Enter plays first result');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(library.searchText.text, isEmpty, reason: 'Esc clears search');
    expect(library.visible.length, library.all.length);

    // Search finds a real album title, which VK's song reply never said.
    await tester.enterText(field, 'байпол');
    await tester.pump();
    expect(
      library.visible.map((t) => t.title),
      contains('Я и одиночество'),
      reason: 'search finds the real album title',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(library.searchText.text, isEmpty);

    // Player controls on real playback, used through the player bar.
    Future<PlayTiming> waitForTiming(
      Future<PlayTiming> result,
      String what, {
      Duration timeout = const Duration(seconds: 25),
    }) async {
      PlayTiming? timing;
      unawaited(result.then((t) => timing = t));
      await waitUntil(
        tester,
        () => timing != null,
        timeout: timeout,
        what: what,
      );
      return timing!;
    }

    Future<PlayTiming> tapForTiming(String key) async {
      final result = player.timings.first;
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
      return waitForTiming(result, 'play result of $key');
    }

    /// Clicks the seek bar at [fraction] of its length, like a mouse click.
    Future<void> tapSeekAt(double fraction) async {
      final bar = tester.getRect(find.byKey(const ValueKey('seek')));
      // The track is inset by the handle's overlay radius (12 px) per side.
      final x = bar.left + 12 + (bar.width - 24) * fraction;
      await tester.tapAt(Offset(x, bar.center.dy));
      await tester.pump();
    }

    // A seek in a stream waits for VK to send audio from the new place.
    // On 2026-10-30 at night VK sent 256 KB in 3 to 42 s, so up to 60 s;
    // the measured time is printed.
    Future<void> waitForPosition(bool Function(Duration) ok, String what) =>
        waitUntil(
          tester,
          () => ok(player.position),
          timeout: const Duration(seconds: 60),
          what: what,
        );

    // A streamed song whose neighbours in the list play, long enough to seek.
    final list = library.visible;
    final i = [for (var k = 1; k + 1 < list.length; k++) k].firstWhere(
      (k) =>
          !list[k].isCached &&
          list[k].id != player.current?.id &&
          list[k].durationSec >= 60 &&
          playedOk.containsAll([list[k - 1].id, list[k].id, list[k + 1].id]),
    );
    expect((await playByTap(tester, list[i], label: 'stream song')).ok, isTrue);

    // Seek: a click at the middle of the bar moves the streamed song there
    // and it keeps playing from there.
    final length = player.duration;
    final seekRequests = <ProxyRequestLog>[];
    final seekListening = player.proxyRequests.listen(seekRequests.add);
    final seekClock = Stopwatch()..start();
    final seekStartedAt = DateTime.now();
    await tapSeekAt(0.5);
    await waitForPosition(
      (at) => (at - length * 0.5).abs() < length * 0.06,
      'seek to the middle',
    );
    final afterSeek = player.position;
    // A stream continues once mpv's new ranged request brings audio.
    await waitForPosition(
      (at) => at > afterSeek + const Duration(milliseconds: 300),
      'playing on after the seek',
    );
    final seekResumeMs = seekClock.elapsedMilliseconds;
    final seekEndedAt = DateTime.now();
    // A seek past what mpv holds must ask VK for a range; reading the song
    // up to the new place took up to 22 s (bug of 2026-10-30). A seek
    // inside what is already buffered may skip the request, and is quick.
    // The ranged request is logged when it ends, so it is checked after
    // the next song starts (below).
    bool seekRanged() => seekRequests.any(
      (r) =>
          r.fromByte != null &&
          !r.startedAt.isBefore(seekStartedAt) &&
          r.startedAt.isBefore(seekEndedAt),
    );

    // Previous after 3 s restarts the song; right after that it goes to the
    // previous song of the list; Next comes back.
    await tester.tap(find.byKey(const ValueKey('prev')));
    await tester.pump();
    await waitForPosition((at) => at < const Duration(seconds: 2), 'restart');
    expect(player.current?.id, list[i].id, reason: 'same song restarted');
    expect((await tapForTiming('prev')).ok, isTrue);
    expect(player.current?.id, list[i - 1].id, reason: 'previous song');
    expect((await tapForTiming('next')).ok, isTrue);
    expect(player.current?.id, list[i].id, reason: 'Next');

    // A song that ends moves on to the next song of the list.
    var ended = player.timings.first;
    await playback.seek(player.duration - const Duration(seconds: 2));
    final advanced = await waitForTiming(
      ended,
      'auto-advance',
      timeout: const Duration(seconds: 90),
    );
    expect(advanced.ok, isTrue);
    expect(player.current?.id, list[i + 1].id, reason: 'auto-advance');

    // Repeat one plays the same song again when it ends.
    await tester.tap(find.byKey(const ValueKey('repeat')));
    await tester.tap(find.byKey(const ValueKey('repeat')));
    await tester.pump();
    expect(playback.repeat, Repeat.one);
    ended = player.timings.first;
    await playback.seek(player.duration - const Duration(seconds: 2));
    expect(
      (await waitForTiming(
        ended,
        'repeat one',
        timeout: const Duration(seconds: 90),
      )).ok,
      isTrue,
    );
    expect(player.current?.id, list[i + 1].id, reason: 'same song again');
    await tester.tap(find.byKey(const ValueKey('repeat')));
    await tester.pump();
    expect(playback.repeat, Repeat.off);

    // Shuffle: Next picks another song of the list.
    await tester.tap(find.byKey(const ValueKey('shuffle')));
    await tester.pump();
    expect(playback.shuffle, isTrue);
    await tapForTiming('next');
    expect(player.current?.id, isNot(list[i + 1].id));
    expect(list.map((t) => t.id), contains(player.current?.id));
    await tester.tap(find.byKey(const ValueKey('shuffle')));
    await tester.pump();
    expect(playback.shuffle, isFalse);

    // Play next and Add to queue, by right click on real rows: Up next shows
    // the queued songs, one can be removed, the others play in order before
    // the list goes on. Neighbours of the stream song are known to play.
    // Shuffle may have landed on that song, and a click on the playing song
    // pauses it instead of giving a play result.
    if (player.current?.id == list[i - 1].id) {
      // ignore: avoid_print
      print('shuffle landed on the song before the queue, moving off it');
      await playByTap(tester, list[i], label: 'away from that song');
    }
    await playByTap(tester, list[i - 1], label: 'before the queue');
    Future<void> queueByMenu(Track track, String menuKey) async {
      library.scroll.jumpTo(
        (list.indexOf(track) * rowHeight).clamp(
          0,
          library.scroll.position.maxScrollExtent,
        ),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(ValueKey('song-${track.id}')),
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey(menuKey)));
      await tester.pumpAndSettle();
    }

    final queuedSong = list.firstWhere(
      (t) => playedOk.contains(t.id) && !{list[i - 1], list[i]}.contains(t),
    );
    final removedSong = list.lastWhere((t) => playedOk.contains(t.id));
    await queueByMenu(queuedSong, 'menu-add-to-queue');
    await queueByMenu(removedSong, 'menu-play-next');
    expect(player.current?.id, list[i - 1].id, reason: 'playing song goes on');
    expect(
      [for (final t in playback.queue.queued) t.id],
      [removedSong.id, queuedSong.id],
    );
    // Up next in the bottom bar (the layout saved in `feel`): a button with
    // the count opens the list, and a song can be removed from it.
    expect(playback.queue.queued, hasLength(2));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('up-next-open')),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('up-next-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queued-1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('queued-remove-0')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queued-1')), findsNothing);
    expect(find.byKey(const ValueKey('queued-0')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queued-0')), findsNothing);

    // The side panel shows the same queue with a real song on screen.
    await tester.tap(find.byKey(const ValueKey('dock-side')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('queued-0')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('dock-bottom')));
    await tester.pumpAndSettle();

    ended = player.timings.first;
    await playback.seek(player.duration - const Duration(seconds: 2));
    expect(
      (await waitForTiming(
        ended,
        'queued song after the current one ends',
        timeout: const Duration(seconds: 90),
      )).ok,
      isTrue,
    );
    expect(player.current?.id, queuedSong.id, reason: 'queued song plays');
    expect(playback.queue.queued, isEmpty);
    ended = player.timings.first;
    await playback.seek(player.duration - const Duration(seconds: 2));
    expect(
      (await waitForTiming(
        ended,
        'the list after the queue',
        timeout: const Duration(seconds: 90),
      )).ok,
      isTrue,
    );
    expect(player.current?.id, list[i].id, reason: 'the list goes on');
    // ignore: avoid_print
    print('Queue: Play next, Add to queue, remove, order all ok');

    if (Platform.isWindows) {
      // The smallest window, by a real resize that Windows limits: the song
      // list keeps three rows, the column that does not fit goes, and a song
      // still plays from a row and seeks from the bar.
      final window = OwnWindow.find();
      final normalFrame = window.frameSize;
      window.resize(100, 100);
      try {
        await waitUntil(
          tester,
          () => find.byKey(const ValueKey('list-header')).evaluate().isEmpty,
          what: 'the short layout after a real resize',
        );
      } on TestFailure {
        final view = tester.view;
        // ignore: avoid_print
        print(
          'resize: frame before $normalFrame, now ${window.frameSize}, client '
          '${window.clientSize}, scale ${window.scale}; Flutter view '
          '${view.physicalSize} at ${view.devicePixelRatio}',
        );
        rethrow;
      }
      await tester.pumpAndSettle();
      final (smallWidth, smallHeight) = window.clientSize;
      expect(smallWidth, closeTo(480 * window.scale, 1));
      expect(smallHeight, closeTo(440 * window.scale, 1));
      expect(find.text('Album'), findsNothing);
      expect(
        library.scroll.position.viewportDimension,
        greaterThanOrEqualTo(3 * rowHeight),
      );
      // Not list[i]: that one is playing, and a click would only pause it.
      final smallWindowSong = list[i + 1];
      expect(
        (await playByTap(tester, smallWindowSong, label: 'small window')).ok,
        isTrue,
      );
      await tapSeekAt(0.5);
      await waitForPosition(
        (at) => at.inSeconds >= smallWindowSong.durationSec * 0.4,
        'a seek in the smallest window',
      );
      window.resize(normalFrame.$1, normalFrame.$2);
      await waitUntil(
        tester,
        () => find.byKey(const ValueKey('list-header')).evaluate().isNotEmpty,
        what: 'the normal layout after a real resize',
      );
      await tester.pumpAndSettle();
      // ignore: avoid_print
      print(
        'Smallest window: $smallWidth x $smallHeight px at '
        'scale ${window.scale}, a row played and the bar seeked',
      );
    } else {
      // ignore: avoid_print
      print(
        'Smallest window: skipped, own_window.dart reads the window through Windows only',
      );
    }

    // The time label switches between total and remaining time. (The song
    // shuffle picked may be one VK blocks; then a known good one is used.)
    if (!player.currentLoaded) {
      expect(
        (await playByTap(tester, list[i], label: 'stream song')).ok,
        isTrue,
      );
    }
    final timeLabel = find.descendant(
      of: find.byKey(const ValueKey('time')),
      matching: find.byType(Text),
    );
    expect(tester.widget<Text>(timeLabel).data, isNot(startsWith('-')));
    await tester.tap(find.byKey(const ValueKey('time')));
    await tester.pump();
    expect(tester.widget<Text>(timeLabel).data, startsWith('-'));
    await tester.tap(find.byKey(const ValueKey('time')));
    await tester.pump();

    // Volume reaches mpv; mute and unmute never unmute an app started with
    // --muted.
    final mpv = player.player.platform as NativePlayer;
    final volumeBar = tester.getRect(find.byKey(const ValueKey('volume')));
    await tester.tapAt(
      Offset(
        volumeBar.left + 12 + (volumeBar.width - 24) * 0.3,
        volumeBar.center.dy,
      ),
    );
    await tester.pump();
    await waitUntil(
      tester,
      () => (playback.volume - 30).abs() < 8,
      what: 'volume slider',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final mpvVolume = double.parse(await mpv.getProperty('volume'));
    expect((mpvVolume - playback.volume).abs(), lessThan(0.6));
    // The speed gate proves a saved volume comes back after a restart.
    final savedVolume = LibraryStore.open(p.join(copyDir, 'library.db'));
    expect(
      double.parse(savedVolume.readSetting(PlaybackController.volumeSetting)!),
      closeTo(playback.volume, 0.1),
      reason: 'letting go of the slider saves the volume',
    );
    savedVolume.close();
    await tester.tap(find.byKey(const ValueKey('mute')));
    await tester.pump();
    expect(playback.mutedByUser, isTrue);
    await tester.tap(find.byKey(const ValueKey('mute')));
    await tester.pump();
    expect(playback.mutedByUser, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await mpv.getProperty('mute'), 'yes', reason: 'agent runs muted');

    // Space pauses and resumes when no text field has the focus.
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(player.playing.value, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await waitUntil(tester, () => !player.playing.value, what: 'Space pause');
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await waitUntil(tester, () => player.playing.value, what: 'Space resume');
    // In the search box Space is a character and never pauses the song.
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 300));
    expect(player.playing.value, isTrue, reason: 'Space in the search box');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    // The player's keys on real playback: arrows seek and change the volume
    // in mpv, Ctrl+arrow changes the song, Ctrl+M mutes.
    await playback.seek(const Duration(seconds: 30));
    await waitUntil(
      tester,
      // Both ends: the song may already be past 30 s, so a lower bound alone
      // would hold before the seek back has landed.
      () =>
          player.position >= const Duration(seconds: 30) &&
          player.position < const Duration(seconds: 40),
      what: 'seek before the keys',
      timeout: const Duration(seconds: 60),
    );
    final beforeKey = player.position;
    final seeksBeforeKeys = player.relativeSeeksSent;
    // Where the arrows can go instead of a seek, for the failure line below:
    // a key Flutter believes is held (Alt makes them Back and Forward), the
    // focused widget (a text field or slider keeps them) and the view.
    String keyState() {
      final focus = FocusManager.instance.primaryFocus;
      final context = focus?.context;
      return 'keys held ${HardwareKeyboard.instance.logicalKeysPressed}, '
          'focus ${focus?.debugLabel ?? focus?.runtimeType}, '
          'in text field ${context?.findAncestorWidgetOfExactType<EditableText>() != null}, '
          'on slider ${context?.findAncestorWidgetOfExactType<Slider>() != null}, '
          'view ${library.view}, search "${library.searchText.text}"';
    }

    final arrowStateBefore = keyState();
    final rightHandled = await tester.sendKeyEvent(
      LogicalKeyboardKey.arrowRight,
    );
    await waitUntil(
      tester,
      () => player.position >= beforeKey + const Duration(seconds: 4),
      what: 'Right moves 5 s on',
      timeout: const Duration(seconds: 60),
    );
    final afterRight = player.position;
    final seeksAfterRight = player.relativeSeeksSent;
    final leftHandled = await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    try {
      await waitUntil(
        tester,
        () => player.position <= afterRight - const Duration(seconds: 3),
        what: 'Left moves 5 s back',
        timeout: const Duration(seconds: 60),
      );
    } on TestFailure {
      // Says whether mpv is stuck in the seek, waiting for the network, or
      // somewhere else than the app believes.
      // Whether a handler took each key, and the relative seeks the player
      // sent to mpv for Right and since Left.
      final state = <String>[
        'app position ${player.position}, after Right $afterRight',
        'Right handled $rightHandled, Left handled $leftHandled',
        'seeks sent for Right ${seeksAfterRight - seeksBeforeKeys}, '
            'since Left ${player.relativeSeeksSent - seeksAfterRight}',
        'before Right: $arrowStateBefore',
        'now: ${keyState()}',
      ];
      for (final name in const [
        'time-pos',
        'seeking',
        'paused-for-cache',
        'core-idle',
        'pause',
        'eof-reached',
        'duration',
        'demuxer-via-network',
      ]) {
        state.add('$name=${await mpv.getProperty(name)}');
      }
      // ignore: avoid_print
      print('Left did not land: ${state.join(', ')}');
      rethrow;
    }
    final volumeBefore = playback.volume;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(playback.volume, closeTo(volumeBefore + 5, 0.1));
    expect(
      double.parse(await mpv.getProperty('volume')),
      closeTo(playback.volume, 0.6),
      reason: 'Up reaches mpv',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(playback.mutedByUser, isTrue, reason: 'Ctrl+M');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(playback.mutedByUser, isFalse, reason: 'Ctrl+M again');
    final keyedFrom = player.current!.id;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await waitUntil(
      tester,
      () => player.current?.id != keyedFrom,
      what: 'Ctrl+Right changes the song',
    );
    // ignore: avoid_print
    print('Keys: Right, Left, Up, Down, Ctrl+M, Ctrl+Right all ok');
    // The song after that key may be one VK blocks: back to a good one.
    await waitUntil(
      tester,
      () => player.currentLoaded || !player.playing.value,
      what: 'the song after Ctrl+Right',
      timeout: const Duration(seconds: 60),
    );
    if (!player.currentLoaded) {
      expect(
        (await playByTap(tester, list[i], label: 'stream song')).ok,
        isTrue,
      );
    }

    // Type to jump on real rows: Cyrillic letters reach a song far down
    // without filtering, its row comes into view, Down walks the matches,
    // Enter plays it for real, a text with no match says so, Esc ends it.
    FocusManager.instance.primaryFocus?.unfocus();
    library.scroll.jumpTo(0);
    await tester.pump();
    Future<void> typeOnList(String text) async {
      for (final character in text.split('')) {
        await tester.sendKeyEvent(
          LogicalKeyboardKey.keyA,
          character: character,
        );
      }
      await tester.pump();
    }

    final cyrillicTitle = RegExp('^[а-яА-Я]{3}');
    final jumpTarget = library.visible.lastWhere(
      (t) =>
          playedOk.contains(t.id) &&
          t.id != player.current?.id &&
          cyrillicTitle.hasMatch(t.title),
    );
    final jumpText = jumpTarget.title.substring(0, 3);
    final rowsBefore = library.visible.length;
    await typeOnList(jumpText);
    expect(library.visible, hasLength(rowsBefore), reason: 'jump filters none');
    expect(library.jump.row, isNotNull, reason: 'letters found a row');
    final jumpMatches = library.jump.matchCount;
    for (var step = 1; step < jumpMatches; step++) {
      if (library.visible[library.jump.row!].id == jumpTarget.id) break;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    }
    await tester.pump();
    expect(library.visible[library.jump.row!].id, jumpTarget.id);
    expect(
      find.byKey(ValueKey('song-${jumpTarget.id}')),
      findsOneWidget,
      reason: 'the row is on screen',
    );
    final jumpResult = player.timings.first;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    final jumpPlay = await waitForTiming(jumpResult, 'Enter on the jumped row');
    expect(jumpPlay.ok, isTrue);
    expect(player.current?.id, jumpTarget.id, reason: 'Enter plays the row');
    expect(library.jump.row, isNull, reason: 'Enter ends the jump');
    await typeOnList('ъъъ');
    expect(library.jump.matchCount, 0);
    expect(find.textContaining('no match'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(library.jump.isTyping, isFalse, reason: 'Esc ends the jump');
    // Ctrl+Backspace takes back the last word only, and the matches return.
    await typeOnList('$jumpText ъъъ');
    expect(library.jump.matchCount, 0);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(library.jump.text, '$jumpText ');
    expect(library.jump.matchCount, jumpMatches);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    // ignore: avoid_print
    print(
      'Type to jump: "$jumpText" reached row '
      '${library.visible.indexOf(jumpTarget)} of $rowsBefore, '
      '$jumpMatches matches, played in ${jumpPlay.toSoundMs} ms',
    );

    // Going to the playing song, on real rows: the song was started by Enter
    // from the whole list. From History a click on the player's title comes
    // back to its row, Alt+Left and Alt+Right walk the places, Ctrl+L does it
    // by key, and the scroll offset comes back too.
    final playingRow = library.visible.indexWhere(
      (t) => t.id == player.current?.id,
    );
    final rowKey = ValueKey('song-${player.current?.id}');
    library.scroll.jumpTo(0);
    await tester.pump();
    library.showView(const LibraryView(ViewKind.history));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('go-to-song')));
    await tester.pump();
    await tester.pump();
    expect(library.view, LibraryView.songs, reason: 'the title goes to Songs');
    expect(library.jump.row, playingRow, reason: 'the row is outlined');
    expect(find.byKey(rowKey), findsOneWidget, reason: 'the row is on screen');
    final revealedAt = library.scroll.offset;
    Future<void> pressAlt(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      await tester.pump();
    }

    await pressAlt(LogicalKeyboardKey.arrowLeft);
    expect(library.view, const LibraryView(ViewKind.history));
    await pressAlt(LogicalKeyboardKey.arrowLeft);
    expect(library.view, LibraryView.songs);
    expect(library.scroll.offset, 0, reason: 'the old place had the top');
    await pressAlt(LogicalKeyboardKey.arrowRight);
    await pressAlt(LogicalKeyboardKey.arrowRight);
    expect(library.scroll.offset, revealedAt, reason: 'and back to the row');
    library.showView(const LibraryView(ViewKind.history));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump();
    expect(library.view, LibraryView.songs, reason: 'Ctrl+L');
    expect(library.jump.row, playingRow);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    // ignore: avoid_print
    print(
      'Go to the song: row $playingRow of ${library.visible.length}, '
      'title click, Ctrl+L, Alt+Left, Alt+Right ok',
    );

    // Filters (plan 04, C2) on the real library and the plays of this run.
    // The Plays numbers must equal a count made here from History with the
    // counting rule; then the chips, the search, a sort, the Custom picker
    // and Save as view are used through the screen.
    final filters = library.filters!;
    filters
      ..showAllSongs()
      ..setPeriod(const PlayPeriod.all());
    await tester.pump();
    expect(filters.loaded, isTrue, reason: 'play numbers read after start');
    final counted = <int, int>{};
    final todayCounted = <int, int>{};
    final today = DayRange.day(DateTime.now());
    final checkStore = LibraryStore.open(p.join(copyDir, 'library.db'));
    try {
      for (final play in checkStore.history(limit: 1 << 30)) {
        final song = library.byId(play.trackId);
        if (song == null) continue;
        final counts = isCountedPlay(
          listenedMs: play.listenedMs,
          ended: play.ended,
          durationSec: song.durationSec,
        );
        if (!counts) continue;
        counted[song.id] = (counted[song.id] ?? 0) + 1;
        if (today.contains(play.playedAtMs)) {
          todayCounted[song.id] = (todayCounted[song.id] ?? 0) + 1;
        }
      }
    } finally {
      checkStore.close();
    }
    final countMismatches = [
      for (final song in library.all)
        if ((filters.allTimePlays(song.id)?.plays ?? 0) !=
            (counted[song.id] ?? 0))
          '${songName(song)}: app ${filters.allTimePlays(song.id)?.plays}, '
              'History ${counted[song.id]}',
    ];
    expect(countMismatches, isEmpty, reason: 'Plays equal the History');
    // The run skips through songs, so its own plays rarely count; the
    // library's older plays do.
    expect(counted, isNotEmpty, reason: 'the library has counted plays');

    // Artist chip: the playing song's artist, picked in its menu.
    final artist = player.current!.artist;
    await tester.pump();
    if (find.byKey(const ValueKey('chip-artist')).evaluate().isEmpty) {
      // ignore: avoid_print
      print(
        'no artist chip: view ${library.view.kind.name}, window client '
        '${Platform.isWindows ? OwnWindow.find().clientSize : '-'}, '
        'Filters button '
        '${find.byKey(const ValueKey('filters-button')).evaluate().length}, '
        'side panel ${find.byKey(const ValueKey('dock-bottom')).evaluate().length}',
      );
    }
    await tester.tap(find.byKey(const ValueKey('chip-artist')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('artist-search')), artist);
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('option-$artist')));
    await tester.pump();
    Navigator.of(tester.element(find.byType(RuleMenu))).pop();
    await tester.pumpAndSettle();
    final byArtist = library.all.where((t) => t.artist == artist).length;
    expect(library.visible.length, byArtist);
    expect(library.visible.every((t) => t.artist == artist), isTrue);

    // Is not: every other song.
    filters.setRule(
      filters.filter.ruleFor(FilterField.artist)!.copyWith(negate: true),
    );
    await tester.pump();
    expect(library.visible.length, library.all.length - byArtist);
    filters.removeField(FilterField.artist);

    // Plays 1 or more today, through the Custom picker's days: the songs
    // this run counted, sorted by plays, most first; search narrows them.
    await tester.tap(find.byKey(const ValueKey('period-custom')));
    await tester.pumpAndSettle();
    if (find.text('Exact days').evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('picker-exact')));
      await tester.pumpAndSettle();
    }
    final now = DateTime.now();
    final dayKey = ValueKey('day-${now.year}-${now.month}-${now.day}');
    await tester.tap(find.byKey(dayKey));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('picker-apply')));
    await tester.pumpAndSettle();
    expect(filters.period, PlayPeriod.custom(today));
    filters.setRule(const FilterRule(FilterField.plays, values: {'1'}));
    await tester.pump();
    expect(
      {for (final t in library.visible) t.id},
      todayCounted.keys.toSet(),
      reason: 'Plays 1+ today lists the songs counted today',
    );
    // All time: the songs with counted plays, most played first.
    filters.setPeriod(const PlayPeriod.all());
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('sort-plays')));
    await tester.pump();
    expect(
      {for (final t in library.visible) t.id},
      counted.keys.toSet(),
      reason: 'Plays 1+ of all time lists the songs with counted plays',
    );
    final most = counted.values.reduce(max);
    expect(filters.periodPlays(library.visible.first.id)?.plays, most);
    final searched = library.visible.last;
    final word = searchWords(searched.title).first;
    library.searchText.text = word;
    await tester.pump();
    expect(library.visible.map((t) => t.id), contains(searched.id));
    expect(
      library.visible.every((t) => counted.containsKey(t.id)),
      isTrue,
      reason: 'the search keeps the filter',
    );
    library.searchText.clear();
    await tester.pump();

    // Save as view: the automatic name, the sidebar, and back.
    await tester.tap(find.byKey(const ValueKey('save-view')));
    await tester.pumpAndSettle();
    final suggested = tester
        .widget<TextField>(find.byKey(const ValueKey('view-name')))
        .controller!
        .text;
    await tester.tap(find.byKey(const ValueKey('view-name-ok')));
    await tester.pumpAndSettle();
    final savedView = filters.views.last;
    expect(savedView.name, suggested);
    final shownToday = library.visible.length;
    await tester.tap(find.byKey(const ValueKey('nav-songs')));
    await tester.pump();
    expect(library.visible.length, library.all.length);
    await tester.tap(find.byKey(ValueKey('nav-view-${savedView.id}')));
    await tester.pump();
    expect(library.visible.length, shownToday);
    filters
      ..deleteView(savedView.id)
      ..showAllSongs()
      ..setPeriod(const PlayPeriod.month());
    await tester.pump();
    // ignore: avoid_print
    print(
      'Filters: Plays equal History for ${library.all.length} songs '
      '(${counted.length} with counted plays, ${todayCounted.length} today); '
      'Artist "$artist" $byArtist songs, is not ok; Custom today picked; '
      'Plays 1+ of all time $shownToday songs, sorted, searched; view '
      '"$suggested" saved and opened',
    );

    // Stats (plan 04, D1) over all time: the tiles equal the History count
    // made above, the top song has the most counted plays and plays when
    // clicked, an artist row opens Songs with that artist's chip, an album
    // row opens the album.
    String textsOf(Finder parent) => find
        .descendant(of: parent, matching: find.byType(Text))
        .evaluate()
        .map((e) => (e.widget as Text).data ?? '')
        .join(' | ');
    filters.setPeriod(const PlayPeriod.all());
    final statsClock = Stopwatch()..start();
    await tester.tap(find.byKey(const ValueKey('nav-stats')));
    await tester.pump();
    statsClock.stop();
    expect(library.view.kind, ViewKind.stats);
    final countedPlays = counted.values.fold(0, (a, b) => a + b);
    expect(
      textsOf(find.byKey(const ValueKey('stats-tile-plays'))),
      contains('| $countedPlays |'),
      reason: 'Counted plays tile equals History',
    );
    expect(
      textsOf(find.byKey(const ValueKey('stats-tile-songs'))),
      contains('| ${counted.length} |'),
      reason: 'Songs played tile equals History',
    );
    // Artists by identity (plan 09, R5): a song with two artists counts for
    // each, two spellings of one VK artist are one; a song with no credit
    // counts its artist text.
    final artistIndex = screen.artists!.index;
    List<({String key, String name})> identitiesOf(int id) {
      final known = artistIndex.artistsOf(id);
      if (known.isNotEmpty) {
        return [for (final a in known) (key: a.key, name: a.name)];
      }
      final text = library.byId(id)!.artist;
      return [(key: 'text:$text', name: text)];
    }

    final countedArtists = {
      for (final id in counted.keys)
        for (final artist in identitiesOf(id)) artist.key,
    };
    final countedTexts = {
      for (final id in counted.keys) library.byId(id)!.artist,
    };
    expect(
      textsOf(find.byKey(const ValueKey('stats-tile-artists'))),
      contains('| ${countedArtists.length} |'),
      reason: 'Artists played tile equals History',
    );
    final topSong = library.all.firstWhere(
      (t) =>
          counted[t.id] == most &&
          textsOf(find.byKey(const ValueKey('stats-row-0'))).contains(t.title),
    );
    await tester.tap(find.byKey(const ValueKey('stats-row-0')));
    await tester.pump();
    await waitUntil(
      tester,
      () => player.current?.id == topSong.id,
      what: 'the top song to start from Stats',
    );
    await tester.tap(find.byKey(const ValueKey('stats-tab-artists')));
    await tester.pump();
    final topRow = textsOf(find.byKey(const ValueKey('stats-row-0')));
    final topArtist = [for (final id in counted.keys) ...identitiesOf(id)]
        .firstWhere((a) => topRow.contains('| ${a.name} | '));
    await tester.tap(find.byKey(const ValueKey('stats-row-0')));
    await tester.pump();
    var artistOpened = 'artist row opened ';
    if (topArtist.key.startsWith('text:')) {
      // No credit: Songs with that artist text's chip.
      final text = topArtist.name;
      expect(library.view, LibraryView.songs);
      expect(filters.filter.ruleFor(FilterField.artist)?.values, {text});
      expect(
        library.visible.every((t) => t.artist == text),
        isTrue,
        reason: 'an artist row opens that artist',
      );
      artistOpened += 'Songs filtered';
    } else {
      // An artist the index knows: its page (D3).
      expect(library.view, LibraryView(ViewKind.artist, artist: topArtist.key));
      expect(find.byKey(const ValueKey('artist-page-name')), findsOneWidget);
      library.goBack();
      await tester.pump();
      expect(library.view.kind, ViewKind.stats, reason: 'Back returns');
      artistOpened += 'its artist page';
    }
    await tester.tap(find.byKey(const ValueKey('nav-stats')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('stats-tab-albums')));
    await tester.pump();
    var albumOpened = 'no album with counted plays';
    if (find.byKey(const ValueKey('stats-row-0')).evaluate().isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('stats-row-0')));
      await tester.pump();
      expect(library.view.kind, ViewKind.album);
      albumOpened = 'album opened';
      library.goBack();
      await tester.pump();
      expect(library.view.kind, ViewKind.stats, reason: 'Back returns');
    }
    // ignore: avoid_print
    print(
      'Stats: opened in ${statsClock.elapsedMilliseconds} ms; tiles equal '
      'History ($countedPlays plays, ${counted.length} songs, '
      '${countedArtists.length} artists by identity, ${countedTexts.length} '
      'artist texts); top song played on click; $artistOpened; $albumOpened',
    );

    // Calendar tab and year report (plan 04, D2), against a count made here
    // from History. The song started above is stopped first: heard time
    // grows every 5 s while a song plays.
    await player.stop();
    await tester.pump(const Duration(milliseconds: 300));
    final calNow = DateTime.now();
    final todayPlays = <HistoryEntry>[];
    var todayHeard = 0, todayCounted2 = 0, yearCounted = 0, yearHeard = 0;
    final calStore = LibraryStore.open(p.join(copyDir, 'library.db'));
    try {
      for (final play in calStore.history(limit: 1 << 30).reversed) {
        final song = library.byId(play.trackId);
        final counts =
            song != null &&
            isCountedPlay(
              listenedMs: play.listenedMs,
              ended: play.ended,
              durationSec: song.durationSec,
            );
        if (DayRange.year(calNow.year).contains(play.playedAtMs)) {
          yearHeard += play.listenedMs ?? 0;
          if (counts) yearCounted++;
        }
        if (!today.contains(play.playedAtMs)) continue;
        todayPlays.add(play);
        todayHeard += play.listenedMs ?? 0;
        if (counts) todayCounted2++;
      }
    } finally {
      calStore.close();
    }
    final calendarClock = Stopwatch()..start();
    await tester.tap(find.byKey(const ValueKey('stats-tab-calendar')));
    await tester.pump();
    calendarClock.stop();
    final todayKey = 'cal-day-${isoDay(today.first)}';
    expect(
      tester.widget<Tooltip>(find.byKey(ValueKey(todayKey))).message,
      '${calendarDayText(today.first)}: ${listenedText(todayHeard)}',
      reason: "today's square says the time heard in History",
    );
    final panel = find.byKey(const ValueKey('cal-panel'));
    expect(textsOf(panel), contains(calendarDayText(today.first)));
    expect(
      textsOf(panel),
      contains(
        '${listenedText(todayHeard)}, ${todayPlays.length} plays, '
        '$todayCounted2 counted',
      ),
      reason: "the panel adds up today's plays as History does",
    );
    // Shift+click on yesterday: the two days.
    final yesterday = DateTime(calNow.year, calNow.month, calNow.day - 1);
    Future<void> reveal(Finder target) async {
      await tester.ensureVisible(target);
      await tester.pump();
    }

    await reveal(find.byKey(ValueKey(todayKey)));
    await tester.tap(find.byKey(ValueKey(todayKey)));
    await tester.pump();
    await reveal(find.byKey(ValueKey('cal-day-${isoDay(yesterday)}')));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.byKey(ValueKey('cal-day-${isoDay(yesterday)}')));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(textsOf(panel), contains('2 days: '));
    // Back to today; Play these songs starts the first song played today.
    await reveal(find.byKey(ValueKey(todayKey)));
    await tester.tap(find.byKey(ValueKey(todayKey)));
    await tester.pump();
    final firstToday = todayPlays
        .map((e) => library.byId(e.trackId))
        .firstWhere((t) => t != null)!;
    await reveal(find.byKey(const ValueKey('cal-play-all')));
    await tester.tap(find.byKey(const ValueKey('cal-play-all')));
    await tester.pump();
    await waitUntil(
      tester,
      () => player.current?.id == firstToday.id,
      what: "the first song of today to start from the Calendar",
    );
    // While that list plays its button says Pause and its rows carry the
    // playing mark (user, 2026-11-08); a click pauses it, not starts it over.
    final playAll = find.byKey(const ValueKey('cal-play-all'));
    await waitUntil(
      tester,
      () => player.playing.value && textsOf(playAll) == 'Pause',
      what: 'Play these songs to show Pause while its list plays',
    );
    expect(
      find.descendant(
        of: panel,
        matching: find.byKey(const ValueKey('playing-bars')),
      ),
      findsWidgets,
      reason: 'the playing song is marked in the Calendar panel',
    );
    await tester.tap(playAll);
    await waitUntil(
      tester,
      () => !player.playing.value && textsOf(playAll) == 'Play these songs',
      what: 'Pause to pause the Calendar list',
    );
    expect(player.current?.id, firstToday.id, reason: 'paused, not restarted');
    await tester.tap(playAll);
    await waitUntil(
      tester,
      () => player.playing.value && player.current?.id == firstToday.id,
      what: 'Play these songs to resume the paused song',
    );
    // The year report from the banner: this year's counted plays.
    final reportClock = Stopwatch()..start();
    // The banner tops a lazily built list: scroll back up to it.
    await tester.drag(
      find.byKey(const ValueKey('stats-page')),
      const Offset(0, 5000),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('stats-open-year')));
    await tester.pump();
    reportClock.stop();
    expect(library.view, LibraryView(ViewKind.yearReport, year: calNow.year));
    expect(
      textsOf(find.byKey(const ValueKey('year-tile-plays'))),
      contains('| $yearCounted |'),
      reason: 'the year report counts plays as History does',
    );
    // The song of the year: Play starts it and turns into Pause (user,
    // 2026-11-08); when it is already the playing song, Pause pauses it.
    final yearPlay = find.byKey(const ValueKey('year-play-song'));
    var yearButton = 'none';
    if (yearPlay.evaluate().isNotEmpty) {
      final before = textsOf(yearPlay);
      await tester.tap(yearPlay);
      await waitUntil(
        tester,
        () => before == 'Pause'
            ? !player.playing.value && textsOf(yearPlay) == 'Play'
            : player.playing.value && textsOf(yearPlay) == 'Pause',
        what: 'the song of the year button to turn from $before',
      );
      yearButton = '$before -> ${textsOf(yearPlay)}';
      if (!player.playing.value) {
        await tester.tap(yearPlay);
        await waitUntil(
          tester,
          () => player.playing.value,
          what: 'the song of the year to resume',
        );
      }
    }
    library.goBack();
    await tester.pump();
    expect(library.view.kind, ViewKind.stats, reason: 'Back returns');
    filters
      ..showAllSongs()
      ..setPeriod(const PlayPeriod.month());
    await tester.tap(find.byKey(const ValueKey('nav-songs')));
    await tester.pump();
    // ignore: avoid_print
    print(
      'Calendar: opened in ${calendarClock.elapsedMilliseconds} ms; today '
      '${listenedText(todayHeard)}, ${todayPlays.length} plays, '
      '$todayCounted2 counted, equal to History; Shift+click picked 2 days; '
      'Play these songs started ${firstToday.title}. Year report: opened '
      'in ${reportClock.elapsedMilliseconds} ms, $yearCounted counted plays '
      '(${listenedText(yearHeard)}) equal to History; song of the year '
      'button $yearButton; Back returned. Play these songs showed Pause '
      'and the playing mark, paused and resumed the same song',
    );

    // Favorites (plan 05), all by clicks: the player's heart makes the
    // playing song a favorite, the right-click menu another; Favorites lists
    // them newest first; the heart on a row (shown under the mouse) takes one
    // out; the database holds what the screen shows.
    final favoriteFirst = player.current!;
    await tester.tap(find.byKey(const ValueKey('player-heart')));
    await tester.pump();
    final favoriteSecond = library.visible.firstWhere(
      (t) => t.id != favoriteFirst.id && t.inLibrary,
    );
    library.scroll.jumpTo(0);
    await tester.pump();
    await tester.tap(
      find.byKey(ValueKey('song-${favoriteSecond.id}')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-favorite')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-favorites')));
    await tester.pump();
    expect(library.view.kind, ViewKind.favorites);
    expect(library.visible.map((t) => t.id), [
      favoriteSecond.id,
      favoriteFirst.id,
    ], reason: 'Favorites lists the newest favorite first');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      tester.getCenter(find.byKey(ValueKey('song-${favoriteFirst.id}'))),
    );
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('heart-${favoriteFirst.id}')));
    await tester.pump();
    await mouse.removePointer();
    expect(library.visible.map((t) => t.id), [favoriteSecond.id]);
    final favoritesStore = LibraryStore.open(p.join(copyDir, 'library.db'));
    try {
      expect(favoritesStore.favorites().map((f) => f.trackId), [
        favoriteSecond.id,
      ], reason: 'the database holds the favorites the screen shows');
    } finally {
      favoritesStore.close();
    }
    await tester.tap(
      find.byKey(ValueKey('song-${favoriteSecond.id}')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('menu-unfavorite')));
    await tester.pumpAndSettle();
    expect(library.visible, isEmpty);
    await tester.tap(find.byKey(const ValueKey('nav-songs')));
    await tester.pump();
    // ignore: avoid_print
    print(
      'Favorites: player heart, menu, Favorites newest first, row heart '
      'under the mouse took one out, database equal',
    );

    // Stored audio: a streamed song is saved while it plays and then plays
    // from disk; Download keeps a song; the cache limit removes cached
    // songs but never downloaded ones (storage: see B44 near the start).
    bool storedNow(Track t) => storage.stateOf(t).path != null;

    // Saves that go on (Stage I): a seek keeps the save of the song playing;
    // a song skipped after 5 s of play goes on saving in the background; a
    // song skipped sooner stops saving, and the lost save says why. On a fast
    // line VK sends a whole song in 2-4 s, before the skips come, so saves are
    // slowed here to 300 KB a second (still 7 times what a 320 kbit/s song
    // needs): a long song then takes half a minute, as on a slow day, and
    // every save below must still be running when its seek or skip comes.
    const saveRate = 300 * 1024;
    player.saveRateLimit = saveRate;
    final lostSaves = <LostSave>[];
    final lostWatch = player.lostSaves.listen(lostSaves.add);
    final unsaved = [
      for (final t in list)
        if (playedOk.contains(t.id) &&
            !storedNow(t) &&
            t.id != player.current?.id)
          t,
    ]..sort((a, b) => b.durationSec.compareTo(a.durationSec));
    final seekedSong = unsaved[0];
    final quickSkipped = unsaved[1];
    final afterSkips = unsaved[2];
    final keptClock = Stopwatch()..start();
    expect(
      (await playByTap(tester, seekedSong, label: 'song to seek in')).ok,
      isTrue,
    );
    final savingAtSeek = storage.isSaving(seekedSong);
    final seekTo = Duration(seconds: seekedSong.durationSec ~/ 2);
    await playback.seek(seekTo);
    await waitUntil(
      tester,
      () => player.position >= seekTo + const Duration(seconds: 6),
      timeout: const Duration(seconds: 60),
      what: 'six seconds of play after the seek',
    );
    final savingAtLateSkip = storage.isSaving(seekedSong);
    expect(
      (await playByTap(tester, quickSkipped, label: 'song skipped at once')).ok,
      isTrue,
    );
    final savingAtQuickSkip = storage.isSaving(quickSkipped);
    // Slowed, so each path below is really taken, not skipped by a fast save.
    expect(savingAtSeek, isTrue, reason: 'save running at the seek');
    expect(savingAtLateSkip, isTrue, reason: 'save running at the late skip');
    expect(savingAtQuickSkip, isTrue, reason: 'save running at the quick skip');
    expect(
      (await playByTap(tester, afterSkips, label: 'song after the skips')).ok,
      isTrue,
    );
    await waitUntil(
      tester,
      () => storedNow(seekedSong),
      timeout: const Duration(minutes: 5),
      what: 'the seeked, then skipped song saved',
    );
    final keptMs = keptClock.elapsedMilliseconds;
    final keptFile = storage.fileAt(storage.stateOf(seekedSong).path!);
    expect(keptFile.lengthSync(), greaterThan(100000));
    expect(File('${keptFile.path}.part').existsSync(), isFalse);
    expect(
      lostSaves.where((lost) => lost.label == 'song ${seekedSong.id}'),
      isEmpty,
    );
    if (savingAtQuickSkip) {
      await waitUntil(
        tester,
        () => !storage.isSaving(quickSkipped),
        what: 'the quickly skipped song stops saving',
      );
      expect(storedNow(quickSkipped), isFalse);
      final lost = lostSaves.singleWhere(
        (lost) => lost.label == 'song ${quickSkipped.id}',
      );
      expect(lost.reason, startsWith('skipped after '));
    }
    await lostWatch.cancel();
    player.saveRateLimit = null;
    // The song saved in the background after its late skip now plays from
    // disk.
    final keptPlay = await playByTap(
      tester,
      seekedSong,
      label: 'song saved after its late skip',
    );
    expect(keptPlay.ok, isTrue);
    expect(keptPlay.cached, isTrue, reason: 'plays from the kept save');
    // ignore: avoid_print
    print(
      'saves that go on (slowed to ${saveRate ~/ 1024} KB/s): seek with the '
      'save running: $savingAtSeek, skip '
      'after 6 s with the save running: $savingAtLateSkip, that song saved '
      'whole ${keptFile.lengthSync() ~/ 1024} KB after $keptMs ms; quick skip '
      'with the save running: $savingAtQuickSkip'
      '${savingAtQuickSkip ? ', stopped: ${lostSaves.firstWhere((l) => l.label == 'song ${quickSkipped.id}')}' : ''}; '
      // Every lost save by name: one that the step accepts must be explained.
      'lost saves seen: ${lostSaves.length} (${lostSaves.join(' | ')}); '
      'played again from disk in '
      '${keptPlay.toSoundMs} ms',
    );

    final streamable = [
      for (final t in list)
        if (playedOk.contains(t.id) &&
            !storedNow(t) &&
            t.id != player.current?.id)
          t,
    ];
    // The shortest songs, so a slow line still finishes them; saving and
    // downloading wait up to 5 minutes for the same reason.
    streamable.sort((a, b) => a.durationSec.compareTo(b.durationSec));
    final toCache = streamable[0];
    final toDownload = streamable[1];

    /// Watches a save of [song] the way the user sees it: the shares it
    /// goes through, and whether the row's mark filled and (when [playing])
    /// the seek bar's band moved. Returns what stops the watching.
    ({List<double> shares, bool Function() filled, VoidCallback stop})
    watchSave(WidgetTester tester, Track song, {required bool playing}) {
      final shares = <double>[];
      var filled = false;
      var bandSeen = !playing;
      void look() {
        final share = storage.savedShare(song);
        shares.add(share);
        filled =
            filled ||
            find.byKey(ValueKey('filling-${song.id}')).evaluate().isNotEmpty;
        if (playing && share > 0 && share < 1) {
          // Not tester.widget: a listener can run while a pump is under way.
          final seek =
              find.byKey(const ValueKey('seek')).evaluate().single.widget
                  as Slider;
          final band = seek.secondaryTrackValue ?? 0;
          bandSeen = bandSeen || (band > 0 && band < seek.max);
        }
      }

      storage.progress.addListener(look);
      return (
        shares: shares,
        filled: () => filled && bandSeen,
        stop: () => storage.progress.removeListener(look),
      );
    }

    final cacheClock = Stopwatch()..start();
    final cacheWatch = watchSave(tester, toCache, playing: true);
    expect(
      (await playByTap(tester, toCache, label: 'song to cache')).ok,
      isTrue,
    );
    await waitUntil(
      tester,
      () => storedNow(toCache),
      timeout: const Duration(minutes: 5),
      what: 'song saved while streaming',
    );
    cacheWatch.stop();
    expect(
      cacheWatch.shares.where((s) => s > 0 && s < 1).length,
      greaterThan(3),
      reason: 'the saved part grows along the way',
    );
    expect(
      cacheWatch.shares,
      orderedEquals([...cacheWatch.shares]..sort()),
      reason: 'the saved part only grows',
    );
    expect(
      cacheWatch.filled(),
      isTrue,
      reason: 'the row filled and the seek bar showed the saved part',
    );
    await tester.pump();
    final seekWhenSaved = tester.widget<Slider>(
      find.byKey(const ValueKey('seek')),
    );
    expect(
      seekWhenSaved.secondaryTrackValue,
      seekWhenSaved.max,
      reason: 'a stored song is saved all the way along the seek bar',
    );
    final cachedFile = storage.fileAt(storage.stateOf(toCache).path!);
    final cachedAfterMs = cacheClock.elapsedMilliseconds;
    expect(cachedFile.lengthSync(), greaterThan(100000));
    expect(storage.stateOf(toCache).pinned, isFalse, reason: 'cache only');
    expect(File('${cachedFile.path}.part').existsSync(), isFalse);
    await tester.pump();
    expect(
      find.byKey(
        ValueKey('mark-${toCache.id}-${Icons.cloud_done_outlined.codePoint}'),
      ),
      findsOneWidget,
      reason: 'the row shows the song as cached',
    );
    // Played again it comes from disk, at the cached-song speed.
    expect(
      (await playByTap(tester, toDownload, label: 'other song')).ok,
      isTrue,
    );
    final fromDisk = await playByTap(tester, toCache, label: 'cached song');
    expect(fromDisk.ok, isTrue);
    expect(fromDisk.cached, isTrue, reason: 'plays from the saved file');
    final savedLength = await loadedLength(tester);
    expect(
      (savedLength! - toCache.durationSec).abs(),
      lessThan(max(3.0, toCache.durationSec * 0.03)),
      reason: 'the saved file is the whole song',
    );

    // Download from the song's right-click menu.
    final downloadIndex = library.visible.indexWhere(
      (t) => t.id == toDownload.id,
    );
    library.scroll.jumpTo(
      (downloadIndex * rowHeight).clamp(
        0,
        library.scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(ValueKey('song-${toDownload.id}')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    // On a fast line the song may have been saved while it played.
    final downloadFetches = !storedNow(toDownload);
    final downloadWatch = watchSave(tester, toDownload, playing: false);
    await tester.tap(find.byKey(const ValueKey('menu-download')));
    await tester.pump();
    await waitUntil(
      tester,
      () => storage.stateOf(toDownload).pinned,
      timeout: const Duration(minutes: 5),
      what: 'download',
    );
    downloadWatch.stop();
    if (downloadFetches) {
      expect(
        downloadWatch.shares.where((s) => s > 0 && s < 1).length,
        greaterThan(3),
        reason: 'a download shows how far it got',
      );
      expect(
        downloadWatch.filled(),
        isTrue,
        reason: 'the row filled during the download',
      );
    }
    final downloadedFile = storage.fileAt(storage.stateOf(toDownload).path!);
    expect(downloadedFile.lengthSync(), greaterThan(100000));
    await tester.pump();
    expect(
      find.byKey(
        ValueKey('mark-${toDownload.id}-${Icons.download_done.codePoint}'),
      ),
      findsOneWidget,
      reason: 'the row shows the song as downloaded',
    );

    // The player bar's button downloads the playing (cached) song at once
    // and removes the download again. A slow download can outlast that song,
    // and the button belongs to whichever song plays by then.
    if (player.current?.id != toCache.id) {
      expect(
        (await playByTap(tester, toCache, label: 'cached song again')).ok,
        isTrue,
      );
    }
    await tester.tap(find.byKey(const ValueKey('download')));
    await tester.pump();
    expect(storage.stateOf(toCache).pinned, isTrue);
    await tester.tap(find.byKey(const ValueKey('download')));
    await tester.pump();
    expect(storage.stateOf(toCache).pinned, isFalse);

    // On this computer lists exactly what is stored, with each song's mark.
    Set<int> storedIds() => {
      for (final t in library.all)
        if (storedNow(t)) t.id,
    };
    await tester.tap(find.byKey(const ValueKey('nav-stored')));
    await tester.pump();
    expect(library.view, const LibraryView(ViewKind.stored));
    expect(library.visible.map((t) => t.id).toSet(), storedIds());
    final storedBefore = library.visible.length;
    expect(storedBefore, greaterThanOrEqualTo(2));
    Future<void> expectMark(Track song, IconData icon) async {
      final row = library.visible.indexWhere((t) => t.id == song.id);
      expect(row, isNonNegative, reason: '${song.id} is in the view');
      library.scroll.jumpTo(
        (row * rowHeight).clamp(0, library.scroll.position.maxScrollExtent),
      );
      await tester.pump();
      expect(
        find.byKey(ValueKey('mark-${song.id}-${icon.codePoint}')),
        findsOneWidget,
      );
    }

    await expectMark(toCache, Icons.cloud_done_outlined);
    await expectMark(toDownload, Icons.download_done);

    // A cache limit of 1 byte: every cached song goes except the one
    // playing; the downloaded song and its file stay. The view on screen
    // follows it.
    final settings = LibraryStore.open(p.join(copyDir, 'library.db'));
    settings.writeSetting(AudioStorage.limitSetting, '1');
    settings.close();
    final evicted = storage.applyLimit(keep: {player.current!.id});
    await tester.pump();
    expect(evicted, isNotEmpty);
    expect(library.visible.map((t) => t.id).toSet(), storedIds());
    expect(library.visible.length, storedBefore - evicted.length);
    expect(storage.stateOf(toDownload).pinned, isTrue);
    expect(downloadedFile.existsSync(), isTrue);
    expect(storedNow(toCache), isTrue, reason: 'playing now, kept');
    final stillCached = library.all.where(
      (t) =>
          storedNow(t) &&
          !storage.stateOf(t).pinned &&
          t.id != player.current?.id,
    );
    expect(stillCached, isEmpty);
    // The downloaded song plays from disk, clicked in this view.
    final offline = await playByTap(tester, toDownload, label: 'downloaded');
    expect(offline.ok && offline.cached, isTrue);
    // ignore: avoid_print
    print(
      'storage: song saved while streaming after $cachedAfterMs ms '
      '(${cachedFile.lengthSync() ~/ 1024} KB), replayed from disk in '
      '${fromDisk.toSoundMs} ms; download kept; cache limit removed '
      '${evicted.length} cached songs, kept downloads and the playing song; '
      'On this computer showed $storedBefore songs, then '
      '${library.visible.length}, and played one from disk',
    );
    library.showView(LibraryView.songs);
    await tester.pump();

    // Offline mode (plan 20): Ctrl+O keeps Songs to the stored songs under
    // its bar; Next plays only stored songs, from disk; For you says it
    // needs internet; the bar's Turn off brings every song back.
    final offlineMode = library.offline!;
    final everySong = library.visible.length;
    Future<void> pressCtrl(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await pressCtrl(LogicalKeyboardKey.keyO);
    expect(offlineMode.byHand, isTrue, reason: 'Ctrl+O');
    expect(find.byKey(const ValueKey('offline-bar')), findsOneWidget);
    expect(library.visible.map((t) => t.id).toSet(), storedIds());
    expect(library.visible.length, greaterThanOrEqualTo(2));
    expect(library.visible.length, lessThan(everySong));
    final offlineFirst = await playByTap(
      tester,
      // Not the song playing: a click on it would pause it.
      library.visible.firstWhere((t) => t.id != player.current?.id),
      label: 'first song in offline mode',
    );
    expect(offlineFirst.ok && offlineFirst.cached, isTrue);
    final offlineNexts = <String>[];
    for (var press = 0; press < 2; press++) {
      final result = player.timings.first;
      await pressCtrl(LogicalKeyboardKey.arrowRight);
      PlayTiming? timing;
      unawaited(result.then((t) => timing = t));
      await waitUntil(
        tester,
        () => timing != null,
        timeout: const Duration(seconds: 25),
        what: 'Next in offline mode',
      );
      expect(timing!.ok && timing!.cached, isTrue, reason: 'Next offline');
      expect(storedNow(player.current!), isTrue);
      offlineNexts.add('${timing!.toSoundMs} ms');
    }
    library.showView(const LibraryView(ViewKind.forYou));
    await tester.pump();
    expect(find.byKey(const ValueKey('for-you-offline-off')), findsOneWidget);
    library.showView(LibraryView.songs);
    await tester.pump();
    final offlineShown = library.visible.length;
    await tester.tap(find.byKey(const ValueKey('offline-bar-off')));
    await tester.pump();
    expect(offlineMode.on, isFalse);
    expect(find.byKey(const ValueKey('offline-bar')), findsNothing);
    expect(library.visible.length, everySong);
    // ignore: avoid_print
    print(
      'offline mode: Ctrl+O showed $offlineShown of $everySong songs, all '
      'stored; Next twice played from disk (${offlineNexts.join(', ')} to '
      'sound); For you said it needs internet; Turn off showed $everySong',
    );
    // Download of the song whose own file was broken: it keeps the own file
    // whole, or fails with a message and keeps nothing; never another copy's
    // file.
    if (!quick) {
      final voila = library.all.firstWhere((t) => t.title == 'Вуаля');
      expect(storedNow(voila), isFalse);
      final error = await playback.download(voila);
      // ignore: avoid_print
      print('Download of Вуаля: ${error ?? 'kept'}');
      if (error == null) {
        final saved = await playByTap(tester, voila, label: 'downloaded Вуаля');
        expect(saved.ok && saved.cached, isTrue);
        expect(
          (await loadedLength(tester))! - voila.durationSec,
          inInclusiveRange(-3, 3),
          reason: 'the downloaded file is the whole song',
        );
      } else {
        expect(storedNow(voila), isFalse);
      }
    }

    // Every song that started playing is in the History, newest first.
    // The side panel downloads and shows the large cover of the song playing.
    final withLargeCover = library.all.firstWhere(
      (t) =>
          t.coverLargeUrl != null &&
          t.coverFullUrl != null &&
          t.id != player.current?.id &&
          playedOk.contains(t.id) &&
          !missingCovers.any((missing) => missing.id == t.id),
    );
    await playByTap(tester, withLargeCover, label: 'song with a large cover');
    await tester.tap(find.byKey(const ValueKey('dock-side')));
    await tester.pumpAndSettle();
    // The small cover stands in until the large one is there, so only a
    // bitmap wider than the small cover proves the large one shows.
    await waitUntil(
      tester,
      () =>
          covers.storedPath(withLargeCover.coverLargeUrl!) != null &&
          find
              .byWidgetPredicate(
                (widget) =>
                    widget is RawImage &&
                    // 220 px, or 168 in a short panel (session 27).
                    (widget.width ?? 0) >= 160 &&
                    (widget.image?.width ?? 0) > TrackTile.smallCoverPixels,
              )
              .evaluate()
              .isNotEmpty,
      timeout: const Duration(seconds: 20),
      what: 'the large cover in the side panel',
    );
    // ignore: avoid_print
    print('side panel: large cover downloaded and shown');

    // A click on a player's cover opens the biggest size; Esc or a click
    // closes it, and a row opens one from its menu without playing it.
    final viewer = find.byKey(const ValueKey('cover-viewer'));
    int viewerPixels() {
      final images = find.descendant(
        of: viewer,
        matching: find.byType(RawImage),
      );
      return [
        0,
        for (final element in images.evaluate())
          (element.widget as RawImage).image?.width ?? 0,
      ].reduce((a, b) => a > b ? a : b);
    }

    Future<void> closeViewerByEsc() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(viewer, findsNothing, reason: 'Esc closes the cover');
    }

    final viewerClock = Stopwatch()..start();
    await tester.tap(find.byKey(const ValueKey('open-cover')));
    await waitUntil(
      tester,
      () => covers.storedPath(withLargeCover.coverFullUrl!) != null,
      timeout: const Duration(seconds: 20),
      what: 'the biggest cover stored',
    );
    // A smaller size shows first, so only the saved file's own width proves
    // that the biggest one is on screen.
    final fullFile = img.decodeImage(
      await File(covers.storedPath(withLargeCover.coverFullUrl!)!)
          .readAsBytes(),
    )!;
    await waitUntil(
      tester,
      () => viewerPixels() == fullFile.width,
      timeout: const Duration(seconds: 20),
      what: 'the biggest cover in the viewer',
    );
    final fullPixels = viewerPixels();
    final fullShownMs = viewerClock.elapsedMilliseconds;
    final largeFile = img.decodeImage(
      await File(covers.storedPath(withLargeCover.coverLargeUrl!)!)
          .readAsBytes(),
    )!;

    // Ctrl+plus zooms the real cover around the middle, Ctrl+0 shows it
    // whole again (session 120); the biggest file stays the one shown.
    final shownCover = find.descendant(
      of: viewer,
      matching: find.byType(TrackTile),
    );
    double shownWidth() =>
        tester.getSize(shownCover).width *
        tester
            .widget<InteractiveViewer>(find.byKey(const ValueKey('cover-zoom')))
            .transformationController!
            .value
            .getMaxScaleOnAxis();
    final wholeWidth = shownWidth();
    final wholeMiddle = tester.getCenter(shownCover);
    for (var press = 0; press < 2; press++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }
    final zoomedWidth = shownWidth();
    final zoomedMiddle = tester.getCenter(shownCover);
    expect(zoomedWidth, closeTo(wholeWidth * 1.5625, 1), reason: 'Ctrl+plus');
    expect((zoomedMiddle - wholeMiddle).distance, lessThan(1));
    expect(viewerPixels(), fullFile.width, reason: 'still the biggest file');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(shownWidth(), closeTo(wholeWidth, 0.01), reason: 'Ctrl+0');
    // ignore: avoid_print
    print(
      'cover viewer: Ctrl+plus twice ${wholeWidth.round()} -> '
      '${zoomedWidth.round()} px wide (file ${fullFile.width} px), Ctrl+0 back',
    );
    await closeViewerByEsc();

    await tester.tap(find.byKey(const ValueKey('open-cover')));
    await tester.pumpAndSettle();
    expect(viewer, findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(viewer, findsNothing, reason: 'a click closes the cover');

    await tester.tap(find.byKey(const ValueKey('dock-bottom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-cover')));
    await tester.pumpAndSettle();
    expect(viewer, findsOneWidget, reason: 'the bottom bar cover opens too');
    await closeViewerByEsc();

    final rowCover = library.visible.firstWhere(
      (t) =>
          t.hasCover &&
          t.id != player.current?.id &&
          !missingCovers.any((missing) => missing.id == t.id),
    );
    library.scroll.jumpTo(
      (library.visible.indexOf(rowCover) * rowHeight).clamp(
        0,
        library.scroll.position.maxScrollExtent,
      ),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(ValueKey('song-${rowCover.id}')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    final playingBefore = player.current?.id;
    await tester.tap(find.byKey(const ValueKey('menu-view-cover')));
    await tester.pumpAndSettle();
    expect(viewer, findsOneWidget, reason: 'View cover in a row menu');
    expect(player.current?.id, playingBefore, reason: 'looking plays nothing');
    await closeViewerByEsc();
    // ignore: avoid_print
    print(
      'cover viewer: ${withLargeCover.artist} - ${withLargeCover.title}: '
      'saved files ${largeFile.width} and ${fullFile.width} px, '
      '$fullPixels px bitmap shown in $fullShownMs ms; side panel, bottom '
      'bar and row menu open it; Esc and a click close it',
    );

    final historyStore = LibraryStore.open(p.join(copyDir, 'library.db'));
    await seekListening.cancel();
    expect(
      seekRanged() || seekResumeMs < 5000,
      isTrue,
      reason: 'stream seek took $seekResumeMs ms without a ranged request',
    );
    final history = historyStore.history(limit: 1 << 30);
    historyStore.close();
    final historyAdded = history.length - historyBefore;
    // ignore: avoid_print
    print(
      'controls: seek, previous (restart and back), next, auto-advance, '
      'repeat one, shuffle, time label, volume, mute, Space checked; '
      'stream seek: click to playing on ${seekResumeMs - 300} ms or less '
      '(${seekRanged() ? 'ranged request' : 'from buffer'}); '
      'History entries added $historyAdded for $soundStarts sound starts '
      '(1 of them an album song outside the library)',
    );
    // The album song outside the library has no row for the History.
    expect(historyAdded, soundStarts - 1);
    expect(history.first.trackId, player.current?.id);
    checkPlayDetails(history.take(historyAdded).toList(), runClock);

    // Plan 06 D1: a song found on VK goes into the library with + on its
    // row, and Remove from library, its Undo and Remove again (row menus,
    // the note's Undo) leave the test account and the library as they were.
    // integration_test/catalog_test.dart checks the rest of adding songs.
    final catalog = screen.catalog!;
    final vkClient = VkClient(SessionCookie.loadAll(File(sessionFile)));
    // login.vk.ru refused connections now and then (acceptance-36d).
    await retryTransient(vkClient.ensureToken);
    Future<Set<String>> vkKeys() async {
      final reply = await vkClient.call('audio.get', {
        'owner_id': '${vkClient.userId}',
        'count': '1000',
      }) as Map<String, dynamic>;
      return {
        for (final item in reply['items'] as List)
          vkSourceKey(item as Map<String, dynamic>),
      };
    }

    final vkKeysBefore = await vkKeys();
    // Whatever this step leaves on the account is removed, even on a failure.
    addTearDown(() async {
      for (final key in (await vkKeys()).difference(vkKeysBefore)) {
        final ok = await deleteVkSong(vkClient.call, key);
        // ignore: avoid_print
        print('cleanup: removed a copy left behind: $ok');
      }
    });
    final listedBeforeAdd = library.all.length;
    library.showView(LibraryView.songs);
    await tester.pump();
    await tester.enterText(field, 'Наутилус Помпилиус');
    await tester.pump();
    await waitUntil(
      tester,
      () => catalog.active && !catalog.searching && catalog.songs.isNotEmpty,
      timeout: const Duration(seconds: 30),
      what: 'the On VK part',
    );
    final keysListedNow = {for (final t in library.all) t.sourceKey};
    final pick = catalog.songs.firstWhere(
      (f) =>
          catalog.stateOf(f) == FoundState.addable &&
          !keysListedNow.contains(f.key),
    );
    final foundRow = find.byKey(ValueKey('found-${pick.track.id}'));
    while (foundRow.evaluate().isEmpty &&
        library.scroll.offset < library.scroll.position.maxScrollExtent) {
      library.scroll.jumpTo(
        (library.scroll.offset + 300).clamp(
          0,
          library.scroll.position.maxScrollExtent,
        ),
      );
      await tester.pump();
    }
    await tester.ensureVisible(foundRow);
    await tester.pump();
    var addClock = Stopwatch()..start();
    await tester.tap(
      find.descendant(
        of: foundRow,
        matching: find.byKey(const ValueKey('add-song')),
      ),
    );
    await tester.pump();
    await waitUntil(
      tester,
      () => library.all.length == listedBeforeAdd + 1,
      timeout: const Duration(seconds: 30),
      what: 'VK to add the found song',
    );
    final addMs = addClock.elapsedMilliseconds;
    final vkKeysAdded = await vkKeys();
    final addedKey = vkKeysAdded.difference(vkKeysBefore).single;
    final addedTrack = library.all.firstWhere((t) => t.sourceKey == addedKey);
    expect(
      catalog.stateOf(pick),
      FoundState.inLibrary,
      reason: 'the found row shows the check',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    final addedRow = find.byKey(ValueKey('song-${addedTrack.id}'));
    Future<void> removeByMenu() async {
      library.showView(LibraryView.songs);
      library.goToSong(addedTrack);
      await tester.pump();
      await tester.pump();
      expect(addedRow, findsOneWidget, reason: 'the added song\'s row');
      await tester.tap(addedRow, buttons: kSecondaryMouseButton);
      await tester.pump();
      final item = find.byKey(const ValueKey('menu-remove-from-library'));
      await waitUntil(
        tester,
        () => item.evaluate().isNotEmpty,
        timeout: const Duration(seconds: 5),
        what: 'Remove from library in the menu',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(item);
      await tester.pump();
      await waitUntil(
        tester,
        () => library.all.length == listedBeforeAdd,
        timeout: const Duration(seconds: 30),
        what: 'VK to remove the song',
      );
    }

    addClock = Stopwatch()..start();
    await removeByMenu();
    final removeMs = addClock.elapsedMilliseconds;
    expect((await vkKeys()).contains(addedKey), isFalse, reason: 'off VK');
    // The add's note is still up and gives way to the remove's: Undo is
    // tapped once a click at its centre reaches it, as a user would see it
    // (acceptance-24a tapped it while the note was still coming in).
    final undo = find.byKey(const ValueKey('note-undo'));
    await waitUntil(
      tester,
      () {
        if (undo.evaluate().isEmpty) return false;
        final box = tester.renderObject(undo) as RenderBox;
        if (!box.hasSize) return false;
        final center = box.localToGlobal(box.size.center(Offset.zero));
        return tester
            .hitTestOnBinding(center)
            .path
            .any((entry) => entry.target == box);
      },
      timeout: const Duration(seconds: 5),
      what: 'the note\'s Undo to take a click',
    );
    addClock = Stopwatch()..start();
    await tester.tap(undo);
    await tester.pump();
    await waitUntil(
      tester,
      () => library.all.length == listedBeforeAdd + 1,
      timeout: const Duration(seconds: 30),
      what: 'Undo to bring the song back',
    );
    final undoMs = addClock.elapsedMilliseconds;
    expect(library.byId(addedTrack.id), isNotNull, reason: 'the same row');
    expect((await vkKeys()).contains(addedKey), isTrue, reason: 'back on VK');
    await tester.pump(const Duration(milliseconds: 600));
    await removeByMenu();
    final vkKeysAfter = await vkKeys();
    expect(vkKeysAfter, vkKeysBefore, reason: 'the account as it was');
    expect(library.all.length, listedBeforeAdd);
    // ignore: avoid_print
    print(
      'add from search: + on a found song $addMs ms, Remove from library '
      '$removeMs ms, Undo $undoMs ms (same row), Remove again; VK '
      '${vkKeysBefore.length} -> ${vkKeysAdded.length} -> '
      '${vkKeysAfter.length} songs, library $listedBeforeAdd',
    );

    // Sync now right after the start sync finds nothing new and leaves the
    // library as it is.
    final before = library.all;
    final keysBefore = accessKeys(copyDir);
    final albumsBefore = albumNames(copyDir);
    await tester.tap(find.byKey(const ValueKey('sync-now')));
    await tester.pump();
    expect(sync.running, isTrue, reason: 'Sync now starts a sync');
    await waitUntil(
      tester,
      () => !sync.running,
      timeout: const Duration(seconds: 60),
      what: 'Sync now',
    );
    await tester.pump();
    final again = sync.lastOutcome!;
    expect(again.error, isNull);
    // ignore: avoid_print
    print(
      'Sync now: added ${again.result!.added}, updated '
      '${again.result!.updated}, newly gone ${again.result!.newlyGone}',
    );
    expect(again.result!.added, 0);
    expect(again.result!.newlyGone, 0);
    // VK now and then gives every song a new access key, which can happen
    // during this test. Only that may count as a change here.
    final keysAfter = accessKeys(copyDir);
    final newKeys = keysAfter.keys
        .where((key) => keysAfter[key] != keysBefore[key])
        .length;
    // VK now and then drops an album's title: the reply names the album
    // with an empty title and the album itself no longer answers
    // (acceptance-34b, one song, 18:21 -> 18:27). The song then loses its
    // album name and keeps the album link; only that may count too.
    final albumsAfter = albumNames(copyDir);
    final dropped = albumsAfter.keys
        .where(
          (key) =>
              keysAfter[key] == keysBefore[key] &&
              albumsBefore[key]?.$1 != null &&
              albumsAfter[key]!.$1 == null &&
              albumsAfter[key]!.$2 != null &&
              albumsAfter[key]!.$2 == albumsBefore[key]?.$2,
        )
        .toSet();
    if (dropped.isNotEmpty) {
      // Only what VK's own reply says now, not the app's copy of it: the
      // album is there with an empty title.
      final reply = await vkClient.call('audio.get', {
        'owner_id': '${vkClient.userId}',
        'count': '1000',
      }) as Map<String, dynamic>;
      final emptyOnVk = {
        for (final item
            in (reply['items'] as List).cast<Map<String, dynamic>>())
          if (dropped.contains(vkSourceKey(item)) &&
              item['album'] is Map<String, dynamic> &&
              ((item['album'] as Map<String, dynamic>)['title'] as String? ??
                      '')
                  .trim()
                  .isEmpty)
            vkSourceKey(item),
      };
      expect(
        emptyOnVk.length == dropped.length,
        isTrue,
        reason: 'a blanked album name is one VK gives empty',
      );
      // ignore: avoid_print
      print('Sync now: VK dropped the album title of ${dropped.length} songs');
    }
    final droppedNames = dropped.length;
    expect(
      again.result!.updated,
      newKeys + droppedNames,
      reason: 'only new access keys and album titles VK dropped',
    );
    if (newKeys + droppedNames == 0) {
      expect(identical(library.all, before), isTrue, reason: 'not reloaded');
      expect(find.textContaining('no changes'), findsOneWidget);
    } else {
      // ignore: avoid_print
      print('Sync now: VK changed $newKeys access keys, nothing else');
    }

    // Open check B10: a seek made right after the click, while the song is
    // still loading, is kept: the song starts from there, not from 0.
    // (acceptance-19b/c lost such a seek when the song was loaded again.)
    final loadingSeekSong = [
      for (final t in list)
        if (playedOk.contains(t.id) &&
            t.durationSec >= 120 &&
            t.id != player.current?.id)
          t,
    ].firstWhere((t) => !storedNow(t), orElse: () => list.first);
    final loadingSeekTo = Duration(seconds: loadingSeekSong.durationSec ~/ 2);
    final loadingResult = player.timings.first;
    await tapSong(tester, loadingSeekSong);
    expect(
      player.currentLoaded,
      isFalse,
      reason: 'the seek comes while the song loads',
    );
    await playback.seek(loadingSeekTo);
    final loadingTiming = await loadingResult.timeout(
      const Duration(seconds: 30),
    );
    expect(loadingTiming.ok, isTrue, reason: 'error: ${loadingTiming.error}');
    await waitUntil(
      tester,
      () => player.position >= loadingSeekTo + const Duration(seconds: 2),
      timeout: const Duration(seconds: 30),
      what: 'play from a seek made while the song loaded',
    );
    // ignore: avoid_print
    print(
      'seek while loading: ${songName(loadingSeekSong)} '
      '(${storedNow(loadingSeekSong) ? 'stored' : 'streamed'}) went on from '
      '${loadingSeekTo.inSeconds} s',
    );

    await player.stop();
  });
}
