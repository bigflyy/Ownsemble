import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../backup/library_backup.dart';
import '../library/artist_index.dart' show Artist;
import '../library/library_records.dart' show HistoryEntry;
import '../library/listening_stats.dart';
import '../library/play_stats.dart';
import '../library/song_filter.dart';
import '../library/song_version.dart';
import '../library/track.dart';
import '../karaoke/karaoke_exports.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_edit.dart' show LyricsEdit, editedSource;
import '../lyrics/heard_lyrics.dart' show heardSource;
import '../lyrics/lyrics_fitter.dart';
import '../lyrics/lyrics_hearer.dart';
import '../lyrics/lyrics_sources.dart' show lyricsSourceLabel;
import '../platform/auto_start.dart';
import '../platform/platform_features.dart';
import '../playback/playback_controller.dart';
import '../playback/play_queue.dart';
import '../playback/version_book.dart';
import '../playback/player_service.dart';
import '../storage/audio_storage.dart';
import '../storage/readable_files.dart';
import 'add_song_button.dart';
import 'album_link.dart';
import 'artist_links.dart';
import 'artist_page.dart';
import 'artists.dart';
import 'artists_page.dart';
import 'card_play.dart';
import 'catalog_part.dart';
import 'catalog_search.dart';
import 'collections_controller.dart';
import 'favorite_heart.dart';
import 'cover_tile.dart';
import 'cover_viewer.dart';
import 'devices_controller.dart';
import 'devices_screens.dart';
import 'filling_icon.dart';
import 'filter_bar.dart';
import 'for_you.dart';
import 'for_you_page.dart';
import 'hear_words_ui.dart';
import 'karaoke_batch_dialog.dart';
import 'karaoke_dialog.dart';
import 'karaoke_status.dart';
import 'library_controller.dart';
import 'lyrics_choices_page.dart';
import 'lyrics_edit_page.dart';
import 'lyrics_fit_button.dart';
import 'lyrics_page.dart';
import 'menu_sheet.dart';
import 'offline_bar.dart';
import 'outside_songs.dart';
import 'playing_mark.dart';
import 'player_bar.dart';
import 'playlist_actions.dart';
import 'playlists.dart';
import 'playlists_page.dart';
import 'shell_settings.dart';
import 'settings_page.dart';
import 'shortcuts_help.dart';
import 'sidebar.dart';
import 'song_filters.dart';
import 'song_picks.dart';
import 'song_remover.dart';
import 'source_editor.dart';
import 'sources_scope.dart';
import 'stats_devices.dart';
import 'stats_page.dart';
import 'stats_phone.dart';
import 'stat_text.dart';
import 'sync_controller.dart';
import 'sync_status_bar.dart';
import 'theme.dart';
import 'type_jump.dart';
import 'year_report_page.dart';
import 'version_marks.dart';
import 'phone_player.dart';
import 'vk_accounts.dart';
import 'tab_switch_log.dart';

part 'library_screen_phone.dart';
part 'library_screen_phone_material.dart';

/// Narrower than this, the side panel gives way to the bottom bar.
const sidePanelMinWidth = 980.0;

/// Shorter than this, the side panel gives way to the bottom bar too: it would
/// scroll its own seek bar and buttons out of the window. At this height they
/// fit under the longest title; only the volume may need the panel's scroll.
const sidePanelMinHeight = 660.0;

/// Narrower than this, the sidebar is always a rail.
const fullSidebarMinWidth = 720.0;

/// A song list narrower than this has no Album column: the title needs it.
const albumColumnMinWidth = 440.0;

/// Shorter than this, the toolbar and the view's title tighten and the column
/// names go, so that the song list keeps its rows.
const tightWindowHeight = 540.0;

/// A song list narrower than this folds the filter chips into one Filters
/// button and the period buttons into one menu.
const filterChipsMinWidth = 760.0;

/// A song list at least this wide has the period controls beside its title;
/// a narrower one starts the chip row with them, so a view's name has room.
const periodBesideTitleMinWidth = 1100.0;

/// Narrower than this, the Stats heading shows the period as a menu: its
/// title, arrows and five period buttons need about 810 (a 1000 window with
/// the bottom player overflowed, 2026-11-08).
const statsPeriodButtonsMinWidth = 840.0;

/// A song list at least this wide shows every play column (Plays,
/// Listened, Last played, Added); narrower ones show Plays and Last played.
const allPlayColumnsMinWidth = 1000.0;

/// A song list narrower than this shows no play columns: the titles need
/// the room.
const playColumnsMinWidth = 600.0;

/// A song list narrower than this shows a VK list's Play and Shuffle as
/// icons: with their labels and the playlist menu they left a short title
/// four letters (a 760 window with the sidebar, 2026-11-18).
const listActionsCompactWidth = 640.0;

/// Which play columns the Songs list shows.
enum PlayColumns { none, some, all }

/// How far Left and Right move within a song.
const seekKeyStep = Duration(seconds: 5);

/// How far Up and Down move the volume.
const volumeKeyStep = 5.0;

