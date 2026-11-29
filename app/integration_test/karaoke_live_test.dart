// Real check of plan 11 D2/D3: karaoke videos made from the real app,
// muted, off-screen. TEST ACCOUNT ONLY, nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   flutter test integration_test/karaoke_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json \
//       --dart-define=OWNSEMBLE_KARAOKE=<heard key>,<lrclib key>
//
// The app runs on a copy of the data folder ("<data dir>-karaoke", replaced
// on every run) with the songs' stored audio, lyrics and heard words but no
// models: the video maker and the voice remover are downloaded from their
// real addresses on the first export. Videos go to OWNSEMBLE_KARAOKE_OUT,
// never the user's Videos folder.
//
// 1. The first song (LRCLIB with its own word times): Karaoke video in the
//    Lyrics heading, Timing Automatic uses them, Landscape, Both voices ->
//    2 videos, the voice taken out by ownsemble_hear.exe, on the GPU (plan
//    11 D1h: the GPU add-on downloaded from its real address first) unless
//    OWNSEMBLE_KARAOKE_CPU=1 says the PC has no GPU for it.
// 2. The second song (LRCLIB lines without word times), its fit forgotten:
//    Automatic fits the words first (plan 11 D1b; the fit model downloaded
//    from its real address, the fit kept), Vertical, then Stop while the
//    video is made: nothing kept, the job folder gone.
// 3. The second song again, Landscape, Whole line, to the end, with the
//    fit made in 2.
// OWNSEMBLE_KARAOKE_REMOVER=Best (plan 11 D1e): song 1 takes the voice out
// by the Best voice remover (MelBand on the GPU), its model downloaded from
// Ownsemble's voice-remover-1 release first; otherwise Fast (Inst HQ 4).
// After: no helper process left, karaoke-tmp empty. Steps, times and memory
// go to <copy>/karaoke-live.json; it prints counts and times only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/work_rates.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const songKeys = String.fromEnvironment('OWNSEMBLE_KARAOKE');

// ignore: avoid_print
void say(String line) => print(line);

int rssMb() => ProcessInfo.currentRss ~/ (1 << 20);

