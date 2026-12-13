/// The phone's player (plan 14 C2, redrawn in plan 17 B5 and B10): a tonal
/// bar at the bottom with the song, Pause and Next, which opens into a
/// full-screen player with the cover, the seek bar, the buttons, and Up
/// next, Lyrics and Similar along its bottom.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../library/track.dart';
import '../playback/play_queue.dart';
import '../playback/playback_controller.dart';
import 'collections_controller.dart';
import 'cover_tile.dart';
import 'cover_viewer.dart';
import 'favorite_heart.dart';
import 'theme.dart';
import 'wavy_seek.dart';

/// The new phone layout's mini player (plan 17 B5, Design 2): a flush bar
/// in the surface container's tone at the bottom of the screen, the cover,
/// title and artist, a tonal rounded-square Pause and Next, and how far the
/// song is as a 2 dp line on its bottom edge. A tap or a swipe up opens the
/// full player. The gesture bar's room under it ([bottomInset]) takes its
/// tone; with no song loaded only that room is left.
class TonalMiniPlayer extends StatelessWidget {
  const TonalMiniPlayer({
    super.key,
    required this.playback,
    required this.onOpen,
    this.bottomInset = 0,
  });

  final PlaybackController playback;

  /// Opens the full player.
  final VoidCallback onOpen;

  /// The gesture bar's height under the bar.
  final double bottomInset;

