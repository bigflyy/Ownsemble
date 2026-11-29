// Real check of plan 11 F2/F4: karaoke videos of a whole playlist from the
// real app, muted, off-screen. TEST ACCOUNT ONLY, nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   OWNSEMBLE_KARAOKE_MODELS=<a copy's models folder> \
//   flutter test integration_test/karaoke_batch_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json
//
// The app runs on a copy of the data folder ("<data dir>-batch", replaced on
// every run). The models (video maker, voice remover, fit model) are copied
// from OWNSEMBLE_KARAOKE_MODELS when given: their downloads were checked by
// karaoke_live_test.dart. Videos go to OWNSEMBLE_KARAOKE_OUT, never Videos.
//
// Steps: the playlist "Ownsemble test" (6 songs, 3 of them in the library)
// opens from the Playlists page; its heading menu's "Karaoke videos..."
// opens the dialog, which looks up every song's lyrics; the songs outside
// the library are skipped; Landscape, Both voices, Automatic; the first
// song is made to the end, then Stop while the second one's video is made:
// the first song's videos stay, the rest are dropped, the row sums it up.
// After: no helper process left, karaoke-tmp empty. Prints counts, reasons
// and times only (no song names: the chat stays English).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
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

  testWidgets('karaoke videos of a playlist, Stop partway, cleanup', (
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
    final copy = Directory('$dataDir-batch');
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
    final models = Platform.environment['OWNSEMBLE_KARAOKE_MODELS'];
    if (models != null && Directory(models).existsSync()) {
      copyFolder(Directory(models), p.join(copy.path, 'models'));
    }
    final videos = Directory(out)..createSync(recursive: true);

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

    // 2. Its menu's Karaoke videos...: the dialog looks up every song. The
    // heading is drawn on the next frames (the wait above can end before
    // any: the view changes on the tap itself; run karaoke-f4a).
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
    final lookUpMs = lookUp.elapsedMilliseconds;
    final summaryText = summary();
    say('dialog: ${summary()} (looked up in $lookUpMs ms)');
    final skippedButton = find.byKey(const ValueKey('karaoke-batch-skipped'));
    final reasons = <String>[];
    if (skippedButton.evaluate().isNotEmpty) {
      await tester.tap(skippedButton);
      await tester.pump(const Duration(milliseconds: 300));
      final dialog = find.byKey(const ValueKey('karaoke-batch-dialog'));
      for (final text in tester.widgetList<Text>(
        find.descendant(of: dialog, matching: find.byType(Text)),
      )) {
        final data = text.data ?? '';
        final colon = data.indexOf(': ');
        // "<song>: <why>" rows; only the reason is printed.
        if (colon > 0 &&
            (data.contains('library') ||
                data.contains('lyrics') ||
                data.contains('fitted') ||
                data.contains('timing'))) {
          reasons.add(data.substring(colon + 2));
        }
      }
    }
    for (final why in reasons) {
      say('  skipped: $why');
    }
    expect(
      reasons.where((why) => why.contains('not in your library')).length,
      rows - own,
      reason: 'every song outside the library is skipped',
    );

    for (final (row, word) in [
      ('karaoke-shape', 'Landscape'),
      ('karaoke-voice', 'Both'),
      ('karaoke-timing', 'Automatic'),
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
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('karaoke-export')),
    );
    expect(button.onPressed, isNotNull, reason: 'some song can be made');
    await tester.tap(find.byKey(const ValueKey('karaoke-export')));
    await tester.pump(const Duration(milliseconds: 400));

    // 3. The batch runs: the first song to the end, Stop while the second
    // song's video is made.
    final batch = exports.job?.request.batch ?? exports.waiting.first.batch!;
    say('batch: ${batch.songs} songs queued, ${batch.skipped.length} skipped');
    final steps = <String>[];
    final clock = Stopwatch()..start();
    var peak = rssMb();
    var peakHelpers = 0;
    var stopped = false;
    String rowText() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;
    void note() {
      final job = exports.job;
      final stage = job?.stage;
      if (stage == null) return;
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
      final step = 'song ${batch.ended + 1} $name';
      if (steps.isEmpty || steps.last != step) {
        steps.add(step);
        say('  $step at ${clock.elapsedMilliseconds} ms');
      }
    }

    exports.addListener(note);
    final sampler = Timer.periodic(const Duration(seconds: 1), (_) async {
      final now = rssMb();
      if (now > peak) peak = now;
      final running = await helpers();
      if (running > peakHelpers) peakHelpers = running;
    });
    String? rowWhileSecond;
    await waitUntil(
      tester,
      () {
        final stage = exports.job?.stage;
        if (!stopped &&
            batch.songs > 1 &&
            batch.ended == 1 &&
            stage is KaraokeRendering &&
            stage.share >= 0.2) {
          stopped = true;
          rowWhileSecond = rowText();
          exports.stop();
        }
        return batch.finished && !exports.busy;
      },
      timeout: const Duration(minutes: 40),
      what: 'the batch',
    );
    sampler.cancel();
    exports.removeListener(note);
    await tester.pump(const Duration(milliseconds: 400));
    final row = rowText();
    say('row while the second song: $rowWhileSecond');
    say('row after: $row');
    say(
      'batch: ${batch.made.length} videos, ${batch.failed.length} failed, '
      'stopped ${batch.stopped}, ${clock.elapsedMilliseconds} ms, memory '
      'peak $peak MB (debug), helpers peak $peakHelpers',
    );
    for (final failed in batch.failed) {
      say('  failed: ${failed.why}');
    }

    final folder = batch.folderIn(videos);
    expect(p.basename(folder.path), testTitle);
    final files = folder.existsSync()
        ? folder.listSync().whereType<File>().toList()
        : <File>[];
    expect(batch.failed, isEmpty);
    if (batch.songs > 1) {
      expect(batch.stopped, isTrue);
      expect(rowWhileSecond, contains('(2 of ${batch.songs}, $testTitle)'));
      expect(row, contains('stopped'));
    }
    expect(batch.made.length, 2, reason: "the first song's two videos stay");
    expect(files.length, 2, reason: 'only finished videos in the folder');
    expect(row, contains('2 videos made'));
    expect(await helpers(), 0, reason: 'the helper ends after the export');
    final scratch = Directory(p.join(copy.path, 'karaoke-tmp'));
    final left = scratch.existsSync() ? scratch.listSync().length : 0;
    expect(left, 0, reason: 'every job folder removed');

    File(p.join(copy.path, 'karaoke-batch-live.json')).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'rows': rows,
        'own': own,
        'lookUpMs': lookUpMs,
        'summary': summaryText,
        'skipped': reasons,
        'queued': batch.songs,
        'steps': steps,
        'ms': clock.elapsedMilliseconds,
        'videos': [
          for (final file in files)
            {'name': p.basename(file.path), 'bytes': file.lengthSync()},
        ],
        'row': row,
        'memoryPeakMB': peak,
        'helpersPeak': peakHelpers,
      }),
    );
    say('videos: ${files.length}, scratch left $left');
    expect(tester.takeException(), isNull);
  });
}
