/// The For you place's data (plan 07, C2; every account since plan 12): what
/// VK recommends to each VK account, kept in a cache file so the place opens
/// at once, and asked again in the background when the place opens and an
/// account's lists are older than [ForYou.staleAfter].
///
/// VK rewrites its lists in place and says when (update_time, A3): a
/// refresh reads the music page (one call, 2-3 s) and then only the lists
/// whose time moved, all at once. A list VK did not answer for keeps the
/// songs it had. The cache file holds the songs as the library stores them
/// (names, lengths, keys, cover links), never a stream link.
///
/// Its lists open as an ordinary song list in the library screen
/// ([ListCatalog]: VK's lists, "Similar to" songs and VK Mix): the library's
/// own song in place of each recommended song it has, + on the others.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../library/artist_credit.dart';
import '../library/library_store.dart';
import '../library/similar_seeds.dart';
import '../library/track.dart';
import '../vk/vk_client.dart';
import '../vk/vk_recommendations.dart';
import '../vk/vk_sync.dart' show describeSyncError;
import 'albums.dart';
import 'outside_songs.dart';

/// Keys of the lists that are not one of VK's own lists.
const forYouMixKey = 'mix';
const _similarKeyPrefix = 'similar:';

/// One of Ownsemble's own "Similar to" shelves (plan 07, Stage E): what VK
/// finds similar to a song picked from the user's own listening.
class OwnSimilarShelf {
  const OwnSimilarShelf({
    required this.kind,
    required this.seedId,
    required this.ref,
  });

  /// Why the song was picked.
  final SimilarSeedKind kind;

  /// The picked song's library row.
  final int seedId;

  /// The shelf as a place ("Similar to <title>"); its songs are
  /// [ForYou.songsOf] the link's key.
  final AlbumRef ref;

  /// What the shelf says under its title.
  String get note => switch (kind) {
    SimilarSeedKind.mostHeard ||
    SimilarSeedKind.alsoHeard => 'You play it a lot lately',
    SimilarSeedKind.rediscover => 'One of your favorites, not heard in a while',
  };

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'seedId': seedId,
    'title': ref.title,
    'artist': ref.artist,
    'sourceId': ref.link?.sourceId,
    'key': ref.link?.key,
  };

  static OwnSimilarShelf fromJson(Map<String, dynamic> json) => OwnSimilarShelf(
    kind: SimilarSeedKind.values.byName(json['kind'] as String),
    seedId: json['seedId'] as int,
    ref: AlbumRef(
      title: json['title'] as String,
      artist: json['artist'] as String?,
      link: (
        sourceId: json['sourceId'] as int,
        key: json['key'] as String,
        accessKey: null,
      ),
    ),
  );
}

/// How long Ownsemble's own "Similar to" shelves stay before VK is asked
/// again for the same songs.
const ownShelvesStayFor = Duration(days: 1);

/// One VK account's recommendations: its music page, the songs of its
/// lists and of its VK Mix and "Similar to" places, and how the last ask of
/// VK went.
class _AccountRecs {
  VkMusicPage? page;
  final songs = <String, List<VkRecSong>>{};

  /// When [page] came from VK; null before the first answer.
  DateTime? fetchedAt;
  Object? error;
  bool refreshing = false;
  Future<void>? running;
  bool mixAsking = false;
}

/// One song of a For you list as it is shown: the account it streams
/// through, and the other accounts whose list has the same song (a song
/// both accounts got shows once, with both accounts' dots).
class _Entry {
  _Entry(this.song, this.sourceId);

  /// The song as the account it streams through has it: one VK gives a
  /// file to, when one account has none (review 2).
  VkRecSong song;
  int sourceId;
  final copies = <({int sourceId, VkRecSong song})>[];
}

/// One list as All shows it: the lists of one title of each account.
class _MergedList {
  _MergedList(this.key);

  final String key;
  final parts = <({int sourceId, VkRecList list})>[];
}

/// Keys of the places For you makes for All from several accounts' places.
const _allKeyPrefix = 'all:';
const _allMixKey = '${_allKeyPrefix}mix';
const _allListPrefix = '${_allKeyPrefix}list:';
const _allSimilarPrefix = '${_allKeyPrefix}similar:';

/// The For you place's lists and songs of every logged-in VK account (plan
/// 12, Stage C): VK recommends to each account its own, asked through that
/// account and kept apart. The All / account pills of the song lists
/// ([chosenSource]) choose what shows: one account's For you, or with All
/// every account's together: lists of one title as one card with each
/// account's songs in turn, a song several accounts got once (the same VK
/// song, or the same library row: the library's merge rules), and one VK
/// Mix that plays every account's mix in turn (user, 2026-12-03).
class ForYou extends ChangeNotifier implements ListCatalog {
  ForYou({
    required this.accounts,
    required this.apiOfSource,
    required this.libraryCopyOfSong,
    this.chosenSource,
    OutsideSongs? outside,
    this.cacheDir,
    this.staleAfter = const Duration(minutes: 10),
    this.seedsOf,
    this.log,
    DateTime Function()? now,
  }) : outside = outside ?? OutsideSongs(libraryCopyOfSong: libraryCopyOfSong),
       _now = now ?? DateTime.now;

  /// The VK accounts that are logged in, in the sources' order.
  final List<SourceInfo> Function() accounts;
  final VkApiCall? Function(int sourceId) apiOfSource;

  /// The account the song lists' pills chose
  /// (LibraryController.sourceFilter); null, or no such function, for All.
  final int? Function()? chosenSource;

  /// The library's song that a VK song is ([ListCatalog.libraryCopyOf]).
  final Track? Function(NewTrack song) libraryCopyOfSong;

