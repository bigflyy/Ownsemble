// Real check of plan 15 E2c, the PC's side: a PC with sync off joins by a
// code the phone copied as text (no camera, no QR), while
// pair_paste_phone_live_test.dart runs the app on the emulator. They take
// turns through tool/sync_check_host.dart's board:
//
//   1. This PC turns sync on (the phone has no Turn on) and the phone joins
//      by QR, so the phone is in a group.
//   2. This PC stops syncing: the phone stays, the PC has sync off and
//      shows Paste a code.
//   3. The phone copies a code; it is pasted here; both show the same check
//      number; the phone refuses: this PC says "The other device refused
//      this one" and is not in the group.
//   4. The phone makes a new code and copies it; pasted here; same number;
//      the phone adds this PC; "Your library is here".
//   5. A favorite each way, then both stop.
//
// The copied text travels through the board (it stands in for the
// messenger) and is typed into the field: the Windows clipboard is the
// user's and is left alone.
//
//   flutter test integration_test/pair_paste_pc_live_test.dart -d windows
//     --dart-define=OWNSEMBLE_DATA=<copy of the feel library>
//     --dart-define=OWNSEMBLE_SESSION=<test account session.json>
//     --dart-define=OWNSEMBLE_SYNC_SERVER=<URL; the local proxy if empty>
//     --dart-define=OWNSEMBLE_SYNC_PASS_FILE=<env file; local pass if empty>
//
// Prints states, counts, check numbers and row ids only; never the pass,
// the codes or the recovery code.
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

