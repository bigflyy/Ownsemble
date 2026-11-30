// Real check of plan 11 E2b: the Best voice remover and Hear the words
// while another program holds most of the GPU's memory. TEST ACCOUNT
// ONLY, nothing changed on VK; muted, off-screen.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   OWNSEMBLE_KARAOKE_MODELS=<models> OWNSEMBLE_HEAR_MODELS=<models> \
//   OWNSEMBLE_KARAOKE_BEST=<the Best voice remover's .onnx> \
//   [OWNSEMBLE_GPU_HELD=<the holder's ready file>] \
//   flutter test integration_test/karaoke_gpu_full_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json \
//       --dart-define=OWNSEMBLE_KARAOKE=<song for the video>,<song to hear>
//
// With OWNSEMBLE_GPU_HELD the test waits for that file (written by
// .local/v2-tools/gpu_hold.py once it holds the memory); without it the
// same steps run as the baseline. Steps: 1. the first song, Landscape, No
// voice, Best; 2. Hear the words on the second song. For each: outcome,
// time, the helper's GPU memory per adapter (dedicated and shared, from
// Windows' counters) and the perf.log lines about the GPU. Results go to
// <copy>/karaoke-gpu-full.json (or -base.json); counts and times only.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_models.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_hearer.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/player_service.dart';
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

  testWidgets('Best voice remover and hearing with the GPU memory full', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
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
    expect(keys.length, 2, reason: 'pass OWNSEMBLE_KARAOKE=video,hear');
    final held = Platform.environment['OWNSEMBLE_GPU_HELD'];
    // Hearing alone: a failed GPU export turns the GPU off for the whole
    // app until it restarts, so step 2 after it never tries the GPU.
    final hearOnly = Platform.environment['OWNSEMBLE_GPU_HEAR_ONLY'] == '1';
    final copy = Directory(
      '$dataDir-${held == null ? 'gpubase' : 'gpufull'}${hearOnly ? '-hear' : ''}',
    );
    final out = Platform.environment['OWNSEMBLE_KARAOKE_OUT'] ?? '';
    expect(p.isWithin(copy.path, out), isTrue, reason: 'never Videos');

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
    final cache = Directory(p.join(dataDir, 'cache'));
    for (final file in cache.listSync(recursive: true).whereType<File>()) {
      linkFile(
        file.path,
        p.join(copy.path, 'cache', p.relative(file.path, from: cache.path)),
      );
    }
    final modelsTo = p.join(copy.path, 'models');
    for (final name in ['OWNSEMBLE_KARAOKE_MODELS', 'OWNSEMBLE_HEAR_MODELS']) {
      final from = Platform.environment[name];
      expect(from, isNotNull, reason: 'pass $name');
      for (final file in Directory(
        from!,
      ).listSync(recursive: true).whereType<File>()) {
        final to = p.join(modelsTo, p.relative(file.path, from: from));
        if (!File(to).existsSync()) linkFile(file.path, to);
      }
    }
    linkFile(
      Platform.environment['OWNSEMBLE_KARAOKE_BEST']!,
      p.join(modelsTo, karaokeBestBundle.folderName, melBandFileName),
    );
    Directory(out).createSync(recursive: true);

    Map<String, Object?>? holder;
    if (held != null) {
      final clock = Stopwatch()..start();
      while (!File(held).existsSync()) {
        if (clock.elapsed > const Duration(minutes: 2)) fail('no GPU holder');
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      holder =
          jsonDecode(File(held).readAsStringSync()) as Map<String, Object?>;
      say('GPU held: $holder');
    }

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
    final hearer = screen.lyricsHearer!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    final window = OwnWindow.find();
    window.resize((1600 * window.scale).round(), (1000 * window.scale).round());
    await tester.pump(const Duration(seconds: 1));

    Track songOf(String key) => library.all.firstWhere(
      (t) => t.source == TrackSource.vk && t.inLibrary && t.sourceKey == key,
      orElse: () => fail('a song is not in the library'),
    );

    Future<void> playAndShow(Track song) async {
      final timings = <PlayTiming>[];
      final listening = player.timings.listen(timings.add);
      await playback.playFrom([song], 0);
      await waitUntil(tester, () => timings.isNotEmpty, what: 'the sound');
      await listening.cancel();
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
      if (player.playing.value) await playback.playOrPause();
      await tester.pump(const Duration(milliseconds: 400));
    }

    /// Samples the helpers' GPU memory each 2 s while [done] is false.
    Future<Map<String, Object?>> watch(bool Function() done) async {
      final peaks = <String, ({int dedicated, int shared})>{};
      var cardPeak = 0;
      final clock = Stopwatch()..start();
      while (!done()) {
        final pids = await appAndHelperPids();
        final helpers = pids.skip(1).toList();
        for (final MapEntry(:key, :value) in (await gpuProcessMb(
          helpers,
        )).entries) {
          final had = peaks[key] ?? (dedicated: 0, shared: 0);
          peaks[key] = (
            dedicated: value.dedicated > had.dedicated
                ? value.dedicated
                : had.dedicated,
            shared: value.shared > had.shared ? value.shared : had.shared,
          );
        }
        final card = await gpuUsedMb();
        if (card != null && card > cardPeak) cardPeak = card;
        if (clock.elapsed > const Duration(minutes: 20)) break;
        await Future<void>.delayed(const Duration(seconds: 2));
        await tester.pump();
      }
      return {
        'ms': clock.elapsedMilliseconds,
        'helperGpuPeakMB': {
          for (final MapEntry(:key, :value) in peaks.entries)
            key: {'dedicated': value.dedicated, 'shared': value.shared},
        },
        'cardUsedPeakMB': cardPeak,
      };
    }

    List<String> perfLines(Pattern pattern) => [
      for (final line in File(p.join(copy.path, 'perf.log')).readAsLinesSync())
        if (line.contains(pattern)) line,
    ];

    final results = <String, Object?>{'holder': holder};

    // 1. No voice, Best.
    if (!hearOnly) {
      final videoSong = songOf(keys[0]);
      say('1: ${videoSong.durationSec} s song, Landscape, No voice, Best');
      await playAndShow(videoSong);
      await tester.tap(find.byKey(const ValueKey('lyrics-karaoke')));
      await waitUntil(
        tester,
        () =>
            find.byKey(const ValueKey('karaoke-dialog')).evaluate().isNotEmpty,
        what: 'the dialog',
      );
      await tester.pump(const Duration(milliseconds: 400));
      for (final (row, word) in [
        ('karaoke-shape', 'Landscape'),
        ('karaoke-voice', 'No voice'),
        ('karaoke-remover', 'Best'),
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
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pump(const Duration(milliseconds: 400));
      final steps = <List<Object>>[];
      final clock = Stopwatch()..start();
      void note() {
        final stage = exports.job?.stage;
        final name = stage?.runtimeType.toString();
        if (name != null && (steps.isEmpty || steps.last.first != name)) {
          steps.add([name, clock.elapsedMilliseconds]);
        }
      }

      exports.addListener(note);
      final video = await watch(() => !exports.busy && exports.last != null);
      exports.removeListener(note);
      final outcome = exports.last!.outcome;
      video['outcome'] = outcome.runtimeType.toString();
      if (outcome is KaraokeFailed) video['message'] = outcome.message;
      video['steps'] = steps;
      video['perf'] = perfLines(RegExp('karaoke voice|instrumental'));
      results['video'] = video;
      say('  video: ${video['outcome']} in ${video['ms']} ms, steps $steps');
      say('  ${video['helperGpuPeakMB']}, card ${video['cardUsedPeakMB']} MB');
    }

    // 2. Hear the words.
    final hearSong = songOf(keys[1]);
    say('2: hear the words of a ${hearSong.durationSec} s song');
    await playAndShow(hearSong);
    HearOutcome? heard;
    final hearing = hearer.hearShown().then((value) => heard = value);
    final hear = await watch(() => heard != null);
    await hearing;
    hear['outcome'] = heard.runtimeType.toString();
    if (heard case HearFailed(:final message)) hear['message'] = message;
    hear['perf'] = perfLines(RegExp(r'hear words|stt (vocals|gigaam|whisper)'));
    results['hear'] = hear;
    say('  hear: ${hear['outcome']} in ${hear['ms']} ms');
    say('  ${hear['helperGpuPeakMB']}, card ${hear['cardUsedPeakMB']} MB');

    results['helpersLeft'] = (await helperMemory()).length;
    File(
      p.join(
        copy.path,
        held == null ? 'karaoke-gpu-base.json' : 'karaoke-gpu-full.json',
      ),
    ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(results));
    expect(tester.takeException(), isNull);
  });
}