  /// The songs of VK's lists the library lacks, shared with the playlists
  /// (plan 08): one id per song in both.
  final OutsideSongs outside;

  /// Where the cache file and the dislike record are kept; null keeps
  /// nothing (tests).
  final String? cacheDir;
  final Duration staleAfter;

  /// The songs to show own "Similar to" shelves for (Stage E), picked from
  /// the library's History and Favorites, leaving out songs whose title is
  /// in `skipTitles` (VK's own shelves, lower case); null shows none.
  final List<SimilarSeed> Function({required Set<String> skipTitles})? seedsOf;

  /// One line to perf.log: times and counts only.
  final void Function(String line)? log;
  final DateTime Function() _now;

  final _recs = <int, _AccountRecs>{};
  bool _loadedCache = false;
  bool _disposed = false;
  var _own = const <OwnSimilarShelf>[];

  /// VK Mix as All plays it: every account's mix songs in turn.
  final _allMix = <_Entry>[];

  /// What All shows of a merged place, until anything changes, and for
  /// which accounts.
  final _merged = <String, List<_Entry>>{};
  String? _mergedScope;

  /// The seeds the own shelves were asked for ("kind:id,..."), and when.
  String? _ownSeeds;
  DateTime? _ownAt;
  Future<void>? _ownRunning;

  _AccountRecs _recsOf(int sourceId) =>
      _recs.putIfAbsent(sourceId, _AccountRecs.new);

  /// The accounts whose recommendations show: the one the pills chose, or
  /// every logged-in one for All. Empty when the chosen account is not
  /// logged in (or no VK account is).
  List<SourceInfo> get shownAccounts {
    final all = accounts();
    final chosen = chosenSource?.call();
    if (chosen == null) return all;
    return [
      for (final account in all)
        if (account.id == chosen) account,
    ];
  }

  /// The first account shown; null with none.
  SourceInfo? get account => shownAccounts.firstOrNull;

  /// The records of [shownAccounts] that VK answered once.
  List<(SourceInfo, _AccountRecs)> get _shownRecs => [
    for (final account in shownAccounts)
      if (_recs[account.id] case final recs?) (account, recs),
  ];

  /// VK's own lists, in the page's order (empty before the first answer).
  /// With several accounts: one per title, the first account's order
  /// first, then the lists only a later account has.
  List<VkRecList> get lists {
    _loadCache();
    final shown = shownAccounts;
    if (shown.length == 1) {
      return _recs[shown.single.id]?.page?.lists ?? const [];
    }
    return [for (final merged in _mergedLists()) _listOfMerged(merged)];
  }

  /// The "Similar to" shelves; with several accounts, one per title.
  List<VkSongShelf> get similar {
    _loadCache();
    final shown = shownAccounts;
    if (shown.length == 1) {
      return _recs[shown.single.id]?.page?.similar ?? const [];
    }
    final byTitle = <String, List<(int, VkSongShelf)>>{};
    for (final (account, recs) in _shownRecs) {
      for (final shelf in recs.page?.similar ?? const <VkSongShelf>[]) {
        (byTitle[shelf.title] ??= []).add((account.id, shelf));
      }
    }
    return [
      for (final MapEntry(key: title, value: parts) in byTitle.entries)
        if (parts.length == 1)
          parts.single.$2
        else
          VkSongShelf(
            title: title,
            songs: [
              for (final entry in _entriesOf('$_allSimilarPrefix$title'))
                entry.song,
            ],
          ),
    ];
  }

  /// Ownsemble's own "Similar to" shelves, after VK's (Stage E): those
  /// asked through an account shown.
  List<OwnSimilarShelf> get ownShelves {
    _loadCache();
    final ids = {for (final account in shownAccounts) account.id};
    return [
      for (final shelf in _own)
        if (ids.contains(shelf.ref.link?.sourceId)) shelf,
    ];
  }

  bool get hasMix => _shownRecs.any((shown) => shown.$2.page?.hasMix ?? false);

  /// The accounts whose list the card of [list] is, for its dots: both
  /// accounts of a merged card, the one account of a list only it has.
  /// Empty when one account shows: its dot would say nothing (plan 12 A1,
  /// option 4 marked each card under All).
  List<int> accountsOfList(VkRecList list) {
    if (shownAccounts.length < 2) return const [];
    if (list.key.startsWith(_allListPrefix)) {
      return [
        for (final merged in _mergedLists())
          if (merged.key == list.key)
            for (final part in merged.parts) part.sourceId,
      ];
    }
    final source = _sourceOfList(list);
    return source == null ? const [] : [source];
  }

  /// The accounts whose VK Mix the All mix plays in turn, for its dots;
  /// empty when one account shows.
  List<int> get mixAccounts => shownAccounts.length < 2
      ? const []
      : [
          for (final (account, recs) in _shownRecs)
            if (recs.page?.hasMix ?? false) account.id,
        ];

  /// Whether several accounts' For you shows (All), so songs and cards
  /// carry their accounts' dots.
  bool get showsSeveral => shownAccounts.length > 1;

  /// When the lists shown came from VK, the oldest account's; null before
  /// the first answer.
  DateTime? get fetchedAt {
    DateTime? oldest;
    for (final (_, recs) in _shownRecs) {
      final at = recs.fetchedAt;
      if (at != null && (oldest == null || at.isBefore(oldest))) oldest = at;
    }
    return oldest;
  }

  /// Whether VK is being asked now for an account shown.
  bool get refreshing => _shownRecs.any((shown) => shown.$2.refreshing);

