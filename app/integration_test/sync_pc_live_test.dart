// Real check of plan 15 E1g, the PC's side: the real app on a copy of the
// test library, driven by taps, muted, against a sync server (the local one
// behind the host's proxy, or the deployed one), while
// sync_phone_live_test.dart runs the app on the emulator. They take turns
// through tool/sync_check_host.dart's board:
//
//   1. Turn on with the server pass; the recovery code shows once.
//   2. Add a device: the QR's text goes to the phone, which joins; "NAME
//      was added".
//   3. Continue: the phone plays a song, the PC's Continue bar offers it and
//      plays it here; then the PC plays one for the phone to continue.
//   4. The phone offline: its favorite arrives here once it is back.
//   5. This PC offline (local server only): its favorite reaches the phone
//      once it is back.
//   6. Remove the phone; it recovers with the recovery code, keeping this
//      PC; its next change arrives here.
//   7. Stop syncing on both.
//
//   flutter test integration_test/sync_pc_live_test.dart -d windows
//     --dart-define=OWNSEMBLE_DATA=<copy of the feel library>
//     --dart-define=OWNSEMBLE_SESSION=<test account session.json>
//     --dart-define=OWNSEMBLE_SYNC_SERVER=<URL; the local proxy if empty>
//     --dart-define=OWNSEMBLE_SYNC_PASS_FILE=<env file holding
//       OWNSEMBLE_SYNC_CREATE_PASS; the local pass if empty>
//
// The pass is read from that file here and typed into the app; it is never
// printed. Prints states, counts and row ids only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'sync_live_tools.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const sessionFile = String.fromEnvironment('OWNSEMBLE_SESSION');
const serverOption = String.fromEnvironment('OWNSEMBLE_SYNC_SERVER');
const passFile = String.fromEnvironment('OWNSEMBLE_SYNC_PASS_FILE');

