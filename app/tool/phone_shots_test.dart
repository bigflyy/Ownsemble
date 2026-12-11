// Renders the phone's places as they are today (plan 17 A1) to PNG files
// with the real fonts, so the phone design refresh starts from the app's
// real look: Library, Artists, For you, Search, History, Stats, Settings
// and the full player, dark and a few light. Made-up songs and plays, a
// song playing below. Covers are the app's letter tiles (no network here).
//
// Run from app/:
//   flutter test tool/phone_shots_test.dart \
//       --dart-define=OWNSEMBLE_SHOTS=<folder>
//       [--dart-define=OWNSEMBLE_PHONE_STYLE=material]
//
// OWNSEMBLE_PHONE_STYLE picks the phone's layout (plan 17): classic (the
// default, today's bottom tabs) or material (the new layout, its colors and
// top tabs; also a shot on its side).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/cover_store.dart';
import 'package:ownsemble/ui/albums.dart';
import 'package:ownsemble/ui/artists.dart';
import 'package:ownsemble/ui/catalog_search.dart';
import 'package:ownsemble/ui/for_you.dart';
import 'package:ownsemble/ui/sources_scope.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/outside_songs.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/song_filters.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:path/path.dart' as p;

import '../test/catalog_support.dart';
import '../test/devices_fake.dart';
import '../test/recs_support.dart';

const shotsDir = String.fromEnvironment(
  'OWNSEMBLE_SHOTS',
  defaultValue: 'build/shots-phone',
);

