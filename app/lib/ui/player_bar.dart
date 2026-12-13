import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../library/track.dart';
import '../playback/play_queue.dart';
import '../playback/playback_controller.dart';
import '../storage/audio_storage.dart';
import 'album_link.dart';
import 'collections_controller.dart';
import 'favorite_heart.dart';
import 'cover_tile.dart';
import 'cover_viewer.dart';
import 'filling_icon.dart';
import 'fit_text.dart';
import 'sources_scope.dart';
import '../library/clock_text.dart';
import 'theme.dart';
import 'version_marks.dart';
import 'wavy_seek.dart' show WavySliderTrackShape;

/// Width of the side panel.
const sidePanelWidth = 380.0;

/// The player in the side panel (B2 "Now playing"): tile, song, source and
/// storage, Stack menu and Download, seek bar, transport, volume, Up next.
class NowPlayingPanel extends StatelessWidget {
  const NowPlayingPanel({
    super.key,
    required this.playback,
    required this.collections,
    required this.thumbnails,
    required this.onDockBottom,
    required this.onGoToSong,
    this.onOpenAlbum,
    this.onOpenVersions,
    this.addButton,
    this.songButtons,
    this.onOpenFrom,
    this.lyricsButton,
  });

  final PlaybackController playback;
  final CollectionsController? collections;
  final bool thumbnails;
  final VoidCallback onDockBottom;

  /// Opens and closes the Lyrics place (plan 10), after Download.
  final Widget? lyricsButton;

  /// A click on the title: shows the song in its list.
  final VoidCallback onGoToSong;

  /// A click on the album name: opens the song's album.
  final void Function(Track track)? onOpenAlbum;

  /// The versions button and the version tag: open the song's versions.
  final OpenVersions? onOpenVersions;

  /// The + of a song found on VK that plays (plan 06, C3), at the right end
  /// of the button row; null for any other song.
  final Widget? Function(Track track)? addButton;

  /// Similar songs, or the thumb-down of a song VK recommended (plan 07),
  /// first on the button row; null when neither applies.
  final Widget? Function(Track track)? songButtons;

  /// A click on the "Playing from" heading: opens that list.
  final VoidCallback? onOpenFrom;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final player = playback.player;
    return Container(
      width: sidePanelWidth,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(left: BorderSide(color: colors.line)),
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([
          playback,
          ?player.storage,
          ?player.versions,
          ?collections,
        ]),
        builder: (context, _) => StreamBuilder<Track?>(
          stream: player.currentStream,
          initialData: player.current,
          builder: (context, snapshot) {
            final track = snapshot.data;
            return LayoutBuilder(
              builder: (context, constraints) => ListView(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 18),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: switch ((track, playback.queue.from)) {
                          (_?, final from?) => _PlayingFrom(
                            from: from,
                            onOpen: onOpenFrom,
                          ),
                          _ => const SectionLabel('Now playing'),
                        },
                      ),
                      IconButton(
                        key: const ValueKey('dock-bottom'),
                        tooltip: 'Move the player to the bottom',
                        onPressed: onDockBottom,
                        icon: const Icon(Icons.call_to_action_outlined),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (track == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 40),
                      child: Text(
                        'Click a song to play it',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: colors.dim),
                      ),
                    )
                  else ...[
                    if (thumbnails)
                      Center(
                        child: OpensCover(
                          track: track,
                          child: TrackTile(
                            track: track,
                            size: _tileSize(constraints.maxHeight),
                            radius: 16,
                          ),
                        ),
                      ),
                    const SizedBox(height: 18),
                    // The title and artist take the full width; the buttons
                    // go on their own row under them (user, 2026-11-17:
                    // beside the title they squeezed a long one to three
                    // lines).
                    SongTitle(
                      track: track,
                      large: true,
                      storage: player.storage,
                      mark: VersionTag(
                        playback: playback,
                        track: track,
                        onOpen: onOpenVersions,
                      ),
                      onGoToSong: onGoToSong,
                      onOpenAlbum: onOpenAlbum == null
                          ? null
                          : () => onOpenAlbum!(track),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      key: const ValueKey('player-buttons'),
                      children: [
                        ?songButtons?.call(track),
                        // A song of an album that the library lacks has no
                        // row for a Stack or a download to point at.
                        if (collections != null && track.inLibrary) ...[
                          FavoriteHeart(
                            key: const ValueKey('player-heart'),
                            favorite: collections!.isFavorite(track.id),
                            onPressed: () => collections!.toggleFavorite(track),
                          ),
                          StackMenuButton(
                            track: track,
                            collections: collections!,
                          ),
                        ],
                        VersionsButton(
                          playback: playback,
                          track: track,
                          onOpen: onOpenVersions,
                        ),
                        if (player.storage != null && track.inLibrary)
                          DownloadButton(playback: playback, track: track),
                        ?lyricsButton,
                        const Spacer(),
                        ?addButton?.call(track),
                      ],
                    ),
                    const SizedBox(height: 14),
                    SeekRow(playback: playback, layout: SeekLayout.panel),
                    const SizedBox(height: 10),
                    TransportRow(playback: playback, large: true),
                    const SizedBox(height: 12),
                    VolumeRow(playback: playback, showValue: true),
                    const SizedBox(height: 14),
                    Divider(height: 1, color: colors.line),
                    const SizedBox(height: 14),
                    _UpNext(playback: playback, thumbnails: thumbnails),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// The cover's size: smaller in a short panel, so the seek bar, the
  /// buttons and the volume stay in sight under the button row.
  static double _tileSize(double panelHeight) =>
      panelHeight < _shortPanelHeight ? 168 : 220;

  /// Shorter than this, the panel's cover is the smaller size.
  static const _shortPanelHeight = 720.0;
}

/// The panel's heading while a list plays: "PLAYING FROM" and the list's name (user,
/// 2026-11-18: "not very clear which playlist is playing now"), as Spotify's
/// "Playing from playlist". A click opens the list with the song outlined.
class _PlayingFrom extends StatelessWidget {
  const _PlayingFrom({required this.from, required this.onOpen});

  final PlayedFrom from;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final text = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: 'PLAYING FROM  ',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 1,
              color: colors.dim,
            ),
          ),
          TextSpan(text: from.label),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: colors.text,
      ),
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: MouseRegion(
        cursor: onOpen == null ? MouseCursor.defer : SystemMouseCursors.click,
        child: GestureDetector(
          key: const ValueKey('player-from'),
          onTap: onOpen,
          child: Tooltip(message: 'Show the list it plays from', child: text),
        ),
      ),
    );
  }
}