/// The B2 window: sidebar, search and the song list, the player as a side
/// panel or bottom bar, and the sync status bar at the bottom.
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.library,
    required this.playback,
    this.sync,
    this.account,
    this.sources,
    this.collections,
    this.catalog,
    this.remover,
    this.forYou,
    this.playlists,
    this.artists,
    this.lyrics,
    this.lyricsFitter,
    this.lyricsHearer,
    this.karaoke,
    this._settings,
    this.backup,
    this.readable,
    this.autoStart,
    this.features,
    this.devices,
  });

  final LibraryController library;
  final PlaybackController playback;

  PlayerService get player => playback.player;

  /// Sync state for the status bar; no status bar when null.
  final SyncController? sync;

  /// The VK accounts, for logging in and out.
  final VkAccounts? account;

  /// Renames, recolors and removes accounts.
  final SourceEditor? sources;

  /// History and Stacks; without them those views stay empty.
  final CollectionsController? collections;

  /// The On VK part under the search results; none when null.
  final CatalogSearch? catalog;

  /// Remove from library and its Undo; no Remove in the menus when null.
  final SongRemover? remover;

  /// The library's backup to GitHub; no Backup section in Settings when null.
  final LibraryBackup? backup;

  /// Readable copies of downloaded songs, for Settings.
  final ReadableFiles? readable;

  /// Start with Windows; no Windows section in Settings when null.
  final AutoStart? autoStart;

  /// What VK recommends (plan 07); no For you place when null.
  final ForYou? forYou;

  /// The accounts' VK playlists (plan 08); no Playlists place when null.
  final VkPlaylists? playlists;

  /// The library's artists (plan 09); no Artists place when null.
  final LibraryArtists? artists;

  /// The Lyrics place's lyrics (plan 10); null hides the mic button.
  final LyricsController? lyrics;

  /// Fit to this recording (plan 10 G2); no Fit button when null.
  final LyricsFitter? lyricsFitter;

  /// "Hear the words" (plan 10 I2f), for songs no source has lyrics for.
  final LyricsHearer? lyricsHearer;

  /// Karaoke video exports (plan 11); no Karaoke video button when null.
  final KaraokeExports? karaoke;

  final ShellSettings? _settings;

  /// The settings given, for live checks that must leave the phone's
  /// layout as they found it.
  ShellSettings? get shellSettings => _settings;

  /// What the platform offers, for tests; null for the platform this
  /// process runs on.
  final PlatformFeatures? features;

  /// Your devices (plan 15): Settings, the bottom-bar status and Continue.
  final DevicesController? devices;

  /// What this platform offers; its phoneLayout picks the phone's tabs and
  /// mini player over the sidebar (plan 14 C1).
  PlatformFeatures get offered => features ?? PlatformFeatures.current;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _searchFocus = FocusNode();

  /// The user's devices as Stats shows them (plan 16); null while sync
  /// is off.
  /// The name of the device Stats shows, when one is chosen.
  String? _statsDeviceName(SongFilters filters) {
    final chosen = filters.statsDevice;
    final devices = _statsDevices();
    if (chosen != null && devices == null) {
      // Sync went off: the report counts every device again.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => filters.setStatsDevice(null),
      );
    }
    if (chosen == null || devices == null) return null;
    return statsDeviceName(chosen, devices);
  }

  StatsDevices? _statsDevices() {
    final devices = widget.devices;
    // The id the library records as now: none while rolled back, when the
    // identity is kept but nothing is recorded.
    final self = devices?.store.changes.device;
    if (devices == null || self == null) return null;
    return (
      self: self,
      group: [for (final row in devices.devices()) row.device],
      names: devices.deviceNames(),
      phone: widget.offered.phoneLayout,
    );
  }

  /// The phone's own state (plan 14 C2), read by library_screen_phone.dart:
  /// whether the full player is open, whether the Search tab's box is open
  /// (it can be with nothing typed yet), whether the Lyrics place was opened
  /// from the full player (Back returns there), the tab Settings was opened
  /// from, the tab shown last (for places any tab can open), and each tab's
  /// page when it was left.
  final _fullPlayerOpen = ValueNotifier(false);
  final _phoneSearchOpen = ValueNotifier(false);

  /// What the new phone layout's search shows (plan 17 B9): everything,
  /// only the library, or only VK.
  final _phoneSearchScope = ValueNotifier(PhoneSearchScope.everywhere);

  /// The new phone layout's History details (B11), read again only when
  /// the History list itself is read again (it is a new list then).
  List<Track>? _historyOf;
  _HistoryInfo? _historyCache;
  var _lyricsFromPlayer = false;

  /// The tab of Stats' full top lists on the phone (B12), kept while they
  /// are left for an artist or an album.
  var _statsTopTab = 0;
  var _tabBeforeSettings = PhoneTab.library;
  var _phoneLastTab = PhoneTab.library;
  final _phoneTabPages = <PhoneTab, LibraryView>{};

  /// The place the new layout's Search was opened over; Back from Search
  /// returns there (plan 17 B4).
  LibraryView? _beforePhoneSearch;

  /// Whether this is the phone's layout, either style: tabs, mini and full
  /// player.
  bool get _phone => widget.offered.phoneLayout;

  /// The song lists' padding: the new phone layout's rows run edge to edge
  /// with their own 16 dp margin (plan 17 B6); elsewhere 8 at the sides.
  EdgeInsets get _listPadding => _phone
      ? const EdgeInsets.only(bottom: 12)
      : const EdgeInsets.fromLTRB(8, 0, 8, 12);

  /// What the search box holds while Settings is open: settings, not songs,
  /// so the song search waits for the songs (the user, 2026-12-05: "it
  /// should be a settings search"). Emptied when Settings is left.
  final _settingsSearch = TextEditingController();
  final _subscriptions = <StreamSubscription<Object?>>[];
  late final ShellSettings _settings =
      widget._settings ?? ShellSettings.inMemory();

  LibraryController get library => widget.library;

  /// Whether the search box searches settings now.
  bool get _searchesSettings => library.view.kind == ViewKind.settings;

  /// The text of the search box now: the settings' or the songs'.
  TextEditingController get _searchText =>
      _searchesSettings ? _settingsSearch : library.searchText;

  /// The songs of VK's lists the library lacks (For you and the
  /// playlists share them).
  OutsideSongs? get _outside =>
      widget.forYou?.outside ??
      widget.playlists?.outside ??
      widget.artists?.outside;
  AudioStorage? get _storage => widget.player.storage;

  @override
  void initState() {
    super.initState();
    // Playlists read again after a sync: every playlist place opened
    // takes the new songs (Back to one shows them too).
    widget.playlists?.addListener(_playlistsChanged);
    // The lyrics editor keeps its song playing while it is open (I2g).
    library.addListener(_editorViewChanged);
    library.addListener(_leaveSettingsSearch);
    // A playlist lists every entry, so each can be taken out or moved
    // (plan 08, C4).
    if (widget.playlists != null) library.keepsEveryEntry ??= isPlaylistRef;
    // Play numbers are read after the first frame: the list shows first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) library.filters?.load();
    });
    // A song that cannot play says why at the bottom of the window.
    _subscriptions.add(
      widget.player.timings.listen((timing) {
        // A song whose VK file was found swapped says what plays instead.
        final news = timing.versionNews;
        if (timing.ok && news != null && mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(news)));
          return;
        }
        final error = timing.error;
        // A try at a song waiting for the connection that failed for the
        // connection again is no news: the user was told once when it
        // began to wait (plan 20 D1). Any other failure is said.
        if (timing.ok ||
            error == null ||
            error == 'superseded' ||
            (timing.retry && timing.noConnection) ||
            !mounted) {
          return;
        }
        // A song cut off by a lost connection waits, it did not fail.
        final text = error == PlaybackController.connectionLostText
            ? error
            : 'Cannot play: $error';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(text)));
      }),
    );
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKey);
    HardwareKeyboard.instance.addHandler(_onPickModifiers);
    _searchFocus.addListener(_endJumpInSearch);
  }

  /// Settings left: its search starts empty next time.
  void _leaveSettingsSearch() {
    if (!_searchesSettings && _settingsSearch.text.isNotEmpty) {
      _settingsSearch.clear();
    }
  }

  /// Going to the search box ends a jump: typing now filters instead.
  void _endJumpInSearch() {
    if (_searchFocus.hasFocus) library.jump.clear();
  }

  /// App-wide keys. They run before the focus tree, so they work wherever the
  /// focus is, including nowhere after clicking a song. A key used here stops
  /// here: Flutter's own bindings would also move the focus onto a button
  /// with the arrows, scroll with Ctrl+arrows and press that button with Space.
  KeyEventResult _onEarlyKey(KeyEvent event) =>
      _onKey(event) ? KeyEventResult.handled : KeyEventResult.ignored;

  /// Acts on [event]; true when the key was used.
  bool _onKey(KeyEvent event) {
    final edit = _edit;
    if (edit != null &&
        library.view.kind == ViewKind.lyricsEdit &&
        !_covered &&
        onLyricsEditKey(
          edit,
          event,
          typing: _typing,
          songPlaying: _editedSongPlaying(),
          positionMs: widget.player.position.inMilliseconds,
          seek: widget.playback.seek,
          onSave: _saveEditor,
        )) {
      return true;
    }
    if (_onJumpKey(event)) return true;
    // A held key repeats only for the volume, see _onPlayerKey.
    if (event is KeyRepeatEvent) return _onPlayerKey(event);
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    // The physical key, so Ctrl+F also works with the Russian layout, where
    // the same key types "а".
    if (event.physicalKey == PhysicalKeyboardKey.keyF &&
        HardwareKeyboard.instance.isControlPressed &&
        !_covered) {
      _searchFocus.requestFocus();
      _searchText.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchText.text.length,
      );
      return true;
    }
    if (_onPlaceKey(event)) return true;
    if (_onPickKey(event)) return true;
    if (key == LogicalKeyboardKey.escape &&
        _searchText.text.isNotEmpty &&
        !_covered) {
      _searchText.clear();
      return true;
    }
    // Esc in an empty search box leaves it, so the player keys work again.
    if (key == LogicalKeyboardKey.escape && _typing && !_covered) {
      _searchFocus.unfocus();
      return true;
    }
    // Ctrl+/ too: on some keyboards F1 opens something else (the user's
    // opens the browser, session 57). Physical, so the Russian layout works.
    final helpKey =
        key == LogicalKeyboardKey.f1 ||
        (HardwareKeyboard.instance.isControlPressed &&
            (event.physicalKey == PhysicalKeyboardKey.slash ||
                event.physicalKey == PhysicalKeyboardKey.numpadDivide));
    if (helpKey && !_covered) {
      unawaited(
        showShortcutsHelp(
          context,
          editing: library.view.kind == ViewKind.lyricsEdit,
        ),
      );
      return true;
    }
    // Media keys of keyboards and headsets.
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      widget.playback.playOrPause();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext) {
      widget.playback.next();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackPrevious) {
      widget.playback.previous();
      return true;
    }
    // Space plays or pauses, except while typing in a text field.
    if (key == LogicalKeyboardKey.space && !_typing) {
      widget.playback.playOrPause();
      return true;
    }
    return _onPlayerKey(event);
  }

  /// Going to the playing song and to the previous or next place. They work
  /// from the search box too, like a browser's. The physical key, so Ctrl+L
  /// also works with the Russian layout.
  bool _onPlaceKey(KeyEvent event) {
    if (_covered) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed &&
        event.physicalKey == PhysicalKeyboardKey.keyL) {
      _goToPlayingSong();
      return true;
    }
    if (!keyboard.isAltPressed) return false;
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      library.goBack();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      library.goForward();
      return true;
    }
    return false;
  }

  /// Keys of picking songs (plan 11 F3), outside a text field: Esc ends
  /// picking, Ctrl+A picks every song shown. Physical A, so the Russian
  /// layout works too.
  bool _onPickKey(KeyEvent event) {
    if (_typing || _covered || !_canPick) return false;
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.escape && library.picks.active) {
      library.picks.clear();
      return true;
    }
    if (keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        !keyboard.isShiftPressed &&
        event.physicalKey == PhysicalKeyboardKey.keyA &&
        library.visible.isNotEmpty) {
      library.jump.clear();
      library.picks.pickAll(library.visible);
      return true;
    }
    return false;
  }

  /// Whether Ctrl or Shift is held where songs can be picked: a click
  /// then picks wherever it lands on a row, so the row's artist, album and
  /// version links are off (live check 75d: a Ctrl-click on the album name
  /// opened the album instead of picking).
  final _pickKeysHeld = ValueNotifier(false);

  /// Follows Ctrl and Shift for [_pickKeysHeld]; never handles the key.
  bool _onPickModifiers(KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    _pickKeysHeld.value =
        _canPick && (keyboard.isControlPressed || keyboard.isShiftPressed);
    return false;
  }

  /// The mouse's back and forward side buttons.
  void _onPointerDown(PointerDownEvent event) {
    if (_covered) return;
    if (event.buttons & kBackMouseButton != 0) library.goBack();
    if (event.buttons & kForwardMouseButton != 0) library.goForward();
  }

  /// Shows the playing song in the list it came from. Leaves the search box,
  /// so Enter and letters work on the row found.
  /// The player's "Playing from" for a list shown as [view].
  PlayedFrom _playedFrom(LibraryView view) =>
      PlayedFrom(label: _viewTitle(view), key: view.playKey, place: view);

  /// The panel's "Playing from" line: opens the list the song plays from,
  /// with the song outlined. A VK list is opened afresh, so its songs are in
  /// even when it was played from its card without being opened.
  void _openPlayedFrom() {
    final place = widget.playback.queue.from?.place;
    if (place is LibraryView &&
        place.kind == ViewKind.vkList &&
        place.album != null) {
      library.openList(place.album!);
      // The row is outlined once the list is laid out: before that it never
      // counts as in sight, and Back would come to the same list again.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _goToPlayingSong();
      });
      return;
    }
    _goToPlayingSong();
  }

  void _goToPlayingSong() {
    final track = widget.player.current;
    if (track == null) return;
    _searchFocus.unfocus();
    library.goToSong(track, listRow: widget.playback.queue.contextIndex);
  }

  /// Keys of the jump to a song by typing. They come before the app's other
  /// keys, since Up, Down, Space and Esc mean something else during a jump.
  /// Letters come from Windows' text, so any layout works: Cyrillic has no
  /// physical key of its own. Ctrl and Alt keep their shortcuts, and AltGr
  /// reads as both, so its letters do not jump.
  bool _onJumpKey(KeyEvent event) {
    if (event is KeyUpEvent) return false;
    if (_typing || _covered) return false;
    if (library.view.isPage || library.visible.isEmpty) return false;
    final keyboard = HardwareKeyboard.instance;
    final jump = library.jump;
    final key = event.logicalKey;
    if (keyboard.isAltPressed || keyboard.isMetaPressed) return false;
    if (keyboard.isControlPressed) {
      if (key != LogicalKeyboardKey.backspace || !jump.isTyping) return false;
      jump.backspaceWord();
      return true;
    }
    if (jump.isTyping) {
      if (key == LogicalKeyboardKey.arrowDown) {
        jump.next();
        return true;
      }
      if (key == LogicalKeyboardKey.arrowUp) {
        jump.previous();
        return true;
      }
      if (key == LogicalKeyboardKey.backspace) {
        jump.backspace();
        return true;
      }
    }
    // A held key is not many letters, and it stays with the player below.
    if (event is! KeyDownEvent) return false;
    if (key == LogicalKeyboardKey.escape &&
        (jump.isTyping || jump.row != null)) {
      jump.clear();
      return true;
    }
    final row = jump.row;
    if (key == LogicalKeyboardKey.enter && row != null) {
      jump.clear();
      _play(row);
      return true;
    }
    final character = event.character;
    if (character == null || !_isPrintable(character)) return false;
    // Space only joins letters: on its own it stays play and pause.
    if (key == LogicalKeyboardKey.space && !jump.isTyping) return false;
    jump.type(character);
    return true;
  }

  /// Whether [character] is text, not a control character such as the ones
  /// Enter, Esc, Tab and Backspace come with.
  bool _isPrintable(String character) {
    final code = character.runes.first;
    return code >= 0x20 && code != 0x7F;
  }

  /// The player's keys, listed in [shortcuts]. Not while typing, where they
  /// edit text, nor under a dialog or menu, where the arrows choose. Letters
  /// always need Ctrl: plain letters stay free for jumping to a song by typing.
  bool _onPlayerKey(KeyEvent event) {
    if (_typing || _covered) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed || keyboard.isShiftPressed) return false;
    // Offline mode on or off (plan 20), also with no song loaded.
    if (keyboard.isControlPressed &&
        event is KeyDownEvent &&
        event.physicalKey == PhysicalKeyboardKey.keyO) {
      if (library.offline case final offline?) {
        offline.setByHand(!offline.on);
        return true;
      }
    }
    if (!widget.player.isReady) return false;
    final playback = widget.playback;
    final key = event.logicalKey;
    if (!keyboard.isControlPressed) {
      // A slider reached with Tab keeps the arrows for itself.
      if (_onSlider) return false;
      if (key == LogicalKeyboardKey.arrowUp) {
        playback.stepVolume(volumeKeyStep);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowDown) {
        playback.stepVolume(-volumeKeyStep);
        return true;
      }
      // A held arrow would send a seek every few milliseconds, each of them
      // a new request to the audio server on a stream.
      if (event is KeyRepeatEvent) return false;
      if (key == LogicalKeyboardKey.arrowRight) {
        playback.seekBy(seekKeyStep);
        return true;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        playback.seekBy(-seekKeyStep);
        return true;
      }
      return false;
    }
    if (event is KeyRepeatEvent) return false;
    if (key == LogicalKeyboardKey.arrowRight) {
      playback.next();
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      playback.previous();
      return true;
    }
    // Physical keys, so these also work with the Russian layout.
    final physical = event.physicalKey;
    if (physical == PhysicalKeyboardKey.keyM) {
      playback.toggleMute();
      return true;
    }
    if (physical == PhysicalKeyboardKey.keyS) {
      playback.toggleShuffle();
      return true;
    }
    if (physical == PhysicalKeyboardKey.keyR) {
      playback.cycleRepeat();
      return true;
    }
    return false;
  }

  /// Whether a dialog, a menu or the cover viewer is open over this screen:
  /// Esc is theirs then, and the search box is out of reach.
  bool get _covered => Navigator.of(context).canPop();

  /// Whether the keyboard focus is in a text field. The focus belongs to a
  /// Focus widget inside the EditableText, so the field is an ancestor.
  bool get _typing =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;

  /// Whether the keyboard focus is on a slider.
  bool get _onSlider =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<Slider>() !=
      null;

  @override
  void dispose() {
    _fullPlayerOpen.dispose();
    _phoneSearchOpen.dispose();
    _phoneSearchScope.dispose();
    widget.playlists?.removeListener(_playlistsChanged);
    library.removeListener(_editorViewChanged);
    library.removeListener(_leaveSettingsSearch);
    _edit?.dispose();
    FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKey);
    HardwareKeyboard.instance.removeHandler(_onPickModifiers);
    _pickKeysHeld.dispose();
    _searchFocus.removeListener(_endJumpInSearch);
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _searchFocus.dispose();
    _settingsSearch.dispose();
    super.dispose();
  }

  void _playlistsChanged() => library.listsChanged(isPlaylistRef);

  /// Whether songs of this list can be picked (plan 11 F3): any list of
  /// songs, not a page and not a song's versions (VK uploads, not songs).
  bool get _canPick =>
      !library.view.isPage &&
      library.view.kind != ViewKind.versions &&
      widget.lyrics != null &&
      widget.karaoke != null;

  /// A click on row [index]: Shift adds the range from the last clicked
  /// row, Ctrl picks or unpicks it, and so does a plain click while songs
  /// are picked (user, 2026-11-29); otherwise it plays.
  void _clickRow(int index) {
    final keyboard = HardwareKeyboard.instance;
    final picks = library.picks;
    if (_canPick && keyboard.isShiftPressed) {
      picks.pickRange(library.visible, index);
      return;
    }
    if (_canPick && (keyboard.isControlPressed || picks.active)) {
      _pickRow(index);
      return;
    }
    _play(index);
  }

  /// [child], or while [covered] the picks bar over it at its height
  /// (child kept laid out, unseen), so nothing below moves.
  Widget _underPicksBar(
    bool covered, {
    required double listWidth,
    required Widget child,
  }) => !covered
      ? child
      : Stack(
          children: [
            Visibility.maintain(visible: false, child: child),
            Positioned.fill(
              child: _PicksBar(
                picks: library.picks,
                shown: library.visible,
                onKaraoke: _karaokeOfPicks(),
                width: listWidth,
              ),
            ),
          ],
        );

  /// Picks or unpicks row [index] (Ctrl-click, a long press).
  void _pickRow(int index) {
    library.jump.clear();
    library.picks.toggle(library.visible[index], row: index);
  }

  /// "Karaoke videos..." of the picked songs. Picked in a playlist or an
  /// album, they go into that list's folder, as the whole list's would;
  /// picked anywhere else, straight into the videos folder.
  VoidCallback? _karaokeOfPicks() {
    if (widget.lyrics == null || widget.karaoke == null) return null;
    // Read on the click, not on every frame of the list (review finding).
    return () {
      final songs = [
        for (final track in library.picks.tracks)
          library.byId(track.id) ?? track,
      ];
      final view = library.view;
      final ref = view.album;
      final list =
          ref != null &&
          (view.kind == ViewKind.album ||
              view.kind == ViewKind.vkList && isPlaylistRef(ref));
      final name = list
          ? ref.title
          : songs.length == 1
          ? '1 picked song'
          : '${songs.length} picked songs';
      // Cancel keeps the picks; making the videos ends picking.
      _karaokeOf(
        name,
        songs,
        folder: list ? null : '',
        onStarted: library.picks.clear,
      )?.call();
    };
  }

  /// Plays the visible song at [index], with the visible list as the list
  /// next and previous move in; clicking the song that is already loaded
  /// pauses or resumes it instead of restarting it.
  void _play(int index) {
    library.notePlayedFrom();
    final row = library.visible[index];
    if (_pausesAddedCopy(row)) return;
    // A VK list plays without the songs VK gives no file for (greyed rows):
    // the player would stop on each of them.
    final outside = _outside;
    if (library.view.kind == ViewKind.vkList && outside != null) {
      if (outside.restrictionOf(row.id) != null) return;
      final playable = [
        for (final track in library.visible)
          if (outside.restrictionOf(track.id) == null) track,
      ];
      widget.playback.playFrom(
        playable,
        playable.indexOf(row),
        from: _playedFrom(library.view),
      );
      return;
    }
    widget.playback.playFrom(
      library.visible,
      index,
      from: _playedFrom(library.view),
    );
  }

  /// A click on a song outside the library that the player already has
  /// under another id: + added it while it played (the player has the
  /// library's copy now), or it plays from search and this is its album's
  /// row. The click pauses or resumes it, as on any loaded song. Returns
  /// whether it did.
  bool _pausesAddedCopy(Track row) {
    final player = widget.playback.player;
    final current = player.current;
    if (row.inLibrary || current == null || row.id == current.id) {
      return false;
    }
    if (!_isPlaying(row, current)) return false;
    widget.playback.playOrPause();
    return true;
  }

  /// The artists of [track] by identity, for Stats and the year report
  /// (plan 09, R5); null without the Artists place.
  SongArtists? get _songArtists {
    final artists = widget.artists;
    if (artists == null) return null;
    return (track) => [
      for (final artist in artists.index.artistsOf(track.id))
        (key: artist.key, name: artist.name),
    ];
  }

  /// A Stats or year report artist row: its artist's page by identity.
  void _openArtistRow(RankedRow row) {
    final key = row.key;
    if (key != null) {
      library.openArtist(key);
      return;
    }
    _openArtist(row.name);
  }

  /// A Stats artist row: the artist's page (plan 09, D3); without the
  /// Artists place, or for a text no artist has, Songs with that artist's
  /// chip only, most played in the period first.
  void _openArtist(String artist) {
    final key = widget.artists?.keyForText(artist);
    if (key != null) {
      library.openArtist(key);
      return;
    }
    final filters = library.filters;
    if (filters == null) return;
    filters
      ..showAllSongs()
      ..setRule(FilterRule(FilterField.artist, values: {artist}))
      ..setSort(SongSort.plays);
    library.showView(LibraryView.songs);
  }

  /// Opens [track]'s versions in the list, like an album (plan 03): what
  /// the last search found at once, VK's answer as it comes in.
  void _openVersions(Track track, {bool refresh = false}) =>
      library.openVersions(
        track,
        widget.playback.player.ownRoutesFor(track).firstOrNull,
        refresh: refresh,
      );

  /// Tells the user that the new version of a downloaded song could not be
  /// downloaded (B46): the old download stays and plays.
  void _tellDownloadFailed(ScaffoldMessengerState messenger, String? error) {
    if (error == null || !mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Could not download this version: $error. '
          'The downloaded file stays as it was.',
        ),
      ),
    );
  }

  /// The right-click menu of a row in a song's versions: use it for the
  /// song, back to automatic, and what any song outside the library offers.
  Future<void> _showVersionMenu(
    Track track,
    SongVersion version,
    Offset position,
  ) async {
    final row = library.versionsRow;
    final versions = widget.playback.player.versions;
    if (row == null || versions == null) return;
    final choice = versions.choiceFor(row);
    final inUse = versionInUse(choice, version);
    final picked = choice?.state == VersionState.picked;
    final action = await _showMenuAt<String>(
      position,
      song: track,
      items: [
        if (!inUse)
          const PopupMenuItem(
            key: ValueKey('menu-use-version'),
            value: 'use',
            child: Text('Use this version'),
          ),
        if (picked)
          const PopupMenuItem(
            key: ValueKey('menu-versions-reset'),
            value: 'reset',
            child: Text('Back to automatic'),
          ),
        if (!inUse || picked) const PopupMenuDivider(),
        const PopupMenuItem(
          key: ValueKey('menu-play-next'),
          value: 'play-next',
          child: Text('Play next'),
        ),
        const PopupMenuItem(
          key: ValueKey('menu-add-to-queue'),
          value: 'add-to-queue',
          child: Text('Add to queue'),
        ),
        if (track.hasCover)
          const PopupMenuItem(
            key: ValueKey('menu-view-cover'),
            value: 'view-cover',
            child: Text('View cover'),
          ),
      ],
    );
    if (!mounted || action == null) return;
    final messenger = ScaffoldMessenger.of(context);
    switch (action) {
      case 'use':
        versions.pick(row, version);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '${row.title} now plays this version '
              '(${lengthText(version.file?.seconds ?? version.listedSec.toDouble())}).',
            ),
          ),
        );
        _tellDownloadFailed(
          messenger,
          await widget.playback.versionChanged(row),
        );
      case 'reset':
        versions.reset(row);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              "${row.title} is back to automatic: its next play checks VK's "
              'file again.',
            ),
          ),
        );
        _tellDownloadFailed(
          messenger,
          await widget.playback.versionChanged(row),
        );
      case 'play-next':
        await widget.playback.playNext(track);
      case 'add-to-queue':
        await widget.playback.addToQueue(track);
      case 'view-cover':
        await showCoverViewer(context, library.rowCover(track));
    }
  }

  /// A song's right-click menu: Play next and Add to queue, View cover,
  /// Download or Remove download, put on top of a Stack, and in a Stack,
  /// remove this entry.
  Future<void> _showSongMenu(int index, Offset position) {
    final track = library.visible[index];
    if (library.picks.isPicked(track)) return _showPicksMenu(position);
    return _showTrackMenu(track, position, entryId: library.entryIdAt(index));
  }

  /// The right-click menu of a picked song: what can be done with all the
  /// picked songs (plan 11 F3).
  Future<void> _showPicksMenu(Offset position) async {
    final count = library.picks.count;
    final karaoke = _karaokeOfPicks();
    final choice = await _showMenuAt<String>(
      position,
      items: [
        PopupMenuItem(
          key: const ValueKey('menu-picks-karaoke'),
          value: 'karaoke',
          enabled: karaoke != null,
          child: Text(
            count == 1
                ? 'Karaoke video of the picked song...'
                : 'Karaoke videos of the $count picked songs...',
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          key: ValueKey('menu-picks-clear'),
          value: 'clear',
          child: Text('Stop picking'),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'karaoke':
        karaoke?.call();
      case 'clear':
        library.picks.clear();
    }
  }

  /// The right-click menu of [track], a row of the list or of a page (an
  /// artist's page, plan 09), with [entryId] for a row of History, a Stack
  /// or a playlist.
  Future<void> _showTrackMenu(
    Track track,
    Offset position, {
    int? entryId,
  }) async {
    final version = library.versionOf(track);
    if (version != null) return _showVersionMenu(track, version, position);
    final storage = _storage;
    final collections = widget.collections;
    final downloaded = storage?.stateOf(track).pinned ?? false;
    final inStack = library.view.kind == ViewKind.stack && entryId != null;
    // A song of an album that the library lacks only plays: it has no row
    // that stored audio or a Stack could point at.
    final inLibrary = track.inLibrary;
    final album = library.albumOf(track);
    final hasVersions = canChooseVersion(widget.playback, track);
    // VK's search for the song's versions starts now, so they are in by
    // the time "Versions" is clicked (plan 03).
    if (hasVersions) {
      widget.playback.player.versions!.listOf(
        track,
        widget.playback.player.ownRoutesFor(track).first,
      );
    }
    final showsAlbum =
        library.view.kind == ViewKind.album && library.view.album == album;
    final restricted = _outside?.restrictionOf(track.id) != null;
    // In a playlist the account made, a row is one entry of it (plan 08).
    final playlists = widget.playlists;
    final view = library.view;
    final playlistRef =
        view.kind == ViewKind.vkList &&
            view.album != null &&
            isPlaylistRef(view.album!)
        ? view.album
        : null;
    final playlist = playlistRef == null
        ? null
        : playlists?.playlistOf(playlistRef);
    final entryKey = entryId == null || playlist == null
        ? null
        : _outside?.songOf(entryId)?.key;
    final inMadePlaylist =
        playlist != null &&
        playlist.editable &&
        entryKey != null &&
        playlists!.apiOfSource(playlistRef!.link!.sourceId) != null;
    // Karaoke video (plan 11 D2): for the song the Lyrics place shows (the
    // playing one), whose lines, fit and offset the video uses.
    final karaokeHere =
        widget.karaoke != null &&
        inLibrary &&
        widget.lyrics?.shownKey != null &&
        widget.lyrics?.track?.id == track.id;
    final choice = await _showMenuAt<Object>(
      position,
      song: track,
      items: [
        // A song VK gives no file for cannot play: greyed, nothing queued.
        PopupMenuItem(
          key: const ValueKey('menu-play-next'),
          value: 'play-next',
          enabled: !restricted,
          child: const Text('Play next'),
        ),
        PopupMenuItem(
          key: const ValueKey('menu-add-to-queue'),
          value: 'add-to-queue',
          enabled: !restricted,
          child: const Text('Add to queue'),
        ),
        if (album != null && !showsAlbum)
          const PopupMenuItem(
            key: ValueKey('menu-open-album'),
            value: 'open-album',
            child: Text('Open the album'),
          ),
        if (hasVersions)
          const PopupMenuItem(
            key: ValueKey('menu-versions'),
            value: 'versions',
            child: Text('Versions'),
          ),
        if (canFindSimilar(widget.forYou, track))
          const PopupMenuItem(
            key: ValueKey('menu-similar'),
            value: 'similar',
            child: Text('Similar songs'),
          ),
        if (collections != null && inLibrary)
          collections.isFavorite(track.id)
              ? const PopupMenuItem(
                  key: ValueKey('menu-unfavorite'),
                  value: 'unfavorite',
                  child: Text('Remove from Favorites'),
                )
              : const PopupMenuItem(
                  key: ValueKey('menu-favorite'),
                  value: 'favorite',
                  child: Text('Add to Favorites'),
                ),
        if (canAddToPlaylist(playlists, track))
          const PopupMenuItem(
            key: ValueKey('menu-add-to-playlist'),
            value: 'add-to-playlist',
            child: Text('Add to playlist...'),
          ),
        if (track.hasCover ||
            (storage != null && inLibrary) ||
            karaokeHere ||
            inStack ||
            inMadePlaylist)
          const PopupMenuDivider(),
        if (karaokeHere)
          const PopupMenuItem(
            key: ValueKey('menu-karaoke'),
            value: 'karaoke',
            child: Text('Karaoke video...'),
          ),
        if (track.hasCover)
          const PopupMenuItem(
            key: ValueKey('menu-view-cover'),
            value: 'view-cover',
            child: Text('View cover'),
          ),
        if (storage != null && inLibrary && !downloaded)
          const PopupMenuItem(
            key: ValueKey('menu-download'),
            value: 'download',
            child: Text('Download'),
          ),
        if (storage != null && inLibrary && downloaded)
          const PopupMenuItem(
            key: ValueKey('menu-remove-download'),
            value: 'remove',
            child: Text('Remove download'),
          ),
        if (inStack)
          const PopupMenuItem(
            key: ValueKey('menu-remove-from-stack'),
            value: 'unstack',
            child: Text('Remove from this Stack'),
          ),
        if (inMadePlaylist)
          const PopupMenuItem(
            key: ValueKey('menu-remove-from-playlist'),
            value: 'remove-from-playlist',
            child: Text('Remove from this playlist'),
          ),
        if (collections != null && inLibrary) ...[
          const PopupMenuDivider(),
          // The phone's sheet asks for the Stack in a second sheet: the
          // Stacks would make the first one long (plan 17 B7).
          if (_menusAsSheets)
            const PopupMenuItem(
              key: ValueKey('menu-stack'),
              value: 'stack',
              child: Text('Put on top of a Stack...'),
            )
          else
            ...stackMenuItems(collections),
        ],
        ..._accountMenuItems(track),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _RemoveFrom(:final sourceId):
        await _removeSong(track, onlySource: sourceId);
      case _AddTo(:final sourceId):
        await _addToAccount(track, sourceId);
      case 'open-album':
        library.openAlbum(track);
      case 'versions':
        _openVersions(track);
      case 'similar':
        await openSimilar(context, widget.forYou!, library, track);
      case 'play-next':
        await widget.playback.playNext(track);
      case 'add-to-queue':
        await widget.playback.addToQueue(track);
      case 'view-cover':
        await showCoverViewer(context, library.rowCover(track));
      case 'download':
        final messenger = ScaffoldMessenger.of(context);
        final error = await widget.playback.download(track);
        if (error != null) {
          messenger.showSnackBar(
            SnackBar(content: Text('Download failed: $error')),
          );
        }
      case 'remove':
        widget.playback.removeDownload(track);
      case 'karaoke':
        await exportShownKaraoke(
          context,
          lyrics: widget.lyrics!,
          exports: widget.karaoke!,
          hearer: widget.lyricsHearer,
          fitter: widget.lyricsFitter,
          onChangeLyrics: library.openLyricsChoices,
        );
      case 'favorite':
        collections!.setFavorite(track, true);
      case 'unfavorite':
        collections!.setFavorite(track, false);
      case 'unstack':
        collections!.removeStackEntry(entryId!);
      case 'add-to-playlist':
        await showAddToPlaylist(
          context,
          playlists: playlists!,
          track: track,
          position: position,
          sheet: _menusAsSheets,
        );
      case 'remove-from-playlist':
        removeFromPlaylist(
          context,
          playlists: playlists!,
          ref: playlistRef!,
          songKey: entryKey!,
        );
      case 'stack':
        final stackChoice = await _showMenuAt<int>(
          position,
          song: track,
          items: stackMenuItems(collections!),
        );
        if (!mounted || stackChoice == null) return;
        await addToStackChoice(context, collections, track, stackChoice);
      case final int stackChoice:
        await addToStackChoice(context, collections!, track, stackChoice);
    }
  }

  /// VK's part of the search, when it is shown: not while offline mode is
  /// on (plan 20), as its songs stream from VK.
  CatalogSearch? get _catalogShown {
    final catalog = widget.catalog;
    if (catalog == null || !catalog.active) return null;
    if (library.offline?.on ?? false) return null;
    return catalog;
  }

  /// Whether menus open as bottom sheets: the phone (plan 17 B7). The PC
  /// keeps popup menus.
  bool get _menusAsSheets => _phone;

  /// A menu at [position]: a popup menu, or a bottom sheet headed by [song]
  /// in the phone's new layout (lib/ui/menu_sheet.dart).
  Future<T?> _showMenuAt<T>(
    Offset position, {
    required List<PopupMenuEntry<T>> items,
    Track? song,
  }) => showMenuAt<T>(
    context,
    position: position,
    items: items,
    sheet: _menusAsSheets,
    song: song,
  );

  @override
  Widget build(BuildContext context) {
    final artists = widget.artists;
    final screen = _screen(context);
    return artists == null
        ? screen
        : ArtistLinkScope(
            artists: artists,
            onOpen: (key) {
              library.jump.clear();
              library.openArtist(key);
            },
            child: screen,
          );
  }

  Widget _screen(BuildContext context) {
    if (_phone) {
      return ListenableBuilder(
        listenable: _settings,
        builder: (context, _) {
          // The row height scrolling to a song counts with (plan 17 B6).
          library.rowExtent = phoneRowHeight;
          // The + is plain on the phone (user, 2026-12-11).
          return PlainAddButtons(child: _materialPhoneScreen(context));
        },
      );
    }
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final roomForPanel =
              width >= sidePanelMinWidth &&
              constraints.maxHeight >= sidePanelMinHeight;
          final roomForSidebar = width >= fullSidebarMinWidth;
          final sidePanel = roomForPanel && _settings.dock == PlayerDock.side;
          final colors = OwnColors.of(context);
          final rail = _settings.rail || !roomForSidebar;
          final listWidth =
              width -
              (rail ? railWidth : sidebarWidth) -
              (sidePanel ? sidePanelWidth : 0);
          final showAlbum = listWidth >= albumColumnMinWidth;
          final tight = constraints.maxHeight < tightWindowHeight;
          // Messages ("Cannot play: ...") float over the song list only:
          // the insets keep them off the sidebar and the side panel, and
          // the bottom bar below is the Scaffold's, so they sit above it.
          // Covering the player for 4 s ate clicks on the seek bar.
          final theme = Theme.of(context);
          final messages = theme.snackBarTheme.copyWith(
            insetPadding: EdgeInsets.fromLTRB(
              (rail ? railWidth : sidebarWidth) + 16,
              0,
              (sidePanel ? sidePanelWidth : 0) + 16,
              16,
            ),
          );
          return Theme(
            data: theme.copyWith(snackBarTheme: messages),
            child: Listener(
              onPointerDown: _onPointerDown,
              child: Scaffold(
                backgroundColor: colors.bg,
                bottomNavigationBar: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.devices case final devices?)
                      ContinueBar(
                        devices: devices,
                        playback: widget.playback,
                        trackOf: (key) => devices.trackOf?.call(key),
                      ),
                    if (!sidePanel)
                      DockBar(
                        playback: widget.playback,
                        collections: widget.collections,
                        thumbnails: _settings.thumbnails,
                        canDockSide: roomForPanel,
                        onDockSide: () => _settings.dockTo(PlayerDock.side),
                        onGoToSong: _goToPlayingSong,
                        onOpenAlbum: library.openAlbum,
                        onOpenVersions: _openVersions,
                        addButton: _playerAdd,
                        compact: !roomForSidebar,
                        lyricsButton: _lyricsButton(),
                        moreItems: _playerMore,
                      ),
                    if (widget.karaoke case final karaoke?)
                      KaraokeStatusRow(exports: karaoke),
                    if (widget.sync case final sync?)
                      SyncStatusBar(
                        sync: sync,
                        account: widget.account,
                        sources: widget.sources,
                        onOpenSettings: () => library.showView(
                          const LibraryView(ViewKind.settings),
                        ),
                        devicesStatus: widget.devices == null
                            ? null
                            : DevicesStatusChip(
                                devices: widget.devices!,
                                onOpenSettings: () => library.showView(
                                  const LibraryView(ViewKind.settings),
                                ),
                              ),
                      ),
                  ],
                ),
                body: Column(
                  children: [
                    if (library.offline case final offline?)
                      OfflineBar(offline: offline),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              library,
                              ?widget.collections,
                              ?_storage,
                              ?widget.player.versions,
                              ?library.filters,
                              ?widget.artists,
                            ]),
                            builder: (context, _) {
                              final counts = _storedCounts();
                              return Sidebar(
                                library: library,
                                collections: widget.collections,
                                downloads: counts.downloaded,
                                stored: counts.stored,
                                changed: library.changedCount,
                                showForYou: widget.forYou != null,
                                showPlaylists: widget.playlists != null,
                                showArtists: widget.artists != null,
                                artists: widget.artists?.builtIndex?.length,
                                rail: rail,
                                canExpand: roomForSidebar,
                                onToggleRail: _settings.toggleRail,
                              );
                            },
                          ),
                          Expanded(
                            child: _main(
                              colors,
                              showAlbum: showAlbum,
                              tight: tight,
                              listWidth: listWidth,
                            ),
                          ),
                          if (sidePanel)
                            NowPlayingPanel(
                              playback: widget.playback,
                              collections: widget.collections,
                              thumbnails: _settings.thumbnails,
                              onDockBottom: () =>
                                  _settings.dockTo(PlayerDock.bottom),
                              onGoToSong: _goToPlayingSong,
                              onOpenAlbum: library.openAlbum,
                              onOpenVersions: _openVersions,
                              addButton: _foundAdd,
                              onOpenFrom: _openPlayedFrom,
                              songButtons: (track) =>
                                  _songButtons(track, roomy: true),
                              lyricsButton: _lyricsButton(),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// How many songs are downloaded and how many have any stored copy.
  ({int downloaded, int stored}) _storedCounts() {
    final storage = _storage;
    var downloaded = 0;
    var stored = 0;
    for (final track in library.all) {
      final state =
          storage?.stateOf(track) ??
          (path: track.localPath, pinned: track.pinned);
      if (state.path == null) continue;
      stored++;
      if (state.pinned) downloaded++;
    }
    return (downloaded: downloaded, stored: stored);
  }

  /// Search and toggles, the view's title, and its songs.
  Widget _main(
    OwnColors colors, {
    required bool showAlbum,
    required bool tight,
    required double listWidth,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, tight ? 4 : 14, 20, tight ? 4 : 14),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    // Rebuilt when the place changes: Settings has a box
                    // of its own.
                    child: ListenableBuilder(
                      listenable: library,
                      builder: (context, _) => _SearchField(
                        controller: _searchText,
                        focusNode: _searchFocus,
                        hint: _searchesSettings
                            ? 'Search settings'
                            : 'Search artist, title or album',
                        onSubmitted: () {
                          if (_searchesSettings) return;
                          if (library.visible.isNotEmpty) _play(0);
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              IconButton(
                key: const ValueKey('toggle-thumbnails'),
                tooltip: 'Thumbnails on or off',
                isSelected: _settings.thumbnails,
                style: IconButton.styleFrom(
                  backgroundColor: _settings.thumbnails
                      ? colors.accentBg
                      : null,
                  foregroundColor: _settings.thumbnails
                      ? colors.accent
                      : colors.dim,
                ),
                onPressed: _settings.toggleThumbnails,
                icon: const Icon(Icons.grid_view_rounded),
              ),
              IconButton(
                key: const ValueKey('keyboard-help'),
                tooltip: 'Keyboard shortcuts (F1 or Ctrl+/)',
                onPressed: () => showShortcutsHelp(
                  context,
                  editing: library.view.kind == ViewKind.lyricsEdit,
                ),
                icon: const Icon(Icons.keyboard_outlined),
              ),
              IconButton(
                key: const ValueKey('toggle-theme'),
                tooltip: _settings.dark
                    ? 'Switch to light theme'
                    : 'Switch to dark theme',
                onPressed: _settings.toggleTheme,
                icon: Icon(
                  _settings.dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _content(
            colors,
            showAlbum: showAlbum,
            tight: tight,
            listWidth: listWidth,
          ),
        ),
      ],
    );
  }

  /// The place's heading, its filters and its songs or page: the part under
  /// the desktop's search row and under the phone's title (plan 14 C2).
  Widget _content(
    OwnColors colors, {
    required bool showAlbum,
    required bool tight,
    required double listWidth,
  }) {
    final narrowBar = listWidth < filterChipsMinWidth;
    final periodBesideTitle = listWidth >= periodBesideTitleMinWidth;
    return ListenableBuilder(
      listenable: Listenable.merge([
        library,
        library.jump,
        library.picks,
        _pickKeysHeld,
        ?widget.lyrics,
        // Its stage shows in the Lyrics heading's line; it tells only
        // when that text changes (at most once per percent).
        ?widget.lyricsFitter,
        ?widget.lyricsHearer,
        ?_storage,
        ?widget.collections,
        ?widget.player.versions,
        ?library.filters,
        ?widget.catalog,
        ?widget.remover,
        ?widget.forYou,
        ?widget.playlists,
        ?widget.artists,
        _phoneSearchScope,
      ]),
      builder: (context, _) {
        final view = library.view;
        final filters = view.kind == ViewKind.songs ? library.filters : null;
        final playColumns = filters == null || listWidth < playColumnsMinWidth
            ? PlayColumns.none
            : listWidth >= allPlayColumnsMinWidth
            ? PlayColumns.all
            : PlayColumns.some;
        final statsFilters =
            view.kind == ViewKind.stats || view.kind == ViewKind.statsTop
            ? library.filters
            : null;
        final sourceChips =
            (view.isPage && !view.followsSource) ||
                view.kind == ViewKind.versions ||
                view.kind == ViewKind.vkList ||
                library.filterSources.length < 2
            ? null
            : _SourceFilter(library: library, tight: tight);
        final filterBar = filters == null
            ? null
            : FilterBar(
                filters: filters,
                songs: library.all,
                settings: _settings,
                // A short window keeps three song rows: the bar folds
                // into the title row.
                narrow: narrowBar || tight,
                sources: sourceChips,
                period: periodBesideTitle && !tight
                    ? null
                    : PeriodControls(
                        filters: filters,
                        settings: _settings,
                        narrow: narrowBar,
                        compact: tight,
                      ),
              );
        final artists = widget.artists;
        // The new phone layout's song lists of a tab: one "N songs . sort"
        // line with Filter and Shuffle in place of the heading and the
        // filter bar, which move into the Filter sheet (plan 17 B6).
        // History has no such line: its plays go by day (B11).
        final phoneLine =
            _phone &&
            !view.isPage &&
            view.kind != ViewKind.history &&
            _isPhoneTabPage(view);
        // The new phone layout's own heading for places opened from a tab
        // (the app bar with the place's actions) and for the tab pages
        // with heading buttons (plan 17 B8).
        final phoneHeading = !phoneLine && _phoneDrawsHeading(view);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (phoneHeading)
              ..._phoneHeading(
                view,
                filters: filters,
                sourceChips: sourceChips,
                listWidth: listWidth,
              )
            else if (phoneLine)
              _underPicksBar(
                library.picks.active && _canPick,
                listWidth: listWidth,
                // The search's chips in the count's place (B9).
                child: _phoneSearching(view)
                    ? _searchScopeChips()
                    : _phoneListLine(
                        filters: filters,
                        sourceChips: sourceChips,
                        listWidth: listWidth,
                      ),
              )
            // An artist's page draws its own heading: photo, name,
            // Play (plan 09, D2).
            else if (view.kind != ViewKind.artist || artists == null)
              _underPicksBar(
                tight && library.picks.active && _canPick,
                listWidth: listWidth,
                child: _ViewHeading(
                  // The phone's top bar names the place (plan 14 C2).
                  title: _phone ? '' : filters?.view?.name ?? _viewTitle(view),
                  count: view.kind == ViewKind.artists && artists != null
                      ? artistCountText(
                          artists.shown(library.searchText.text).length,
                          artists.shownIndex.length,
                        )
                      : view.kind == ViewKind.lyricsChoices
                      ? _lyricsFoundText()
                      : view.isPage
                      ? null
                      : _countLabel(),
                  jump: library.jump,
                  tight: tight,
                  // The phone's top bar has the Back arrow.
                  onBack: view.hasBack && !_phone ? library.goBack : null,
                  detail: view.kind == ViewKind.lyricsEdit && _edit != null
                      ? lyricsEditDetail(_edit!)
                      : view.kind == ViewKind.versions
                      ? _versionsDetail()
                      : view.kind == ViewKind.lyrics
                      ? _lyricsDetail()
                      : view.kind == ViewKind.lyricsChoices
                      ? _lyricsChoicesDetail()
                      : view.kind == ViewKind.settings
                      ? 'Changes apply at once'
                      : _albumDetail(view),
                  actions: [
                    if (view.kind == ViewKind.artists && artists != null)
                      ArtistSortButtons(
                        artists: artists,
                        compact: listWidth < filterChipsMinWidth,
                      ),
                    if (view.kind == ViewKind.versions) _versionsSearch(),
                    if (view.kind == ViewKind.lyricsChoices &&
                        widget.lyrics != null)
                      _lyricsAskAgain(widget.lyrics!),
                    if (view.kind == ViewKind.lyrics &&
                        switch (widget.lyrics?.state) {
                          // Another version's words have no timing to
                          // move until fitted (G4c).
                          LyricsShown(:final lyrics) =>
                            widget.lyrics!.timedOf(lyrics).timed,
                          _ => false,
                        })
                      LyricsTimingControl(
                        lyrics: widget.lyrics!,
                        compact: listWidth < lyricsHeadingWordsWidth,
                        tiny: listWidth < karaokeHeadingMinWidth,
                      ),
                    // Lines / Words, for lyrics with word times (J6).
                    if (view.kind == ViewKind.lyrics &&
                        switch (widget.lyrics?.state) {
                          LyricsShown(:final lyrics) =>
                            widget.lyrics!.timedOf(lyrics).hasWordTimes,
                          _ => false,
                        })
                      LyricsFollowButton(
                        byWord: _settings.lyricsByWord,
                        onChanged: _settings.setLyricsByWord,
                        compact: listWidth < lyricsHeadingWordsWidth,
                      ),
                    // The heading's rule (user, 2026-11-25): every
                    // button has its words while all of them fit, else
                    // all are icons with their words in the tooltip.
                    if (view.kind == ViewKind.lyrics &&
                        widget.lyricsFitter != null)
                      LyricsFitButton(
                        fitter: widget.lyricsFitter!,
                        compact: listWidth < lyricsHeadingWordsWidth,
                        onChoose: library.openLyricsChoices,
                      ),
                    if (view.kind == ViewKind.lyrics &&
                        widget.lyricsHearer != null)
                      HearHeadingButton(
                        hearer: widget.lyricsHearer!,
                        compact: listWidth < lyricsHeadingWordsWidth,
                      ),
                    // Not in the smallest window, where the heading
                    // has no room left: the playing song's menu has it.
                    if (view.kind == ViewKind.lyrics &&
                        widget.lyrics != null &&
                        widget.karaoke != null &&
                        listWidth >= karaokeHeadingMinWidth)
                      KaraokeHeadingButton(
                        lyrics: widget.lyrics!,
                        exports: widget.karaoke!,
                        hearer: widget.lyricsHearer,
                        fitter: widget.lyricsFitter,
                        compact: listWidth < lyricsHeadingWordsWidth,
                        onChangeLyrics: library.openLyricsChoices,
                      ),
                    if (view.kind == ViewKind.lyricsEdit && _edit != null)
                      LyricsEditActions(
                        session: _edit!,
                        compact: listWidth < lyricsEditLabelWidth,
                        onTapping: _setTapping,
                        onCancel: () => unawaited(_cancelEditor()),
                        onSave: _saveEditor,
                      ),
                    if (view.kind == ViewKind.lyrics &&
                        widget.lyrics?.track != null)
                      _lyricsEditButton(
                        compact: listWidth < lyricsHeadingWordsWidth,
                      ),
                    if (view.kind == ViewKind.lyrics &&
                        widget.lyrics?.track != null)
                      _lyricsChooseButton(
                        compact: listWidth < lyricsHeadingWordsWidth,
                      ),
                    ?_albumAddAll(view, tight: tight),
                    ?_albumMenu(view),
                    ?_listActions(
                      view,
                      compact: listWidth < listActionsCompactWidth,
                    ),
                    if (view.kind == ViewKind.playlists &&
                        widget.playlists != null)
                      NewPlaylistButton(
                        playlists: widget.playlists!,
                        onMade: library.openList,
                        source: library.sourceFilter,
                        compact: listWidth < filterChipsMinWidth,
                      ),
                    if (view.kind == ViewKind.yearReport &&
                        library.filters != null)
                      YearArrows(
                        year: view.year!,
                        firstYear: switch (library.filters!.firstPlayMs) {
                          final ms? => DateTime.fromMillisecondsSinceEpoch(
                            ms,
                          ).year,
                          null => null,
                        },
                        thisYear: library.filters!.now.year,
                        onYear: library.showYearReport,
                      ),
                    if (statsFilters != null)
                      PeriodControls(
                        filters: statsFilters,
                        settings: _settings,
                        narrow: listWidth < statsPeriodButtonsMinWidth,
                        compact: tight,
                      ),
                    if (filters != null && periodBesideTitle && !tight)
                      PeriodControls(
                        filters: filters,
                        settings: _settings,
                        narrow: false,
                      ),
                    if (tight && filterBar != null)
                      // One line that scrolls sideways, like the source
                      // chips: the list keeps its rows.
                      Flexible(
                        flex: 3,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: SingleChildScrollView(
                            key: const ValueKey('filter-bar-scroll'),
                            scrollDirection: Axis.horizontal,
                            child: filterBar,
                          ),
                        ),
                      ),
                  ],
                  // A song's versions are one song: nothing to filter.
                  // On Songs the source chips join the filter chips.
                  filter: filters == null ? sourceChips : null,
                  filterTakesRoom: view.followsSource,
                ),
              ),
            if (filterBar != null && !tight && !phoneLine && !phoneHeading)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
                child: filterBar,
              ),
            // In the column titles' place, at their height, so the
            // rows stay under the mouse when picking starts; a short
            // window has no titles: the bar covers the heading there.
            if (!tight &&
                !phoneLine &&
                !phoneHeading &&
                library.picks.active &&
                _canPick)
              _underPicksBar(
                true,
                listWidth: listWidth,
                child: _ListHeader(
                  numbered: !_settings.thumbnails,
                  showAlbum: showAlbum,
                  playColumns: playColumns,
                  filters: filters,
                ),
              )
            else if (!tight &&
                !_phone &&
                !view.isPage &&
                (library.visible.isNotEmpty || _catalogShown != null))
              _ListHeader(
                numbered: !_settings.thumbnails,
                showAlbum: showAlbum,
                playColumns: playColumns,
                filters: filters,
              ),
            Expanded(
              child: view.kind == ViewKind.stacks
                  ? _stacksPage(colors)
                  : view.kind == ViewKind.settings
                  ? SettingsPage(
                      features: widget.offered,
                      settings: _settings,
                      sync: widget.sync,
                      accounts: widget.account,
                      sources: widget.sources,
                      catalog: widget.catalog,
                      storage: _storage,
                      offline: library.offline,
                      backup: widget.backup,
                      readable: widget.readable,
                      search: _settingsSearch,
                      autoStart: widget.autoStart,
                      devices: widget.devices,
                      // Groups that open pages on the new phone layout
                      // (plan 17 B13).
                      phoneGroups: _phone,
                      // The song playing and the songs being heard,
                      // fitted or made into karaoke keep their files
                      // (plan 13 C1, review).
                      inUse: () => {
                        ?widget.player.current?.id,
                        ?widget.lyricsHearer?.job?.track.id,
                        ?widget.lyricsFitter?.job?.track?.id,
                        ?widget.karaoke?.job?.request.track.id,
                      },
                    )
                  : view.kind == ViewKind.lyricsEdit && _edit != null
                  ? LyricsEditPage(
                      session: _edit!,
                      position: () => widget.player.position,
                      positions: () => widget.player.isReady
                          ? widget.player.positions
                          : null,
                      seek: widget.playback.seek,
                      songPlaying: _editedSongPlaying,
                      onPlaySong: () => unawaited(
                        widget.playback.playFrom([_edit!.track], 0),
                      ),
                    )
                  : view.kind == ViewKind.lyrics && widget.lyrics != null
                  ? LyricsPage(
                      lyrics: widget.lyrics!,
                      current: () => widget.player.current,
                      currentStream: widget.player.currentStream,
                      position: () => widget.player.position,
                      positions: () => widget.player.isReady
                          ? widget.player.positions
                          : null,
                      seek: widget.playback.seek,
                      onChoose: library.openLyricsChoices,
                      onWrite: _openEditor,
                      hearer: widget.lyricsHearer,
                      byWord: _settings.lyricsByWord,
                      isPlaying: () => widget.player.playing.value,
                    )
                  : view.kind == ViewKind.lyricsChoices && widget.lyrics != null
                  ? LyricsChoicesPage(
                      lyrics: widget.lyrics!,
                      current: () => widget.player.current,
                      currentStream: widget.player.currentStream,
                      position: () => widget.player.position,
                      positions: () => widget.player.isReady
                          ? widget.player.positions
                          : null,
                      seek: widget.playback.seek,
                      onUsed: library.goBack,
                      fitter: widget.lyricsFitter,
                      hearer: widget.lyricsHearer,
                      settings: _settings,
                    )
                  : statsFilters != null && _phone
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: _phoneStats(view, statsFilters),
                    )
                  : statsFilters != null
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: StatsPage(
                        filters: statsFilters,
                        songs: library.all,
                        onPlay: (list, index) =>
                            widget.playback.playFrom(list, index),
                        onOpenArtist: _openArtistRow,
                        artistsOf: _songArtists,
                        onOpenAlbum: library.openAlbum,
                        onOpenYear: library.openYearReport,
                        devices: _statsDevices(),
                      ),
                    )
                  : view.kind == ViewKind.yearReport && library.filters != null
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: YearReportPage(
                        filters: library.filters!,
                        songs: library.all,
                        year: view.year!,
                        onPlay: (list, index) =>
                            widget.playback.playFrom(list, index),
                        onOpenArtist: _openArtistRow,
                        artistsOf: _songArtists,
                        deviceName: _statsDeviceName(library.filters!),
                      ),
                    )
                  : view.kind == ViewKind.forYou && widget.forYou != null
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: ForYouPage(
                        forYou: widget.forYou!,
                        library: library,
                        playback: widget.playback,
                        catalog: widget.catalog,
                        onAdd: _addFound,
                        phone: _phone,
                      ),
                    )
                  : view.kind == ViewKind.artists && artists != null
                  ? ArtistsPage(artists: artists, library: library)
                  : view.kind == ViewKind.artist &&
                        artists != null &&
                        view.artist != null
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: ArtistPage(
                        artistKey: view.artist!,
                        pills: sourceChips,
                        backButton: !_phone,
                        artists: artists,
                        library: library,
                        playback: widget.playback,
                        outside: _outside,
                        songRow:
                            (
                              track, {
                              required number,
                              required onTap,
                              popular = false,
                            }) => _pageRow(
                              track,
                              number: number,
                              onTap: onTap,
                              popular: popular,
                              showAlbum: showAlbum,
                            ),
                      ),
                    )
                  : view.kind == ViewKind.playlists && widget.playlists != null
                  ? NowPlayingScope(
                      playback: widget.playback,
                      child: PlaylistsPage(
                        playlists: widget.playlists!,
                        library: library,
                        playback: widget.playback,
                        phone: _phone,
                      ),
                    )
                  : view.isLater || view.kind == ViewKind.playlists
                  ? _LaterPage(view: view)
                  : _songList(
                      colors,
                      showAlbum: showAlbum,
                      playColumns: playColumns,
                      listWidth: listWidth,
                    ),
            ),
          ],
        );
      },
    );
  }

  /// "12 songs", "1 song", or "3 of 12 songs" while a search filters them
  /// ("versions" for a song's versions).
  /// The new phone layout's line over a tab's songs (plan 17 B6): how many
  /// songs and their order, Filter (the period, the filters, the accounts
  /// and the order, in a sheet) and Shuffle. Places opened from a tab
  /// (plan 17 B8) give their own [text] in place of the count, their own
  /// buttons in [trailing] (an album's Add, a VK list's Play), and leave
  /// out Shuffle where it makes no sense ([shuffle] false: a song's
  /// versions, a VK list with its own Shuffle).
  Widget _phoneListLine({
    required SongFilters? filters,
    required Widget? sourceChips,
    required double listWidth,
    String? text,
    List<Widget> trailing = const [],
    bool shuffle = true,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final sort = filters == null ? null : songSortName(filters.sort);
    final filtered = filters != null && filters.filter != const SongFilter();
    final words =
        text ?? (sort == null ? _countLabel() : '${_countLabel()} · $sort');
    return SizedBox(
      key: const ValueKey('phone-list-line'),
      height: 48,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                words,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
              ),
            ),
            if (filters != null || sourceChips != null)
              IconButton(
                key: const ValueKey('list-filter'),
                tooltip: 'Filter and sort',
                isSelected: filtered || library.sourceFilter != null,
                selectedIcon: Icon(Icons.filter_list, color: scheme.primary),
                onPressed: () => _showFilterSheet(filters, listWidth),
                icon: const Icon(Icons.filter_list),
              ),
            ...trailing,
            if (shuffle)
              IconButton(
                key: const ValueKey('list-shuffle'),
                tooltip: 'Shuffle',
                onPressed: library.visible.isEmpty ? null : _shuffleShown,
                icon: const Icon(Icons.shuffle),
              ),
          ],
        ),
      ),
    );
  }

  /// Plays the songs shown in a random order: shuffle on, from a random
  /// song.
  void _shuffleShown() {
    final count = library.visible.length;
    if (count == 0) return;
    if (!widget.playback.shuffle) widget.playback.toggleShuffle();
    _play(Random().nextInt(count));
  }

  /// The Filter sheet of the new phone layout: what the PC shows over its
  /// song list (the period, the filter chips, the accounts) and the order
  /// its column titles set.
  void _showFilterSheet(SongFilters? filters, double listWidth) {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheet) => ListenableBuilder(
          listenable: Listenable.merge([library, ?filters]),
          builder: (sheet, _) {
            final sources = library.filterSources.length < 2
                ? null
                : _SourceFilter(library: library, tight: false);
            final scheme = Theme.of(sheet).colorScheme;
            Widget heading(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
              child: Text(
                text,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: scheme.primary,
                ),
              ),
            );
            return SingleChildScrollView(
              key: const ValueKey('filter-sheet'),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (filters != null) ...[
                    heading('Period'),
                    // Wider than a small phone's sheet with a long period
                    // name: it scrolls sideways rather than overflow.
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: PeriodControls(
                        filters: filters,
                        settings: _settings,
                        narrow: true,
                      ),
                    ),
                    heading('Order'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final sort in SongSort.values)
                          ChoiceChip(
                            key: ValueKey('sort-${sort.name}'),
                            label: Text(songSortName(sort)),
                            selected: filters.sort == sort,
                            onSelected: (_) => sort == SongSort.library
                                ? filters.resetSort()
                                : filters.sortBy(sort),
                            avatar:
                                filters.sort == sort && sort != SongSort.library
                                ? Icon(
                                    filters.descending
                                        ? Icons.arrow_downward
                                        : Icons.arrow_upward,
                                    size: 18,
                                  )
                                : null,
                            showCheckmark: false,
                          ),
                      ],
                    ),
                    heading('Filters'),
                    FilterBar(
                      filters: filters,
                      songs: library.all,
                      settings: _settings,
                      narrow: true,
                      sources: null,
                      period: null,
                    ),
                  ],
                  if (sources != null) ...[heading('Accounts'), sources],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  String _countLabel() {
    final all = library.viewCount;
    final noun = library.view.kind == ViewKind.versions ? 'version' : 'song';
    final songs = all == 1 ? '1 $noun' : '$all ${noun}s';
    final shown = library.visible.length;
    return shown == all ? songs : '$shown of $songs';
  }

  /// The line under an album's title: its artist and how far its list got.
  /// The Lyrics place's line under its title: the song it shows.
  /// With lyrics shown it names their source too: the credit line above
  /// the lines scrolls away while they follow the song.
  String? _lyricsDetail() {
    final lyrics = widget.lyrics;
    final track = lyrics?.track;
    if (lyrics == null || track == null) return null;
    final song = track.artist.isEmpty
        ? track.title
        : '${track.title} - ${track.artist}';
    final state = lyrics.state;
    final hearing = widget.lyricsHearer?.stageOf(lyrics.shownKey);
    if (hearing != null) return '$song · ${hearStageText(hearing)}';
    if (state is! LyricsShown) return song;
    final source = state.lyrics.source;
    if (source == heardSource) {
      final offset = lyrics.shownOffset;
      return '$song · heard by the app'
          '${lyrics.chosen == source ? ', your choice' : ''}'
          '${lyrics.heard?.rough ?? false ? ', rough' : ''}'
          '${offset == 0 ? '' : ', ${lyricsOffsetText(offset)}'}';
    }
    if (source == editedSource) {
      final offset = lyrics.timedOf(state.lyrics).timed
          ? lyrics.shownOffset
          : 0;
      return '$song · edited by you'
          '${lyrics.isFitted(state.lyrics) ? ', fitted to this recording' : ''}'
          '${offset == 0 ? '' : ', ${lyricsOffsetText(offset)}'}';
    }
    // As shown: plain words fitted to the recording are timed (H2).
    final offset = lyrics.timedOf(state.lyrics).timed ? lyrics.shownOffset : 0;
    final fit = lyrics.fitFor(state.lyrics);
    final other = fit == null && state.lyrics.timed
        ? lyrics.otherVersionOf(state.lyrics)
        : null;
    final stage = widget.lyricsFitter?.stageOf(lyrics.shownKey, source);
    if (stage != null) {
      return '$song · from ${lyricsSourceLabel(source)} · '
          '${fitStageText(stage)}';
    }
    return '$song · from ${lyricsSourceLabel(source)}'
        '${lyrics.chosen == source ? ', your choice' : ''}'
        '${fit == null
            ? ''
            : fit.fits
            ? state.lyrics.timed
                  ? ', fitted to this recording'
                  : ', words timed by fitting to this recording'
            : ', may not match this recording'}'
        '${other == null ? '' : ', words of another version'}'
        '${offset == 0 ? '' : ', ${lyricsOffsetText(offset)}'}'
        // Plan 18 B2, B3b: the user's choice on this device, or why a kept
        // fit does not hold here.
        '${switch ((lyrics.fitChoiceOf(state.lyrics), lyrics.fitMissOf(state.lyrics))) {
          (true, _) when fit?.fits ?? false => ', your choice on this device',
          (false, _) => ', fit not used on this device (your choice)',
          (_, final miss?) => ', not fitted here: ${fitMissText(miss)}',
          _ => '',
        }}';
  }

  /// The chooser's count beside its title: how many sources have lyrics.
  String? _lyricsFoundText() {
    final choices = widget.lyrics?.choices ?? const <LyricsChoice>[];
    if (choices.isEmpty) return null;
    final found = choices.where((choice) => choice.lyrics != null).length;
    return '$found found';
  }

  /// The chooser's line under its title: whose lyrics the Lyrics place
  /// shows, and whether the app or the user picked them.
  String? _lyricsChoicesDetail() {
    final lyrics = widget.lyrics;
    final track = lyrics?.track;
    if (lyrics == null || track == null) return null;
    final choices = lyrics.choices;
    final asking = choices
        .where((choice) => choice.status == LyricsChoiceStatus.asking)
        .length;
    final chosen = lyrics.chosen;
    final source = chosen ?? lyrics.automatic;
    final shown = choices
        .where((choice) => choice.source == source)
        .firstOrNull;
    final song = track.artist.isEmpty
        ? track.title
        : '${track.title} - ${track.artist}';
    final shows = source == editedSource
        ? ' Shows your edit: it comes first until you pick other lyrics.'
        : source == heardSource
        ? chosen == heardSource
              ? ' Shows the words the app heard (your choice).'
              : ' Shows the words the app heard: they come first until you '
                    'pick other lyrics.'
        : shown?.lyrics == null
        ? asking > 0
              ? ''
              : ' No source has lyrics for this song.'
        : " Shows ${shown!.label}'s "
              "${shown.lyrics!.timed
                  ? 'timed lyrics'
                  : lyrics.isFitted(shown.lyrics!)
                  ? 'words, timed by fitting'
                  : 'words'} "
              "(${chosen == null ? 'automatic pick' : 'your choice'}).";
    final status = asking == 0
        ? ''
        : '  Asking ${asking == 1 ? '1 source' : '$asking sources'}...';
    return '$song.$shows$status';
  }

  /// The lyrics editor's session (I2g): kept while the editor is open, and
  /// after leaving it by Back or another place with changes not saved (a
  /// draft: Edit on the same upload goes on from it).
  LyricsEditSession? _edit;

  /// Whether the editor's view holds the song (PlaybackController
  /// .holdSong) now.
  bool _holdingSong = false;

  /// The editor's view opened or closed: the edited song repeats only
  /// while it shows, and a slower speed ends with it.
  void _editorViewChanged() {
    final editing = library.view.kind == ViewKind.lyricsEdit && _edit != null;
    if (editing == _holdingSong) return;
    _holdingSong = editing;
    widget.playback.holdSong = editing;
    if (!editing) {
      final edit = _edit;
      edit?.editor.stopTapping();
      if (_rate != 1) {
        _rate = 1;
        unawaited(widget.player.setRate(1));
      }
      // Nothing changed: nothing to keep as a draft.
      if (edit != null && !edit.changed) {
        _edit = null;
        edit.dispose();
      } else if (edit != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              key: ValueKey('lyrics-edit-draft'),
              content: Text(
                'Your lyrics changes are kept: Edit goes on from them.',
              ),
            ),
          );
      }
    }
  }

  /// Whether the song being edited is the one playing (its upload too).
  bool _editedSongPlaying() {
    final edit = _edit;
    final current = widget.player.current;
    final lyrics = widget.lyrics;
    if (edit == null || current == null || lyrics == null) return false;
    return current.id == edit.track.id &&
        lyrics.routeKeyOf(current) == edit.uploadKey;
  }

  /// Opens the editor on what the Lyrics place shows (Edit), or empty
  /// (Write); a draft of the same upload goes on.
  void _openEditor() {
    final lyrics = widget.lyrics;
    final key = lyrics?.shownKey;
    final track = lyrics?.track;
    if (lyrics == null || key == null || track == null) return;
    final draft = _edit;
    if (draft == null || draft.uploadKey != key) {
      draft?.dispose();
      _edit = LyricsEditSession(
        start: lyrics.editStartLines(),
        uploadKey: key,
        basedOn: lyrics.editBase,
        track: track,
      )..addListener(_editSessionChanged);
    }
    library.openLyricsEdit();
    _editorViewChanged();
  }

  /// Tap to time and Slower set the play speed.
  void _editSessionChanged() {
    final edit = _edit;
    if (edit == null || !_holdingSong) return;
    final rate = edit.editor.tapping && edit.slower ? tapSlowRate : 1.0;
    if (rate != _rate) {
      _rate = rate;
      unawaited(widget.player.setRate(rate));
    }
  }

  double _rate = 1;

  void _setTapping(bool on) {
    final edit = _edit;
    if (edit == null) return;
    if (on) {
      edit.editor.startTapping(widget.player.position.inMilliseconds);
    } else {
      edit.editor.stopTapping();
    }
  }

  void _closeEditor() {
    final edit = _edit;
    _edit = null;
    library.goBack();
    _editorViewChanged();
    edit?.dispose();
  }

  void _saveEditor() {
    final edit = _edit;
    final lyrics = widget.lyrics;
    if (edit == null || lyrics == null) return;
    final changed = edit.changed;
    final lines = edit.finish();
    if (!changed) {
      _closeEditor();
      return;
    }
    if (lines.every((line) => line.isGap)) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'The lyrics are empty. Cancel to keep them as they were.',
            ),
          ),
        );
      return;
    }
    lyrics.saveEdit(lines, key: edit.uploadKey, basedOn: edit.basedOn);
    final key = edit.uploadKey;
    _closeEditor();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const ValueKey('lyrics-edit-saved'),
          content: const Text('Your edit is saved.'),
          // A note with an action stays until closed unless told not to.
          persist: false,
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => lyrics.undoLastSave(key: key),
          ),
        ),
      );
  }

  Future<void> _cancelEditor() async {
    final edit = _edit;
    if (edit == null) return;
    if (edit.changed) {
      final drop = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Drop your changes?'),
          content: const Text(
            'The lyrics stay as they were before you opened the editor.',
          ),
          actions: [
            TextButton(
              key: const ValueKey('lyrics-edit-keep'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Keep editing'),
            ),
            FilledButton(
              key: const ValueKey('lyrics-edit-drop'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Drop changes'),
            ),
          ],
        ),
      );
      if (drop != true || !mounted || _edit != edit) return;
    }
    _closeEditor();
  }

  /// Edit (or Write with nothing on show) in the Lyrics heading (I2g);
  /// with the user's edit on show, "Edited" and its menu: Edit again, Undo
  /// the last save, Back to the lyrics it started from.
  Widget _lyricsEditButton({required bool compact}) {
    final lyrics = widget.lyrics!;
    final state = lyrics.state;
    final shown = state is LyricsShown;
    final edit = lyrics.edit;
    if (edit != null && shown && state.lyrics.source == editedSource) {
      final button = compact
          ? const IgnorePointer(
              child: IconButton(
                key: ValueKey('lyrics-edited-button'),
                isSelected: true,
                onPressed: _noAction,
                icon: Icon(Icons.edit),
              ),
            )
          : IgnorePointer(
              child: FilledButton.tonalIcon(
                key: const ValueKey('lyrics-edited-button'),
                onPressed: () {},
                icon: const Icon(Icons.edit, size: 20),
                label: const Text('Edited'),
              ),
            );
      return PopupMenuButton<void>(
        key: const ValueKey('lyrics-edited'),
        tooltip: 'Your edit of these lyrics',
        itemBuilder: (context) => _lyricsEditedItems(lyrics, edit),
        child: button,
      );
    }
    final label = shown ? 'Edit' : 'Write';
    return compact
        ? IconButton(
            key: const ValueKey('lyrics-edit'),
            tooltip: shown ? 'Edit these lyrics' : 'Write the lyrics',
            onPressed: _openEditor,
            icon: const Icon(Icons.edit_outlined),
          )
        : TextButton.icon(
            key: const ValueKey('lyrics-edit'),
            onPressed: _openEditor,
            icon: const Icon(Icons.edit_outlined, size: 20),
            label: Text(label),
          );
  }

  static void _noAction() {}

  /// The menu of the user's edit on show: Edit again, Undo the last save,
  /// Back to the lyrics it started from.
  List<PopupMenuEntry<void>> _lyricsEditedItems(
    LyricsController lyrics,
    LyricsEdit edit,
  ) {
    final base = edit.basedOn;
    final upload = lyrics.shownKey;
    return [
      PopupMenuItem<void>(
        key: const ValueKey('lyrics-edit-again'),
        onTap: _openEditor,
        child: const Text('Edit again'),
      ),
      PopupMenuItem<void>(
        key: const ValueKey('lyrics-undo-save'),
        onTap: () => lyrics.undoLastSave(key: upload),
        child: _menuText(
          'Undo the last save',
          '${_savedAgo(edit.savedAtMs)}; '
              '${edit.saves} ${edit.saves == 1 ? 'save' : 'saves'} kept',
        ),
      ),
      if (base != null)
        PopupMenuItem<void>(
          key: const ValueKey('lyrics-show-original'),
          enabled: lyrics.canShowOriginal,
          onTap: lyrics.showOriginal,
          child: _menuText(
            base == heardSource
                ? 'Back to the heard words'
                : "Back to ${lyricsSourceLabel(base)}'s lyrics",
            'Your edit stays in Choose lyrics',
          ),
        ),
    ];
  }

  /// A menu item's words with a smaller line under them.
  Widget _menuText(String text, String under) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(text),
      Text(
        under,
        style: TextStyle(fontSize: 12, color: OwnColors.of(context).dim2),
      ),
    ],
  );

  /// When an edit was saved, in words: "saved just now", "saved 5 min ago",
  /// "saved on 2026-11-25".
  static String _savedAgo(int savedAtMs) {
    final ago = DateTime.now().millisecondsSinceEpoch - savedAtMs;
    final minutes = ago ~/ 60000;
    if (minutes < 1) return 'saved just now';
    if (minutes < 60) return 'saved $minutes min ago';
    final hours = minutes ~/ 60;
    if (hours < 24) return 'saved $hours h ago';
    final day = DateTime.fromMillisecondsSinceEpoch(savedAtMs);
    return 'saved on ${day.year}-${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
  }

  /// The Lyrics place's button that opens the chooser of every source's
  /// lyrics (E2): in the heading, so it stays in sight while the lines
  /// follow the song; an icon alone in a narrow place.
  Widget _lyricsChooseButton({required bool compact}) => compact
      ? IconButton(
          key: const ValueKey('lyrics-choose'),
          tooltip: 'Choose lyrics',
          onPressed: library.openLyricsChoices,
          icon: const Icon(Icons.manage_search),
        )
      : TextButton.icon(
          key: const ValueKey('lyrics-choose'),
          onPressed: library.openLyricsChoices,
          icon: const Icon(Icons.manage_search, size: 20),
          label: const Text('Choose lyrics'),
        );

  /// The chooser's button that asks every source again; a small spinner
  /// while sources are asked.
  Widget _lyricsAskAgain(LyricsController lyrics) {
    final asking = lyrics.choices.any(
      (choice) => choice.status == LyricsChoiceStatus.asking || choice.asking,
    );
    if (asking) {
      return const Tooltip(
        message: 'Asking the lyrics sources...',
        child: Padding(
          padding: EdgeInsets.all(11),
          child: SizedBox(
            key: ValueKey('lyrics-choices-asking'),
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    return IconButton(
      key: const ValueKey('lyrics-choices-refresh'),
      tooltip: 'Ask every source again',
      onPressed: lyrics.track == null
          ? null
          : () => unawaited(lyrics.askAll(again: true)),
      icon: const Icon(Icons.refresh),
    );
  }

  /// The mic button of the player (plan 10): lit while Lyrics is open.
  Widget? _lyricsButton() => widget.lyrics == null
      ? null
      : ListenableBuilder(
          listenable: library,
          builder: (context, _) => LyricsButton(
            open: library.view.showsLyrics,
            onPressed: () {
              library.jump.clear();
              library.toggleLyrics();
            },
          ),
        );

  String? _albumDetail(LibraryView view) {
    if (view.kind == ViewKind.forYou) return forYouDetail(widget.forYou);
    if (view.kind == ViewKind.playlists) {
      return playlistsDetail(widget.playlists);
    }
    if (view.kind == ViewKind.artistSongs) {
      return 'Your songs by this artist, newest added first';
    }
    final status = library.albumStatus;
    final album = view.album;
    if (status == null || album == null) return null;
    if (view.kind == ViewKind.vkList && isArtistListRef(album)) {
      return artistListDetail(widget.artists, album, status);
    }
    if (view.kind == ViewKind.vkList && isPlaylistRef(album)) {
      return playlistDetail(widget.playlists, album, status);
    }
    if (view.kind == ViewKind.vkList) {
      return listDetail(widget.forYou, album, status);
    }
    final artist = album.artist == null || album.artist!.isEmpty
        ? ''
        : '${album.artist}  -  ';
    final yours = status.inLibrary == 1
        ? '1 song in your library'
        : '${status.inLibrary} songs in your library';
    return switch (status.load) {
      AlbumLoad.loading => '$artist$yours, loading the rest from VK...',
      AlbumLoad.loaded => '${artist}album from VK, $yours',
      AlbumLoad.failed => '$artist${status.reason ?? yours}',
    };
  }

  /// The line under a song's versions: what the library lists, how VK's
  /// file plays, which version plays, and how far VK's search got.
  String? _versionsDetail() {
    final row = library.versionsRow;
    final list = library.versionList;
    final versions = widget.playback.player.versions;
    if (row == null || list == null || versions == null) return null;
    final vkFile = list.current?.file?.seconds;
    final choice = versions.choiceFor(row);
    final lengths = [
      '${row.artist}: your library lists '
          '${lengthText(row.durationSec.toDouble())}',
      if (vkFile != null) "VK's file now plays ${lengthText(vkFile)}",
    ].join(', ');
    final plays = switch (choice?.state) {
      null => "Plays VK's file",
      VersionState.none =>
        "No upload matches: plays VK's file, another recording",
      VersionState.suggested =>
        'Plays the suggested ${lengthText(choice!.fileSeconds)} upload',
      VersionState.picked =>
        choice!.playsOwnFile
            ? "Plays VK's file, your choice"
            : 'Plays your choice, ${lengthText(choice.fileSeconds)}',
    };
    final measuring = list.uploads.where(list.isMeasuring).length;
    final status = list.searching
        ? list.uploads.isEmpty
              ? 'Searching VK...'
              : 'Measuring files: ${list.uploads.length - measuring} of '
                    '${list.uploads.length}...'
        : list.error != null
        ? "VK's search failed (${searchFailure(list.error!)}); search "
              'again with the button on the right.'
        : null;
    return '$lengths. $plays.${status == null ? '' : '  $status'}';
  }

  /// Searches VK again for the open song's versions; a small spinner while
  /// a search runs.
  Widget _versionsSearch() {
    final row = library.versionsRow;
    if (library.versionList?.searching ?? false) {
      return const Tooltip(
        message: 'Searching VK for versions...',
        child: Padding(
          padding: EdgeInsets.all(11),
          child: SizedBox(
            key: ValueKey('versions-searching'),
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    final canSearch =
        row != null && widget.playback.player.ownRoutesFor(row).isNotEmpty;
    return IconButton(
      key: const ValueKey('versions-refresh'),
      tooltip: canSearch
          ? 'Search VK again'
          : 'Log in to the account that has this song to search VK',
      onPressed: canSearch ? () => _openVersions(row, refresh: true) : null,
      icon: const Icon(Icons.refresh),
    );
  }

  String _viewTitle(LibraryView view) => switch (view.kind) {
    ViewKind.songs => 'All songs',
    ViewKind.favorites => 'Favorites',
    ViewKind.artists => 'Artists',
    ViewKind.artist || ViewKind.artistSongs =>
      switch (view.artist) {
            final key? => widget.artists?.artistOf(key)?.name,
            null => null,
          } ??
          'Artist',
    ViewKind.downloads => 'Downloads',
    ViewKind.stored => _phone ? 'On this phone' : 'On this computer',
    ViewKind.changed => 'Changed on VK',
    ViewKind.stack =>
      widget.collections?.stacks
              .where((s) => s.id == view.stackId)
              .firstOrNull
              ?.name ??
          'Stacks',
    ViewKind.playlists => 'Playlists',
    ViewKind.history => 'History',
    ViewKind.stats => 'Stats',
    ViewKind.statsTop => 'Top lists',
    ViewKind.lyrics => 'Lyrics',
    // The song is named in the line under it: "Lyrics of <title>" left
    // "Lyrics o..." in the smallest window (shots-41).
    ViewKind.lyricsChoices => 'Choose lyrics',
    ViewKind.lyricsEdit => 'Editing lyrics',
    ViewKind.yearReport => 'Your ${view.year}',
    ViewKind.album => view.album?.title ?? 'Album',
    ViewKind.versions =>
      'Versions of ${library.versionsRow?.title ?? 'a song'}',
    ViewKind.forYou => 'For you',
    ViewKind.settings => 'Settings',
    ViewKind.stacks => 'Stacks',
    ViewKind.vkList => switch ((view.album, widget.playlists)) {
      (final ref?, final playlists?) when isPlaylistRef(ref) =>
        playlists.titleOf(ref),
      (final ref?, _) => ref.title,
      _ => 'From VK',
    },
  };

  Widget _songList(
    OwnColors colors, {
    required bool showAlbum,
    required PlayColumns playColumns,
    required double listWidth,
  }) {
    final filters = library.view.kind == ViewKind.songs
        ? library.filters
        : null;
    final part = _catalogShown;
    // The new phone layout's search has its own sections (plan 17 B9).
    final phoneSearch =
        _phone &&
        _phoneSearching(library.view) &&
        library.searchText.text.trim().isNotEmpty;
    final phoneHistory = _phone && library.view.kind == ViewKind.history;
    if (!phoneSearch && !phoneHistory) library.rowOffset = null;
    final history = phoneHistory ? _historyInfo() : null;
    if (library.visible.isEmpty && part == null && !phoneSearch) {
      final filtered = library.filterSources
          .where((source) => source.id == library.sourceFilter)
          .firstOrNull;
      final chips = filters != null && filters.filter.rules.isNotEmpty;
      final empty = chips
          ? library.searchText.text.isNotEmpty
                ? 'No songs match "${library.searchText.text}" and the filters.'
                : 'No songs match the filters.'
          : library.searchText.text.isNotEmpty
          ? filtered == null
                ? 'No songs match "${library.searchText.text}"'
                : 'No songs from ${filtered.name} match '
                      '"${library.searchText.text}"'
          : filtered != null
          ? 'None of these songs are from ${filtered.name}.'
          : switch (library.view.kind) {
              // A finger has no right click and the phone's rows no
              // heart (plan 17 B6): the phone's words name its menu.
              ViewKind.favorites when _phone =>
                "No favorites yet. A song's menu or the heart in the "
                    'player keeps it here.',
              ViewKind.favorites =>
                'No favorites yet. Click the heart on a song, or in the '
                    'player, to keep it here.',
              ViewKind.downloads when _phone =>
                "No downloads yet. Choose Download in a song's menu to "
                    'keep it on this phone.',
              ViewKind.downloads =>
                'No downloads yet. Right-click a song and choose Download '
                    'to keep it on this computer.',
              ViewKind.stored =>
                'Nothing stored yet. Songs you play and songs you download '
                    'land here, and these play without the network.',
              ViewKind.changed =>
                "No song changed on VK. After each sync every song's file "
                    'on VK is checked; a song whose recording VK swapped for '
                    'another one shows here, with the version that plays.',
              ViewKind.history => 'Songs you play show up here.',
              ViewKind.stack =>
                'Put songs on top of a Stack from the player or a song\'s '
                    '${_phone ? '' : 'right-click '}menu.',
              ViewKind.album => switch (library.albumStatus?.load) {
                AlbumLoad.loading => 'Loading the album from VK...',
                _ => 'No songs of this album to show.',
              },
              ViewKind.versions => 'No versions of this song to show.',
              ViewKind.artistSongs =>
                "None of this artist's songs are in your library now.",
              ViewKind.vkList => switch (library.albumStatus?.load) {
                AlbumLoad.loading => 'Getting the songs from VK...',
                AlbumLoad.failed =>
                  library.albumStatus?.reason ?? 'VK did not list the songs.',
                _ => 'VK gave no songs for this list.',
              },
              _ => 'No songs yet.',
            };
      final message = Text(
        empty,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 15, color: colors.dim),
      );
      // A first start: the library fills from the VK account.
      final account = widget.account;
      final firstStart =
          account != null &&
          library.view.kind == ViewKind.songs &&
          library.searchText.text.isEmpty;
      return Padding(
        padding: const EdgeInsets.all(48),
        child: !firstStart
            ? message
            : ListenableBuilder(
                listenable: account,
                builder: (context, _) => account.loggedIn
                    ? message
                    : Column(
                        children: [
                          Text(
                            'Log in to VK and your songs come here.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 15, color: colors.dim),
                          ),
                          const SizedBox(height: 16),
                          LogInButton(account: account),
                        ],
                      ),
              ),
      );
    }
    final own = library.visible.length;
    // Your own songs' header above them while the On VK part shows (C4d);
    // folded, it stands for them. LibraryController.rowsAbove counts it.
    final ownHeader = part != null && part.showsOwnHeader;
    final lead = ownHeader ? 1 : 0;
    final shownOwn = ownHeader && part.ownFolded ? 0 : own;
    final wide = listWidth >= filterChipsMinWidth;
    final extras = part == null
        ? const <Widget Function(bool, Track?)>[]
        : _catalogItems(
            part,
            colors,
            showAlbum: showAlbum,
            playColumns: playColumns,
            wide: wide,
            ownEmpty: own == 0,
          );
    return StreamBuilder<Track?>(
      stream: widget.player.currentStream,
      initialData: widget.player.current,
      builder: (context, current) => ValueListenableBuilder(
        valueListenable: widget.player.playing,
        builder: (context, playing, _) {
          Widget songRow(int index, {Widget? handle}) {
            final track = library.visible[index];
            final entryId = library.entryIdAt(index);
            final version = library.versionOf(track);
            final outside = _outsideSong(track, version);
            final remover = widget.remover;
            // History and Stacks keep a removed song: its row stays.
            final keepsRemoved =
                library.view.kind == ViewKind.history ||
                library.view.kind == ViewKind.stack;
            // The new phone layout's History: when and where each play
            // was, and only the open play lit as the one sounding (B11).
            final play = history == null || entryId == null
                ? null
                : _historyLine(history, entryId);
            return LeavingRow(
              key: ValueKey(
                entryId == null ? 'song-${track.id}' : 'entry-$entryId',
              ),
              leaving:
                  !keepsRemoved &&
                  (remover?.leaving.contains(track.id) ?? false),
              flashing: remover?.flashing == track.id,
              child: _SongRow(
                phone: _phone,
                note: play?.note,
                trailing: play?.trailing,
                number: index + 1,
                dragHandle: handle,
                track: track,
                playColumns: playColumns,
                periodPlays: filters?.periodPlays(track.id),
                allTimePlays: filters?.allTimePlays(track.id),
                now: filters?.now,
                versions: version == null
                    ? widget.playback.player.versions
                    : null,
                cover: library.rowCover(track),
                stored:
                    _storage?.stateOf(track) ??
                    (path: track.localPath, pinned: track.pinned),
                downloading: _storage?.isDownloading(track) ?? false,
                saving: _storage?.isSaving(track) ?? false,
                storage: _storage,
                thumbnails: _settings.thumbnails,
                showAlbum: showAlbum,
                isCurrent: play == null
                    ? _isPlaying(track, current.data)
                    : play.now && _isPlaying(track, current.data),
                isJump: index == library.jump.row,
                playing: playing,
                picked: library.picks.isPicked(track),
                picking: library.picks.active,
                linksOff: library.picks.active || _pickKeysHeld.value,
                onTap: () {
                  library.jump.clear();
                  _clickRow(index);
                },
                onLongPress: _canPick && handle == null
                    ? () => _pickRow(index)
                    : null,
                onMenu: (position) => _showSongMenu(index, position),
                favorite: widget.collections?.isFavorite(track.id) ?? false,
                onFavorite:
                    widget.collections == null ||
                        !track.inLibrary ||
                        version != null
                    ? null
                    : () => widget.collections!.toggleFavorite(track),
                versionTag: (compact) => version == null
                    ? restrictedTag(_outside, track, compact: compact) ??
                          (outside == null
                              ? null
                              : _otherVersionTag(
                                  widget.catalog!,
                                  outside,
                                  compact: compact,
                                )) ??
                          VersionTag(
                            playback: widget.playback,
                            track: track,
                            compact: compact,
                            onOpen: _openVersions,
                          )
                    : _VersionTags(
                        version: version,
                        row: library.versionsRow!,
                        list: library.versionList,
                        choice: widget.playback.player.versions?.choiceFor(
                          library.versionsRow!,
                        ),
                        compact: compact,
                      ),
                // The "another version" tag is too long for the album
                // column: it goes under the title, as Versions tags do.
                tagsUnderTitle:
                    version != null ||
                    (_outside?.restrictionOf(track.id) != null) ||
                    outside != null &&
                        widget.catalog!.otherVersionOf(outside) != null,
                action: outside == null
                    ? null
                    : foundAddButton(
                        context,
                        widget.catalog!,
                        outside,
                        onAdd: _addFound,
                      ),
                outsideMeaning: version == null
                    ? null
                    : version.isCurrentFile
                    ? "VK's file for your song: streams, nothing is saved "
                          'while you listen here'
                    : 'Another upload of the song on VK: streams, nothing '
                          'is saved while you listen here',
                // An upload VK gives no album link for shows its album as
                // plain text. Asked only for those rows: for a library song
                // it costs a database read per row.
                // In an album's place the name is that album: nothing to open.
                onOpenAlbum:
                    library.view.kind == ViewKind.album ||
                        version != null && library.albumOf(track) == null
                    ? null
                    : () {
                        library.jump.clear();
                        library.openAlbum(track);
                      },
              ),
            );
          }

          if (history != null) {
            return _phoneHistoryList(history, songRow: songRow);
          }
          if (phoneSearch) {
            return _phoneSearchResults(
              part: part,
              songRow: songRow,
              playing: playing,
              current: current.data,
              showAlbum: showAlbum,
              playColumns: playColumns,
            );
          }
          final reorder = part == null ? _playlistReorder() : null;
          if (reorder != null) {
            return Scrollbar(
              controller: library.scroll,
              child: ReorderableListView.builder(
                key: const ValueKey('playlist-reorder'),
                scrollController: library.scroll,
                padding: _listPadding,
                itemExtent: library.rowExtent,
                buildDefaultDragHandles: false,
                proxyDecorator: (child, index, animation) =>
                    _DraggedRow(animation: animation, child: child),
                itemCount: own,
                onReorderItem: (from, to) => _moveEntry(reorder, from, to),
                itemBuilder: (context, index) => songRow(
                  index,
                  handle: _DragHandle(
                    key: ValueKey('drag-entry-${library.entryIdAt(index)}'),
                    index: index,
                  ),
                ),
              ),
            );
          }
          return Scrollbar(
            controller: library.scroll,
            child: ListView.builder(
              controller: library.scroll,
              padding: _listPadding,
              itemExtent: library.rowExtent,
              itemCount: lead + shownOwn + extras.length,
              itemBuilder: (context, item) {
                if (item < lead) {
                  return OwnResultsHeader(
                    catalog: part!,
                    count: own,
                    wide: wide,
                  );
                }
                final index = item - lead;
                if (index >= shownOwn) {
                  return extras[index - shownOwn](playing, current.data);
                }
                return songRow(index);
              },
            ),
          );
        },
      ),
    );
  }

  /// The open playlist when its rows can be dragged to new places (plan 08
  /// C5): one the account made, logged in, its entries listed, and nothing
  /// narrowing the rows (a search or a source filter hides neighbours, so
  /// a drop could not name the right one). Null otherwise.
  ({VkPlaylists playlists, int sourceId, String key})? _playlistReorder() {
    final playlists = widget.playlists;
    final view = library.view;
    final ref = view.album;
    if (playlists == null ||
        view.kind != ViewKind.vkList ||
        ref == null ||
        !isPlaylistRef(ref) ||
        library.searchText.text.trim().isNotEmpty ||
        library.sourceFilter != null ||
        library.visible.isEmpty ||
        library.entryIdAt(0) == null) {
      return null;
    }
    final list = playlists.playlistOf(ref);
    final sourceId = ref.link!.sourceId;
    if (list == null ||
        !list.editable ||
        playlists.apiOfSource(sourceId) == null) {
      return null;
    }
    return (playlists: playlists, sourceId: sourceId, key: list.key);
  }

  /// The VK key of the entry shown in the row [index] of a playlist.
  String? _entryKeyAt(int index) {
    final entryId = library.entryIdAt(index);
    return entryId == null ? null : _outside?.songOf(entryId)?.key;
  }

  /// Moves the row [from] to the place [to] (its index once moved). VK is
  /// told the entry and its new neighbour by key: the row after it, or the
  /// one before it at the end.
  Future<void> _moveEntry(
    ({VkPlaylists playlists, int sourceId, String key}) reorder,
    int from,
    int to,
  ) async {
    if (to == from) return;
    final rest = [
      for (var i = 0; i < library.visible.length; i++)
        if (i != from) i,
    ];
    final moving = _entryKeyAt(from);
    final beforeKey = to < rest.length ? _entryKeyAt(rest[to]) : null;
    final afterKey = to < rest.length ? null : _entryKeyAt(rest[to - 1]);
    if (moving == null || (beforeKey ?? afterKey) == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final edit = await reorder.playlists.moveSong(
      reorder.sourceId,
      reorder.key,
      moving,
      beforeKey: beforeKey,
      afterKey: afterKey,
    );
    // A move that went through says nothing: the row is already there.
    if (!edit.ok) showPlaylistNote(messenger, edit.note);
  }

  /// The items of the On VK part after the own rows, each one row tall: a
  /// line when none of the own songs match, the header, then (unfolded)
  /// the found songs and the line under them. Each item is built from
  /// whether the player plays and its current song.
  List<Widget Function(bool playing, Track? current)> _catalogItems(
    CatalogSearch part,
    OwnColors colors, {
    required bool showAlbum,
    required PlayColumns playColumns,
    required bool wide,
    required bool ownEmpty,
  }) {
    final found = part.songs;
    final status = part.folded ? null : catalogStatusRow(context, part);
    return [
      if (ownEmpty)
        (_, _) => Padding(
          key: const ValueKey('catalog-no-own'),
          padding: const EdgeInsets.symmetric(horizontal: 22),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'None of your songs match "${library.searchText.text.trim()}"',
              style: TextStyle(fontSize: 14, color: colors.dim),
            ),
          ),
        ),
      (_, _) => CatalogHeader(catalog: part, wide: wide),
      if (!part.folded)
        for (var i = 0; i < found.length; i++)
          (playing, current) => _foundRow(
            part,
            i,
            showAlbum: showAlbum,
            playColumns: playColumns,
            isCurrent: _isPlaying(found[i].track, current),
            playing: playing,
          ),
      if (status != null) (_, _) => status,
    ];
  }

  /// Whether [row] is the song the player has: the same song, or a song
  /// outside the library that + added while it played (the player then has
  /// the library's copy, see PlaybackController.adoptAdded).
  ///
  /// Two songs outside the library are the same song when they are the same
  /// VK file through the same account, or the same recording (VK's track
  /// id): a song found in search and its row in the album opened from it
  /// have ids of their own, and the found song is mostly someone's upload
  /// of the album's song, under another key (C4b, catalog-18.log).
  bool _isPlaying(Track row, Track? current) {
    if (current == null) return false;
    if (row.id == current.id) return true;
    if (row.inLibrary) return false;
    if (!current.inLibrary) {
      if (row.sourceKey != null &&
          row.sourceKey == current.sourceKey &&
          row.sourceId == current.sourceId) {
        return true;
      }
      final recording = _vkTrackIdOf(current);
      return recording != null && recording == _vkTrackIdOf(row);
    }
    return widget.catalog?.libraryCopyOf(row.id)?.id == current.id;
  }

  /// VK's id of the recording of [track], a song outside the library: as
  /// search found it, or as the album on screen lists it; null when neither
  /// knows it.
  int? _vkTrackIdOf(Track track) =>
      widget.catalog?.foundById(track.id)?.song.vkTrackId ??
      library.albumVkTrackIdOf(track);

  /// A song row of a page (an artist's page, plan 09): the list's row with
  /// every usual action, for a song of the library or one outside it (VK's
  /// Popular: + adds it). In [popular] a song the library has shows a
  /// check in the heart's slot.
  Widget _pageRow(
    Track track, {
    required int number,
    required VoidCallback onTap,
    required bool showAlbum,
    bool popular = false,
  }) {
    final catalog = widget.catalog;
    final outside = catalog == null
        ? null
        : recFoundSong(_outside, catalog, track);
    final filters = library.filters;
    final remover = widget.remover;
    return StreamBuilder<Track?>(
      stream: widget.player.currentStream,
      initialData: widget.player.current,
      builder: (context, current) => ValueListenableBuilder(
        valueListenable: widget.player.playing,
        builder: (context, playing, _) => LeavingRow(
          key: ValueKey('page-song-${track.id}'),
          leaving: remover?.leaving.contains(track.id) ?? false,
          flashing: remover?.flashing == track.id,
          child: _SongRow(
            phone: _phone,
            number: number,
            track: track,
            periodPlays: filters?.periodPlays(track.id),
            allTimePlays: filters?.allTimePlays(track.id),
            now: filters?.now,
            cover: track,
            stored:
                _storage?.stateOf(track) ??
                (path: track.localPath, pinned: track.pinned),
            downloading: _storage?.isDownloading(track) ?? false,
            saving: _storage?.isSaving(track) ?? false,
            storage: _storage,
            thumbnails: _settings.thumbnails,
            showAlbum: showAlbum,
            isCurrent: _isPlaying(track, current.data),
            isJump: false,
            playing: playing,
            onTap: () {
              if (_pausesAddedCopy(track)) return;
              onTap();
            },
            onMenu: (position) => _showTrackMenu(track, position),
            favorite: widget.collections?.isFavorite(track.id) ?? false,
            onFavorite: widget.collections == null || !track.inLibrary
                ? null
                : () => widget.collections!.toggleFavorite(track),
            versionTag: (compact) =>
                restrictedTag(_outside, track, compact: compact) ??
                (outside == null
                    ? null
                    : _otherVersionTag(catalog!, outside, compact: compact)) ??
                VersionTag(
                  playback: widget.playback,
                  track: track,
                  compact: compact,
                  onOpen: _openVersions,
                ),
            tagsUnderTitle:
                (_outside?.restrictionOf(track.id) != null) ||
                outside != null && catalog!.otherVersionOf(outside) != null,
            action: outside != null
                ? foundAddButton(context, catalog!, outside, onAdd: _addFound)
                : popular && track.inLibrary
                ? AddSongButton(
                    key: ValueKey('have-${track.id}'),
                    state: FoundState.inLibrary,
                    colors: [sourceColor(context, track)],
                    onAdd: null,
                  )
                : null,
            outsideMeaning: 'Not in your library: streams from VK',
            onOpenAlbum: library.albumOf(track) == null
                ? null
                : () => library.openAlbum(track),
          ),
        ),
      ),
    );
  }

  /// A song VK found: plays with a click, the found songs as its list; +
  /// in the heart's slot.
  Widget _foundRow(
    CatalogSearch part,
    int index, {
    required bool showAlbum,
    required PlayColumns playColumns,
    required bool isCurrent,
    required bool playing,
  }) {
    final found = part.songs[index];
    final track = found.track;
    // A song the library has shows that copy's plays and Added date.
    final copy = part.libraryCopyOf(track.id);
    final filters = library.filters;
    return _SongRow(
      phone: _phone,
      key: ValueKey('found-${track.id}'),
      number: index + 1,
      track: track,
      statsOf: copy,
      periodPlays: copy == null ? null : filters?.periodPlays(copy.id),
      allTimePlays: copy == null ? null : filters?.allTimePlays(copy.id),
      now: filters?.now,
      cover: track,
      stored: (path: null, pinned: false),
      downloading: false,
      saving: false,
      storage: null,
      thumbnails: _settings.thumbnails,
      showAlbum: showAlbum,
      isCurrent: isCurrent,
      isJump: false,
      playing: playing,
      playColumns: playColumns,
      onTap: () {
        library.jump.clear();
        if (_pausesAddedCopy(track)) return;
        widget.playback.playFrom([
          for (final song in part.songs) song.track,
        ], index);
      },
      onMenu: (position) => _showFoundMenu(track, position),
      versionTag: (compact) =>
          _otherVersionTag(part, found, compact: compact) ??
          const SizedBox.shrink(),
      tagsUnderTitle: part.otherVersionOf(found) != null,
      action: foundAddButton(context, part, found, onAdd: _addFound),
      mark: foundMark(context, part, found),
      // The album opens through VK's link on the found song (C4b); without
      // one the name is plain text.
      onOpenAlbum: library.albumOf(track) == null
          ? null
          : () {
              library.jump.clear();
              library.openAlbum(track);
            },
    );
  }

  /// The tag "you have another version" on a found or album song the
  /// library has under the same name as another recording (C4e); null when
  /// it has this recording or no song of that name.
  Widget? _otherVersionTag(
    CatalogSearch catalog,
    FoundSong found, {
    required bool compact,
  }) {
    final yours = catalog.otherVersionOf(found);
    if (yours == null) return null;
    String length(int seconds) => formatDuration(Duration(seconds: seconds));
    const label = 'you have another version';
    // Next to the artist under the title; an icon when the label does not
    // fit, as the Versions tags do (most of the line, as theirs).
    return Flexible(
      flex: 3,
      child: LayoutBuilder(
        builder: (context, box) => Padding(
          padding: const EdgeInsets.only(left: 6),
          child: _Tag(
            key: ValueKey('other-version-${found.track.id}'),
            label: label,
            icon: Icons.library_music_outlined,
            compact: compact || box.maxWidth < label.length * 6.2 + 26,
            explanation:
                'You have this song as another recording '
                '(${length(yours.durationSec)}; this one is '
                '${length(found.track.durationSec)}). + adds this one as well.',
          ),
        ),
      ),
    );
  }

  /// [track] as a song + can add, when it is outside the library in an
  /// album's place or another upload in a song's Versions (C4); null for
  /// every other row, and with no VK account to add to.
  FoundSong? _outsideSong(Track track, SongVersion? version) {
    final catalog = widget.catalog;
    if (catalog == null || track.inLibrary || catalog.accounts.isEmpty) {
      return null;
    }
    if (version != null) {
      // VK's own file of the song is the song itself: nothing to add.
      final row = library.versionsRow;
      if (version.isCurrentFile || row == null) return null;
      return catalog.outsideSong(
        track,
        vkTrackId: version.vkTrackId,
        vkAlbumKey: version.albumKey,
        vkAlbumAccessKey: version.albumAccessKey,
        except: {row.id},
      );
    }
    if (library.view.kind == ViewKind.vkList) {
      return recFoundSong(_outside, catalog, track);
    }
    if (library.view.kind != ViewKind.album) return null;
    final link = library.view.album?.link;
    return catalog.outsideSong(
      track,
      vkTrackId: library.albumVkTrackIdOf(track),
      vkAlbumKey: link?.key,
      vkAlbumAccessKey: link?.accessKey,
    );
  }

  /// "Karaoke videos..." of [songs], the songs of the list [name] (plan 11
  /// F2); null when the app makes no karaoke videos.
  VoidCallback? _karaokeOf(
    String name,
    List<Track> songs, {
    String? folder,
    VoidCallback? onStarted,
  }) {
    final lyrics = widget.lyrics;
    final exports = widget.karaoke;
    if (lyrics == null || exports == null || songs.isEmpty) return null;
    return () => unawaited(
      exportKaraokeBatch(
        context,
        name: name,
        folder: folder,
        onStarted: onStarted,
        tracks: songs,
        lyrics: lyrics,
        exports: exports,
        fitter: widget.lyricsFitter,
        hearer: widget.lyricsHearer,
      ),
    );
  }

  /// The album heading's menu (karaoke videos of its songs); null when it
  /// would be empty.
  Widget? _albumMenu(LibraryView view) {
    final ref = view.album;
    if (ref == null || view.kind != ViewKind.album) return null;
    final onKaraoke = _karaokeOf(ref.title, library.visible);
    return onKaraoke == null ? null : AlbumHeadingMenu(onKaraoke: onKaraoke);
  }

  /// "Add the other N" on an album whose VK list is in, while + still has
  /// songs of it to add; null otherwise.
  Widget? _albumAddAll(LibraryView view, {required bool tight}) {
    final catalog = widget.catalog;
    if (catalog == null || view.kind != ViewKind.album) return null;
    if (library.albumStatus?.load != AlbumLoad.loaded) return null;
    final songs = [
      for (final track in library.visible) ?_outsideSong(track, null),
    ];
    final addable = songs
        .where((found) => catalog.stateOf(found) == FoundState.addable)
        .toList();
    final adding = songs.any(
      (found) => catalog.stateOf(found) == FoundState.adding,
    );
    if (addable.isEmpty && !adding) return null;
    final names = [for (final source in catalog.targets) source.name];
    final count = addable.length;
    final label = adding && count == 0
        ? 'Adding...'
        : count == 1
        ? 'Add the other 1'
        : 'Add the other $count';
    final colors = targetColors(context, catalog);
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Tooltip(
        message:
            'Add the album\'s songs you do not have to your library and to '
            '${names.join(' and ')} on VK',
        child: TextButton.icon(
          key: const ValueKey('album-add-all'),
          style: TextButton.styleFrom(
            foregroundColor: colors.length == 1
                ? colors.single
                : OwnColors.of(context).accent,
            visualDensity: tight ? VisualDensity.compact : null,
          ),
          onPressed: count == 0 ? null : () => _addAllFound(addable),
          icon: const Icon(Icons.add_circle_outline, size: 20),
          label: Text(label),
        ),
      ),
    );
  }

  /// Adds [songs] one after another, then says how many went where.
  Future<void> _addAllFound(List<FoundSong> songs) async {
    final catalog = widget.catalog;
    if (catalog == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final note = await catalog.addAll(songs);
    if (!mounted || note.isEmpty) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  /// Adds a found song, then says where it went (or why not) at the bottom.
  Future<void> _addFound(FoundSong found) async {
    final catalog = widget.catalog;
    if (catalog == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final note = await catalog.add(found);
    if (!mounted || note.isEmpty) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  /// The heading's buttons of a VK list (recommended or a playlist): Play,
  /// and for similar songs "More" (VK gives a few new ones each time it is
  /// asked). [compact] (a narrow list) shows Play and Shuffle as icons, so
  /// the title keeps its room (shot 2026-11-18: "В дорогу" cut to 4 letters).
  /// Without [menu] the playlist's menu stays out: the new phone layout
  /// puts it at the end of its app bar.
  Widget? _listActions(
    LibraryView view, {
    bool compact = false,
    bool menu = true,
  }) {
    final forYou = widget.forYou;
    final ref = view.album;
    if (ref == null || view.kind != ViewKind.vkList) return null;
    final similar =
        forYou != null && (ref.link?.key.startsWith('similar:') ?? false);
    final songs = [
      for (final track in library.visible)
        if (_outside?.restrictionOf(track.id) == null) track,
    ];
    return NowPlayingScope(
      playback: widget.playback,
      child: ListenableBuilder(
        listenable: widget.playback,
        builder: (context, _) => _listButtons(
          context,
          view,
          songs: songs,
          similar: similar,
          compact: compact,
          menu: menu,
        ),
      ),
    );
  }

  Widget _listButtons(
    BuildContext context,
    LibraryView view, {
    required List<Track> songs,
    required bool similar,
    required bool compact,
    bool menu = true,
  }) {
    final forYou = widget.forYou;
    final ref = view.album!;
    final listState = NowPlaying.listStateFor(
      context,
      songs,
      key: view.playKey,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (similar)
          TextButton.icon(
            key: const ValueKey('list-more'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              final count = await forYou!.moreSimilar(ref);
              library.listChanged(ref);
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    count == 0
                        ? 'VK had no new similar songs this time'
                        : count == 1
                        ? '1 more song from VK'
                        : '$count more songs from VK',
                  ),
                ),
              );
            },
            icon: const Icon(Icons.add, size: 18),
            label: const Text('More'),
          ),
        // Play shows Pause while this list plays, and a click then pauses
        // or resumes instead of starting over (user, 2026-11-21, of the
        // artist page's Play: "unresponsive", as the year report's was).
        if (songs.isNotEmpty)
          _ListButton(
            key: const ValueKey('list-play'),
            compact: compact,
            onPressed: () {
              if (listState != null && NowPlaying.playOrPause(context)) {
                return;
              }
              library.notePlayedFrom();
              widget.playback.playFrom(songs, 0, from: _playedFrom(view));
            },
            icon: listState == true ? Icons.pause : Icons.play_arrow,
            label: listState == true ? 'Pause' : 'Play',
            playing: listState == true,
          ),
        // A playlist also plays shuffled: shuffle turns on, from a random
        // song. While the playlist plays, Shuffle shows whether shuffle is
        // on and turns it off and on, as Spotify's.
        if (songs.length > 1 && isPlaylistRef(ref))
          _ListButton(
            key: const ValueKey('list-shuffle'),
            compact: compact,
            selected: listState != null && widget.playback.shuffle,
            onPressed: () {
              final playback = widget.playback;
              if (listState != null) return playback.toggleShuffle();
              if (!playback.shuffle) playback.toggleShuffle();
              library.notePlayedFrom();
              // Never the song playing now: playFrom takes that one as
              // play / pause, and the press paused the music (real check
              // playlists-29a).
              final playingId = widget.player.current?.id;
              var picks = [
                for (var i = 0; i < songs.length; i++)
                  if (songs[i].id != playingId) i,
              ];
              // Every entry is the playing song (two copies of it).
              if (picks.isEmpty) {
                picks = [for (var i = 0; i < songs.length; i++) i];
              }
              playback.playFrom(
                songs,
                picks[Random().nextInt(picks.length)],
                from: _playedFrom(view),
              );
            },
            icon: Icons.shuffle,
            label: listState != null && widget.playback.shuffle
                ? 'Shuffle on'
                : 'Shuffle',
          ),
        // Rename and Delete, or Unfollow (plan 08, C4); karaoke videos of
        // its songs (plan 11 F2).
        if (menu && isPlaylistRef(ref) && widget.playlists != null)
          PlaylistHeadingMenu(
            playlists: widget.playlists!,
            ref: ref,
            onGone: library.goBack,
            // Every row, so the songs VK blocks are named as skipped
            // (review finding: they were left out without a word).
            onKaraoke: _karaokeOf(ref.title, library.visible),
          ),
      ],
    );
  }

  /// The bottom bar's buttons after the title: the thumb-down of a song VK
  /// recommended, then the + of a found song. No VK Mix tag: in the narrow
  /// bottom bar it pushed the title out (shot 2026-11-17); the VK Mix card
  /// says "Playing now". Null when none applies.
  Widget? _playerAdd(Track track) {
    final add = _foundAdd(track);
    final extra = _songButtons(track);
    if (extra == null) return add;
    return Row(mainAxisSize: MainAxisSize.min, children: [extra, ?add]);
  }

  /// The bottom bar's More menu when its song buttons do not fit (B25):
  /// the thumb-down of a song VK recommended, the + of a found song, then
  /// with [lyrics] the mic (a narrow bar has no right-hand group; it adds
  /// Up next itself, B26). Without [lyrics], null for a song with neither
  /// button, whose title has room.
  List<BarMenuItem>? _playerMore(Track track, {required bool lyrics}) {
    final recommended = _outside?.isRecommended(track.id) ?? false;
    final catalog = widget.catalog;
    if (catalog != null && catalog.foundById(track.id) == null) {
      recFoundSong(_outside, catalog, track);
    }
    final found = catalog?.foundById(track.id);
    if (!recommended && found == null && !lyrics) return null;
    final lyricsOpen = library.view.showsLyrics;
    return [
      if (recommended)
        BarMenuItem(
          label: "Don't like it",
          icon: Icons.thumb_down_outlined,
          onSelected: () => _dislike(track),
        ),
      if (found != null)
        switch (catalog!.stateOf(found)) {
          FoundState.addable when catalog.targets.isEmpty => const BarMenuItem(
            label: 'Log in to VK to add songs',
            icon: Icons.add,
          ),
          FoundState.addable => BarMenuItem(
            label: 'Add to library',
            icon: Icons.add,
            onSelected: () => _addFound(found),
          ),
          FoundState.adding => const BarMenuItem(
            label: 'Adding...',
            icon: Icons.add,
          ),
          FoundState.inLibrary => const BarMenuItem(
            label: 'In your library',
            icon: Icons.check,
          ),
        },
      if (lyrics && widget.lyrics != null)
        BarMenuItem(
          label: lyricsOpen ? 'Close lyrics' : 'Lyrics',
          icon: lyricsOpen ? Icons.mic : Icons.mic_none,
          onSelected: () {
            library.jump.clear();
            library.toggleLyrics();
          },
        ),
    ];
  }

  /// The player's + for a found song that plays (plan 06, C3); null for any
  /// other song.
  Widget? _foundAdd(Track track) {
    final catalog = widget.catalog;
    if (catalog == null) return null;
    if (catalog.foundById(track.id) == null) {
      recFoundSong(_outside, catalog, track);
    }
    if (catalog.foundById(track.id) == null) return null;
    return ListenableBuilder(
      listenable: catalog,
      builder: (context, _) => foundAddButton(
        context,
        catalog,
        catalog.foundById(track.id)!,
        onAdd: _addFound,
        large: true,
      ),
    );
  }

  /// The thumb-down for a song VK recommended, else Similar songs (plan 07);
  /// null when neither applies.
  ///
  /// Similar songs only in the side panel ([roomy]): beside the heart it
  /// pushed the bottom bar's title row over its width in the smallest
  /// window (acceptance-23).
  Widget? _songButtons(Track track, {bool roomy = false}) {
    final forYou = widget.forYou;
    // A recommended song has the thumb-down instead (a narrow bar has room
    // for two buttons beside +); its row menu offers Similar.
    if (_outside?.isRecommended(track.id) ?? false) {
      return IconButton(
        key: const ValueKey('player-dislike'),
        visualDensity: VisualDensity.compact,
        tooltip: "Don't like it: skip, and tell VK",
        icon: const Icon(Icons.thumb_down_outlined, size: 20),
        onPressed: () => _dislike(track),
      );
    }
    if (!roomy || !canFindSimilar(forYou, track)) return null;
    return IconButton(
      key: const ValueKey('player-similar'),
      visualDensity: VisualDensity.compact,
      tooltip: 'Similar songs',
      icon: const Icon(Icons.auto_awesome_outlined, size: 20),
      onPressed: () => openSimilar(context, forYou!, library, track),
    );
  }

  /// The thumb-down: the next song plays at once; the dislike is recorded
  /// and sent to VK meanwhile (A6).
  Future<void> _dislike(Track track) async {
    final forYou = widget.forYou;
    if (forYou == null) return;
    final messenger = ScaffoldMessenger.of(context);
    unawaited(widget.playback.next());
    final note = await forYou.dislike(track);
    if (!mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  /// The accounts part at the end of a song's menu: "Add to (account) on VK"
  /// for each logged-in account that lacks the song (plan 06, E2), then
  /// Remove from library from every account that has it, and for a song in
  /// several accounts also from each one alone (plan 06, C5). None for a
  /// song neither applies to.
  List<PopupMenuEntry<Object>> _accountMenuItems(Track track) {
    final remover = widget.remover;
    final accounts = remover?.accountsOf(track) ?? const [];
    final addable = remover?.addableAccountsOf(track) ?? const [];
    if (accounts.isEmpty && addable.isEmpty) return const [];
    return [
      const PopupMenuDivider(),
      for (final source in addable)
        PopupMenuItem(
          key: ValueKey('menu-add-to-${source.id}'),
          value: _AddTo(source.id),
          child: Text('Add to ${source.name} on VK'),
        ),
      if (accounts.isNotEmpty)
        const PopupMenuItem(
          key: ValueKey('menu-remove-from-library'),
          value: _RemoveFrom(null),
          child: Text('Remove from library'),
        ),
      if (accounts.length > 1)
        for (final source in accounts)
          PopupMenuItem(
            key: ValueKey('menu-remove-from-${source.id}'),
            value: _RemoveFrom(source.id),
            child: Text('Remove from ${source.name} only'),
          ),
    ];
  }

  /// Adds [track] to the VK songs of the account [sourceId]: a note says so
  /// at once, and then where it went or why not.
  Future<void> _addToAccount(Track track, int sourceId) async {
    final remover = widget.remover;
    if (remover == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final name = [
      for (final source in remover.addableAccountsOf(track))
        if (source.id == sourceId) source.name,
    ].firstOrNull;
    if (name != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Adding "${track.title}" to $name...')),
        );
    }
    final note = await remover.addTo(track, sourceId);
    if (!mounted || note.isEmpty) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  /// Removes [track] (from [onlySource] alone when given): the row slides
  /// out, then a note says what happened and offers Undo for 6 s.
  Future<void> _removeSong(Track track, {int? onlySource}) async {
    final remover = widget.remover;
    if (remover == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final result = await remover.remove(track, onlySource: onlySource);
    if (!mounted || result.note.isEmpty) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(result.note),
          duration: removeUndoTime,
          // A note with an action stays until closed unless told not to.
          persist: false,
          action: result.canUndo
              ? SnackBarAction(
                  key: const ValueKey('note-undo'),
                  label: 'Undo',
                  onPressed: () => unawaited(_undoRemove(result)),
                )
              : null,
        ),
      );
  }

  /// Puts back what [result] removed; a note only when that fails.
  Future<void> _undoRemove(RemoveResult result) async {
    final remover = widget.remover;
    if (remover == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final note = await remover.undo(result);
    if (!mounted || note == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(note)));
  }

  /// A found song's right-click menu: what any song outside the library
  /// offers.
  Future<void> _showFoundMenu(Track track, Offset position) async {
    final album = library.albumOf(track);
    // A found song the library has removes the library's copy.
    final copy = widget.catalog?.libraryCopyOf(track.id);
    final action = await _showMenuAt<Object>(
      position,
      song: track,
      items: [
        const PopupMenuItem(
          key: ValueKey('menu-play-next'),
          value: 'play-next',
          child: Text('Play next'),
        ),
        const PopupMenuItem(
          key: ValueKey('menu-add-to-queue'),
          value: 'add-to-queue',
          child: Text('Add to queue'),
        ),
        if (album != null)
          const PopupMenuItem(
            key: ValueKey('menu-open-album'),
            value: 'open-album',
            child: Text('Open the album'),
          ),
        if (track.hasCover)
          const PopupMenuItem(
            key: ValueKey('menu-view-cover'),
            value: 'view-cover',
            child: Text('View cover'),
          ),
        if (copy != null) ..._accountMenuItems(copy),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _RemoveFrom(:final sourceId):
        await _removeSong(copy!, onlySource: sourceId);
      case _AddTo(:final sourceId):
        await _addToAccount(copy!, sourceId);
      case 'play-next':
        await widget.playback.playNext(track);
      case 'add-to-queue':
        await widget.playback.addToQueue(track);
      case 'open-album':
        library.jump.clear();
        library.openAlbum(track);
      case 'view-cover':
        await showCoverViewer(context, track);
    }
  }
}

/// The search box: a pill with the Ctrl F hint and a clear button.
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// What the box searches, shown while it is empty.
  final String hint;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(20),
      borderSide: BorderSide(color: colors.line),
    );
    return TextField(
      key: const ValueKey('search-box'),
      controller: controller,
      // Not focused at the start: Space must resume the song, not type.
      focusNode: focusNode,
      style: const TextStyle(fontSize: 15),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: colors.surface,
        hintText: hint,
        hintStyle: TextStyle(color: colors.dim2),
        prefixIcon: Icon(Icons.search, color: colors.dim2, size: 20),
        suffixIcon: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.text.isNotEmpty)
                IconButton(
                  tooltip: 'Clear search (Esc)',
                  onPressed: controller.clear,
                  icon: Icon(Icons.close, size: 18, color: colors.dim),
                ),
              Container(
                margin: const EdgeInsets.only(right: 12),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  'Ctrl F',
                  style: TextStyle(fontSize: 11, color: colors.dim),
                ),
              ),
            ],
          ),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 11),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: colors.accent),
        ),
      ),
      onSubmitted: (_) => onSubmitted(),
    );
  }
}