/// The phone layout shot: classic or material (plan 17).
const _style = String.fromEnvironment(
  'OWNSEMBLE_PHONE_STYLE',
  defaultValue: 'classic',
);
const _material = _style == 'material';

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
  Future<PlayTiming> play(Track track, {Duration? from}) async {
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

/// Made-up songs, enough to fill a phone screen.
const _songs = [
  ('Goo Goo Dolls', 'Iris'),
  ('Northern Lines', 'Morning Song'),
  ('Ada Reyes', 'Glass Harbour'),
  ('Mira', 'Slow'),
  ('Northern Lines', 'Paper Boats'),
  ('Ada Reyes', 'Lighthouse'),
  ('Tom Vale', 'Long Road Home'),
  ('Mira', 'Quiet Hours'),
  ('The Fold', 'Static Bloom (Extended Version)'),
  ('Lena Hart', 'Cold Water'),
  ('Tom Vale', 'Paper Moon'),
  ('Kites Over Harbour', 'Somewhere Between the Lines and the Sea'),
  ('Mira', 'Afterglow'),
  ('Ada Reyes', 'Saltwater'),
  ('The Fold', 'Neon Rain'),
  ('Lena Hart', 'Wildflower'),
];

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
        'materialicons-regular.otf',
      ),
    );
    if (File(icons).existsSync()) await loadFont('MaterialIcons', [icons]);
  });

  /// 10 December 2026, as in the mock-ups.
  final now = DateTime(2026, 12, 10, 14);
  const size = Size(412, 915);

  Future<void> shoot(
    WidgetTester tester, {
    required String name,
    required Future<void> Function(
      WidgetTester tester,
      LibraryController library,
    )
    open,
    bool dark = true,
    Size size = size,
    bool recommendations = false,
  }) async {
    final saved = <String, String?>{'ui.phone_layout': _style};
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    store.changes.start(const DeviceIdentity('this'));
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final ids = store.upsertAll(vk, [
      for (final (i, (artist, title)) in _songs.indexed)
        NewTrack(
          sourceKey: '1_$i',
          artist: artist,
          title: title,
          album: 'Album ${i % 5}',
          durationSec: 180 + i * 13,
          addedAt: 100 - i,
        ),
    ]);
    for (final (i, id) in ids.take(10).indexed) {
      for (var k = 0; k < 10 - i; k++) {
        final at = DateTime(2026, 12, 1 + k % 9, 8 + i);
        final play = store.beginPlay(
          id,
          start: PlayStart.chosen,
          shuffle: false,
          atMs: at.millisecondsSinceEpoch,
        );
        store.updatePlay(
          play,
          listenedMs: (170 + i * 10) * 1000,
          ended: PlayEnd.finished,
        );
      }
    }
    final devices = FakeDevices(store)
      ..rows = [
        DeviceRow(
          device: 'this',
          name: 'Redmi Note 14 Pro (Android)',
          isThis: true,
        ),
        DeviceRow(device: 'pc', name: 'PC (Windows)', isThis: false),
      ]
      ..names = {'pc': 'PC (Windows)'};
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
    const ratio = 2.625;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = Size(size.width * ratio, size.height * ratio);
    tester.view.padding = const FakeViewPadding(
      top: 24 * ratio,
      bottom: 16 * ratio,
    );
    addTearDown(tester.view.reset);
    final settings = ShellSettings(
      read: (key) => saved[key],
      write: (key, value) => saved[key] = value,
    );
    if (!dark) settings.toggleTheme();
    final playback = PlaybackController(
      player: _ShotPlayer(),
      plays: collections,
    );
    // For you from VK's recorded replies (test/fixtures), as its tests.
    final sources = ValueNotifier(store.sources());
    CatalogSearch? catalog;
    ForYou? forYou;
    if (recommendations) {
      final recs = RecsVk();
      final fakeVk = FakeVk(1);
      Future<Object?> call(String method, Map<String, String> params) =>
          method == 'audio.search' ||
              method.startsWith('audio.add') && method != 'audio.addDislike'
          ? fakeVk.call(method, params)
          : recs.call(method, params);
      final found = catalog = CatalogSearch(
        library: library,
        store: store,
        sources: sources,
        apiOfSource: (id) => id == vk ? call : null,
        onLibraryChanged: ({required severalAccounts}) {},
        onAdded: playback.adoptAdded,
      );
      addTearDown(found.dispose);
      forYou = ForYou(
        accounts: () => found.accounts,
        apiOfSource: (id) => id == vk ? call : null,
        libraryCopyOfSong: found.libraryCopyOfSong,
      );
      library.vkLists = forYou;
    }
    // Every song has the same timed lines from LRCLIB, kept as if asked
    // before; VK said none.
    final lyrics = LyricsController(
      load: (source, ref) => (
        lyrics: source == 'lrclib'
            ? Lyrics(
                source: 'lrclib',
                lines: [
                  for (var i = 0; i < 14; i++)
                    LyricLine(
                      'Line ${i + 1} of the song, sung slowly',
                      startMs: i * 4000,
                      endMs: i * 4000 + 3800,
                    ),
                ],
              )
            : null,
        md5: null,
        fetchedAtMs: now.millisecondsSinceEpoch,
        meta: null,
      ),
      save: (source, ref, lyrics, {md5, meta}) {},
      routeOf: (track) => (key: track.sourceKey!, accessKey: null, call: null),
      sources: [_KeptOnly()],
    );
    final artists = LibraryArtists(
      library: library,
      credits: store.songArtistCredits,
      outside: OutsideSongs(libraryCopyOfSong: (_) => null),
      accounts: () => const [],
      apiOfSource: (_) => null,
    );
    addTearDown(artists.dispose);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: CoverScope(
          store: _SilentCovers(),
          child: SourcesScope(
            sources: sources,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: _material
                  ? buildPhoneTheme(dark: dark)
                  : buildTheme(dark ? OwnColors.dark : OwnColors.light),
              home: LibraryScreen(
                library: library,
                playback: playback,
                collections: collections,
                settings: settings,
                features: PlatformFeatures.of(AppPlatform.android),
                devices: devices,
                lyrics: lyrics,
                artists: artists,
                catalog: catalog,
                forYou: forYou,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await playback.playFrom(library.visible, 2);
    lyrics.show(library.visible[2]);
    await tester.pump();
    await open(tester, library);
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

  Future<void> view(LibraryController library, ViewKind kind) async =>
      library.showView(LibraryView(kind));

  /// Opens Classic's bottom tab [tab]; in the new layout its top tab
  /// (Library's is Songs) or, for Search, the app bar's Search.
  Future<void> tapTab(WidgetTester tester, String tab) async {
    final key = !_material
        ? 'tab-$tab'
        : switch (tab) {
            'library' => 'chip-songs',
            'search' => 'phone-open-search',
            _ => 'chip-$tab',
          };
    // A top tab may be past the edge of its row.
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pump(const Duration(milliseconds: 300));
  }

  for (final dark in [true, false]) {
    final theme = dark ? 'dark' : 'light';
    testWidgets('library $theme', (tester) async {
      await shoot(
        tester,
        name: 'library-$theme',
        dark: dark,
        open: (tester, library) => tapTab(tester, 'library'),
      );
    });

    testWidgets('full player $theme', (tester) async {
      await shoot(
        tester,
        name: 'player-$theme',
        dark: dark,
        open: (tester, library) async {
          await tester.tap(find.byKey(const ValueKey('mini-player')));
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });
  }

  testWidgets('full player while playing: the wavy bar', (tester) async {
    await shoot(
      tester,
      name: 'player-playing-dark',
      open: (tester, library) async {
        await tester.tap(find.byKey(const ValueKey('mini-player')));
        await tester.pump(const Duration(milliseconds: 400));
        tester
                .widget<LibraryScreen>(find.byType(LibraryScreen))
                .playback
                .player
                .playing
                .value =
            true;
      },
    );
    // Paused again, so the controller's save timer stops with the test.
    tester
            .widget<LibraryScreen>(find.byType(LibraryScreen))
            .playback
            .player
            .playing
            .value =
        false;
    await tester.pump();
  });

  if (_material) {
    testWidgets('library on its side', (tester) async {
      await shoot(
        tester,
        name: 'library-side-dark',
        size: const Size(915, 412),
        open: (tester, library) => tapTab(tester, 'library'),
      );
    });

    testWidgets('song menu sheet', (tester) async {
      await shoot(
        tester,
        name: 'menu-dark',
        open: (tester, library) async {
          await tapTab(tester, 'library');
          await tester.tap(
            find.byKey(ValueKey('row-more-${library.visible[2].id}')),
          );
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });

    testWidgets('filter sheet', (tester) async {
      await shoot(
        tester,
        name: 'filter-dark',
        open: (tester, library) async {
          await tapTab(tester, 'library');
          await tester.tap(find.byKey(const ValueKey('list-filter')));
          await tester.pump(const Duration(milliseconds: 400));
        },
      );
    });

    testWidgets('a place opened from a tab', (tester) async {
      await shoot(
        tester,
        name: 'album-dark',
        open: (tester, library) async {
          await tapTab(tester, 'library');
          library.openAlbum(library.visible.first);
        },
      );
    });

    testWidgets('Lyrics, a year report and a Stack', (tester) async {
      await shoot(
        tester,
        name: 'lyrics-dark',
        open: (tester, library) async {
          await tapTab(tester, 'library');
          library.toggleLyrics();
        },
      );
      await shoot(
        tester,
        name: 'year-dark',
        open: (tester, library) async {
          await tapTab(tester, 'history');
          library.openYearReport(2026);
        },
      );
      await shoot(
        tester,
        name: 'stack-dark',
        open: (tester, library) async {
          await tapTab(tester, 'library');
          final collections = library.collections!;
          final stack = collections.createStack('Evening');
          for (final track in library.visible.take(4)) {
            collections.addToStack(stack, track);
          }
          library.goTo(LibraryView(ViewKind.stack, stackId: stack));
        },
      );
    });
  }

  testWidgets('artists', (tester) async {
    await shoot(
      tester,
      name: 'artists-dark',
      open: (tester, library) async {
        await tapTab(tester, 'library');
        await view(library, ViewKind.artists);
      },
    );
  });

  testWidgets('for you', (tester) async {
    await shoot(
      tester,
      name: 'foryou-dark',
      recommendations: true,
      open: (tester, library) => tapTab(tester, 'forYou'),
    );
  });

  testWidgets('search', (tester) async {
    await shoot(
      tester,
      name: 'search-dark',
      open: (tester, library) async {
        await tapTab(tester, 'search');
        final box = find.descendant(
          of: find.byKey(const ValueKey('phone-search')),
          matching: find.byType(EditableText),
        );
        await tester.showKeyboard(box);
        await tester.enterText(box, 'ada');
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('history', (tester) async {
    await shoot(
      tester,
      name: 'history-dark',
      open: (tester, library) => tapTab(tester, 'history'),
    );
  });

  testWidgets('stats', (tester) async {
    await shoot(
      tester,
      name: 'stats-dark',
      open: (tester, library) async {
        await tapTab(tester, 'history');
        await view(library, ViewKind.stats);
      },
    );
  });

  testWidgets('stats top lists', (tester) async {
    if (!_material) return;
    await shoot(
      tester,
      name: 'stats-top-dark',
      open: (tester, library) async {
        await tapTab(tester, 'history');
        await view(library, ViewKind.stats);
        await tester.pump(const Duration(milliseconds: 300));
        library.openStatsTop();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('stats-tab-artists')));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('settings', (tester) async {
    await shoot(
      tester,
      name: 'settings-dark',
      open: (tester, library) async {
        if (!_material) await tapTab(tester, 'library');
        await tester.tap(find.byKey(const ValueKey('phone-settings')));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );
  });

  testWidgets('settings look page', (tester) async {
    if (!_material) return;
    await shoot(
      tester,
      name: 'settings-look-dark',
      open: (tester, library) async {
        await tester.tap(find.byKey(const ValueKey('phone-settings')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('settings-group-look')));
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('settings choice dialog', (tester) async {
    if (!_material) return;
    await shoot(
      tester,
      name: 'settings-choice-dark',
      open: (tester, library) async {
        await tester.tap(find.byKey(const ValueKey('phone-settings')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('settings-group-look')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('setting-choices-Listening in calendars')),
        );
        await tester.pumpAndSettle();
      },
    );
  });
}

/// LRCLIB with nothing new to say: the shots use the lines kept before.
class _KeptOnly implements OutsideLyricsSource {
  @override
  String get id => 'lrclib';

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}
