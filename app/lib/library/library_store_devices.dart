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

  /// Keeps the saved views ([viewsJson] under the setting [key]) after the
  /// view [id] was saved, renamed or deleted ([view] null), and records
  /// that view's change: the one write path of the `savedView` kind.
  void saveViews(
    String key,
    String viewsJson,
    String id,
    Map<String, Object?>? view,
  ) => _transaction(() {
    writeSetting(key, viewsJson);
    if (changes.recording) changes.record(ChangeKind.savedView, id, view);
  });

  /// The Turn-on step (docs/SYNC-PROTOCOL.md section 3): every synced item
  /// this library holds becomes a change, so the other devices get what was
  /// made before sync. Ids come from the items' content and stamps from
  /// their own times, so a library restored from a pre-sync backup on a new
  /// install gives the same changes and nothing counts twice. An item a
  /// change is held about already is left out, so running it again records
  /// nothing. The saved views are read from the setting [viewsKey]. Returns
  /// how many changes were recorded; 0 while sync is off. One transaction.
  int recordExistingRows({required String viewsKey}) {
    if (!changes.recording) return 0;
    return _transaction(() {
      final before = changes.ownSeq;
      void put(
        ChangeKind kind,
        String key,
        Map<String, Object?>? value,
        int atMs,
      ) {
        if (value == null || changes.holds(kind.name, key)) return;
        changes.record(kind, key, value, stamp: Hlc(atMs, 0));
      }

      _recordPlaysBeforeSync();
      for (final row in _db.select(
        'SELECT track_id, added_at_ms FROM favorites ORDER BY added_at_ms',
      )) {
        final addedMs = row['added_at_ms'] as int;
        final song = _nameSong(row['track_id'] as int, stamp: const Hlc(0, 0));
        if (song == null) continue;
        put(ChangeKind.favorite, song, {
          'on': true,
          'addedMs': addedMs,
        }, addedMs);
      }
      for (final row in _db.select(
        'SELECT id, name, created_at_ms FROM stacks ORDER BY created_at_ms, id',
      )) {
        final createdMs = row['created_at_ms'] as int;
        put(ChangeKind.stack, _stackSyncId(row['id'] as int)!, {
          'name': row['name'],
          'createdMs': createdMs,
          'deleted': false,
        }, createdMs);
      }
      for (final row in _db.select(
        'SELECT id FROM stack_entries ORDER BY added_at_ms, id',
      )) {
        final entry = _entrySync(row['id'] as int)!;
        put(ChangeKind.stackEntry, entry.id, {
          'stack': entry.stack,
          'song': entry.song,
          'addedMs': entry.addedMs,
        }, entry.addedMs);
      }
      for (final row in _db.select(
        'SELECT ref, picked_at_ms FROM lyrics_picks ORDER BY ref',
      )) {
        final ref = row['ref'] as String;
        put(
          ChangeKind.lyricsPick,
          _Recording.uploadKey(ref),
          _pickValue(ref),
          row['picked_at_ms'] as int,
        );
      }
      for (final row in _db.select(
        'SELECT ref, source, set_at_ms FROM lyrics_offsets ORDER BY ref, source',
      )) {
        final (ref, source) = (row['ref'] as String, row['source'] as String);
        put(
          ChangeKind.lyricsOffset,
          '${_Recording.uploadKey(ref)}/$source',
          _offsetValue(ref, source),
          row['set_at_ms'] as int,
        );
      }
      for (final row in _db.select(
        'SELECT ref, source, fitted_at_ms FROM lyrics_fits ORDER BY ref, source',
      )) {
        final (ref, source) = (row['ref'] as String, row['source'] as String);
        put(
          ChangeKind.lyricsFit,
          '${_Recording.uploadKey(ref)}/$source',
          _fitValue(ref, source),
          row['fitted_at_ms'] as int,
        );
      }
      for (final row in _db.select(
        'SELECT ref, chosen_at_ms FROM hear_languages ORDER BY ref',
      )) {
        final ref = row['ref'] as String;
        put(
          ChangeKind.hearLanguage,
          _Recording.uploadKey(ref),
          _languageValue(ref),
          row['chosen_at_ms'] as int,
        );
      }
      for (final row in _db.select(
        'SELECT ref, heard_at_ms FROM heard_lyrics ORDER BY ref',
      )) {
        final ref = row['ref'] as String;
        put(
          ChangeKind.heard,
          _Recording.uploadKey(ref),
          _heardValue(ref),
          row['heard_at_ms'] as int,
        );
      }
      for (final row in _db.select(
        'SELECT ref, max(saved_at_ms) AS at FROM lyrics_edits '
        'GROUP BY ref ORDER BY ref',
      )) {
        final ref = row['ref'] as String;
        put(
          ChangeKind.lyricsEdit,
          _Recording.uploadKey(ref),
          _editValue(ref),
          row['at'] as int,
        );
      }
      for (final row in _db.select(
        "SELECT track_id, decided_at_ms FROM song_versions "
        "WHERE state = 'picked' ORDER BY track_id",
      )) {
        final trackId = row['track_id'] as int;
        final song = _nameSong(trackId, stamp: const Hlc(0, 0));
        if (song == null) continue;
        put(
          ChangeKind.songVersion,
          song,
          _versionValue(trackId),
          row['decided_at_ms'] as int,
        );
      }
      for (final (index, view) in _keptViews(viewsKey)) {
        final createdMs = view['createdMs'] as int? ?? index;
        final id = savedViewSyncId(view);
        put(ChangeKind.savedView, id, {
          for (final MapEntry(:key, :value) in view.entries)
            key: key == 'id' ? id : value,
          'createdMs': createdMs,
        }, createdMs);
      }
      return changes.ownSeq - before;
    });
  }

  /// The plays part of [recordExistingRows], in one pass over History: a
  /// library may hold 100,000 plays, so nothing is read twice.
  void _recordPlaysBeforeSync() => changes.recordAll(_playsBeforeSync());

  Iterable<
    ({ChangeKind kind, String key, Map<String, Object?> value, Hlc stamp})
  >
  _playsBeforeSync() sync* {
    final heldPlays = changes.keysOf(ChangeKind.play.name);
    final namedSongs = changes.keysOf(ChangeKind.song.name);
    final usedIds = {
      for (final row in _db.select(
        'SELECT sync_id FROM history WHERE sync_id IS NOT NULL',
      ))
        row['sync_id'] as String,
    };
    final setId = _db.prepare('UPDATE history SET sync_id = ? WHERE id = ?');
    try {
      for (final row in _db.select('''
        SELECT h.id, h.played_at_ms, h.started, h.shuffle, h.listened_ms,
               h.ended, h.sync_id, s.kind || ':' || t.source_key AS song,
               t.artist, t.title, t.album, t.duration_sec
        FROM history h JOIN tracks t ON t.id = h.track_id
        JOIN sources s ON s.id = t.source_id
        ORDER BY h.played_at_ms, h.id
      ''')) {
        final song = row['song'] as String;
        if (namedSongs.add(song)) {
          yield (
            kind: ChangeKind.song,
            key: song,
            value: _Recording._songValue(row),
            stamp: const Hlc(0, 0),
          );
        }
        final atMs = row['played_at_ms'] as int;
        var id = row['sync_id'] as String?;
        if (id == null) {
          id = contentId(['play', song, atMs]);
          // Two plays of one song in the same millisecond (bulk-written
          // test libraries): the second takes its row id too.
          if (!usedIds.add(id)) {
            id = contentId(['play', song, atMs, row['id']]);
            usedIds.add(id);
          }
          setId.execute([id, row['id']]);
        }
        if (!heldPlays.add(id)) continue;
        yield (
          kind: ChangeKind.play,
          key: id,
          value: {
            'song': song,
            'atMs': atMs,
            'started': row['started'],
            'shuffle': switch (row['shuffle']) {
              final int shuffle => shuffle != 0,
              _ => null,
            },
            'heardMs': row['listened_ms'],
            'ended': row['ended'],
          },
          stamp: Hlc(atMs, 0),
        );
      }
    } finally {
      setId.close();
    }
  }

  /// The saved views kept under [key], as their JSON objects with their
  /// place in the kept list (the creation time of a view kept without one,
  /// as the views place counts it); a view the list cannot read (no id or
  /// name) is left out, as the views place does.
  List<(int, Map<String, Object?>)> _keptViews(String key) {
    final text = readSetting(key);
    if (text == null) return const [];
    try {
      final json = jsonDecode(text);
      if (json is! List) return const [];
      return [
        for (final (index, view) in json.indexed)
          if (view is Map<String, Object?> &&
              (view['id'] is int || view['id'] is String) &&
              view['name'] is String)
            (index, view),
      ];
    } on FormatException {
      return const [];
    }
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

/// How each write path of a synced kind records its edit (plan 15, B1c).
/// Called only from those write paths, never from automatic choices or
/// the cascades of merging and removing songs, which change rows with
/// plain SQL. Each records nothing while sync is off.
extension _Recording on LibraryStore {
  /// An upload's name on every device (the `ref` of the lyrics tables).
  static String uploadKey(String ref) => 'vk:$ref';

  /// Runs [write], the write path of one item of [kind], and records the
  /// item's value as [valueNow] reads it afterwards when the write changed
  /// it. The same readers give the Turn-on step its values, so a change
  /// says the same whichever way it was made.
  void _recorded(
    ChangeKind kind,
    String key,
    Map<String, Object?>? Function() valueNow,
    void Function() write,
  ) => _transaction(() {
    if (!changes.recording) return write();
    final before = jsonEncode(valueNow());
    write();
    final after = valueNow();
    if (jsonEncode(after) != before) changes.record(kind, key, after);
  });

  Map<String, Object?>? _pickValue(String ref) => switch (_db.select(
    'SELECT source FROM lyrics_picks WHERE ref = ?',
    [ref],
  ).firstOrNull) {
    null => null,
    final row => {'source': row['source']},
  };

  Map<String, Object?>? _offsetValue(String ref, String source) =>
      switch (_db.select(
        'SELECT offset_ms FROM lyrics_offsets WHERE ref = ? AND source = ?',
        [ref, source],
      ).firstOrNull) {
        null => null,
        final row => {'offsetMs': row['offset_ms']},
      };

  Map<String, Object?>? _fitValue(String ref, String source) =>
      switch (_db.select(
        'SELECT lyrics_hash, audio_bytes, starts, words, placed, sure_share, '
        'fitted_at_ms FROM lyrics_fits WHERE ref = ? AND source = ?',
        [ref, source],
      ).firstOrNull) {
        null => null,
        final row => {
          'lyricsHash': row['lyrics_hash'],
          'audioBytes': row['audio_bytes'],
          'starts': _json(row['starts']),
          'words': _json(row['words']),
          'placed': _json(row['placed']),
          'sureShare': (row['sure_share'] as num).toDouble(),
          'fittedMs': row['fitted_at_ms'],
        },
      };

  Map<String, Object?>? _languageValue(String ref) => switch (_db.select(
    'SELECT language FROM hear_languages WHERE ref = ?',
    [ref],
  ).firstOrNull) {
    null => null,
    final row => {'language': row['language']},
  };

  Map<String, Object?>? _heardValue(String ref) => switch (_db.select(
    'SELECT * FROM heard_lyrics WHERE ref = ?',
    [ref],
  ).firstOrNull) {
    null => null,
    final row => {
      'outcome': row['outcome'],
      'body': _json(row['body']),
      'words': _json(row['words']),
      'model': row['model'],
      'language': row['language'],
      'confidence': (row['confidence'] as num).toDouble(),
      'ruConfidence': (row['ru_confidence'] as num).toDouble(),
      'rough': row['rough'] == 1,
      'wordCount': row['word_count'],
      'loudS': (row['loud_s'] as num).toDouble(),
      'audioBytes': row['audio_bytes'],
      'bundles': row['bundles'],
      'heardMs': row['heard_at_ms'],
      'askedLanguage': row['asked_language'],
    },
  };

  /// The edit of upload [ref] shown now (its newest save), or null.
  Map<String, Object?>? _editValue(String ref) => switch (_db.select(
    'SELECT body, based_on FROM lyrics_edits WHERE ref = ? '
    'ORDER BY seq DESC LIMIT 1',
    [ref],
  ).firstOrNull) {
    null => null,
    final row => {'body': _json(row['body']), 'basedOn': row['based_on']},
  };

  /// The version the user picked for row [trackId]; null when none is
  /// picked (an automatic choice is each device's own).
  Map<String, Object?>? _versionValue(int trackId) => switch (_db.select(
    "SELECT file_key, file_access_key, file_seconds, listed_sec "
    "FROM song_versions WHERE track_id = ? AND state = 'picked'",
    [trackId],
  ).firstOrNull) {
    null => null,
    final row => {
      'file': row['file_key'],
      'access': row['file_access_key'],
      'fileSeconds': (row['file_seconds'] as num?)?.toDouble(),
      'listedSec': row['listed_sec'],
    },
  };

  static Object? _json(Object? text) =>
      text is String ? jsonDecode(text) : null;

  /// The song key of row [trackId], first recording the `song` change that
  /// names it when no change about it is held yet, so a device that never
  /// had the song can show it. Null for no such row.
  String? _nameSong(int trackId, {Hlc? stamp}) {
    final row = _db.select(
      "SELECT s.kind || ':' || t.source_key AS key, t.artist, t.title, "
      't.album, t.duration_sec FROM tracks t '
      'JOIN sources s ON s.id = t.source_id WHERE t.id = ?',
      [trackId],
    ).firstOrNull;
    if (row == null) return null;
    final key = row['key'] as String;
    if (!changes.holds(ChangeKind.song.name, key)) {
      changes.record(ChangeKind.song, key, _songValue(row), stamp: stamp);
    }
    return key;
  }

  static Map<String, Object?> _songValue(Row row) => {
    'artist': row['artist'],
    'title': row['title'],
    'album': row['album'],
    'durationSec': row['duration_sec'],
  };

  /// Records the new details of rows [trackIds] whose songs a change named
  /// before, when VK changed them (artist, title, album or length).
  void _recordRenames(Iterable<int> trackIds) {
    if (!changes.recording) return;
    for (final id in trackIds) {
      final row = _db.select(
        "SELECT s.kind || ':' || t.source_key AS key, t.artist, t.title, "
        't.album, t.duration_sec FROM tracks t '
        'JOIN sources s ON s.id = t.source_id WHERE t.id = ?',
        [id],
      ).firstOrNull;
      if (row == null) continue;
      final key = row['key'] as String;
      final shown = changes.winner(ChangeKind.song.name, key)?.value;
      if (shown is! Map) continue;
      final value = _songValue(row);
      if (value.entries.every((field) => shown[field.key] == field.value)) {
        continue;
      }
      changes.record(ChangeKind.song, key, value);
    }
  }

  /// Records play [playId] as it is now. A play made since Turn on has its
  /// UUIDv7 already ([fresh] makes it); an older one gets its id from its
  /// content, as the Turn-on step gives it.
  void _recordPlay(int playId, {bool fresh = false}) {
    if (!changes.recording) return;
    final row = _db.select(
      'SELECT track_id, played_at_ms, started, shuffle, listened_ms, ended, '
      'sync_id FROM history WHERE id = ?',
      [playId],
    ).firstOrNull;
    if (row == null) return;
    final song = _nameSong(row['track_id'] as int);
    final atMs = row['played_at_ms'] as int;
    var id = row['sync_id'] as String?;
    if (id == null) {
      id = fresh ? uuidV7(ms: atMs) : contentId(['play', song, atMs]);
      if (!fresh && _idTaken('history', id)) {
        id = contentId(['play', song, atMs, playId]);
      }
      _db.execute('UPDATE history SET sync_id = ? WHERE id = ?', [id, playId]);
    }
    changes.record(ChangeKind.play, id, {
      'song': song,
      'atMs': atMs,
      'started': row['started'],
      'shuffle': switch (row['shuffle']) {
        final int shuffle => shuffle != 0,
        _ => null,
      },
      'heardMs': row['listened_ms'],
      'ended': row['ended'],
    });
  }

  bool _idTaken(String table, String id) =>
      _db.select('SELECT 1 FROM $table WHERE sync_id = ?', [id]).isNotEmpty;

  /// The sync id of Stack [stackId], given from its content when it has
  /// none (made before Turn on).
  String? _stackSyncId(int stackId, {bool fresh = false}) {
    final row = _db.select(
      'SELECT name, created_at_ms, sync_id FROM stacks WHERE id = ?',
      [stackId],
    ).firstOrNull;
    if (row == null) return null;
    final existing = row['sync_id'] as String?;
    if (existing != null) return existing;
    final createdMs = row['created_at_ms'] as int;
    final id = fresh
        ? uuidV7(ms: createdMs)
        : contentId(['stack', row['name'], createdMs]);
    _db.execute('UPDATE stacks SET sync_id = ? WHERE id = ?', [id, stackId]);
    return id;
  }

  /// The sync id of Stack entry [entryId], given from its content when it
  /// has none (made before Turn on); null for no such entry.
  ({String id, String? stack, String? song, int addedMs})? _entrySync(
    int entryId, {
    bool fresh = false,
  }) {
    final row = _db.select(
      'SELECT stack_id, track_id, added_at_ms, sync_id FROM stack_entries '
      'WHERE id = ?',
      [entryId],
    ).firstOrNull;
    if (row == null) return null;
    final stack = _stackSyncId(row['stack_id'] as int);
    final song = _nameSong(
      row['track_id'] as int,
      stamp: fresh ? null : const Hlc(0, 0),
    );
    final addedMs = row['added_at_ms'] as int;
    var id = row['sync_id'] as String?;
    if (id == null) {
      id = fresh
          ? uuidV7(ms: addedMs)
          : contentId(['entry', stack, song, addedMs]);
      // The same song put on one Stack twice in one millisecond: the second
      // entry takes its row id too.
      if (!fresh && _idTaken('stack_entries', id)) {
        id = contentId(['entry', stack, song, addedMs, entryId]);
      }
      _db.execute('UPDATE stack_entries SET sync_id = ? WHERE id = ?', [
        id,
        entryId,
      ]);
    }
    return (id: id, stack: stack, song: song, addedMs: addedMs);
  }

  /// Records the edit of upload [ref]'s lyrics now shown (its newest save,
  /// or none), on top of the edits the device showed (the heads).
  void _recordEdit(String ref) {
    if (!changes.recording) return;
    final key = uploadKey(ref);
    changes.record(
      ChangeKind.lyricsEdit,
      key,
      _editValue(ref),
      base: changes.heads(ChangeKind.lyricsEdit.name, key),
    );
  }
}
