import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../library/library_records.dart';
import '../library/same_song.dart';
import '../library/search_index.dart';
import '../library/search_text.dart';
import '../library/song_filter.dart';
import '../library/song_version.dart';
import '../library/track.dart';
import '../playback/play_queue.dart';
import '../playback/stream_route.dart';
import '../playback/version_book.dart';
import '../storage/audio_storage.dart';
import '../storage/offline_mode.dart';
import 'albums.dart';
import 'collections_controller.dart';
import 'place_history.dart';
import 'song_filters.dart';
import 'song_picks.dart';
import 'type_jump.dart';

/// Height of one song row; fixed so the list can skip layout of hidden rows.
const rowHeight = 58.0;

/// Height of one song row in the phone's new layout (plan 17 B6): Material
/// 3's 64 dp row with a 48 dp cover.
const phoneRowHeight = 64.0;

/// The views of the sidebar. Stats is a page of numbers, not a list.
///
/// Downloads holds the songs kept for good; stored holds everything that
/// plays without the network, cached songs too ("On this computer"). An
/// album is not in the sidebar: it opens from a song's album name.
enum ViewKind {
  songs,

  /// The user's favorite songs, the newest favorite first (plan 05).
  favorites,

  /// Every artist of the library as a grid of round tiles (plan 09, D1).
  artists,

  /// One artist's page: the library's songs and albums, then VK's
  /// Popular, Releases and You may like (plan 09, D2).
  artist,

  /// One artist's library songs as an ordinary song list ("Show all" on
  /// the artist's page, R6).
  artistSongs,
  downloads,
  stored,

  /// Songs whose VK file was swapped for another recording (Stage M3).
  changed,
  stack,
  playlists,
  history,

  /// Listening stats for the page's period (plan 04, D1).
  stats,

  /// One year's report, opened from Stats (plan 04, D2).
  yearReport,

  /// Stats' full top lists (Songs, Artists, Albums, Calendar) on the
  /// phone's new layout, opened by "See all" (plan 17 B12).
  statsTop,
  album,

  /// The uploads of one song on VK, to listen to and choose from (plan 03).
  versions,

  /// What VK recommends: VK Mix, VK's lists, similar songs (plan 07).
  forYou,

  /// The playing song's lyrics (plan 10), opened by the mic button.
  lyrics,

  /// Every source's lyrics for the playing song, to preview and choose
  /// from (plan 10, E2), opened from the Lyrics place.
  lyricsChoices,

  /// The lyrics editor for the playing song (plan 10, I2g), opened from
  /// the Lyrics place by Edit or Write.
  lyricsEdit,

  /// One recommended list (a VK list, "Similar to", VK Mix), opened from
  /// For you or a song's "Similar songs" (plan 07).
  vkList,

  /// Every choice the app keeps, in one column (plan 13), opened by the
  /// gear at the bottom of the sidebar.
  settings,

  /// Every Stack as a list, the phone's Stacks chip (plan 14 C2); the
  /// desktop lists them in the sidebar instead.
  stacks,
}

/// One view: its kind and, for a Stack, an album or a song's versions,
/// which one.
@immutable
class LibraryView {
  const LibraryView(
    this.kind, {
    this.stackId,
    this.album,
    this.versionsOf,
    this.year,
    this.artist,
  });

  static const songs = LibraryView(ViewKind.songs);

  /// The artist a page or its song list is about: `vk:<id>` or
  /// `name:<name key>` (ArtistIndex), or `domain:<address name>` for an
  /// artist VK suggested that is known only by its link.
  final String? artist;

  final ViewKind kind;
  final int? stackId;
  final AlbumRef? album;

  /// The library row whose versions are shown.
  final int? versionsOf;

  /// The year a year report is about.
  final int? year;

  /// Whether the view lists songs outside the library (an album's, a
  /// song's versions), which the search index does not hold.
  bool get listsOutside =>
      kind == ViewKind.album ||
      kind == ViewKind.versions ||
      kind == ViewKind.vkList;

  /// Whether the view is an album or a recommended list: a list of songs
  /// from VK with the library's own song in place of each one it has.
  bool get listsVkSongs => kind == ViewKind.album || kind == ViewKind.vkList;

  /// Whether this view is a page planned for later, without songs yet.
  bool get isLater => false;

  /// Whether the view is a page instead of a song list: Artists, an
  /// artist's page, Playlists, Stats, a year report, For you or Settings.
  bool get isPage =>
      isLater ||
      kind == ViewKind.artists ||
      kind == ViewKind.artist ||
      kind == ViewKind.playlists ||
      kind == ViewKind.stats ||
      kind == ViewKind.yearReport ||
      kind == ViewKind.statsTop ||
      kind == ViewKind.forYou ||
      kind == ViewKind.settings ||
      kind == ViewKind.stacks ||
      showsLyrics;

  /// Whether the page follows the All / account pills of the song lists
  /// (plan 12): Artists, an artist's page, Playlists and For you. Stats, a
  /// year report and Lyrics stay every account's: a play has no account.
  bool get followsSource =>
      kind == ViewKind.artists ||
      kind == ViewKind.artist ||
      kind == ViewKind.playlists ||
      kind == ViewKind.forYou;

  /// Whether the view is the Lyrics place or its chooser: the mic button
  /// is lit and closes them.
  bool get showsLyrics =>
      kind == ViewKind.lyrics ||
      kind == ViewKind.lyricsChoices ||
      kind == ViewKind.lyricsEdit;

  /// Whether the view is opened from another one and shows a Back button.
  bool get hasBack =>
      listsOutside ||
      showsLyrics ||
      kind == ViewKind.yearReport ||
      kind == ViewKind.statsTop ||
      kind == ViewKind.artist ||
      kind == ViewKind.artistSongs;

  /// Whether a song can appear more than once (History, Stacks).
  bool get hasEntries => kind == ViewKind.history || kind == ViewKind.stack;

  /// Whether the songs of this view depend on what is stored.
  bool get listsStorage =>
      kind == ViewKind.downloads || kind == ViewKind.stored;

  /// What tells this list apart from others for the player's "Playing
  /// from" (`PlayedFrom.key`): the same for the same list, also after its
  /// songs changed.
  String get playKey =>
      '${kind.name}:${stackId ?? ''}:${album?.identity ?? ''}:'
      '${versionsOf ?? ''}:${year ?? ''}${artist == null ? '' : ':$artist'}';

  @override
  bool operator ==(Object other) =>
      other is LibraryView &&
      other.kind == kind &&
      other.stackId == stackId &&
      other.album == album &&
      other.versionsOf == versionsOf &&
      other.year == year &&
      other.artist == artist;

  @override
  int get hashCode =>
      Object.hash(kind, stackId, album, versionsOf, year, artist);
}

/// The player's "Playing from" for the VK list [ref] (a For you list, a
/// playlist), played from its card or its own place.
PlayedFrom playedFromList(AlbumRef ref) {
  final view = LibraryView(ViewKind.vkList, album: ref);
  return PlayedFrom(label: ref.title, key: view.playKey, place: view);
}

/// How far an open album's song list got.
enum AlbumLoad {
  /// The library's songs show; the source's full list is on its way.
  loading,

  /// The source's full list is in.
  loaded,

  /// Only the library's songs: the source could not list the album.
  failed,
}

/// What the album heading says about the open album: how far its list got,
/// why the full list is missing when it failed, and how many of its songs
/// the library has.
typedef AlbumStatus = ({AlbumLoad load, String? reason, int inLibrary});

