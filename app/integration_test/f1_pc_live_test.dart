// Real check of plan 15 F1a-F1d, the PC's side: the real app on a copy of
// the test library, muted, against the local sync server started by the
// host with short limits (batches kept 120 s, a snapshot replaced after
// 90 s: tool/sync_check_host.dart --short-limits 120,90), while
// f1_phone_live_test.dart runs on the emulator three times (phases a, b, c).
// They take turns through the host's board:
//
//   1. Favorites and a Stack before Turn on, Turn on, more after; wait for
//      a snapshot and the round after it, so the server keeps no batch from
//      the start: a new device must take the snapshot.
//   a. (F1a) A fresh phone folder joins by QR -> it applied the snapshot;
//      favorites, Stacks and plays equal this PC's.
//      (F1d) This PC sends one favorite in format + 1 and one in the
//      current format -> the phone holds the first, applies the second.
//   b. (F1d) The phone restarts offline -> still held. (F1c) It stays
//      offline while this PC changes things, a newer snapshot covers them
//      and their batches pass the age limit -> the phone comes back through
//      the snapshot, nothing lost either way.
//   c. (F1b) Another fresh phone folder recovers with the recovery code,
//      keeping this PC and removing the phone of a and b -> equal again.
//
//   flutter test integration_test/f1_pc_live_test.dart -d windows
//     --dart-define=OWNSEMBLE_DATA=<copy of the feel library>
//     --dart-define=OWNSEMBLE_SESSION=<test account session.json>
//
// Prints states, counts and row ids only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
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