  /// Why the last refresh of an account shown failed, in words for the
  /// banner; null when none did. Never holds a link.
  String? get error {
    for (final (_, recs) in _shownRecs) {
      if (recs.error case final error?) return describeSyncError(error);
    }
    return null;
  }

  /// Whether anything can show: VK answered once for an account shown (now
  /// or in an earlier run).
  bool get hasLists {
    _loadCache();
    return _shownRecs.any((shown) => shown.$2.page != null);
  }

  /// The songs of the VK list [key] as they are at hand: a merged place's
  /// as All shows them, else the list of the first account shown that has
  /// it.
  List<VkRecSong> songsOf(String key) {
    _loadCache();
    if (key.startsWith(_allKeyPrefix)) {
      return [for (final entry in _entriesOf(key)) entry.song];
    }
    final source = _sourceOfKey(key);
    return source == null
        ? const []
        : _recs[source]?.songs[key] ?? const <VkRecSong>[];
  }

  /// The account shown whose page has the list [list] itself: two accounts
  /// may see one VK list key.
  int? _sourceOfList(VkRecList list) {
    for (final (account, recs) in _shownRecs) {
      if (recs.page?.lists.any((own) => identical(own, list)) ?? false) {
        return account.id;
      }
    }
    return null;
  }

  /// The account shown whose page or places have the key [key].
  int? _sourceOfKey(String key) {
    for (final (account, recs) in _shownRecs) {
      if (recs.songs.containsKey(key) ||
          (recs.page?.lists.any((list) => list.key == key) ?? false)) {
        return account.id;
      }
    }
    return null;
  }

  // ---- Opening and refreshing ----

  /// The place opened: the cached lists at once, then VK in the background
  /// for each account shown whose lists are older than [staleAfter].
  void open() {
    _loadCache();
    final stale = [
      for (final account in shownAccounts)
        if (_isStale(account.id)) account,
    ];
    // Started after the caller's build: refresh tells its listeners. The
    // own shelves wait for stale pages, so they leave out the songs of VK's
    // own shelves.
    if (stale.isNotEmpty || seedsOf != null) {
      scheduleMicrotask(
        () => unawaited(() async {
          if (stale.isNotEmpty) {
            await Future.wait([
              for (final account in stale) _refreshOf(account),
            ]);
          }
          if (seedsOf != null) await refreshOwnShelves();
        }()),
      );
    }
  }

  bool _isStale(int sourceId) {
    final fetched = _recs[sourceId]?.fetchedAt;
    return fetched == null || _now().difference(fetched) > staleAfter;
  }

  /// Asks VK for the own "Similar to" shelves (Stage E) when their seeds
  /// changed or the shelves are older than [ownShelvesStayFor]; else keeps
  /// them. All seeds at once, each through its song's account; a seed VK
  /// knows nothing similar for has no shelf.
  Future<void> refreshOwnShelves() =>
      _ownRunning ??= _refreshOwn().whenComplete(() => _ownRunning = null);

  Future<void> _refreshOwn() async {
    final seedsOf = this.seedsOf;
    if (seedsOf == null || accounts().isEmpty) return;
    _loadCache();
    final seeds = seedsOf(
      skipTitles: {
        for (final recs in _recs.values)
          for (final shelf in recs.page?.similar ?? const <VkSongShelf>[])
            if (shelf.title.startsWith('Similar to '))
              shelf.title.substring('Similar to '.length).trim().toLowerCase(),
      },
    );
    final names = [
      for (final seed in seeds) '${seed.kind.name}:${seed.track.id}',
    ].join(',');
    final at = _ownAt;
    if (names == _ownSeeds &&
        at != null &&
        _now().difference(at) < ownShelvesStayFor) {
      return;
    }
    final clock = Stopwatch()..start();
    final before = {for (final shelf in _own) shelf.seedId: shelf};
    var failed = 0;
    final asked = await Future.wait([
      for (final seed in seeds)
        () async {
          final track = seed.track;
          try {
            final ref = await similarTo(
              sourceId: track.sourceId,
              artist: track.artist,
              title: track.title,
              sourceKey: track.sourceKey,
            );
            return ref == null
                ? null
                : OwnSimilarShelf(kind: seed.kind, seedId: track.id, ref: ref);
          } catch (_) {
            // VK did not answer: the shelf from before stays, and the next
            // open asks again.
            failed++;
            return before[track.id];
          }
        }(),
    ]);
    final shelves = [...asked.nonNulls];
    _own = shelves;
    _ownSeeds = failed == 0 ? names : null;
    _ownAt = _now();
    log?.call(
      'for-you own shelves: ${shelves.length} of ${seeds.length} seeds in '
      '${clock.elapsedMilliseconds} ms',
    );
    _saveCache();
    _notify();
  }

  /// Asks VK, for each account shown, for its music page and the lists
  /// whose update time moved. An account being asked already is not asked
  /// twice.
  Future<void> refresh() =>
      Future.wait([for (final account in shownAccounts) _refreshOf(account)]);

  Future<void> _refreshOf(SourceInfo account) {
    final recs = _recsOf(account.id);
    return recs.running ??= _refreshAccount(
      account,
      recs,
    ).whenComplete(() => recs.running = null);
  }