  /// The bar's height without the gesture bar's room.
  static const height = 64.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = playback.player;
    return ListenableBuilder(
      listenable: playback,
      builder: (context, _) => StreamBuilder<Track?>(
        stream: player.currentStream,
        initialData: player.current,
        builder: (context, snapshot) {
          final track = snapshot.data ?? player.current;
          if (track == null) return SizedBox(height: bottomInset);
          return ColoredBox(
            color: scheme.surfaceContainer,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  // A swipe up opens the player, as in other music apps.
                  onVerticalDragEnd: (details) {
                    if ((details.primaryVelocity ?? 0) < -200) onOpen();
                  },
                  child: Material(
                    key: const ValueKey('mini-player'),
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: onOpen,
                      child: SizedBox(
                        height: height,
                        child: Stack(
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(
                                left: 16,
                                right: 4,
                              ),
                              child: Row(
                                children: [
                                  TrackTile(track: track, size: 44, radius: 8),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: _TonalTitleLines(
                                      track: track,
                                      scheme: scheme,
                                    ),
                                  ),
                                  ValueListenableBuilder(
                                    valueListenable: player.playing,
                                    builder: (context, playing, _) =>
                                        IconButton.filledTonal(
                                          key: const ValueKey(
                                            'mini-play-pause',
                                          ),
                                          tooltip: playing ? 'Pause' : 'Play',
                                          onPressed: playback.playOrPause,
                                          style: IconButton.styleFrom(
                                            backgroundColor:
                                                scheme.primaryContainer,
                                            foregroundColor:
                                                scheme.onPrimaryContainer,
                                            fixedSize: const Size(40, 40),
                                            minimumSize: const Size(40, 40),
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                          ),
                                          icon: Icon(
                                            playing
                                                ? Icons.pause_rounded
                                                : Icons.play_arrow_rounded,
                                            size: 24,
                                          ),
                                        ),
                                  ),
                                  IconButton(
                                    key: const ValueKey('mini-next'),
                                    tooltip: 'Next',
                                    onPressed: playback.next,
                                    color: scheme.onSurface,
                                    icon: const Icon(
                                      Icons.skip_next_rounded,
                                      size: 26,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: _Progress(
                                playback: playback,
                                track: scheme.outlineVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: bottomInset),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Title and artist in the tonal mini player's type roles: Title Small
/// 14/20 and 13/18 in the variant tone.
class _TonalTitleLines extends StatelessWidget {
  const _TonalTitleLines({required this.track, required this.scheme});

  final Track track;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        track.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          height: 20 / 14,
          fontWeight: FontWeight.w500,
          color: scheme.onSurface,
        ),
      ),
      if (track.artist.isNotEmpty)
        Text(
          track.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            color: scheme.onSurfaceVariant,
          ),
        ),
    ],
  );
}

/// How far the song is, as a thin line along the top of the bar.
class _Progress extends StatelessWidget {
  const _Progress({required this.playback, this.track});

  final PlaybackController playback;

  /// The line's unplayed part; none when null.
  final Color? track;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final player = playback.player;
    return StreamBuilder<Duration>(
      stream: player.isReady ? player.positions : null,
      builder: (context, _) {
        final total = player.duration.inMilliseconds;
        final share = total <= 0
            ? 0.0
            : (player.position.inMilliseconds / total).clamp(0.0, 1.0);
        return Container(
          height: 2,
          color: track,
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: share,
              child: ColoredBox(color: colors.accent),
            ),
          ),
        );
      },
    );
  }
}

/// The new phone layout's full player (plan 17 B10, Design 2): "Now playing"
/// and the list it plays from at the top, a large cover with 28 dp corners,
/// the title on the left with the heart, the wavy seek bar, tonal Repeat,
/// Previous, a large Pause, Next and Shuffle, and a panel along the bottom
/// with Up next, Lyrics and Similar (swiping it up opens Up next).
class TonalFullPlayer extends StatelessWidget {
  const TonalFullPlayer({
    super.key,
    required this.playback,
    required this.collections,
    required this.onClose,
    required this.onUpNext,
    this.onLyrics,
    this.similarOf,
    this.onOpenFrom,
  });

  final PlaybackController playback;
  final CollectionsController? collections;
  final VoidCallback onClose;
  final VoidCallback onUpNext;
  final VoidCallback? onLyrics;
  final VoidCallback? Function(Track track)? similarOf;
  final VoidCallback? onOpenFrom;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final player = playback.player;
    return Material(
      key: const ValueKey('full-player'),
      color: scheme.surface,
      child: ListenableBuilder(
        listenable: Listenable.merge([playback, ?collections]),
        builder: (context, _) => StreamBuilder<Track?>(
          stream: player.currentStream,
          initialData: player.current,
          builder: (context, snapshot) {
            final track = snapshot.data ?? player.current;
            return LayoutBuilder(
              builder: (context, box) => box.maxWidth > box.maxHeight
                  ? _landscape(context, track, box)
                  : _portrait(context, track),
            );
          },
        ),
      ),
    );
  }

  Widget _portrait(BuildContext context, Track? track) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SafeArea(bottom: false, child: _header(context)),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: LayoutBuilder(
              builder: (context, area) {
                // The cover takes the room the rest leaves, never wider
                // than the screen's margins.
                const below = 24 + 56 + 16 + 52 + 28 + 72 + 16;
                final side = math.min(
                  area.maxWidth,
                  math.max(0.0, area.maxHeight - below),
                );
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const SizedBox(height: 8),
                    Center(child: _cover(track, side)),
                    const Spacer(),
                    if (track != null) _songLine(context, track),
                    const SizedBox(height: 16),
                    KeyedSubtree(
                      key: const ValueKey('full-seek'),
                      child: WavySeekBar(playback: playback),
                    ),
                    const SizedBox(height: 28),
                    _transport(context, large: true),
                    const Spacer(),
                  ],
                );
              },
            ),
          ),
        ),
        _panel(context, track, bottom: bottom),
      ],
    );
  }

  Widget _landscape(BuildContext context, Track? track, BoxConstraints box) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 24, 4),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: _cover(track, (box.maxHeight - 48).clamp(0, 360)),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _header(context),
                  if (track != null) _songLine(context, track),
                  KeyedSubtree(
                    key: const ValueKey('full-seek'),
                    child: WavySeekBar(playback: playback),
                  ),
                  _transport(context, large: false),
                  _panelButtons(track),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The close arrow, and "Now playing" over the name of the list the song
  /// plays from (a tap opens it).
  Widget _header(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final from = playback.queue.from;
    return SizedBox(
      height: 64,
      child: Row(
        children: [
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('full-player-close'),
            tooltip: 'Close the player',
            onPressed: onClose,
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
          ),
          Expanded(
            child: InkWell(
              key: const ValueKey('full-from'),
              onTap: from == null ? null : onOpenFrom,
              borderRadius: BorderRadius.circular(8),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'Now playing',
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (from != null)
                    Text(
                      from.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                ],
              ),
            ),
          ),
          // Balances the arrow, so the heading stays in the middle.
          const SizedBox(width: 52),
        ],
      ),
    );
  }

  Widget _cover(Track? track, double side) => SizedBox(
    key: const ValueKey('full-cover'),
    width: side,
    height: side,
    child: track == null
        ? null
        : OpensCover(
            track: track,
            child: TrackTile(
              track: track,
              size: side,
              radius: 28,
              biggest: true,
            ),
          ),
  );

  /// The title and artist on the left, the heart for a song of the library
  /// on the right.
  Widget _songLine(BuildContext context, Track track) {
    final scheme = Theme.of(context).colorScheme;
    final collections = this.collections;
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  key: const ValueKey('full-title'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 22,
                    height: 28 / 22,
                    fontWeight: FontWeight.w500,
                    color: scheme.onSurface,
                  ),
                ),
                if (track.artist.isNotEmpty)
                  Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      height: 24 / 16,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          if (collections != null && track.inLibrary)
            FavoriteHeart(
              key: const ValueKey('full-heart'),
              favorite: collections.isFavorite(track.id),
              onPressed: () => collections.toggleFavorite(track),
            ),
        ],
      ),
    );
  }

  /// Repeat, Previous, Pause, Next and Shuffle in Design 2's order: the
  /// toggles as round outlined buttons (filled while on), Previous and Next
  /// as tonal rounded squares, Pause as the large primary one.
  Widget _transport(BuildContext context, {required bool large}) {
    final scheme = Theme.of(context).colorScheme;
    final player = playback.player;
    final hasSong = player.current != null;
    final step = large ? 56.0 : 48.0;
    Widget toggle({
      required Key key,
      required String tooltip,
      required bool on,
      required VoidCallback onPressed,
      required IconData icon,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      isSelected: on,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        fixedSize: const Size.square(48),
        backgroundColor: on ? scheme.secondaryContainer : null,
        foregroundColor: on
            ? scheme.onSecondaryContainer
            : scheme.onSurfaceVariant,
        side: on ? null : BorderSide(color: scheme.outline),
      ),
      icon: Icon(icon, size: 24),
    );
    Widget skip({
      required Key key,
      required String tooltip,
      required VoidCallback? onPressed,
      required IconData icon,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        fixedSize: Size.square(step),
        backgroundColor: scheme.secondaryContainer,
        foregroundColor: scheme.onSecondaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      icon: Icon(icon, size: 28),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        toggle(
          key: const ValueKey('full-repeat'),
          tooltip: switch (playback.repeat) {
            Repeat.off => 'Repeat: off',
            Repeat.list => 'Repeat: list',
            Repeat.one => 'Repeat: this song',
          },
          on: playback.repeat != Repeat.off,
          onPressed: playback.cycleRepeat,
          icon: playback.repeat == Repeat.one ? Icons.repeat_one : Icons.repeat,
        ),
        skip(
          key: const ValueKey('full-previous'),
          tooltip: 'Previous',
          onPressed: hasSong ? playback.previous : null,
          icon: Icons.skip_previous_rounded,
        ),
        ValueListenableBuilder(
          valueListenable: player.playing,
          builder: (context, playing, _) => IconButton(
            key: const ValueKey('full-play-pause'),
            tooltip: playing ? 'Pause' : 'Play',
            onPressed: hasSong ? playback.playOrPause : null,
            style: IconButton.styleFrom(
              fixedSize: large ? const Size(96, 72) : const Size(72, 56),
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(large ? 24 : 20),
              ),
            ),
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: large ? 36 : 30,
            ),
          ),
        ),
        skip(
          key: const ValueKey('full-next'),
          tooltip: 'Next',
          onPressed: hasSong ? playback.next : null,
          icon: Icons.skip_next_rounded,
        ),
        toggle(
          key: const ValueKey('full-shuffle'),
          tooltip: playback.shuffle ? 'Shuffle: on' : 'Shuffle: off',
          on: playback.shuffle,
          onPressed: playback.toggleShuffle,
          icon: Icons.shuffle,
        ),
      ],
    );
  }

  /// The panel along the bottom: a handle, then Up next, Lyrics and
  /// Similar. Swiping it up opens Up next, as pulling a sheet up would.
  Widget _panel(BuildContext context, Track? track, {required double bottom}) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      key: const ValueKey('full-panel'),
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) < -200) onUpNext();
      },
      child: Material(
        color: scheme.surfaceContainer,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(8, 8, 8, 8 + bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 32,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 4),
              _panelButtons(track),
            ],
          ),
        ),
      ),
    );
  }

  /// Up next, Lyrics and Similar, each a third of the row.
  Widget _panelButtons(Track? track) {
    Widget button(String key, String label, IconData icon, VoidCallback? on) =>
        Expanded(
          child: KeyedSubtree(
            key: ValueKey(key),
            child: Builder(
              builder: (context) {
                final scheme = Theme.of(context).colorScheme;
                return TextButton.icon(
                  onPressed: on,
                  style: TextButton.styleFrom(
                    foregroundColor: scheme.onSurface,
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  icon: Icon(icon, size: 20),
                  label: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                );
              },
            ),
          ),
        );
    return Row(
      children: [
        button('full-up-next', 'Up next', Icons.queue_music_rounded, onUpNext),
        button(
          'full-lyrics',
          'Lyrics',
          Icons.lyrics_outlined,
          track == null ? null : onLyrics,
        ),
        button(
          'full-similar',
          'Similar',
          Icons.auto_awesome_outlined,
          track == null ? null : similarOf?.call(track),
        ),
      ],
    );
  }
}