class _ViewHeading extends StatelessWidget {
  const _ViewHeading({
    required this.title,
    required this.count,
    required this.jump,
    required this.tight,
    this.filter,
    this.filterTakesRoom = false,
    this.onBack,
    this.detail,
    this.actions = const [],
  });

  /// Whether [filter] takes the room its pills need, up to half the row,
  /// instead of an even share with the title: a page's short title
  /// (Artists, Playlists, For you; plan 12) leaves the pills that room.
  final bool filterTakesRoom;

  /// Buttons at the end of the title row (a song's versions: search again).
  final List<Widget> actions;

  final String title;
  final String? count;
  final TypeJump jump;

  /// Goes back to the place before (an album shows a Back button).
  final VoidCallback? onBack;

  /// A line under the title (an album's artist and loading state).
  final String? detail;

  /// A short window: a smaller title, so that the list keeps its rows.
  final bool tight;

  /// The source filter, when there are sources to choose from.
  final Widget? filter;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return LayoutBuilder(
      builder: (context, box) => _build(context, colors, box.maxWidth),
    );
  }

  /// A page narrower than this has its pills on a row of their own under
  /// the title, which keeps its room (live check 78a: at 420 px the title
  /// "Artists" was gone).
  static const pagePillsBelowWidth = 640.0;

  Widget _build(BuildContext context, OwnColors colors, double width) {
    final pillsBelow =
        filter != null && filterTakesRoom && width < pagePillsBelowWidth;
    final heading = Padding(
      padding: EdgeInsets.fromLTRB(
        onBack == null ? 24 : 12,
        0,
        24,
        tight || detail != null || pillsBelow ? 4 : 10,
      ),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            if (onBack != null) ...[
              IconButton(
                key: const ValueKey('album-back'),
                tooltip: 'Back (Alt+Left)',
                visualDensity: tight ? VisualDensity.compact : null,
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back),
              ),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: tight ? 16 : 26,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (count != null) ...[
                    const SizedBox(width: 10),
                    // Shrinks too: a short window has the filters in this row.
                    Flexible(
                      child: Text(
                        count!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: colors.dim),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (filter != null && !pillsBelow) ...[
              const SizedBox(width: 12),
              // Up to half the row; more chips than fit scroll sideways.
              if (filterTakesRoom)
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: box.maxWidth / 2),
                  child: filter!,
                )
              else
                Flexible(child: filter!),
            ],
            ...actions,
            if (jump.isTyping) ...[
              const SizedBox(width: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: _JumpPill(jump: jump),
              ),
            ],
          ],
        ),
      ),
    );
    final detailLine = detail;
    if (detailLine == null && !pillsBelow) return heading;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        heading,
        if (pillsBelow)
          Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, tight ? 4 : 10),
            child: Align(alignment: Alignment.centerLeft, child: filter),
          ),
        if (detailLine != null)
          Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, tight ? 4 : 10),
            child: Text(
              detailLine,
              key: const ValueKey('album-status'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: colors.dim),
            ),
          ),
      ],
    );
  }
}