/// The player as a bar at the bottom (B2 dock): song on the left,
/// transport and seek bar in the middle, Stack menu, Download and volume on
/// the right. [canDockSide] is false when the window is too narrow for the
/// side panel.
class DockBar extends StatelessWidget {
  const DockBar({
    super.key,
    required this.playback,
    required this.collections,
    required this.thumbnails,
    required this.canDockSide,
    required this.onDockSide,
    required this.onGoToSong,
    required this.compact,
    this.onOpenAlbum,
    this.onOpenVersions,
    this.addButton,
    this.lyricsButton,
    this.moreItems,
  });

  final PlaybackController playback;
  final CollectionsController? collections;
  final bool thumbnails;
  final bool canDockSide;

  /// Opens and closes the Lyrics place (plan 10), after Download.
  final Widget? lyricsButton;
  final VoidCallback onDockSide;

  /// A click on the title: shows the song in its list.
  final VoidCallback onGoToSong;

  /// A click on the album name: opens the song's album.
  final void Function(Track track)? onOpenAlbum;

  /// The versions button and the version tag: open the song's versions.
  final OpenVersions? onOpenVersions;

  /// The + of a song found on VK that plays (plan 06, C3), in the heart's
  /// place; null for any other song.
  final Widget? Function(Track track)? addButton;

  /// Very narrow window: the right column (volume and menus) is left out.
  final bool compact;

  /// The song's buttons as menu entries (thumb-down, +, and with [lyrics]
  /// the mic), for a song part too short to show them beside the title
  /// (B25: the smallest window left a VK Mix song's title 16 px, a 760 px
  /// one a letter); without [lyrics] null or empty when the song has no
  /// buttons beside the heart, so nothing needs to give way.
  final List<BarMenuItem>? Function(Track track, {required bool lyrics})?
  moreItems;

  /// A title one can read: about 8 letters.
  static const _titleWanted = 112.0;

  /// A thumb-down and + (40 + 48) beside a title one can read.
  static const _songButtonsWanted = 88 + _titleWanted;

  /// Whether the 52 px cover (and its 12 px gap) fits in a left part of
  /// [width] beside [trailing] 48 px buttons (Up Next, the mic), while the
  /// title row keeps room for its 48 px heart and some title.
  static bool _coverFits(double width, {required int trailing}) =>
      width - 64 - trailing * 48 >= 48 + 40;

  /// The transport row's width: five buttons, each with a 48 px tap area.
  static const _transportWidth = 240.0;

  /// The bar's side padding and the gap between its parts; a narrow bar
  /// keeps less of both.
  double get _gap => compact ? 12 : 20;

