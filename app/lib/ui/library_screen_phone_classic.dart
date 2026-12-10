part of 'library_screen.dart';

// The phone's Classic layout (plan 14 C2, the layout the user chose on
// 2026-12-05, docs/mockups/14-android): bottom tabs For you, Library, Search
// and History; Settings behind a gear on For you and Library; Library's and
// History's chips; the mini player above the tabs opening into the full
// player. Kept unchanged beside the new layout (plan 17 B2) while the user
// decides; the navigation both share is in library_screen_phone.dart.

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

extension _ClassicPhoneScreen on _LibraryScreenState {
  Widget _classicPhoneScreen(BuildContext context) {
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
}