/// State of the song list: all songs, the view chosen in the sidebar, the
/// source filter, the search text and what is shown.
///
/// Songs searches the whole library through the index. Other views list
/// their own songs (stored songs, History plays, Stack entries) and the search
/// keeps those that match, in the view's order; History and Stacks may list
/// a song more than once. The source filter keeps, in every view, the songs
/// one account has; a song merged from several accounts counts for each.
class LibraryController extends ChangeNotifier {
  LibraryController(
    this._all, {
    this.collections,
    this.storage,
    this.albums,
    this.versions,
    this.filters,
    this.removedSongs,
    this.offline,
    String? Function(String key)? readSetting,
    this._writeSetting,
  }) : _index = SearchIndex(_all),
       _visible = _all {
    _byId = {for (final track in _all) track.id: track};
    _playedFrom = _decodePlayedFrom(readSetting?.call(playedFromSetting));
    searchText.addListener(_onSearchChanged);
    collections?.addListener(_onSourceChanged);
    storage?.addListener(_onStorageChanged);
    versions?.addListener(_onVersionsChanged);
    filters?.addListener(_onFiltersChanged);
    offline?.addListener(_onOfflineChanged);
    final saved = _decodeView(readSetting?.call(viewSetting));
    if (saved != null) _view = saved;
    _source = int.tryParse(readSetting?.call(sourceSetting) ?? '');
    if (saved != null ||
        _source != null ||
        (filters?.active ?? false) ||
        (offline?.on ?? false)) {
      _rebuildBase();
      _applySearch();
    }
  }

  /// Setting with the view shown when the app closed.
  static const viewSetting = 'ui.view';

  /// Setting with the source the lists were filtered to when the app closed;
  /// absent for all sources.
  static const sourceSetting = 'ui.source';

  /// Setting with the list the playing song was started from: its view, on
  /// the next line its search text, and on the third its source filter
  /// (empty for all sources; older versions wrote no third line).
  static const playedFromSetting = 'ui.played_from';

  final void Function(String key, String? value)? _writeSetting;

  /// A view as stored in [viewSetting]: its kind, plus the id for a Stack.
  /// An album is stored as its kind alone, which reads back as no view.
  static String _encodeView(LibraryView view) => view.artist != null
      ? '${view.kind.name}:${view.artist}'
      : view.stackId == null
      ? view.kind.name
      : '${view.kind.name}:${view.stackId}';

  /// The view stored as [text], or null when there is none to go back to,
  /// for example a Stack that no longer exists. An album is not reopened in
  /// the next run: its full list would need VK before the first frame.
  LibraryView? _decodeView(String? text) {
    if (text == null) return null;
    final parts = text.split(':');
    final kind = ViewKind.values.asNameMap()[parts.first];
    // Lyrics follow the playing song: a new run starts at the list.
    if (kind == null ||
        kind == ViewKind.album ||
        kind == ViewKind.versions ||
        kind == ViewKind.vkList ||
        kind == ViewKind.lyrics ||
        kind == ViewKind.lyricsChoices ||
        kind == ViewKind.lyricsEdit) {
      return null;
    }
    // A year report opens from Stats, and Back has nothing to return to
    // in a new run: Stats opens instead.
    if (kind == ViewKind.yearReport || kind == ViewKind.statsTop) {
      return const LibraryView(ViewKind.stats);
    }
    // An artist's page comes back by the artist's key, which has colons of
    // its own ("vk:123"). Their song list comes back as the page: its
    // songs need the artist index, built after the first frame (R12).
    if (kind == ViewKind.artist || kind == ViewKind.artistSongs) {
      final key = parts.skip(1).join(':');
      return key.isEmpty
          ? const LibraryView(ViewKind.artists)
          : LibraryView(ViewKind.artist, artist: key);
    }
    if (kind != ViewKind.stack || parts.length < 2) return LibraryView(kind);
    final stackId = int.tryParse(parts[1]);
    final exists = collections?.stacks.any((s) => s.id == stackId) ?? false;
    return exists ? LibraryView(kind, stackId: stackId) : null;
  }

  /// The list stored as [text] in [playedFromSetting], if there is one.
  Place? _decodePlayedFrom(String? text) {
    if (text == null) return null;
    final lines = text.split('\n');
    if (lines.length < 2) return null;
    final view = _decodeView(lines[0]);
    if (view == null) return null;
    return Place(
      view: view,
      search: lines[1],
      source: lines.length > 2 ? int.tryParse(lines[2]) : null,
    );
  }

  /// Sources the lists can be filtered to: those with songs. Empty until
  /// [watchSources]; fewer than two means there is nothing to choose.
  List<SourceInfo> get filterSources => _filterSources;
  List<SourceInfo> _filterSources = const [];
  ValueListenable<List<SourceInfo>>? _sources;

  /// Follows the library's sources, for [filterSources]. A filter whose
  /// source left, or that no longer has another source to choose instead,
  /// is dropped: no control would show it, and it would hide songs.
  void watchSources(ValueListenable<List<SourceInfo>> sources) {
    _sources?.removeListener(_onSourcesChanged);
    _sources = sources..addListener(_onSourcesChanged);
    _onSourcesChanged();
  }