  Future<void> _refreshAccount(SourceInfo source, _AccountRecs recs) async {
    final call = apiOfSource(source.id);
    if (call == null) return;
    _loadCache();
    recs.refreshing = true;
    _notify();
    final clock = Stopwatch()..start();
    try {
      final page = await fetchVkMusicPage(call);
      final pageMs = clock.elapsedMilliseconds;
      final old = {
        for (final list in recs.page?.lists ?? const <VkRecList>[])
          list.key: list.updateTime,
      };
      final changed = [
        for (final list in page.lists)
          if (old[list.key] != list.updateTime ||
              !recs.songs.containsKey(list.key))
            list,
      ];
      final failed = <String>[];
      await Future.wait([
        for (final list in changed)
          () async {
            try {
              recs.songs[list.key] = await fetchVkListSongs(call, list);
            } catch (_) {
              failed.add(list.key);
            }
          }(),
      ]);
      // A list VK no longer offers leaves; one it did not answer for now
      // keeps the songs it had.
      final keys = {for (final list in page.lists) list.key};
      recs.songs.removeWhere(
        (key, _) => !keys.contains(key) && !_isOwnKey(key),
      );
      recs.page = page;
      recs.fetchedAt = _now();
      recs.error = null;
      log?.call(
        'for-you refresh: page $pageMs ms, ${changed.length} of '
        '${page.lists.length} lists read in '
        '${clock.elapsedMilliseconds - pageMs} ms, ${failed.length} failed, '
        '${page.similar.length} similar shelves',
      );
      _saveCache();
    } catch (error) {
      recs.error = error;
      log?.call(
        'for-you refresh failed after ${clock.elapsedMilliseconds} ms: '
        '${describeSyncError(error)}',
      );
    } finally {
      recs.refreshing = false;
      _notify();
    }
  }

  static bool _isOwnKey(String key) =>
      key == forYouMixKey || key.startsWith(_similarKeyPrefix);

  // ---- All: the places of several accounts as one ----

  /// The lists of the accounts shown grouped by title (the n-th list of a
  /// title of each account together), the first account's order first.
  List<_MergedList> _mergedLists() {
    final byKey = <String, _MergedList>{};
    for (final (account, recs) in _shownRecs) {
      final seen = <String, int>{};
      for (final list in recs.page?.lists ?? const <VkRecList>[]) {
        final title = list.title.trim().toLowerCase();
        final n = seen[title] = (seen[title] ?? 0) + 1;
        final key = '$_allListPrefix$title#$n';
        byKey.putIfAbsent(key, () => _MergedList(key)).parts.add((
          sourceId: account.id,
          list: list,
        ));
      }
    }
    return [...byKey.values];
  }

  /// [merged] as a card: the one account's own list, or a list of both
  /// with a key of its own.
  VkRecList _listOfMerged(_MergedList merged) {
    if (merged.parts.length == 1) return merged.parts.single.list;
    final first = merged.parts.first.list;
    return VkRecList(
      kind: first.kind,
      vkTitle: first.vkTitle,
      title: first.title,
      subtitle: first.subtitle,
      key: merged.key,
      accessKey: null,
      updateTime: merged.parts.fold(0, (at, p) => max(at, p.list.updateTime)),
      count: merged.parts.fold(0, (sum, p) => sum + p.list.count),
      coverUrl: first.coverUrl,
      tint: first.tint,
    );
  }

  /// The songs of the merged place [key] as All shows them.
  List<_Entry> _entriesOf(String key) {
    if (key == _allMixKey) return _allMix;
    final scope = [for (final account in shownAccounts) account.id].join(',');
    if (scope != _mergedScope) {
      _merged.clear();
      _mergedScope = scope;
    }
    final known = _merged[key];
    if (known != null) return known;
    final parts = <(int, List<VkRecSong>)>[];
    if (key.startsWith(_allSimilarPrefix)) {
      final title = key.substring(_allSimilarPrefix.length);
      for (final (account, recs) in _shownRecs) {
        for (final shelf in recs.page?.similar ?? const <VkSongShelf>[]) {
          if (shelf.title == title) parts.add((account.id, shelf.songs));
        }
      }
    } else {
      final merged = _mergedLists().where((m) => m.key == key).firstOrNull;
      for (final (:sourceId, :list)
          in merged?.parts ?? const <({int sourceId, VkRecList list})>[]) {
        parts.add((sourceId, _recs[sourceId]?.songs[list.key] ?? const []));
      }
    }
    return _merged[key] = _appendMerged([], parts);
  }

  /// Adds the songs of [parts] (each account's songs) to [into] in turn:
  /// each account's first song, then each one's second, and so on. A song
  /// [into] has already (the same VK song, or the same library row) adds
  /// its account to that song instead. Returns the songs added.
  List<_Entry> _appendMerged(
    List<_Entry> into,
    List<(int, List<VkRecSong>)> parts,
  ) {
    final at = <String, _Entry>{};
    List<String> idsOf(VkRecSong song) => [
      'key:${song.key}',
      if (libraryCopyOfSong(song.song) case final copy?) 'row:${copy.id}',
    ];
    for (final entry in into) {
      for (final id in idsOf(entry.song)) {
        at[id] ??= entry;
      }
    }
    final added = <_Entry>[];
    final longest = parts.fold(0, (most, part) => max(most, part.$2.length));
    for (var i = 0; i < longest; i++) {
      for (final (sourceId, songs) in parts) {
        if (i >= songs.length) continue;
        final song = songs[i];
        final ids = idsOf(song);
        final had = ids.map((id) => at[id]).nonNulls.firstOrNull;
        if (had != null) {
          if (had.sourceId != sourceId &&
              !had.copies.any((copy) => copy.sourceId == sourceId)) {
            if (!had.song.playable && song.playable) {
              // VK gives this account a file: the song streams through it.
              had.copies.add((sourceId: had.sourceId, song: had.song));
              had
                ..song = song
                ..sourceId = sourceId;
            } else {
              had.copies.add((sourceId: sourceId, song: song));
            }
          }
          for (final id in ids) {
            at[id] ??= had;
          }
          continue;
        }
        final entry = _Entry(song, sourceId);
        into.add(entry);
        added.add(entry);
        for (final id in ids) {
          at[id] = entry;
        }
      }
    }
    return added;
  }

