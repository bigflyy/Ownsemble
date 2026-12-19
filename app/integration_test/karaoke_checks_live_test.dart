// Real check of plan 11 Stage E (E1, E2): karaoke videos made from the
// real app, muted, off-screen. TEST ACCOUNT ONLY, nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   OWNSEMBLE_KARAOKE_MODELS=<a models folder> \
//   OWNSEMBLE_KARAOKE_BEST=<the Best voice remover's .onnx> \
//   flutter test integration_test/karaoke_checks_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json \
//       --dart-define=OWNSEMBLE_KARAOKE=<word-times key>,<lines-only key>
//
// The app runs on a copy of the data folder ("<data dir>-checks", replaced
// on every run): the database, covers and fits copied, the stored songs and
// the models hard-linked (they are only read). The video maker is left
// out, so the first export downloads it from its real address (E2's tool
// download time). The Best voice remover's file is linked in without its
// "ready" mark, so the app checks its hash as its download step would.
//
// 1. The song with word times (LRCLIB's own), Shape Both, Voice Both,
//    voice taken out by Best (MelBand on the GPU): 4 videos.
// 2. The song with lines only, Timing "Own times" (words not fitted: each
//    line lights whole, as on the Lyrics place), Both x Both, Fast (Inst
//    HQ 4 on the GPU): 4 videos.
// 3. "Hear the words on: CPU only" chosen in the lyrics chooser, then the
//    second song again, Landscape, No voice, Fast on the CPU: 1 video.
//
// For each export: its steps with their start times, app memory (debug
// build), the helper's memory, GPU memory, helpers left after. For the
// file checks (tool/karaoke_checks.dart): each song's stored file, its
// sung parts and the moments a word or line starts to fill on screen, all
// in the video's own time. Everything goes to <copy>/karaoke-checks.json;
// it prints counts and times only, never names or words.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_models.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/karaoke_source.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'karaoke_live_tools.dart';
import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const songKeys = String.fromEnvironment('OWNSEMBLE_KARAOKE');

// ignore: avoid_print
void say(String line) => print(line);

/// When each line starts being the sung one on screen, as karaokeScript
/// (karaoke_script.dart) works it out.
List<int> showsOf(List<KaraokeLine> sung) {
  final shows = <int>[];
  for (var i = 0; i < sung.length; i++) {
    final earliest = sung[i].startMs - leadMs;
    final after = i == 0
        ? 0
        : (sung[i - 1].endMs < sung[i].startMs
              ? sung[i - 1].endMs
              : sung[i].startMs);
    var show = earliest > after ? earliest : after;
    if (i > 0 && shows[i - 1] > show) show = shows[i - 1];
    shows.add(show);
  }
  return shows;
}