  /// What a narrow bar's song part is given before the controls keep
  /// their 3 / 5: Up Next, the mic, a thumb-down and + (40 + 48) and some
  /// title.
  static const _songPartWanted = 48 + 48 + 88 + 40.0;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final player = playback.player;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.line)),
      ),
      padding: EdgeInsets.symmetric(horizontal: _gap, vertical: 8),
      child: ListenableBuilder(
        listenable: Listenable.merge([
          playback,
          ?player.storage,
          ?player.versions,
          ?collections,
        ]),
        builder: (context, _) => StreamBuilder<Track?>(
          stream: player.currentStream,
          initialData: player.current,
          builder: (context, snapshot) {
            final track = snapshot.data;
            return LayoutBuilder(
              builder: (context, bar) {
                // A narrow bar parts its room 2 : 3 between the song and
                // the controls, but a short song part takes what the
                // controls do not need (B24: at the smallest window a
                // VK Mix song's thumb-down and + did not fit beside Up Next
                // and the mic).
                final room = bar.maxWidth - _gap;
                final controls = compact
                    ? math.max(
                        _transportWidth,
                        math.min(room * 3 / 5, room - _songPartWanted),
                      )
                    : null;
                return Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: track == null
                          ? Text(
                              'Click a song to play it',
                              style: TextStyle(color: colors.dim),
                            )
                          : LayoutBuilder(
                              builder: (context, box) {
                                // Short of room, the song's buttons and the
                                // mic go into one More menu (B25). A narrow
                                // bar also has Up Next and the mic here; a
                                // wide one the small cover.
                                final songButtons =
                                    moreItems
                                        ?.call(track, lyrics: false)
                                        ?.isNotEmpty ??
                                    false;
                                final heart =
                                    collections != null && track.inLibrary;
                                // A narrow bar's buttons after the heart:
                                // Up Next and the mic.
                                final ends =
                                    48.0 + (lyricsButton != null ? 48 : 0);
                                // A narrow bar folds Up Next and the mic too
                                // when the title would be left too little
                                // (B26: a library song's title kept about 60
                                // px beside its heart, Up Next and the mic).
                                // Folding Up Next alone would gain nothing:
                                // More is as wide.
                                final folded = compact
                                    ? (songButtons || lyricsButton != null) &&
                                          box.maxWidth <
                                              ends +
                                                  (songButtons ? 88 : 0) +
                                                  (heart ? 48 : 0) +
                                                  _titleWanted
                                    : songButtons &&
                                          box.maxWidth <
                                              (thumbnails ? 64.0 : 0.0) +
                                                  _songButtonsWanted;
                                // The small cover goes first when the title
                                // row would be squeezed under the heart (the
                                // smallest window with Up Next and the mic:
                                // B24, acceptance-36g); a narrow bar keeps
                                // the room More won for the title (B26).
                                final cover =
                                    thumbnails &&
                                    (compact
                                        ? box.maxWidth -
                                                  64 -
                                                  (folded ? 48 : ends) -
                                                  (heart ? 48 : 0) -
                                                  (songButtons && !folded
                                                      ? 88
                                                      : 0) >=
                                              _titleWanted
                                        : _coverFits(
                                            box.maxWidth,
                                            trailing: folded ? 1 : 0,
                                          ));
                                return Row(
                                  children: [
                                    if (cover) ...[
                                      OpensCover(
                                        track: track,
                                        child: TrackTile(
                                          track: track,
                                          size: 52,
                                          radius: 8,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                    ],
                                    // The heart follows the title, as in Spotify;
                                    // Up Next keeps its place at the end.
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: SongTitle(
                                                track: track,
                                                mark: VersionTag(
                                                  playback: playback,
                                                  track: track,
                                                  onOpen: onOpenVersions,
                                                ),
                                                onGoToSong: onGoToSong,
                                                onOpenAlbum: onOpenAlbum == null
                                                    ? null
                                                    : () => onOpenAlbum!(track),
                                              ),
                                            ),
                                            if (!folded)
                                              ?addButton?.call(track),
                                            if (collections != null &&
                                                track.inLibrary)
                                              FavoriteHeart(
                                                key: const ValueKey(
                                                  'player-heart',
                                                ),
                                                favorite: collections!
                                                    .isFavorite(track.id),
                                                onPressed: () => collections!
                                                    .toggleFavorite(track),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    // Without the right-hand group (a narrow
                                    // bar) Up Next and the mic follow the heart.
                                    if (compact && folded)
                                      _BarMoreButton(
                                        items: () => [
                                          upNextMenuItem(
                                            context,
                                            playback: playback,
                                            thumbnails: thumbnails,
                                          ),
                                          ...?moreItems?.call(
                                            track,
                                            lyrics: true,
                                          ),
                                        ],
                                      )
                                    else if (compact) ...[
                                      UpNextButton(
                                        playback: playback,
                                        thumbnails: thumbnails,
                                      ),
                                      ?lyricsButton,
                                    ] else if (folded)
                                      _BarMoreButton(
                                        items: () =>
                                            moreItems?.call(
                                              track,
                                              lyrics: false,
                                            ) ??
                                            const [],
                                      ),
                                  ],
                                );
                              },
                            ),
                    ),
                    SizedBox(width: _gap),
                    if (controls != null)
                      SizedBox(
                        width: controls,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TransportRow(playback: playback, large: false),
                            SeekRow(
                              playback: playback,
                              layout: SeekLayout.dock,
                            ),
                          ],
                        ),
                      )
                    else
                      Expanded(
                        flex: 3,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TransportRow(playback: playback, large: false),
                            SeekRow(
                              playback: playback,
                              layout: SeekLayout.dock,
                            ),
                          ],
                        ),
                      ),
                    if (!compact) ...[
                      const SizedBox(width: 20),
                      Expanded(
                        flex: 2,
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final inLibrary = track != null && track.inLibrary;
                            final upNext = track != null;
                            final stack = inLibrary && collections != null;
                            final versions = track != null;
                            final download =
                                inLibrary && player.storage != null;
                            // Buttons are 48 px; the volume keeps its icon and
                            // a slider of about 40 px (a 7 px one was missed by
                            // clicks: acceptance-36a). Short of room, the Stack
                            // menu and then Versions are left out first: a
                            // song's row menu has both (plan 10 added the mic
                            // here).
                            final fixed = [
                              upNext,
                              download,
                              lyricsButton != null,
                              canDockSide,
                            ].where((shown) => shown).length;
                            final room =
                                ((box.maxWidth - 88) / 48).floor() - fixed;
                            final showVersions = versions && room >= 1;
                            final showStack =
                                stack && room >= (showVersions ? 2 : 1);
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                // Up Next leads the right-hand buttons, as the
                                // queue button does in Spotify.
                                if (upNext)
                                  UpNextButton(
                                    playback: playback,
                                    thumbnails: thumbnails,
                                  ),
                                // A song of an album that the library lacks has
                                // no row for a Stack or a download to point at.
                                if (showStack)
                                  StackMenuButton(
                                    track: track,
                                    collections: collections!,
                                  ),
                                if (showVersions)
                                  VersionsButton(
                                    playback: playback,
                                    track: track,
                                    onOpen: onOpenVersions,
                                  ),
                                if (download)
                                  DownloadButton(
                                    playback: playback,
                                    track: track,
                                  ),
                                ?lyricsButton,
                                Flexible(
                                  child: SizedBox(
                                    width: 150,
                                    child: VolumeRow(
                                      playback: playback,
                                      showValue: false,
                                    ),
                                  ),
                                ),
                                if (canDockSide)
                                  IconButton(
                                    key: const ValueKey('dock-side'),
                                    tooltip:
                                        'Move the player to the side panel',
                                    onPressed: onDockSide,
                                    icon: const Icon(
                                      Icons.view_sidebar_outlined,
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

/// Small capitals heading, as the design's section labels.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 1,
      color: OwnColors.of(context).dim,
    ),
  );
}

/// Title, artist and, in the panel, where the song comes from (source dot,
/// source name and how it is stored).
class SongTitle extends StatelessWidget {
  const SongTitle({
    super.key,
    required this.track,
    this.large = false,
    this.storage,
    this.onGoToSong,
    this.onOpenAlbum,
    this.mark,
  });

  final Track track;
  final bool large;
  final AudioStorage? storage;

  /// The mark of a song whose VK file was swapped (Stage K), after the
  /// title; it shows nothing for other songs.
  final Widget? mark;

  /// What a click on the title does.
  final VoidCallback? onGoToSong;

  /// What a click on the album name does.
  final VoidCallback? onOpenAlbum;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    // [whole]: the full text on one line, for a line that scrolls.
    Text titleText({bool whole = false}) => Text(
      track.title,
      maxLines: large ? 3 : 1,
      softWrap: !whole,
      overflow: whole ? TextOverflow.visible : TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: large ? 23 : 15,
        fontWeight: large ? FontWeight.w700 : FontWeight.w500,
        height: 1.2,
      ),
    );
    // In the bottom bar a cut line scrolls while the mouse is over it.
    final Widget title = large
        ? titleText()
        : HoverMarquee(builder: (_, whole) => titleText(whole: whole));
    Widget artistLine({bool whole = false}) => ArtistAlbumLine(
      key: const ValueKey('player-artist'),
      artist: track.source == TrackSource.generated
          ? '${track.artist}  (test filler: plays a sample song)'
          : track.artist,
      album: track.album ?? '',
      style: TextStyle(
        fontSize: large ? 15 : 13,
        color: large ? colors.text : colors.dim,
      ),
      albumStyle: TextStyle(fontSize: large ? 15 : 13, color: colors.dim),
      onOpenAlbum: onOpenAlbum,
      whole: whole,
      track: track,
    );
    final stored =
        storage?.stateOf(track) ??
        (path: track.localPath, pinned: track.pinned);
    final state = stored.pinned
        ? 'downloaded'
        : stored.path != null
        ? 'cached'
        : track.isGone
        ? 'gone from VK'
        : track.inLibrary
        ? 'streams'
        : 'streams, not in your library';
    final column = Column(
      crossAxisAlignment: large
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: onGoToSong == null
                  ? title
                  : MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        key: const ValueKey('go-to-song'),
                        onTap: onGoToSong,
                        child: Tooltip(
                          message: 'Show this song in its list (Ctrl+L)',
                          child: title,
                        ),
                      ),
                    ),
            ),
            if (mark case final mark?) ...[const SizedBox(width: 8), mark],
          ],
        ),
        const SizedBox(height: 4),
        // The album shares the artist's line: the panel must not grow, or
        // the smallest window loses its controls.
        if (large)
          artistLine()
        else
          // The bottom bar's block takes the title's width; a longer artist
          // line is cut there, but may always use 160 px.
          CapIntrinsicWidth(
            cap: _artistMinWidth,
            child: HoverMarquee(
              builder: (_, whole) => artistLine(whole: whole),
            ),
          ),
        if (large) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              for (final color in sourceColors(context, track))
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(right: 4),
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  '${sourceNames(context, track)} - $state',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: colors.dim),
                ),
              ),
            ],
          ),
        ],
      ],
    );
    if (large) return column;
    // The bottom bar (user, 2026-11-08): the block is as wide as the title,
    // between 160 and 280 px, so the heart after it stays by the title.
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: _blockMaxWidth),
      child: IntrinsicWidth(child: column),
    );
  }

  /// The bottom bar's artist line may always use this much, even after a
  /// one-letter title.
  static const _artistMinWidth = 160.0;

  /// The bottom bar's song text never takes more than this.
  static const _blockMaxWidth = 280.0;
}

