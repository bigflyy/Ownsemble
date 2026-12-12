// Real check of plan 18 A4 (the model's lyrics win on every device), the
// PC's side: the real app on a copy of the test library holding the model's
// real results for four songs (made on this PC by Hear the words and Fit to
// this recording; .local/v2-tools/l1-prep.py copies them in and writes the
// roles to <data dir>/../l1-songs.json), muted, against the local sync
// server, while l1_phone_live_test.dart runs on the emulator. They take
// turns through tool/sync_check_host.dart's board:
//
//   1. Each song plays here (decoded) and its lyrics show: A and B the heard
//      words, C and D LRCLIB's text placed by the kept fit, though LRCLIB
//      is asked again here (the copy's answers are old). What shows goes to
//      the board.
//   2. Turn on; Add a device: the QR's text goes to the phone, which joins.
//   3. The phone shows the four songs and compares (its side).
//
//   flutter test integration_test/l1_pc_live_test.dart -d windows
//     --dart-define=OWNSEMBLE_DATA=<the prepared copy>
//     --dart-define=OWNSEMBLE_SESSION=<test account session.json>
//
// Prints states, counts and row ids only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'sync_live_tools.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const sessionFile = String.fromEnvironment('OWNSEMBLE_SESSION');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('L1: the model lyrics on both devices, the PC side', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    final shots = p.join(p.dirname(dataDir), 'l1-shots');
    Directory(shots).createSync(recursive: true);
    final check = SyncCheck('pc', shots, prefix: 'l1');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final roles = (jsonDecode(
      File(p.join(p.dirname(dataDir), 'l1-songs.json')).readAsStringSync(),
    ) as Map).cast<String, String>();

    await app.main([
      '--data-dir',
      dataDir,
      '--vk-session',
      sessionFile,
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
    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      timeout: const Duration(seconds: 40),
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse, reason: 'a fresh copy has sync off');

    // The four songs by role, and their song keys for the phone.
    final songs = <String, Track>{};
    for (final MapEntry(key: ref, value: role) in roles.entries) {
      songs[role] = library.all.firstWhere(
        (t) => t.sourceKey == ref,
        orElse: () => fail('song $role is not in the copy'),
      );
    }
    final keys = {
      for (final MapEntry(key: role, value: track) in songs.entries)
        role: songKeyOfTrack(track)!,
    };
    await check.put('l1-roles', jsonEncode(keys));

    // 1. Each plays here and its lyrics show.
    final views = <String, Map<String, Object?>>{};
    final problems = <String>[];
    for (final role in ['A', 'B', 'C', 'D']) {
      final track = songs[role]!;
      final timing = await check.playByTap(tester, track);
      final decoded = timing.ok && await check.keepsPlaying(tester);
      lyrics.show(track, again: true);
      final view = await settledLyrics(tester, check, lyrics, track);
      views[keys[role]!] = view;
      final want = role == 'A' || role == 'B' ? 'heard' : 'lrclib fitted';
      final shows =
          '${view['source']}${view['fitted'] == true ? ' fitted' : ''}';
      check.say(
        'song $role row ${track.id}: decoded $decoded, shows '
        '${lyricsViewLine(view)} (want $want)',
      );
      if (!decoded) problems.add('$role not decoded');
      if (shows != want) problems.add('$role shows $shows, not $want');
    }
    await check.shot(tester, '1-last-lyrics');
    await check.put('pc-lyrics', jsonEncode(views));

    // 2. Turn on, Add a device.
    var clock = Stopwatch()..start();
    await check.tapKey(tester, 'nav-settings');
    await check.tapKey(tester, 'devices-turn-on-open');
    await tester.tap(find.byKey(const ValueKey('devices-pass')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('devices-pass')),
      localServerPass,
    );
    await check.tapKey(tester, 'devices-turn-on-confirm');
    await check.waitUntil(
      tester,
      () => find
          .byKey(const ValueKey('devices-recovery-code'))
          .evaluate()
          .isNotEmpty,
      timeout: const Duration(minutes: 4),
      what: 'the recovery code after Turn on',
    );
    check.say('Turn on: recovery code after ${clock.elapsedMilliseconds} ms');
    await check.tapKey(tester, 'devices-code-saved');
    await check.waitUntil(
      tester,
      () => devices.on && devices.last?.state == SyncState.upToDate,
      timeout: const Duration(minutes: 3),
      what: 'the first round after Turn on',
    );
    check.say(
      'on: device ${devices.identity!.device}, first round sent '
      '${devices.last?.sent}',
    );

    String? qr;
    qrShownHook = (text) => qr = text;
    addTearDown(() => qrShownHook = null);
    await check.tapKey(tester, 'devices-add-open');
    await check.waitUntil(
      tester,
      () => qr != null,
      timeout: const Duration(seconds: 40),
      what: 'the QR code',
    );
    await check.put('qr', qr!);
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => find.byKey(const ValueKey('devices-added')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 15),
      what: 'the phone to join',
    );
    check.say('the phone joined ${clock.elapsed.inSeconds} s after the QR');
    await check.shot(tester, '2-joined');

    // 3. The phone's verdict.
    final result = await check.waitFor(
      tester,
      'phone-result',
      timeout: const Duration(minutes: 30),
    );
    check.say('phone result: $result');
    await check.put('done-pc', 'yes');
    await player.setPaused(true);
    expect(problems, isEmpty, reason: 'what the PC shows');
    expect(result, 'equal', reason: 'the phone shows what the PC shows');
  });
}