/// The host's short limits (--short-limits 120,90).
const batchAge = Duration(seconds: 120);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('F1: snapshot join, newer format, long offline, recovery; PC', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    final shots = p.join(p.dirname(dataDir), 'f1-shots');
    Directory(shots).createSync(recursive: true);
    final check = SyncCheck('pc', shots, prefix: 'f1');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    addTearDown(() => debugFormatAhead = 0);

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
    final collections = screen.collections!;
    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
    await check.waitUntil(
      tester,
      () => devices.loaded,
      timeout: const Duration(seconds: 40),
      what: 'the devices identity read',
    );
    expect(devices.on, isFalse, reason: 'a fresh copy has sync off');

    // Every round's report, as it comes.
    final reports = <RoundReport>[];
    void takeReport() {
      final last = devices.last;
      if (last != null && (reports.isEmpty || !identical(reports.last, last))) {
        reports.add(last);
      }
    }

    devices.addListener(takeReport);
    addTearDown(() => devices.removeListener(takeReport));

    final playable = check.playable()..shuffle();
    check.say(
      'library ${library.all.length} songs, ${playable.length} playable VK '
      'songs, ${collections.history().length} plays',
    );
    await check.put(
      'pc-keys',
      jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
    );
    final phoneKeys = <String>{};
    var nextSong = 0;

    /// A song both have that is no favorite yet.
    Track freshSong() {
      while (true) {
        final track = playable[nextSong++];
        if ((phoneKeys.isEmpty || phoneKeys.contains(songKeyOfTrack(track))) &&
            !collections.isFavorite(track.id)) {
          return track;
        }
      }
    }

    bool hasFavorite(String key) => collections.favorites.any((f) {
      final track = library.byId(f.trackId);
      return track != null && songKeyOfTrack(track) == key;
    });

    /// Waits for a round that wrote a snapshot after [sinceMs], then for
    /// the round after it (its acknowledgement prunes covered batches).
    Future<void> snapshotThenOneRound(int sinceMs, String what) async {
      final clock = Stopwatch()..start();
      await check.waitUntil(
        tester,
        () => reports.any((r) => r.wroteSnapshot && r.checkedMs > sinceMs),
        timeout: const Duration(minutes: 6),
        what: 'a snapshot ($what)',
      );
      final wroteAt = reports
          .lastWhere((r) => r.wroteSnapshot && r.checkedMs > sinceMs)
          .checkedMs;
      check.say('snapshot written ($what) after ${clock.elapsed.inSeconds} s');
      final report = await devices.syncNow();
      expect(report?.state, SyncState.upToDate, reason: 'the round after');
      expect(report!.checkedMs, greaterThan(wroteAt));
    }

    // 1. Favorites and a Stack before Turn on, more after.
    final stack = collections.createStack('Проверка F1');
    for (var i = 0; i < 2; i++) {
      collections
        ..setFavorite(freshSong(), true)
        ..addToStack(stack, freshSong());
    }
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
    final code = tester
        .widget<SelectableText>(find.byKey(const ValueKey('devices-code-text')))
        .data!;
    check.say('Turn on: recovery code after ${clock.elapsedMilliseconds} ms');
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
    check.say('on: device $pcDevice, group ${devices.identity!.group}');

    phoneKeys.addAll(
      (jsonDecode(
        await check.waitFor(
          tester,
          'phone-keys',
          timeout: const Duration(minutes: 30),
        ),
      ) as List).cast<String>(),
    );
    final afterOn = DateTime.now().millisecondsSinceEpoch;
    collections
      ..setFavorite(freshSong(), true)
      ..addToStack(stack, freshSong());
    await snapshotThenOneRound(afterOn, 'after the changes made while on');
    final stateA = syncedState(library, collections);
    check.say('state for the join: ${stateCounts(stateA)}');
    await check.put('pc-state-a', jsonEncode(stateA));

    // a. A fresh phone folder joins by QR.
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
    await check.shot(tester, 'a1-added');
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('devices-added')),
        matching: find.text('OK'),
      ),
    );
    await tester.pump();
    final phoneA = await check.waitFor(tester, 'phone-device');
    expect(
      await check.waitFor(tester, 'phone-a-equal'),
      'yes',
      reason: 'the joined phone equals this PC',
    );

    // F1d: one favorite in format + 1, one in the current format.
    final newer = freshSong();
    final current = freshSong();
    final before = devices.store.changes.ownSeq;
    debugFormatAhead = 1;
    collections.setFavorite(newer, true);
    debugFormatAhead = 0;
    // The favorite, and the song change naming it when none was held yet.
    final ahead = devices.store.changes.ownSeq - before;
    collections.setFavorite(current, true);
    final newerKey = songKeyOfTrack(newer)!;
    check.say(
      'favorite row ${newer.id}: $ahead change(s) in format + 1; row '
      '${current.id} in the current format',
    );
    await check.put(
      'pc-newer',
      jsonEncode({
        'newer': newerKey,
        'current': songKeyOfTrack(current),
        'ahead': '$ahead',
      }),
    );
    await devices.syncNow();
    expect(
      await check.waitFor(tester, 'phone-held'),
      'yes',
      reason: 'the phone holds the newer change, applies the other',
    );
    await check.waitFor(
      tester,
      'phone-a-done',
      timeout: const Duration(minutes: 5),
    );

    // b. The phone restarts offline; this PC changes things meanwhile.
    await check.waitFor(
      tester,
      'phone-offline-fav',
      timeout: const Duration(minutes: 20),
    );
    final whileAway = freshSong();
    final changedAt = DateTime.now().millisecondsSinceEpoch;
    collections
      ..setFavorite(whileAway, true)
      ..addToStack(stack, freshSong());
    check.say(
      'while the phone is away: favorite row ${whileAway.id}, a Stack song',
    );
    await check.put('pc-away-fav', songKeyOfTrack(whileAway)!);
    await devices.syncNow();
    await snapshotThenOneRound(changedAt, 'covering the changes while away');
    // Past the batch age, one more round: its acknowledgement prunes the
    // covered batches the offline phone never acknowledged.
    final pruneAt = changedAt + batchAge.inMilliseconds + 20000;
    final wait = pruneAt - DateTime.now().millisecondsSinceEpoch;
    if (wait > 0) await check.idle(tester, Duration(milliseconds: wait));
    final pruned = await devices.syncNow();
    expect(pruned?.state, SyncState.upToDate);
    check.say(
      'the batches of the changes are past ${batchAge.inSeconds} s and '
      'covered: pruned at this round (${DateTime.now().millisecondsSinceEpoch - changedAt} ms after)',
    );
    await check.put('pc-pruned', 'yes');
    final phoneFav = await check.waitFor(tester, 'phone-offline-fav');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => hasFavorite(phoneFav),
      timeout: const Duration(minutes: 4),
      what: "the phone's offline favorite",
    );
    check.say(
      "the phone's offline favorite arrived ${clock.elapsed.inSeconds} s "
      'after it was let back',
    );
    // Its offline play comes as the phone's (plan 16 C1).
    await check.waitUntil(
      tester,
      () => collections.history().any((h) => h.device == phoneA),
      timeout: const Duration(minutes: 4),
      what: "the phone's offline play",
    );
    final byDevice = <String, int>{};
    for (final h in collections.history()) {
      final who = h.device == phoneA
          ? 'phone'
          : h.device == pcDevice
          ? 'this PC'
          : '${h.device}';
      byDevice[who] = (byDevice[who] ?? 0) + 1;
    }
    check.say('plays by device: $byDevice');
    expect(byDevice.keys.toSet(), {'this PC', 'phone'});
    final stateC = syncedState(library, collections, skip: {newerKey});
    check.say('state after the long offline: ${stateCounts(stateC)}');
    await check.put('pc-state-c', jsonEncode(stateC));
    expect(
      await check.waitFor(
        tester,
        'phone-b-done',
        timeout: const Duration(minutes: 5),
      ),
      'yes',
      reason: 'the phone back from the long offline equals this PC',
    );

    // c. Another fresh phone folder recovers, keeping this PC.
    final phoneC = await check.waitFor(
      tester,
      'phone-recovered',
      timeout: const Duration(minutes: 25),
    );
    await devices.syncNow();
    await check.waitUntil(
      tester,
      () =>
          devices.devices().any((r) => r.device == phoneC) &&
          !devices.devices().any((r) => r.device == phoneA),
      timeout: const Duration(minutes: 3),
      what: 'the recovered phone listed, the old one gone',
    );
    expect(devices.on, isTrue, reason: 'this PC was kept');
    check.say(
      'recovered phone listed, the phone of a and b removed; listed '
      '${devices.devices().length}, state ${devices.last?.state.name}',
    );
    await check.tapKey(tester, 'nav-settings');
    await check.shot(tester, 'c1-recovered');

    // Stop syncing: the phone first, then this PC (the last device).
    await check.waitFor(
      tester,
      'phone-left',
      timeout: const Duration(minutes: 10),
    );
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(
      tester,
      () => !devices.on,
      timeout: const Duration(minutes: 2),
      what: 'sync off here',
    );
    for (final line in File(p.join(dataDir, 'perf.log')).readAsLinesSync()) {
      if (line.contains('devices round') && line.contains('snapshot')) {
        check.say('perf: ${line.length > 160 ? line.substring(0, 160) : line}');
      }
    }
    await check.put('done-pc', 'yes');
    await player.setPaused(true);
  });
}