/// One entry of the narrow bar's More menu (B25).
class BarMenuItem {
  const BarMenuItem({required this.label, required this.icon, this.onSelected});

  final String label;
  final IconData icon;

  /// Null shows the entry dimmed (a song being added, or added).
  final VoidCallback? onSelected;
}

/// The narrow bar's More button: the song's buttons that did not fit.
class _BarMoreButton extends StatelessWidget {
  const _BarMoreButton({required this.items});

  /// Asked when the menu opens, so it shows the current state (the mic's
  /// Lyrics or Close lyrics, a + that was clicked).
  final List<BarMenuItem> Function() items;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<BarMenuItem>(
      key: const ValueKey('player-more'),
      tooltip: 'More',
      icon: const Icon(Icons.more_horiz),
      // The entry itself is the value: the bar may rebuild while the menu
      // is open.
      itemBuilder: (context) => [
        for (final item in items())
          PopupMenuItem<BarMenuItem>(
            value: item,
            enabled: item.onSelected != null,
            child: Row(
              children: [
                Icon(item.icon, size: 20),
                const SizedBox(width: 12),
                Text(item.label),
              ],
            ),
          ),
      ],
      onSelected: (item) => item.onSelected?.call(),
    );
  }
}

/// Shuffle, previous, play or pause, next, repeat.
class TransportRow extends StatelessWidget {
  const TransportRow({super.key, required this.playback, required this.large});