/// Chips that filter every list to one account's songs: "All", then one per
/// source with songs, in its color. A song merged from several accounts is
/// under each of them.
class _SourceFilter extends StatelessWidget {
  const _SourceFilter({required this.library, required this.tight});

  final LibraryController library;
  final bool tight;

  @override
  Widget build(BuildContext context) {
    final chosen = library.sourceFilter;
    return SingleChildScrollView(
      key: const ValueKey('source-filter'),
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SourceChip(
            key: const ValueKey('source-filter-all'),
            label: 'All',
            tooltip: 'Songs from every account',
            selected: chosen == null,
            tight: tight,
            onTap: () => library.showSource(null),
          ),
          for (final source in library.filterSources) ...[
            const SizedBox(width: 6),
            _SourceChip(
              key: ValueKey('source-filter-${source.id}'),
              label: source.name,
              tooltip: 'Only songs from ${source.name}',
              dot: colorOfSource(context, source),
              selected: chosen == source.id,
              tight: tight,
              onTap: () =>
                  library.showSource(chosen == source.id ? null : source.id),
            ),
          ],
        ],
      ),
    );
  }
}

/// One choice of [_SourceFilter]: a pill, filled when chosen.
class _SourceChip extends StatelessWidget {
  const _SourceChip({
    super.key,
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.tight,
    required this.onTap,
    this.dot,
  });

