part of 'library_screen.dart';

// The phone's layout (plan 14 C2, the layout the user chose on 2026-12-05,
// docs/mockups/14-android): bottom tabs For you, Library, Search and
// History; Settings behind a gear on For you and Library; Library's and
// History's chips; the mini player above the tabs opening into the full
// player; the system Back button going back like Alt+Left. The places, their
// songs and pages are the desktop's (_content); only the frame differs.

/// The phone's bottom tabs, in their order on screen.
enum PhoneTab { forYou, library, search, history }

/// A tab's words and icons.
const _phoneTabs = [
  (PhoneTab.forYou, 'For you', Icons.auto_awesome_outlined, Icons.auto_awesome),
  (
    PhoneTab.library,
    'Library',
    Icons.library_music_outlined,
    Icons.library_music,
  ),
  (PhoneTab.search, 'Search', Icons.search, Icons.search),
  (PhoneTab.history, 'History', Icons.history, Icons.history),
];

extension _PhoneScreen on _LibraryScreenState {
  /// Whether [view] is a tab's own page, named in the top bar, rather than
  /// a place opened from one (an album, a list, an artist), which has a
  /// Back arrow there instead.
  bool _isPhoneTabPage(LibraryView view) => switch (view.kind) {
    ViewKind.songs ||
    ViewKind.favorites ||
    ViewKind.artists ||
    ViewKind.playlists ||
    ViewKind.stacks ||
    ViewKind.downloads ||
    ViewKind.stored ||
    ViewKind.changed ||
    ViewKind.forYou ||
    ViewKind.history ||
    ViewKind.stats ||
    ViewKind.settings => true,
    _ => false,
  };

  /// The tab the place on screen belongs to. A place any tab can open (an
  /// album, a list, an artist, Lyrics) stays under the tab it was opened
  /// from; Settings under the tab whose gear opened it.
  PhoneTab get _phoneTab => switch (library.view.kind) {
    ViewKind.settings => _tabBeforeSettings,
    ViewKind.forYou => PhoneTab.forYou,
    ViewKind.history ||
    ViewKind.stats ||
    ViewKind.yearReport => PhoneTab.history,
    ViewKind.songs =>
      library.searchText.text.isNotEmpty || _phoneSearchOpen.value
          ? PhoneTab.search
          : PhoneTab.library,
    ViewKind.favorites ||
    ViewKind.artists ||
    ViewKind.playlists ||
    ViewKind.stacks ||
    ViewKind.stack ||
    ViewKind.downloads ||
    ViewKind.stored ||
    ViewKind.changed => PhoneTab.library,
    _ => _phoneLastTab,
  };

  /// The system Back button, decided when it is pressed (a canPop worked
  /// out at the last build missed places remembered without a rebuild, and
  /// Back then did nothing; review, session 89): ends picking songs, closes
  /// the full player, returns from Lyrics to the full player that opened
  /// them, else goes to the place before, as Alt+Left does on the desktop.
  /// With nothing left, Android gets it and puts the app away; the music
  /// keeps playing (MainActivity.popSystemNavigator).
  void _phoneBack() {
    if (library.picks.active) {
      library.picks.clear();
      return;
    }
    if (_fullPlayerOpen.value) {
      _fullPlayerOpen.value = false;
      return;
    }
    if (library.view.kind == ViewKind.lyrics && _lyricsFromPlayer) {
      _lyricsFromPlayer = false;
      library.jump.clear();
      library.goBack();
      _fullPlayerOpen.value = true;
      return;
    }
    final view = library.view;
    if (library.canGoBack) {
      final searching = _phoneTab == PhoneTab.search;
      library.jump.clear();
      library.goBack();
      final back = library.view;
      // Back from the lyrics chooser or editor to Lyrics still leads on to
      // the player that opened them.
      _lyricsFromPlayer = _lyricsFromPlayer && back.showsLyrics;
      // Back to a search shows the Search tab with its text; from a search
      // back to the songs, the empty box first, so a search started from
      // For you goes back there and not to Library.
      _phoneSearchOpen.value =
          back.kind == ViewKind.songs &&
          (library.searchText.text.isNotEmpty || searching);
      return;
    }
    if (_phoneSearchOpen.value) {
      // The Search tab's box, open with nothing behind it.
      _phoneSearchOpen.value = false;
      return;
    }
    if (view.kind == ViewKind.settings || !_isPhoneTabPage(view)) {
      // Started again on Settings or a place inside a tab (the view is
      // kept between runs): Back goes to the tab's page.
      _lyricsFromPlayer = false;
      library.jump.clear();
      library.goTo(_phoneTabPages[_phoneTab] ?? _phoneTabFirstPage(_phoneTab));
      return;
    }
    unawaited(SystemNavigator.pop());
  }

  /// The page a tab opens on first.
  LibraryView _phoneTabFirstPage(PhoneTab tab) => switch (tab) {
    PhoneTab.forYou => const LibraryView(ViewKind.forYou),
    PhoneTab.history => const LibraryView(ViewKind.history),
    PhoneTab.library || PhoneTab.search => LibraryView.songs,
  };

