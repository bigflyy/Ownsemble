// Real check of plan 11 F2b: karaoke videos of a playlist whose songs
// without timed lyrics get their words heard first, from the real app,
// muted, off-screen. TEST ACCOUNT ONLY, nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   OWNSEMBLE_KARAOKE_MODELS=<a copy's models folder> \
//   OWNSEMBLE_HEAR_MODELS=<a copy's models folder with the hearing models> \
//   flutter test integration_test/karaoke_hear_batch_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json
//
// The app runs on a copy of the data folder ("<data dir>-hear-batch",
// replaced on every run). The model files are hard links to the two models
// folders given (same drive, no space; a copy when a link fails). Videos
// go to OWNSEMBLE_KARAOKE_OUT, never Videos.
//
// Steps: the heard words of the playlist's songs are forgotten in the copy,
// so a song with words but no timing of its own has none; the playlist
// "Ownsemble test" opens, its menu's "Karaoke videos..." opens the dialog;
// Landscape, With voice, Own times (a song without its own timing cannot
// be made of its lyrics), Word by word, and the new box "Hear the words of
// the N songs ... first" ticked. The batch runs; with two or more songs to
// hear, Stop while the second one is heard. After: the first heard song's
// video made and its heard words kept, no helper process left, karaoke-tmp
// empty. Prints counts, reasons and times only (no song names: the chat
// stays English).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const testTitle = 'Ownsemble test';

// ignore: avoid_print
void say(String line) => print(line);

int rssMb() => ProcessInfo.currentRss ~/ (1 << 20);

/// How many ownsemble_hear.exe processes run now.
Future<int> helpers() async {
  final list = await Process.run('tasklist', [
    '/FI',
    'IMAGENAME eq ownsemble_hear.exe',
    '/FO',
    'CSV',
    '/NH',
  ]);
  return '${list.stdout}'
      .split('\n')
      .where((line) => line.contains('ownsemble_hear.exe'))
      .length;
}

