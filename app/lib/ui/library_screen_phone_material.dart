part of 'library_screen.dart';

// The phone's new layout (plan 17, Design 2 the user picked on 2026-12-10,
// docs/mockups/17-phone-design/project/D2*.dc.html): Material You tonal
// surfaces, an app bar with Search and Settings, the places as scrolling top
// tabs, no bottom tab bar. Built in stages (plan 17 B4-B14); the places
// themselves are still the shared _content until their own stages.
//
// Navigation is Classic's (library_screen_phone.dart): a tab is a page of
// the library's place history, Search and Settings open over the tab they
// were opened from, and the system Back button goes back like Alt+Left.

/// The new layout's top tabs, in their order on screen: the key after
/// `chip-`, the label and the page a tap opens.
typedef _TopTab = (String key, String label, LibraryView view);

/// What the new layout's search shows (plan 17 B9, Design 2's chips):
/// artists, your songs and VK's; artists and your songs; VK's alone.
enum PhoneSearchScope { everywhere, library, vk }

/// One item of the new layout's search results: its height and how it is
/// built. Headings are shorter than song rows, so the list is told each
/// item's height rather than one for all.
typedef _SearchItem = ({double extent, Widget Function() build});

/// How many artists the search shows above the songs.
const phoneSearchArtists = 3;

/// What the new layout's History shows of its plays (plan 17 B11): each
/// play by its id, its device and whether it counts, and the user's devices
/// as Stats names them (null while sync is off: every play is this one's).
typedef _HistoryInfo = ({
  Map<int, HistoryEntry> entries,
  Map<int, ({String? device, bool counts})> details,
  StatsDevices? devices,
});

/// History's day heading: Today, Yesterday, the weekday within a week,
/// else the weekday and the date (with the year when it is another one).
String historyDayLabel(DateTime day, DateTime now) {
  final date = DateTime(day.year, day.month, day.day);
  final today = DateTime(now.year, now.month, now.day);
  // Rounded: a day with a clock change is 23 or 25 hours long.
  final ago = (today.difference(date).inHours / 24).round();
  const weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final weekday = weekdays[date.weekday - 1];
  if (ago == 0) return 'Today';
  if (ago == 1) return 'Yesterday';
  if (ago > 1 && ago < 7) return weekday;
  final year = date.year == today.year ? '' : ' ${date.year}';
  return '$weekday, ${date.day} ${months[date.month - 1]}$year';
}

/// A play's time of day, as 14:02.
String historyClock(DateTime at) =>
    '${at.hour.toString().padLeft(2, '0')}:'
    '${at.minute.toString().padLeft(2, '0')}';

extension _MaterialPhoneScreen on _LibraryScreenState {
  List<_TopTab> get _topTabs => [
    ('forYou', 'For you', const LibraryView(ViewKind.forYou)),
    ('songs', 'Songs', LibraryView.songs),
    ('favorites', 'Favorites', const LibraryView(ViewKind.favorites)),
    if (widget.artists != null)
      ('artists', 'Artists', const LibraryView(ViewKind.artists)),
    if (widget.playlists != null)
      ('playlists', 'Playlists', const LibraryView(ViewKind.playlists)),
    ('stacks', 'Stacks', const LibraryView(ViewKind.stacks)),
    ('downloads', 'Downloads', const LibraryView(ViewKind.downloads)),
    ('history', 'History', const LibraryView(ViewKind.history)),
  ];

  /// The top tab [view] lights; none for a place opened from one.
  String? _topTabOf(LibraryView view) => switch (view.kind) {
    ViewKind.forYou => 'forYou',
    ViewKind.songs => 'songs',
    ViewKind.favorites => 'favorites',
    ViewKind.artists => 'artists',
    ViewKind.playlists => 'playlists',
    ViewKind.stacks => 'stacks',
    ViewKind.downloads || ViewKind.stored || ViewKind.changed => 'downloads',
    ViewKind.history || ViewKind.stats => 'history',
    _ => null,
  };