  final String label;
  final String tooltip;
  final bool selected;
  final bool tight;
  final VoidCallback onTap;

  /// The source's color, left of the name.
  final Color? dot;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? colors.accentBg : Colors.transparent,
          shape: StadiumBorder(
            side: BorderSide(color: selected ? colors.accent : colors.line),
          ),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: tight ? 2 : 5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (dot != null) ...[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: dot,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected ? colors.accent : colors.dim,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Names the columns of [_SongRow] above the list, where scrolling leaves it
/// in place. Its widths and gaps are the row's, or the two would drift apart.
class _ListHeader extends StatelessWidget {
  const _ListHeader({
    required this.numbered,
    required this.showAlbum,
    this.playColumns = PlayColumns.none,
    this.filters,
  });

  /// Whether the rows show numbers instead of tiles.
  final bool numbered;
  final bool showAlbum;
  final PlayColumns playColumns;

  /// The Songs list's sort; null: the titles do not sort.
  final SongFilters? filters;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final style = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w500,
      color: colors.dim2,
    );
    Widget title(String label, SongSort sort, {bool right = false}) {
      final filters = this.filters;
      if (filters == null) {
        return Text(
          label,
          textAlign: right ? TextAlign.right : null,
          style: style,
        );
      }
      return _SortTitle(
        label: label,
        sort: sort,
        filters: filters,
        right: right,
        style: style,
      );
    }

    final period = filters?.period.label(filters!.now) ?? '';
    return Container(
      key: const ValueKey('list-header'),
      // The list's side padding plus the row's.
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 6),
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.line)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: numbered
                ? Text('#', textAlign: TextAlign.right, style: style)
                : null,
          ),
          const SizedBox(width: 14),
          Expanded(flex: 16, child: title('Title', SongSort.title)),
          if (showAlbum) ...[
            const SizedBox(width: 14),
            Expanded(flex: 10, child: title('Album', SongSort.album)),
          ],
          // The heart and the stored mark have no header: their tooltips
          // explain them.
          const SizedBox(width: _heartGap + _heartWidth + 14 + 18),
          if (playColumns != PlayColumns.none) ...[
            const SizedBox(width: 14),
            SizedBox(
              width: _playsWidth,
              child: Tooltip(
                message:
                    'Counted plays in $period: a play counts after half '
                    'the song or 4 minutes',
                child: title('Plays', SongSort.plays, right: true),
              ),
            ),
            if (playColumns == PlayColumns.all) ...[
              const SizedBox(width: 14),
              SizedBox(
                width: _listenedWidth,
                child: Tooltip(
                  message: 'Time heard in $period, skips too',
                  child: title('Listened', SongSort.listened, right: true),
                ),
              ),
            ],
            const SizedBox(width: 14),
            SizedBox(
              width: _lastPlayedWidth,
              child: title('Last played', SongSort.lastPlayed),
            ),
            if (playColumns == PlayColumns.all) ...[
              const SizedBox(width: 14),
              SizedBox(
                width: _addedWidth,
                child: title('Added', SongSort.added),
              ),
            ],
          ],
          const SizedBox(width: 14),
          SizedBox(
            width: 44,
            child: title('Time', SongSort.length, right: true),
          ),
        ],
      ),
    );
  }
}