  /// [entry] as a song outside the library, streamed through its account,
  /// with the other accounts that got it as its copies.
  Track _trackOfEntry(_Entry entry) => outside.trackOf(
    entry.song,
    entry.sourceId,
    recommended: true,
    copies: [
      for (final copy in entry.copies)
        TrackCopy(
          sourceId: copy.sourceId,
          sourceKey: copy.song.key,
          accessKey: copy.song.song.accessKey,
        ),
    ],
  );

  // ---- The lists as places ----

  /// [list] as a place to open: an album ref whose link names the list and
  /// the account it is of (the first account shown for a merged list).
  AlbumRef refOf(VkRecList list) => AlbumRef(
    title: list.title,
    link: (
      sourceId: list.key.startsWith(_allKeyPrefix)
          ? account?.id ?? 0
          : _sourceOfList(list) ?? _sourceOfKey(list.key) ?? account?.id ?? 0,
      key: list.key,
      accessKey: list.accessKey,
    ),
  );

  /// The VK list a place shows, or null for another place.
  VkRecList? listOf(AlbumRef ref) {
    final key = ref.link?.key;
    if (key == null) return null;
    if (key.startsWith(_allListPrefix)) {
      return lists.where((list) => list.key == key).firstOrNull;
    }
    final recs = _recs[ref.link!.sourceId];
    return recs?.page?.lists.where((list) => list.key == key).firstOrNull;
  }

  /// The "Similar to" shelf [shelf] as a place.
  AlbumRef refOfShelf(VkSongShelf shelf) {
    final first = account?.id ?? 0;
    for (final (account, recs) in _shownRecs) {
      if (recs.page?.similar.contains(shelf) ?? false) {
        final key = '$_similarKeyPrefix${shelf.title}';
        recs.songs[key] = shelf.songs;
        return AlbumRef(
          title: shelf.title,
          link: (sourceId: account.id, key: key, accessKey: null),
        );
      }
    }
    return AlbumRef(
      title: shelf.title,
      link: (
        sourceId: first,
        key: '$_allSimilarPrefix${shelf.title}',
        accessKey: null,
      ),
    );
  }

  /// VK Mix as a place: the songs it played so far.
  AlbumRef get mixRef {
    final shown = shownAccounts;
    return AlbumRef(
      title: 'VK Mix',
      link: (
        sourceId: shown.firstOrNull?.id ?? 0,
        key: shown.length > 1 ? _allMixKey : forYouMixKey,
        accessKey: null,
      ),
    );
  }

  /// The songs of the place [ref] as rows show them, outside the library
  /// (the page puts the library's own song in place of each it has).
  List<Track> tracksOfRef(AlbumRef ref) => [
    for (final song in cached(ref) ?? const <AlbumSong>[]) song.track,
  ];

  // ---- Tracks ----

  /// [song] as a song outside the library, streamed through the account
  /// it was recommended to (the first account shown when not given). The
  /// same song keeps its id while the app runs.
  Track trackOf(VkRecSong song, [int? sourceId]) =>
      outside.trackOf(song, sourceId ?? account?.id ?? 0, recommended: true);

  /// The recommended song behind the outside track [id], or null.
  VkRecSong? recSongOf(int id) => outside.songOf(id);

  /// Whether [id] is a recommended song outside the library.
  bool isRec(int id) => outside.isRecommended(id);

  /// VK's restriction code of the outside track [id] (it cannot play);
  /// null for a song that plays and for any other song.
  int? restrictionOf(int id) => outside.restrictionOf(id);

  // ---- ListCatalog ----

  @override
  List<AlbumSong>? cached(AlbumRef list) {
    _loadCache();
    final link = list.link;
    if (link == null) return null;
    final key = link.key;
    if (key.startsWith(_allKeyPrefix)) {
      // A merged list waits until every account's songs are in.
      if (key.startsWith(_allListPrefix)) {
        final merged = _mergedLists().where((m) => m.key == key).firstOrNull;
        if (merged == null) return null;
        for (final (:sourceId, list: part) in merged.parts) {
          if (!(_recs[sourceId]?.songs.containsKey(part.key) ?? false)) {
            return null;
          }
        }
      }
      return [
        for (final entry in _entriesOf(key))
          (track: _trackOfEntry(entry), vkTrackId: entry.song.song.vkTrackId),
      ];
    }
    final songs = _recs[link.sourceId]?.songs[key];
    return songs == null
        ? null
        : outside.albumSongs(songs, link.sourceId, recommended: true);
  }

  @override
  Track? libraryCopyOf(AlbumSong song) => outside.libraryCopyOf(song.track.id);

  @override
  AlbumRef? albumOf(Track track) => outside.albumOf(track);

  @override
  List<int> libraryIds(AlbumRef album) => const [];

  @override
  Map<int, int> libraryIdsByVkTrackId(Iterable<int> vkTrackIds) => const {};

  @override
  bool canFetch(AlbumRef album) {
    final key = album.link?.key;
    if (key == null) return false;
    if (key.startsWith(_allListPrefix)) return true;
    if (key.startsWith(_allKeyPrefix)) return false;
    if (_isOwnKey(key)) {
      return _recs[album.link!.sourceId]?.songs.containsKey(key) ?? false;
    }
    return apiOfSource(album.link!.sourceId) != null;
  }