  final PlaybackController playback;

  /// The side panel's big buttons, else the bar's compact ones.
  final bool large;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final player = playback.player;
    final hasSong = player.current != null;
    final repeatLabel = switch (playback.repeat) {
      Repeat.off => 'Repeat: off (Ctrl+R)',
      Repeat.list => 'Repeat: list (Ctrl+R)',
      Repeat.one => 'Repeat: this song (Ctrl+R)',
    };
    Widget toggle({
      required Key key,
      required String tooltip,
      required bool on,
      required VoidCallback onPressed,
      required Widget icon,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        backgroundColor: on ? colors.accentBg : null,
        foregroundColor: on ? colors.accent : colors.dim,
        fixedSize: const Size(44, 44),
      ),
      icon: icon,
    );
    return Row(
      mainAxisAlignment: large
          ? MainAxisAlignment.spaceBetween
          : MainAxisAlignment.center,
      children: [
        toggle(
          key: const ValueKey('shuffle'),
          tooltip: playback.shuffle
              ? 'Shuffle: on (Ctrl+S)'
              : 'Shuffle: off (Ctrl+S)',
          on: playback.shuffle,
          onPressed: playback.toggleShuffle,
          icon: const Icon(Icons.shuffle, size: 20),
        ),
        IconButton(
          key: const ValueKey('prev'),
          tooltip: 'Previous (Ctrl+Left). Restarts the song after 3 s',
          onPressed: hasSong ? playback.previous : null,
          style: IconButton.styleFrom(foregroundColor: colors.text),
          icon: Icon(Icons.skip_previous_rounded, size: large ? 30 : 24),
        ),
        ValueListenableBuilder(
          valueListenable: player.playing,
          builder: (context, playing, _) => IconButton(
            key: const ValueKey('play-pause'),
            tooltip: playing ? 'Pause (Space)' : 'Play (Space)',
            onPressed: hasSong ? playback.playOrPause : null,
            style: IconButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.onAccent,
              disabledBackgroundColor: colors.accent.withValues(alpha: 0.4),
              fixedSize: Size.square(large ? 64 : 48),
            ),
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: large ? 34 : 28,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('next'),
          tooltip: 'Next (Ctrl+Right)',
          onPressed: hasSong ? playback.next : null,
          style: IconButton.styleFrom(foregroundColor: colors.text),
          icon: Icon(Icons.skip_next_rounded, size: large ? 30 : 24),
        ),
        toggle(
          key: const ValueKey('repeat'),
          tooltip: repeatLabel,
          on: playback.repeat != Repeat.off,
          onPressed: playback.cycleRepeat,
          icon: Icon(
            playback.repeat == Repeat.one ? Icons.repeat_one : Icons.repeat,
            size: 20,
          ),
        ),
      ],
    );
  }
}

/// How the seek bar and its times are laid out.
enum SeekLayout {
  /// Bar on top, position left and total (or remaining) right below it.
  panel,

  /// Position, bar, total (or remaining) in one row.
  dock,
}

/// The seek bar with the position and the total or remaining time.
///
/// While the handle is dragged the bar follows the mouse, not the playing
/// position, and the song moves there when the mouse is released; a click
/// moves there at once. Clicking the time switches between total and
/// remaining. While the song plays, the played part is the phone's moving
/// wave (plan 17 D8); paused, dragged or with less motion asked for, it is
/// the plain bar.
class SeekRow extends StatefulWidget {
  const SeekRow({super.key, required this.playback, required this.layout});

