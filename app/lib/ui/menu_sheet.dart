/// A menu shown where it was asked for: the PC's popup menu at the pointer,
/// or on the phone's new layout (plan 17 B7, Design 2's song menu) a bottom
/// sheet. Both take the same items, so every menu has one list of choices
/// and the phone needs no menu of its own.
library;

import 'package:flutter/material.dart';

import '../library/track.dart';
import 'cover_tile.dart';

/// Shows [items] as a popup menu at [position], or as a bottom sheet when
/// [sheet] is true. In the sheet each item is a 56 dp row (its key kept,
/// so tests and live checks find it the same way), a divider stays a
/// divider, and a disabled item without a value (a menu's section name,
/// such as "Put on top of") becomes a small heading. [song] heads the sheet
/// with its cover, title and artist. Song actions get their icon in the
/// sheet (Design 2's song menu); removing the song from the library is in
/// the error colour.
Future<T?> showMenuAt<T>(
  BuildContext context, {
  required Offset position,
  required List<PopupMenuEntry<T>> items,
  bool sheet = false,
  Track? song,
}) {
  if (!sheet) {
    return showMenu<T>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: items,
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => MenuSheet<T>(items: items, song: song),
  );
}

/// The icon of a sheet row, by the menu item's key: the song menu's
/// actions (plan 17 C1, as on Design 2's board). Other menus keep text
/// only.
IconData? menuSheetIcon(String key) {
  if (key.startsWith('menu-add-to-') && key != 'menu-add-to-queue') {
    if (key == 'menu-add-to-playlist') return Icons.playlist_add_rounded;
    return Icons.add_circle_outline_rounded;
  }
  if (key.startsWith('menu-remove-from-') &&
      !const {
        'menu-remove-from-library',
        'menu-remove-from-stack',
        'menu-remove-from-playlist',
      }.contains(key)) {
    return Icons.remove_circle_outline_rounded;
  }
  return switch (key) {
    'menu-play-next' => Icons.playlist_play_rounded,
    'menu-add-to-queue' => Icons.queue_music_rounded,
    'menu-open-album' => Icons.album_outlined,
    'menu-versions' => Icons.copy_all_outlined,
    'menu-similar' => Icons.auto_awesome_outlined,
    'menu-favorite' => Icons.favorite_border_rounded,
    'menu-unfavorite' => Icons.favorite_rounded,
    'menu-karaoke' => Icons.mic_none_rounded,
    'menu-view-cover' => Icons.image_outlined,
    'menu-download' => Icons.download_rounded,
    'menu-remove-download' => Icons.file_download_off_outlined,
    'menu-stack' => Icons.layers_outlined,
    'menu-remove-from-stack' => Icons.layers_clear_outlined,
    'menu-remove-from-playlist' => Icons.playlist_remove_rounded,
    'menu-remove-from-library' => Icons.delete_outline_rounded,
    _ => null,
  };
}

/// The bottom sheet form of a menu; see [showMenuAt].
class MenuSheet<T> extends StatelessWidget {
  const MenuSheet({super.key, required this.items, this.song});

  final List<PopupMenuEntry<T>> items;
  final Track? song;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final song = this.song;
    String? keyName(PopupMenuEntry<T> item) => switch (item.key) {
      ValueKey<String>(:final value) => value,
      _ => null,
    };
    IconData? iconOf(PopupMenuEntry<T> item) {
      final key = keyName(item);
      return key == null ? null : menuSheetIcon(key);
    }

    // Rows line up: when any row has an icon, one without gets the room.
    final withIcons = items.any((item) => iconOf(item) != null);
    final rows = <Widget>[
      if (song != null) ...[
        Padding(
          key: const ValueKey('menu-sheet-song'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              TrackTile(track: song, size: 56, radius: 8),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      song.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        height: 24 / 16,
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (song.artist.isNotEmpty)
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
      ],
      for (final item in items)
        switch (item) {
          PopupMenuDivider() => Divider(
            height: 17,
            indent: 16,
            endIndent: 16,
            color: scheme.outlineVariant,
          ),
          PopupMenuItem(value: null, enabled: false) => Padding(
            key: item.key,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: DefaultTextStyle.merge(
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: scheme.primary,
              ),
              child: item.child ?? const SizedBox.shrink(),
            ),
          ),
          PopupMenuItem(:final value, :final enabled, :final child) => () {
            final danger = keyName(item) == 'menu-remove-from-library';
            final color = danger ? scheme.error : scheme.onSurface;
            final icon = iconOf(item);
            return ListTile(
              key: item.key,
              enabled: enabled,
              minTileHeight: 56,
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              iconColor: danger ? scheme.error : scheme.onSurfaceVariant,
              leading: !withIcons
                  ? null
                  : icon == null
                  ? const SizedBox(width: 24)
                  : Icon(icon, size: 24),
              title: DefaultTextStyle.merge(
                style: TextStyle(fontSize: 16, color: color),
                child: child ?? const SizedBox.shrink(),
              ),
              onTap: () => Navigator.of(context).pop(value),
            );
          }(),
          _ => const SizedBox.shrink(),
        },
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: ListView(
        key: const ValueKey('menu-sheet'),
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 8),
        children: rows,
      ),
    );
  }
}