  @override
  Future<List<AlbumSong>> fetch(AlbumRef album) async {
    final link = album.link;
    if (link == null) throw const AlbumNotListed('VK did not list it');
    final at = cached(album);
    if (at != null) return at;
    if (link.key.startsWith(_allListPrefix)) return _fetchMerged(link.key);
    final list = listOf(album);
    final call = apiOfSource(link.sourceId);
    if (list == null || call == null) {
      throw const AlbumNotListed('log in to the account it came from');
    }
    try {
      final songs = await fetchVkListSongs(call, list);
      _recsOf(link.sourceId).songs[list.key] = songs;
      _merged.clear();
      _saveCache();
      return outside.albumSongs(songs, link.sourceId, recommended: true);
    } catch (error) {
      throw AlbumNotListed('VK did not list it: ${describeSyncError(error)}');
    }
  }

  /// Asks each account of the merged list [key] for its songs it lacks.
  Future<List<AlbumSong>> _fetchMerged(String key) async {
    final merged = _mergedLists().where((m) => m.key == key).firstOrNull;
    if (merged == null) throw const AlbumNotListed('VK did not list it');
    try {
      await Future.wait([
        for (final (:sourceId, :list) in merged.parts)
          if (!(_recs[sourceId]?.songs.containsKey(list.key) ?? false))
            () async {
              final call = apiOfSource(sourceId);
              if (call == null) {
                throw const AlbumNotListed(
                  'log in to the account it came from',
                );
              }
              _recsOf(sourceId).songs[list.key] = await fetchVkListSongs(
                call,
                list,
              );
            }(),
      ]);
    } on AlbumNotListed {
      rethrow;
    } catch (error) {
      throw AlbumNotListed('VK did not list it: ${describeSyncError(error)}');
    }
    _merged.clear();
    _saveCache();
    return cached(
      AlbumRef(
        title: merged.parts.first.list.title,
        link: (sourceId: account?.id ?? 0, key: key, accessKey: null),
      ),
    )!;
  }

  // ---- VK Mix ----

  bool _mixAsking = false;

  /// The songs VK Mix played or lined up in this run, of the accounts shown.
  List<VkRecSong> get mixSongs {
    final shown = shownAccounts;
    if (shown.length > 1) return [for (final entry in _allMix) entry.song];
    if (shown.isEmpty) return const [];
    return _recs[shown.single.id]?.songs[forYouMixKey] ?? const [];
  }

  /// VK Mix's songs that play, as tracks, in the order they came.
  List<Track> get mixTracks {
    final shown = shownAccounts;
    if (shown.length > 1) {
      return [
        for (final entry in _allMix)
          if (entry.song.playable) _trackOfEntry(entry),
      ];
    }
    return [
      for (final song in mixSongs)
        if (song.playable) trackOf(song, shown.single.id),
    ];
  }

  /// The next VK Mix songs as tracks: asked of VK, through each account
  /// shown that has a mix, and added to the mix's list; with several
  /// accounts their songs in turn, a song several gave once. Empty when VK
  /// gives none or is asked already.
  Future<List<Track>> moreMix() async {
    if (_mixAsking) return const [];
    final asking = [
      for (final account in shownAccounts)
        if (apiOfSource(account.id) case final call?)
          if (_recs[account.id]?.page?.hasMix ?? true) (account.id, call),
    ];
    if (asking.isEmpty) return const [];
    _mixAsking = true;
    final clock = Stopwatch()..start();
    try {
      final fresh = await Future.wait([
        for (final (sourceId, call) in asking)
          () async {
            final recs = _recsOf(sourceId);
            final known = {
              for (final song
                  in recs.songs[forYouMixKey] ?? const <VkRecSong>[])
                song.key,
            };
            try {
              final songs = [
                for (final song in await fetchVkMixSongs(call))
                  if (song.playable && known.add(song.key)) song,
              ];
              recs.songs[forYouMixKey] = [
                ...?recs.songs[forYouMixKey],
                ...songs,
              ];
              return (sourceId, songs);
            } catch (error) {
              // One account's mix failing leaves the others'; with one
              // account the caller hears of it.
              if (asking.length == 1) rethrow;
              log?.call('for-you mix failed: ${describeSyncError(error)}');
              return (sourceId, const <VkRecSong>[]);
            }
          }(),
      ]);
      final count = fresh.fold(0, (sum, part) => sum + part.$2.length);
      log?.call(
        'for-you mix: $count songs from ${asking.length} accounts in '
        '${clock.elapsedMilliseconds} ms',
      );
      final List<Track> tracks;
      // All keeps its own mix also when only one account was asked
      // (review 1): the page reads it whenever several accounts show.
      if (shownAccounts.length <= 1) {
        final (sourceId, songs) = fresh.single;
        tracks = [for (final song in songs) trackOf(song, sourceId)];
      } else {
        tracks = [
          for (final entry in _appendMerged(_allMix, fresh))
            _trackOfEntry(entry),
        ];
      }
      _notify();
      return tracks;
    } finally {
      _mixAsking = false;
    }
  }

  /// Whether [list], a play list, is VK Mix's.
  bool isMixList(List<Track> list) =>
      list.isNotEmpty && list.every((track) => _isMixSong(track.id));

  bool _isMixSong(int id) {
    final song = outside.songOf(id);
    if (song == null) return false;
    return _recs.values.any(
      (recs) => (recs.songs[forYouMixKey] ?? const <VkRecSong>[]).any(
        (s) => s.key == song.key,
      ),
    );
  }

  // ---- Similar songs (C5) ----

