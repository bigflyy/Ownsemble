// Real check of plan 15 E2c, the phone's side on the emulator: the phone
// is in a group and lets a PC join by a code copied as text, once refusing
// it and once adding it, while pair_paste_pc_live_test.dart runs the PC app
// (see there for the steps). Its own data folder files/e2c-phone, with the
// kept VK session's sealed files copied in, like the E1g check.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';
import 'sync_live_tools.dart';

const serverOption = String.fromEnvironment('OWNSEMBLE_SYNC_SERVER');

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

  testWidgets('a PC joins by a pasted code, the phone side', (tester) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final realDir = await defaultDataDir();
    final files = p.dirname(realDir);
    final shots = p.join(files, 'e2c-shots');
    final shotsDir = Directory(shots);
    if (shotsDir.existsSync()) shotsDir.deleteSync(recursive: true);
    shotsDir.createSync(recursive: true);
    final check = SyncCheck('phone', shots, prefix: 'e2c');

    final dataDir = Directory(p.join(files, 'e2c-phone'));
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

    await app.main([
      '--data-dir',
      dataDir.path,
      '--muted',
      '--sync-server',
      serverOption.isEmpty ? localSyncServer : serverOption,
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    check
      ..library = screen.library
      ..player = screen.player;
    final library = screen.library;
    final devices = screen.devices!;
    final collections = screen.collections!;
    final sync = screen.sync!;
    await check.waitUntil(
      tester,
      () => screen.player.isReady,
      what: 'player ready',
    );
    await check.waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 5),
      what: 'the start VK sync',
    );
    expect(sync.lastOutcome!.error, isNull, reason: 'the VK sync works');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse);
    final playable = check.playable();
    check.say('VK sync done: ${playable.length} playable songs');
    await check.put(
      'phone-keys',
      jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
    );
    final pcKeys = (jsonDecode(await check.waitFor(tester, 'pc-keys')) as List)
        .cast<String>()
        .toSet();

    // Settings shows groups since the phone redesign (plan 17): open its
    // Your devices group, unless it shows already.
    Future<void> openDevices() async {
      if (find
          .byKey(const ValueKey('settings-group-page-devices'))
          .evaluate()
          .isNotEmpty) {
        return;
      }
      await openPhoneDevices(tester, check.tapKey);
    }

    // 1. Join the PC's group by its QR (the camera stands in).
    final qr = await check.waitFor(tester, 'qr');
    scanCameraHook = (found) {
      Future<void>.delayed(const Duration(milliseconds: 800), () => found(qr));
      return const ColoredBox(color: Colors.black);
    };
    addTearDown(() => scanCameraHook = null);
    await openDevices();
    await check.tapKey(tester, 'devices-scan-open');
    await check.waitUntil(
      tester,
      () =>
          find.text('Your library is here').evaluate().isNotEmpty ||
          find.text('Could not join').evaluate().isNotEmpty,
      timeout: const Duration(minutes: 10),
      what: 'the QR join to end',
    );
    expect(find.text('Could not join'), findsNothing);
    final phoneDevice = devices.identity!.device;
    await check.put('phone-device', phoneDevice);
    await check.tapKey(tester, 'devices-joining-go');
    check.say('joined by QR as $phoneDevice');

    // 2. The PC leaves; this phone keeps the group.
    final firstPc = await check.waitFor(tester, 'pc-device');
    await check.waitFor(tester, 'pc-left');
    await openDevices();
    var clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () =>
          devices.on &&
          devices.last?.state == SyncState.upToDate &&
          !devices.devices().any((r) => r.device == firstPc),
      timeout: const Duration(minutes: 3),
      what: 'the PC gone from the list here',
    );
    check.say(
      'the PC left: gone from the list after ${clock.elapsed.inSeconds} s; '
      'listed ${devices.devices().length}',
    );
    await check.shot(tester, '2a-alone');
    await check.put('phone-saw-pc-left', 'yes');

    String? copied;
    codeCopiedHook = (text) => copied = text;
    addTearDown(() => codeCopiedHook = null);

    /// Copies the shown code; puts it as [name] for the PC.
    Future<String> copyCode(String name, String shotName) async {
      copied = null;
      await check.waitUntil(
        tester,
        () => find.byKey(const ValueKey('devices-qr')).evaluate().isNotEmpty,
        timeout: const Duration(seconds: 40),
        what: 'the code in Add a device',
      );
      await check.tapKey(tester, 'devices-copy-code');
      await check.waitUntil(tester, () => copied != null, what: 'Copy as text');
      final onClipboard = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      expect(onClipboard, copied, reason: 'the clipboard holds the code');
      expect(find.text('Copied'), findsOneWidget);
      await check.shot(tester, '$shotName-copied');
      await check.put(name, copied!);
      check.say('copied a code (${copied!.length} characters) as $name');
      return copied!;
    }

    /// Waits for "Add NAME?" and checks its number against the PC's.
    Future<void> compareNumber(String pcNumberName, String shotName) async {
      final clock = Stopwatch()..start();
      await check.waitUntil(
        tester,
        () => find
            .byKey(const ValueKey('devices-confirm-join'))
            .evaluate()
            .isNotEmpty,
        timeout: const Duration(minutes: 5),
        what: '"Add PC?" here',
      );
      final mine = shownNumber(tester);
      final title = find.descendant(
        of: find.byKey(const ValueKey('devices-confirm-join')),
        matching: find.textContaining('Add '),
      );
      final pcNumber = await check.waitFor(tester, pcNumberName);
      check.say(
        '"${(tester.widget<Text>(title.first).data ?? '').replaceAll(RegExp('[^A-Za-z0-9 ()?_-]'), '?')}" '
        'asked ${clock.elapsed.inSeconds} s after the copy; number $mine, '
        'the PC shows $pcNumber',
      );
      expect(mine, pcNumber, reason: 'both devices show the same number');
      await check.shot(tester, '$shotName-asks');
    }

    // 3. Copy a code, compare the number, refuse.
    await check.tapKey(tester, 'devices-add-open');
    await copyCode('copied-1', '3a');
    await compareNumber('pc-number-1', '3b');
    await check.tapKey(tester, 'devices-confirm-refuse');
    await check.waitUntil(
      tester,
      () =>
          find.byKey(const ValueKey('devices-add-again')).evaluate().isNotEmpty,
      timeout: const Duration(seconds: 30),
      what: 'the used code shown as expired',
    );
    await check.shot(tester, '3c-refused-code-gone');
    await check.waitFor(tester, 'pc-saw-refused');
    expect(
      devices.devices().any((r) => r.isThis == false),
      isFalse,
      reason: 'the refused PC was not added',
    );
    check.say('refused; still alone in the group');

    // 4. A new code, compare, add.
    await check.tapKey(tester, 'devices-add-again');
    await copyCode('copied-2', '4a');
    await compareNumber('pc-number-2', '4b');
    clock = Stopwatch()..start();
    await check.tapKey(tester, 'devices-confirm-add');
    await check.waitUntil(
      tester,
      () => find.byKey(const ValueKey('devices-added')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 2),
      what: '"PC was added"',
    );
    check.say('"was added" ${clock.elapsedMilliseconds} ms after Add');
    await check.shot(tester, '4c-added');
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('devices-added')),
        matching: find.text('OK'),
      ),
    );
    await tester.pump();
    final secondPc = await check.waitFor(tester, 'pc-device-2');
    await check.waitUntil(
      tester,
      () => devices.devices().any((r) => r.device == secondPc),
      timeout: const Duration(minutes: 3),
      what: 'the PC in the list',
    );
    check.say('the PC listed again; ${devices.devices().length} devices');
    await check.shot(tester, '4d-two-devices');

    // 5. A favorite each way, then stop.
    final mine = playable.firstWhere(
      (t) =>
          pcKeys.contains(songKeyOfTrack(t)) && !collections.isFavorite(t.id),
    );
    collections.setFavorite(mine, true);
    check.say('favorite row ${mine.id} for the PC');
    await check.put('phone-fav', songKeyOfTrack(mine)!);
    final pcFav = await check.waitFor(tester, 'pc-fav');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => collections.favorites.any((f) {
        final track = library.byId(f.trackId);
        return track != null && songKeyOfTrack(track) == pcFav;
      }),
      timeout: const Duration(minutes: 3),
      what: "the PC's favorite",
    );
    check.say("the PC's favorite arrived after ${clock.elapsed.inSeconds} s");
    await openDevices();
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(tester, () => !devices.on, what: 'sync off');
    await check.put('phone-left', 'yes');
    await check.put('done-phone', 'yes');
  });
}
