// Renders the Stats place as it is today (plan 16 B1) to PNG files with the
// real fonts, PC and phone, so the device mock-ups start from the app's
// real look. Made-up plays over the current month, a song playing below.
//
// Run from app/:
//   flutter test tool/stats_shots_test.dart \
//       --dart-define=OWNSEMBLE_SHOTS=<folder>

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/cover_store.dart';
import 'package:ownsemble/ui/albums.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/song_filters.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:path/path.dart' as p;

import '../test/devices_fake.dart';

const shotsDir = String.fromEnvironment(
  'OWNSEMBLE_SHOTS',
  defaultValue: 'build/shots-stats',
);

class _ShotPlayer extends PlayerService {
  _ShotPlayer() : super(muted: true, dataDir: '.');

  Track? _track;
  final _changes = StreamController<Track?>.broadcast();

  @override
  bool get isReady => true;
  @override
  Track? get current => _track;
  @override
  bool get currentLoaded => _track != null;
  @override
  Stream<Duration> get positions => const Stream.empty();
  @override
  Duration get position => const Duration(seconds: 151);
  @override
  Duration get duration => const Duration(seconds: 289);
  @override
  Stream<Track?> get currentStream => _changes.stream;

  @override
  Future<PlayTiming> play(
    Track track, {
    Duration? from,
    bool retry = false,
  }) async {
    _track = track;
    _changes.add(track);
    return const PlayTiming(ok: true, cached: true, resolveMs: 0, toSoundMs: 1);
  }

  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> seekBy(Duration offset) async {}
  @override
  Future<void> seek(Duration to) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool mute) async {}
}

class _SilentCovers extends CoverStore {
  _SilentCovers() : super(dataDir: '.');

  @override
  String? storedPath(String url) => null;

  @override
  CoverRequest? fetch(String url, void Function(String? path) onDone) => null;
}

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(file).readAsBytesSync())),
    );
  }
  await loader.load();
}

