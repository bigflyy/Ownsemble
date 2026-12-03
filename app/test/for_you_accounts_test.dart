// Plan 12 Stage C: For you for every account. Each account's page, lists,
// songs and VK Mix are asked through that account and cached apart; the
// pills choose one account's For you, or All: lists of one title as one
// card with both accounts' songs in turn, a song both got once with both
// accounts' dots, and one VK Mix that plays both accounts' mixes in turn
// (user, 2026-12-03: "4. Everything merged").

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/similar_seeds.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/ui/for_you.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sources_scope.dart';
import 'package:ownsemble/ui/theme.dart';

import 'catalog_support.dart' show ShowingPlayer;
import 'recs_support.dart';

SourceInfo _account(int id, String name) => SourceInfo(
  id: id,
  kind: TrackSource.vk,
  account: '$id',
  name: name,
  songCount: 10,
  goneCount: 0,
);

final anna = _account(3, 'Anna');
final boris = _account(4, 'Boris');

/// Account 2's music page: the first account's without "Daily mix 4", and
/// with "New releases" renamed, so each account has one list of its own.
Map<String, dynamic> _borisPage() {
  final page = recFixture('catalog_get_audio') as Map<String, dynamic>;
  final lists = (page['playlists'] as List).cast<Map<String, dynamic>>();
  lists.removeWhere((p) => p['type'] == 'generated' && p['id'] == -28);
  for (final p in lists) {
    if (p['type'] == 'generated' && p['id'] == -23) p['title'] = 'Свежее';
  }
  return page;
}

/// Account 2's songs of a list: the recorded ones, the first two the same
/// VK songs as account 1's, the rest other songs (another owner).
Map<String, dynamic> _borisSongs() {
  final reply =
      recFixture('audio_get_generated_playlist') as Map<String, dynamic>;
  final items = (reply['items'] as List).cast<Map<String, dynamic>>();
  for (final (i, item) in items.indexed) {
    if (i >= 2) item['owner_id'] = (item['owner_id'] as int) - 1000000;
  }
  return reply;
}

/// The VK key of the recorded list song [index] of account 1.
String _annaKey(int index) {
  final item =
      ((recFixture('audio_get_generated_playlist') as Map)['items']
              as List)[index]
          as Map;
  return '${item['owner_id']}_${item['id']}';
}