const _playsWidth = 48.0;

/// The heart's place on a song row, and the gap before it (plan 05).
const _heartWidth = 28.0;
const _heartGap = 8.0;
const _listenedWidth = 78.0;
const _lastPlayedWidth = 92.0;
const _addedWidth = 92.0;

/// A column title that sorts the Songs list: click to sort by it, again to
/// turn the order around; the sorted column is colored with an arrow.
class _SortTitle extends StatelessWidget {
  const _SortTitle({
    required this.label,
    required this.sort,
    required this.filters,
    required this.right,
    required this.style,
  });

  final String label;
  final SongSort sort;
  final SongFilters filters;
  final bool right;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final on = filters.sort == sort;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: on ? style.copyWith(color: colors.accent) : style,
    );
    final arrow = Icon(
      filters.descending ? Icons.arrow_downward : Icons.arrow_upward,
      size: 12,
      color: colors.accent,
    );
    return Semantics(
      button: true,
      selected: on,
      child: InkWell(
        key: ValueKey('sort-${sort.name}'),
        borderRadius: BorderRadius.circular(4),
        onTap: () => filters.sortBy(sort),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: right
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: [
            if (on && right) arrow,
            Flexible(child: text),
            if (on && !right) arrow,
          ],
        ),
      ),
    );
  }
}