/// The moments something starts to light on screen, each with the time
/// of the last change before it on screen ('quietFromMs'), so the file
/// check can ask for still frames in between:
/// - 'word': a word after a pause of 150 ms or more inside its line;
/// - 'line': a line's start when it was on screen 150 ms or more before;
/// - 'swap': a line that lights all at once ([whole] or guessed) and comes
///   on screen at its own start, after the line before it, lit since its
///   own start.
/// A count-down's last dots (gone 1 s before the line) count as a change.
/// At most [most], spread over the song.
List<Map<String, Object>> fillMoments(
  KaraokeLines lines, {
  required bool whole,
  int most = 12,
}) {
  const minQuietMs = 150;
  final sung = lines.lines;
  final shows = showsOf(sung);
  final all = <Map<String, Object>>[];
  void add(int ms, String kind, int line, int quietFromMs) {
    if (ms - quietFromMs < minQuietMs) return;
    all.add({'ms': ms, 'kind': kind, 'line': line, 'quietFromMs': quietFromMs});
  }

  for (var i = 0; i < sung.length; i++) {
    final line = sung[i];
    final lineWhole = whole || line.guessed;
    final pauseFrom = i == 0 ? 0 : sung[i - 1].endMs;
    final countdown = line.startMs - pauseFrom >= countdownGapMs;
    var quietFrom = shows[i];
    if (countdown) quietFrom = math.max(quietFrom, line.startMs - 1000);
    if (line.startMs - shows[i] >= minQuietMs) {
      add(line.startMs, 'line', i, quietFrom);
    } else if (lineWhole && i > 0 && shows[i] == line.startMs) {
      final before = sung[i - 1];
      final beforeWhole = whole || before.guessed;
      if (beforeWhole) add(line.startMs, 'swap', i, before.startMs);
    }
    if (lineWhole) continue;
    for (var j = 1; j < line.words.length; j++) {
      add(line.words[j].startMs, 'word', i, line.words[j - 1].endMs);
    }
  }
  if (all.length <= most) return all;
  return [for (var k = 0; k < most; k++) all[(k * all.length) ~/ most]];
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

  testWidgets('karaoke Stage E: both songs, shapes and voices; CPU run', (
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
    final keys = songKeys.split(',');
    expect(keys.length, 2, reason: 'pass OWNSEMBLE_KARAOKE=words,lines');
    final copy = Directory('$dataDir-checks');
    final out = Platform.environment['OWNSEMBLE_KARAOKE_OUT'] ?? '';
    expect(
      p.isWithin(copy.path, out),
      isTrue,
      reason: 'OWNSEMBLE_KARAOKE_OUT inside the copy, never Videos',
    );
    final models = Platform.environment['OWNSEMBLE_KARAOKE_MODELS'];
    final bestFile = Platform.environment['OWNSEMBLE_KARAOKE_BEST'];
    expect(models, isNotNull, reason: 'pass OWNSEMBLE_KARAOKE_MODELS');
    expect(bestFile, isNotNull, reason: 'pass OWNSEMBLE_KARAOKE_BEST');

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
    for (final folder in ['covers', 'fit-cache']) {
      final from = Directory(p.join(dataDir, folder));
      if (from.existsSync()) copyFolder(from, p.join(copy.path, folder));
    }
    var copied = 0;
    final cache = Directory(p.join(dataDir, 'cache'));
    for (final file in cache.listSync(recursive: true).whereType<File>()) {
      final to = p.join(
        copy.path,
        'cache',
        p.relative(file.path, from: cache.path),
      );
      if (linkFile(file.path, to)) copied++;
    }
    final modelsTo = p.join(copy.path, 'models');
    final videoTools = '${p.separator}video-tools-';
    for (final file in Directory(
      models!,
    ).listSync(recursive: true).whereType<File>()) {
      final relative = p.relative(file.path, from: models);
      if ('${p.separator}$relative'.contains(videoTools)) continue;
      if (linkFile(file.path, p.join(modelsTo, relative))) copied++;
    }
    final bestTo = p.join(
      modelsTo,
      karaokeBestBundle.folderName,
      melBandFileName,
    );
    if (linkFile(bestFile!, bestTo)) copied++;
    expect(
      Directory(p.join(modelsTo)).listSync().map((e) => p.basename(e.path)),
      isNot(contains(startsWith('video-tools-'))),
    );
    say('cache and models linked (copied: $copied)');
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
    final playback = screen.playback;
    final lyrics = screen.lyrics!;
    final exports = screen.karaoke!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    await tester.pump();
    if (Platform.isWindows) {
      final window = OwnWindow.find();
      window.resize(
        (1600 * window.scale).round(),
        (1000 * window.scale).round(),
      );
    } else {
      await resizeOwnX11Window(1600, 1000);
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    Track songOf(String key) => library.all.firstWhere(
      (t) => t.source == TrackSource.vk && t.inLibrary && t.sourceKey == key,
      orElse: () => fail('a karaoke song is not in the library'),
    );

    Future<void> showLyrics() async {
      if (library.view.kind != ViewKind.lyrics) {
        await tester.tap(find.byKey(const ValueKey('lyrics')).first);
        await tester.pump();
      }
      await waitUntil(
        tester,
        () =>
            lyrics.state is LyricsShown &&
            !(lyrics.state as LyricsShown).refreshing,
        timeout: const Duration(seconds: 40),
        what: 'the lyrics',
      );
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> playAndShow(Track song) async {
      final timings = <PlayTiming>[];
      final listening = player.timings.listen(timings.add);
      await playback.playFrom([song], 0);
      await waitUntil(tester, () => timings.isNotEmpty, what: 'the sound');
      await listening.cancel();
      expect(timings.last.ok, isTrue, reason: 'error ${timings.last.error}');
      await showLyrics();
      if (player.playing.value) await playback.playOrPause();
    }

    String? lastTiming;

    /// Opens the dialog from the heading, picks each row's segment by its
    /// words (rows not shown are skipped), and starts the export.
    Future<void> ask(Map<String, String> choices) async {
      final button = find.byKey(const ValueKey('lyrics-karaoke'));
      expect(button, findsOneWidget, reason: 'Karaoke video in the heading');
      await tester.tap(button);
      await waitUntil(
        tester,
        () =>
            find.byKey(const ValueKey('karaoke-dialog')).evaluate().isNotEmpty,
        what: 'the dialog',
      );
      await tester.pump(const Duration(milliseconds: 400));
      for (final MapEntry(key: row, value: word) in choices.entries) {
        if (find.byKey(ValueKey(row)).evaluate().isEmpty) {
          say('  no row $row');
          continue;
        }
        await tester.tap(
          find.descendant(
            of: find.byKey(ValueKey(row)),
            matching: find.text(word),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      final timing = find.byKey(const ValueKey('karaoke-timing-says'));
      lastTiming = timing.evaluate().isEmpty
          ? null
          : tester.widget<Text>(timing).data;
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pump(const Duration(milliseconds: 400));
    }

    String rowText() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;

    /// Follows the export going on: its steps with their start times,
    /// app, helper and GPU memory.
    Future<Map<String, Object?>> follow() async {
      final steps = <List<Object>>[];
      var peak = rssMb();
      final before = peak;
      var helperPeakWs = 0, helperPeakPrivate = 0, peakHelpers = 0;
      final gpuBefore = await gpuUsedMb();
      var gpuPeak = gpuBefore ?? 0;
      final clock = Stopwatch()..start();
      void note() {
        final stage = exports.job?.stage;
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
        if (steps.isEmpty || steps.last.first != name) {
          steps.add([name, clock.elapsedMilliseconds]);
          say('  step $name at ${clock.elapsedMilliseconds} ms');
        }
      }

      exports.addListener(note);
      var sampling = false;
      final sampler = Timer.periodic(const Duration(seconds: 1), (_) async {
        final now = rssMb();
        if (now > peak) peak = now;
        if (sampling) return;
        sampling = true;
        try {
          final running = await helperMemory();
          if (running.length > peakHelpers) peakHelpers = running.length;
          for (final (ws, private) in running) {
            if (ws > helperPeakWs) helperPeakWs = ws;
            if (private > helperPeakPrivate) helperPeakPrivate = private;
          }
          final gpu = await gpuUsedMb();
          if (gpu != null && gpu > gpuPeak) gpuPeak = gpu;
        } finally {
          sampling = false;
        }
      });
      await waitUntil(
        tester,
        () => !exports.busy && exports.last != null,
        timeout: const Duration(minutes: 30),
        what: 'the export',
      );
      sampler.cancel();
      exports.removeListener(note);
      final totalMs = clock.elapsedMilliseconds;
      await tester.pump(const Duration(milliseconds: 400));
      // Memory a few seconds after the export, once the helper is gone.
      await Future<void>.delayed(const Duration(seconds: 3));
      await tester.pump();
      final outcome = exports.last!.outcome;
      final files = switch (outcome) {
        KaraokeDone(:final files) => files,
        KaraokeStoppedOutcome(:final files) => files,
        KaraokeFailed(:final files) => files,
      };
      final row = <String, Object?>{
        'outcome': outcome.runtimeType.toString(),
        if (outcome is KaraokeFailed) 'message': outcome.message,
        'ms': totalMs,
        'steps': steps,
        'files': [
          for (final file in files)
            {'name': p.basename(file.path), 'bytes': file.lengthSync()},
        ],
        'appMemoryMB': {'before': before, 'peak': peak, 'after': rssMb()},
        'helper': {
          'peakCount': peakHelpers,
          'peakWorkingSetMB': helperPeakWs,
          'peakPrivateMB': helperPeakPrivate,
          'leftAfter': (await helperMemory()).length,
        },
        'gpuUsedMB': {'before': gpuBefore, 'peak': gpuPeak},
      };
      say(
        '  ${row['outcome']} in $totalMs ms, ${files.length} files, app '
        '$before -> $peak MB (debug), helper ${row['helper']}, gpu '
        '${row['gpuUsedMB']}',
      );
      return row;
    }

    final results = <String, Object?>{};
    final songs = <String, Object?>{};
    final made = <Map<String, Object?>>[];

    /// What the file checks need of the song on show for [timing]: its
    /// stored file, its length, its sung parts and fill moments.
    void noteSong(Track song, KaraokeTiming timing, {required bool whole}) {
      final source = karaokeSourceOf(lyrics);
      expect(source, isNotNull);
      final plan = planKaraoke(source!, timing, seconds: song.durationSec);
      expect(plan.possible, isTrue, reason: plan.explain);
      expect(plan.fitFirst, isFalse, reason: 'no fit in these exports');
      final lines = KaraokeLines.of(plan.lines!, shiftMs: plan.shiftMs);
      final path = player.storage!.stateOf(song).path;
      expect(path, isNotNull, reason: 'the song is stored');
      final moments = fillMoments(lines, whole: whole);
      songs[song.sourceKey!] = {
        'audio': player.storage!.fileAt(path!).path,
        'durationSec': song.durationSec,
        'lines': lines.lines.length,
        'guessedLines': lines.guessedLines,
        'shiftMs': plan.shiftMs,
        'sung': [
          for (final line in lines.lines) [line.startMs, line.endMs],
        ],
        'moments': moments,
      };
      say(
        '  ${lines.lines.length} lines, ${lines.guessedLines} guessed, shift '
        '${plan.shiftMs} ms, ${moments.length} fill moments',
      );
    }

    void keepFiles(String export, Track song, Map<String, Object?> row) {
      for (final file in row['files'] as List) {
        made.add({
          'export': export,
          'song': song.sourceKey,
          'name': (file as Map)['name'],
        });
      }
    }

    final wordsSong = songOf(keys[0]);
    final linesSong = songOf(keys[1]);

    // 1. Word times, all four videos, Best on the GPU.
    say('1: ${wordsSong.durationSec} s song with word times, Best, 4 videos');
    await playAndShow(wordsSong);
    noteSong(wordsSong, KaraokeTiming.automatic, whole: false);
    expect(
      (songs[wordsSong.sourceKey] as Map)['guessedLines'],
      0,
      reason: 'every line has word times',
    );
    await ask({
      'karaoke-shape': 'Both',
      'karaoke-voice': 'Both',
      'karaoke-remover': 'Best',
      'karaoke-fill': 'Word by word',
    });
    expect(lastTiming, "Uses the lyrics' own word times.");
    final first = results['wordsBest'] = await follow();
    expect(first['outcome'], 'KaraokeDone', reason: '${first['message']}');
    expect((first['files'] as List).length, 4);
    final firstSteps = [for (final s in first['steps'] as List) s[0]];
    expect(
      firstSteps,
      containsAllInOrder([
        // Linux uses the system's ffmpeg: nothing to download (plan 23 C4f).
        if (Platform.isWindows) 'download-videoMaker',
        'separate',
        'render-1',
        'render-2',
        'render-3',
        'render-4',
      ]),
    );
    keepFiles('wordsBest', wordsSong, first);
    var perf = File(p.join(copy.path, 'perf.log')).readAsStringSync();
    expect(perf, contains('karaoke voice remover best on the GPU'));
    expect(perf, isNot(contains('failed on the GPU')));
    expect(rowText(), contains('are ready'));

    // 2. Lines only, their own times (each line lights whole), Fast on
    // the GPU.
    say('2: ${linesSong.durationSec} s song, own line times, Fast, 4 videos');
    await playAndShow(linesSong);
    noteSong(linesSong, KaraokeTiming.ownTimes, whole: true);
    final linesInfo = songs[linesSong.sourceKey] as Map;
    expect(linesInfo['guessedLines'], linesInfo['lines'], reason: 'no words');
    await ask({
      'karaoke-shape': 'Both',
      'karaoke-voice': 'Both',
      'karaoke-remover': 'Fast',
      'karaoke-timing': 'Own times',
      'karaoke-fill': 'Word by word',
    });
    expect(lastTiming, "Uses the lyrics' own timing, never a fit.");
    final second = results['linesFastGpu'] = await follow();
    expect(second['outcome'], 'KaraokeDone', reason: '${second['message']}');
    expect((second['files'] as List).length, 4);
    keepFiles('linesFastGpu', linesSong, second);
    perf = File(p.join(copy.path, 'perf.log')).readAsStringSync();
    expect(perf, contains('karaoke voice remover fast on the GPU'));

    // 3. CPU only, chosen where the user chooses it: the lyrics chooser.
    say('3: CPU only, the same song, Landscape, No voice');
    library.openLyricsChoices();
    await tester.pump(const Duration(milliseconds: 600));
    final device = find.byKey(const ValueKey('hear-device'));
    await waitUntil(
      tester,
      () => device.evaluate().isNotEmpty,
      what: 'the Hear the words on row',
    );
    await tester.ensureVisible(device);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(
      find.descendant(of: device, matching: find.text('CPU only')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    // Back to the Lyrics place by the heading's back arrow, as a user does.
    await tester.tap(find.byKey(const ValueKey('album-back')));
    await tester.pump(const Duration(milliseconds: 300));
    await showLyrics();
    await ask({
      'karaoke-shape': 'Landscape',
      'karaoke-voice': 'No voice',
      'karaoke-remover': 'Fast',
      'karaoke-timing': 'Own times',
      'karaoke-fill': 'Word by word',
    });
    final third = results['linesFastCpu'] = await follow();
    expect(third['outcome'], 'KaraokeDone', reason: '${third['message']}');
    expect((third['files'] as List).length, 1);
    keepFiles('linesFastCpu', linesSong, third);
    perf = File(p.join(copy.path, 'perf.log')).readAsStringSync();
    expect(perf, contains('karaoke voice remover fast on the CPU'));
    results['instrumentalLog'] = [
      for (final m in RegExp(
        r'stt instrumental: ok in \d+ ms[^\n]*',
      ).allMatches(perf))
        m[0],
    ];
    results['bestHashCheck'] = RegExp(r'[^\n]*karaoke-best[^\n]*')
        .allMatches(perf)
        .map((m) => m[0])
        .toList();

    final scratch = Directory(p.join(copy.path, 'karaoke-tmp'));
    final left = scratch.existsSync() ? scratch.listSync().length : 0;
    results['scratchLeft'] = left;
    final tmp = Directory(p.join(copy.path, 'tmp'));
    results['tmpLeft'] = tmp.existsSync()
        ? tmp.listSync(recursive: true).whereType<File>().length
        : 0;
    results['helpersLeft'] = (await helperMemory()).length;
    results['appMemoryEndMB'] = rssMb();
    results['songs'] = songs;
    results['made'] = made;
    results['videos'] = [
      for (final file in videos.listSync().whereType<File>())
        {'name': p.basename(file.path), 'bytes': file.lengthSync()},
    ];
    File(p.join(copy.path, 'karaoke-checks.json'))
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(results));
    say(
      'videos: ${(results['videos'] as List).length}, scratch left $left, '
      'tmp files ${results['tmpLeft']}, helpers ${results['helpersLeft']}',
    );
    expect(left, 0, reason: 'every job folder removed');
    expect(results['helpersLeft'], 0);
    expect((results['videos'] as List).length, 9);
    expect(tester.takeException(), isNull);
  });
}
