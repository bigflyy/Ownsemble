// Real check of plan 20 B4 on the Android emulator: offline mode in the real
// app (phone layout, the test account's kept session), muted. The host
// script (.local/v2-tools/offline-inner.sh) changes the emulator's network
// when this test prints a marker, and touches a file in the app's folder
// when it is done:
//
//   1. by hand: the switch's state on, the bar with Turn off, Songs keeps to
//      stored songs; Turn off brings every song back;
//   2. AIRPLANE-ON-NOW: airplane mode on. A song that needs internet is
//      tapped; the app must find VK unreachable and turn offline mode on by
//      itself, with the "No internet" bar;
//   3. AIRPLANE-OFF-NOW: airplane mode off. Offline mode must go off by
//      itself within the 30 s re-check;
//   4. SLOW-ON-NOW: the emulator's network gets a long delay. Songs that
//      stream must take 5 s or more to start, and after three the bar must
//      offer offline mode; Not now ends the offer. SLOW-OFF-NOW: normal again.
//
// Screenshots of each step go to files/offline-shots (the host script pulls
// them). Prints counts, row ids and times only: no titles, links or cookies.
// Run with --no-uninstall: uninstalling the app deletes the kept session.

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
import 'package:ownsemble/storage/offline_mode.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';

void say(String line) {
  // ignore: avoid_print
  print('offline: $line');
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
    File(p.join(shotsDir, 'offline-$name.png'))
        .writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot offline-$name.png');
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
    expect(
      index,
      isNonNegative,
      reason:
          'row ${track.id} is in the list (offline mode '
          '${library.offline?.reason?.name ?? 'off'})',
    );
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

  testWidgets('offline mode on the emulator: by hand, airplane mode on and '
      'off, a slow line', (tester) async {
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
    // At least two songs that play offline: download them if needed.
    final playable = library.all.where((t) => !t.isGone).toList();
    for (final track in playable) {
      if (library.all.where(stored).length >= 2) break;
      if (stored(track)) continue;
      final error = await playback.download(track);
      say('download of row ${track.id}: ${error ?? 'kept'}');
    }
    final storedCount = library.all.where(stored).length;
    final everySong = library.visible.length;
    say('library $everySong songs, $storedCount stored');
    expect(storedCount, greaterThanOrEqualTo(2));

    // 1. By hand.
    mode.setByHand(true);
    await tester.pump();
    expect(find.byKey(const ValueKey('offline-bar')), findsOneWidget);
    expect(library.visible.every(stored), isTrue);
    expect(library.visible.length, storedCount);
    await shot(tester, '1-by-hand');
    await tapKey(tester, 'offline-bar-off');
    expect(mode.on, isFalse);
    expect(library.visible.length, everySong);
    say('by hand: $storedCount of $everySong shown, Turn off showed all');

    // 2. Airplane mode on: offline by itself after a song fails to start.
    final needsInternet = library.visible.firstWhere(
      (t) => !stored(t) && !t.isGone,
    );
    await askHost(tester, 'AIRPLANE-ON-NOW');
    final lostClock = Stopwatch()..start();
    final failed = await playByTap(tester, needsInternet);
    say(
      'airplane on: row ${needsInternet.id} ok=${failed.ok} after '
      '${failed.toSoundMs} ms',
    );
    await waitUntil(
      tester,
      () => mode.reason == OfflineReason.noInternet,
      timeout: const Duration(seconds: 60),
      what: 'offline mode on by itself',
    );
    say('offline by itself ${lostClock.elapsedMilliseconds} ms after the tap');
    expect(
      find.text('No internet: only songs that play without it'),
      findsOneWidget,
    );
    expect(library.visible.every(stored), isTrue);
    await shot(tester, '2-no-internet');

    // 3. Airplane mode off: back by itself within the re-check.
    await askHost(tester, 'AIRPLANE-OFF-NOW');
    final backClock = Stopwatch()..start();
    await waitUntil(
      tester,
      () => !mode.on,
      timeout: const Duration(seconds: 75),
      what: 'offline mode off by itself',
    );
    say(
      'back by itself ${backClock.elapsedMilliseconds} ms after airplane off',
    );
    expect(find.byKey(const ValueKey('offline-bar')), findsNothing);
    expect(library.visible.length, everySong);
    await shot(tester, '3-back');

    // 4. A slow line: three slow starts, then the offer.
    await askHost(tester, 'SLOW-ON-NOW');
    final slowTimes = <String>[];
    try {
      final streamed = library.visible
          .where((t) => !stored(t) && !t.isGone)
          .skip(1)
          .take(8)
          .toList();
      // One link request first, not a start: the connection to VK's API
      // died with airplane mode, and a new one on the slowed line costs a
      // start a second delay, which on the Linux emulator brought the first
      // start to the 10 s limit (session 132). Starts reuse it afterwards.
      final warm = Stopwatch()..start();
      try {
        await player.resolveStream(streamed.first);
        say('slow line: VK link request ${warm.elapsedMilliseconds} ms');
      } on Object catch (error) {
        say(
          'slow line: VK link request failed after '
          '${warm.elapsedMilliseconds} ms (${error.runtimeType})',
        );
      }
      for (final track in streamed) {
        if (mode.offered) break;
        final timing = await playByTap(tester, track);
        slowTimes.add('${timing.toSoundMs} ms${timing.ok ? '' : ' (failed)'}');
        say(
          'slow start row ${track.id}: ${slowTimes.last}; offline mode '
          '${mode.reason?.name ?? 'off'}, offered ${mode.offered}',
        );
        await player.stop();
        await tester.pump();
      }
      say(
        'slow line: starts ${slowTimes.join(', ')}; offline mode '
        '${mode.reason?.name ?? 'off'}, offered ${mode.offered}',
      );
      expect(mode.offered, isTrue, reason: 'offered after slow starts');
      expect(find.byKey(const ValueKey('offline-offer')), findsOneWidget);
      await shot(tester, '4-offer');
      await tapKey(tester, 'offline-offer-no');
      expect(mode.offered, isFalse);
      expect(mode.on, isFalse);
    } finally {
      await askHost(tester, 'SLOW-OFF-NOW');
    }
    await player.stop();
    await tester.pump();
  }, timeout: const Timeout(Duration(minutes: 20)));
}
