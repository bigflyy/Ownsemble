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
// top tabs). The new layout renders every place dark and light, a few
// places with very long and very short names (*-long-*), and a few on the
// phone's side (*-side-*) (plan 17 C1).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/artist_index.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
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
import 'package:ownsemble/ui/sync_controller.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:ownsemble/ui/vk_accounts.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_login_window.dart';
import 'package:ownsemble/vk/vk_session.dart';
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
  _ShotPlayer({super.storage}) : super(muted: true, dataDir: '.');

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

/// The same list with very long and very short names (plan 17 C1): the
/// third song plays, so the mini player and the full player get a long one.
const _longSongs = [
  (
    'The Northern Lines Chamber Orchestra and the Kites Over Harbour Choir',
    'Somewhere Between the Lines and the Sea (Live at the Old Harbour Hall, '
        '2026 Remaster)',
  ),
  ('M', 'O'),
  (
    'Ada Reyes, Lena Hart, Tom Vale, Mira and The Fold',
    'Glass Harbour Under a Long and Slowly Fading Northern Sky '
        '(Extended Version)',
  ),
  ('Mira', 'Slow'),
  ('Northern Lines', 'Paper Boats'),
  (
    'Kites Over Harbour',
    'Supercalifragilisticexpialidociousandsomemorelettersthatneverbreak',
  ),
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

/// Whether the shot being made uses [_longSongs] (also a long Stack name).
var _long = false;

/// A session store that keeps sessions in memory, for the VK accounts page.
class _Sessions implements VkSessionVault {
  final saved = <String, SavedSession>{};

  @override
  List<SavedSession> load() => saved.values.toList();

  @override
  String save(String account, List<SessionCookie> cookies) {
    saved[account] = SavedSession(account, account, cookies);
    return account;
  }

  @override
  String adopt(SavedSession session, String account) => session.id;

  @override
  void remove(String id) => saved.remove(id);
}

/// A login window that never opens (the shots never log in).
class _NoWindow implements LoginWindow {
  @override
  set onClosed(void Function() listener) {}

  @override
  Future<void> open() async {}

  @override
  Future<List<SessionCookie>> cookies() async => const [];

  @override
  Future<void> close() async {}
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
    bool longNames = false,
  }) async {
    _long = longNames;
    final saved = <String, String?>{'ui.phone_layout': _style};
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    store.changes.start(const DeviceIdentity('this'));
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final ids = store.upsertAll(vk, [
      for (final (i, (artist, title))
          in (longNames ? _longSongs : _songs).indexed)
        NewTrack(
          sourceKey: '1_$i',
          artist: artist,
          title: title,
          album: longNames
              ? 'The Complete Harbour Hall Recordings, Volume ${i % 5} '
                    '(Deluxe Edition)'
              : 'Album ${i % 5}',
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
    // The cache and the accounts, so Settings shows its VK accounts and
    // Storage groups (no file is written: nothing is cached here).
    final playback = PlaybackController(
      player: _ShotPlayer(
        storage: AudioStorage(dataDir: '.', store: store),
      ),
      plays: collections,
    );
    final sync = SyncController(
      sources: store.sources(),
      runner: null,
      onLibraryChanged: (_) {},
    );
    final account = VkAccounts(
      vault: _Sessions()
        ..save('1', const [SessionCookie('remixsid', 'a', '.vk.ru')]),
      window: _NoWindow(),
      clientFor: VkClient.new,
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
                sync: sync,
                account: account,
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
    // Long enough for a tap's ripple to fade (it showed as a box behind
    // the tapped top tab at 0.5 s).
    for (var i = 0; i < 30; i++) {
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

  /// Types [text] into the open search box.
  Future<void> typeSearch(WidgetTester tester, String text) async {
    final box = find.descendant(
      of: find.byKey(const ValueKey('phone-search')),
      matching: find.byType(EditableText),
    );
    await tester.showKeyboard(box);
    await tester.enterText(box, text);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> openPlayer(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('mini-player')));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Sets whether the song plays (the full player's waves move only then).
  void setPlaying(WidgetTester tester, bool playing) =>
      tester
              .widget<LibraryScreen>(
                find.byType(LibraryScreen, skipOffstage: false),
              )
              .playback
              .player
              .playing
              .value =
          playing;

  /// Opens Settings, and in the new layout the group [group] if given.
  Future<void> openSettings(WidgetTester tester, [String? group]) async {
    if (!_material) await tapTab(tester, 'library');
    await tester.tap(find.byKey(const ValueKey('phone-settings')));
    await tester.pumpAndSettle();
    if (group == null) return;
    await tester.tap(find.byKey(ValueKey('settings-group-$group')));
    await tester.pumpAndSettle();
  }

  if (!_material) {
    // Classic: the same shots as in plan 17 A1.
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
          open: (tester, library) => openPlayer(tester),
        );
      });
    }

    testWidgets('full player while playing', (tester) async {
      await shoot(
        tester,
        name: 'player-playing-dark',
        open: (tester, library) async {
          await openPlayer(tester);
          setPlaying(tester, true);
        },
      );
      // Paused again, so the controller's save timer stops with the test.
      setPlaying(tester, false);
      await tester.pump();
    });

    final classic =
        <String, Future<void> Function(WidgetTester, LibraryController)>{
          'artists': (tester, library) async {
            await tapTab(tester, 'library');
            await view(library, ViewKind.artists);
          },
          'foryou': (tester, library) => tapTab(tester, 'forYou'),
          'search': (tester, library) async {
            await tapTab(tester, 'search');
            await typeSearch(tester, 'ada');
          },
          'history': (tester, library) => tapTab(tester, 'history'),
          'stats': (tester, library) async {
            await tapTab(tester, 'history');
            await view(library, ViewKind.stats);
          },
          'settings': (tester, library) => openSettings(tester),
        };
    for (final MapEntry(key: name, value: open) in classic.entries) {
      testWidgets(name, (tester) async {
        await shoot(
          tester,
          name: '$name-dark',
          recommendations: name == 'foryou',
          open: open,
        );
      });
    }
    return;
  }

  // The new layout (plan 17 C1): every place, dark and light.
  final places =
      <String, Future<void> Function(WidgetTester, LibraryController)>{
        'foryou': (tester, library) => tapTab(tester, 'forYou'),
        'library': (tester, library) => tapTab(tester, 'library'),
        'favorites': (tester, library) => tapTab(tester, 'favorites'),
        'artists': (tester, library) => tapTab(tester, 'artists'),
        'artist': (tester, library) async {
          // With long names: the artist of the song with no spaces.
          await tapTab(tester, 'artists');
          library.openArtist(
            'name:${artistNameKey(_long ? 'Kites Over Harbour' : 'Ada Reyes')}',
          );
        },
        'stacks': (tester, library) async {
          final collections = library.collections!;
          final stack = collections.createStack('Evening');
          collections.addToStack(stack, library.visible.first);
          await tapTab(tester, 'stacks');
        },
        'stack': (tester, library) async {
          await tapTab(tester, 'library');
          final collections = library.collections!;
          final stack = collections.createStack(
            _long
                ? 'Songs for a long evening drive along the northern coast '
                      'road'
                : 'Evening',
          );
          for (final track in library.visible.take(4)) {
            collections.addToStack(stack, track);
          }
          library.goTo(LibraryView(ViewKind.stack, stackId: stack));
        },
        'downloads': (tester, library) => tapTab(tester, 'downloads'),
        'album': (tester, library) async {
          await tapTab(tester, 'library');
          library.openAlbum(library.visible.first);
        },
        'menu': (tester, library) async {
          await tapTab(tester, 'library');
          await tester.tap(
            find.byKey(ValueKey('row-more-${library.visible[2].id}')),
          );
          await tester.pump(const Duration(milliseconds: 400));
        },
        'filter': (tester, library) async {
          await tapTab(tester, 'library');
          await tester.tap(find.byKey(const ValueKey('list-filter')));
          await tester.pump(const Duration(milliseconds: 400));
        },
        'search': (tester, library) async {
          await tapTab(tester, 'search');
          await typeSearch(tester, 'ada');
        },
        'player': (tester, library) => openPlayer(tester),
        'player-playing': (tester, library) async {
          await openPlayer(tester);
          setPlaying(tester, true);
        },
        'queue': (tester, library) async {
          await openPlayer(tester);
          await tester.tap(find.byKey(const ValueKey('full-up-next')));
          await tester.pump(const Duration(milliseconds: 400));
        },
        'lyrics': (tester, library) async {
          await tapTab(tester, 'library');
          library.toggleLyrics();
        },
        'history': (tester, library) => tapTab(tester, 'history'),
        'stats': (tester, library) async {
          await tapTab(tester, 'history');
          await view(library, ViewKind.stats);
        },
        'stats-top': (tester, library) async {
          await tapTab(tester, 'history');
          await view(library, ViewKind.stats);
          await tester.pump(const Duration(milliseconds: 300));
          library.openStatsTop();
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(find.byKey(const ValueKey('stats-tab-artists')));
          await tester.pump(const Duration(milliseconds: 300));
        },
        'year': (tester, library) async {
          await tapTab(tester, 'history');
          library.openYearReport(2026);
        },
        'settings': (tester, library) => openSettings(tester),
        'settings-devices': (tester, library) =>
            openSettings(tester, 'devices'),
        'settings-look': (tester, library) => openSettings(tester, 'look'),
        'settings-choice': (tester, library) async {
          await openSettings(tester, 'look');
          await tester.tap(
            find.byKey(
              const ValueKey('setting-choices-Listening in calendars'),
            ),
          );
          await tester.pumpAndSettle();
        },
        'settings-lyrics': (tester, library) => openSettings(tester, 'lyrics'),
        'settings-accounts': (tester, library) =>
            openSettings(tester, 'library'),
        'settings-storage': (tester, library) =>
            openSettings(tester, 'storage'),
      };

  /// Makes one shot of the place [place] and pauses again afterwards, so
  /// the playback's save timer stops with the test.
  Future<void> shootPlace(
    WidgetTester tester,
    String place,
    String name, {
    bool dark = true,
    Size size = size,
    bool longNames = false,
  }) async {
    await shoot(
      tester,
      name: name,
      dark: dark,
      size: size,
      longNames: longNames,
      recommendations: place == 'foryou',
      open: places[place]!,
    );
    setPlaying(tester, false);
    await tester.pump();
  }

  for (final place in places.keys) {
    for (final dark in [true, false]) {
      final theme = dark ? 'dark' : 'light';
      testWidgets('$place $theme', (tester) async {
        await shootPlace(tester, place, '$place-$theme', dark: dark);
      });
    }
  }

  // Very long and very short names where they show the most.
  for (final place in [
    'library',
    'album',
    'stack',
    'artist',
    'menu',
    'search',
    'player',
    'queue',
    'history',
    'stats',
  ]) {
    testWidgets('$place with long names', (tester) async {
      await shootPlace(tester, place, '$place-long-dark', longNames: true);
    });
  }

  // On the phone's side.
  for (final place in [
    'foryou',
    'library',
    'album',
    'search',
    'player',
    'queue',
    'lyrics',
    'history',
    'stats',
    'settings',
    'settings-look',
    'menu',
  ]) {
    testWidgets('$place on its side', (tester) async {
      await shootPlace(
        tester,
        place,
        '$place-side-dark',
        size: const Size(915, 412),
      );
    });
  }
  testWidgets('library on its side, light, long names', (tester) async {
    await shootPlace(
      tester,
      'library',
      'library-side-long-light',
      dark: false,
      size: const Size(915, 412),
      longNames: true,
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
