// Real check of plan 15 F1a-F1d, the phone's side on the emulator, run three
// times by the host script, one phase each (--dart-define=F1_PHASE=a|b|c),
// while f1_pc_live_test.dart runs the PC app (see it for the steps):
//
//   a  a fresh folder (files/f1-phone, a reinstalled app: only the kept VK
//      session's sealed files) joins by QR through the snapshot; then holds
//      a change in format + 1 and applies the one beside it.
//   b  the same folder restarts offline: the change is still held; it stays
//      offline until the PC's changes were snapshotted and pruned, then
//      comes back through the snapshot (410), sending its own offline
//      favorite.
//   c  another fresh folder (files/f1-phone-c) recovers with the recovery
//      code, keeping the PC and removing the phone of a and b.
//
// Run with --no-uninstall: uninstalling deletes the Keystore key and so the
// kept session. The QR's text stands in for the camera; the join is real.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';
import 'sync_live_tools.dart';

const phase = String.fromEnvironment('F1_PHASE');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('F1 phase $phase, the phone side', (tester) async {
    expect(['a', 'b', 'c'], contains(phase), reason: 'pass F1_PHASE');
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final realDir = await defaultDataDir();
    final files = p.dirname(realDir);
    final shots = p.join(files, 'f1-shots');
    final shotsDir = Directory(shots);
    if (phase == 'a' && shotsDir.existsSync()) {
      shotsDir.deleteSync(recursive: true);
    }
    shotsDir.createSync(recursive: true);
    final check = SyncCheck('phone', shots, prefix: 'f1$phase');

    // a and c: a fresh folder with only the kept VK session's sealed files
    // (what a reinstalled app has once the user logged in again).
    final dataDir = Directory(
      p.join(files, phase == 'c' ? 'f1-phone-c' : 'f1-phone'),
    );
    if (phase != 'b') {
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
    } else {
      expect(dataDir.existsSync(), isTrue, reason: 'the folder of phase a');
      await check.act('phone-offline');
    }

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
    final collections = screen.collections!;
    final sync = screen.sync!;

    final reports = <RoundReport>[];
    void takeReport() {
      final last = devices.last;
      if (last != null && (reports.isEmpty || !identical(reports.last, last))) {
        reports.add(last);
      }
    }

    devices.addListener(takeReport);
    addTearDown(() => devices.removeListener(takeReport));

    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      what: 'the devices identity read',
    );
    expect(devices.on, phase == 'b', reason: 'sync on only in phase b');
    await check.waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 5),
      what: 'the start VK sync',
    );
    expect(sync.lastOutcome!.error, isNull, reason: 'the VK sync works');
    check.say('VK sync done: ${library.all.length} songs');

    bool hasFavorite(String key) => collections.favorites.any((f) {
      final track = library.byId(f.trackId);
      return track != null && songKeyOfTrack(track) == key;
    });

    // Settings shows groups since the phone redesign (plan 17): open its
    // Your devices group.
    Future<void> openDevices() async {
      await openPhoneDevices(tester, check.tapKey);
    }

    /// Waits until this phone's state equals [there] (rounds may still be
    /// bringing things), up to [timeout]; the difference, empty when equal.
    Future<String> settle(
      Map<String, Object?> there, {
      Set<String> skip = const {},
      Duration timeout = const Duration(minutes: 3),
    }) async {
      final clock = Stopwatch()..start();
      var difference = '';
      while (true) {
        difference = stateDifference(
          syncedState(library, collections, skip: skip),
          there,
        );
        if (difference.isEmpty || clock.elapsed > timeout) break;
        await check.idle(tester, const Duration(seconds: 2));
      }
      final here = syncedState(library, collections, skip: skip);
      check.say(
        'state here ${stateCounts(here)}: '
        '${difference.isEmpty ? 'equals the PC' : 'DIFFERS: $difference'} '
        '(${clock.elapsed.inSeconds} s)',
      );
      return difference;
    }

    if (phase == 'a') {
      final playable = check.playable();
      await check.put(
        'phone-keys',
        jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
      );
      final qr = await check.waitFor(
        tester,
        'qr',
        timeout: const Duration(minutes: 15),
      );
      scanCameraHook = (found) {
        Future<void>.delayed(
          const Duration(milliseconds: 800),
          () => found(qr),
        );
        return const ColoredBox(color: Colors.black);
      };
      addTearDown(() => scanCameraHook = null);
      await openDevices();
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
      await check.shot(tester, '1-joined');
      expect(find.text('Could not join'), findsNothing);
      final throughSnapshot =
          devices.last?.appliedSnapshot == true ||
          reports.any((r) => r.appliedSnapshot);
      check.say(
        'joined in ${clock.elapsed.inSeconds} s: state '
        '${devices.last?.state.name}, received ${devices.last?.received}, '
        'through the snapshot $throughSnapshot, library '
        '${library.all.length} songs',
      );
      await check.put('phone-device', devices.identity!.device);
      await check.tapKey(tester, 'devices-joining-go');
      final stateA = (jsonDecode(
        await check.waitFor(tester, 'pc-state-a'),
      ) as Map).cast<String, Object?>();
      final difference = await settle(stateA);
      final ok = difference.isEmpty && throughSnapshot;
      await check.put(
        'phone-a-equal',
        ok ? 'yes' : 'snapshot $throughSnapshot; $difference',
      );
      expect(throughSnapshot, isTrue, reason: 'the join took the snapshot');
      expect(difference, isEmpty);

      // F1d: hold the change in format + 1, apply the one beside it.
      final pair = (jsonDecode(await check.waitFor(tester, 'pc-newer')) as Map)
          .cast<String, String>();
      final ahead = int.parse(pair['ahead']!);
      final arrived = Stopwatch()..start();
      await check.waitUntil(
        tester,
        () => hasFavorite(pair['current']!),
        timeout: const Duration(minutes: 3),
        what: 'the favorite of the current format',
      );
      final held = devices.last?.held;
      final newerShown = hasFavorite(pair['newer']!);
      check.say(
        'the current-format favorite arrived after '
        '${arrived.elapsed.inSeconds} s; held $held, the newer one shown '
        '$newerShown',
      );
      await check.put(
        'phone-held',
        held == ahead && !newerShown ? 'yes' : 'held $held, shown $newerShown',
      );
      expect(held, ahead);
      expect(newerShown, isFalse);
      await openDevices();
      await check.shot(tester, '2-held');
      await check.put('phone-a-done', 'yes');
    }

    if (phase == 'b') {
      final pair = (jsonDecode(await check.waitFor(tester, 'pc-newer')) as Map)
          .cast<String, String>();
      final ahead = int.parse(pair['ahead']!);
      await check.waitUntil(
        tester,
        () => devices.last != null,
        timeout: const Duration(minutes: 2),
        what: 'the first round after the restart',
      );
      final first = devices.last!;
      check.say(
        'restarted offline: state ${first.state.name}, held ${first.held}, '
        'the newer one shown ${hasFavorite(pair['newer']!)}, the current '
        'one shown ${hasFavorite(pair['current']!)}',
      );
      expect(first.state, SyncState.offline);
      expect(first.held, ahead, reason: 'still held after a restart');
      expect(hasFavorite(pair['newer']!), isFalse);
      expect(hasFavorite(pair['current']!), isTrue);
      await openDevices();
      await check.shot(tester, '1-restarted-offline');

      // A favorite made here while offline.
      final mine = check.playable().firstWhere(
        (t) =>
            !collections.isFavorite(t.id) && songKeyOfTrack(t) != pair['newer'],
      );
      collections.setFavorite(mine, true);
      check.say('favorite row ${mine.id} while offline');
      // And a song heard to its end while offline (plan 16 C1): the PC
      // must show it as this phone's.
      final heard = check.playable().firstWhere((t) => t.id != mine.id);
      final play = collections.beginPlay(
        heard.id,
        start: PlayStart.chosen,
        shuffle: false,
      );
      collections.updatePlay(
        play,
        listenedMs: heard.durationSec * 1000,
        ended: PlayEnd.finished,
      );
      check.say('a play of row ${heard.id} while offline');
      await check.put('phone-offline-fav', songKeyOfTrack(mine)!);
      final pcAway = await check.waitFor(
        tester,
        'pc-away-fav',
        timeout: const Duration(minutes: 5),
      );
      await check.waitFor(
        tester,
        'pc-pruned',
        timeout: const Duration(minutes: 15),
      );
      expect(devices.last?.state, SyncState.offline);
      expect(hasFavorite(pcAway), isFalse, reason: 'nothing came offline');
      await check.act('phone-online');
      final backAt = DateTime.now().millisecondsSinceEpoch;
      final clock = Stopwatch()..start();
      await devices.syncNow();
      await check.waitUntil(
        tester,
        () =>
            hasFavorite(pcAway) &&
            reports.any(
              (r) => r.checkedMs > backAt && r.state == SyncState.upToDate,
            ),
        timeout: const Duration(minutes: 4),
        what: "the PC's favorite after coming back",
      );
      final back = reports.where((r) => r.checkedMs > backAt).toList();
      final throughSnapshot = back.any((r) => r.appliedSnapshot);
      check.say(
        'back after ${clock.elapsed.inSeconds} s: rounds '
        '${[for (final r in back) '${r.state.name}${r.appliedSnapshot ? '+snapshot' : ''} sent ${r.sent} got ${r.received} held ${r.held}'].join('; ')}',
      );
      await openDevices();
      await check.shot(tester, '2-back');
      final stateC = (jsonDecode(
        await check.waitFor(
          tester,
          'pc-state-c',
          timeout: const Duration(minutes: 5),
        ),
      ) as Map).cast<String, Object?>();
      final difference = await settle(stateC, skip: {pair['newer']!});
      final held = devices.last?.held;
      final ok = throughSnapshot && difference.isEmpty && held == ahead;
      await check.put(
        'phone-b-done',
        ok ? 'yes' : 'snapshot $throughSnapshot, held $held; $difference',
      );
      expect(throughSnapshot, isTrue, reason: 'back through the snapshot');
      expect(difference, isEmpty);
      expect(held, ahead, reason: 'still held after the snapshot');
    }

    if (phase == 'c') {
      final code = await check.waitFor(tester, 'recovery');
      final pcDevice = await check.waitFor(tester, 'pc-device');
      final oldPhone = await check.waitFor(tester, 'phone-device');
      final pair = (jsonDecode(await check.waitFor(tester, 'pc-newer')) as Map)
          .cast<String, String>();
      final newer = pair['newer']!;
      final ahead = int.parse(pair['ahead']!);
      await check.waitFor(
        tester,
        'phone-b-done',
        timeout: const Duration(minutes: 20),
      );
      await openDevices();
      await check.tapKey(tester, 'devices-recovery-open');
      await tester.tap(find.byKey(const ValueKey('devices-recovery-field')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('devices-recovery-field')),
        code,
      );
      final clock = Stopwatch()..start();
      await check.tapKey(tester, 'devices-recovery-next');
      await check.waitUntil(
        tester,
        () => find.byKey(const ValueKey('devices-old')).evaluate().isNotEmpty,
        timeout: const Duration(minutes: 5),
        what: 'Your old devices',
      );
      check.say('old devices after ${clock.elapsed.inSeconds} s');
      await check.shot(tester, '1-old-devices');
      // Keep the PC; the phone of a and b stays ticked: it is removed.
      await check.tapKey(tester, 'devices-old-$pcDevice');
      await check.shot(tester, '2-pc-kept');
      final recoveredAt = DateTime.now().millisecondsSinceEpoch;
      await check.tapKey(tester, 'devices-old-open');
      await check.waitUntil(
        tester,
        () =>
            find.byKey(const ValueKey('devices-old')).evaluate().isEmpty &&
            devices.on,
        timeout: const Duration(minutes: 3),
        what: 'the recovery to end',
      );
      final stateC = (jsonDecode(
        await check.waitFor(tester, 'pc-state-c'),
      ) as Map).cast<String, Object?>();
      final difference = await settle(stateC, skip: {newer});
      final rounds = reports.where((r) => r.checkedMs >= recoveredAt).toList();
      check.say(
        'recovered in ${clock.elapsed.inSeconds} s as a new device; listed '
        '${devices.devices().length}, PC kept '
        '${devices.devices().any((r) => r.device == pcDevice)}, old phone '
        'listed ${devices.devices().any((r) => r.device == oldPhone)}; rounds '
        '${[for (final r in rounds) '${r.state.name}${r.appliedSnapshot ? '+snapshot' : ''} got ${r.received} held ${r.held}'].join('; ')}',
      );
      await openDevices();
      await check.shot(tester, '3-recovered');
      expect(difference, isEmpty);
      expect(devices.devices().any((r) => r.device == pcDevice), isTrue);
      expect(devices.devices().any((r) => r.device == oldPhone), isFalse);
      expect(devices.last?.held, ahead, reason: 'the newer changes came along');
      await check.put('phone-recovered', devices.identity!.device);

      await check.tapKey(tester, 'devices-stop');
      await check.tapKey(tester, 'devices-stop-confirm');
      await check.waitUntil(tester, () => !devices.on, what: 'sync off');
      await check.put('phone-left', 'yes');
      await check.put('done-phone', 'yes');
    }
    await player.setPaused(true);
  });
}
