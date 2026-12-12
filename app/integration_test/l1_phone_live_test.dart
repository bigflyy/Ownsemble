// Real check of plan 18 A4 (the model's lyrics win on every device), the
// phone's side on the emulator, while l1_pc_live_test.dart runs the PC app
// (see it for the songs' roles):
//
//   1. A fresh folder (files/l1-phone: only the kept VK session's sealed
//      files) syncs the test account from VK.
//   2. Before the join, songs B and C play and their Lyrics place shows what
//      the phone finds itself (VK and LRCLIB, asked here for the first time).
//   3. It joins by QR (the QR's text stands in for the camera; the join is
//      real) and receives the PC's heard words and fits.
//   4. All four songs play and show their Lyrics place again, through the
//      real UI, each waited on until no answer is still coming: each must
//      show exactly what the PC showed (source, fit, every line and word
//      time). A is the user's report: heard words first, LRCLIB's answer
//      coming in after.
//
// Run with --no-uninstall: uninstalling deletes the Keystore key and so the
// kept session.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';
import 'sync_live_tools.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('L1: the model lyrics on both devices, the phone side', (
    tester,
  ) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final realDir = await defaultDataDir();
    final files = p.dirname(realDir);
    final shots = p.join(files, 'l1-shots');
    final shotsDir = Directory(shots);
    if (shotsDir.existsSync()) shotsDir.deleteSync(recursive: true);
    shotsDir.createSync(recursive: true);
    final check = SyncCheck('phone', shots, prefix: 'l1');

    // A fresh folder with only the kept VK session's sealed files.
    final dataDir = Directory(p.join(files, 'l1-phone'));
    if (dataDir.existsSync()) dataDir.deleteSync(recursive: true);
    final sessions = Directory(p.join(dataDir.path, 'sessions'))
      ..createSync(recursive: true);
    var sealed = 0;
    for (final file in Directory(p.join(realDir, 'sessions')).listSync()) {
      if (file is File && file.path.endsWith('.sealed')) {
        file.copySync(p.join(sessions.path, p.basename(file.path)));
        sealed++;
      }
    }
    expect(sealed, greaterThan(0), reason: 'no kept session to copy');
    check.say('fresh folder with $sealed sealed session(s)');

    await app.main([
      '--data-dir',
      dataDir.path,
      '--muted',
      '--sync-server',
      localSyncServer,
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    check
      ..library = screen.library
      ..player = screen.player;
    final library = screen.library;
    final player = screen.player;
    final devices = screen.devices!;
    final lyrics = screen.lyrics!;
    final sync = screen.sync!;

    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse);
    await check.waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 5),
      what: 'the start VK sync',
    );
    expect(sync.lastOutcome!.error, isNull, reason: 'the VK sync works');
    check.say('VK sync done: ${library.all.length} songs');

    final keys = (jsonDecode(await check.waitFor(tester, 'l1-roles')) as Map)
        .cast<String, String>();
    final songs = <String, Track>{};
    for (final MapEntry(key: role, value: key) in keys.entries) {
      songs[role] = library.all.firstWhere(
        (t) => songKeyOfTrack(t) == key,
        orElse: () => fail('song $role is not in the phone library'),
      );
    }

    /// Android's Back, as the system's back gesture sends it.
    Future<void> systemBack() async {
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    final problems = <String>[];

    /// Plays [role]'s song from the Songs list, opens the player's Lyrics
    /// place and waits until it settles; what it shows.
    Future<Map<String, Object?>> showSong(String role, String when) async {
      final track = songs[role]!;
      await openPhoneSongs(tester, check.tapKey);
      final timing = await check.playByTap(tester, track);
      final decoded = timing.ok && await check.keepsPlaying(tester);
      if (!decoded) problems.add('$role not decoded ($when)');
      await check.tapKey(tester, 'mini-player');
      await check.tapKey(tester, 'full-lyrics');
      expect(library.view.kind, ViewKind.lyrics);
      final view = await settledLyrics(tester, check, lyrics, track);
      check.say(
        'song $role row ${track.id} $when: decoded $decoded, shows '
        '${lyricsViewLine(view)}',
      );
      await check.shot(tester, '$when-$role');
      await systemBack();
      await check.tapKey(tester, 'full-player-close');
      return view;
    }

    // 2. B and C before the join.
    final before = {
      for (final role in ['B', 'C']) role: await showSong(role, 'before'),
    };

    // 3. Join by QR.
    final qr = await check.waitFor(
      tester,
      'qr',
      timeout: const Duration(minutes: 15),
    );
    scanCameraHook = (found) {
      Future<void>.delayed(const Duration(milliseconds: 800), () => found(qr));
      return const ColoredBox(color: Colors.black);
    };
    addTearDown(() => scanCameraHook = null);
    await openPhoneDevices(tester, check.tapKey);
    final clock = Stopwatch()..start();
    await check.tapKey(tester, 'devices-scan-open');
    await check.waitUntil(
      tester,
      () =>
          find.text('Your library is here').evaluate().isNotEmpty ||
          find.text('Joined').evaluate().isNotEmpty ||
          find.text('Could not join').evaluate().isNotEmpty,
      timeout: const Duration(minutes: 10),
      what: 'the join to end',
    );
    expect(find.text('Could not join'), findsNothing);
    check.say(
      'joined in ${clock.elapsed.inSeconds} s: state '
      '${devices.last?.state.name}, received ${devices.last?.received}',
    );
    await check.shot(tester, 'joined');
    // Leave Settings for the tabs.
    for (var i = 0; i < 4; i++) {
      if (find.byKey(const ValueKey('phone-tabs')).evaluate().isNotEmpty) {
        break;
      }
      await systemBack();
    }

    // 4. All four again, against what the PC shows.
    final pc = (jsonDecode(await check.waitFor(tester, 'pc-lyrics')) as Map)
        .map(
          (k, v) => MapEntry(k as String, (v as Map).cast<String, Object?>()),
        );
    for (final role in ['A', 'B', 'C', 'D']) {
      final view = await showSong(role, 'after');
      final there = pc[keys[role]!]!;
      final difference = lyricsViewDifference(view, there);
      check.say(
        'song $role: ${difference.isEmpty ? 'equals the PC' : 'DIFFERS: $difference'}'
        '${before[role] == null ? '' : ' (before the join: ${lyricsViewLine(before[role]!)})'}',
      );
      if (difference.isNotEmpty) problems.add('$role $difference');
    }

    await check.put(
      'phone-result',
      problems.isEmpty ? 'equal' : problems.join('; '),
    );
    await openPhoneDevices(tester, check.tapKey);
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(tester, () => !devices.on, what: 'sync off');
    await check.put('done-phone', 'yes');
    await player.setPaused(true);
    expect(problems, isEmpty);
  });
}
