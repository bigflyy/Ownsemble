// Real check of plan 20 D1 on the Android emulator: a streamed song whose
// connection is lost mid-song stays, and goes on from where it stopped once
// the connection is back, instead of the next song starting (the owner, on
// Linux: "i switched networks and by some reason it started next song").
// Real app (phone layout, the test account's kept session), muted. The host
// script (.local/v2-tools/offline-inner-linux.sh, run as checks-linux.sh cut)
// changes the emulator's network when this test prints a marker:
//
//   1. A song that streams starts, its download slowed to about its play
//      speed (the proxy's check-only limit), so mpv cannot hold the whole
//      song yet. It plays 10 s.
//   2. AIRPLANE-ON-NOW: airplane mode on. The song plays what mpv holds and
//      stops; no other song may start. It must still be the song after a
//      further 15 s.
//   3. AIRPLANE-OFF-NOW: airplane mode off. The same song must go on, from
//      about where it stopped, in the same History play.
//
// Written agnostic of the fix's own API, so the same file shows the old
// behaviour too. Prints row ids, positions and times only: no titles,
// links or cookies. Run with --no-uninstall: uninstalling the app deletes
// the kept session.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';

void say(String line) {
  // ignore: avoid_print
  print('cut: $line');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LibraryController library;
  late PlayerService player;
  late String shotsDir;
  late String appDir;

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 20),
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

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 500));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(
      Offset.zero & view.flutterView.physicalSize,
      pixelRatio: 1 / 2,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(shotsDir, 'cut-$name.png'))
        .writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot cut-$name.png');
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    expect(target, findsOneWidget, reason: 'one $key on screen');
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Prints [marker] for the host script and waits for its file.
  Future<void> askHost(WidgetTester tester, String marker) async {
    final done = File(p.join(appDir, marker.toLowerCase()));
    if (done.existsSync()) done.deleteSync();
    // ignore: avoid_print
    print(marker);
    await waitUntil(
      tester,
      done.existsSync,
      timeout: const Duration(minutes: 2),
      what: 'the host script for $marker',
    );
    done.deleteSync();
  }

  /// Taps [track]'s row and waits for that play request's result.
  Future<PlayTiming> playByTap(WidgetTester tester, Track track) async {
    final result = player.timings.first;
    final index = library.visible.indexWhere((t) => t.id == track.id);
    expect(index, isNonNegative, reason: 'row ${track.id} is in the list');
    final position = library.scroll.position;
    library.scroll.jumpTo(
      ((library.rowOffset?.call(index) ??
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
    PlayTiming? timing;
    unawaited(result.then((t) => timing = t));
    await tester.tap(title.first);
    await tester.pump();
    await waitUntil(
      tester,
      () => timing != null,
      timeout: const Duration(seconds: 60),
      what: 'the play result of row ${track.id}',
    );
    return timing!;
  }

  String secs(Duration d) => (d.inMilliseconds / 1000).toStringAsFixed(1);

  testWidgets('a song cut off by a lost connection goes on from where it '
      'stopped', (tester) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final dataDir = await defaultDataDir();
    appDir = p.dirname(dataDir);
    shotsDir = p.join(appDir, 'offline-shots');
    final shots = Directory(shotsDir);
    if (shots.existsSync()) shots.deleteSync(recursive: true);
    shots.createSync(recursive: true);

    await app.main(['--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    library = screen.library;
    player = screen.player;
    final playback = screen.playback;
    final sync = screen.sync!;
    final mode = library.offline!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 4),
      what: 'the start sync',
    );
    expect(sync.lastOutcome!.error, isNull, reason: 'the start sync works');
    if (mode.on) mode.setByHand(false);
    await openPhoneSongs(tester, tapKey);
    final storage = player.storage!;
    bool stored(Track t) => storage.stateOf(t).path != null;

    // Every song that starts from now on, in order.
    final started = <int>[];
    final watch = player.currentStream.listen((t) {
      if (t != null && (started.isEmpty || started.last != t.id)) {
        started.add(t.id);
      }
    });
    addTearDown(watch.cancel);

    // 1. A long song that streams, slowed to about its play speed: at most
    // 320 kbit/s is 40 KB/s.
    // Not the song kept from the last run: a tap on it goes on in its old
    // play instead of starting a new one.
    final song = library.visible.firstWhere(
      (t) =>
          !stored(t) &&
          !t.isGone &&
          t.durationSec >= 150 &&
          t.id != player.current?.id,
    );
    player.saveRateLimit = 48000;
    final timing = await playByTap(tester, song);
    say(
      'row ${song.id} (${song.durationSec} s listed): ok=${timing.ok} after '
      '${timing.toSoundMs} ms, file ${timing.fileSeconds?.toStringAsFixed(1)} s',
    );
    expect(timing.ok, isTrue, reason: 'the song streams');
    await waitUntil(
      tester,
      () => player.position >= const Duration(seconds: 10),
      timeout: const Duration(seconds: 40),
      what: '10 s of the song',
    );
    final play = playback.openPlayId;
    say('playing at ${secs(player.position)} s, History play $play');
    expect(play, isNotNull, reason: 'a new History play');

    // 2. Airplane mode on: the song plays what mpv holds, then stops.
    await askHost(tester, 'AIRPLANE-ON-NOW');
    final lostClock = Stopwatch()..start();
    var still = Stopwatch();
    await waitUntil(
      tester,
      () {
        if (started.last != song.id) return true;
        if (player.playing.value) {
          still = Stopwatch();
        } else if (!still.isRunning) {
          still.start();
        }
        return still.elapsed > const Duration(seconds: 3);
      },
      timeout: const Duration(seconds: 200),
      what: 'the song to stop or another to start',
    );
    final cutAt = player.position;
    say(
      'after airplane on: ${lostClock.elapsedMilliseconds} ms, songs started '
      '$started, stopped at ${secs(cutAt)} s of ${song.durationSec} s',
    );
    expect(started, [song.id], reason: 'no other song started');
    expect(
      cutAt,
      lessThan(Duration(seconds: song.durationSec - 10)),
      reason: 'it stopped mid-song, so the check means something',
    );
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '1-waiting');
    // Play pressed while it waits and offline mode is on: it says why and
    // keeps the song (no jump to a song that plays offline).
    if (mode.on) {
      await playback.playOrPause();
      await tester.pump(const Duration(milliseconds: 500));
      say('Play pressed while waiting: songs started $started');
      expect(started, [song.id], reason: 'Play keeps the waiting song');
    }
    // Still the song after a while, and not moving.
    final waitClock = Stopwatch()..start();
    while (waitClock.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await tester.pump();
    }
    say(
      '15 s later: songs started $started, at ${secs(player.position)} s, '
      'playing ${player.playing.value}, offline mode '
      '${mode.reason?.name ?? 'off'}',
    );
    expect(started, [song.id], reason: 'still no other song');
    expect(player.current?.id, song.id);

    // 3. Airplane mode off: the same song goes on from where it stopped.
    await askHost(tester, 'AIRPLANE-OFF-NOW');
    final backClock = Stopwatch()..start();
    await waitUntil(
      tester,
      () =>
          started.last != song.id ||
          (player.playing.value &&
              player.position > cutAt + const Duration(seconds: 3)),
      timeout: const Duration(seconds: 120),
      what: 'the song to go on',
    );
    say(
      'after airplane off: ${backClock.elapsedMilliseconds} ms, songs started '
      '$started, at ${secs(player.position)} s (stopped at ${secs(cutAt)} s), '
      'History play ${playback.openPlayId}, sample rate '
      '${player.player.state.audioParams.sampleRate}',
    );
    expect(started, [song.id], reason: 'the same song goes on');
    expect(
      player.position,
      lessThan(cutAt + const Duration(seconds: 20)),
      reason: 'from about where it stopped, not from a later song part',
    );
    expect(playback.openPlayId, play, reason: 'in the same History play');
    await shot(tester, '2-back');

    player.saveRateLimit = null;
    await player.stop();
    await tester.pump();
  }, timeout: const Timeout(Duration(minutes: 15)));
}
