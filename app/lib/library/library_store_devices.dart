part of 'library_store.dart';

/// The library's side of "Your devices" (plan 15): how songs are named
/// across devices, and rows for songs only another device holds.
extension LibraryDevices on LibraryStore {
  /// The name of row [trackId]'s song on every device: its source kind and
  /// the source's own key, `vk:<owner_id>_<audio_id>` for VK
  /// (docs/SYNC-PROTOCOL.md section 3). Null for no such row.
  String? songKeyOf(int trackId) =>
      _db.select(
            "SELECT s.kind || ':' || t.source_key AS key FROM tracks t "
            'JOIN sources s ON s.id = t.source_id WHERE t.id = ?',
            [trackId],
          ).firstOrNull?['key']
          as String?;

  /// Whether row [trackId] is a song only another device holds.
  bool isElsewhere(int trackId) =>
      _db.select('SELECT elsewhere FROM tracks WHERE id = ?', [
        trackId,
      ]).firstOrNull?['elsewhere'] ==
      1;

  /// The row for the song [songKey] that another device named (the `song`
  /// kind): this device's own row when an account here has the song (the
  /// listed row it belongs to), else a row marked "not in this library",
  /// made or brought up to date with these details. Such a row is hidden
  /// like a removed, gone song: History and Stacks show it by name, greyed;
  /// it is not listed, not counted and not playable.
  int elsewhereSong(
    String songKey, {
    required String artist,
    required String title,
    required String? album,
    required int durationSec,
  }) {
    final colon = songKey.indexOf(':');
    if (colon <= 0) throw ArgumentError.value(songKey, 'songKey');
    final kind = songKey.substring(0, colon);
    final sourceKey = songKey.substring(colon + 1);
    return _transaction(() {
      final own = _db.select(
        '''
        SELECT coalesce(t.same_as, t.id) AS id FROM tracks t
        JOIN sources s ON s.id = t.source_id
        WHERE s.kind = ? AND t.source_key = ? AND t.elsewhere = 0
        ORDER BY t.removed_at_ms IS NOT NULL, t.gone_at_ms IS NOT NULL, t.id
        LIMIT 1
        ''',
        [kind, sourceKey],
      );
      if (own.isNotEmpty) return own.first['id'] as int;
      final now = LibraryStore._now();
      final source = _elsewhereSource(kind, now);
      final row = _db.select(
        '''
        INSERT INTO tracks (source_id, source_key, artist, title, album,
                            duration_sec, added_at, gone_at_ms, removed_at_ms,
                            elsewhere)
        VALUES (?, ?, ?, ?, ?, ?, 0, ?, ?, 1)
        ON CONFLICT (source_id, source_key) DO UPDATE SET
          artist = excluded.artist, title = excluded.title,
          album = excluded.album, duration_sec = excluded.duration_sec
        RETURNING id
        ''',
        [source, sourceKey, artist, title, album, durationSec, now, now],
      );
      return row.single['id'] as int;
    });
  }

  /// The hidden source of [kind] that holds songs only other devices have,
  /// made on first need. It counts as a removed account, so no list, color
  /// or sync of accounts sees it.
  int _elsewhereSource(String kind, int now) {
    final existing = _db.select(
      'SELECT id FROM sources WHERE kind = ? AND account = ?',
      [kind, elsewhereAccount],
    );
    if (existing.isNotEmpty) return existing.first['id'] as int;
    _db.execute(
      'INSERT INTO sources (kind, account, name, removed_at_ms) '
      'VALUES (?, ?, ?, ?)',
      [kind, elsewhereAccount, 'Other devices', now],
    );
    return _db.lastInsertRowId;
  }
}