/// How many ownsemble_hear.exe processes this test's app started (its
/// children only: the user's own installed app may run one meanwhile,
/// session 73). [pid] is this process, the app under test.
Future<int> helpers() async {
  final list = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    "(Get-CimInstance Win32_Process -Filter \"Name='ownsemble_hear.exe' "
        "AND ParentProcessId=$pid\" | Measure-Object).Count",
  ]);
  return int.tryParse('${list.stdout}'.trim()) ?? 0;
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

  testWidgets('karaoke videos from the Lyrics place, Stop, cleanup', (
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
    expect(keys.length, 2, reason: 'pass OWNSEMBLE_KARAOKE=heard,lrclib');
    final copy = Directory('$dataDir-karaoke');
    final out = Platform.environment['OWNSEMBLE_KARAOKE_OUT'] ?? '';
    expect(
      p.isWithin(copy.path, out),
      isTrue,
      reason: 'OWNSEMBLE_KARAOKE_OUT inside the copy, never Videos',
    );

    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    for (final folder in ['cache', 'covers', 'fit-cache']) {
      final from = Directory(p.join(dataDir, folder));
      if (!from.existsSync()) continue;
      for (final file in from.listSync(recursive: true).whereType<File>()) {
        final to = p.join(copy.path, p.relative(file.path, from: dataDir));
        Directory(p.dirname(to)).createSync(recursive: true);
        file.copySync(to);
      }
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
    final playback = screen.playback;
    final lyrics = screen.lyrics!;
    final exports = screen.karaoke!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    await tester.pump();
    // A window wide enough for the Lyrics heading's buttons (its default
    // size left the list under the Karaoke video button's width).
    final window = OwnWindow.find();
    window.resize((1600 * window.scale).round(), (1000 * window.scale).round());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    say('window ${window.clientSize}, scale ${window.scale}');

    Track songOf(String key) => library.all.firstWhere(
      (t) => t.source == TrackSource.vk && t.inLibrary && t.sourceKey == key,
      orElse: () => fail('a karaoke song is not in the library'),
    );

    Future<void> playAndShow(Track song) async {
      final timings = <PlayTiming>[];
      final listening = player.timings.listen(timings.add);
      await playback.playFrom([song], 0);
      await waitUntil(tester, () => timings.isNotEmpty, what: 'the sound');
      await listening.cancel();
      expect(timings.last.ok, isTrue, reason: 'error ${timings.last.error}');
      expect(timings.last.sampleRate, isNotNull, reason: 'mpv decoded it');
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

    String? lastTiming;
    final removerWord =
        Platform.environment['OWNSEMBLE_KARAOKE_REMOVER'] ?? 'Fast';

    /// Opens the dialog from the heading and picks [shape], [voice] and
    /// [fill] by their segment words, and the voice remover when its row
    /// shows (only without the voice).
    Future<void> ask({
      required String shape,
      required String voice,
      required String fill,
    }) async {
      final button = find.byKey(const ValueKey('lyrics-karaoke'));
      if (button.evaluate().isEmpty) {
        final there = [
          for (final key in ['lyrics-hear', 'lyrics-edit', 'lyrics-choose'])
            if (find.byKey(ValueKey(key)).evaluate().isNotEmpty) key,
        ];
        fail(
          'no Karaoke video button: view ${library.view.kind}, lyrics '
          '${lyrics.state.runtimeType}, track ${lyrics.track != null}, '
          'heading has $there, window ${tester.view.physicalSize}',
        );
      }
      await tester.tap(button);
      await waitUntil(
        tester,
        () =>
            find.byKey(const ValueKey('karaoke-dialog')).evaluate().isNotEmpty,
        what: 'the dialog',
      );
      await tester.pump(const Duration(milliseconds: 400));
      for (final (row, word) in [
        ('karaoke-shape', shape),
        ('karaoke-voice', voice),
        ('karaoke-remover', removerWord),
        ('karaoke-fill', fill),
      ]) {
        if (find.byKey(ValueKey(row)).evaluate().isEmpty) continue;
        await tester.tap(
          find.descendant(
            of: find.byKey(ValueKey(row)),
            matching: find.text(word),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
      }
      final lyricsRow = tester
          .widget<Text>(find.byKey(const ValueKey('karaoke-lyrics')))
          .data!;
      final timing = find.byKey(const ValueKey('karaoke-timing-says'));
      lastTiming = timing.evaluate().isEmpty
          ? null
          : tester.widget<Text>(timing).data;
      say('dialog: $lyricsRow; timing: $lastTiming');
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pump(const Duration(milliseconds: 400));
    }

    String rowText() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;

    /// Follows the export going on: its steps in order, its time, memory.
    Future<Map<String, Object?>> follow({
      bool Function(KaraokeStage stage)? stopWhen,
    }) async {
      final steps = <String>[];
      var peak = rssMb();
      final before = peak;
      var peakHelpers = 0;
      final clock = Stopwatch()..start();
      var stopped = false;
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
        if (steps.isEmpty || steps.last != name) {
          steps.add(name);
          say('  step $name at ${clock.elapsedMilliseconds} ms');
        }
      }

      exports.addListener(note);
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
          if (!stopped &&
              stopWhen != null &&
              stage != null &&
              stopWhen(stage)) {
            stopped = true;
            say('  status before Stop: ${rowText()}');
            exports.stop();
          }
          return !exports.busy && exports.last != null;
        },
        timeout: const Duration(minutes: 25),
        what: 'the export',
      );
      sampler.cancel();
      exports.removeListener(note);
      await tester.pump(const Duration(milliseconds: 400));
      final outcome = exports.last!.outcome;
      final files = switch (outcome) {
        KaraokeDone(:final files) => files,
        KaraokeStoppedOutcome(:final files) => files,
        KaraokeFailed(:final files) => files,
      };
      final row = <String, Object?>{
        'outcome': outcome.runtimeType.toString(),
        if (outcome is KaraokeFailed) 'message': outcome.message,
        'ms': clock.elapsedMilliseconds,
        'steps': steps,
        'files': [
          for (final file in files)
            {'name': p.basename(file.path), 'bytes': file.lengthSync()},
        ],
        'memoryMB': {'before': before, 'peak': peak, 'after': rssMb()},
        'helpersPeak': peakHelpers,
        'status': rowText(),
      };
      say(
        '  ${row['outcome']} in ${row['ms']} ms, ${files.length} files, '
        'memory $before -> $peak MB (debug), helpers $peakHelpers',
      );
      return row;
    }

    final results = <String, Object?>{};
    final heardSong = songOf(keys[0]);
    final lrclibSong = songOf(keys[1]);

    // 1. LRCLIB with word times of its own (enhanced LRC): used as they
    // are; landscape, with and without the voice.
    say('1: ${heardSong.durationSec} s song, LRCLIB with its own word times');
    await playAndShow(heardSong);
    if (player.playing.value) await playback.playOrPause();
    await ask(shape: 'Landscape', voice: 'Both', fill: 'Word by word');
    expect(lastTiming, "Uses the lyrics' own word times.");
    final first = results['bothVoices'] = await follow();
    expect(first['outcome'], 'KaraokeDone', reason: '${first['message']}');
    expect((first['files'] as List).length, 2);
    expect(first['steps'], isNot(contains('fit')));
    expect(first['steps'], containsAllInOrder(['separate', 'render-2']));
    expect(first['helpersPeak'], 1, reason: 'the voice taken out in it');
    final firstPerf = File(p.join(copy.path, 'perf.log')).readAsStringSync();
    final onGpu = Platform.environment['OWNSEMBLE_KARAOKE_CPU'] != '1';
    final best = onGpu && removerWord == 'Best';
    expect(
      firstPerf,
      contains(
        'karaoke voice remover ${best ? 'best' : 'fast'} on the '
        '${onGpu ? 'GPU' : 'CPU'}',
      ),
    );
    if (onGpu) {
      expect(first['steps'], contains('download-gpuAddOn'));
      expect(firstPerf, isNot(contains('failed on the GPU')));
    }
    // The estimates learned from this export on this PC's devices
    // (work_rates.dart): the names read, the voice removal and both
    // videos timed.
    final rates = appWorkRates!;
    expect(rates.devices.gpus, isNotNull, reason: 'GPU names read');
    expect(rates.devices.cpu, isNotNull, reason: 'CPU name read');
    final removeKind = best
        ? WorkKind.removeBestGpu
        : onGpu
        ? WorkKind.removeFastGpu
        : WorkKind.removeFastCpu;
    expect(rates.learned(removeKind), isTrue);
    expect(rates.learned(WorkKind.renderVideo), isTrue);
    expect(RegExp('work time renderVideo').allMatches(firstPerf).length, 2);
    results['rates'] = {
      'devices': rates.devices.toJson(),
      removeKind.name: rates.rateOf(removeKind),
      'renderVideo': rates.rateOf(WorkKind.renderVideo),
    };
    say('  learned: ${results['rates']}');
    if (best) {
      expect(first['steps'], contains('download-bestRemover'));
      expect(firstPerf, contains('karaoke voice removed (best asked)'));
    }
    final instLine = RegExp(r'stt instrumental: ok in \d+ ms[^\n]*')
        .firstMatch(firstPerf);
    expect(instLine, isNotNull, reason: 'the voice remover ran');
    results['instrumentalLog'] = instLine![0];
    say('  ${instLine[0]}');
    expect(rowText(), contains('are ready'));
    expect(find.byKey(const ValueKey('karaoke-show')), findsOneWidget);
    expect(await helpers(), 0, reason: 'the helper ends after the export');

    // 2. LRCLIB lines without word times, their fit forgotten (the app's
    // "own timing" action): Automatic fits the words first (plan 11 D1b:
    // the fit model downloaded from its real address, the fit kept for
    // the Lyrics place); vertical, stopped while the video is made.
    say('2: ${lrclibSong.durationSec} s song, LRCLIB fit forgotten, stopped');
    await playAndShow(lrclibSong);
    if (player.playing.value) await playback.playOrPause();
    final shownSecond = (lyrics.state as LyricsShown).lyrics;
    lyrics.forgetFit(shownSecond.source);
    await tester.pump(const Duration(milliseconds: 400));
    expect(lyrics.isFitted(shownSecond), isFalse, reason: 'fit forgotten');
    final before = videos.listSync().length;
    await ask(shape: 'Vertical', voice: 'With voice', fill: 'Word by word');
    expect(lastTiming, startsWith('Fits the words to this recording first'));
    final second = results['fitThenStopped'] = await follow(
      stopWhen: (stage) => stage is KaraokeRendering && stage.share >= 0.2,
    );
    expect(second['outcome'], 'KaraokeStoppedOutcome');
    expect(
      second['steps'],
      // The song is stored, so saving shows no step of its own.
      containsAllInOrder(['fit', 'decode', 'render-1', 'stopping']),
    );
    expect(second['files'], isEmpty);
    expect(videos.listSync().length, before, reason: 'no half video kept');
    expect(rowText(), contains('stopped'));
    // The fit is kept: the Lyrics place shows it, with word times.
    expect(lyrics.isFitted(shownSecond), isTrue);
    expect(lyrics.fitFor(shownSecond)!.hasWords, isTrue);
    final perf = File(p.join(copy.path, 'perf.log')).readAsStringSync();
    final fitLine = RegExp(r'lyrics fit .* for karaoke').firstMatch(perf);
    expect(fitLine, isNotNull, reason: 'the fit ran in the export');
    results['fitLog'] = fitLine![0];
    say('  ${fitLine[0]}');
    await tester.tap(find.byKey(const ValueKey('karaoke-close')));
    await tester.pump();

    // 3. The same song to the end, landscape, whole line: the fit made in
    // 2 is used, no fit again.
    say('3: the same song, landscape, whole line');
    await ask(shape: 'Landscape', voice: 'With voice', fill: 'Whole line');
    expect(lastTiming, "Uses this recording's fit of the words.");
    final third = results['wholeLine'] = await follow();
    expect(third['outcome'], 'KaraokeDone', reason: '${third['message']}');
    expect((third['files'] as List).length, 1);
    expect(third['steps'], isNot(contains('fit')));
    expect(rowText(), isNot(contains('words not fitted')));

    final scratch = Directory(p.join(copy.path, 'karaoke-tmp'));
    final left = scratch.existsSync() ? scratch.listSync().length : 0;
    results['scratchLeft'] = left;
    expect(left, 0, reason: 'every job folder removed');
    results['videos'] = [
      for (final file in videos.listSync().whereType<File>())
        {'name': p.basename(file.path), 'bytes': file.lengthSync()},
    ];
    File(p.join(copy.path, 'karaoke-live.json'))
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(results));
    say('videos: ${(results['videos'] as List).length}, scratch left $left');
    expect(tester.takeException(), isNull);
  });
}