void copyFolder(Directory from, String to) {
  for (final file in from.listSync(recursive: true).whereType<File>()) {
    final target = p.join(to, p.relative(file.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    file.copySync(target);
  }
}

/// Hard links to every file of [from] under [to] (a copy when a link
/// cannot be made). Returns how many were copied.
int linkFolder(Directory from, String to) {
  var copied = 0;
  for (final file in from.listSync(recursive: true).whereType<File>()) {
    final target = p.join(to, p.relative(file.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    final made = Process.runSync('cmd', [
      '/c',
      'mklink',
      '/H',
      target,
      file.path,
    ]);
    if (made.exitCode != 0 || !File(target).existsSync()) {
      file.copySync(target);
      copied++;
    }
  }
  return copied;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 60),
    String what = 'condition',
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > timeout) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  testWidgets('karaoke videos of a playlist, words heard first', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(session, isNotEmpty, reason: 'pass OWNSEMBLE_SESSION');
    expect(
      session.toLowerCase().contains('session-2'),
      isFalse,
      reason: 'test account',
    );
    expect(
      p.basename(p.dirname(p.normalize(dataDir))),
      'v2-test',
      reason: 'a data folder directly inside .local/v2-test',
    );
    final copy = Directory('$dataDir-hear-batch');
    final out = Platform.environment['OWNSEMBLE_KARAOKE_OUT'] ?? '';
    expect(
      p.isWithin(copy.path, out),
      isTrue,
      reason: 'OWNSEMBLE_KARAOKE_OUT inside the copy, never Videos',
    );

    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in [
      'library.db',
      'library.db-wal',
      'library.db-shm',
      'playlists.json',
    ]) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    for (final folder in ['cache', 'covers', 'fit-cache']) {
      final from = Directory(p.join(dataDir, folder));
      if (from.existsSync()) copyFolder(from, p.join(copy.path, folder));
    }
    var copiedModels = 0;
    for (final name in ['OWNSEMBLE_KARAOKE_MODELS', 'OWNSEMBLE_HEAR_MODELS']) {
      final models = Platform.environment[name];
      expect(models, isNotNull, reason: 'pass $name');
      expect(Directory(models!).existsSync(), isTrue, reason: name);
      copiedModels += linkFolder(
        Directory(models),
        p.join(copy.path, 'models'),
      );
    }
    say('models linked (copied: $copiedModels)');
    final videos = Directory(out)..createSync(recursive: true);

    // The playlist's songs heard before are heard again: their kept heard
    // words are forgotten in the copy.
    final lists = jsonDecode(
      File(p.join(copy.path, 'playlists.json')).readAsStringSync(),
    ) as Map<String, Object?>;
    final listKey = [
      for (final account in (lists['accounts']! as Map).values)
        for (final list in (account as Map)['lists'] as List)
          if ((list as Map)['title'] == testTitle) list['key'] as String,
    ].first;
    final listSongs = ((lists['songs']! as Map)[listKey] as List)
        .map((song) => (song as Map)['key'] as String)
        .toList();
    final store = LibraryStore.open(p.join(copy.path, 'library.db'));
    var forgotten = 0;
    for (final key in listSongs) {
      if (store.heardLyricsOf(key) != null) {
        store.saveHeardLyrics(key, null);
        forgotten++;
      }
    }
    store.close();
    say('heard words forgotten: $forgotten of ${listSongs.length} songs');

    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      session,
      '--muted',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final playlists = screen.playlists!;
    final exports = screen.karaoke!;
    final hearer = screen.lyricsHearer!;
    final lyrics = screen.lyrics!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    await waitUntil(
      tester,
      () => playlists.hasLists && !playlists.refreshing,
      timeout: const Duration(seconds: 90),
      what: 'the playlists',
    );
    final window = OwnWindow.find();
    window.resize((1600 * window.scale).round(), (1000 * window.scale).round());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    // 1. The playlist, from the Playlists page.
    await tester.tap(find.byKey(const ValueKey('nav-playlists')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('list-card-$testTitle')));
    await waitUntil(
      tester,
      () => library.view.kind == ViewKind.vkList && library.visible.isNotEmpty,
      what: 'the playlist',
    );
    final rows = library.visible.length;
    final own = library.visible.where((t) => t.inLibrary).length;
    say('playlist: $rows songs, $own in the library');

    // 2. Its menu's Karaoke videos...: the dialog looks up every song.
    await waitUntil(
      tester,
      () => find.byKey(const ValueKey('playlist-menu')).evaluate().isNotEmpty,
      what: "the playlist's menu",
    );
    await tester.tap(find.byKey(const ValueKey('playlist-menu')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('list-karaoke')));
    final lookUp = Stopwatch()..start();
    await waitUntil(
      tester,
      () => find
          .byKey(const ValueKey('karaoke-batch-dialog'))
          .evaluate()
          .isNotEmpty,
      what: 'the dialog',
    );
    String summary() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-batch-summary')))
        .data!;
    await waitUntil(
      tester,
      () => !summary().startsWith('Looking up') && !summary().startsWith('VK'),
      timeout: const Duration(minutes: 4),
      what: 'the lyrics of every song',
    );
    say('dialog: ${summary()} (looked up in ${lookUp.elapsedMilliseconds} ms)');

    for (final (row, word) in [
      ('karaoke-shape', 'Landscape'),
      ('karaoke-voice', 'With voice'),
      ('karaoke-timing', 'Own times'),
      ('karaoke-fill', 'Word by word'),
    ]) {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(row)),
          matching: find.text(word),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    final summaryOwnTimes = summary();
    say('Own times: $summaryOwnTimes');
    final box = find.byKey(const ValueKey('karaoke-batch-hear'));
    expect(box, findsOne, reason: 'a song without its own timing to hear');
    final boxText = tester
        .widgetList<Text>(find.descendant(of: box, matching: find.byType(Text)))
        .map((text) => text.data)
        .join();
    await tester.tap(box);
    await tester.pump(const Duration(milliseconds: 300));
    final summaryHear = summary();
    final dialog = find.byKey(const ValueKey('karaoke-batch-dialog'));
    final notes = [
      for (final text in tester.widgetList<Text>(
        find.descendant(of: dialog, matching: find.byType(Text)),
      ))
        if ((text.data ?? '').contains('heard first') ||
            (text.data ?? '').contains('videos:') ||
            (text.data ?? '').contains('video:') ||
            (text.data ?? '').contains('downloads'))
          text.data!,
    ];
    say('box: $boxText');
    say('ticked: $summaryHear');
    for (final note in notes) {
      say('  note: $note');
    }
    await tester.tap(find.byKey(const ValueKey('karaoke-export')));
    await tester.pump(const Duration(milliseconds: 400));

    // 3. The batch runs; Stop while the second song to hear is heard.
    final first = exports.job?.request ?? exports.waiting.first;
    final batch = first.batch!;
    final requests = [?exports.job?.request, ...exports.waiting];
    final toHear = requests.where((r) => r.hearFirst != null).length;
    say(
      'batch: ${batch.songs} songs queued ($toHear to hear first), '
      '${batch.skipped.length} skipped',
    );
    expect(toHear, greaterThan(0));
    final steps = <String>[];
    final clock = Stopwatch()..start();
    var peak = rssMb();
    var peakHelpers = 0;
    var stopped = false;
    // Songs (by place in the batch) that went through hearing, and the
    // outcome of each song's export.
    final heardAt = <int>[];
    final ends = <({int at, bool heard, String outcome, int files})>[];
    final heardTracks = <int, int>{};
    String rowText() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;
    final rowsWhileHearing = <String>[];
    void note() {
      final job = exports.job;
      final stage = job?.stage;
      if (stage == null) return;
      final at = batch.ended + 1;
      final name = switch (stage) {
        KaraokeDownloading(:final part) => 'download-${part.name}',
        KaraokeSaving() => 'save',
        KaraokeFitting() => 'fit',
        KaraokeHearing() => 'hear',
        KaraokeDecoding() => 'decode',
        KaraokeSeparating() => 'separate',
        KaraokeRendering(:final index) => 'render-$index',
        KaraokeStopping() => 'stopping',
      };
      if (stage is KaraokeHearing && !heardAt.contains(at)) {
        heardAt.add(at);
        heardTracks[at] = job!.request.track.id;
      }
      final step = 'song $at $name';
      if (steps.isEmpty || steps.last != step) {
        steps.add(step);
        say('  $step at ${clock.elapsedMilliseconds} ms');
      }
    }

    var lastSeen = exports.last;
    void ended() {
      final last = exports.last;
      if (last == null || identical(last, lastSeen)) return;
      lastSeen = last;
      final (kind, files) = switch (last.outcome) {
        KaraokeDone(:final files) => ('done', files.length),
        KaraokeStoppedOutcome(:final files) => ('stopped', files.length),
        KaraokeFailed(:final message, :final files) => (
          'failed: $message',
          files.length,
        ),
      };
      ends.add((
        at: batch.ended,
        heard: heardAt.contains(batch.ended),
        outcome: kind,
        files: files,
      ));
      say('  song ${batch.ended} ended: $kind, $files videos');
    }

    exports
      ..addListener(note)
      ..addListener(ended);
    final sampler = Timer.periodic(const Duration(seconds: 1), (_) async {
      final now = rssMb();
      if (now > peak) peak = now;
      final running = await helpers();
      if (running > peakHelpers) peakHelpers = running;
    });
    await waitUntil(
      tester,
      () {
        final stage = exports.job?.stage;
        if (stage is KaraokeHearing &&
            stage.share != null &&
            rowsWhileHearing.length < 12) {
          final text = rowText();
          if (!rowsWhileHearing.contains(text)) rowsWhileHearing.add(text);
        }
        if (!stopped &&
            toHear >= 2 &&
            heardAt.length == 2 &&
            stage is KaraokeHearing &&
            (stage.share ?? 0) >= 0.2 &&
            stage.text.contains('separating')) {
          stopped = true;
          say('  Stop while the second song is heard: ${rowText()}');
          exports.stop();
        }
        return batch.finished && !exports.busy;
      },
      timeout: const Duration(minutes: 40),
      what: 'the batch',
    );
    sampler.cancel();
    exports
      ..removeListener(note)
      ..removeListener(ended);
    await tester.pump(const Duration(milliseconds: 400));
    final row = rowText();
    for (final text in rowsWhileHearing) {
      // The song's name is left out: the chat stays English.
      say(
        '  row while hearing: ${text.substring(text.lastIndexOf(' ('))}'
            .replaceAll(RegExp(r'[^\x00-\x7F]'), '?'),
      );
    }
    say('row after: $row'.replaceAll(RegExp(r'[^\x00-\x7F]'), '?'));
    say(
      'batch: ${batch.made.length} videos, ${batch.failed.length} failed, '
      'stopped ${batch.stopped}, ${clock.elapsedMilliseconds} ms, memory '
      'peak $peak MB (debug), helpers peak $peakHelpers',
    );
    for (final failed in batch.failed) {
      say('  failed: ${failed.why}');
    }

    // The helper ends after the run (a stopped one at its next check).
    final helpersClock = Stopwatch()..start();
    while (await helpers() > 0 && helpersClock.elapsed.inSeconds < 30) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final helpersLeft = await helpers();
    final folder = batch.folderIn(videos);
    final files = folder.existsSync()
        ? folder.listSync().whereType<File>().toList()
        : <File>[];
    final scratch = Directory(p.join(copy.path, 'karaoke-tmp'));
    final left = scratch.existsSync() ? scratch.listSync().length : 0;
    final firstHeard = heardTracks[heardAt.first];
    final firstHeardTrack = library.all.firstWhere((t) => t.id == firstHeard);
    final kept = lyrics.songLyricsOf(firstHeardTrack)?.heard;
    say(
      'first heard song: heard words kept ${kept != null} '
      '(${kept?.outcome.name}), helpers left $helpersLeft, scratch left $left, '
      'videos in the folder ${files.length}',
    );

    expect(heardAt, isNotEmpty, reason: 'a song was heard first');
    expect(
      ends.firstWhere((end) => end.heard).outcome,
      'done',
      reason: "the first heard song's video is made",
    );
    expect(kept, isNotNull, reason: 'its heard words are kept');
    expect(
      rowsWhileHearing.any(
        (text) =>
            text.contains('of ${batch.songs}, $testTitle)') &&
            text.contains('hearing its words'),
      ),
      isTrue,
      reason: 'the row says which song is heard',
    );
    if (toHear >= 2) {
      expect(stopped, isTrue);
      expect(batch.stopped, isTrue);
      expect(row, contains('stopped'));
    }
    expect(files.length, batch.made.length);
    expect(helpersLeft, 0, reason: 'no helper left');
    expect(hearer.job, isNull);
    expect(left, 0, reason: 'every job folder removed');

    File(p.join(copy.path, 'karaoke-hear-batch-live.json')).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'rows': rows,
        'own': own,
        'forgotten': forgotten,
        'summaryOwnTimes': summaryOwnTimes,
        'summaryHear': summaryHear,
        'queued': batch.songs,
        'toHear': toHear,
        'steps': steps,
        'ends': [
          for (final end in ends)
            {
              'at': end.at,
              'heard': end.heard,
              'outcome': end.outcome,
              'files': end.files,
            },
        ],
        'ms': clock.elapsedMilliseconds,
        'videos': [
          for (final file in files)
            {'name': p.basename(file.path), 'bytes': file.lengthSync()},
        ],
        'memoryPeakMB': peak,
        'helpersPeak': peakHelpers,
      }),
    );
    expect(tester.takeException(), isNull);
  });
}
