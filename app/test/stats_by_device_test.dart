// Stats for one device and the "Where you listen" split (plan 16, B2).
// A play with no device is this device's: sync never turned on, or from
// before Turn on (user, 2026-12-10: "my plays can be substituted for all
// being from this device, pc").
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/day_range.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/play_period.dart';
import 'package:ownsemble/library/play_stats.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/song_filters.dart';
import 'package:ownsemble/ui/stats_devices.dart';
import 'package:ownsemble/ui/stats_page.dart';
import 'package:ownsemble/ui/theme.dart';

import 'sync_support.dart';

final songs = [
  song('-1_2', 'Кино', 'Звезда по имени Солнце'),
  song('3_4', 'Ария', 'Беспечный ангел'),
];

/// Plays [trackId] at [atMs] on [install], heard for [heardMs].
void listen(Install install, int trackId, int atMs, int heardMs) {
  final play = install.store.beginPlay(
    trackId,
    start: PlayStart.chosen,
    shuffle: false,
    atMs: atMs,
  );
  install.store.updatePlay(play, listenedMs: heardMs, ended: PlayEnd.finished);
}

void main() {
  late Install pc, phone;
  // 2026-12-10 12:00 local and the next day.
  final day = DateTime(2026, 12, 10);
  final noon = DateTime(2026, 12, 10, 12).millisecondsSinceEpoch;
  final range = DayRange(day, day);

  setUp(() {
    pc = Install(pcId, songs, account: 42);
    phone = Install(phoneId, songs, account: 42);
    // One play from before sync on the PC: it is the PC's.
    pc.store.changes.stop();
    pc.store.addPlay(pc.ids.first, atMs: noon - 3600000);
    pc.store.changes.start(DeviceIdentity(pcId));
    listen(pc, pc.ids.first, noon, 200000);
    listen(phone, phone.ids.last, noon + 1000, 150000);
    listen(phone, phone.ids.last, noon + 400000, 30000); // too short to count
    pc.takeFrom(phone);
  });
  tearDown(() {
    pc.close();
    phone.close();
  });

  int plays(Map<int, SongPlays> map) =>
      map.values.fold<int>(0, (int sum, SongPlays p) => sum + p.plays);

  test("History's details: each play's device as Stats names it and "
      'whether it counts (plan 17 B11)', () {
    final store = pc.store;
    final history = store.history();
    final details = store.historyDetails(pcId);
    expect(details.keys.toSet(), {for (final e in history) e.id});
    final byTime = {for (final e in history) e.playedAtMs: details[e.id]!};
    // From before sync: no device recorded, so this PC's.
    expect(byTime[noon - 3600000]!.device, pcId);
    expect(byTime[noon]!.device, pcId);
    expect(byTime[noon + 1000]!.device, phoneId);
    expect(byTime[noon + 1000]!.counts, isTrue);
    // Heard 30 s of a longer song: it did not count.
    expect(byTime[noon + 400000]!.counts, isFalse);
  });

  test('song plays for one device leave the others out', () {
    final store = pc.store;
    expect(plays(store.songPlays(range: range)), 3);
    expect(plays(store.songPlays(range: range, device: pcId)), 2);
    expect(plays(store.songPlays(range: range, device: phoneId)), 1);
    expect(store.songPlays(device: phoneId).keys, [pc.idOf('vk:3_4')]);
    expect(
      store.songPlays(trackId: pc.idOf('vk:-1_2'), device: phoneId),
      isEmpty,
    );
  });

  test('heard time, the calendar and the week grid follow the device', () {
    final store = pc.store;
    expect(store.listenedIn([range], device: phoneId), [180000]);
    expect(store.listenedIn([range], device: pcId), [200000]);
    expect(store.playsIn(range, device: phoneId), hasLength(2));
    expect(store.playsIn(range, device: pcId), hasLength(2));
    final grid = store.heardByWeekHour(range, device: phoneId);
    expect(grid.fold(0, (a, b) => a + b), 180000);
    expect(store.heardByDay(range, device: pcId), [200000]);
    expect(store.daysListened(range, device: phoneId), 1);
    expect(
      store.daysListened(DayRange.day(DateTime(2026, 12, 11)), device: phoneId),
      0,
    );
    expect(store.daysListened(null), 1);
  });

  test('the split names each device, this one with its plays from before', () {
    expect(pc.store.listeningByDevice(range), {
      pcId: (plays: 2, listenedMs: 200000),
      phoneId: (plays: 1, listenedMs: 180000),
    });
    expect(pc.store.listeningByDevice(null)[pcId]?.plays, 2);
  });

  test('sync turned on again under a new id keeps the old plays this '
      'device\'s', () {
    const again = '0189abcd-ef01-7000-8000-00000000000c';
    final store = pc.store;
    store.changes.stop();
    store.changes.start(const DeviceIdentity(again));
    expect(store.listeningByDevice(range), {
      again: (plays: 2, listenedMs: 200000),
      phoneId: (plays: 1, listenedMs: 180000),
    });
    int sum(Map<int, SongPlays> map) =>
        map.values.fold<int>(0, (int n, SongPlays p) => n + p.plays);
    expect(sum(store.songPlays(range: range, device: again)), 2);
    expect(sum(store.songPlays(range: range, device: pcId)), 0);
    final StatsDevices devices = (
      self: again,
      group: [again],
      names: {pcId: 'DESKTOP-1', again: 'DESKTOP-1'},
      phone: false,
    );
    // The phone left the group but its plays stay on offer; the old id not.
    expect(statsDeviceList(devices, store.listeningByDevice(range)), [
      again,
      phoneId,
    ]);
  });

  test('with sync never on, all plays are this device\'s, under null', () {
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final [star, _] = store.upsertAll(vk, songs);
    store.addPlay(star, atMs: noon);
    expect(store.listeningByDevice(range), {null: (plays: 1, listenedMs: 0)});
  });

  test('counting one device still reads plays from an index alone', () {
    final store = pc.store;
    expect(
      store.explainSongPlays(range: range, device: phoneId),
      contains('COVERING INDEX history_by_time'),
    );
    expect(
      store.explainSongPlays(device: phoneId),
      contains('COVERING INDEX history_by_track'),
    );
  });
  test('Stats follows the chosen device; the Songs list counts all', () {
    final filters = SongFilters(
      pc.store,
      clock: () => DateTime(2026, 12, 10, 18),
    )..load();
    filters.setPeriod(const PlayPeriod.month());
    int sum(Map<int, SongPlays> map) =>
        map.values.fold<int>(0, (int total, SongPlays p) => total + p.plays);
    expect(sum(filters.statsInPeriod), 3);
    expect(filters.devicesInPeriod[phoneId], (plays: 1, listenedMs: 180000));

    filters.setStatsDevice(phoneId);
    expect(sum(filters.statsInPeriod), 1);
    expect(sum(filters.inPeriod), 3);
    expect(filters.heardByDay(range), [180000]);
    expect(filters.playsIn(range), hasLength(2));
    expect(filters.devicesInPeriod.keys.toSet(), {pcId, phoneId});

    // A new play on the phone arrives: the phone's numbers are read again.
    phone.now += 1000;
    listen(phone, phone.ids.first, noon + 900000, 200000);
    pc.takeFrom(phone);
    filters.playsChangedOf({pc.idOf('vk:-1_2')});
    expect(sum(filters.statsInPeriod), 2);

    filters.setStatsDevice(null);
    expect(sum(filters.statsInPeriod), 4);
  });
  testWidgets('Stats shows the devices and counts the one picked', (
    tester,
  ) async {
    final filters = SongFilters(
      pc.store,
      clock: () => DateTime(2026, 12, 10, 18),
    )..load();
    filters.setPeriod(const PlayPeriod.month());
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final StatsDevices devices = (
      self: pcId,
      group: [pcId, phoneId],
      names: {pcId: 'DESKTOP-1', phoneId: 'Redmi Note 14 Pro (Android)'},
      phone: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: filters,
            builder: (context, _) => StatsPage(
              filters: filters,
              songs: pc.store.loadAll(),
              onPlay: (_, _) {},
              onOpenArtist: (_) {},
              onOpenAlbum: (_) {},
              devices: devices,
            ),
          ),
        ),
      ),
    );
    Finder key(String k) => find.byKey(ValueKey(k));
    String tile(String name) => tester
        .widgetList<Text>(
          find.descendant(of: key(name), matching: find.byType(Text)),
        )
        .elementAt(1)
        .data!;

    expect(key('stats-device-all'), findsOneWidget);
    expect(find.text('This PC'), findsNWidgets(2)); // button and bar
    expect(find.text('Redmi Note 14 Pro'), findsNWidgets(2));
    expect(find.text('Where you listen'), findsOneWidget);
    expect(tile('stats-tile-plays'), '3');
    // PC 200 s and phone 180 s heard: 53% and 47%.
    expect(find.text('53%'), findsOneWidget);
    expect(find.text('47%'), findsOneWidget);

    await tester.tap(key('stats-device-$phoneId'));
    await tester.pump();
    expect(filters.statsDevice, phoneId);
    expect(tile('stats-tile-plays'), '1');

    // The phone's bar row again: every device.
    await tester.tap(key('stats-where-$phoneId'));
    await tester.pump();
    expect(filters.statsDevice, isNull);
    expect(tile('stats-tile-plays'), '3');
  });

  testWidgets('with one device there are no device buttons', (tester) async {
    final filters = SongFilters(
      pc.store,
      clock: () => DateTime(2026, 12, 10, 18),
    )..load();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: StatsPage(
            filters: filters,
            songs: pc.store.loadAll(),
            onPlay: (_, _) {},
            onOpenArtist: (_) {},
            onOpenAlbum: (_) {},
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('stats-devices')), findsNothing);
    expect(find.text('Where you listen'), findsNothing);
  });
}