  final PlaybackController playback;
  final SeekLayout layout;

  @override
  State<SeekRow> createState() => _SeekRowState();
}

class _SeekRowState extends State<SeekRow> with SingleTickerProviderStateMixin {
  /// Where the handle is while dragging, in seconds; null when not dragging.
  double? _dragSeconds;

  /// Moves the wave along: one wave length every 1.6 s, as on the phone.
  late final AnimationController _wave = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  /// Runs the wave only while it is shown.
  void _setWave(bool moving) {
    if (moving && !_wave.isAnimating) {
      _wave.repeat();
    } else if (!moving && _wave.isAnimating) {
      _wave.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final playback = widget.playback;
    final player = playback.player;
    final colors = OwnColors.of(context);
    final style = TextStyle(
      fontSize: 13,
      color: colors.dim,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final storage = player.storage;
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return ListenableBuilder(
      // A paused song keeps saving, so the band moves without positions.
      listenable: Listenable.merge([?storage?.progress, player.playing]),
      builder: (context, _) => StreamBuilder<Duration>(
        stream: player.isReady ? player.positions : null,
        builder: (context, _) {
          final hasSong = player.current != null;
          final total = hasSong ? player.duration : Duration.zero;
          final totalSeconds = total.inMilliseconds / 1000;
          final wavy =
              hasSong &&
              totalSeconds > 0 &&
              player.playing.value &&
              !still &&
              _dragSeconds == null;
          // After the frame: starting a ticker is no work for a build.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _setWave(wavy);
          });
          final playingSeconds = hasSong
              ? (player.position.inMilliseconds / 1000).clamp(0.0, totalSeconds)
              : 0.0;
          final shown = _dragSeconds ?? playingSeconds;
          final at = Duration(milliseconds: (shown * 1000).round());
          final end = playback.showRemaining
              ? '-${formatDuration(total - at)}'
              : formatDuration(total);
          final max = totalSeconds <= 0 ? 1.0 : totalSeconds;
          Widget slider = Slider(
            key: const ValueKey('seek'),
            value: shown,
            max: max,
            secondaryTrackValue: hasSong && storage != null
                ? storage.savedShare(player.current!) * max
                : null,
            label: formatDuration(at),
            onChangeStart: totalSeconds <= 0
                ? null
                : (value) => setState(() => _dragSeconds = value),
            onChanged: totalSeconds <= 0
                ? null
                : (value) => setState(() => _dragSeconds = value),
            onChangeEnd: (value) async {
              await playback.seek(
                Duration(milliseconds: (value * 1000).round()),
              );
              if (mounted) setState(() => _dragSeconds = null);
            },
          );
          // The same wrapping whether the wave shows or not, so the slider
          // keeps its state (a drag in progress) when the wave stops. Its own
          // layer: the wave repaints every frame, the bar around it not.
          final plain = slider;
          final theme = SliderTheme.of(context);
          slider = RepaintBoundary(
            child: AnimatedBuilder(
              animation: _wave,
              builder: (context, _) => SliderTheme(
                data: wavy
                    ? theme.copyWith(
                        trackShape: WavySliderTrackShape(phase: _wave.value),
                      )
                    : theme,
                child: plain,
              ),
            ),
          );
          final position = Text(formatDuration(at), style: style);
          final endButton = TextButton(
            key: const ValueKey('time'),
            onPressed: playback.toggleRemaining,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 24),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              foregroundColor: colors.dim,
            ),
            child: Text(end, style: style),
          );
          return switch (widget.layout) {
            SeekLayout.panel => Column(
              children: [
                SizedBox(height: 28, child: slider),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [position, endButton],
                  ),
                ),
              ],
            ),
            SeekLayout.dock => Row(
              children: [
                SizedBox(
                  width: 44,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: position,
                  ),
                ),
                Expanded(child: SizedBox(height: 28, child: slider)),
                SizedBox(width: 52, child: endButton),
              ],
            ),
          };
        },
      ),
    );
  }
}

/// Mute button and volume slider (with the number in the panel).
class VolumeRow extends StatelessWidget {
  const VolumeRow({super.key, required this.playback, required this.showValue});

  final PlaybackController playback;
  final bool showValue;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final shown = playback.mutedByUser ? 0.0 : playback.volume;
    return LayoutBuilder(
      // Too narrow for a slider one can hit: the mute button alone (Up and
      // Down still change the volume).
      builder: (context, box) => Row(
        children: [
          IconButton(
            key: const ValueKey('mute'),
            tooltip: playback.mutedByUser ? 'Unmute (Ctrl+M)' : 'Mute (Ctrl+M)',
            onPressed: playback.toggleMute,
            icon: Icon(
              shown == 0
                  ? Icons.volume_off_outlined
                  : shown < 50
                  ? Icons.volume_down_outlined
                  : Icons.volume_up_outlined,
            ),
          ),
          if (box.maxWidth >= 48 + 40 + (showValue ? 28 : 0))
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 4,
                  activeTrackColor: colors.dim,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                ),
                child: Slider(
                  key: const ValueKey('volume'),
                  value: shown,
                  max: 100,
                  label: 'Volume ${shown.round()}',
                  onChanged: playback.setVolume,
                  onChangeEnd: (_) => playback.saveVolume(),
                ),
              ),
            ),
          if (showValue)
            SizedBox(
              width: 28,
              child: Text(
                '${shown.round()}',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 13, color: colors.dim),
              ),
            ),
        ],
      ),
    );
  }
}

