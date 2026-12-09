// The screens of Your devices (plan 15 E1f) with a stand-in controller:
// the status words, Continue's offer, Turn on's pass problems and the code
// shown once, the old devices ticked by default, and lengths of names.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/devices_screens.dart';
import 'package:ownsemble/ui/theme.dart';

import 'devices_fake.dart';

Track vk(int i, {int length = 240}) => Track(
  id: i,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист $i',
  title: 'Песня $i',
  durationSec: length,
  sourceKey: '1_$i',
);

NowPlaying message({
  String song = 'vk:1_1',
  List<String> queue = const ['vk:1_0', 'vk:1_1', 'vk:1_2'],
  int index = 1,
  int positionMs = 60000,
  bool playing = false,
  required int atMs,
}) => NowPlaying(
  song: song,
  positionMs: positionMs,
  playing: playing,
  queue: queue,
  index: index,
  atMs: atMs,
);

void main() {
  late LibraryStore store;
  late FakeDevices devices;
  final songs = {for (var i = 0; i < 4; i++) 'vk:1_$i': vk(i)};

  setUp(() {
    store = LibraryStore.open(':memory:');
    devices = FakeDevices(store)
      ..names = {'pc': 'PC (Windows)', 'phone': 'Redmi Note 14 Pro (Android)'};
  });
  tearDown(() => store.close());

  group('status words', () {
    test('every state has a title, a hint and a bar text', () {
      for (final state in SyncState.values) {
        devices.set(on: true, state: state, checkedMs: 0);
        final status = devicesStatus(devices, phone: false);
        expect(status.title, isNotEmpty, reason: state.name);
        expect(status.hint, isNotEmpty, reason: state.name);
        expect(status.bar, isNotEmpty, reason: state.name);
      }
    });

    test('the phone is named a phone', () {
      devices.set(on: true, state: SyncState.removed);
      expect(
        devicesStatus(devices, phone: true).title,
        'This phone was removed from your devices',
      );
      expect(
        devicesStatus(devices, phone: false).title,
        'This PC was removed from your devices',
      );
    });

    test('changes held for a newer app are told after a good round', () {
      // Found by the real check F1d: a round that went through while
      // changes of a newer format wait unread said only "Up to date".
      devices.set(on: true, state: SyncState.upToDate, held: 2, checkedMs: 0);
      final status = devicesStatus(devices, phone: true);
      expect(status.title, 'Update Ownsemble to receive 2 changes');
      expect(status.bar, 'Update to receive changes');
      expect(status.tone, StatusTone.warn);
      devices.set(on: true, state: SyncState.upToDate, held: 1, checkedMs: 0);
      expect(
        devicesStatus(devices, phone: true).title,
        'Update Ownsemble to receive 1 change',
      );
      devices.set(on: true, state: SyncState.updateApp, held: 1, checkedMs: 0);
      expect(
        devicesStatus(devices, phone: true).title,
        'Update Ownsemble to receive 1 change',
      );
      devices.set(on: true, state: SyncState.upToDate, checkedMs: 0);
      expect(devicesStatus(devices, phone: true).title, 'Up to date');
    });

    test('a rolled-back library says so before any round', () {
      devices.rolledBack = true;
      expect(devicesStatus(devices, phone: false).tone, StatusTone.error);
    });

    test('ago text', () {
      final now = DateTime(2026, 12, 8, 15);
      int before(Duration d) => now.subtract(d).millisecondsSinceEpoch;
      expect(agoText(before(const Duration(seconds: 20)), now), 'just now');
      expect(agoText(before(const Duration(minutes: 1)), now), '1 minute ago');
      expect(agoText(before(const Duration(hours: 3)), now), '3 hours ago');
      expect(agoText(before(const Duration(days: 12)), now), '12 days ago');
    });
  });

  group('Continue offer', () {
    final now = DateTime(2026, 12, 8, 15);
    final nowMs = now.millisecondsSinceEpoch;

    test('the newest message of the other devices, its list and place', () {
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs - 600000, song: 'vk:1_0')),
        (device: 'phone', now: message(atMs: nowMs - 60000)),
      ];
      final offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect(offer.deviceName, 'Redmi Note 14 Pro');
      expect(offer.track.id, 1);
      expect([for (final t in offer.queue().list) t.id], [0, 1, 2]);
      expect(offer.queue().index, 1);
      expect(offer.position, const Duration(minutes: 1));
    });

    test('a playing song is counted on, up to 5 s before its end', () {
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs - 30000, playing: true)),
      ];
      var offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect(offer.position, const Duration(seconds: 90));
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs - 3600000 * 2, playing: true)),
      ];
      offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect(offer.position, const Duration(seconds: 235));
    });

    test('nothing when old, unknown here, or already playing here', () {
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs - 13 * 3600000)),
      ];
      expect(
        continueOffer(
          devices,
          trackOf: (key) => songs[key],
          playingHere: null,
          now: now,
        ),
        isNull,
      );
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs, song: 'vk:9_9')),
      ];
      expect(
        continueOffer(
          devices,
          trackOf: (key) => songs[key],
          playingHere: null,
          now: now,
        ),
        isNull,
      );
      devices.others = [(device: 'pc', now: message(atMs: nowMs))];
      expect(
        continueOffer(
          devices,
          trackOf: (key) => songs[key],
          playingHere: vk(1),
          now: now,
        ),
        isNull,
      );
    });

    test('a queued song plays first, the list after its place', () {
      devices.others = [
        (device: 'pc', now: message(atMs: nowMs, song: 'vk:1_3', index: 0)),
      ];
      final offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect([for (final t in offer.queue().list) t.id], [3, 1, 2]);
      expect(offer.queue().index, 0);
    });

    test('a queued song whose list place is gone keeps only later songs', () {
      devices.others = [
        (
          device: 'pc',
          now: message(
            atMs: nowMs,
            song: 'vk:1_3',
            queue: const ['vk:1_0', 'vk:9_9', 'vk:1_2'],
            index: 1,
          ),
        ),
      ];
      final offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect([for (final t in offer.queue().list) t.id], [3, 2]);
    });

    test('songs this library lacks are left out of the list', () {
      devices.others = [
        (
          device: 'pc',
          now: message(
            atMs: nowMs,
            queue: const ['vk:9_9', 'vk:1_1', 'vk:1_2'],
          ),
        ),
      ];
      final offer = continueOffer(
        devices,
        trackOf: (key) => songs[key],
        playingHere: null,
        now: now,
      )!;
      expect([for (final t in offer.queue().list) t.id], [1, 2]);
      expect(offer.queue().index, 0);
    });
  });

  Widget app(Widget child) => MaterialApp(
    theme: buildTheme(OwnColors.dark),
    home: Scaffold(body: child),
  );

  testWidgets('Turn on shows the pass problem, then the code once', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showTurnOn(context, devices),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // Turn on does nothing without a pass.
    await tester.tap(find.byKey(const ValueKey('devices-turn-on-confirm')));
    await tester.pumpAndSettle();
    expect(devices.turnOnCalls, 0);
    await tester.enterText(find.byKey(const ValueKey('devices-pass')), 'x');
    devices.turnOnError = const TurnOnFailed(TurnOnProblem.wrongPass, '');
    await tester.tap(find.byKey(const ValueKey('devices-turn-on-confirm')));
    await tester.pumpAndSettle();
    expect(find.textContaining('That pass is not right'), findsOne);
    devices.turnOnError = null;
    await tester.tap(find.byKey(const ValueKey('devices-turn-on-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('K7QM-2XRP-9VDA-4HTW-LN3E-8CJF'), findsOne);
    await tester.tap(find.byKey(const ValueKey('devices-code-saved')));
    await tester.pumpAndSettle();
    expect(find.text('K7QM-2XRP-9VDA-4HTW-LN3E-8CJF'), findsNothing);
    expect(devices.on, isTrue);
  });

  testWidgets('old devices are all ticked; the button counts them', (
    tester,
  ) async {
    devices.names = {'a': 'Home PC (Windows)', 'b': 'Old phone (Android)'};
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: OldDevicesPage(devices: devices, old: const ['a', 'b']),
      ),
    );
    expect(find.text('Remove 2 and open my data'), findsOne);
    await tester.tap(find.byKey(const ValueKey('devices-old-b')));
    await tester.pump();
    expect(find.text('Remove 1 and open my data'), findsOne);
    await tester.tap(find.byKey(const ValueKey('devices-old-a')));
    await tester.pump();
    expect(find.text('Open my data'), findsOne);
    await tester.tap(find.byKey(const ValueKey('devices-old-a')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('devices-old-open')));
    await tester.pumpAndSettle();
    expect(devices.removed, {'a'});
  });

  test('counts are grouped; this device is named as in the mock-ups', () {
    expect(groupedCount(7), '7');
    expect(groupedCount(12480), '12,480');
    expect(groupedCount(1234567), '1,234,567');
    expect(
      deviceTitle(
        const DeviceRow(
          device: 'x',
          name: 'Redmi Note 14 Pro (Android)',
          isThis: true,
        ),
      ),
      'This phone (Redmi Note 14 Pro)',
    );
    expect(
      deviceTitle(
        const DeviceRow(device: 'x', name: 'PC (Windows)', isThis: true),
      ),
      'This PC (Windows)',
    );
    expect(
      deviceTitle(
        const DeviceRow(device: 'x', name: 'PC (Windows)', isThis: false),
      ),
      'PC (Windows)',
    );
  });

  test('a device icon follows its name', () {
    expect(
      deviceIcon('Redmi Note 14 Pro (Android)'),
      Icons.smartphone_outlined,
    );
    expect(deviceIcon('PC (Windows)'), Icons.computer_outlined);
    expect(
      seenText(
        const DeviceRow(device: 'x', name: 'PC', isThis: true),
        DateTime(2026),
      ),
      'This device',
    );
  });
}
