// Plan 12 Stage B: the All / account pills of the song lists also choose
// what Artists, an artist's page, Playlists and For you show (user,
// 2026-11-28, D2: one choice everywhere it has a clear meaning). Stats, a
// year report and Lyrics stay every account's: a play has no account.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/artist_credit.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/ui/albums.dart';
import 'package:ownsemble/ui/artist_page.dart' show libraryPartText;
import 'package:ownsemble/ui/artists.dart';
import 'package:ownsemble/ui/for_you.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/outside_songs.dart';
import 'package:ownsemble/ui/playlists.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sources_scope.dart';
import 'package:ownsemble/ui/theme.dart';

import 'catalog_support.dart';
import 'playlists_test.dart' show PlaylistsVk;

const first = 1;
const second = 2;

const tank = ArtistCredit(vkId: '100', name: 'Дайте танк (!)');
const splin = ArtistCredit(vkId: '200', name: 'Сплин');
const kino = ArtistCredit(vkId: '300', name: 'Кино');

/// A VK song of account [source] with the other accounts' copies [alsoIn].
Track song(
  int id,
  String title,
  String artist, {
  int source = first,
  List<int> alsoIn = const [],
  String? album,
}) => Track(
  id: id,
  sourceId: source,
  source: TrackSource.vk,
  artist: artist,
  title: title,
  album: album,
  durationSec: 200,
  sourceKey: '${source}_$id',
  addedAt: 100 - id,
  copies: [
    for (final other in alsoIn)
      TrackCopy(sourceId: other, sourceKey: '${other}_$id'),
  ],
);

SourceInfo account(int id, String name) => SourceInfo(
  id: id,
  kind: TrackSource.vk,
  name: name,
  songCount: 3,
  goneCount: 0,
  account: '$id',
);