/// "Add to a Stack": puts the song on top of a Stack, or of a new one.
class StackMenuButton extends StatelessWidget {
  const StackMenuButton({
    super.key,
    required this.track,
    required this.collections,
  });

  final Track track;
  final CollectionsController collections;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      key: const ValueKey('stack-menu'),
      tooltip: 'Add to a Stack',
      icon: const Icon(Icons.playlist_add),
      itemBuilder: (context) => stackMenuItems(collections),
      onSelected: (choice) =>
          addToStackChoice(context, collections, track, choice),
    );
  }
}

/// Menu value meaning "New Stack..."; other values are Stack ids.
const newStackChoice = -1;

/// The items of an "Add to a Stack" menu: each Stack, then New Stack.
List<PopupMenuEntry<int>> stackMenuItems(CollectionsController collections) => [
  const PopupMenuItem<int>(
    enabled: false,
    height: 28,
    child: Text('Put on top of'),
  ),
  for (final stack in collections.stacks)
    PopupMenuItem<int>(
      key: ValueKey('stack-${stack.id}'),
      value: stack.id,
      child: Row(
        children: [
          Expanded(child: Text(stack.name, overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 12),
          Text('${stack.entryCount}'),
        ],
      ),
    ),
  const PopupMenuItem<int>(
    key: ValueKey('new-stack'),
    value: newStackChoice,
    child: Text('New Stack...'),
  ),
];

/// Carries out a choice of [stackMenuItems] for [track]: puts it on top of
/// the chosen Stack, or asks for a name and creates a new Stack with it.
Future<void> addToStackChoice(
  BuildContext context,
  CollectionsController collections,
  Track track,
  int choice,
) async {
  var stackId = choice;
  if (choice == newStackChoice) {
    final name = await askStackName(context);
    if (name == null) return;
    stackId = collections.createStack(name);
  }
  collections.addToStack(stackId, track);
  final name = collections.stacks.firstWhere((s) => s.id == stackId).name;
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('Put on top of $name')));
  }
}

/// Asks for a new Stack's name; null when cancelled or empty.
Future<String?> askStackName(BuildContext context) async {
  final name = await showDialog<String>(
    context: context,
    builder: (context) => const _StackNameDialog(),
  );
  final trimmed = name?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// The "New Stack" dialog; owns its text field's controller, so it lives
/// as long as the dialog (also while it animates away).
class _StackNameDialog extends StatefulWidget {
  const _StackNameDialog();

  @override
  State<_StackNameDialog> createState() => _StackNameDialogState();
}

class _StackNameDialogState extends State<_StackNameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New Stack'),
    content: TextField(
      key: const ValueKey('new-stack-name'),
      controller: _name,
      autofocus: true,
      decoration: const InputDecoration(hintText: 'Name'),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('new-stack-create'),
        onPressed: () => Navigator.pop(context, _name.text),
        child: const Text('Create'),
      ),
    ],
  );
}

/// Downloads the current song, or removes its download.
class DownloadButton extends StatelessWidget {
  const DownloadButton({
    super.key,
    required this.playback,
    required this.track,
  });

  final PlaybackController playback;
  final Track track;

  @override
  Widget build(BuildContext context) {
    final storage = playback.player.storage!;
    final colors = OwnColors.of(context);
    final downloading = storage.isDownloading(track);
    final downloaded = storage.stateOf(track).pinned;
    return IconButton(
      key: const ValueKey('download'),
      tooltip: downloading
          ? 'Downloading...'
          : downloaded
          ? 'Downloaded. Click to remove the download'
          : 'Download: keep this song on this computer',
      onPressed: downloading
          ? null
          : () async {
              if (downloaded) {
                playback.removeDownload(track);
                return;
              }
              final messenger = ScaffoldMessenger.of(context);
              final error = await playback.download(track);
              if (error != null) {
                messenger.showSnackBar(
                  SnackBar(content: Text('Download failed: $error')),
                );
              }
            },
      icon: downloading
          ? FillingIcon(
              storage: storage,
              track: track,
              icon: Icons.download_outlined,
              filled: Icons.download,
              size: 24,
              color: colors.accent,
            )
          : Icon(
              downloaded ? Icons.download_done : Icons.download_outlined,
              color: downloaded ? colors.accent : null,
            ),
    );
  }
}

/// The mic button: opens the Lyrics place, or closes it when it is open
/// (plan 10). Lit while the place is open.
class LyricsButton extends StatelessWidget {
  const LyricsButton({super.key, required this.open, required this.onPressed});

  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return IconButton(
      key: const ValueKey('lyrics'),
      tooltip: open ? 'Close lyrics' : 'Lyrics',
      onPressed: onPressed,
      style: open
          ? IconButton.styleFrom(backgroundColor: colors.accentBg)
          : null,
      icon: Icon(
        open ? Icons.mic : Icons.mic_none,
        color: open ? colors.accent : null,
      ),
    );
  }
}