  /// A tap on a tab. Each tab comes back to the page it was left on; a
  /// second tap on the tab goes to its first page.
  void _goToPhoneTab(PhoneTab tab) {
    final from = _phoneTab;
    final view = library.view;
    // Settings opened from the tab's gear is not a second tap.
    final again = from == tab && view.kind != ViewKind.settings;
    library.jump.clear();
    _lyricsFromPlayer = false;
    _rememberPhoneTabPage(from, view);
    if (tab != PhoneTab.search) _phoneSearchOpen.value = false;
    switch (tab) {
      case PhoneTab.search:
        _phoneSearchOpen.value = true;
        // The Search tab keeps what was typed while its songs show; from
        // anywhere else (another tab, an album opened from the results) it
        // opens the box.
        if (!again || view.kind != ViewKind.songs) {
          library.goTo(LibraryView.songs);
        }
      case PhoneTab.forYou || PhoneTab.library || PhoneTab.history:
        library.goTo(
          again
              ? _phoneTabFirstPage(tab)
              : _phoneTabPages[tab] ?? _phoneTabFirstPage(tab),
        );
    }
  }

  /// Remembers [view] as the page [tab] comes back to, if it is one.
  void _rememberPhoneTabPage(PhoneTab tab, LibraryView view) {
    if (tab != PhoneTab.search &&
        view.kind != ViewKind.settings &&
        _isPhoneTabPage(view)) {
      _phoneTabPages[tab] = view;
    }
  }

  /// The gear: Settings, with Back to the tab it was opened from.
  void _openPhoneSettings() {
    _tabBeforeSettings = _phoneTab;
    _rememberPhoneTabPage(_tabBeforeSettings, library.view);
    library.jump.clear();
    library.goTo(const LibraryView(ViewKind.settings));
  }

  /// Lyrics from the full player: the player closes, the words open (or
  /// stay, with the chooser or editor open), and Back opens the player
  /// again.
  void _openLyricsFromPlayer() {
    _fullPlayerOpen.value = false;
    library.jump.clear();
    if (!library.view.showsLyrics) library.toggleLyrics();
    _lyricsFromPlayer = library.view.showsLyrics;
  }