void main() {
  late List<Track> tracks;
  late Map<int, List<ArtistCredit>> credits;
  late LibraryController library;
  late LibraryArtists artists;
  late ValueNotifier<List<SourceInfo>> sources;

  setUp(() {
    tracks = [
      // Account 1: two tank songs on one album, one Kino song.
      song(1, 'Утро', 'Дайте танк (!)', album: 'Радио Пепел'),
      song(2, 'Вечер', 'Дайте танк (!)', album: 'Радио Пепел'),
      song(3, 'Звезда', 'Кино'),
      // Account 2: one Splin song, one tank song.
      song(4, 'Романс', 'Сплин', source: second),
      song(5, 'Ночь', 'Дайте танк (!)', source: second),
      // Both accounts: one Splin song.
      song(6, 'Выхода нет', 'Сплин', alsoIn: [second]),
    ];
    credits = {
      1: [tank],
      2: [tank],
      3: [kino],
      4: [splin],
      5: [tank],
      6: [splin],
    };
    library = LibraryController(tracks);
    sources = ValueNotifier([account(first, 'Анна'), account(second, 'Борис')]);
    library.watchSources(sources);
    artists = LibraryArtists(
      library: library,
      credits: () => credits,
      outside: OutsideSongs(libraryCopyOfSong: (_) => null),
      accounts: () => const [],
      apiOfSource: (_) => null,
    );
    library.artistSongsOf = artists.songsOf;
  });

  tearDown(() => artists.dispose());

  List<String> names(List<dynamic> shown) => [
    for (final artist in shown) '${artist.name} ${artist.songs.length}',
  ];

  group('Artists follow the choice', () {
    test('All: every account\'s artists and songs', () {
      expect(names(artists.shown('')), [
        'Дайте танк (!) 3',
        'Сплин 2',
        'Кино 1',
      ]);
      expect(artists.shownIndex.length, 3);
    });

    test('one account: only its artists, counted by its songs; a song both '
        'have counts in each', () {
      library.showSource(first);
      expect(names(artists.shown('')), [
        'Дайте танк (!) 2',
        'Кино 1',
        'Сплин 1',
      ]);
      library.showSource(second);
      expect(names(artists.shown('')), ['Сплин 2', 'Дайте танк (!) 1']);
      expect(artists.shownIndex.length, 2);
      library.showSource(null);
      expect(artists.shownIndex.length, 3);
    });

    test('an artist\'s page: that account\'s songs and albums', () {
      library.showSource(first);
      final tankOfFirst = artists.shownArtistOf('vk:100')!;
      expect([for (final s in tankOfFirst.songs) s.title], ['Утро', 'Вечер']);
      expect(tankOfFirst.albums.single.title, 'Радио Пепел');
      library.showSource(second);
      final tankOfSecond = artists.shownArtistOf('vk:100')!;
      expect([for (final s in tankOfSecond.songs) s.title], ['Ночь']);
      expect(tankOfSecond.albums, isEmpty);
      expect(artists.shownArtistOf('vk:300'), isNull, reason: 'no Kino');
      // Song links and Stats still know every artist.
      expect(artists.artistOf('vk:300'), isNotNull);
    });

    test('the page\'s line names the account chosen', () {
      library.showSource(second);
      expect(
        libraryPartText(artists.shownArtistOf('vk:300'), account: 'Борис'),
        'None of their songs in Борис',
      );
      expect(
        libraryPartText(artists.shownArtistOf('vk:100'), account: 'Борис'),
        '1 song in Борис',
      );
      expect(
        libraryPartText(artists.artistOf('vk:100')),
        '3 songs and 1 album in your library',
      );
    });

    test('the choice saved from an earlier run applies at once', () {
      final settings = <String, String?>{
        LibraryController.sourceSetting: '$second',
      };
      final again = LibraryController(
        tracks,
        readSetting: (key) => settings[key],
        writeSetting: (key, value) => settings[key] = value,
      )..watchSources(sources);
      final other = LibraryArtists(
        library: again,
        credits: () => credits,
        outside: OutsideSongs(libraryCopyOfSong: (_) => null),
        accounts: () => const [],
        apiOfSource: (_) => null,
      );
      addTearDown(other.dispose);
      expect(names(other.shown('')), ['Сплин 2', 'Дайте танк (!) 1']);
    });
  });

  group("a VK list is VK's under any choice", () {
    test('every song shows, also one the library has from the other '
        'account', () {
      library.vkLists = _OneList(library);
      library.showSource(second);
      library.openList(_OneList.ref);
      expect(library.view.kind, ViewKind.vkList);
      expect(
        [for (final t in library.visible) t.title],
        ['Утро', 'Чужая', 'Романс'],
      );
      expect(library.sourceFilter, second, reason: 'the choice stays');
    });

    test('going to a song played from a page keeps the choice', () {
      library.showSource(second);
      library.showView(const LibraryView(ViewKind.artists));
      library.notePlayedFrom(
        view: const LibraryView(ViewKind.artistSongs, artist: 'vk:100'),
      );
      library.goToSong(tracks[4]);
      expect(library.view.kind, ViewKind.artistSongs);
      expect(library.sourceFilter, second);
      expect([for (final t in library.visible) t.title], ['Ночь']);
    });
  });

  group('Playlists follow the choice', () {
    test('one account: only its part', () async {
      final vk = PlaylistsVk();
      final playlists = VkPlaylists(
        accounts: () => [account(first, 'Анна'), account(second, 'Борис')],
        apiOfSource: (_) => vk.call,
        outside: OutsideSongs(libraryCopyOfSong: (_) => null),
      );
      await playlists.refresh();
      expect(
        [for (final part in playlists.shownOf(null)) part.account.id],
        [first, second],
      );
      expect(
        [for (final part in playlists.shownOf(second)) part.account.id],
        [second],
      );
      expect(playlists.shownOf(3), isEmpty);
    });
  });

  group('the pills on pages', () {
    late PlaybackController playback;

    Future<void> pump(
      WidgetTester tester, {
      double width = 1200,
      double height = 900,
      bool playlistsLoggedIn = false,
    }) async {
      tester.view.physicalSize = Size(width, height);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      playback = PlaybackController(player: ShowingPlayer());
      final forYou = ForYou(
        accounts: () => const [],
        apiOfSource: (_) => null,
        libraryCopyOfSong: (_) => null,
      );
      addTearDown(forYou.dispose);
      final playlists = VkPlaylists(
        accounts: () => playlistsLoggedIn ? sources.value : const [],
        apiOfSource: (_) =>
            playlistsLoggedIn ? (method, params) async => null : null,
        outside: OutsideSongs(libraryCopyOfSong: (_) => null),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: SourcesScope(
            sources: sources,
            child: LibraryScreen(
              library: library,
              playback: playback,
              artists: artists,
              forYou: forYou,
              playlists: playlists,
              settings: ShellSettings.inMemory(),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    final pills = find.byKey(const ValueKey('source-filter'));

    Future<void> go(WidgetTester tester, LibraryView view) async {
      library.showView(view);
      await tester.pump();
      await tester.pump();
    }

    testWidgets('they show on Artists, an artist\'s page, Playlists and For '
        'you', (tester) async {
      await pump(tester);
      for (final view in const [
        LibraryView(ViewKind.artists),
        LibraryView(ViewKind.playlists),
        LibraryView(ViewKind.forYou),
      ]) {
        await go(tester, view);
        expect(pills, findsOneWidget, reason: view.kind.name);
      }
      library.openArtist('vk:100');
      await tester.pump();
      await tester.pump();
      expect(pills, findsOneWidget, reason: 'artist page');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a song another account keeps after its own copy was removed '
        'shows its row (live check 78a)', (tester) async {
      tracks.add(
        Track(
          id: 7,
          sourceId: first,
          source: TrackSource.vk,
          artist: 'Кино',
          title: 'Ушла',
          durationSec: 200,
          sourceKey: '1_7',
          ownRemoved: true,
          copies: const [TrackCopy(sourceId: second, sourceKey: '2_7')],
        ),
      );
      library = LibraryController(tracks)..watchSources(sources);
      await pump(tester);
      expect(find.text('Ушла'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Playlists in the live check\'s window: the heading fits; one '
        'account chosen offers New playlist on it only', (tester) async {
      await pump(tester, width: 1084, height: 720, playlistsLoggedIn: true);
      await go(tester, const LibraryView(ViewKind.playlists));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('playlists-new-$first')), findsOne);
      expect(find.byKey(const ValueKey('playlists-new-$second')), findsOne);
      await tester.tap(find.byKey(const ValueKey('source-filter-$second')));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('playlists-new-$first')), findsNothing);
      expect(find.byKey(const ValueKey('playlists-new-$second')), findsOne);
    });

    testWidgets('a narrow page has its pills on a row under the title, a '
        'wide one beside it (live check 78a)', (tester) async {
      await pump(tester, width: 1084, height: 720);
      await go(tester, const LibraryView(ViewKind.artists));
      final count = find.text('3 artists');
      expect(
        tester.getTopLeft(pills).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(count).dy),
        reason: 'below the title row',
      );
      expect(tester.takeException(), isNull);
      await pump(tester, width: 1600, height: 900);
      await go(tester, const LibraryView(ViewKind.artists));
      expect(
        tester.getTopLeft(pills).dy,
        lessThan(tester.getBottomLeft(find.text('3 artists')).dy),
        reason: 'beside the title',
      );
    });

    testWidgets('they never show on Lyrics', (tester) async {
      await pump(tester);
      await go(tester, const LibraryView(ViewKind.lyrics));
      expect(pills, findsNothing);
    });

    testWidgets('a pill on Artists keeps the place and shows that account\'s '
        'artists', (tester) async {
      await pump(tester);
      await go(tester, const LibraryView(ViewKind.artists));
      expect(find.text('3 artists'), findsOneWidget);
      // The pills are not hidden under the sort button (a 1200 px window
      // leaves the list about 580 px).
      await tester.tap(find.byKey(const ValueKey('source-filter-$second')));
      await tester.pump();
      await tester.pump();
      expect(library.view.kind, ViewKind.artists);
      expect(library.sourceFilter, second);
      expect(find.text('2 artists'), findsOneWidget);
      expect(find.byKey(const ValueKey('artist-vk:300')), findsNothing);
      expect(find.byKey(const ValueKey('artist-vk:200')), findsOneWidget);
    });

    testWidgets('an artist\'s page shows the chosen account\'s songs', (
      tester,
    ) async {
      await pump(tester);
      library.openArtist('vk:100');
      await tester.pump();
      await tester.pump();
      expect(find.text('3 songs and 1 album in your library'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('source-filter-$second')));
      await tester.pump();
      await tester.pump();
      expect(library.view.kind, ViewKind.artist);
      expect(find.text('1 song in Борис'), findsOneWidget);
      expect(find.text('Ночь'), findsWidgets);
      expect(find.text('Утро'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

/// A VK list of account 2 with a song the library has only from account 1
/// (Утро), one it lacks and one account 2 has (Романс).
class _OneList implements ListCatalog {
  _OneList(this.library);

  final LibraryController library;

  static const ref = AlbumRef(
    title: 'Discoveries',
    link: (sourceId: second, key: '2_99', accessKey: null),
  );

  Track _outside(int id, String title) => Track(
    id: -id,
    sourceId: second,
    source: TrackSource.vk,
    artist: 'X',
    title: title,
    durationSec: 200,
    sourceKey: '9_$id',
  );

  @override
  List<AlbumSong>? cached(AlbumRef list) => [
    (track: _outside(1, 'Утро'), vkTrackId: null),
    (track: _outside(2, 'Чужая'), vkTrackId: null),
    (track: _outside(4, 'Романс'), vkTrackId: null),
  ];

  @override
  Track? libraryCopyOf(AlbumSong song) => switch (song.track.title) {
    'Утро' => library.byId(1),
    'Романс' => library.byId(4),
    _ => null,
  };

  @override
  AlbumRef? albumOf(Track track) => null;

  @override
  List<int> libraryIds(AlbumRef album) => const [];

  @override
  Map<int, int> libraryIdsByVkTrackId(Iterable<int> vkTrackIds) => const {};

  @override
  bool canFetch(AlbumRef album) => false;

  @override
  Future<List<AlbumSong>> fetch(AlbumRef album) async => cached(album)!;
}
