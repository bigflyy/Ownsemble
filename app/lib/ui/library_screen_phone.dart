part of 'library_screen.dart';

// What the phone's two layouts share (plan 14 C2, plan 17 B2): the system
// Back button going back like Alt+Left, the places each tab comes back to,
// Settings and Lyrics opened over a tab, and the Stacks page. The places,
// their songs and pages are the desktop's (_content); only the frame
// differs: library_screen_phone_classic.dart (bottom tabs) and
// library_screen_phone_material.dart (plan 17, top tabs).

/// The phone's bottom tabs, in their order on screen.
enum PhoneTab { forYou, library, search, history }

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
    ViewKind.statsTop ||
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
    if (_settings.phoneStyle == PhoneStyle.material &&
        _phoneTab == PhoneTab.search &&
        library.view.kind == ViewKind.songs) {
      // The new layout's Search is a bar over the place it was opened
      // from (plan 17 B4): Back closes it and goes back there.
      _phoneSearchOpen.value = false;
      library.jump.clear();
      library.searchText.clear();
      library.goTo(_beforePhoneSearch ?? LibraryView.songs);
      _beforePhoneSearch = null;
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

  /// The full player over the whole screen, opened from the mini player:
  /// Classic's, or the new layout's tonal one (plan 17 B10), with the same
  /// buttons doing the same.
  Widget _phoneFullPlayer(BuildContext context) => Positioned.fill(
    child:
        (_phoneStyle == PhoneStyle.material
        ? TonalFullPlayer.new
        : FullPlayer.new)(
          playback: widget.playback,
          collections: widget.collections,
          onClose: () => _fullPlayerOpen.value = false,
          onUpNext: () => showUpNextSheet(
            context,
            playback: widget.playback,
            thumbnails: _settings.thumbnails,
          ),
          onLyrics: widget.lyrics == null ? null : _openLyricsFromPlayer,
          similarOf: (track) => canFindSimilar(widget.forYou, track)
              ? () {
                  _fullPlayerOpen.value = false;
                  unawaited(
                    openSimilar(context, widget.forYou!, library, track),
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
