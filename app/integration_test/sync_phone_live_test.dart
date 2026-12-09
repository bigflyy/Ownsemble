// Real check of plan 15 E1g, the phone's side on the emulator: the real app
// in its own data folder (files/e1g-phone, with the kept VK session's
// sealed files copied in, so the app's real folder stays as it was), driven
// by taps, muted, while sync_pc_live_test.dart runs the PC app. They take
// turns through tool/sync_check_host.dart's board (see the PC test for the
// steps). The emulator has no camera pointed at the PC's QR code, so the
// QR's text stands in for the camera; the join itself is real.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'sync_live_tools.dart';

/// The server the recovery code is looked up on (the QR brings it for
/// the join): the local proxy when empty.
const serverOption = String.fromEnvironment('OWNSEMBLE_SYNC_SERVER');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sync between the PC and this phone, the phone side', (
    tester,
  ) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final realDir = await defaultDataDir();
    final files = p.dirname(realDir);
    final shots = p.join(files, 'e1g-shots');
    final shotsDir = Directory(shots);
    if (shotsDir.existsSync()) shotsDir.deleteSync(recursive: true);
    shotsDir.createSync(recursive: true);
    final check = SyncCheck('phone', shots);

    // Its own data folder, with the kept VK session's sealed files.
    final dataDir = Directory(p.join(files, 'e1g-phone'));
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
    check.say('own data folder with $sealed sealed session(s)');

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
    final player = screen.player;
    final devices = screen.devices!;
    final collections = screen.collections!;
    final sync = screen.sync!;
    await check.waitUntil(tester, () => player.isReady, what: 'player ready');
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
    check.say(
      'VK sync done: ${library.all.length} songs, '
      '${playable.length} playable',
    );
    await check.put(
      'phone-keys',
      jsonEncode([for (final t in playable) ?songKeyOfTrack(t)]),
    );
    final pcKeys = (jsonDecode(await check.waitFor(tester, 'pc-keys')) as List)
        .cast<String>()
        .toSet();

    Future<void> openSettings() async {
      await check.tapKey(tester, 'tab-library');
      await check.tapKey(tester, 'phone-settings');
    }

    Future<void> openSongs() async {
      // Settings is a view of the Library tab: Back leaves it.
      if (find.byKey(const ValueKey('settings-page')).evaluate().isNotEmpty) {
        await check.tapKey(tester, 'phone-back');
      }
      await check.tapKey(tester, 'tab-library');
      await check.tapKey(tester, 'chip-songs');
      await check.waitUntil(
        tester,
        () =>
            library.view.kind == ViewKind.songs &&
            library.visible.length == library.all.length,
        what: 'all songs shown',
      );
    }

    // 2. Join with the PC's QR code.
    final qr = await check.waitFor(tester, 'qr');
    scanCameraHook = (found) {
      Future<void>.delayed(const Duration(milliseconds: 800), () => found(qr));
      return const ColoredBox(color: Colors.black);
    };
    addTearDown(() => scanCameraHook = null);
    await openSettings();
    await check.shot(tester, '2a-settings-off');
    var clock = Stopwatch()..start();
    await check.tapKey(tester, 'devices-scan-open');
    await check.waitUntil(
      tester,
      () => find.byKey(const ValueKey('devices-joining')).evaluate().isNotEmpty,
      what: 'Getting your library',
    );
    await check.shot(tester, '2b-joining');
    await check.waitUntil(
      tester,
      () =>
          find.text('Your library is here').evaluate().isNotEmpty ||
          find.text('Joined').evaluate().isNotEmpty ||
          find.text('Could not join').evaluate().isNotEmpty,
      timeout: const Duration(minutes: 10),
      what: 'the join to end',
    );
    await check.shot(tester, '2c-joined');
    expect(find.text('Could not join'), findsNothing);
    check.say(
      'joined in ${clock.elapsed.inSeconds} s: state '
      '${devices.last?.state.name}, received ${devices.last?.received}, '
      'snapshot ${devices.last?.appliedSnapshot}, library '
      '${library.all.length} songs, favorites '
      '${collections.favorites.length}',
    );
    expect(
      find.text('Your library is here'),
      findsOneWidget,
      reason: 'the first round brought everything',
    );
    await check.put('phone-device', devices.identity!.device);
    await check.tapKey(tester, 'devices-joining-go');

    // 3. Play a song the PC has; then continue the PC's song.
    await openSongs();
    final both =
        playable.where((t) => pcKeys.contains(songKeyOfTrack(t))).toList()
          ..shuffle();
    var playing = false;
    for (final track in both.take(6)) {
      final result = await check.playByTap(tester, track);
      if (result.ok && await check.keepsPlaying(tester)) {
        await check.put('phone-playing', songKeyOfTrack(track)!);
        check.say(
          'playing row ${track.id} for the PC, sound after '
          '${result.toSoundMs} ms',
        );
        playing = true;
        break;
      }
      check.say('row ${track.id} did not play: ${result.error}');
    }
    expect(playing, isTrue, reason: 'a song plays for the PC');
    await check.shot(tester, '3a-playing');
    final pcSong = await check.waitFor(tester, 'pc-playing');
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () =>
          find.byKey(const ValueKey('devices-continue')).evaluate().isNotEmpty,
      timeout: const Duration(minutes: 3),
      what: "the Continue bar for the PC's song",
    );
    check.say('Continue bar ${clock.elapsed.inSeconds} s after the PC played');
    await check.shot(tester, '3b-continue-bar');
    final continued = player.timings.first;
    await check.tapKey(tester, 'devices-continue-play');
    final timing = await continued.timeout(const Duration(seconds: 40));
    expect(timing.ok, isTrue, reason: 'Continue plays: ${timing.error}');
    expect(
      songKeyOfTrack(player.current!),
      pcSong,
      reason: "Continue plays the PC's song",
    );
    expect(
      await check.keepsPlaying(tester),
      isTrue,
      reason: 'decoded audio after Continue',
    );
    check.say(
      'Continue: sound after ${timing.toSoundMs} ms at '
      '${player.position.inSeconds} s, keeps playing',
    );
    await check.shot(tester, '3c-continued');
    await check.put('phone-continued', 'yes');

    // 4. Offline: a favorite made now reaches the PC once back.
    await check.act('phone-offline');
    await openSettings();
    await check.tapKey(tester, 'devices-check-now');
    await check.waitUntil(
      tester,
      () => devices.last?.state == SyncState.offline,
      timeout: const Duration(minutes: 2),
      what: 'the offline state here',
    );
    await check.shot(tester, '4a-offline');
    final current = player.current!;
    final favorite = collections.isFavorite(current.id)
        ? both.firstWhere((t) => !collections.isFavorite(t.id))
        : current;
    if (identical(favorite, current)) {
      // Settings is a view of the Library tab: Back leaves it.
      if (find.byKey(const ValueKey('settings-page')).evaluate().isNotEmpty) {
        await check.tapKey(tester, 'phone-back');
      }
      await check.tapKey(tester, 'mini-player');
      await check.tapKey(tester, 'full-heart');
      await check.shot(tester, '4b-heart');
      await check.tapKey(tester, 'full-player-close');
    } else {
      collections.setFavorite(favorite, true);
    }
    expect(collections.isFavorite(favorite.id), isTrue);
    check.say(
      'favorite row ${favorite.id} while offline '
      '(${identical(favorite, current) ? 'heart in the player' : 'set'})',
    );
    await check.put('phone-fav-offline', songKeyOfTrack(favorite)!);
    await check.idle(tester, const Duration(seconds: 20));
    expect(devices.last?.state, SyncState.offline);
    await check.act('phone-online');
    clock = Stopwatch()..start();
    final backAt = DateTime.now().millisecondsSinceEpoch;
    await check.waitUntil(
      tester,
      () =>
          devices.last?.state == SyncState.upToDate &&
          devices.last!.checkedMs > backAt,
      timeout: const Duration(minutes: 3),
      what: 'a round going through after the phone is back',
    );
    check.say(
      'back online: a round went through after '
      '${clock.elapsed.inSeconds} s (no tap: the app retried by itself)',
    );
    await check.put('phone-online', 'yes');

    // 5. The PC's favorite made while it was offline.
    final pcBack = await check.waitFor(tester, 'pc-online');
    if (pcBack == 'yes') {
      final pcFav = await check.waitFor(tester, 'pc-fav-offline');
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
      check.say(
        "the PC's favorite arrived ${clock.elapsed.inSeconds} s "
        'after the PC was back',
      );
      await check.put('phone-saw-pc-fav', 'yes');
    }

    // 6. Removed by the PC, then back with the recovery code.
    await check.waitFor(tester, 'phone-removed');
    await openSettings();
    clock = Stopwatch()..start();
    await check.waitUntil(
      tester,
      () => devices.last?.state == SyncState.removed,
      timeout: const Duration(minutes: 3),
      what: 'this phone seeing it was removed',
    );
    check.say('saw it was removed after ${clock.elapsed.inSeconds} s');
    await check.shot(tester, '6a-removed');
    await check.put('phone-saw-removed', 'yes');
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(tester, () => !devices.on, what: 'sync off');
    final songsBefore = library.all.length;
    final code = await check.waitFor(tester, 'recovery');
    final pcDevice = await check.waitFor(tester, 'pc-device');
    await check.tapKey(tester, 'devices-recovery-open');
    await tester.tap(find.byKey(const ValueKey('devices-recovery-field')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('devices-recovery-field')),
      code,
    );
    await check.shot(tester, '6b-recovery-code');
    clock = Stopwatch()..start();
    await check.tapKey(tester, 'devices-recovery-next');
    try {
      await check.waitUntil(
        tester,
        () => find.byKey(const ValueKey('devices-old')).evaluate().isNotEmpty,
        timeout: const Duration(minutes: 5),
        what: 'Your old devices',
      );
    } on TestFailure {
      await check.shot(tester, '6x-recovery-stuck');
      final texts = find
          .descendant(
            of: find.byKey(const ValueKey('devices-recovery')),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((e) => (e.widget as Text).data ?? '')
          .where((t) => !t.contains('-'))
          .join(' | ');
      check.say('recovery page says: $texts');
      rethrow;
    }
    final oldRows = find.byWidgetPredicate(
      (w) =>
          w is CheckboxListTile &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('devices-old-'),
    );
    check.say(
      'old devices after ${clock.elapsed.inSeconds} s: '
      '${oldRows.evaluate().length} listed, all ticked '
      '${oldRows.evaluate().every((e) => (e.widget as CheckboxListTile).value == true)}',
    );
    await check.shot(tester, '6c-old-devices');
    // Keep the PC: untick it.
    await check.tapKey(tester, 'devices-old-$pcDevice');
    await check.shot(tester, '6d-pc-kept');
    await check.tapKey(tester, 'devices-old-open');
    await check.waitUntil(
      tester,
      () =>
          find.byKey(const ValueKey('devices-old')).evaluate().isEmpty &&
          devices.on,
      timeout: const Duration(minutes: 3),
      what: 'the recovery to end',
    );
    final newDevice = devices.identity!.device;
    check.say(
      'recovered as a new device; listed ${devices.devices().length}, '
      'PC kept ${devices.devices().any((r) => r.device == pcDevice)}, '
      'library $songsBefore -> ${library.all.length} songs',
    );
    expect(devices.devices().any((r) => r.device == pcDevice), isTrue);
    await check.shot(tester, '6e-recovered');
    await check.put('phone-recovered', newDevice);
    final after = both.firstWhere((t) => !collections.isFavorite(t.id));
    collections.setFavorite(after, true);
    final changedAt = DateTime.now().millisecondsSinceEpoch;
    await check.waitUntil(
      tester,
      () =>
          devices.last?.state == SyncState.upToDate &&
          devices.last!.checkedMs > changedAt,
      timeout: const Duration(minutes: 2),
      what: 'the favorite sent',
    );
    await check.put('phone-fav-after', songKeyOfTrack(after)!);
    await check.waitFor(
      tester,
      'pc-saw-recovered',
      timeout: const Duration(minutes: 5),
    );

    // 7. Stop syncing here; the PC stops after.
    await openSettings();
    await check.tapKey(tester, 'devices-stop');
    await check.tapKey(tester, 'devices-stop-confirm');
    await check.waitUntil(tester, () => !devices.on, what: 'sync off');
    await check.shot(tester, '7-off');
    for (final line in File(
      p.join(dataDir.path, 'perf.log'),
    ).readAsLinesSync()) {
      if (line.contains('devices round') || line.contains('sync reload')) {
        check.say('perf: ${line.length > 160 ? line.substring(0, 160) : line}');
      }
    }
    await check.put('phone-left', 'yes');
    await check.put('done-phone', 'yes');
    await player.setPaused(true);
  });
}