void main() {
  late Directory dir;
  late RecsVk annaVk;
  late RecsVk borisVk;
  int? chosen;
  var now = DateTime(2026, 12, 3, 12);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('for_you_accounts_test');
    annaVk = RecsVk();
    borisVk = RecsVk(
      overrides: {
        'catalog.getAudio': (_) => _borisPage(),
        'audio.get': (_) => _borisSongs(),
      },
    );
    chosen = null;
    now = DateTime(2026, 12, 3, 12);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  ForYou make({
    Track? Function(NewTrack)? copyOf,
    List<SimilarSeed> Function({required Set<String> skipTitles})? seedsOf,
    RecsVk? anna2,
    RecsVk? boris2,
  }) => ForYou(
    accounts: () => [anna, boris],
    chosenSource: () => chosen,
    apiOfSource: (id) => id == anna.id
        ? (anna2 ?? annaVk).call
        : id == boris.id
        ? (boris2 ?? borisVk).call
        : null,
    libraryCopyOfSong: copyOf ?? (_) => null,
    cacheDir: dir.path,
    seedsOf: seedsOf,
    now: () => now,
  );

  List<String> titles(ForYou forYou) => [
    for (final list in forYou.lists) list.title,
  ];

  test('each account is asked through its own account', () async {
    final forYou = make();
    await forYou.refresh();
    expect(annaVk.calls.where((c) => c.startsWith('catalog.getAudio')), [
      isNotEmpty,
    ]);
    expect(borisVk.calls.where((c) => c.startsWith('catalog.getAudio')), [
      isNotEmpty,
    ]);
    expect(annaVk.calls.where((c) => c.startsWith('audio.get ')), hasLength(7));
    expect(
      borisVk.calls.where((c) => c.startsWith('audio.get ')),
      hasLength(6),
    );
  });

  test('one account chosen: its own For you, as before', () async {
    final forYou = make();
    await forYou.refresh();
    chosen = boris.id;
    expect(forYou.shownAccounts, [boris]);
    expect(titles(forYou), hasLength(6));
    expect(titles(forYou), contains('Свежее'));
    expect(titles(forYou), isNot(contains('New releases')));
    final tracks = forYou.tracksOfRef(forYou.refOf(forYou.lists.first));
    expect(tracks, hasLength(12));
    expect(tracks.every((t) => t.sourceId == boris.id), isTrue);
    chosen = anna.id;
    expect(titles(forYou), hasLength(7));
    expect(titles(forYou), contains('New releases'));
  });

  test(
    'All: one card per title; a list one account has stays its own',
    () async {
      final forYou = make();
      await forYou.refresh();
      expect(forYou.shownAccounts, [anna, boris]);
      final shown = titles(forYou);
      expect(
        shown.toSet(),
        hasLength(shown.length),
        reason: 'one card a title',
      );
      expect(shown, containsAll(['For you', 'New releases', 'Свежее']));
      expect(shown, hasLength(8));
      final fresh = forYou.lists.firstWhere((l) => l.title == 'Свежее');
      final ref = forYou.refOf(fresh);
      expect(ref.link!.sourceId, boris.id);
      expect(
        forYou.tracksOfRef(ref).every((t) => t.sourceId == boris.id),
        isTrue,
      );
    },
  );

  test('All: a merged card has both accounts\' songs in turn, a song both '
      'got once with both dots', () async {
    final forYou = make();
    await forYou.refresh();
    final card = forYou.lists.firstWhere((l) => l.title == 'For you');
    final tracks = forYou.tracksOfRef(forYou.refOf(card));
    expect(tracks, hasLength(22), reason: '12 + 12, two of them shared');
    // 0: Anna's (Boris has it too), 1: Anna's (both), then in turn.
    expect(tracks[0].sourceKey, _annaKey(0));
    expect(tracks[0].copies.map((c) => c.sourceId), [boris.id]);
    expect(tracks[1].sourceKey, _annaKey(1));
    expect(tracks[1].copies.map((c) => c.sourceId), [boris.id]);
    expect(
      [for (final t in tracks.skip(2).take(4)) t.sourceId],
      [anna.id, boris.id, anna.id, boris.id],
    );
    expect(tracks.skip(2).every((t) => t.copies.isEmpty), isTrue);
    expect(forYou.songsOf(card.key), hasLength(22));
    expect(card.count, greaterThan(0));
  });

  test('All: songs that are one library row are one song', () async {
    // The library merged Anna's song 5 and Boris's song 5 into one row.
    final row = Track(
      id: 77,
      sourceId: anna.id,
      source: TrackSource.vk,
      artist: 'a',
      title: 'b',
      durationSec: 200,
      copies: [TrackCopy(sourceId: boris.id, sourceKey: 'x')],
    );
    final annaFifth = _annaKey(5);
    final forYou = make(
      copyOf: (song) {
        final parts = song.sourceKey.split('_');
        final owner = int.parse(parts.first);
        final own = '${owner < -1000000 ? owner + 1000000 : owner}_${parts[1]}';
        return own == annaFifth ? row : null;
      },
    );
    await forYou.refresh();
    final card = forYou.lists.firstWhere((l) => l.title == 'For you');
    final tracks = forYou.tracksOfRef(forYou.refOf(card));
    expect(tracks, hasLength(21));
    final fifth = tracks.where((t) => t.sourceKey == annaFifth).single;
    expect(fifth.copies.map((c) => c.sourceId), [boris.id]);
  });

  test('both accounts come back from the cache file', () async {
    await make().refresh();
    final text = File('${dir.path}/for-you.json').readAsStringSync();
    expect(text, isNot(contains('.mp3')));
    now = now.add(const Duration(minutes: 5));
    final anna2 = RecsVk();
    final boris2 = RecsVk();
    final next = make(anna2: anna2, boris2: boris2)..open();
    expect(next.hasLists, isTrue);
    expect(titles(next), hasLength(8));
    chosen = boris.id;
    expect(titles(next), contains('Свежее'));
    await Future<void>.microtask(() {});
    expect(anna2.calls, isEmpty);
    expect(boris2.calls, isEmpty);
  });

  test('a stale account is asked again; a fresh one is not', () async {
    chosen = anna.id;
    await make().refresh();
    now = now.add(const Duration(minutes: 5));
    chosen = null;
    final anna2 = RecsVk();
    final next = make(anna2: anna2)..open();
    await Future<void>.microtask(() {});
    expect(next.refreshing, isTrue, reason: 'Boris was never asked');
    while (next.refreshing) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(anna2.calls, isEmpty, reason: 'Anna is fresh');
    expect(titles(next), hasLength(8));
  });

  test('All: a song both got plays through the account VK gives a file to '
      '(review 2)', () async {
    // VK gives Anna no file for the first song of her lists; Boris has it.
    annaVk = RecsVk(
      overrides: {
        'audio.get': (_) {
          final reply = recFixture(
            'audio_get_generated_playlist',
          ) as Map<String, dynamic>;
          final item = (reply['items'] as List).first as Map<String, dynamic>;
          item['url'] = '';
          item['content_restricted'] = 2;
          return reply;
        },
      },
    );
    final forYou = make();
    await forYou.refresh();
    final card = forYou.lists.firstWhere((l) => l.title == 'For you');
    final first = forYou.tracksOfRef(forYou.refOf(card)).first;
    expect(first.sourceKey, _annaKey(0));
    expect(first.sourceId, boris.id);
    expect(forYou.restrictionOf(first.id), isNull);
    expect(first.copies.map((c) => c.sourceId), [anna.id]);
  });

  test('an own shelf of the old one-account file keeps its songs under the '
      'account it was asked through (review 5)', () async {
    final single = ForYou(
      accounts: () => [anna],
      apiOfSource: (_) => annaVk.call,
      libraryCopyOfSong: (_) => null,
    );
    await single.refresh();
    final list = single.lists.first;
    final songs = [for (final s in single.songsOf(list.key)) recSongToJson(s)];
    File('${dir.path}/for-you.json').writeAsStringSync(
      jsonEncode({
        'version': songCacheVersion,
        'sourceId': anna.id,
        'savedAtMs': now.millisecondsSinceEpoch,
        'page': {
          'lists': [list.toJson()],
          'similar': [],
          'hasMix': true,
        },
        'songs': {list.key: songs, 'similar:7_8': songs},
        'own': {
          'shelves': [
            {
              'kind': 'mostHeard',
              'seedId': 11,
              'title': 'Similar to b',
              'artist': 'a',
              'sourceId': boris.id,
              'key': 'similar:7_8',
            },
          ],
          'seeds': 'mostHeard:11',
          'atMs': now.millisecondsSinceEpoch,
        },
      }),
    );
    chosen = boris.id;
    final next = make()..open();
    expect(next.ownShelves, hasLength(1));
    expect(next.tracksOfRef(next.ownShelves.single.ref), hasLength(12));
  });

  test('the cache file of one account from before is read as its', () async {
    final single = ForYou(
      accounts: () => [anna],
      apiOfSource: (_) => annaVk.call,
      libraryCopyOfSong: (_) => null,
    );
    await single.refresh();
    final list = single.lists.first;
    File('${dir.path}/for-you.json').writeAsStringSync(
      jsonEncode({
        'version': songCacheVersion,
        'sourceId': anna.id,
        'savedAtMs': now.millisecondsSinceEpoch,
        'page': {
          'lists': [list.toJson()],
          'similar': [],
          'hasMix': true,
        },
        'songs': {
          list.key: [
            for (final s in single.songsOf(list.key)) recSongToJson(s),
          ],
        },
      }),
    );
    chosen = anna.id;
    final next = make()..open();
    expect(titles(next), ['For you']);
    expect(next.tracksOfRef(next.refOf(next.lists.first)), hasLength(12));
    expect(next.hasMix, isTrue);
  });

  group('VK Mix', () {
    RecsVk mixVk(int owner, List<int> ids) => RecsVk(
      overrides: {
        'audio.getStreamMixAudios': (_) => [
          for (final id in ids) recSong(owner, id, title: 'Песня $owner $id'),
        ],
      },
    );

    test('All: both accounts\' mixes in turn, a song both gave once', () async {
      final forYou = ForYou(
        accounts: () => [anna, boris],
        chosenSource: () => chosen,
        apiOfSource: (id) =>
            id == anna.id ? mixVk(5, [1, 2]).call : mixVk(5, [9, 2]).call,
        libraryCopyOfSong: (_) => null,
      );
      final first = await forYou.moreMix();
      expect([for (final t in first) t.sourceKey], ['5_1', '5_9', '5_2']);
      expect([for (final t in first) t.sourceId], [anna.id, boris.id, anna.id]);
      expect(first.last.copies.map((c) => c.sourceId), [boris.id]);
      expect(forYou.isMixList(first), isTrue);
      expect(forYou.mixRef.link!.key, startsWith('all:'));
      expect(forYou.cached(forYou.mixRef), hasLength(3));
      expect(forYou.mixTracks, hasLength(3));
    });

    test('All with one account\'s mix only: the All mix still has its songs '
        '(review 1)', () async {
      final annaMix = mixVk(5, [1, 2]);
      final forYou = ForYou(
        accounts: () => [anna, boris],
        chosenSource: () => chosen,
        // Boris's client is not ready: only Anna is asked.
        apiOfSource: (id) => id == anna.id ? annaMix.call : null,
        libraryCopyOfSong: (_) => null,
      );
      final first = await forYou.moreMix();
      expect(first, hasLength(2));
      expect(forYou.mixTracks, hasLength(2));
      expect(forYou.mixSongs, hasLength(2));
      expect(forYou.cached(forYou.mixRef), hasLength(2));
    });

    test('one account chosen: only its mix', () async {
      chosen = boris.id;
      final borisMix = mixVk(6, [1]);
      final annaMix = mixVk(5, [1]);
      final forYou = ForYou(
        accounts: () => [anna, boris],
        chosenSource: () => chosen,
        apiOfSource: (id) => id == anna.id ? annaMix.call : borisMix.call,
        libraryCopyOfSong: (_) => null,
      );
      final first = await forYou.moreMix();
      expect([for (final t in first) t.sourceKey], ['6_1']);
      expect(annaMix.calls, isEmpty);
      expect(forYou.mixRef.link!.sourceId, boris.id);
    });
  });

  test('own "Similar to" shelves: one account chosen shows those asked '
      'through it', () async {
    Track own(int id, int source) => Track(
      id: id,
      sourceId: source,
      source: TrackSource.vk,
      artist: 'Кино',
      title: 'Песня $id',
      durationSec: 200,
      sourceKey: '5_$id',
    );
    final forYou = make(
      seedsOf: ({required skipTitles}) => [
        (kind: SimilarSeedKind.mostHeard, track: own(10, anna.id)),
        (kind: SimilarSeedKind.rediscover, track: own(11, boris.id)),
      ],
    );
    await forYou.refresh();
    await forYou.refreshOwnShelves();
    expect(forYou.ownShelves, hasLength(2));
    chosen = boris.id;
    expect([for (final s in forYou.ownShelves) s.seedId], [11]);
    expect(forYou.tracksOfRef(forYou.ownShelves.single.ref), isNotEmpty);
  });

  testWidgets("the page: All shows one card per title with both accounts' "
      "songs; a pill shows that account's For you", (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = LibraryController(const []);
    final sources = ValueNotifier([anna, boris]);
    library.watchSources(sources);
    final forYou = ForYou(
      accounts: () => [anna, boris],
      chosenSource: () => library.sourceFilter,
      apiOfSource: (id) => id == anna.id ? annaVk.call : borisVk.call,
      libraryCopyOfSong: (_) => null,
    );
    addTearDown(forYou.dispose);
    library.vkLists = forYou;
    await tester.runAsync(forYou.refresh);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: SourcesScope(
          sources: sources,
          child: LibraryScreen(
            library: library,
            playback: PlaybackController(player: ShowingPlayer()),
            forYou: forYou,
            settings: ShellSettings.inMemory(),
          ),
        ),
      ),
    );
    library.showView(const LibraryView(ViewKind.forYou));
    await tester.pump();
    await tester.pump();
    expect(find.text('For you'), findsWidgets);
    // For you, Discoveries and Daily mix 1-3 each merge two lists.
    expect(find.text('22 songs'), findsNWidgets(5), reason: 'merged cards');
    expect(find.text('New releases'), findsOneWidget);
    expect(find.text('Свежее'), findsOneWidget);
    expect(find.textContaining('Anna and Boris'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('source-filter-${boris.id}')));
    await tester.pump();
    await tester.pump();
    expect(find.text('New releases'), findsNothing);
    expect(find.text('Свежее'), findsOneWidget);
    expect(find.text('22 songs'), findsNothing);
    expect(find.textContaining('for Boris,'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // The user's chosen mock-up (option 4) marked whose each card is; the
  // first build left the dots out (user, 2026-12-03: "you decided to drop
  // the color circle ... in For you section?").
  testWidgets("the page: under All each card, VK Mix and Similar row shows "
      "its accounts' dots; one account chosen shows none", (tester) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final library = LibraryController(const []);
    final sources = ValueNotifier([anna, boris]);
    library.watchSources(sources);
    final forYou = ForYou(
      accounts: () => [anna, boris],
      chosenSource: () => library.sourceFilter,
      apiOfSource: (id) => id == anna.id ? annaVk.call : borisVk.call,
      libraryCopyOfSong: (_) => null,
    );
    addTearDown(forYou.dispose);
    library.vkLists = forYou;
    await tester.runAsync(forYou.refresh);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: SourcesScope(
          sources: sources,
          child: LibraryScreen(
            library: library,
            playback: PlaybackController(player: ShowingPlayer()),
            forYou: forYou,
            settings: ShellSettings.inMemory(),
          ),
        ),
      ),
    );
    library.showView(const LibraryView(ViewKind.forYou));
    await tester.pump();
    await tester.pump();

    /// The account ids of the dots inside the widget keyed [key].
    List<int> dotsOf(String key) => [
      for (final element
          in find
              .descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byWidgetPredicate(
                  (w) =>
                      w.key is ValueKey<String> &&
                      (w.key as ValueKey<String>).value.startsWith(
                        'account-dot-',
                      ),
                ),
              )
              .evaluate())
        int.parse(
          (element.widget.key as ValueKey<String>).value.substring(
            'account-dot-'.length,
          ),
        ),
    ];

    expect(dotsOf('list-accounts-For you'), [anna.id, boris.id]);
    expect(dotsOf('list-accounts-New releases'), [anna.id]);
    expect(dotsOf('list-accounts-Свежее'), [boris.id]);
    expect(dotsOf('vk-mix-accounts'), [anna.id, boris.id]);
    expect(find.text('Both accounts, in turn'), findsOneWidget);
    // The fixture's one "Similar to" shelf: both accounts got the same
    // songs, so each row has both dots.
    final shelfDots = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('shelf-accounts-'),
    );
    expect(shelfDots, findsNWidgets(3));
    expect(
      dotsOf((tester.widget(shelfDots.first).key as ValueKey<String>).value),
      [anna.id, boris.id],
    );

    await tester.tap(find.byKey(ValueKey('source-filter-${boris.id}')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('list-accounts-Свежее')), findsNothing);
    expect(find.byKey(const ValueKey('vk-mix-accounts')), findsNothing);
    expect(shelfDots, findsNothing);
    expect(find.text('Both accounts, in turn'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('a chosen account that is not logged in has no For you', () {
    chosen = 99;
    final forYou = make();
    expect(forYou.shownAccounts, isEmpty);
    expect(forYou.account, isNull);
  });
}