void main() {
  setUpAll(() async {
    await loadFont('Golos Text', [
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/GolosText-$w.ttf',
    ]);
    final icons = p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '..',
        '..',
        'material_fonts',
        'MaterialIcons-Regular.otf',
      ),
    );
    if (File(icons).existsSync()) await loadFont('MaterialIcons', [icons]);
  });

  /// 10 December 2026, as in the mock-ups.
  final now = DateTime(2026, 12, 10, 14);

  Future<void> shoot(
    WidgetTester tester, {
    required bool phone,
    required Size size,
    required String name,
    bool chooseOther = false,
  }) async {
    final saved = <String, String?>{};
    // Stats by device (plan 16): this device records as 'this', and a
    // second one with a long name sent its plays.
    const other = 'other';
    final otherName = phone
        ? 'Home desktop with a rather long name (Windows)'
        : 'Redmi Note 14 Pro with a rather long name (Android)';
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    store.changes.start(const DeviceIdentity('this'));
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    const songs = [
      ('Goo Goo Dolls', 'Iris'),
      ('Northern Lines', 'Morning Song'),
      ('Ada Reyes', 'Glass Harbour'),
      ('Mira', 'Slow'),
      ('Northern Lines', 'Paper Boats'),
      ('Ada Reyes', 'Lighthouse'),
      ('Tom Vale', 'Long Road Home'),
      ('Mira', 'Quiet Hours'),
    ];
    final ids = store.upsertAll(vk, [
      for (final (i, (artist, title)) in songs.indexed)
        NewTrack(
          sourceKey: '1_$i',
          artist: artist,
          title: title,
          album: 'Album $i',
          durationSec: 200 + i * 17,
          addedAt: 100 - i,
        ),
    ]);
    // Plays over the last weeks: song i played (8 - i) times this month and
    // a few times last month, for the comparison.
    for (final (i, id) in ids.indexed) {
      for (var k = 0; k < 8 - i; k++) {
        for (final day in [1 + k, 12 + k]) {
          final at = day <= 9
              ? DateTime(2026, 12, day, 9 + i)
              : DateTime(2026, 11, day, 9 + i);
          final play = store.beginPlay(
            id,
            start: PlayStart.chosen,
            shuffle: false,
            atMs: at.millisecondsSinceEpoch,
          );
          store.updatePlay(
            play,
            listenedMs: (180 + i * 10) * 1000,
            ended: PlayEnd.finished,
          );
        }
      }
    }
    // The other device played the first three songs in the evenings.
    final elsewhere = LibraryStore.open(':memory:');
    addTearDown(elsewhere.close);
    elsewhere.changes.start(const DeviceIdentity(other));
    elsewhere.changes.record(ChangeKind.device, other, {'name': otherName});
    final elsewhereIds = elsewhere.upsertAll(
      elsewhere.ensureSource(TrackSource.vk, account: '1', name: 'VK'),
      [
        for (final (i, (artist, title)) in songs.indexed)
          NewTrack(
            sourceKey: '1_$i',
            artist: artist,
            title: title,
            album: 'Album $i',
            durationSec: 200 + i * 17,
            addedAt: 100 - i,
          ),
      ],
    );
    for (final (i, id) in elsewhereIds.take(3).indexed) {
      for (var day = 2; day <= 8; day += 2) {
        final play = elsewhere.beginPlay(
          id,
          start: PlayStart.chosen,
          shuffle: true,
          atMs: DateTime(2026, 12, day, 20 + i).millisecondsSinceEpoch,
        );
        elsewhere.updatePlay(
          play,
          listenedMs: 190 * 1000,
          ended: PlayEnd.finished,
        );
      }
    }
    store.applyReceived([
      for (final device in elsewhere.changes.summary().keys)
        ...elsewhere.changes.changesOf(device),
    ]);
    final devices = FakeDevices(store)
      ..rows = [
        DeviceRow(
          device: 'this',
          name: phone ? 'Redmi Note 14 Pro (Android)' : 'PC (Windows)',
          isThis: true,
        ),
        DeviceRow(device: other, name: otherName, isThis: false),
      ]
      ..names = {other: otherName};
    final collections = CollectionsController(store);
    final filters = SongFilters(
      store,
      readSetting: (key) => saved[key],
      writeSetting: (key, value) => saved[key] = value,
      clock: () => now,
    );
    collections.onPlaysChanged = filters.playsChanged;
    final library = LibraryController(
      store.loadAll(),
      collections: collections,
      filters: filters,
      albums: LibraryAlbums(store: store, apiOfSource: (_) => null),
    );
    final ratio = phone ? 2.625 : 1.0;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = Size(size.width * ratio, size.height * ratio);
    if (phone) {
      tester.view.padding = FakeViewPadding(
        top: 24 * ratio,
        bottom: 16 * ratio,
      );
    }
    addTearDown(tester.view.reset);
    final playback = PlaybackController(
      player: _ShotPlayer(),
      plays: collections,
    );
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: CoverScope(
          store: _SilentCovers(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(OwnColors.dark),
            home: LibraryScreen(
              library: library,
              playback: playback,
              collections: collections,
              settings: ShellSettings(
                read: (key) => saved[key],
                write: (key, value) => saved[key] = value,
              ),
              features: PlatformFeatures.of(
                phone ? AppPlatform.android : AppPlatform.windows,
              ),
              devices: devices,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await playback.playFrom(library.visible, 0);
    await tester.pump();
    library.showView(const LibraryView(ViewKind.stats));
    if (chooseOther) filters.setStatsDevice(other);
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(tester.takeException(), isNull, reason: name);
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage(
        pixelRatio: tester.view.devicePixelRatio,
      );
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(shotsDir).createSync(recursive: true);
      File(p.join(shotsDir, '$name.png'))
          .writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  testWidgets('PC', (tester) async {
    await shoot(
      tester,
      phone: false,
      size: const Size(1280, 800),
      name: 'stats-pc',
    );
  });

  testWidgets('PC, the other device chosen', (tester) async {
    await shoot(
      tester,
      phone: false,
      size: const Size(1280, 800),
      name: 'stats-pc-other',
      chooseOther: true,
    );
  });

  testWidgets('PC, small window', (tester) async {
    await shoot(
      tester,
      phone: false,
      size: const Size(760, 700),
      name: 'stats-pc-narrow',
    );
  });

  testWidgets('phone', (tester) async {
    await shoot(
      tester,
      phone: true,
      size: const Size(412, 915),
      name: 'stats-phone',
    );
  });
}