/// The text of the check number box on screen.
String shownNumber(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('devices-check-number')),
        matching: find.byType(Text),
      ),
    )
    .data!;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a PC joins by a pasted code, the PC side', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    final server = serverOption.isEmpty ? localSyncServer : serverOption;
    final shots = p.join(p.dirname(dataDir), 'e2c-shots');
    Directory(shots).createSync(recursive: true);
    final check = SyncCheck('pc', shots, prefix: 'e2c');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    check.say(
      'server ${server == localSyncServer ? 'local (PC proxy)' : server}',
    );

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
    final devices = screen.devices!;
    final collections = screen.collections!;
    await check.waitUntil(
      tester,
      () => screen.player.isReady,
      what: 'player ready',
    );
    await check.waitUntil(
      tester,
      () => devices.loaded,
      timeout: const Duration(seconds: 40),
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse, reason: 'a fresh copy has sync off');
    final playable = check.playable();
    await check.put(
      'pc-keys',
      jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
    );
    bool hasFavorite(String key) => collections.favorites.any((f) {
      final track = library.byId(f.trackId);
      return track != null && songKeyOfTrack(track) == key;
    });

    // 1. Turn on here, the phone joins by QR.
    await check.tapKey(tester, 'nav-settings');
    await check.tapKey(tester, 'devices-turn-on-open');
    await tester.tap(find.byKey(const ValueKey('devices-pass')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('devices-pass')),
      createPass(passFile),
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
    await check.tapKey(tester, 'devices-code-saved');
    await check.waitUntil(
      tester,
      () => devices.on && devices.last?.state == SyncState.upToDate,
      timeout: const Duration(minutes: 3),
      what: 'the first round after Turn on',
    );
    final firstPc = devices.identity!.device;
    check.say('on: device $firstPc, group ${devices.identity!.group}');
    await check.put('pc-device', firstPc);
    await check.waitFor(
      tester,
      'phone-keys',
      timeout: const Duration(minutes: 30),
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
    await check.waitUntil(
      tester,
      () => find.byKey(const ValueKey('devices-added')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 15),
      what: 'the phone to join by QR',
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('devices-added')),
        matching: find.text('OK'),
      ),
    );
    await tester.pump();
    final phoneDevice = await check.waitFor(tester, 'phone-device');
    check.say('the phone joined by QR as $phoneDevice');

    // 2. This PC leaves; the phone keeps the group.
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(
      tester,
      () => !devices.on,
      timeout: const Duration(minutes: 2),
      what: 'sync off here',
    );
    await check.waitUntil(
      tester,
      () => find
          .byKey(const ValueKey('devices-paste-open'))
          .evaluate()
          .isNotEmpty,
      what: 'Paste a code in Settings',
    );
    await check.shot(tester, '2a-off-paste-offered');
    check.say('left the group; Paste a code offered');
    await check.put('pc-left', 'yes');
    await check.waitFor(
      tester,
      'phone-saw-pc-left',
      timeout: const Duration(minutes: 5),
    );

    /// Pastes [code] in the dialog and joins; returns the shown number.
    Future<String> pasteAndJoin(String code, String shotName) async {
      await tester.tap(find.byKey(const ValueKey('devices-paste-field')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('devices-paste-field')),
        code,
      );
      await tester.pump();
      await check.shot(tester, '$shotName-pasted');
      final clock = Stopwatch()..start();
      await check.tapKey(tester, 'devices-paste-join');
      await check.waitUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('devices-check-number'))
                .evaluate()
                .isNotEmpty ||
            find
                .byKey(const ValueKey('devices-paste-failed'))
                .evaluate()
                .isNotEmpty,
        timeout: const Duration(minutes: 2),
        what: 'the check number while waiting',
      );
      if (find
          .byKey(const ValueKey('devices-paste-failed'))
          .evaluate()
          .isNotEmpty) {
        await check.shot(tester, '$shotName-x-failed');
        fail('the join failed before the number showed');
      }
      final number = shownNumber(tester);
      check.say(
        'waiting dialog shows number $number after '
        '${clock.elapsedMilliseconds} ms',
      );
      expect(number, matches(RegExp(r'^\d{4}$')));
      await check.shot(tester, '$shotName-waiting');
      return number;
    }

    // 3. A code the phone refuses.
    final code1 = await check.waitFor(
      tester,
      'copied-1',
      timeout: const Duration(minutes: 5),
    );
    await check.tapKey(tester, 'devices-paste-open');
    await check.shot(tester, '3a-paste-empty');
    final number1 = await pasteAndJoin(code1, '3b');
    await check.put('pc-number-1', number1);
    var clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => find
          .byKey(const ValueKey('devices-paste-failed'))
          .evaluate()
          .isNotEmpty,
      timeout: const Duration(minutes: 4),
      what: 'the refusal',
    );
    expect(
      find.text(
        'The other device refused this one. Nothing was shared with it.',
      ),
      findsOneWidget,
      reason: 'the refusal is told as a refusal',
    );
    expect(find.text('PC was not added'), findsOneWidget);
    expect(devices.on, isFalse, reason: 'a refused PC stays off');
    check.say(
      'refused: told after ${clock.elapsed.inSeconds} s, sync still off',
    );
    await check.shot(tester, '3c-refused');
    await check.put('pc-saw-refused', 'yes');
    await check.tapKey(tester, 'devices-paste-again');

    // 4. A new code the phone accepts.
    final code2 = await check.waitFor(
      tester,
      'copied-2',
      timeout: const Duration(minutes: 5),
    );
    expect(code2, isNot(code1), reason: 'New code makes another code');
    final number2 = await pasteAndJoin(code2, '4a');
    await check.put('pc-number-2', number2);
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () =>
          find
              .byKey(const ValueKey('devices-paste-joined'))
              .evaluate()
              .isNotEmpty ||
          find
              .byKey(const ValueKey('devices-paste-failed'))
              .evaluate()
              .isNotEmpty,
      timeout: const Duration(minutes: 4),
      what: 'the phone to add this PC',
    );
    if (find
        .byKey(const ValueKey('devices-paste-failed'))
        .evaluate()
        .isNotEmpty) {
      await check.shot(tester, '4x-failed');
      fail('the second join failed');
    }
    check.say('let in ${clock.elapsed.inSeconds} s after the number showed');
    await check.waitUntil(
      tester,
      () => find.text('Your library is here').evaluate().isNotEmpty,
      timeout: const Duration(minutes: 10),
      what: 'the library after the join',
    );
    check.say(
      'library here ${clock.elapsed.inSeconds} s after the number: state '
      '${devices.last?.state.name}, received ${devices.last?.received}, '
      'snapshot ${devices.last?.appliedSnapshot}',
    );
    await check.shot(tester, '4b-library-here');
    await check.tapKey(tester, 'devices-paste-ok');
    expect(devices.on, isTrue);
    final secondPc = devices.identity!.device;
    expect(secondPc, isNot(firstPc), reason: 'rejoined as a new device');
    await check.waitUntil(
      tester,
      () => devices.devices().any((r) => r.device == phoneDevice),
      timeout: const Duration(minutes: 2),
      what: 'the phone in the devices list',
    );
    check.say(
      'joined as $secondPc; listed ${devices.devices().length}, '
      'the phone among them',
    );
    await check.shot(tester, '4c-on-again');
    await check.put('pc-device-2', secondPc);

    // 5. A favorite each way.
    final phoneFav = await check.waitFor(tester, 'phone-fav');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => hasFavorite(phoneFav),
      timeout: const Duration(minutes: 3),
      what: "the phone's favorite",
    );
    check.say(
      "the phone's favorite arrived after ${clock.elapsed.inSeconds} s",
    );
    final phoneKeys = (jsonDecode(
      await check.waitFor(tester, 'phone-keys'),
    ) as List).cast<String>().toSet();
    final mine = playable.firstWhere(
      (t) =>
          phoneKeys.contains(songKeyOfTrack(t)) &&
          !collections.isFavorite(t.id),
    );
    collections.setFavorite(mine, true);
    check.say('favorite row ${mine.id} for the phone');
    await check.put('pc-fav', songKeyOfTrack(mine)!);

    await check.waitFor(tester, 'phone-left');
    await check.tapKey(tester, 'nav-settings');
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(
      tester,
      () => !devices.on,
      timeout: const Duration(minutes: 2),
      what: 'sync off here',
    );
    check.say('stopped');
    await check.put('done-pc', 'yes');
    await screen.player.setPaused(true);
  });
}