/// The play cells of a Songs row, after the stored mark: Plays (in the
/// page's period), Listened, Last played and Added, as [columns] says.
List<Widget> _playCells(
  PlayColumns columns, {
  required SongPlays? periodPlays,
  required SongPlays? allTimePlays,
  required int addedAt,
  required DateTime now,
  required OwnColors colors,
  bool blank = false,
}) {
  if (columns == PlayColumns.none) return const [];
  // A found song outside the library has no plays and no Added date: the
  // cells stay empty, so its row keeps the columns of the rows above.
  if (blank) {
    return [
      const SizedBox(width: 14 + _playsWidth),
      if (columns == PlayColumns.all)
        const SizedBox(width: 14 + _listenedWidth),
      const SizedBox(width: 14 + _lastPlayedWidth),
      if (columns == PlayColumns.all) const SizedBox(width: 14 + _addedWidth),
    ];
  }
  final dim = TextStyle(fontSize: 13, color: colors.dim2);
  final plays = periodPlays?.plays ?? 0;
  return [
    const SizedBox(width: 14),
    SizedBox(
      width: _playsWidth,
      child: Text(
        plays == 0 ? '-' : '$plays',
        textAlign: TextAlign.right,
        style: plays == 0
            ? dim
            : const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
      ),
    ),
    if (columns == PlayColumns.all) ...[
      const SizedBox(width: 14),
      SizedBox(
        width: _listenedWidth,
        child: Text(
          listenedText(periodPlays?.listenedMs ?? 0),
          textAlign: TextAlign.right,
          maxLines: 1,
          style: dim,
        ),
      ),
    ],
    const SizedBox(width: 14),
    SizedBox(
      width: _lastPlayedWidth,
      child: Text(
        lastPlayedText(allTimePlays?.lastMs, now),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 13, color: colors.dim),
      ),
    ),
    if (columns == PlayColumns.all) ...[
      const SizedBox(width: 14),
      SizedBox(
        width: _addedWidth,
        child: Text(
          dayText(addedAt),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: dim,
        ),
      ),
    ],
  ];
}

/// What was typed for a jump and how it went: "mad  2 of 3" or "mad  no
/// match". It sits in the heading so that it never covers a row.
class _JumpPill extends StatelessWidget {
  const _JumpPill({required this.jump});

  final TypeJump jump;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final found = jump.matchCount > 0;
    return Container(
      key: const ValueKey('jump-pill'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: found ? colors.accentBg : colors.surface,
        border: Border.all(color: found ? colors.accent : colors.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: jump.text.trimRight(),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            TextSpan(
              text: found
                  ? '  ${jump.matchNumber} of ${jump.matchCount}'
                  : '  no match',
              style: TextStyle(color: colors.dim),
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 13),
      ),
    );
  }
}

/// A view planned after the MVP: says what it will hold.
class _LaterPage extends StatelessWidget {
  const _LaterPage({required this.view});

  final LibraryView view;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final text = switch (view.kind) {
      ViewKind.artists =>
        'Every artist with their songs from all sources, and a page per '
            'artist. Planned after the MVP.',
      _ =>
        'Ordered lists you arrange and edit freely, next to Stacks, which '
            'only grow on top. Planned after the MVP; this page will host '
            'them.',
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 15, height: 1.5, color: colors.dim),
        ),
      ),
    );
  }
}

class _SongRow extends StatelessWidget {
  const _SongRow({
    this.phone = false,
    this.note,
    this.trailing,
    super.key,
    required this.number,
    this.dragHandle,
    required this.track,
    required this.cover,
    required this.stored,
    required this.downloading,
    required this.saving,
    required this.storage,
    required this.thumbnails,
    required this.showAlbum,
    required this.isCurrent,
    required this.isJump,
    required this.playing,
    this.picked = false,
    this.picking = false,
    this.linksOff = false,
    required this.onTap,
    this.onLongPress,
    required this.onMenu,
    required this.versionTag,
    this.favorite = false,
    this.onFavorite,
    this.onOpenAlbum,
    this.outsideMeaning,
    this.tagsUnderTitle = false,
    this.playColumns = PlayColumns.none,
    this.versions,
    this.periodPlays,
    this.allTimePlays,
    this.now,
    this.statsOf,
    this.action,
    this.mark,
  });

  /// What sits in the heart's slot instead of the heart: the + of a found
  /// song (plan 06, C3).
  final Widget? action;

  /// The phone's row (plan 17 B6): 64 dp, cover, two lines and a menu
  /// button, since a finger has no right click. False on the PC.
  final bool phone;

  /// The mark instead of the stored-audio one: a found song's globe, or
  /// the cloud once it is added.
  final Widget? mark;

  /// Which play columns show (Songs only).
  final PlayColumns playColumns;

  /// Where the length of the file that plays comes from, when the app
  /// measured it (a song whose VK file was found swapped).
  final VersionBook? versions;

  /// The song's plays in the page's period, and of all time.
  final SongPlays? periodPlays;
  final SongPlays? allTimePlays;

  /// Today, for "Last played".
  final DateTime? now;

  /// The library song whose Added date fills the play cells, when that is
  /// not [track] itself: a song VK found that the library has shows the
  /// library copy's Added (and [periodPlays] / [allTimePlays] of that copy).
  /// Null: [track]'s own, and empty cells for a song outside the library.
  final Track? statsOf;

  /// The tags go after the artist, on the title's second line, instead of
  /// the Album column (a song's versions: the line has room for words).
  final bool tagsUnderTitle;

  /// The mark of a song whose VK file was swapped (Stage K), as an icon when
  /// compact; empty for every other song. On a song's versions, the
  /// version's own tags.
  final Widget Function(bool compact) versionTag;

  /// What the mark of a song outside the library says; null: a song of an
  /// album.
  final String? outsideMeaning;

  /// Position in the list, shown when thumbnails are off.
  final int number;

  /// The grip that moves the row, before its cover; only in a playlist the
  /// account made, with nothing narrowing it (plan 08 C5).
  final Widget? dragHandle;
  final Track track;

  /// The song with the cover and album name its row shows: in an album's
  /// place, the album's (`LibraryController.rowCover`).
  final Track cover;

  /// How the song's audio is stored now (may be newer than [track]).
  final StoredState stored;
  final bool downloading;

  /// Being saved to the cache while it streams.
  final bool saving;
  final AudioStorage? storage;
  final bool thumbnails;

  /// Whether there is room for the Album column. Without it the song's tags
  /// stay on the row, as icons after the title.
  final bool showAlbum;
  final bool isCurrent;

  /// The row reached by typing: outlined, so that it reads apart from the
  /// current song's fill and can be the same row.
  final bool isJump;

  /// Whether the player is playing (not paused), for the current row.
  final bool playing;

  /// Whether the song is picked (plan 11 F3): a check on its cover.
  final bool picked;

  /// Whether the list is picking songs: a row's fill then means picked, so
  /// the playing song keeps only its mark.
  final bool picking;

  /// A click anywhere on the row is the row's: while picking, or while
  /// Ctrl or Shift is held, its links would open another list.
  final bool linksOff;
  final VoidCallback onTap;

  /// Starts picking with this song (a long press, for touch); null where
  /// songs cannot be picked.
  final VoidCallback? onLongPress;

  /// Opens the song's menu at a position on screen (right click).
  final void Function(Offset position) onMenu;

  /// The new phone layout's words after the artist ("on PC", "skipped":
  /// History, plan 17 B11) and what stands before the menu (the time a
  /// song was played). Other layouts leave them out.
  final String? note;
  final Widget? trailing;

  /// Opens the song's album (a click on its name).
  final VoidCallback? onOpenAlbum;

  /// Whether the song is a favorite (plan 05).
  final bool favorite;

  /// Makes the song a favorite or no longer one; null: no heart (a song
  /// outside the library, a version).
  final VoidCallback? onFavorite;