  /// Songs VK finds similar to [artist] - [title] (the VK song [sourceKey]
  /// when it is one), as a place; null when VK knows nothing similar. VK
  /// is asked with the song's own key first; an upload VK has no recording
  /// id for gives nothing, so then a same-name copy that has one stands in
  /// (C5 probe: 7 of 11 such uploads). The account of [sourceId] asks, or
  /// the first account shown for a song from elsewhere.
  Future<AlbumRef?> similarTo({
    required int sourceId,
    required String artist,
    required String title,
    String? sourceKey,
  }) async {
    final own = apiOfSource(sourceId);
    final asker = own != null
        ? sourceId
        : (account ?? accounts().firstOrNull)?.id;
    final call = own ?? (asker == null ? null : apiOfSource(asker));
    if (call == null || asker == null) return null;
    final clock = Stopwatch()..start();
    var target = own == null ? null : sourceKey;
    var found = target == null
        ? const <VkRecSong>[]
        : await fetchVkSimilarSongs(call, target);
    if (found.isEmpty) {
      final copy = await similarTargetOf(call, artist: artist, title: title);
      if (copy != null && copy != target) {
        target = copy;
        found = await fetchVkSimilarSongs(call, copy);
      }
    }
    log?.call(
      'for-you similar: ${found.length} songs in '
      '${clock.elapsedMilliseconds} ms',
    );
    if (found.isEmpty || target == null) return null;
    final key = '$_similarKeyPrefix$target';
    final recs = _recsOf(asker);
    final had = recs.songs[key] ?? const <VkRecSong>[];
    final known = {for (final song in had) song.key};
    recs.songs[key] = [
      ...had,
      for (final song in found)
        if (known.add(song.key)) song,
    ];
    for (final song in recs.songs[key]!) {
      trackOf(song, asker);
    }
    return AlbumRef(
      title: 'Similar to $title',
      artist: artist,
      link: (sourceId: asker, key: key, accessKey: null),
    );
  }

  /// Asks VK once more for songs similar to the place [ref] shows and adds
  /// the new ones (VK gives about 5 new a call). Returns how many came.
  Future<int> moreSimilar(AlbumRef ref) async {
    final link = ref.link;
    final key = link?.key;
    final call = link == null ? null : apiOfSource(link.sourceId);
    if (key == null || call == null || !key.startsWith(_similarKeyPrefix)) {
      return 0;
    }
    final recs = _recsOf(link!.sourceId);
    final had = recs.songs[key] ?? const <VkRecSong>[];
    final target = key.substring(_similarKeyPrefix.length);
    final known = {for (final song in had) song.key};
    final fresh = [
      for (final song in await fetchVkSimilarSongs(call, target))
        if (known.add(song.key)) song,
    ];
    recs.songs[key] = [...had, ...fresh];
    _notify();
    return fresh.length;
  }

  // ---- Dislike (A6) ----

  /// The thumb-down: a local record of the song, and VK's dislike mark on
  /// it through the account it came from (A6: VK's own app sends the same).
  /// Returns what the note says. The caller skips the song.
  Future<String> dislike(Track track) async {
    _recordDislike(track);
    final key = track.sourceKey;
    final call = apiOfSource(track.sourceId);
    if (track.source != TrackSource.vk || key == null || call == null) {
      return 'Skipped. Not sent to VK: no VK account for this song';
    }
    try {
      await dislikeVkSong(call, key);
      log?.call('for-you dislike sent');
      return 'Skipped. VK will recommend songs like this less often';
    } catch (error) {
      log?.call('for-you dislike failed: ${describeSyncError(error)}');
      return 'Skipped. VK did not take the dislike: '
          '${describeSyncError(error)}';
    }
  }

  void _recordDislike(Track track) {
    final dir = cacheDir;
    if (dir == null) return;
    try {
      File('$dir/dislikes.jsonl').writeAsStringSync(
        '${jsonEncode({'at': _now().toUtc().toIso8601String(), 'source': track.sourceId, 'key': track.sourceKey, 'artist': track.artist, 'title': track.title, 'length': track.durationSec})}\n',
        mode: FileMode.append,
        flush: true,
      );
    } on FileSystemException {
      // The record is a convenience; the skip and VK's mark still happen.
    }
  }

  // ---- The cache file ----

  File? get _cacheFile =>
      cacheDir == null ? null : File('$cacheDir/for-you.json');

  /// Reads the cache file: each account's page and songs under
  /// "accounts", or (a file of one account, from before plan 12) the page
  /// at the top, read as the account it names.
  void _loadCache() {
    if (_loadedCache) return;
    _loadedCache = true;
    final file = _cacheFile;
    if (file == null || !file.existsSync()) return;
    try {
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      if (json['version'] != songCacheVersion) return;
      if (json['accounts'] case final Map<String, dynamic> all) {
        for (final MapEntry(:key, :value) in all.entries) {
          _readAccount(int.parse(key), value as Map<String, dynamic>);
        }
      } else if (json['sourceId'] case final int sourceId) {
        _readAccount(sourceId, json);
      }
      if (json['own'] case final Map<String, dynamic> own) {
        _own = [
          for (final shelf in own['shelves'] as List)
            OwnSimilarShelf.fromJson(shelf as Map<String, dynamic>),
        ];
        // The one-account file kept every place's songs together, own
        // shelves asked through another account too (review 5): each
        // shelf's songs go to the account it was asked through.
        if (json['sourceId'] case final int fileSource
            when json['accounts'] == null) {
          final from = _recsOf(fileSource);
          for (final shelf in _own) {
            final link = shelf.ref.link!;
            if (link.sourceId == fileSource) continue;
            final songs = from.songs.remove(link.key);
            if (songs != null) _recsOf(link.sourceId).songs[link.key] = songs;
          }
        }
        _ownSeeds = own['seeds'] as String?;
        _ownAt = DateTime.fromMillisecondsSinceEpoch(own['atMs'] as int);
      }
    } catch (error) {
      // A broken cache is as if there were none: VK is asked.
      _recs.clear();
      _own = const [];
      _ownSeeds = null;
      _ownAt = null;
      log?.call('for-you cache unreadable: ${error.runtimeType}');
    }
  }