  Widget _materialPhoneScreen(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = OwnColors.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        library,
        _fullPlayerOpen,
        _phoneSearchOpen,
        ?widget.collections,
        ?widget.sync,
      ]),
      builder: (context, _) {
        final view = library.view;
        final tab = _phoneTab;
        _phoneLastTab = tab;
        // A place opened from the search's results has its own app bar
        // with Back, as from any tab.
        final searching = _phoneSearching(view);
        final settings = view.kind == ViewKind.settings;
        // A tab's own page: the app bar and the tabs. Settings, Search and
        // places opened from a tab have Back and their name instead.
        final page = _isPhoneTabPage(view) && !settings && !searching;
        final size = MediaQuery.sizeOf(context);
        // On its side the app bar and the tabs share one line, so the
        // place keeps room for its songs.
        final sideways = size.width > size.height;
        return PopScope(
          // Back is always the app's to decide, when it comes.
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _phoneBack();
          },
          child: Stack(
            children: [
              Scaffold(
                backgroundColor: scheme.surface,
                body: SafeArea(
                  bottom: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (searching)
                        _searchAppBar(scheme)
                      else if (page && sideways)
                        SizedBox(
                          height: 56,
                          child: Row(
                            children: [
                              Expanded(child: _topTabRow(scheme, view)),
                              ..._appBarActions(),
                            ],
                          ),
                        )
                      else if (page) ...[
                        _materialAppBar(scheme),
                        SizedBox(height: 48, child: _topTabRow(scheme, view)),
                      ],
                      // Other places draw their app bar themselves, at
                      // the top of _content, with their own buttons.
                      if (page) ?_syncNote(scheme),
                      if (page && _topTabOf(view) == 'history')
                        _historySwitch(view),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, box) => _content(
                            colors,
                            showAlbum: false,
                            tight: box.maxHeight < phoneTightHeight,
                            listWidth: box.maxWidth,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                bottomNavigationBar: Column(
                  key: const ValueKey('phone-bottom'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.devices case final devices?)
                      ContinueBar(
                        devices: devices,
                        playback: widget.playback,
                        trackOf: (key) => devices.trackOf?.call(key),
                      ),
                    // Flush at the bottom, with the gesture bar's room
                    // in its tone; only that room with no song loaded.
                    TonalMiniPlayer(
                      playback: widget.playback,
                      onOpen: () => _fullPlayerOpen.value = true,
                      bottomInset: MediaQuery.paddingOf(context).bottom,
                    ),
                  ],
                ),
              ),
              if (_fullPlayerOpen.value) _phoneFullPlayer(context),
            ],
          ),
        );
      },
    );
  }

  /// Search and Settings, at the end of the app bar.
  List<Widget> _appBarActions() => [
    IconButton(
      key: const ValueKey('phone-open-search'),
      tooltip: 'Search',
      onPressed: () {
        _beforePhoneSearch = library.view;
        _goToPhoneTab(PhoneTab.search);
      },
      icon: const Icon(Icons.search),
    ),
    Padding(
      padding: const EdgeInsets.only(right: 4),
      child: IconButton(
        key: const ValueKey('phone-settings'),
        tooltip: 'Settings',
        onPressed: _openPhoneSettings,
        icon: const Icon(Icons.settings_outlined),
      ),
    ),
  ];

  /// The app's name, Search and Settings: the bar over every tab.
  Widget _materialAppBar(ColorScheme scheme) => SizedBox(
    height: 64,
    child: Row(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: KeyedSubtree(
              key: const ValueKey('phone-title'),
              child: Text(
                'Ownsemble',
                maxLines: 1,
                style: TextStyle(
                  fontSize: 22,
                  height: 28 / 22,
                  fontWeight: FontWeight.w500,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
        ..._appBarActions(),
      ],
    ),
  );

  /// Whether the search bar is on top: the Search tab's songs, not a place
  /// opened from its results.
  bool _phoneSearching(LibraryView view) =>
      _phoneTab == PhoneTab.search && view.kind == ViewKind.songs;

  /// Whether [view] has Back and its name in an app bar of its own:
  /// Settings, Lyrics, and places opened from a tab or from Search.
  bool _phonePlaceBarShown(LibraryView view) =>
      !_phoneSearching(view) &&
      (view.kind == ViewKind.settings || !_isPhoneTabPage(view));

  /// Whether the new layout draws [view]'s heading itself (plan 17 B8):
  /// the app bar of a place opened from a tab, and the line of the tab
  /// pages that have heading buttons (Artists' sort, Playlists' New).
  /// Stacks keeps the PC's.
  bool _phoneDrawsHeading(LibraryView view) {
    if (_phoneStyle != PhoneStyle.material) return false;
    if (view.kind == ViewKind.artists) return widget.artists != null;
    if (view.kind == ViewKind.playlists) return widget.playlists != null;
    // History's plays need no heading under its Played / Stats switch;
    // Stats has its period line there (B12).
    // For you has its line saying when VK's lists came (B14).
    if (view.kind == ViewKind.history ||
        view.kind == ViewKind.stats ||
        view.kind == ViewKind.forYou) {
      return true;
    }
    return _phonePlaceBarShown(view);
  }

  /// The new layout's heading of [view]: the app bar with the place's
  /// buttons (two at most as icons, the rest behind the overflow dots),
  /// then a line with the count and the list's buttons, then the line
  /// that says more about the place.
  List<Widget> _phoneHeading(
    LibraryView view, {
    required SongFilters? filters,
    required Widget? sourceChips,
    required double listWidth,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final detail = switch (view.kind) {
      // The bar's title and the page say it already.
      ViewKind.settings ||
      ViewKind.artist ||
      ViewKind.yearReport ||
      ViewKind.history ||
      ViewKind.stats ||
      ViewKind.statsTop ||
      ViewKind.artists ||
      // Its count line says where the lists come from.
      ViewKind.playlists => null,
      ViewKind.versions => _versionsDetail(),
      ViewKind.lyrics => _lyricsDetail(),
      ViewKind.lyricsChoices => _lyricsChoicesDetail(),
      ViewKind.lyricsEdit => _edit == null ? null : lyricsEditDetail(_edit!),
      // While the first lists load, the page itself says so.
      ViewKind.forYou =>
        widget.forYou?.fetchedAt == null && (widget.forYou?.refreshing ?? false)
            ? null
            : forYouDetail(widget.forYou),
      _ => _albumDetail(view),
    };
    return [
      if (_phonePlaceBarShown(view))
        _placeAppBar(scheme, view, actions: _phoneBarActions(view)),
      ?_phonePlaceLine(
        view,
        filters: filters,
        sourceChips: sourceChips,
        listWidth: listWidth,
      ),
      if (detail != null && detail.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            detail,
            key: const ValueKey('phone-place-detail'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              height: 20 / 14,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
    ];
  }

  /// The line under a place's app bar: how many songs with Filter and
  /// Shuffle on a song list (Play and Shuffle of a VK list, Add the other
  /// N of an album), the artists' count and sort, Playlists' New. Null
  /// where the place has none: Lyrics, Settings, an artist's page.
  Widget? _phonePlaceLine(
    LibraryView view, {
    required SongFilters? filters,
    required Widget? sourceChips,
    required double listWidth,
  }) {
    final artists = widget.artists;
    switch (view.kind) {
      case ViewKind.artists when artists != null:
        return _phoneListLine(
          filters: null,
          sourceChips: null,
          listWidth: listWidth,
          text: artistCountText(
            artists.shown(library.searchText.text).length,
            artists.shownIndex.length,
          ),
          trailing: [ArtistSortButtons(artists: artists, compact: true)],
          shuffle: false,
        );
      case ViewKind.playlists when widget.playlists != null:
        return _phoneListLine(
          filters: null,
          sourceChips: null,
          listWidth: listWidth,
          text: playlistsDetail(widget.playlists) ?? '',
          trailing: [
            NewPlaylistButton(
              playlists: widget.playlists!,
              onMade: library.openList,
              source: library.sourceFilter,
              compact: true,
            ),
          ],
          shuffle: false,
        );
      case ViewKind.history:
        return null;
      case ViewKind.stats || ViewKind.statsTop when library.filters != null:
        return PhonePeriodLine(filters: library.filters!, settings: _settings);
      case ViewKind.lyricsChoices:
        final found = _lyricsFoundText();
        return found == null
            ? null
            : _phoneListLine(
                filters: null,
                sourceChips: null,
                listWidth: listWidth,
                text: found,
                shuffle: false,
              );
      case ViewKind.vkList:
        return _phoneListLine(
          filters: filters,
          sourceChips: sourceChips,
          listWidth: listWidth,
          trailing: [?_listActions(view, compact: true, menu: false)],
          shuffle: false,
        );
      case ViewKind.album:
        return _phoneListLine(
          filters: filters,
          sourceChips: sourceChips,
          listWidth: listWidth,
          trailing: [?_albumAddAll(view, tight: true)],
        );
      case ViewKind.versions:
        return _phoneListLine(
          filters: filters,
          sourceChips: sourceChips,
          listWidth: listWidth,
          shuffle: false,
        );
      case _ when !view.isPage:
        return _phoneListLine(
          filters: filters,
          sourceChips: sourceChips,
          listWidth: listWidth,
        );
      case _:
        return null;
    }
  }

  /// The place's buttons at the end of its app bar: icons, the rest of a
  /// place's choices behind the overflow dots.
  List<Widget> _phoneBarActions(LibraryView view) {
    final lyrics = widget.lyrics;
    final playlists = widget.playlists;
    final ref = view.album;
    switch (view.kind) {
      case ViewKind.versions:
        return [_versionsSearch()];
      case ViewKind.lyricsChoices when lyrics != null:
        return [_lyricsAskAgain(lyrics)];
      case ViewKind.lyricsEdit when _edit != null:
        return [
          LyricsEditActions(
            session: _edit!,
            compact: true,
            onTapping: _setTapping,
            onCancel: () => unawaited(_cancelEditor()),
            onSave: _saveEditor,
          ),
        ];
      case ViewKind.lyrics when lyrics != null && lyrics.track != null:
        return [_lyricsChooseButton(compact: true), _lyricsOverflow(lyrics)];
      case ViewKind.album:
        final onKaraoke = ref == null
            ? null
            : _karaokeOf(ref.title, library.visible);
        return [
          if (onKaraoke != null)
            AlbumHeadingMenu(onKaraoke: onKaraoke, icon: Icons.more_vert),
        ];
      case ViewKind.vkList
          when ref != null && playlists != null && isPlaylistRef(ref):
        return [
          PlaylistHeadingMenu(
            playlists: playlists,
            ref: ref,
            onGone: library.goBack,
            onKaraoke: _karaokeOf(ref.title, library.visible),
            icon: Icons.more_vert,
          ),
        ];
      case ViewKind.statsTop when library.filters != null:
        return [PhoneStatsSortButton(filters: library.filters!)];
      case ViewKind.yearReport when library.filters != null:
        final filters = library.filters!;
        return [
          YearArrows(
            year: view.year!,
            firstYear: switch (filters.firstPlayMs) {
              final ms? => DateTime.fromMillisecondsSinceEpoch(ms).year,
              null => null,
            },
            thisYear: filters.now.year,
            onYear: library.showYearReport,
            showYear: false,
          ),
        ];
      case _:
        return const [];
    }
  }

  /// The Lyrics place's overflow menu: Edit (or the user's edit's own
  /// choices), Timing for timed lyrics, and whole lines or each word for
  /// lyrics with word times. The phone has no Fit, Hear or Karaoke.
  Widget _lyricsOverflow(LyricsController lyrics) {
    final state = lyrics.state;
    final shown = state is LyricsShown;
    final edit = lyrics.edit;
    final edited = edit != null && shown && state.lyrics.source == editedSource;
    final timed = shown && lyrics.timedOf(state.lyrics).timed;
    final words = shown && lyrics.timedOf(state.lyrics).hasWordTimes;
    final byWord = _settings.lyricsByWord;
    return PopupMenuButton<void>(
      key: const ValueKey('phone-overflow'),
      tooltip: 'More',
      icon: const Icon(Icons.more_vert),
      itemBuilder: (context) => [
        if (edited)
          ..._lyricsEditedItems(lyrics, edit)
        else
          PopupMenuItem<void>(
            key: const ValueKey('lyrics-edit'),
            onTap: _openEditor,
            child: Text(shown ? 'Edit' : 'Write the lyrics'),
          ),
        if (timed)
          PopupMenuItem<void>(
            key: const ValueKey('lyrics-timing'),
            onTap: () => _showLyricsTiming(lyrics),
            child: _menuText(
              'Timing',
              'When the lines come too early or too late',
            ),
          ),
        if (words)
          PopupMenuItem<void>(
            key: const ValueKey('lyrics-follow'),
            onTap: () => _settings.setLyricsByWord(!byWord),
            child: Text(byWord ? 'Light whole lines' : 'Light each word'),
          ),
      ],
    );
  }

  /// A sheet with the Lyrics place's timing control: earlier, later and
  /// back to the source's timing, while the lines keep following.
  void _showLyricsTiming(LyricsController lyrics) => unawaited(
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (sheet) => ListenableBuilder(
        listenable: lyrics,
        builder: (sheet, _) => Padding(
          key: const ValueKey('lyrics-timing-sheet'),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Timing',
                style: TextStyle(
                  fontSize: 22,
                  height: 28 / 22,
                  color: Theme.of(sheet).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Move the lines when they come too early or too late',
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(sheet).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              Center(child: LyricsTimingControl(lyrics: lyrics)),
            ],
          ),
        ),
      ),
    ),
  );

  /// Back, the place's name and its [actions]: Settings, Lyrics, and
  /// places opened from a tab (an album, a list, an artist). An artist's
  /// page names the artist in large type under it, so its bar has Back
  /// alone.
  Widget _placeAppBar(
    ColorScheme scheme,
    LibraryView view, {
    List<Widget> actions = const [],
  }) {
    final toPlayer = view.kind == ViewKind.lyrics && _lyricsFromPlayer;
    return SizedBox(
      height: 64,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: IconButton(
              key: const ValueKey('phone-back'),
              tooltip: toPlayer ? 'Back to the player' : 'Back',
              onPressed: _phoneBack,
              icon: Icon(
                toPlayer ? Icons.keyboard_arrow_down_rounded : Icons.arrow_back,
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 4, right: 16),
              child: KeyedSubtree(
                key: const ValueKey('phone-title'),
                child: Text(
                  view.kind == ViewKind.settings
                      ? 'Settings'
                      : view.kind == ViewKind.artist
                      ? ''
                      : _viewTitle(view),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 22,
                    height: 28 / 22,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
          ...actions,
          if (actions.isNotEmpty) const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// The search bar in place of the app bar: Back, the box and Clear.
  Widget _searchAppBar(ColorScheme scheme) => SizedBox(
    height: 64,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('phone-back'),
            tooltip: 'Back',
            onPressed: _phoneBack,
            icon: const Icon(Icons.arrow_back),
          ),
          Expanded(
            child: TextField(
              key: const ValueKey('phone-search'),
              controller: library.searchText,
              focusNode: _searchFocus,
              autofocus: true,
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 16, color: scheme.onSurface),
              decoration: InputDecoration(
                hintText: 'Search your songs and VK',
                hintStyle: TextStyle(color: scheme.onSurfaceVariant),
                filled: true,
                fillColor: scheme.surfaceContainerHigh,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(28),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: ListenableBuilder(
                  listenable: library.searchText,
                  builder: (context, _) => library.searchText.text.isEmpty
                      ? const SizedBox.shrink()
                      : IconButton(
                          key: const ValueKey('phone-search-clear'),
                          tooltip: 'Clear',
                          onPressed: library.searchText.clear,
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
              onSubmitted: (_) {
                if (library.visible.isNotEmpty) _play(0);
              },
            ),
          ),
        ],
      ),
    ),
  );

  /// The places as tabs: a tonal pill on the one shown; more than fit
  /// scroll sideways, the one shown kept in sight.
  Widget _topTabRow(ColorScheme scheme, LibraryView view) {
    final on = _topTabOf(view);
    return SingleChildScrollView(
      key: const ValueKey('phone-tabs'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (final (key, label, page) in _topTabs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: _TopTabButton(
                key: ValueKey('chip-$key'),
                label: label,
                selected: key == on,
                scheme: scheme,
                onTap: () {
                  library.jump.clear();
                  // A second tap on History's tab from Stats goes back to
                  // the plays, like a tab's first page.
                  if (key != on || view.kind != page.kind) library.goTo(page);
                },
              ),
            ),
        ],
      ),
    );
  }

  /// The search's chips under its bar: Everywhere, Your library, VK.
  Widget _searchScopeChips() {
    final scope = _phoneSearchScope.value;
    return SizedBox(
      key: const ValueKey('search-scopes'),
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        children: [
          for (final (value, label) in [
            (PhoneSearchScope.everywhere, 'Everywhere'),
            (PhoneSearchScope.library, 'Your library'),
            if (widget.catalog != null) (PhoneSearchScope.vk, 'VK'),
          ])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                key: ValueKey('search-scope-${value.name}'),
                label: Text(label),
                selected: scope == value,
                onSelected: (_) => _phoneSearchScope.value = value,
              ),
            ),
        ],
      ),
    );
  }

  /// The new layout's search results (Design 2): the artists whose name
  /// matches, then your songs, then VK's with their +, each part under a
  /// small heading, as the chips choose. [songRow] builds your song at a
  /// row of the list, as the song list does.
  Widget _phoneSearchResults({
    required CatalogSearch? part,
    required Widget Function(int index) songRow,
    required bool playing,
    required Track? current,
    required bool showAlbum,
    required PlayColumns playColumns,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final colors = OwnColors.of(context);
    final scope = _phoneSearchScope.value;
    final query = library.searchText.text.trim();
    final artists = widget.artists;
    final artistHits = scope == PhoneSearchScope.vk || artists == null
        ? const <Artist>[]
        : artists.shown(query).take(phoneSearchArtists).toList();
    final own = scope == PhoneSearchScope.vk ? 0 : library.visible.length;
    final vk = scope == PhoneSearchScope.library ? null : part;
    final rowExtent = library.rowExtent;
    const headingExtent = 40.0;
    final items = <_SearchItem>[];
    void heading(String text, {Key? key, String? count, Widget? trailing}) =>
        items.add((
          extent: headingExtent,
          build: () => Padding(
            key: key,
            padding: const EdgeInsets.only(left: 16, right: 4, top: 8),
            child: Row(
              children: [
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 14,
                    height: 20 / 14,
                    fontWeight: FontWeight.w500,
                    color: scheme.primary,
                  ),
                ),
                if (count != null && count.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Text(
                    count,
                    key: key == const ValueKey('catalog-header')
                        ? const ValueKey('catalog-count')
                        : null,
                    style: TextStyle(
                      fontSize: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const Spacer(),
                ?trailing,
              ],
            ),
          ),
        ));
    void note(String text, {Key? key}) => items.add((
      extent: 48,
      build: () => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    ));

    if (artistHits.isNotEmpty) {
      heading('Artists', key: const ValueKey('search-artists'));
      for (final artist in artistHits) {
        items.add((
          extent: rowExtent,
          build: () => _searchArtistRow(artist, artists!, scheme),
        ));
      }
    }
    // Your songs' heading only when another part is on the screen.
    if (own > 0 && (artistHits.isNotEmpty || vk != null)) {
      heading(
        'In your library',
        key: const ValueKey('own-header'),
        count: songCountText(own),
      );
    }
    final aboveOwn = items.fold(0.0, (sum, item) => sum + item.extent);
    for (var i = 0; i < own; i++) {
      items.add((extent: rowExtent, build: () => songRow(i)));
    }
    if (scope != PhoneSearchScope.vk && own == 0 && vk != null) {
      note(
        'None of your songs match "$query"',
        key: const ValueKey('catalog-no-own'),
      );
    }
    if (vk != null) {
      final total = vk.total;
      heading(
        'On VK',
        key: const ValueKey('catalog-header'),
        count: vk.searching
            ? 'searching...'
            : total == null
            ? null
            : total == 1
            ? '1 found'
            : '$total found',
        trailing: vk.accounts.length > 1
            ? CatalogTargetButton(catalog: vk)
            : null,
      );
      for (var i = 0; i < vk.songs.length; i++) {
        items.add((
          extent: rowExtent,
          build: () => _foundRow(
            vk,
            i,
            showAlbum: showAlbum,
            playColumns: playColumns,
            isCurrent: _isPlaying(vk.songs[i].track, current),
            playing: playing,
          ),
        ));
      }
      if (catalogStatusRow(context, vk) case final status?) {
        items.add((extent: rowExtent, build: () => status));
      }
    } else if (scope == PhoneSearchScope.vk) {
      note(
        widget.catalog == null
            ? 'Log in to VK to search it.'
            : 'VK is asked when you stop typing.',
        key: const ValueKey('search-vk-none'),
      );
    }
    library.rowOffset = (index) => aboveOwn + index * rowExtent;
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(48),
        child: Text(
          'Nothing matches "$query"',
          key: const ValueKey('search-nothing'),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, color: colors.dim),
        ),
      );
    }
    return Scrollbar(
      controller: library.scroll,
      child: ListView.builder(
        key: const ValueKey('phone-search-results'),
        controller: library.scroll,
        padding: _listPadding,
        itemExtentBuilder: (index, _) =>
            index < items.length ? items[index].extent : null,
        itemCount: items.length,
        itemBuilder: (context, index) => items[index].build(),
      ),
    );
  }

  /// The History details for the list on screen, read once per list.
  _HistoryInfo? _historyInfo() {
    final collections = widget.collections;
    if (collections == null) return null;
    if (identical(_historyOf, library.visible) && _historyCache != null) {
      return _historyCache;
    }
    final devices = _statsDevices();
    final info = (
      entries: {for (final entry in collections.history()) entry.id: entry},
      details: collections.historyDetails(devices?.self),
      devices: devices,
    );
    _historyOf = library.visible;
    _historyCache = info;
    return info;
  }

  /// What History's row of play [entryId] adds to the song row: "on
  /// <device>" for another device's play, "skipped" for one that did not
  /// count, and the time it started, or "Now" for the play sounding now.
  ({String note, Widget trailing, bool now})? _historyLine(
    _HistoryInfo info,
    int entryId,
  ) {
    final entry = info.entries[entryId];
    if (entry == null) return null;
    final scheme = Theme.of(context).colorScheme;
    final detail = info.details[entryId];
    final devices = info.devices;
    final now = entryId == widget.playback.openPlayId;
    final note = [
      if (devices != null && detail != null && detail.device != devices.self)
        'on ${statsDeviceName(detail.device, devices)}',
      if (!now && detail != null && !detail.counts) 'skipped',
    ].join(' · ');
    return (
      note: note,
      now: now,
      trailing: Text(
        now
            ? 'Now'
            : historyClock(
                DateTime.fromMillisecondsSinceEpoch(entry.playedAtMs),
              ),
        key: ValueKey('history-time-$entryId'),
        style: TextStyle(
          fontSize: 12,
          height: 16 / 12,
          fontWeight: now ? FontWeight.w500 : FontWeight.w400,
          color: now ? scheme.primary : scheme.onSurfaceVariant,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  /// The new layout's History: the plays under a heading per day, newest
  /// first. [songRow] builds the play at a row of the list.
  Widget _phoneHistoryList(
    _HistoryInfo info, {
    required Widget Function(int index) songRow,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final rowExtent = library.rowExtent;
    const headingExtent = 40.0;
    final now = DateTime.now();
    final items = <_SearchItem>[];
    final tops = <double>[];
    var top = 0.0;
    String? lastDay;
    for (var i = 0; i < library.visible.length; i++) {
      final entryId = library.entryIdAt(i);
      final entry = entryId == null ? null : info.entries[entryId];
      if (entry != null) {
        final day = DateTime.fromMillisecondsSinceEpoch(entry.playedAtMs);
        final key =
            '${day.year}-${day.month.toString().padLeft(2, '0')}-'
            '${day.day.toString().padLeft(2, '0')}';
        if (key != lastDay) {
          lastDay = key;
          final label = historyDayLabel(day, now);
          items.add((
            extent: headingExtent,
            build: () => Padding(
              key: ValueKey('history-day-$key'),
              padding: const EdgeInsets.only(left: 16, top: 12),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  height: 20 / 14,
                  fontWeight: FontWeight.w500,
                  color: scheme.primary,
                ),
              ),
            ),
          ));
          top += headingExtent;
        }
      }
      tops.add(top);
      final index = i;
      items.add((extent: rowExtent, build: () => songRow(index)));
      top += rowExtent;
    }
    library.rowOffset = (index) => index < tops.length
        ? tops[index]
        : top + (index - tops.length) * rowExtent;
    return Scrollbar(
      controller: library.scroll,
      child: ListView.builder(
        key: const ValueKey('phone-history'),
        controller: library.scroll,
        padding: _listPadding,
        itemExtentBuilder: (index, _) =>
            index < items.length ? items[index].extent : null,
        itemCount: items.length,
        itemBuilder: (context, index) => items[index].build(),
      ),
    );
  }

  /// An artist in the search: the round photo, the name and how many of
  /// their songs the library has; a tap opens their page.
  Widget _searchArtistRow(
    Artist artist,
    LibraryArtists artists,
    ColorScheme scheme,
  ) => InkWell(
    key: ValueKey('search-artist-${artist.key}'),
    onTap: () {
      library.jump.clear();
      library.openArtist(artist.key);
    },
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          ArtistPhoto(
            name: artist.name,
            size: 48,
            photo: artists.photoOf(artist),
            tint: artist.tint,
            nameOnly: artist.nameOnly,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  artist.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, color: scheme.onSurface),
                ),
                Text(
                  'Artist · ${songCountText(artist.songs.length)} in your '
                  'library',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
        ],
      ),
    ),
  );

  /// Stats in the new layout (B12): the page of cards on the History
  /// tab, or its full top lists opened by "See all".
  Widget _phoneStats(LibraryView view, SongFilters filters) {
    void play(List<Track> list, int index) =>
        widget.playback.playFrom(list, index);
    if (view.kind == ViewKind.statsTop) {
      return PhoneStatsTop(
        filters: filters,
        songs: library.all,
        onPlay: play,
        onOpenArtist: _openArtistRow,
        onOpenAlbum: library.openAlbum,
        artistsOf: _songArtists,
        devices: _statsDevices(),
        tab: _statsTopTab,
        onTab: (tab) => _statsTopTab = tab,
      );
    }
    return PhoneStatsPage(
      filters: filters,
      songs: library.all,
      onPlay: play,
      onSeeAll: () {
        _statsTopTab = 0;
        library.openStatsTop();
      },
      onOpenYear: library.openYearReport,
      artistsOf: _songArtists,
      devices: _statsDevices(),
    );
  }

  /// History's two pages, Played and Stats, under the tabs.
  Widget _historySwitch(LibraryView view) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: SizedBox(
      width: double.infinity,
      child: SegmentedButton<ViewKind>(
        key: const ValueKey('history-switch'),
        showSelectedIcon: true,
        segments: const [
          ButtonSegment(
            value: ViewKind.history,
            label: Text('Played', key: ValueKey('history-played')),
            icon: Icon(Icons.history),
          ),
          ButtonSegment(
            value: ViewKind.stats,
            label: Text('Stats', key: ValueKey('history-stats')),
            icon: Icon(Icons.insights_outlined),
          ),
        ],
        selected: {
          view.kind == ViewKind.stats ? ViewKind.stats : ViewKind.history,
        },
        onSelectionChanged: (picked) {
          library.jump.clear();
          library.goTo(LibraryView(picked.first));
        },
      ),
    ),
  );

  /// A line under the app bar while VK syncs or after a sync failed; a tap
  /// opens Settings. Nothing otherwise.
  Widget? _syncNote(ColorScheme scheme) {
    final sync = widget.sync;
    if (sync == null) return null;
    final String text;
    var failed = false;
    if (sync.syncing) {
      final progress = sync.progress;
      text = progress == null
          ? 'Syncing VK...'
          : 'Syncing VK ${(progress.fraction * 100).round()}%';
    } else {
      final broken = [
        for (final source in sync.syncedSources)
          if (source.lastSyncError != null) source,
      ];
      if (broken.isEmpty) return null;
      failed = true;
      text = broken.length == 1
          ? 'Sync of ${broken.first.name} failed. Tap for Settings'
          : 'Sync of ${broken.length} accounts failed. Tap for Settings';
    }
    return InkWell(
      key: const ValueKey('phone-sync-note'),
      onTap: _openPhoneSettings,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(
          children: [
            Icon(
              failed ? Icons.sync_problem : Icons.sync,
              size: 18,
              color: failed ? scheme.error : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  color: failed ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One top tab: 32 dp tall, 8 dp corners, a tonal pill when it is the place
/// on screen (D2's tabs); its tap area is 48 dp tall.
class _TopTabButton extends StatefulWidget {
  const _TopTabButton({
    super.key,
    required this.label,
    required this.selected,
    required this.scheme,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  State<_TopTabButton> createState() => _TopTabButtonState();
}

class _TopTabButtonState extends State<_TopTabButton> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _showSelf();
  }

  @override
  void didUpdateWidget(_TopTabButton old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) _showSelf();
  }

  /// Scrolls the tab row so the place on screen is in sight.
  void _showSelf() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    // One request: a second one at once would stop the first's scroll.
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: const Duration(milliseconds: 150),
    );
  });

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    final on = widget.selected;
    return Semantics(
      selected: on,
      button: true,
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 48,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: on ? scheme.secondaryContainer : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
              ),
              alignment: Alignment.center,
              child: Text(
                widget.label,
                style: TextStyle(
                  fontSize: 14,
                  height: 20 / 14,
                  fontWeight: FontWeight.w500,
                  color: on
                      ? scheme.onSecondaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