  void _onSourcesChanged() {
    _filterSources = [
      for (final source in _sources!.value)
        if (source.songCount > 0) source,
    ];
    if (_filterSourceValid(_source)) {
      notifyListeners();
      return;
    }
    _source = null;
    _writeSetting?.call(sourceSetting, null);
    if (_playedFrom != null && !_filterSourceValid(_playedFrom!.source)) {
      _playedFrom = Place(view: _playedFrom!.view, search: _playedFrom!.search);
    }
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// Whether the lists may be filtered to [source] (null: all sources).
  bool _filterSourceValid(int? source) =>
      source == null ||
      (_filterSources.length > 1 && _filterSources.any((s) => s.id == source));

  /// History and Stacks; without it those views are empty.
  final CollectionsController? collections;

  /// Stored audio, for the Downloads and On this computer views.
  final AudioStorage? storage;

  /// Offline mode (plan 20): while on, every view keeps only the songs that
  /// play without internet.
  final OfflineMode? offline;

  /// Albums' songs; without it no album opens.
  final AlbumCatalog? albums;

  /// Recommended lists' songs (the For you place, plan 07); without it no
  /// such list opens.
  ListCatalog? vkLists;

  /// The library songs of the artist with key [artist] (LibraryView.artist),
  /// newest added first, for the artist's song list (plan 09, R6); without
  /// it that list is empty.
  List<Track> Function(String artist)? artistSongsOf;

  /// Whether a VK list lists every entry, each its own row with its own
  /// entry id ([entryIdAt]: the outside track id of the entry): the
  /// account's playlists (plan 08, C4), where two VK copies of one library
  /// song are two entries to remove or move one by one. Other lists show
  /// each song once.
  bool Function(AlbumRef list)? keepsEveryEntry;

  /// The entry ids of the open list's rows when it keeps every entry.
  List<int>? _albumEntryIds;

  /// The versions chosen for swapped songs, for the Changed on VK view.
  final VersionBook? versions;

  /// The chips, period and sort of the Songs list (plan 04, C2).
  final SongFilters? filters;

  /// [SongFilters.generation] the Songs list was last built with.
  int _filtersGeneration = -1;

  /// Chips, period or sort changed: Songs is built again when on screen.
  /// New play numbers alone change nothing here (rows show them).
  void _onFiltersChanged() {
    final generation = filters!.generation;
    if (generation == _filtersGeneration) return;
    if (_view.kind != ViewKind.songs) return;
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// How many songs Changed on VK lists; null until counted again.
  int? _changedCount;

  /// How many library songs have a version choice: their VK file was
  /// swapped (Stage M3).
  int get changedCount =>
      _changedCount ??= versions == null ? 0 : _changedSongs().length;

  List<Track> _changedSongs() {
    final versions = this.versions;
    if (versions == null) return const [];
    return [
      for (final track in _all)
        if (versions.choiceFor(track) != null) track,
    ];
  }

  /// A choice was made, changed or dropped: the count and, when it is on
  /// screen, the Changed on VK view follow.
  void _onVersionsChanged() {
    _changedCount = null;
    if (_view.kind == ViewKind.versions) {
      _onVersionListChanged();
      return;
    }
    if (_view.kind != ViewKind.changed) return;
    final before = _base;
    _rebuildBase();
    if (_sameSongs(before, _base)) {
      _base = before;
      return;
    }
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// The versions of the song whose versions place is open, and the song.
  VersionList? _versionList;
  Track? _versionsRow;

  /// The upload behind each row of the versions place, by the row's id.
  final _versionOfRow = <int, SongVersion>{};

  /// The library song whose versions are open; null in other views.
  Track? get versionsRow =>
      _view.kind == ViewKind.versions ? _versionsRow : null;

  /// The versions of [versionsRow], as they come in.
  VersionList? get versionList =>
      _view.kind == ViewKind.versions ? _versionList : null;

  /// The upload a row of the versions place plays; null for other rows.
  SongVersion? versionOf(Track track) =>
      _view.kind == ViewKind.versions ? _versionOfRow[track.id] : null;

  /// Opens [track]'s versions as a new place, like an album: what the last
  /// search found at once, VK's answer and the measured lengths as they
  /// come in through [route] (null: only what is stored).
  void openVersions(Track track, StreamRoute? route, {bool refresh = false}) {
    final versions = this.versions;
    if (versions == null || !track.inLibrary) return;
    _watchVersions(track, versions.listOf(track, route, refresh: refresh));
    final view = LibraryView(ViewKind.versions, versionsOf: track.id);
    if (view == _view && _appliedQuery.isEmpty && _source == null) {
      _onVersionListChanged();
      return;
    }
    _places.leave(_here);
    _showList(view, '', null);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  void _watchVersions(Track row, VersionList list) {
    _versionsRow = row;
    if (identical(list, _versionList)) return;
    _versionList?.removeListener(_onVersionListChanged);
    _versionList = list..addListener(_onVersionListChanged);
  }

  /// New uploads or lengths came in: the place follows when on screen.
  void _onVersionListChanged() {
    if (_view.kind != ViewKind.versions) return;
    _rebuildBase();
    _applySearch();
    notifyListeners();
  }

  /// The rows of the versions place: VK's file for the song first, then
  /// the upload that plays instead of it, then the rest by how close their
  /// listed length is to the song's. The order stays put while lengths are
  /// measured, so rows do not jump under the pointer.
  List<Track> _versionSongs() {
    final versions = this.versions;
    final rowId = _view.versionsOf;
    final row = rowId == null ? null : _byId[rowId] ?? _versionsRow;
    if (versions == null || row == null) return const [];
    if (_versionList == null || _versionList!.trackId != row.id) {
      _watchVersions(row, versions.listOf(row, null));
    }
    _versionsRow = row;
    final list = _versionList!;
    final chosen = versions.choiceFor(row)?.fileKey;
    final others = [
      for (final upload in list.uploads)
        if (upload.key != chosen) upload,
    ];
    // Dart's sort is not stable: the found order breaks ties.
    final order = {for (final (i, v) in others.indexed) v.key: i};
    others.sort((a, b) {
      final byLength = (a.listedSec - row.durationSec).abs().compareTo(
        (b.listedSec - row.durationSec).abs(),
      );
      return byLength != 0 ? byLength : order[a.key]! - order[b.key]!;
    });
    final shown = [
      ?list.current,
      ...list.uploads.where((upload) => upload.key == chosen),
      ...others,
    ];
    _versionOfRow.clear();
    final tracks = <Track>[];
    for (final version in shown) {
      final track = versions.versionTrack(row, version);
      _versionOfRow[track.id] = version;
      tracks.add(track);
    }
    return tracks;
  }

  /// The full lists of albums opened in this run, oldest first, so that
  /// going back to one does not ask VK again. A few are kept: each holds its
  /// songs.
  final _albumLists = <AlbumRef, List<AlbumSong>>{};
  static const _albumListsKept = 8;

  /// Albums whose full list is being asked for, and why the last ask of an
  /// album failed.
  final _albumsLoading = <AlbumRef>{};
  final _albumFailures = <AlbumRef, String>{};

  SearchIndex _index;
  List<Track> _all;
  late Map<int, Track> _byId;

  /// The songs the user removed from the library (LibraryStore.loadRemoved):
  /// History and Stacks still show their entries (plan 06, C5). Favorites
  /// does not: it is part of the library; the mark stays for an Undo.
  /// Read on first need after each [replaceTracks].
  final List<Track> Function()? removedSongs;
  Map<int, Track>? _removedById;

  /// The song an entry of History or a Stack points at: a listed song, or
  /// one the user removed.
  Track? _entryTrack(int id) {
    final listed = _byId[id];
    if (listed != null) return listed;
    final removed = _removedById ??= {
      for (final track in removedSongs?.call() ?? const <Track>[])
        track.id: track,
    };
    return removed[id];
  }

  LibraryView _view = LibraryView.songs;

  /// Library id of the source the lists are filtered to; null for all.
  int? _source;

  /// The view's songs before searching (null for Songs: the whole library),
  /// with History or Stack entry ids alongside when the view has entries.
  List<Track>? _base;
  List<int>? _baseEntryIds;

  List<Track> _visible;
  List<int>? _visibleEntryIds;
  String _appliedQuery = '';

  /// Previous and next places, for going back and forward.
  final _places = PlaceHistory();

  /// The list the playing song was started from.
  Place? _playedFrom;

  /// Time the last search itself took, for the benchmark.
  Duration lastQueryTime = Duration.zero;

  final searchText = TextEditingController();
  final scroll = ScrollController();

  /// Typing on the list jumps to a song. Any change of the rows ends a jump,
  /// since it holds a row number.
  late final jump = TypeJump(rows: () => _visible, reveal: _revealRow);

  /// The songs picked in this list (plan 11 F3). Going to another list
  /// clears them; a new search keeps them.
  final picks = SongPicks();

  /// Called after [replaceTracks] with the new version's lookup, so lists
  /// kept elsewhere (the play list) can take over its songs and the old
  /// version can be freed.
  void Function(Track? Function(int id) find)? onTracksReplaced;

  /// The album of a song outside the library that [albums] does not know:
  /// a song VK found in search (CatalogSearch.albumOfFound sets it, C4b).
  AlbumRef? Function(Track track)? outsideAlbumOf;

  /// The library's song that an album's VK song is anywhere in the library
  /// (same key, the same recording, or the same name and length, as + and
  /// its check decide), or null. CatalogSearch sets it. The album place
  /// shows that song as the user's own row even when the user's upload is
  /// tied to no album or another one (user, 2026-11-21: 4 "in your library"
  /// while 7 more rows had a check).
  Track? Function(AlbumSong song)? albumSongCopyOf;

  /// Rows the list shows above the first song (the own songs' header in
  /// search, CatalogSearch sets it, C4d), so a row is scrolled to its
  /// real place.
  int Function()? countRowsAbove;
  int get rowsAbove => countRowsAbove?.call() ?? 0;

  /// Where song row [index] starts in the list when headings of another
  /// height stand among the rows (the phone's search with its Artists and
  /// headings, plan 17 B9; History's days, B11); the screen sets it while
  /// it shows them. Null counts [rowsAbove] rows above rows of [rowExtent].
  double Function(int index)? rowOffset;
  double _rowTop(int index) =>
      rowOffset?.call(index) ?? (index + rowsAbove) * rowExtent;

  /// The height of one song row in the shown layout: [rowHeight], or
  /// [phoneRowHeight] in the phone's new layout, whose frame sets it.
  /// Scrolling to a song and typing to jump count rows with it.
  double rowExtent = rowHeight;

  /// Makes the songs seen before a row is scrolled to: unfolds folded own
  /// songs in search (CatalogSearch). Returns whether it changed the list,
  /// which then scrolls after its next layout.
  bool Function()? unfoldForReveal;

  List<Track> get all => _all;
  LibraryView get view => _view;

  /// Library id of the source the lists are filtered to; null for all.
  int? get sourceFilter => _source;

  /// The song with library id [id], if it is in the library.
  Track? byId(int id) => _byId[id];

  /// Songs of the view before searching.
  int get viewCount => _base?.length ?? _all.length;

  /// Songs of the view matching the search, in the view's order.
  List<Track> get visible => _visible;

  /// History or Stack entry id of the visible row [index], for views where
  /// a song can appear more than once; null otherwise.
  int? entryIdAt(int index) => _visibleEntryIds?[index];

  /// The album [track] is from, if it can be opened. A row of the versions
  /// place opens its upload's album, through the account of the song whose
  /// versions are shown.
  AlbumRef? albumOf(Track track) {
    final version = versionOf(track);
    if (version == null) {
      final album = albums?.albumOf(track);
      if (album != null || track.inLibrary) return album;
      return vkLists?.albumOf(track) ?? outsideAlbumOf?.call(track);
    }
    // VK's file for the song is the song's own: its album as the list shows.
    final row = _versionsRow;
    if (version.isCurrentFile && row != null) return albums?.albumOf(row);
    final title = version.album;
    if (title == null || title.isEmpty) return null;
    // Without VK's link only the library's songs of the album would show,
    // and the library rarely has an upload's album: an empty place.
    final key = version.albumKey;
    if (key == null) return null;
    return AlbumRef(
      title: title,
      artist: version.artist,
      link: (
        sourceId: track.sourceId,
        key: key,
        accessKey: version.albumAccessKey,
      ),
    );
  }

  /// Opens the album [track] is from, as a new place: its songs in the
  /// library at once, and the rest once its source lists them. The search
  /// stays with the place that is left; the account chosen in the pills is
  /// kept (plan 12: one choice everywhere).
  void openAlbum(Track track) {
    final album = albumOf(track);
    if (album == null) return;
    final view = LibraryView(ViewKind.album, album: album);
    if (view == _view && _appliedQuery.isEmpty) return;
    // Opening an album whose list failed asks again; Back and Forward to it
    // do not.
    _albumFailures.remove(album);
    _places.leave(_here);
    _showList(view, '', _source);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  /// Opens the album [album] as a new place, as [openAlbum] does for a
  /// song's album: a release on an artist's page (plan 09, R11).
  void openAlbumRef(AlbumRef album) {
    final view = LibraryView(ViewKind.album, album: album);
    if (view == _view && _appliedQuery.isEmpty) return;
    _albumFailures.remove(album);
    _places.leave(_here);
    _showList(view, '', _source);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  /// Opens the page of the artist [key] (LibraryView.artist) as a new
  /// place. The search stays with the place left; the account chosen in
  /// the pills is kept (plan 12: one choice everywhere).
  void openArtist(String key) {
    final view = LibraryView(ViewKind.artist, artist: key);
    if (view == _view && _appliedQuery.isEmpty) return;
    _places.leave(_here);
    _showList(view, '', _source);
  }

  /// Opens the artist [key]'s library songs as a song list ("Show all").
  void openArtistSongs(String key) {
    final view = LibraryView(ViewKind.artistSongs, artist: key);
    if (view == _view && _appliedQuery.isEmpty) return;
    _places.leave(_here);
    _showList(view, '', _source);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  /// Opens a recommended list (plan 07) as a new place: its songs at once
  /// when they are at hand, else once VK lists them.
  void openList(AlbumRef list) {
    final view = LibraryView(ViewKind.vkList, album: list);
    final cached = vkLists?.cached(list);
    if (cached != null) _albumLists[list] = cached;
    if (view == _view && _appliedQuery.isEmpty) {
      listChanged(list);
      return;
    }
    _albumFailures.remove(list);
    _places.leave(_here);
    _showList(view, '', _source);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  /// The songs of the recommended list [list] changed (VK Mix played on,
  /// VK gave more similar songs): the place shows them if it is open.
  void listChanged(AlbumRef list) {
    final cached = vkLists?.cached(list);
    if (cached == null) return;
    _albumLists[list] = cached;
    if (_view.kind != ViewKind.vkList || _view.album != list) return;
    _rebuildBase();
    _applySearch();
    notifyListeners();
  }

  /// The songs of VK lists changed at their source (the playlists after a
  /// sync): every list [which] picks that was opened in this run takes its
  /// new songs, so Back to it shows them too; one its source no longer has
  /// is dropped, and asked again (and told why) when it shows. The open
  /// one shows the change.
  void listsChanged(bool Function(AlbumRef list) which) {
    var openChanged = false;
    for (final list in [..._albumLists.keys]) {
      if (!which(list)) continue;
      final cached = vkLists?.cached(list);
      if (cached == null) {
        _albumLists.remove(list);
      } else {
        _albumLists[list] = cached;
      }
      if (_view.kind == ViewKind.vkList && _view.album == list) {
        openChanged = true;
      }
    }
    if (!openChanged) return;
    _rebuildBase();
    _applySearch();
    notifyListeners();
  }

  /// Opens the report of [year] as a new place (from Stats; Back returns).
  void openYearReport(int year) {
    final view = LibraryView(ViewKind.yearReport, year: year);
    if (view == _view) return;
    _places.leave(_here);
    _showList(view, '', null);
  }

  /// Opens Stats' full top lists as a new place (the phone's "See all";
  /// Back returns to Stats).
  void openStatsTop() {
    if (_view.kind == ViewKind.statsTop) return;
    _places.leave(_here);
    _showList(const LibraryView(ViewKind.statsTop), '', null);
  }

  /// Opens the Lyrics place (Back returns), or closes it when it is open:
  /// the mic button (plan 10).
  void toggleLyrics() {
    if (!_view.showsLyrics) {
      _places.leave(_here);
      _showList(const LibraryView(ViewKind.lyrics), '', _source);
      return;
    }
    // Back past every Lyrics place (a search typed there made another).
    var here = _here;
    Place? before;
    while (true) {
      before = _places.back(here);
      if (before == null || !before.view.showsLyrics) break;
      here = before;
    }
    if (before == null) {
      showView(LibraryView.songs);
    } else {
      _showPlace(before);
    }
  }

  /// Opens the chooser of every source's lyrics for the playing song, from
  /// the Lyrics place (Back returns there; plan 10, E2).
  void openLyricsChoices() {
    if (_view.kind == ViewKind.lyricsChoices) return;
    _places.leave(_here);
    _showList(const LibraryView(ViewKind.lyricsChoices), '', _source);
  }

  /// Opens the lyrics editor for the playing song, from the Lyrics place
  /// (Back returns there; plan 10, I2g).
  void openLyricsEdit() {
    if (_view.kind == ViewKind.lyricsEdit) return;
    _places.leave(_here);
    _showList(const LibraryView(ViewKind.lyricsEdit), '', _source);
  }

  /// Shows the report of [year] in place of the one shown (its arrows):
  /// Back still returns to where the report was opened from.
  void showYearReport(int year) {
    if (_view.kind != ViewKind.yearReport) return openYearReport(year);
    _showList(LibraryView(ViewKind.yearReport, year: year), '', null);
  }

  /// What the open album's heading says; null when no album is shown.
  AlbumStatus? get albumStatus {
    final album = _view.album;
    if (!_view.listsVkSongs || album == null) return null;
    final base = _base ?? const <Track>[];
    final inLibrary = base.where((track) => track.inLibrary).length;
    if (_listOf(album) != null) {
      return (load: AlbumLoad.loaded, reason: null, inLibrary: inLibrary);
    }
    if (_albumsLoading.contains(album)) {
      return (load: AlbumLoad.loading, reason: null, inLibrary: inLibrary);
    }
    return (
      load: AlbumLoad.failed,
      reason: _albumFailures[album],
      inLibrary: inLibrary,
    );
  }

  /// The songs of [album]. Once its full list is in: in the album's order,
  /// the library's own song in place of each one it has, then the library's
  /// songs the list does not name (another version, a copy VK put in the
  /// album). Until then: the library's songs, and the full list is asked for
  /// unless the last ask failed: the rebuild after a failure lands here too,
  /// and must not ask VK again and again.
  List<Track> _albumSongs(AlbumRef album) {
    _albumEntryIds = null;
    final catalog = _catalogOf(_view);
    if (catalog == null) return const [];
    final libraryIds = catalog.libraryIds(album);
    final listed = _listOf(album);
    _albumCovers = const {};
    if (listed == null) {
      if (!_albumFailures.containsKey(album)) _fetchAlbum(album);
      return [for (final id in libraryIds) ?_byId[id]];
    }
    if (catalog is ListCatalog) {
      if (keepsEveryEntry?.call(album) ?? false) {
        _albumEntryIds = [for (final song in listed) song.track.id];
        return [for (final song in listed) _ownOrOutside(catalog, song)];
      }
      return _listSongs(catalog, listed);
    }
    final matched = _matchAlbum(catalog, libraryIds, listed, source: _source);
    _albumCovers = matched.covers;
    return matched.tracks;
  }

  /// An album's rows once VK's list [listed] is in: in the album's order,
  /// the library's own song in place of each one it has (also a copy tied
  /// to no album or another one), then the library's songs of the album the
  /// list does not name; with each own song the album song whose cover its
  /// row shows. [source]: the source chip on, if any. The album place and
  /// the artist page's album cards count the same rows.
  ({List<Track> tracks, Map<int, Track> covers}) _matchAlbum(
    AlbumCatalog catalog,
    List<int> libraryIds,
    List<AlbumSong> listed, {
    required int? source,
  }) {
    final byTrackId = catalog.libraryIdsByVkTrackId([
      for (final song in listed) ?song.vkTrackId,
    ]);
    bool closeLength(Track a, Track b) =>
        (a.durationSec - b.durationSec).abs() <= sameSongLengthTolerance;
    // The library's song with an album song's track id takes its row only
    // when the length agrees: VK reuses one id for other songs (C4e, seen
    // on real VK), as FoundMatcher also checks.
    Track? ownByTrackId(AlbumSong song) {
      final own = _byId[byTrackId[song.vkTrackId]];
      return own != null && closeLength(own, song.track) ? own : null;
    }

    // VK leaves track_id out on some album songs: the library's songs of
    // this album the track ids did not place are matched by name and a
    // length within 2 s instead, as + does (FoundMatcher). Without this a
    // song added from the album would show twice: its album row and the
    // copy at the end (C4).
    final placed = {for (final song in listed) ?ownByTrackId(song)?.id};
    final byText = <String, List<Track>>{};
    for (final id in libraryIds) {
      final track = _byId[id];
      if (track == null || placed.contains(id)) continue;
      (byText[songMatchText(track.artist, track.title)] ??= []).add(track);
    }
    Track? sameSongOf(Track song) {
      final candidates = byText[songMatchText(song.artist, song.title)];
      if (candidates == null) return null;
      for (final (i, track) in candidates.indexed) {
        if (closeLength(track, song)) return candidates.removeAt(i);
      }
      return null;
    }

    // Last, the library's copy anywhere else (another upload, often with
    // no album), as the row's check finds it. Rules (Codex review
    // 2026-11-21):
    // - a copy no album row shows yet, each copy for one album song only;
    //   when several songs find one copy, the song that is that very
    //   upload (same key) wins, else the first in the album's order;
    // - not a copy gone from VK without stored audio: the album's upload
    //   still streams;
    // - with a source chip on, only that source's copy, so the song does
    //   not drop out of the filtered album.
    final placedHere = {...placed, for (final id in libraryIds) id};
    final copyOf = <AlbumSong, Track>{};
    for (final song in listed) {
      if (ownByTrackId(song) != null) continue;
      final found = albumSongCopyOf?.call(song);
      final copy = found == null ? null : _byId[found.id];
      if (copy == null || placedHere.contains(copy.id)) continue;
      if (copy.isGone && copy.localPath == null) continue;
      if (source != null && !copy.isFrom(source)) continue;
      copyOf[song] = copy;
    }
    final copyWinner = <int, AlbumSong>{};
    for (final MapEntry(key: song, value: copy) in copyOf.entries) {
      final had = copyWinner[copy.id];
      final exact = song.track.sourceKey == copy.sourceKey;
      if (had == null || exact && had.track.sourceKey != copy.sourceKey) {
        copyWinner[copy.id] = song;
      }
    }
    // Ids of album songs a copy stands for: VK listing the same entry
    // twice shows it once, as before.
    final standsFor = <int>{};
    Track? copyElsewhere(AlbumSong song) {
      final copy = copyOf[song];
      if (copy == null || copyWinner[copy.id] != song) return null;
      standsFor.add(song.track.id);
      return copy;
    }

    final shown = <int>{};
    final tracks = <Track>[];
    final covers = <int, Track>{};
    Track? firstCover;
    for (final song in listed) {
      final own =
          ownByTrackId(song) ?? sameSongOf(song.track) ?? copyElsewhere(song);
      if (own == null && standsFor.contains(song.track.id)) continue;
      final track = own ?? song.track;
      if (!shown.add(track.id)) continue;
      tracks.add(track);
      if (!song.track.hasCover) continue;
      firstCover ??= song.track;
      if (own != null) covers[own.id] = song.track;
    }
    for (final id in libraryIds) {
      final track = _byId[id];
      if (track == null || !shown.add(id)) continue;
      tracks.add(track);
      if (firstCover != null) covers[id] = firstCover;
    }
    return (tracks: tracks, covers: covers);
  }

  // ---- Album cards of an artist page ----

  /// VK's lists of the albums on an artist page's cards, asked in the
  /// background so each card counts your songs as the album place does
  /// (user, 2026-11-21: the tile said 4 for an album the place showed 11
  /// of). Kept apart from [_albumLists], and more of them: an album list
  /// is small.
  final _cardLists = <AlbumRef, List<AlbumSong>>{};
  static const _cardListsKept = 60;

  /// Cards still to ask, one at a time; a card whose ask failed is not
  /// asked again in this run.
  var _cardQueue = <AlbumRef>[];
  var _cardsRunning = false;
  final _cardFailed = <AlbumRef>{};

  /// Counted rows of each card, while the library stays the same.
  final _cardCounts = <AlbumRef, int>{};
  List<Track>? _cardCountsOf;

  List<AlbumSong>? _listOf(AlbumRef album) =>
      _albumLists[album] ?? _cardLists[album];

  /// How many of [album]'s songs the library has, counted as its place
  /// counts them (copies with no album too, no source chip); null until
  /// VK's list of it is in.
  int? albumCardCount(AlbumRef album) {
    final catalog = albums;
    final listed = _listOf(album);
    if (catalog == null || listed == null) return null;
    if (!identical(_cardCountsOf, _all)) {
      _cardCounts.clear();
      _cardCountsOf = _all;
    }
    return _cardCounts[album] ??= _matchAlbum(
      catalog,
      catalog.libraryIds(album),
      listed,
      source: null,
    ).tracks.where((track) => track.inLibrary).length;
  }

  /// The songs of [album] in the order its place lists them, for a card's
  /// Play (user, 2026-11-21: Play on an album card plays the whole album).
  /// VK's list of it is asked first when it is not in yet; when VK cannot
  /// list it, the library's songs of it.
  Future<List<Track>> albumPlaySongs(AlbumRef album) async {
    final catalog = albums;
    if (catalog == null) return const [];
    var listed = _listOf(album);
    if (listed == null && catalog.canFetch(album)) {
      try {
        listed = await catalog.fetch(album);
        _cardLists[album] = listed;
        if (_cardLists.length > _cardListsKept) {
          _cardLists.remove(_cardLists.keys.first);
        }
        _cardFailed.remove(album);
        if (!_disposed) notifyListeners();
      } catch (_) {
        listed = null;
      }
    }
    final libraryIds = catalog.libraryIds(album);
    if (listed == null) return [for (final id in libraryIds) ?_byId[id]];
    return _matchAlbum(catalog, libraryIds, listed, source: null).tracks;
  }

  /// Asks VK for the lists of [cards] that are not in yet, one after
  /// another in the background, in place of what was still waiting from
  /// another page. Each list that comes in redraws the cards.
  void askAlbumCards(List<AlbumRef> cards) {
    final catalog = albums;
    if (catalog == null) return;
    _cardQueue = [
      for (final album in cards)
        if (_listOf(album) == null &&
            !_cardFailed.contains(album) &&
            catalog.canFetch(album))
          album,
    ];
    if (!_cardsRunning) unawaited(_runAlbumCards());
  }

  /// The artist page closed: the cards not asked yet are dropped. One
  /// already asked comes in and is kept; the next visit asks only the
  /// missing ones.
  void stopAlbumCards() => _cardQueue = [];

  Future<void> _runAlbumCards() async {
    _cardsRunning = true;
    try {
      while (_cardQueue.isNotEmpty && !_disposed) {
        final album = _cardQueue.removeAt(0);
        final catalog = albums;
        if (catalog == null || _listOf(album) != null) continue;
        try {
          final songs = await catalog.fetch(album);
          _cardLists[album] = songs;
          if (_cardLists.length > _cardListsKept) {
            _cardLists.remove(_cardLists.keys.first);
          }
        } catch (_) {
          _cardFailed.add(album);
          continue;
        }
        if (!_disposed) notifyListeners();
      }
    } finally {
      _cardsRunning = false;
    }
  }

  /// The songs of a recommended list in its order, the library's own song
  /// in place of each one it has (same key, the same VK recording, or the
  /// same name and length: [ListCatalog.libraryCopyOf]), each song once.
  /// Every row keeps its own cover and album.
  List<Track> _listSongs(ListCatalog catalog, List<AlbumSong> listed) {
    final shown = <int>{};
    return [
      for (final song in listed)
        if (_ownOrOutside(catalog, song) case final track
            when shown.add(track.id))
          track,
    ];
  }

  Track _ownOrOutside(ListCatalog catalog, AlbumSong song) {
    final own = catalog.libraryCopyOf(song);
    return own == null ? song.track : _byId[own.id] ?? song.track;
  }

  AlbumCatalog? _catalogOf(LibraryView view) =>
      view.kind == ViewKind.vkList ? vkLists : albums;

  /// The VK track id of [track], a song of the open album that the library
  /// does not have, as VK's album list gave it; null when there is none.
  /// The added copy keeps it, so the album finds the copy as its own (C4).
  int? albumVkTrackIdOf(Track track) {
    final album = _view.album;
    if (!_view.listsVkSongs || album == null) return null;
    for (final song in _listOf(album) ?? const <AlbumSong>[]) {
      if (song.track.id == track.id) return song.vkTrackId;
    }
    return null;
  }

  /// Library songs of the album on screen, each with the album song whose
  /// cover its row shows. Set when the album's VK list is in.
  Map<int, Track> _albumCovers = const {};

  /// [track] as its row in the current place shows it. In an album's place
  /// every row shows the album's cover and the album's name, the user's own
  /// songs too (user, 2026-11-07 for covers, 2026-11-08 for names): their
  /// copy is often tied to a single or a compilation. Everywhere else, and
  /// in the player, a song keeps its own cover and album.
  Track rowCover(Track track) {
    if (_view.kind != ViewKind.album) return track;
    final cover = _albumCovers[track.id];
    final name = _view.album?.title;
    final renamed = name != null && track.album != name;
    if (cover == null && !renamed) return track;
    return track.withCoversOf(cover ?? track, album: renamed ? name : null);
  }

  /// Asks the album's source for its full list, unless it is on its way or
  /// there is nothing to ask. The list shows when it arrives, if the album
  /// is still on screen.
  void _fetchAlbum(AlbumRef album) {
    final catalog = _catalogOf(_view);
    if (catalog == null || _albumsLoading.contains(album)) return;
    if (!catalog.canFetch(album)) {
      _albumFailures[album] = album.link == null
          ? 'only your songs: the next sync links this album to VK'
          : 'only your songs: log in to the account it came from';
      return;
    }
    _albumsLoading.add(album);
    _albumFailures.remove(album);
    catalog
        .fetch(album)
        .then(
          (songs) {
            _albumLists[album] = songs;
            if (_albumLists.length > _albumListsKept) {
              _albumLists.remove(_albumLists.keys.first);
            }
          },
          onError: (Object error) {
            _albumFailures[album] = error is AlbumNotListed
                ? error.reason
                : 'VK did not list the album';
          },
        )
        .whenComplete(() {
          _albumsLoading.remove(album);
          if (_disposed || _view.album != album) return;
          _rebuildBase();
          _applySearch();
          jump.clear();
          notifyListeners();
        });
  }

  /// Switches the list to [view] and scrolls to its top.
  void showView(LibraryView view) {
    if (view != _view) {
      _places.leave(_here);
      picks.clear();
    }
    _view = view;
    _writeSetting?.call(viewSetting, _encodeView(view));
    _rebuildBase();
    _applySearch();
    jump.clear();
    if (scroll.hasClients) scroll.jumpTo(0);
    notifyListeners();
  }

  /// Filters every view to the songs of source [sourceId], or shows all
  /// sources again for null, keeping the view and the search.
  void showSource(int? sourceId) {
    if (sourceId == _source) return;
    _places.leave(_here);
    _source = sourceId;
    _writeSetting?.call(sourceSetting, sourceId?.toString());
    _rebuildBase();
    _applySearch();
    jump.clear();
    if (scroll.hasClients) scroll.jumpTo(0);
    notifyListeners();
  }

  /// Where the list is now.
  Place get _here => Place(
    view: _view,
    search: _appliedQuery,
    source: _source,
    scroll: scroll.hasClients ? scroll.offset : 0,
  );

  /// Remembers the list on screen as the one the song being started comes
  /// from, for [goToSong]. Saved, since the song comes back in the next run.
  ///
  /// A list played from a page without opening it (a card's Play on For you
  /// or Playlists) passes its [view].
  void notePlayedFrom({LibraryView? view}) {
    // A page's play keeps the account chosen: going to the song must not
    // switch the pills (plan 12).
    final from = view == null
        ? Place(view: _view, search: _appliedQuery, source: _source)
        : Place(view: view, search: '', source: _source);
    if (_playedFrom == from) return;
    _playedFrom = from;
    _writeSetting?.call(
      playedFromSetting,
      '${_encodeView(from.view)}\n${from.search}\n${from.source ?? ''}',
    );
  }

  /// Goes to [track]'s row in the list it was played from and outlines it;
  /// when that list no longer has it, in All songs. With a song repeated in
  /// the list, [listRow] (its row when it started) tells which one it is.
  ///
  /// A song outside the library (from an album) is only in the album's list.
  void goToSong(Track track, {int? listRow}) {
    final from =
        _playedFrom ?? const Place(view: LibraryView.songs, search: '');
    final inLibrary = byId(track.id) != null;
    if (!inLibrary && !from.view.listsOutside) return;
    final here = _here;
    _showList(from.view, from.search, from.source);
    var row = _rowOf(track, listRow);
    if (row == null && inLibrary) {
      _showList(LibraryView.songs, '', null);
      row = _rowOf(track, listRow);
    }
    if (row == null) return;
    final sameList =
        _view == here.view &&
        _appliedQuery == here.search &&
        _source == here.source;
    // Only the outline changes then, which is not a place to come back from.
    if (!sameList || !_rowInSight(row)) _places.leave(here);
    jump.mark(row);
    // Scroll offsets of another list only hold after its layout.
    final target = row;
    if (sameList) {
      _revealRow(target);
    } else {
      _afterLayout(() => _revealRow(target));
    }
  }

  /// Whether [goBack] has somewhere to go: a place before this one, or
  /// Artists from an artist's page reopened from the last run.
  bool get canGoBack =>
      _places.canGoBack ||
      _view.kind == ViewKind.artist ||
      _view.kind == ViewKind.artistSongs;

  /// Goes to [view] searched for [search] as a new place, remembering the
  /// place left even when only the search differs: the phone's tabs, where
  /// Search and Library both show the songs (plan 14 C2).
  void goTo(LibraryView view, {String search = ''}) {
    if (view == _view && search == _appliedQuery) return;
    _places.leave(_here);
    _showList(view, search, _source);
    if (scroll.hasClients) scroll.jumpTo(0);
  }

  /// Goes to the previous place, if there is one. An artist's page or songs
  /// reopened from the last run have none: Back goes to Artists then.
  void goBack() {
    final place = _places.back(_here);
    if (place == null &&
        (_view.kind == ViewKind.artist || _view.kind == ViewKind.artistSongs)) {
      showView(const LibraryView(ViewKind.artists));
      return;
    }
    _showPlace(place);
  }

  /// Goes to the next place, if going back left one.
  void goForward() => _showPlace(_places.forward(_here));

  void _showPlace(Place? place) {
    if (place == null) return;
    // A place filtered to a source that left shows all sources.
    _showList(
      place.view,
      place.search,
      _filterSourceValid(place.source) ? place.source : null,
    );
    jump.clear();
    _afterLayout(() {
      if (!scroll.hasClients) return;
      final position = scroll.position;
      scroll.jumpTo(
        place.scroll.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    });
  }

  /// Shows the list of [view] filtered by [search] and to [source], unless it
  /// is on screen. The search box follows, without counting as a new search.
  void _showList(LibraryView view, String search, int? source) {
    if (view == _view && search == _appliedQuery && source == _source) return;
    if (view != _view) picks.clear();
    _view = view;
    _writeSetting?.call(viewSetting, _encodeView(view));
    if (source != _source) {
      _source = source;
      _writeSetting?.call(sourceSetting, source?.toString());
    }
    _appliedQuery = search;
    searchText.value = TextEditingValue(
      text: search,
      selection: TextSelection.collapsed(offset: search.length),
    );
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// The visible row of [track]: row [listRow] if that is the song, else its
  /// first row, else null.
  int? _rowOf(Track track, int? listRow) {
    if (listRow != null &&
        listRow >= 0 &&
        listRow < _visible.length &&
        _visible[listRow].id == track.id) {
      return listRow;
    }
    final row = _visible.indexWhere((t) => t.id == track.id);
    return row < 0 ? null : row;
  }

  void _afterLayout(VoidCallback action) =>
      WidgetsBinding.instance.addPostFrameCallback((_) => action());

  /// Whether row [index] is fully on screen.
  bool _rowInSight(int index) {
    if (!scroll.hasClients) return false;
    final position = scroll.position;
    final top = _rowTop(index);
    return top >= position.pixels &&
        top + rowExtent <= position.pixels + position.viewportDimension;
  }

  /// Scrolls row [index] into view: not at all if it is fully visible, else
  /// to a third of the way down, with the rows above it for orientation.
  void _revealRow(int index) {
    if (unfoldForReveal?.call() ?? false) {
      _afterLayout(() => _revealRow(index));
      return;
    }
    if (!scroll.hasClients || _rowInSight(index)) return;
    final position = scroll.position;
    scroll.jumpTo(
      (_rowTop(index) - position.viewportDimension / 3).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  /// A new search, not more or fewer letters of the same one. The first and
  /// the last letter count: those start and leave a search.
  bool _isNewSearch(String old, String query) =>
      old.isEmpty ||
      query.isEmpty ||
      !(old.startsWith(query) || query.startsWith(old));

  void _onSearchChanged() {
    final query = searchText.text;
    if (query == _appliedQuery) return;
    if (_view.showsLyrics && query.isNotEmpty) {
      // Lyrics shows no list: a search there leaves for the songs it finds
      // (Back returns to Lyrics), as in Spotify.
      _places.leave(_here);
      _view = LibraryView.songs;
      picks.clear();
      _writeSetting?.call(viewSetting, _encodeView(_view));
      _rebuildBase();
    } else if (_isNewSearch(_appliedQuery, query)) {
      _places.leave(_here);
    }
    _appliedQuery = query;
    final clock = Stopwatch()..start();
    _applySearch();
    lastQueryTime = clock.elapsed;
    jump.clear();
    if (scroll.hasClients) scroll.jumpTo(0);
    notifyListeners();
  }

  /// History or Stacks changed: refresh when one of them is shown.
  void _onSourceChanged() {
    final favoriteChip =
        _view.kind == ViewKind.songs &&
        filters?.filter.ruleFor(FilterField.favorite) != null;
    if (_view.kind == ViewKind.favorites || favoriteChip) {
      final before = _base;
      _rebuildBase();
      if (_sameSongs(before, _base)) {
        _base = before;
        return;
      }
      _applySearch();
      jump.clear();
      notifyListeners();
      return;
    }
    if (!_view.hasEntries) return;
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// Stored audio changed: the view on screen may gain or lose songs. Saves
  /// starting and ending also land here without changing its rows, and those
  /// must not end a jump. A new mark on a row is the list's own business: it
  /// listens to the storage itself.
  void _onStorageChanged() {
    _storedChanges++;
    final offlineChip =
        _view.kind == ViewKind.songs &&
        filters?.filter.ruleFor(FilterField.offline) != null;
    final offlineMode = offline?.on ?? false;
    if (!_view.listsStorage && !offlineChip && !offlineMode) return;
    final before = _base;
    _rebuildBase();
    if (_sameSongs(before, _base)) {
      _base = before;
      // Pages without a song list (Artists, an artist, Playlists) build
      // their own from what is stored while offline mode is on.
      if (offlineMode && _view.isPage) notifyListeners();
      return;
    }
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// Offline mode turned on or off (plan 20): the view keeps only the songs
  /// that play without internet, or shows all of them again.
  void _onOfflineChanged() {
    final on = offline?.on ?? false;
    if (on == _offlineApplied) return;
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// Counts changes of stored audio, so lists built from what is stored
  /// (the Artists of offline mode) know when to build again.
  int get storedChanges => _storedChanges;
  int _storedChanges = 0;

  /// Whether the view on screen was built with offline mode on.
  bool _offlineApplied = false;

  /// Whether [a] and [b] are the same songs in the same order.
  static bool _sameSongs(List<Track>? a, List<Track>? b) {
    if (a == null || b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  /// The songs whose stored state passes [keep], in library order.
  List<Track> _storedSongs(bool Function(StoredState state) keep) {
    final storage = this.storage;
    return [
      for (final track in _all)
        if (keep(
          storage?.stateOf(track) ??
              (path: track.localPath, pinned: track.pinned),
        ))
          track,
    ];
  }

  void _rebuildBase() {
    _baseEntryIds = null;
    switch (_view.kind) {
      case ViewKind.songs:
        final filters = this.filters;
        _filtersGeneration = filters?.generation ?? -1;
        _base = filters != null && filters.active ? filters.apply(_all) : null;
      case ViewKind.favorites:
        _base = [
          for (final favorite in collections?.favorites ?? const <Favorite>[])
            ?_byId[favorite.trackId],
        ];
      case ViewKind.downloads:
        _base = _storedSongs((state) => state.path != null && state.pinned);
      case ViewKind.stored:
        _base = _storedSongs((state) => state.path != null);
      case ViewKind.changed:
        _base = _changedSongs();
      case ViewKind.history || ViewKind.stack:
        final collections = this.collections;
        final entries =
            collections == null ||
                (_view.kind == ViewKind.stack && _view.stackId == null)
            ? const <({int id, int trackId})>[]
            : _view.kind == ViewKind.history
            ? [
                for (final e in collections.history())
                  (id: e.id, trackId: e.trackId),
              ]
            : [
                for (final e in collections.stackEntries(_view.stackId!))
                  (id: e.id, trackId: e.trackId),
              ];
        final tracks = <Track>[];
        final ids = <int>[];
        for (final entry in entries) {
          final track = _entryTrack(entry.trackId);
          if (track == null) continue;
          tracks.add(track);
          ids.add(entry.id);
        }
        _base = tracks;
        _baseEntryIds = ids;
      case ViewKind.album || ViewKind.vkList:
        final album = _view.album;
        _base = album == null ? const [] : _albumSongs(album);
        _baseEntryIds = _albumEntryIds;
      case ViewKind.versions:
        _base = _versionSongs();
      case ViewKind.artistSongs:
        final key = _view.artist;
        _base = key == null
            ? const []
            : artistSongsOf?.call(key) ?? const <Track>[];
      case ViewKind.artists ||
          ViewKind.artist ||
          ViewKind.playlists ||
          ViewKind.stats ||
          ViewKind.yearReport ||
          ViewKind.statsTop ||
          ViewKind.forYou ||
          ViewKind.lyrics ||
          ViewKind.lyricsChoices ||
          ViewKind.lyricsEdit ||
          ViewKind.settings ||
          ViewKind.stacks:
        _base = const [];
    }
    _filterBaseBySource();
    _filterBaseOffline();
  }

  /// Keeps only the songs that play without internet while offline mode is
  /// on (plan 20), with their entry ids.
  void _filterBaseOffline() {
    final offline = this.offline;
    _offlineApplied = offline?.on ?? false;
    if (offline == null || !offline.on) return;
    final base = _base ?? _all;
    final ids = _baseEntryIds;
    final tracks = <Track>[];
    final keptIds = ids == null ? null : <int>[];
    for (var i = 0; i < base.length; i++) {
      if (!offline.playsOffline(base[i])) continue;
      tracks.add(base[i]);
      keptIds?.add(ids![i]);
    }
    _base = tracks;
    _baseEntryIds = keptIds;
  }

  /// Keeps only the songs [_source] has in the view's songs, with their entry
  /// ids; Songs then gets its own list instead of the whole library.
  void _filterBaseBySource() {
    final source = _source;
    // A VK list (a recommended list, a playlist, an artist's Popular) is
    // VK's list, the same under any choice: its pills are hidden (plan 12).
    if (source == null || _view.kind == ViewKind.vkList) return;
    final base = _base ?? _all;
    final ids = _baseEntryIds;
    final tracks = <Track>[];
    final keptIds = ids == null ? null : <int>[];
    for (var i = 0; i < base.length; i++) {
      if (!base[i].isFrom(source)) continue;
      tracks.add(base[i]);
      keptIds?.add(ids![i]);
    }
    _base = tracks;
    _baseEntryIds = keptIds;
  }

  void _applySearch() {
    final base = _base;
    // An album's songs outside the library are not in the index; an album
    // is short, so its rows are matched one by one.
    if (_view.listsOutside && base != null) {
      final words = searchWords(_appliedQuery);
      if (words.isEmpty) {
        _visible = base;
        _visibleEntryIds = _baseEntryIds;
        return;
      }
      final ids = _baseEntryIds;
      final tracks = <Track>[];
      final keptIds = ids == null ? null : <int>[];
      for (var i = 0; i < base.length; i++) {
        if (!matchesAllWords(searchTextOf(base[i]), words)) continue;
        tracks.add(base[i]);
        keptIds?.add(ids![i]);
      }
      _visible = tracks;
      _visibleEntryIds = keptIds;
      return;
    }
    final matches = _index.search(_appliedQuery);
    if (base == null) {
      _visible = matches ?? _all;
      _visibleEntryIds = null;
      return;
    }
    if (matches == null) {
      _visible = base;
      _visibleEntryIds = _baseEntryIds;
      return;
    }
    final wanted = {for (final track in matches) track.id};
    // A removed song in History or a Stack is not in the index: its row is
    // matched by its text.
    final words = searchWords(_appliedQuery);
    bool matchesRemoved(Track track) =>
        !_byId.containsKey(track.id) &&
        matchesAllWords(searchTextOf(track), words);
    final tracks = <Track>[];
    final ids = _baseEntryIds == null ? null : <int>[];
    for (var i = 0; i < base.length; i++) {
      if (!wanted.contains(base[i].id) && !matchesRemoved(base[i])) continue;
      tracks.add(base[i]);
      ids?.add(_baseEntryIds![i]);
    }
    _visible = tracks;
    _visibleEntryIds = ids;
  }

  /// Shows a new version of the library (after a sync), keeping the view,
  /// the search and the scroll position. [index] must be built from
  /// [tracks].
  void replaceTracks(List<Track> tracks, SearchIndex index) {
    _all = tracks;
    _index = index;
    _byId = {for (final track in _all) track.id: track};
    _removedById = null;
    _changedCount = null;
    // A sync may merge songs, which moves their plays and favorites to one
    // row.
    if (filters?.loaded ?? false) filters!.reload();
    collections?.reloadFavorites();
    _rebuildBase();
    _applySearch();
    jump.clear();
    picks.refresh(byId);
    notifyListeners();
    onTracksReplaced?.call(byId);
  }

  /// After a round of Your devices brought changes in (plays, favorites,
  /// Stacks, picked versions): the views that show them are read again.
  /// The listed songs and their search index stay: received changes never
  /// change them (a song this device lacks is stored as a removed row, see
  /// LibraryStore.elsewhereSong), and reading 10,000 songs again stalled
  /// the UI for 120-170 ms per round (plan 15 E1h). The caller reloads the
  /// collections, filters and versions first.
  void syncedDataChanged() {
    _removedById = null;
    _changedCount = null;
    _rebuildBase();
    _applySearch();
    jump.clear();
    notifyListeners();
  }

  /// Set by [dispose]: an album list that arrives later is dropped.
  var _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _sources?.removeListener(_onSourcesChanged);
    collections?.removeListener(_onSourceChanged);
    storage?.removeListener(_onStorageChanged);
    versions?.removeListener(_onVersionsChanged);
    filters?.removeListener(_onFiltersChanged);
    offline?.removeListener(_onOfflineChanged);
    _versionList?.removeListener(_onVersionListChanged);
    jump.dispose();
    picks.dispose();
    searchText.dispose();
    scroll.dispose();
    super.dispose();
  }
}
