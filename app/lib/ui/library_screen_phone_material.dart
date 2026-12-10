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
        final searching = tab == PhoneTab.search;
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
                      ] else
                        _placeAppBar(scheme, view),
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

  /// Back and the place's name: Settings, Lyrics, and places opened from a
  /// tab (an album, a list, an artist).
  Widget _placeAppBar(ColorScheme scheme, LibraryView view) {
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