/// Shows Up next as a dialog at the window's bottom (the bottom bar has no
/// room for the list).
void showUpNext(
  BuildContext context, {
  required PlaybackController playback,
  required bool thumbnails,
}) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    alignment: Alignment.bottomCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380, maxHeight: 460),
      child: ListenableBuilder(
        listenable: playback,
        builder: (context, _) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [_UpNext(playback: playback, thumbnails: thumbnails)],
        ),
      ),
    ),
  ),
);

/// Shows Up next as a sheet from the bottom of a phone's screen, over the
/// full player (plan 14 C2); Back closes it.
Future<void> showUpNextSheet(
  BuildContext context, {
  required PlaybackController playback,
  required bool thumbnails,
}) => showModalBottomSheet<void>(
  context: context,
  useSafeArea: true,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (context) => ListenableBuilder(
    listenable: playback,
    builder: (context, _) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      children: [_UpNext(playback: playback, thumbnails: thumbnails)],
    ),
  ),
);

/// Up next as the narrow bar's More entry (B26), with the queued count the
/// button's badge shows.
BarMenuItem upNextMenuItem(
  BuildContext context, {
  required PlaybackController playback,
  required bool thumbnails,
}) {
  final count = playback.queue.queued.length;
  return BarMenuItem(
    label: count > 0 ? 'Up next ($count)' : 'Up next',
    icon: Icons.queue_music,
    onSelected: () =>
        showUpNext(context, playback: playback, thumbnails: thumbnails),
  );
}

/// Opens Up next from the bottom bar, which has no room for the list; the
/// count says how many songs are queued.
class UpNextButton extends StatelessWidget {
  const UpNextButton({
    super.key,
    required this.playback,
    required this.thumbnails,
  });

  final PlaybackController playback;
  final bool thumbnails;

  @override
  Widget build(BuildContext context) {
    final count = playback.queue.queued.length;
    return IconButton(
      key: const ValueKey('up-next-open'),
      tooltip: 'Up next',
      onPressed: () =>
          showUpNext(context, playback: playback, thumbnails: thumbnails),
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text('$count'),
        child: const Icon(Icons.queue_music),
      ),
    );
  }
}

/// The songs that play next: first the queued ones, each removable, then
/// the list the current song was started from.
class _UpNext extends StatelessWidget {
  const _UpNext({required this.playback, required this.thumbnails});

  final PlaybackController playback;
  final bool thumbnails;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final queue = playback.queue;
    final queued = queue.queued;
    final upcoming = queue.upcoming(5);
    final note = TextStyle(fontSize: 14, color: colors.dim);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: SectionLabel('Up next'),
        ),
        for (final (i, track) in queued.indexed)
          _UpNextRow(
            key: ValueKey('queued-$i'),
            track: track,
            thumbnails: thumbnails,
            onTap: () => playback.playQueued(i),
            onRemove: () => playback.removeQueued(i),
            removeKey: ValueKey('queued-remove-$i'),
          ),
        if (queued.isNotEmpty) const SizedBox(height: 8),
        if (queue.shuffle)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              queued.isEmpty
                  ? 'Shuffle is on: the next song is picked at random from '
                        'the list you started.'
                  : 'Then shuffle picks at random from the list you started.',
              style: note,
            ),
          )
        else if (upcoming.isEmpty && queued.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              queue.repeat == Repeat.one
                  ? 'This song plays again.'
                  : 'Nothing after this song.',
              style: note,
            ),
          )
        else
          for (final (i, index) in upcoming.indexed)
            _UpNextRow(
              key: ValueKey('up-next-$i'),
              track: queue.context[index],
              thumbnails: thumbnails,
              onTap: () => playback.playFrom(queue.context, index),
            ),
      ],
    );
  }
}

class _UpNextRow extends StatelessWidget {
  const _UpNextRow({
    super.key,
    required this.track,
    required this.thumbnails,
    required this.onTap,
    this.onRemove,
    this.removeKey,
  });

  final Track track;
  final bool thumbnails;
  final VoidCallback onTap;

  /// Takes a queued song out of the queue; null for songs of the list.
  final VoidCallback? onRemove;
  final Key? removeKey;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            if (thumbnails) ...[
              TrackTile(track: track, size: 34, radius: 6),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: colors.dim),
                  ),
                ],
              ),
            ),
            Text(
              formatDuration(Duration(seconds: track.durationSec)),
              style: TextStyle(fontSize: 13, color: colors.dim2),
            ),
            if (onRemove != null)
              IconButton(
                key: removeKey,
                tooltip: 'Remove from queue',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: onRemove,
                icon: const Icon(Icons.close),
              ),
          ],
        ),
      ),
    );
  }
}

/// Formats a duration as m:ss, or h:mm:ss from one hour up.
String formatDuration(Duration duration) => clockText(duration.inSeconds);