  Widget _phoneScreen(BuildContext context) {
    final colors = OwnColors.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([
        library,
        _fullPlayerOpen,
        _phoneSearchOpen,
        ?widget.collections,
      ]),
      builder: (context, _) {
        final view = library.view;
        final tab = _phoneTab;
        _phoneLastTab = tab;
        final page = _isPhoneTabPage(view);
        // Settings opens from a tab's gear but is none of its pages.
        final chips = page && view.kind != ViewKind.settings;
        // Lyrics fill the screen like the full player: no tabs under them.
        final lyrics = view.showsLyrics;
        return PopScope(
          // Back is always the app's to decide, when it comes.
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _phoneBack();
          },
          child: Stack(
            children: [
              Scaffold(
                backgroundColor: colors.bg,
                body: SafeArea(
                  bottom: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _phoneTopBar(colors, view, tab, page: page),
                      if (tab == PhoneTab.search && page)
                        _phoneSearchBox(colors),
                      if (tab == PhoneTab.library && chips)
                        _phoneChips([
                          ('songs', 'Songs', LibraryView.songs),
                          (
                            'favorites',
                            'Favorites',
                            const LibraryView(ViewKind.favorites),
                          ),
                          if (widget.artists != null)
                            (
                              'artists',
                              'Artists',
                              const LibraryView(ViewKind.artists),
                            ),
                          if (widget.playlists != null)
                            (
                              'playlists',
                              'Playlists',
                              const LibraryView(ViewKind.playlists),
                            ),
                          (
                            'stacks',
                            'Stacks',
                            const LibraryView(ViewKind.stacks),
                          ),
                          (
                            'downloads',
                            'Downloads',
                            const LibraryView(ViewKind.downloads),
                          ),
                        ], view),
                      if (tab == PhoneTab.history && chips)
                        _phoneChips([
                          (
                            'history',
                            'History',
                            const LibraryView(ViewKind.history),
                          ),
                          ('stats', 'Stats', const LibraryView(ViewKind.stats)),
                        ], view),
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
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.devices case final devices?)
                      ContinueBar(
                        devices: devices,
                        playback: widget.playback,
                        trackOf: (key) => devices.trackOf?.call(key),
                      ),
                    MiniPlayer(
                      playback: widget.playback,
                      onOpen: () => _fullPlayerOpen.value = true,
                    ),
                    if (lyrics)
                      SizedBox(height: MediaQuery.paddingOf(context).bottom)
                    else
                      _phoneTabBar(tab),
                  ],
                ),
              ),
              if (_fullPlayerOpen.value)
                Positioned.fill(
                  child: FullPlayer(
                    playback: widget.playback,
                    collections: widget.collections,
                    onClose: () => _fullPlayerOpen.value = false,
                    onUpNext: () => showUpNextSheet(
                      context,
                      playback: widget.playback,
                      thumbnails: _settings.thumbnails,
                    ),
                    onLyrics: widget.lyrics == null
                        ? null
                        : _openLyricsFromPlayer,
                    similarOf: (track) => canFindSimilar(widget.forYou, track)
                        ? () {
                            _fullPlayerOpen.value = false;
                            unawaited(
                              openSimilar(
                                context,
                                widget.forYou!,
                                library,
                                track,
                              ),
                            );
                          }
                        : null,
                    onOpenFrom: () {
                      _fullPlayerOpen.value = false;
                      // The list's own tab shows, not an empty Search box.
                      _phoneSearchOpen.value = false;
                      _openPlayedFrom();
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The tab's name and the gear, or Back and nothing else for a place
  /// opened from a tab (its own heading names it under the bar).
  Widget _phoneTopBar(
    OwnColors colors,
    LibraryView view,
    PhoneTab tab, {
    required bool page,
  }) {
    final settings = view.kind == ViewKind.settings;
    final toPlayer = view.kind == ViewKind.lyrics && _lyricsFromPlayer;
    // A tab's page has the tab's name; a place opened from it its own,
    // in full on this line (a playlist's name beside its buttons was cut).
    final title = settings
        ? 'Settings'
        : page
        ? _phoneTabs.firstWhere((t) => t.$1 == tab).$2
        : _viewTitle(view);
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          if (settings || !page)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: IconButton(
                key: const ValueKey('phone-back'),
                tooltip: toPlayer ? 'Back to the player' : 'Back',
                onPressed: _phoneBack,
                icon: Icon(
                  toPlayer
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.arrow_back,
                ),
              ),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(left: settings || !page ? 4 : 16),
              child: KeyedSubtree(
                key: const ValueKey('phone-title'),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: settings || page ? 24 : 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
          if (page &&
              !settings &&
              (tab == PhoneTab.forYou || tab == PhoneTab.library))
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                key: const ValueKey('phone-settings'),
                tooltip: 'Settings',
                onPressed: _openPhoneSettings,
                icon: const Icon(Icons.settings_outlined),
              ),
            ),
        ],
      ),
    );
  }

  /// The Search tab's box: the library's and VK's songs as one types.
  Widget _phoneSearchBox(OwnColors colors) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: TextField(
      key: const ValueKey('phone-search'),
      controller: library.searchText,
      focusNode: _searchFocus,
      autofocus: true,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: 'Search your songs and VK',
        prefixIcon: const Icon(Icons.search),
        suffixIcon: ListenableBuilder(
          listenable: library.searchText,
          builder: (context, _) => library.searchText.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: 'Clear',
                  onPressed: library.searchText.clear,
                  icon: const Icon(Icons.close),
                ),
        ),
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
      ),
      onSubmitted: (_) {
        if (library.visible.isNotEmpty) _play(0);
      },
    ),
  );

  /// A row of chips, one per page of the tab; more than fit scroll sideways.
  Widget _phoneChips(
    List<(String, String, LibraryView)> chips,
    LibraryView current,
  ) => SizedBox(
    height: 48,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (final (key, label, view) in chips)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Center(
                child: ChoiceChip(
                  key: ValueKey('chip-$key'),
                  label: Text(label),
                  selected: current.kind == view.kind,
                  showCheckmark: false,
                  onSelected: (_) {
                    library.jump.clear();
                    library.goTo(view);
                  },
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _phoneTabBar(PhoneTab tab) => NavigationBar(
    key: const ValueKey('phone-tabs'),
    height: 64,
    selectedIndex: tab.index,
    labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
    onDestinationSelected: (i) => _goToPhoneTab(PhoneTab.values[i]),
    destinations: [
      for (final (tab, label, icon, selected) in _phoneTabs)
        NavigationDestination(
          key: ValueKey('tab-${tab.name}'),
          icon: Icon(icon),
          selectedIcon: Icon(selected),
          label: label,
        ),
    ],
  );

  /// Every Stack, the Stacks chip's page; a tap opens one as a list.
  Widget _stacksPage(OwnColors colors) {
    final stacks = widget.collections?.stacks ?? const [];
    if (stacks.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'No Stacks yet. A song\'s menu puts it on a Stack.',
          style: TextStyle(color: colors.dim),
        ),
      );
    }
    return ListView(
      children: [
        for (final stack in stacks)
          ListTile(
            key: ValueKey('stack-row-${stack.id}'),
            leading: const Icon(Icons.layers_outlined),
            title: Text(
              stack.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              stack.entryCount == 1 ? '1 song' : '${stack.entryCount} songs',
            ),
            onTap: () {
              library.jump.clear();
              library.goTo(LibraryView(ViewKind.stack, stackId: stack.id));
            },
          ),
      ],
    );
  }
}

/// A phone's place shorter than this (on its side) gets the short headings.
const phoneTightHeight = 300.0;