  @override
  Widget build(BuildContext context) {
    if (phone) return _materialRow(context);
    final colors = OwnColors.of(context);
    // A song gone from VK without stored audio cannot play: shown faded.
    final unplayable = track.isGone && stored.path == null;
    final (icon, meaning) = switch (stored) {
      _ when downloading => (Icons.download_outlined, 'Downloading'),
      _ when saving => (Icons.cloud_outlined, 'Saving to the cache'),
      (path: String _, pinned: true) => (
        Icons.download_done,
        'Downloaded: kept until you remove it',
      ),
      (path: String _, pinned: false) => (
        Icons.cloud_done_outlined,
        'Cached: plays without the network',
      ),
      _ when !track.inLibrary => (
        Icons.public,
        outsideMeaning ?? 'Not in your library: streams from the album on VK',
      ),
      _ when track.source == TrackSource.vk => (
        Icons.cloud_outlined,
        'Streams from VK',
      ),
      _ => (Icons.music_note_outlined, 'Generated test song'),
    };
    final dimStyle = TextStyle(fontSize: 13, color: colors.dim);
    List<Widget> tags({required bool compact}) => [
      versionTag(compact),
      if (track.mergedLikely) ...[
        const SizedBox(width: 8),
        _Tag(
          key: ValueKey('likely-tag-${track.id}'),
          label: 'likely same',
          icon: Icons.join_inner,
          compact: compact,
          explanation:
              'Your accounts have this song as two different files that '
              'are probably the same recording: one VK song id, and both '
              'play within 1 s of each other. Shown once because "Also '
              'merge likely copies" is on in VK accounts.',
        ),
      ],
      if (track.isGone) ...[
        const SizedBox(width: 8),
        _Tag(
          key: const ValueKey('gone-tag'),
          label: 'gone from VK',
          icon: Icons.cloud_off_outlined,
          compact: compact,
          explanation: stored.path != null
              ? 'VK no longer has this song. It stays in your library and '
                    'plays from the stored copy.'
              : 'VK no longer has this song. It stays in your library, '
                    'History and Stacks, but there is no stored copy to play.',
        ),
      ],
      if (track.source == TrackSource.generated) ...[
        const SizedBox(width: 8),
        _Tag(
          key: const ValueKey('filler-tag'),
          label: 'filler',
          icon: Icons.science_outlined,
          compact: compact,
          explanation:
              'Generated speed-test song: made-up name, plays one of a few '
              'cached real songs.',
        ),
      ],
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      // A long press picks with touch only: with the mouse, a held click
      // stays a click, and it never takes a playlist's drag handle (review
      // finding).
      child: GestureDetector(
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
        },
        onLongPress: onLongPress,
        child: Material(
          color: (picking ? picked : isCurrent)
              ? colors.accentBg
              : Colors.transparent,
          // Material fades a new shape in over 200 ms: too slow for an outline
          // that moves with every key.
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: isJump
                ? BorderSide(color: colors.accent, width: 1.5)
                : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            hoverColor: colors.hover,
            onTap: onTap,
            onSecondaryTapUp: (details) => onMenu(details.globalPosition),
            child: RowHoverScope(
              // While picking (or about to, Ctrl or Shift held), a click
              // anywhere on the row picks it: its artist, album and version
              // links would open another list and drop the picks (review
              // finding, live check 75d).
              child: AbsorbPointer(
                absorbing: linksOff,
                child: Opacity(
                  opacity: unplayable ? 0.5 : 1,
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: dragHandle == null ? 14 : 0,
                      right: 14,
                    ),
                    child: Row(
                      children: [
                        ?dragHandle,
                        SizedBox(
                          width: 44,
                          child: picked
                              ? _PickedMark(
                                  key: ValueKey('picked-${track.id}'),
                                  cover: thumbnails ? cover : null,
                                )
                              : thumbnails
                              ? Stack(
                                  alignment: Alignment.center,
                                  children: [
                                    TrackTile(
                                      track: cover,
                                      size: 44,
                                      radius: 8,
                                    ),
                                    if (isCurrent)
                                      Container(
                                        width: 44,
                                        height: 44,
                                        decoration: BoxDecoration(
                                          color: const Color(0xB30A0C10),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        alignment: Alignment.center,
                                        child: PlayingMark(
                                          playing: playing,
                                          size: 18,
                                          color: Colors.white,
                                        ),
                                      ),
                                  ],
                                )
                              : Align(
                                  alignment: Alignment.centerRight,
                                  child: isCurrent
                                      ? PlayingMark(
                                          playing: playing,
                                          size: 16,
                                          color: colors.accent,
                                        )
                                      : Text(
                                          '$number',
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: colors.dim2,
                                          ),
                                        ),
                                ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          flex: 16,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                track.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: isCurrent ? colors.currentText : null,
                                ),
                              ),
                              if (tagsUnderTitle)
                                Row(
                                  children: [
                                    Flexible(
                                      child: ArtistAlbumLine(
                                        key: ValueKey(
                                          'artist-line-${track.id}',
                                        ),
                                        artist: track.artist,
                                        album: '',
                                        style: dimStyle,
                                        albumStyle: dimStyle,
                                        track: track,
                                      ),
                                    ),
                                    ...tags(compact: false),
                                  ],
                                )
                              else
                                ArtistAlbumLine(
                                  key: ValueKey('artist-line-${track.id}'),
                                  artist: track.artist,
                                  album: '',
                                  style: dimStyle,
                                  albumStyle: dimStyle,
                                  track: track,
                                ),
                            ],
                          ),
                        ),
                        // Album, with the gone and filler tags at its end, so
                        // a tag never shifts the columns. In a narrow column the
                        // tags shrink to an icon with the same explanation.
                        if (showAlbum) ...[
                          const SizedBox(width: 14),
                          Expanded(
                            flex: 10,
                            child: LayoutBuilder(
                              builder: (context, box) => Row(
                                children: [
                                  Expanded(
                                    child: AlbumLink(
                                      key: ValueKey('album-${track.id}'),
                                      album: cover.album ?? '',
                                      style: dimStyle,
                                      onOpen: (cover.album ?? '').isEmpty
                                          ? null
                                          : onOpenAlbum,
                                    ),
                                  ),
                                  if (!tagsUnderTitle)
                                    ...tags(compact: box.maxWidth < 150),
                                ],
                              ),
                            ),
                          ),
                        ] else if (!tagsUnderTitle)
                          ...tags(compact: true),
                        ...[
                          const SizedBox(width: _heartGap),
                          SizedBox(
                            width: _heartWidth,
                            child: action != null
                                ? OverflowBox(
                                    maxWidth: 34,
                                    maxHeight: 34,
                                    child: action,
                                  )
                                : onFavorite == null
                                ? null
                                : RowHeart(
                                    key: ValueKey('heart-${track.id}'),
                                    favorite: favorite,
                                    onPressed: onFavorite!,
                                  ),
                          ),
                        ],
                        const SizedBox(width: 14),
                        if (mark != null)
                          SizedBox(width: 18, child: mark)
                        else
                          _SourceMark(
                            track: track,
                            meaning: meaning,
                            child: storage != null && (downloading || saving)
                                ? FillingIcon(
                                    key: ValueKey('filling-${track.id}'),
                                    storage: storage!,
                                    track: track,
                                    icon: icon,
                                    filled: downloading
                                        ? Icons.download
                                        : Icons.cloud,
                                    size: 18,
                                    color: sourceColor(context, track),
                                  )
                                : Icon(
                                    icon,
                                    key: ValueKey(
                                      'mark-${track.id}-${icon.codePoint}',
                                    ),
                                    size: 18,
                                    color: sourceColor(context, track),
                                  ),
                          ),
                        ..._playCells(
                          playColumns,
                          periodPlays: periodPlays,
                          allTimePlays: allTimePlays,
                          addedAt: (statsOf ?? track).addedAt,
                          now: now ?? DateTime.now(),
                          colors: colors,
                          blank: !(statsOf ?? track).inLibrary,
                        ),
                        const SizedBox(width: 14),
                        _LengthCell(
                          track: track,
                          versions: versions,
                          color: colors.dim2,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

extension on _SongRow {
  /// The phone's new layout's row (plan 17 B6, Design 2): 64 dp, a 48 dp
  /// cover, the title over the artist, one menu button. No heart, no length
  /// and no cloud on every row: a small mark only on downloaded songs (and
  /// on songs outside the library), the gone, likely and filler tags as
  /// icons on the second line, the playing song in the primary color with
  /// its moving mark.
  Widget _materialRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = OwnColors.of(context);
    final unplayable = track.isGone && stored.path == null;
    final second = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      color: scheme.onSurfaceVariant,
    );
    // The one mark a row may carry before the artist.
    final (IconData, String)? lead = switch (stored) {
      _ when downloading => (Icons.download_outlined, 'Downloading'),
      (path: String _, pinned: true) => (
        Icons.download_done,
        'Downloaded: kept until you remove it',
      ),
      _ when !track.inLibrary => (
        Icons.public,
        outsideMeaning ?? 'Not in your library: streams from VK',
      ),
      _ => null,
    };
    final selected = picking ? picked : isCurrent;
    return GestureDetector(
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
      },
      onLongPress: onLongPress,
      child: Material(
        color: selected
            ? scheme.secondaryContainer.withValues(alpha: picking ? 1 : 0.55)
            : Colors.transparent,
        animationDuration: Duration.zero,
        shape: isJump
            ? RoundedRectangleBorder(
                side: BorderSide(color: scheme.primary, width: 1.5),
              )
            : null,
        child: InkWell(
          onTap: onTap,
          child: AbsorbPointer(
            absorbing: linksOff,
            child: Opacity(
              opacity: unplayable ? 0.5 : 1,
              child: Padding(
                padding: EdgeInsets.only(left: dragHandle == null ? 16 : 0),
                child: Row(
                  children: [
                    ?dragHandle,
                    SizedBox(
                      width: 48,
                      height: 48,
                      child: picked
                          ? _PickedMark(
                              key: ValueKey('picked-${track.id}'),
                              cover: thumbnails ? cover : null,
                            )
                          : thumbnails
                          ? TrackTile(track: cover, size: 48, radius: 8)
                          : Center(
                              child: Text(
                                '$number',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              height: 24 / 16,
                              fontWeight: FontWeight.w500,
                              color: isCurrent
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                          ),
                          Row(
                            children: [
                              if (lead case (final icon, final meaning))
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Tooltip(
                                    message: meaning,
                                    child: Icon(
                                      icon,
                                      key: ValueKey(
                                        'mark-${track.id}-${icon.codePoint}',
                                      ),
                                      size: 16,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              Flexible(
                                child: ArtistAlbumLine(
                                  key: ValueKey('artist-line-${track.id}'),
                                  artist: track.artist,
                                  album: '',
                                  style: second,
                                  albumStyle: second,
                                  track: track,
                                ),
                              ),
                              if (note case final note? when note.isNotEmpty)
                                Text(' · $note', style: second),
                              if (track.mergedLikely)
                                _rowTagIcon(
                                  ValueKey('likely-tag-${track.id}'),
                                  Icons.join_inner,
                                  'Likely the same recording as another of your '
                                  'accounts\' songs',
                                  scheme,
                                ),
                              if (track.isGone)
                                _rowTagIcon(
                                  const ValueKey('gone-tag'),
                                  Icons.cloud_off_outlined,
                                  stored.path != null
                                      ? 'Gone from VK: plays from the stored copy'
                                      : 'Gone from VK, and no stored copy to play',
                                  scheme,
                                ),
                              if (track.source == TrackSource.generated)
                                _rowTagIcon(
                                  const ValueKey('filler-tag'),
                                  Icons.science_outlined,
                                  'Generated speed-test song',
                                  scheme,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (trailing case final trailing?)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: trailing,
                      )
                    else if (isCurrent && !picking)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: PlayingMark(
                          playing: playing,
                          size: 20,
                          color: scheme.primary,
                        ),
                      ),
                    ?action,
                    if (storage != null && saving)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: FillingIcon(
                          key: ValueKey('filling-${track.id}'),
                          storage: storage!,
                          track: track,
                          icon: Icons.cloud_outlined,
                          filled: Icons.cloud,
                          size: 16,
                          color: colors.dim,
                        ),
                      ),
                    Builder(
                      builder: (button) => IconButton(
                        key: ValueKey('row-more-${track.id}'),
                        tooltip: 'More for ${track.title}',
                        color: scheme.onSurfaceVariant,
                        onPressed: () {
                          final box = button.findRenderObject() as RenderBox;
                          onMenu(
                            box.localToGlobal(
                              box.size.bottomRight(Offset.zero),
                            ),
                          );
                        },
                        icon: const Icon(Icons.more_vert),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// A tag as a small icon after the artist, its meaning on a long press.
  Widget _rowTagIcon(
    Key key,
    IconData icon,
    String meaning,
    ColorScheme scheme,
  ) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Tooltip(
      key: key,
      message: meaning,
      child: Icon(icon, size: 16, color: scheme.onSurfaceVariant),
    ),
  );
}

/// The list width below which the picks bar's buttons are icons.
const picksBarWordsWidth = 560.0;

/// The bar that takes the column titles' place while songs are picked
/// (plan 11 F3): X ends picking, the count (with how many a search hides),
/// Pick all for the songs shown, and Karaoke videos of the picked songs.
class _PicksBar extends StatelessWidget {
  const _PicksBar({
    required this.picks,
    required this.shown,
    required this.onKaraoke,
    required this.width,
  });

  final SongPicks picks;

  /// The list's width: below [picksBarWordsWidth] the buttons are icons.
  final double width;

  /// The songs the list shows now.
  final List<Track> shown;

  /// Null: the app makes no karaoke videos.
  final VoidCallback? onKaraoke;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final count = picks.count;
    final shownIds = {for (final track in shown) track.id};
    final hidden = picks.tracks
        .where((track) => !shownIds.contains(track.id))
        .length;
    final compact = ButtonStyle(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10),
      ),
      minimumSize: const WidgetStatePropertyAll(Size(0, 26)),
    );
    // The size only: a button's own text style would drop the app's font.
    const small = TextStyle(fontSize: 13);
    // Short of room, the buttons are icons with their words in the
    // tooltip, as in the heading.
    final narrow = width < picksBarWordsWidth;
    const iconBox = BoxConstraints.tightFor(width: 34, height: 26);
    return Container(
      key: const ValueKey('picks-bar'),
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 2),
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.line)),
      ),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('picks-clear'),
            tooltip: 'Stop picking (Esc)',
            onPressed: picks.clear,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 30, height: 26),
            padding: EdgeInsets.zero,
            iconSize: 18,
            icon: const Icon(Icons.close),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              [
                count == 1 ? '1 song picked' : '$count songs picked',
                if (hidden > 0) '$hidden not shown by the search',
              ].join(', '),
              key: const ValueKey('picks-count'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.accent,
              ),
            ),
          ),
          if (!picks.allPicked(shown))
            narrow
                ? IconButton(
                    key: const ValueKey('picks-all'),
                    tooltip: 'Pick all: every song shown (Ctrl+A)',
                    onPressed: () => picks.pickAll(shown),
                    constraints: iconBox,
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    icon: const Icon(Icons.select_all),
                  )
                : Tooltip(
                    message: 'Pick every song shown (Ctrl+A)',
                    child: TextButton(
                      key: const ValueKey('picks-all'),
                      style: compact,
                      onPressed: () => picks.pickAll(shown),
                      child: const Text('Pick all', style: small),
                    ),
                  ),
          if (onKaraoke != null)
            narrow
                ? IconButton(
                    key: const ValueKey('picks-karaoke'),
                    tooltip: 'Karaoke videos of the picked songs...',
                    onPressed: onKaraoke,
                    constraints: iconBox,
                    padding: EdgeInsets.zero,
                    iconSize: 18,
                    color: Theme.of(context).colorScheme.primary,
                    icon: const Icon(Icons.movie_outlined),
                  )
                : TextButton.icon(
                    key: const ValueKey('picks-karaoke'),
                    style: compact,
                    onPressed: onKaraoke,
                    icon: const Icon(Icons.movie_outlined, size: 16),
                    label: const Text('Karaoke videos...', style: small),
                  ),
        ],
      ),
    );
  }
}

/// A picked row's leading mark: a check on the dimmed cover, or alone
/// where the list shows numbers.
class _PickedMark extends StatelessWidget {
  const _PickedMark({super.key, required this.cover});

  /// The song for the cover tile; null: numbers instead of covers.
  final Track? cover;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final check = Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(color: colors.accent, shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Icon(Icons.check, size: 16, color: colors.onAccent),
    );
    final cover = this.cover;
    if (cover == null) {
      return Align(alignment: Alignment.centerRight, child: check);
    }
    return Semantics(
      label: 'Picked',
      child: Stack(
        alignment: Alignment.center,
        children: [
          Opacity(
            opacity: 0.45,
            child: TrackTile(track: cover, size: 44, radius: 8),
          ),
          check,
        ],
      ),
    );
  }
}

/// A row's mark with what it means on hover. A song in several accounts also
/// shows the second account's color, as a dot at the mark's corner, which
/// leaves the columns where they are.
class _SourceMark extends StatelessWidget {
  const _SourceMark({
    required this.track,
    required this.meaning,
    required this.child,
  });

  final Track track;
  final String meaning;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // A row whose own copy was removed while another account keeps it has
    // one account left: no second dot (live check 78a: it threw).
    if (track.copies.isEmpty) return Tooltip(message: meaning, child: child);
    final accounts = sourceColors(context, track);
    if (accounts.length < 2) return Tooltip(message: meaning, child: child);
    return Tooltip(
      message: '$meaning. In ${sourceNames(context, track)}',
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          child,
          Positioned(
            right: -4,
            bottom: -3,
            child: Container(
              key: ValueKey('merged-${track.id}'),
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: accounts[1],
                shape: BoxShape.circle,
                border: Border.all(color: OwnColors.of(context).bg),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A song row's length: the listed one, or the length of the file that
/// really plays when the app measured it and VK's listing is off by more
/// than a few seconds (VK lists some reuploads as 1:04:01 that play 4:04;
/// the user, 2026-12-09: "still shows 1 hour"). The listed length is on
/// hover then.
class _LengthCell extends StatelessWidget {
  const _LengthCell({
    required this.track,
    required this.versions,
    required this.color,
  });

  final Track track;
  final VersionBook? versions;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final versions = this.versions;
    if (versions == null) return _cell(null);
    return ListenableBuilder(
      listenable: versions,
      builder: (context, _) => _cell(versions.choiceFor(track)?.expectSeconds),
    );
  }

  Widget _cell(double? played) {
    final listedSec = track.durationSec;
    final differs = played != null && (played - listedSec).abs() > 3;
    final text = SizedBox(
      width: 44,
      // "1:04:01" is shrunk to fit, not wrapped.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: Text(
          formatDuration(
            Duration(seconds: differs ? played.round() : listedSec),
          ),
          textAlign: TextAlign.right,
          maxLines: 1,
          style: TextStyle(fontSize: 13, color: color),
        ),
      ),
    );
    if (!differs) return text;
    return Tooltip(
      message:
          'The file that plays lasts this long. VK lists '
          '${formatDuration(Duration(seconds: listedSec))}.',
      child: text,
    );
  }
}

/// A small outlined label on a song row, explained on hover.
/// The tags of one row of a song's versions: VK's file now, in use,
/// suggested or the same length, official, and measuring or no file. They
/// shrink to icons (same explanations) when the column is too narrow.
class _VersionTags extends StatelessWidget {
  const _VersionTags({
    required this.version,
    required this.row,
    required this.list,
    required this.choice,
    required this.compact,
  });

  final SongVersion version;

  /// The library song whose versions these are.
  final Track row;
  final VersionList? list;
  final VersionChoice? choice;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final listed = lengthText(row.durationSec.toDouble());
    final inUse = versionInUse(choice, version);
    final suggested =
        choice?.state == VersionState.suggested &&
        choice?.fileKey == version.key;
    final measuring = list?.isMeasuring(version) ?? false;
    final tags = <(String, IconData, String)>[
      if (version.isCurrentFile)
        (
          "VK's file now",
          Icons.cloud_outlined,
          'The file VK gives for this song in your library now.',
        ),
      if (inUse)
        (
          'in use',
          Icons.check_circle_outline,
          'Your library song plays this version.',
        ),
      if (suggested)
        (
          'suggested',
          Icons.auto_awesome_outlined,
          'Chosen automatically: it plays within 1 s of the $listed your '
              'library lists.',
        )
      else if (!inUse && version.matches(row.durationSec))
        (
          'same length',
          Icons.straighten,
          'Plays within 1 s of the $listed your library lists: likely the '
              'recording you added.',
        ),
      if (version.official)
        (
          'official',
          Icons.verified_outlined,
          "VK marks this upload as the artist's official release.",
        ),
      if (measuring)
        (
          'measuring',
          Icons.hourglass_empty,
          'Measuring how long its file plays...',
        )
      else if (version.file == null)
        ('no file', Icons.block, 'VK gives no audio for this upload now.'),
    ];
    if (tags.isEmpty) return const SizedBox.shrink();
    // Most of the Album column: the tags say more here than the album.
    return Flexible(
      flex: 3,
      child: LayoutBuilder(
        builder: (context, box) {
          final labelsWidth = tags.fold<double>(
            0,
            (sum, tag) => sum + tag.$1.length * 6.2 + 26,
          );
          final small = compact || box.maxWidth < labelsWidth;
          // Clipped, never overflowing, when even the icons do not fit.
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            child: Row(
              key: ValueKey('version-tags-${version.key}'),
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (label, icon, explanation) in tags)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: _Tag(
                      key: ValueKey('version-tag-$label'),
                      label: label,
                      icon: icon,
                      explanation: explanation,
                      compact: small,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    super.key,
    required this.label,
    required this.explanation,
    required this.icon,
    this.compact = false,
  });

  final String label;
  final String explanation;

  /// Shown instead of the label when [compact].
  final IconData icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return Tooltip(
      message: explanation,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(6),
        ),
        child: compact
            ? Icon(icon, size: 13, color: colors.dim)
            : Text(
                label,
                maxLines: 1,
                style: TextStyle(fontSize: 11, color: colors.dim),
              ),
      ),
    );
  }
}

/// How long the note after Remove from library offers Undo (plan 06, B3).
const removeUndoTime = Duration(seconds: 6);

/// A Remove choice in a song's menu: every account, or only [sourceId].
class _RemoveFrom {
  const _RemoveFrom(this.sourceId);
  final int? sourceId;
}

/// "Add to (account) on VK" in a song's menu (plan 06, E2).
class _AddTo {
  const _AddTo(this.sourceId);
  final int sourceId;
}

/// A song row that slides out to the side while it is being removed
/// ([leaving]; back in if the remove failed), and flashes in the accent
/// colour when Undo brought it back ([flashing]).
/// A heading button of a VK list: icon and label, or the icon alone with
/// the label as its tooltip when [compact].
class _ListButton extends StatelessWidget {
  const _ListButton({
    super.key,
    required this.compact,
    required this.onPressed,
    required this.icon,
    required this.label,
    this.selected = false,
    this.playing,
  });

  final bool compact;
  final VoidCallback onPressed;
  final IconData icon;
  final String label;

  /// For Play: whether its list plays, which shows moving bars in place of
  /// [icon] (PlayStateIcon); null for other buttons.
  final bool? playing;

  /// A mode that is on (Shuffle while its list plays): an accent fill.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final fill = selected ? colors.accentBg : null;
    final playing = this.playing;
    Widget glyph(double size) => playing == null
        ? Icon(icon, size: size)
        : PlayStateIcon(playing: playing, size: size);
    final button = compact
        ? IconButton(
            onPressed: onPressed,
            tooltip: label,
            color: Theme.of(context).colorScheme.primary,
            style: IconButton.styleFrom(backgroundColor: fill),
            icon: glyph(20),
          )
        : TextButton.icon(
            onPressed: onPressed,
            style: TextButton.styleFrom(backgroundColor: fill),
            icon: glyph(18),
            label: Text(label),
          );
    return playing == null ? button : CardHover(child: button);
  }
}

/// The grip at the start of a playlist row that moves it (plan 08 C5). A
/// press on it starts the drag at once; a click on it does not play the
/// song.
class _DragHandle extends StatelessWidget {
  const _DragHandle({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return ReorderableDragStartListener(
      index: index,
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: Semantics(
            label: 'Drag to move',
            child: SizedBox(
              width: 30,
              height: rowHeight,
              child: Icon(
                Icons.drag_indicator,
                size: 18,
                color: RowHoverScope.of(context) ? colors.dim : colors.dim2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A playlist row while it is dragged: lifted, on the list's background so
/// the rows under it do not show through.
class _DraggedRow extends StatelessWidget {
  const _DraggedRow({required this.animation, required this.child});

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) => Material(
        color: colors.raised,
        elevation: 6 * Curves.easeOut.transform(animation.value),
        shadowColor: colors.shadow,
        borderRadius: BorderRadius.circular(10),
        child: child,
      ),
      child: child,
    );
  }
}

class LeavingRow extends StatefulWidget {
  const LeavingRow({
    super.key,
    required this.leaving,
    required this.flashing,
    required this.child,
  });

  final bool leaving;
  final bool flashing;
  final Widget child;

  static const slide = Duration(milliseconds: 250);
  static const flash = Duration(milliseconds: 900);

  @override
  State<LeavingRow> createState() => _LeavingRowState();
}

class _LeavingRowState extends State<LeavingRow>
    with SingleTickerProviderStateMixin {
  /// Made only for a flash: most rows never flash.
  AnimationController? _flash;

  @override
  void initState() {
    super.initState();
    if (widget.flashing) _startFlash();
  }

  @override
  void didUpdateWidget(LeavingRow old) {
    super.didUpdateWidget(old);
    if (widget.flashing && !old.flashing) _startFlash();
  }

  void _startFlash() {
    (_flash ??= AnimationController(
      vsync: this,
      duration: LeavingRow.flash,
    )).forward(from: 0);
  }

  @override
  void dispose() {
    _flash?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = OwnColors.of(context).accent;
    final leaving = widget.leaving;
    final row = IgnorePointer(
      ignoring: leaving,
      child: AnimatedSlide(
        offset: leaving ? const Offset(0.4, 0) : Offset.zero,
        duration: LeavingRow.slide,
        curve: Curves.easeIn,
        child: AnimatedOpacity(
          opacity: leaving ? 0 : 1,
          duration: LeavingRow.slide,
          child: widget.child,
        ),
      ),
    );
    final flash = _flash;
    if (flash == null) return row;
    return AnimatedBuilder(
      animation: flash,
      builder: (context, child) => DecoratedBox(
        decoration: BoxDecoration(
          color: flash.isAnimating
              ? accent.withValues(
                  alpha: 0.28 * Curves.easeOut.transform(1 - flash.value),
                )
              : null,
          borderRadius: BorderRadius.circular(8),
        ),
        child: child,
      ),
      child: row,
    );
  }
}