/// The creation pass: the local server's, or the one in [passFile].
String createPass() {
  if (passFile.isEmpty) return localServerPass;
  for (final line in File(passFile).readAsLinesSync()) {
    const name = 'OWNSEMBLE_SYNC_CREATE_PASS=';
    final at = line.indexOf(name);
    if (at < 0 || line.trimLeft().startsWith('#')) continue;
    var value = line.substring(at + name.length).trim();
    if (value.length >= 2 &&
        (value.startsWith("'") && value.endsWith("'") ||
            value.startsWith('"') && value.endsWith('"'))) {
      value = value.substring(1, value.length - 1);
    }
    return value;
  }
  throw StateError('no OWNSEMBLE_SYNC_CREATE_PASS line in the pass file');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sync between this PC and the emulator, the PC side', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    final server = serverOption.isEmpty ? localSyncServer : serverOption;
    final local = server == localSyncServer;
    final shots = p.join(p.dirname(dataDir), 'e1g-shots');
    Directory(shots).createSync(recursive: true);
    final check = SyncCheck('pc', shots);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    check.say('server ${local ? 'local (through the PC proxy)' : server}');

    await app.main([
      '--data-dir',
      dataDir,
      '--vk-session',
      sessionFile,
      '--muted',
      '--sync-server',
      server,
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    check
      ..library = screen.library
      ..player = screen.player;
    final library = screen.library;
    final player = screen.player;
    final devices = screen.devices!;
    final collections = screen.collections!;
    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      timeout: const Duration(seconds: 40),
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse, reason: 'a fresh copy has sync off');
    final playable = check.playable();
    check.say(
      'library ${library.all.length} songs, ${playable.length} '
      'playable VK songs',
    );
    await check.put(
      'pc-keys',
      jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
    );

    // 1. Turn on with the server pass.
    var clock = Stopwatch()..start();
    await check.tapKey(tester, 'nav-settings');
    await check.tapKey(tester, 'devices-turn-on-open');
    await check.shot(tester, '1a-turn-on');
    await tester.tap(find.byKey(const ValueKey('devices-pass')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('devices-pass')),
      createPass(),
    );
    await check.tapKey(tester, 'devices-turn-on-confirm');
    try {
      await check.waitUntil(
        tester,
        () => find
            .byKey(const ValueKey('devices-recovery-code'))
            .evaluate()
            .isNotEmpty,
        timeout: const Duration(minutes: 4),
        what: 'the recovery code after Turn on',
      );
    } on TestFailure {
      await check.shot(tester, '1x-turn-on-failed');
      rethrow;
    }
    final code = tester
        .widget<SelectableText>(find.byKey(const ValueKey('devices-code-text')))
        .data!;
    check.say(
      'Turn on: recovery code shown after ${clock.elapsedMilliseconds} ms '
      '(${code.length} characters), state ${devices.last?.state.name}',
    );
    await check.shot(tester, '1b-recovery-code');
    await check.put('recovery', code);
    await check.tapKey(tester, 'devices-code-saved');
    await check.waitUntil(
      tester,
      () => devices.on && devices.last?.state == SyncState.upToDate,
      timeout: const Duration(minutes: 3),
      what: 'the first round after Turn on',
    );
    final pcDevice = devices.identity!.device;
    await check.put('pc-device', pcDevice);
    // The group id is no key; a test group on the deployed server is
    // deleted by it afterwards (admin.sh delete-group).
    check.say(
      'on: device $pcDevice, group ${devices.identity!.group}, '
      '${devices.devices().length} listed',
    );
    await check.shot(tester, '1c-on');

    // The phone app is up (its first build is slow): the QR lasts 10 minutes.
    final phoneKeys = (jsonDecode(
      await check.waitFor(
        tester,
        'phone-keys',
        timeout: const Duration(minutes: 30),
      ),
    ) as List).cast<String>().toSet();

    // 2. Add a device: the QR's text to the phone, which joins.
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
    await check.shot(tester, '2a-qr');
    await check.put('qr', qr!);
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => find.byKey(const ValueKey('devices-added')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 15),
      what: 'the phone to join ("NAME was added")',
    );
    check.say('the phone joined ${clock.elapsed.inSeconds} s after the QR');
    await check.shot(tester, '2b-added');
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('devices-added')),
        matching: find.text('OK'),
      ),
    );
    await tester.pump();
    final phoneDevice = await check.waitFor(tester, 'phone-device');
    await check.waitUntil(
      tester,
      () => devices.devices().any((r) => r.device == phoneDevice),
      what: 'the phone in the devices list',
    );
    final phoneName = devices
        .devices()
        .firstWhere((r) => r.device == phoneDevice)
        .name;
    check.say(
      'devices listed ${devices.devices().length}, the phone named '
      '"${phoneName.replaceAll(RegExp('[^A-Za-z0-9 ()_-]'), '?')}"',
    );
    await check.shot(tester, '2c-two-devices');

    // 3. Continue from the phone, then a song for the phone.
    final phoneSong = await check.waitFor(tester, 'phone-playing');
    clock = Stopwatch()..start();
    await check.tapKey(tester, 'nav-songs');
    await check.waitUntil(
      tester,
      () =>
          find.byKey(const ValueKey('devices-continue')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 3),
      what: "the Continue bar for the phone's song",
    );
    check.say(
      'Continue bar ${clock.elapsed.inSeconds} s after the phone '
      'played; offer from ${devices.othersPlaying.length} device(s)',
    );
    await check.shot(tester, '3a-continue-bar');
    final continued = player.timings.first;
    await check.tapKey(tester, 'devices-continue-play');
    final timing = await continued.timeout(const Duration(seconds: 40));
    expect(timing.ok, isTrue, reason: 'Continue plays: ${timing.error}');
    expect(
      songKeyOfTrack(player.current!),
      phoneSong,
      reason: "Continue plays the phone's song",
    );
    final continuedAt = player.position;
    expect(
      await check.keepsPlaying(tester),
      isTrue,
      reason: 'decoded audio after Continue',
    );
    check.say(
      'Continue: sound after ${timing.toSoundMs} ms, at '
      '${continuedAt.inSeconds} s, keeps playing',
    );
    await check.shot(tester, '3b-continued');

    final forPhone =
        playable
            .where(
              (t) =>
                  phoneKeys.contains(songKeyOfTrack(t)) &&
                  songKeyOfTrack(t) != phoneSong,
            )
            .toList()
          ..shuffle();
    var played = false;
    for (final track in forPhone.take(5)) {
      final result = await check.playByTap(tester, track);
      if (result.ok && await check.keepsPlaying(tester)) {
        await check.put('pc-playing', songKeyOfTrack(track)!);
        check.say(
          'playing row ${track.id} for the phone, sound after '
          '${result.toSoundMs} ms',
        );
        played = true;
        break;
      }
      check.say('row ${track.id} did not play: ${result.error}');
    }
    expect(played, isTrue, reason: 'a song plays for the phone');
    await check.waitFor(
      tester,
      'phone-continued',
      timeout: const Duration(minutes: 5),
    );

    // 4. The phone offline: its favorite arrives once it is back.
    final phoneFav = await check.waitFor(tester, 'phone-fav-offline');
    bool hasFavorite(String key) => collections.favorites.any((f) {
      final track = library.byId(f.trackId);
      return track != null && songKeyOfTrack(track) == key;
    });
    await check.idle(tester, const Duration(seconds: 15));
    expect(
      hasFavorite(phoneFav),
      isFalse,
      reason: 'the offline phone cannot send its favorite',
    );
    await check.waitFor(tester, 'phone-online');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => hasFavorite(phoneFav),
      timeout: const Duration(minutes: 3),
      what: "the phone's favorite after it came back",
    );
    check.say(
      "the phone's favorite arrived ${clock.elapsed.inSeconds} s "
      'after it was back',
    );

    // 5. This PC offline (the local server only).
    if (local) {
      await check.act('pc-offline');
      await check.waitUntil(
        tester,
        () => devices.last?.state == SyncState.offline,
        timeout: const Duration(minutes: 2),
        what: 'the offline state here',
      );
      await check.tapKey(tester, 'nav-settings');
      await check.shot(tester, '5a-offline');
      final mine = playable
          .where(
            (t) =>
                phoneKeys.contains(songKeyOfTrack(t)) &&
                !collections.isFavorite(t.id),
          )
          .first;
      collections.setFavorite(mine, true);
      check.say('favorite row ${mine.id} while offline');
      await check.put('pc-fav-offline', songKeyOfTrack(mine)!);
      await check.idle(tester, const Duration(seconds: 10));
      await check.act('pc-online');
      clock = Stopwatch()..start();
      await check.waitUntil(
        tester,
        () =>
            devices.last?.state == SyncState.upToDate &&
            devices.last!.checkedMs >
                DateTime.now().millisecondsSinceEpoch - 5000,
        timeout: const Duration(minutes: 2),
        what: 'a round going through after the PC is back',
      );
      check.say(
        'back online: a round went through after '
        '${clock.elapsed.inSeconds} s',
      );
      await check.put('pc-online', 'yes');
      await check.waitFor(tester, 'phone-saw-pc-fav');
    } else {
      check.say('PC offline skipped: the deployed server has no proxy');
      await check.put('pc-online', 'skipped');
    }

    // 6. Remove the phone; it recovers with the code, keeping this PC.
    await check.tapKey(tester, 'nav-settings');
    await check.tapKey(tester, 'devices-remove-$phoneDevice');
    await check.tapKey(tester, 'devices-remove-confirm');
    await check.waitUntil(
      tester,
      () => !devices.devices().any((r) => r.device == phoneDevice),
      timeout: const Duration(minutes: 2),
      what: 'the phone gone from the list',
    );
    check.say('removed the phone; listed ${devices.devices().length}');
    await check.shot(tester, '6a-removed');
    await check.put('phone-removed', 'yes');
    await check.waitFor(tester, 'phone-saw-removed');
    final newPhone = await check.waitFor(
      tester,
      'phone-recovered',
      timeout: const Duration(minutes: 15),
    );
    await check.waitUntil(
      tester,
      () => devices.devices().any((r) => r.device == newPhone),
      timeout: const Duration(minutes: 3),
      what: 'the recovered phone in the list',
    );
    expect(devices.on, isTrue, reason: 'this PC was kept');
    expect(devices.devices().any((r) => r.device == phoneDevice), isFalse);
    check.say(
      'recovered phone listed; this PC still in, state '
      '${devices.last?.state.name}',
    );
    final afterFav = await check.waitFor(tester, 'phone-fav-after');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => hasFavorite(afterFav),
      timeout: const Duration(minutes: 3),
      what: "the recovered phone's favorite",
    );
    check.say(
      "the recovered phone's favorite arrived after "
      '${clock.elapsed.inSeconds} s',
    );
    await check.shot(tester, '6b-recovered');

    // 7. Stop syncing: the phone first, then this PC (the last device).
    await check.waitFor(tester, 'phone-left');
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(
      tester,
      () => !devices.on,
      timeout: const Duration(minutes: 2),
      what: 'sync off here',
    );
    await check.shot(tester, '7-off');
    check.say('stopped; perf.log rounds and reloads follow');
    for (final line in File(p.join(dataDir, 'perf.log')).readAsLinesSync()) {
      if (line.contains('devices round') || line.contains('sync reload')) {
        check.say('perf: ${line.length > 160 ? line.substring(0, 160) : line}');
      }
    }
    await check.put('done-pc', 'yes');
    await player.setPaused(true);
  });
}