  void _readAccount(int sourceId, Map<String, dynamic> json) {
    final recs = _recsOf(sourceId);
    if (json['page'] case final Map<String, dynamic> page) {
      recs.page = VkMusicPage(
        lists: [
          for (final list in page['lists'] as List)
            VkRecList.fromJson(list as Map<String, dynamic>),
        ],
        similar: [
          for (final shelf in page['similar'] as List)
            VkSongShelf(
              title: shelf['title'] as String,
              blockId: shelf['blockId'] as String?,
              nextFrom: shelf['nextFrom'] as String?,
              songs: _songsFromJson(shelf['songs']),
            ),
        ],
        hasMix: page['hasMix'] == true,
      );
    }
    for (final MapEntry(:key, :value)
        in (json['songs'] as Map<String, dynamic>? ?? const {}).entries) {
      recs.songs[key] = _songsFromJson(value);
    }
    if (json['savedAtMs'] case final int ms when recs.page != null) {
      recs.fetchedAt = DateTime.fromMillisecondsSinceEpoch(ms);
    }
  }

  void _saveCache() {
    final file = _cacheFile;
    if (file == null) return;
    Map<String, Object?> accountJson(int sourceId, _AccountRecs recs) {
      final page = recs.page;
      return {
        if (recs.fetchedAt case final at?)
          'savedAtMs': at.millisecondsSinceEpoch,
        if (page != null)
          'page': {
            'lists': [for (final list in page.lists) list.toJson()],
            'similar': [
              for (final shelf in page.similar)
                {
                  'title': shelf.title,
                  'blockId': shelf.blockId,
                  'nextFrom': shelf.nextFrom,
                  'songs': [
                    for (final song in shelf.songs) recSongToJson(song),
                  ],
                },
            ],
            'hasMix': page.hasMix,
          },
        'songs': {
          for (final list in page?.lists ?? const <VkRecList>[])
            if (recs.songs[list.key] case final songs?)
              list.key: [for (final song in songs) recSongToJson(song)],
          for (final shelf in _own)
            if (shelf.ref.link case final link? when link.sourceId == sourceId)
              if (recs.songs[link.key] case final songs?)
                link.key: [for (final song in songs) recSongToJson(song)],
        },
      };
    }

    final json = {
      'version': songCacheVersion,
      'accounts': {
        for (final MapEntry(key: sourceId, value: recs) in _recs.entries)
          if (recs.page != null ||
              _own.any((shelf) => shelf.ref.link?.sourceId == sourceId))
            '$sourceId': accountJson(sourceId, recs),
      },
      if (_ownAt case final at?)
        'own': {
          'shelves': [for (final shelf in _own) shelf.toJson()],
          'seeds': _ownSeeds,
          'atMs': at.millisecondsSinceEpoch,
        },
    };
    try {
      final temp = File('${file.path}.tmp')
        ..writeAsStringSync(jsonEncode(json), flush: true);
      temp.renameSync(file.path);
    } on FileSystemException catch (error) {
      log?.call('for-you cache not saved: ${error.osError?.errorCode}');
    }
  }

  void _notify() {
    _merged.clear();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The format of the For you and playlists cache files. 2 (plan 09, C2
/// review): songs keep their artists; a file of 1 has none, and a followed
/// playlist VK did not change would keep it forever, so it is read again.
const songCacheVersion = 2;

/// A recommended song as the cache file keeps it: the library's fields, its
/// artists and the restriction code, no stream link.
Map<String, Object?> recSongToJson(VkRecSong song) {
  final s = song.song;
  return {
    'artist': s.artist,
    'title': s.title,
    'album': s.album,
    'length': s.durationSec,
    'date': s.addedAt,
    'key': s.sourceKey,
    'accessKey': s.accessKey,
    'cover': s.coverUrl,
    'coverLarge': s.coverLargeUrl,
    'coverMid': s.coverMidUrl,
    'coverFull': s.coverFullUrl,
    'tint': s.tint,
    'trackId': s.vkTrackId,
    'albumKey': s.vkAlbumKey,
    'albumAccessKey': s.vkAlbumAccessKey,
    'restricted': song.restricted,
    'artists': ?creditsToJson(s.artists),
  };
}

VkRecSong recSongFromJson(Map<String, dynamic> json) => VkRecSong(
  NewTrack(
    artist: json['artist'] as String? ?? '',
    title: json['title'] as String? ?? '',
    album: json['album'] as String?,
    durationSec: json['length'] as int? ?? 0,
    addedAt: json['date'] as int? ?? 0,
    sourceKey: json['key'] as String,
    accessKey: json['accessKey'] as String?,
    coverUrl: json['cover'] as String?,
    coverLargeUrl: json['coverLarge'] as String?,
    coverMidUrl: json['coverMid'] as String?,
    coverFullUrl: json['coverFull'] as String?,
    tint: json['tint'] as int?,
    vkTrackId: json['trackId'] as int?,
    vkAlbumKey: json['albumKey'] as String?,
    vkAlbumAccessKey: json['albumAccessKey'] as String?,
    artists: creditsFromJson(json['artists']),
  ),
  restricted: json['restricted'] as int?,
);

List<VkRecSong> _songsFromJson(Object? list) => [
  for (final item in list as List? ?? const [])
    recSongFromJson(item as Map<String, dynamic>),
];
