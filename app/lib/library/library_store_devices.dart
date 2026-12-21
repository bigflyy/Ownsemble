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
  /// The plays this device heard before Turn on become its own (plan 16):
  /// every play without a device is one, since a received play always has
  /// its author's.
  void _recordPlaysBeforeSync() {
    changes.recordAll(_playsBeforeSync());
    _db.execute('UPDATE history SET device = ? WHERE device IS NULL', [
      changes.device,
    ]);
  }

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
        'SELECT lyrics_hash, audio_bytes, audio_ms, starts, words, placed, '
        'sure_share, fitted_at_ms FROM lyrics_fits '
        'WHERE ref = ? AND source = ?',
        [ref, source],
      ).firstOrNull) {
        null => null,
        final row => {
          'lyricsHash': row['lyrics_hash'],
          'audioBytes': row['audio_bytes'],
          // Plan 18 B3a: how long the fitted file plays; an older build
          // reading the change leaves it out.
          if (row['audio_ms'] != null) 'audioMs': row['audio_ms'],
          'starts': _json(row['starts']),
          'words': _json(row['words']),
          'placed': _json(row['placed']),
          'sureShare': (row['sure_share'] as num).toDouble(),
          'fittedMs': row['fitted_at_ms'],
          // The text the fit is for (format 2, plan 18): another device's
          // own answer of the source may differ, and the fit holds only
          // for this one. Not for a fit that did not fit: nothing holds
          // that text, and it would replace the other device's own.
          if (row['starts'] != null)
            ...?_fittedText(ref, source, row['lyrics_hash'] as String),
        },
      };

  /// The source's stored lyrics of [ref] as a fit's change carries them,
  /// when they are the text the fit was made for ([hash]); null otherwise.
  Map<String, Object?>? _fittedText(String ref, String source, String hash) {
    final lyrics = lyricsOf(source, ref);
    final found = lyrics?.lyrics;
    if (found == null || lyricsHashOf(found) != hash) return null;
    return {'body': found.linesToJson(), 'meta': lyrics!.meta};
  }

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
    // Only the device that began a play records it, so it is this one's.
    _db.execute(
      'UPDATE history SET device = ? WHERE id = ? AND device IS NULL',
      [changes.device, playId],
    );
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

/// Merging changes received from the user's other devices (plan 15, B2;
/// docs/SYNC-PROTOCOL.md section 3). The shown state is a function of the
/// changes held: for each item the winner among the changes this build
/// reads is written to the library's own tables, with plain SQL, so
/// merging records no change of its own and two devices holding the same
/// changes show the same thing.
extension LibraryMerge on LibraryStore {
  /// Kinds in the order their items are applied within one call, so a
  /// song is named and a Stack made before what points at them.
  static const _applyOrder = [
    ChangeKind.song,
    ChangeKind.stack,
    ChangeKind.stackEntry,
    ChangeKind.play,
    ChangeKind.favorite,
    ChangeKind.songVersion,
    ChangeKind.lyricsPick,
    ChangeKind.lyricsOffset,
    ChangeKind.lyricsFit,
    ChangeKind.hearLanguage,
    ChangeKind.heard,
    ChangeKind.lyricsEdit,
    ChangeKind.savedView,
    ChangeKind.device,
  ];

  /// Stores [received] (a change already held is skipped), moves the clock
  /// past their stamps and applies every item they touch. Changes of a kind
  /// or format this build does not read are kept, not applied
  /// ([heldChanges]). Returns how many were new. One transaction.
  int applyReceived(Iterable<SyncChange> received) => _transaction(() {
    final touched = <ChangeKind, Set<String>>{};
    final stamps = <Hlc>[];
    var stored = 0;
    for (final change in received) {
      if (!changes.storeReceived(change)) continue;
      stored++;
      stamps.add(change.hlc);
      final kind = ChangeKind.values.asNameMap()[change.kind];
      if (kind != null && change.format <= kind.format) {
        (touched[kind] ??= <String>{}).add(change.key);
      }
    }
    changes.receiveStamps(stamps);
    for (final kind in _applyOrder) {
      for (final key in touched[kind] ?? const <String>{}) {
        _applyItem(kind, key);
      }
    }
    return stored;
  });

  /// Applies one item inside a savepoint: a change whose value this build
  /// cannot write (a malformed one, of a buggy or newer build that kept
  /// the format) leaves that item as it was and is counted in
  /// [unappliedItems], instead of failing the whole batch on every fetch
  /// and so stopping sync for good. It stays held, so a fixed build can
  /// still apply it.
  void _applyItem(ChangeKind kind, String key) {
    _appliedKinds.add(kind);
    _db.execute('SAVEPOINT merge_item');
    try {
      _apply(kind, key);
      _db.execute('RELEASE merge_item');
    } on Object {
      _db.execute('ROLLBACK TO merge_item');
      _db.execute('RELEASE merge_item');
      _unappliedItems.add('${kind.name} $key');
    }
  }

  /// Items whose winner could not be written since this library was
  /// opened, as "kind key"; for the sync status and tests.
  Set<String> get unappliedItems => _unappliedItems;

  /// Kinds of received items applied (or tried) since the last
  /// [clearAppliedKinds]: a sync round reports them, so the app reloads
  /// only the views they touch (plan 15 E1h).
  Set<ChangeKind> get appliedKinds => Set.of(_appliedKinds);

  /// The rows whose plays the applied items added, moved or deleted, so
  /// the app reads only their play numbers again.
  Set<int> get appliedPlayRows => Set.of(_appliedPlayRows);

  void clearAppliedKinds() {
    _appliedKinds.clear();
    _appliedPlayRows.clear();
  }

  /// Rows "not in this library" whose songs an account of source
  /// [sourceId] now has (its sync just added them): their plays and Stack
  /// entries move to the library row, its favorite and picked version are
  /// worked out again from the changes held, and the hidden row goes.
  /// Section 3: a change about a song applies to the library row once
  /// this device has the song.
  void _adoptElsewhere(int sourceId) {
    final hasHidden = _db.select(
      'SELECT 1 FROM sources WHERE account = ? LIMIT 1',
      [elsewhereAccount],
    ).isNotEmpty;
    if (!hasHidden) return;
    final adopted = _db.select(
      '''
      SELECT e.id AS hidden, coalesce(t.same_as, t.id) AS own,
             s.kind || ':' || e.source_key AS song
      FROM sources s
      JOIN sources es ON es.kind = s.kind AND es.account = ?
      JOIN tracks e ON e.source_id = es.id AND e.elsewhere = 1
      JOIN tracks t ON t.source_id = s.id AND t.source_key = e.source_key
      WHERE s.id = ?
      ''',
      [elsewhereAccount, sourceId],
    );
    for (final row in adopted) {
      final hidden = row['hidden'] as int;
      final own = row['own'] as int;
      _db.execute('UPDATE history SET track_id = ? WHERE track_id = ?', [
        own,
        hidden,
      ]);
      _db.execute('UPDATE stack_entries SET track_id = ? WHERE track_id = ?', [
        own,
        hidden,
      ]);
      _db.execute('DELETE FROM favorites WHERE track_id = ?', [hidden]);
      _db.execute('DELETE FROM tracks WHERE id = ?', [hidden]);
      final song = row['song'] as String;
      _applyItem(ChangeKind.favorite, song);
      _applyItem(ChangeKind.songVersion, song);
    }
  }

  /// The full copy of what this library holds, for the server's snapshot
  /// slot (docs/SYNC-PROTOCOL.md section 5): it covers the summary, and
  /// keeps the changes still needed to rebuild the state. Read in one
  /// transaction, so the two agree. Throws while sync is off.
  SyncSnapshot writeSnapshot({required String group, required int number}) =>
      _transaction(() {
        final by = changes.device;
        if (by == null) throw StateError('sync is off');
        return SyncSnapshot(
          group: group,
          by: by,
          number: number,
          covers: changes.summary(),
          changes: changes.snapshotChanges(),
        );
      });

  /// Applies [snapshot] like received changes, then raises the summary to
  /// what it covers: a new device, or one whose changes the server no
  /// longer has, starts from it. Returns how many changes were new.
  int applySnapshot(SyncSnapshot snapshot) => _transaction(() {
    final stored = applyReceived(snapshot.changes.map(SyncChange.parse));
    changes.raiseHaveTo(snapshot.covers);
    return stored;
  });

  /// The setting that remembers which kinds and formats the build that last
  /// applied changes could read, as `{"kind": format}`.
  static const readFormatsSetting = 'sync.readFormats';

  /// After an app update that reads a new kind or a newer format: applies
  /// once every item of such a kind that changes are held about, since a
  /// held change is otherwise applied only when another change of its item
  /// arrives (docs/SYNC-PROTOCOL.md section 9). Returns how many items were
  /// applied; 0 when the build reads what the last one read.
  int reapplyAfterUpdate() => _transaction(() {
    final now = {for (final kind in ChangeKind.values) kind.name: kind.format};
    final before = switch (readSetting(readFormatsSetting)) {
      final String text => (jsonDecode(text) as Map<String, Object?>).map(
        (kind, format) => MapEntry(kind, format as int),
      ),
      null => null,
    };
    var applied = 0;
    if (before != null) {
      for (final kind in _applyOrder) {
        final read = before[kind.name] ?? 0;
        if (read >= kind.format) continue;
        // Only items a change was held about: the others were applied
        // when they came, and may have moved on here since (a version
        // pick the app dropped when its file was gone records no change).
        for (final key in changes.keysOf(kind.name, aboveFormat: read)) {
          _applyItem(kind, key);
          applied++;
        }
      }
      if ((before[ChangeKind.lyricsFit.name] ?? 0) < 2 && changes.recording) {
        writeSetting(fitsTextDueSetting, '1');
      }
    }
    if (before == null || applied > 0 || !_sameFormats(before, now)) {
      writeSetting(readFormatsSetting, jsonEncode(now));
    }
    return applied;
  });

  /// Stores the text a received fit was made for as [source]'s answer for
  /// [ref], when this device's own differs or is missing (plan 18): the fit
  /// holds only for that text. A change without one (format 1) or with a
  /// text that is not the fit's leaves the stored answer alone.
  void _keepFittedText(String ref, String source, Map<String, Object?> value) {
    final body = value['body'];
    final hash = value['lyricsHash'];
    if (body is! String || hash is! String || value['starts'] == null) return;
    final Lyrics text;
    try {
      text = Lyrics(source: source, lines: Lyrics.linesFromJson(body));
    } on Object {
      return;
    }
    if (lyricsHashOf(text) != hash) return;
    final own = lyricsOf(source, ref)?.lyrics;
    if (own != null && lyricsHashOf(own) == hash) return;
    saveLyrics(source, ref, text, meta: value['meta'] as String?);
  }

  /// Set when this build replaced one whose fits carried no text: this
  /// device's fits are sent again with their text after the next download
  /// ([sendFitsWithTextIfDue]).
  static const fitsTextDueSetting = 'sync.fitsTextDue';

  /// Records this device's fits again with the text each was made for, so
  /// the other devices get it (plan 18), once after the update, and only
  /// after a download: a fit removed or replaced on another device since
  /// is gone here by then, and is not sent back over the newer change
  /// (review). Fits whose text is no longer stored here, or that did not
  /// fit, are left as they are. Returns how many were sent.
  int sendFitsWithTextIfDue() {
    // Most rounds: nothing due, and no write lock taken for it.
    if (readSetting(fitsTextDueSetting) == null) return 0;
    return _transaction(() {
      if (readSetting(fitsTextDueSetting) == null) return 0;
      final sent = changes.recording ? _sendFitsWithText() : 0;
      writeSetting(fitsTextDueSetting, null);
      return sent;
    });
  }

  int _sendFitsWithText() {
    var sent = 0;
    for (final row in _db.select('SELECT ref, source FROM lyrics_fits')) {
      final ref = row['ref'] as String;
      final source = row['source'] as String;
      final value = _fitValue(ref, source);
      if (value == null || !value.containsKey('body')) continue;
      changes.record(
        ChangeKind.lyricsFit,
        '${_Recording.uploadKey(ref)}/$source',
        value,
      );
      sent++;
    }
    return sent;
  }

  static bool _sameFormats(Map<String, int> a, Map<String, int> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  /// How many changes this build keeps but cannot read: "Update the app to
  /// receive N changes".
  int heldChanges() {
    var held = 0;
    for (final row in _db.select(
      'SELECT kind, format, count(*) AS n FROM sync_changes '
      'GROUP BY kind, format',
    )) {
      final kind = ChangeKind.values.asNameMap()[row['kind']];
      if (kind == null || (row['format'] as int) > kind.format) {
        held += row['n'] as int;
      }
    }
    return held;
  }

  /// The row that shows the song [songKey] here: this device's own (the
  /// listed row), else one made for a song only other devices hold; null
  /// when there is neither.
  int? trackOfSong(String songKey) {
    final colon = songKey.indexOf(':');
    if (colon <= 0) return null;
    final row = _db
        .select(
          '''
      SELECT coalesce(t.same_as, t.id) AS id FROM tracks t
      JOIN sources s ON s.id = t.source_id
      WHERE s.kind = ? AND t.source_key = ?
      ORDER BY t.elsewhere, t.removed_at_ms IS NOT NULL,
               t.gone_at_ms IS NOT NULL, t.id
      LIMIT 1
      ''',
          [songKey.substring(0, colon), songKey.substring(colon + 1)],
        )
        .firstOrNull;
    return row?['id'] as int?;
  }

  /// When each device's newest change held here was stamped, by device id:
  /// "Seen 5 minutes ago" on Your devices.
  Map<String, int> deviceLastSeen() => {
    for (final row in _db.select(
      'SELECT device, max(hlc_ms) AS ms FROM sync_changes GROUP BY device',
    ))
      row['device'] as String: row['ms'] as int,
  };

  /// The names the user's devices go by, by device id.
  Map<String, String> deviceNames() => {
    for (final row in _db.select(
      "SELECT DISTINCT key FROM sync_changes WHERE kind = 'device' "
      'ORDER BY key',
    ))
      if (_readable(ChangeKind.device, row['key'] as String)?.value case {
        'name': final String name,
      })
        row['key'] as String: name,
  };

  /// The versions of upload [ref]'s lyrics edited on two devices before
  /// they synced (the edits no other edit replaced), in device order; one
  /// entry when there is no conflict, none when there is no edit.
  List<({String id, List<LyricLine> lines, String? basedOn})>
  lyricsEditVersions(String ref) => [
    for (final head in _editHeads(_Recording.uploadKey(ref)))
      if (head.value case {'body': final Object body} && final Map value)
        (
          id: head.id,
          lines: Lyrics.linesFromJson(jsonEncode(body)),
          basedOn: value['basedOn'] as String?,
        ),
  ];

  /// The winner of the item among the changes this build reads.
  SyncChange? _readable(ChangeKind kind, String key) {
    final row = _db.select(
      'SELECT change FROM sync_changes '
      'WHERE kind = ? AND key = ? AND format <= ? '
      'ORDER BY hlc_ms DESC, hlc_n DESC, device ASC, seq ASC LIMIT 1',
      [kind.name, key, kind.format],
    ).firstOrNull;
    return row == null ? null : SyncChange.parse(row['change'] as String);
  }

  /// The lyrics edits of [key] no other edit names in its `base`, readable
  /// ones only, in device then seq order.
  List<SyncChange> _editHeads(String key) {
    final all = [
      for (final row in _db.select(
        'SELECT change FROM sync_changes '
        "WHERE kind = 'lyricsEdit' AND key = ? AND format <= ? "
        'ORDER BY device, seq',
        [key, ChangeKind.lyricsEdit.format],
      ))
        SyncChange.parse(row['change'] as String),
    ];
    final replaced = {for (final change in all) ...change.base};
    return [
      for (final change in all)
        if (!replaced.contains(change.id)) change,
    ];
  }

  void _apply(ChangeKind kind, String key) {
    if (kind == ChangeKind.lyricsEdit) return _applyEdit(key);
    if (kind == ChangeKind.device) return;
    final winner = _readable(kind, key);
    if (winner == null) return;
    final value = winner.value as Map<String, Object?>?;
    final atMs = winner.atMs;
    switch (kind) {
      case ChangeKind.song:
        if (value == null) return;
        elsewhereSong(
          key,
          artist: value['artist'] as String? ?? '',
          title: value['title'] as String? ?? '',
          album: value['album'] as String?,
          durationSec: value['durationSec'] as int? ?? 0,
        );
      case ChangeKind.play:
        _applyPlay(key, value, device: winner.device);
      case ChangeKind.favorite:
        if (value?['on'] == true) {
          final track = _songRow(key);
          _db.execute(
            'INSERT INTO favorites (track_id, added_at_ms) VALUES (?, ?) '
            'ON CONFLICT (track_id) DO UPDATE SET '
            'added_at_ms = excluded.added_at_ms',
            [track, value!['addedMs'] ?? atMs],
          );
        } else if (trackOfSong(key) case final track?) {
          _db.execute('DELETE FROM favorites WHERE track_id = ?', [track]);
        }
      case ChangeKind.stack:
        _showStack(key);
      case ChangeKind.stackEntry:
        _applyEntry(key, value);
      case ChangeKind.songVersion:
        _applyVersion(key, value, atMs);
      case ChangeKind.lyricsPick:
        final ref = _refOf(key);
        if (value == null) {
          _db.execute('DELETE FROM lyrics_picks WHERE ref = ?', [ref]);
        } else {
          _db.execute(
            'INSERT INTO lyrics_picks (ref, source, picked_at_ms) '
            'VALUES (?, ?, ?) ON CONFLICT (ref) DO UPDATE SET '
            'source = excluded.source, picked_at_ms = excluded.picked_at_ms',
            [ref, value['source'], atMs],
          );
        }
      case ChangeKind.lyricsOffset:
        final (ref, source) = _refAndSource(key);
        if (value == null) {
          _db.execute(
            'DELETE FROM lyrics_offsets WHERE ref = ? AND source = ?',
            [ref, source],
          );
        } else {
          _db.execute(
            'INSERT INTO lyrics_offsets (ref, source, offset_ms, set_at_ms) '
            'VALUES (?, ?, ?, ?) ON CONFLICT (ref, source) DO UPDATE SET '
            'offset_ms = excluded.offset_ms, set_at_ms = excluded.set_at_ms',
            [ref, source, value['offsetMs'], atMs],
          );
        }
      case ChangeKind.lyricsFit:
        final (ref, source) = _refAndSource(key);
        if (value == null) {
          _db.execute('DELETE FROM lyrics_fits WHERE ref = ? AND source = ?', [
            ref,
            source,
          ]);
        } else {
          String? text(Object? json) => json == null ? null : jsonEncode(json);
          _db.execute(
            '''
            INSERT INTO lyrics_fits
              (ref, source, lyrics_hash, audio_bytes, starts, sure_share,
               fitted_at_ms, words, placed, audio_ms)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (ref, source) DO UPDATE SET
              lyrics_hash = excluded.lyrics_hash,
              audio_bytes = excluded.audio_bytes, starts = excluded.starts,
              sure_share = excluded.sure_share,
              fitted_at_ms = excluded.fitted_at_ms,
              words = excluded.words, placed = excluded.placed,
              audio_ms = excluded.audio_ms
            ''',
            [
              ref,
              source,
              value['lyricsHash'],
              value['audioBytes'],
              text(value['starts']),
              value['sureShare'],
              value['fittedMs'],
              text(value['words']),
              text(value['placed']),
              (value['audioMs'] as num?)?.toInt(),
            ],
          );
          _keepFittedText(ref, source, value);
        }
      case ChangeKind.hearLanguage:
        final ref = _refOf(key);
        if (value == null) {
          _db.execute('DELETE FROM hear_languages WHERE ref = ?', [ref]);
        } else {
          _db.execute(
            'INSERT INTO hear_languages (ref, language, chosen_at_ms) '
            'VALUES (?, ?, ?) ON CONFLICT (ref) DO UPDATE SET '
            'language = excluded.language, chosen_at_ms = excluded.chosen_at_ms',
            [ref, value['language'], atMs],
          );
        }
      case ChangeKind.heard:
        _applyHeard(_refOf(key), value);
      case ChangeKind.savedView:
        _applyView(key, value);
      case ChangeKind.lyricsEdit || ChangeKind.device:
        break;
    }
  }

  /// The row a change about [songKey] points at; a song no row shows yet
  /// gets one "not in this library", named by its `song` change when that
  /// is held, else by its key until it comes.
  int _songRow(String songKey) {
    final existing = trackOfSong(songKey);
    if (existing != null) return existing;
    final named = _readable(ChangeKind.song, songKey)?.value;
    return elsewhereSong(
      songKey,
      artist: named is Map ? named['artist'] as String? ?? '' : '',
      title: named is Map ? named['title'] as String? ?? songKey : songKey,
      album: named is Map ? named['album'] as String? : null,
      durationSec: named is Map ? named['durationSec'] as int? ?? 0 : 0,
    );
  }

  static String _refOf(String uploadKey) =>
      uploadKey.startsWith('vk:') ? uploadKey.substring(3) : uploadKey;

  static (String, String) _refAndSource(String key) {
    final slash = key.indexOf('/');
    return (_refOf(key.substring(0, slash)), key.substring(slash + 1));
  }

  /// Puts play [id] as [value] says; [device] is who recorded it, which is
  /// the device that played it (plan 16).
  void _applyPlay(
    String id,
    Map<String, Object?>? value, {
    required String device,
  }) {
    final before =
        _db.select('SELECT track_id FROM history WHERE sync_id = ?', [
              id,
            ]).firstOrNull?['track_id']
            as int?;
    if (before != null) _appliedPlayRows.add(before);
    if (value == null) {
      _db.execute('DELETE FROM history WHERE sync_id = ?', [id]);
      return;
    }
    final track = _songRow(value['song'] as String);
    _appliedPlayRows.add(track);
    final shuffle = switch (value['shuffle']) {
      true => 1,
      false => 0,
      _ => null,
    };
    final args = [
      track,
      value['atMs'],
      value['started'],
      shuffle,
      value['heardMs'],
      value['ended'],
      device,
      id,
    ];
    _db.execute(
      'UPDATE history SET track_id = ?, played_at_ms = ?, started = ?, '
      'shuffle = ?, listened_ms = ?, ended = ?, device = ? WHERE sync_id = ?',
      args,
    );
    if (_db.updatedRows == 0) {
      _db.execute(
        'INSERT INTO history (track_id, played_at_ms, started, shuffle, '
        'listened_ms, ended, device, sync_id) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        args,
      );
    }
  }

  /// The winners of Stack [id]'s entries that keep a song on it.
  List<SyncChange> _liveEntries(String id) => [
    for (final row in _db.select(
      "SELECT DISTINCT key FROM sync_changes WHERE kind = 'stackEntry' "
      "AND json_extract(change, '\$.value.stack') = ? ORDER BY key",
      [id],
    ))
      if (_readable(ChangeKind.stackEntry, row['key'] as String)
          case final entry?
          when entry.value is Map && (entry.value as Map)['stack'] == id)
        entry,
  ];

  /// Makes Stack [id]'s row match the changes held (docs/SYNC-PROTOCOL.md
  /// section 3): shown unless its winner deleted it and no live entry was
  /// added later than that deletion; a Stack shown again has every live
  /// entry. A Stack only entries name yet is shown unnamed until its own
  /// change comes. The result depends only on the changes held, not on
  /// the order they came in. (The app cannot delete a Stack yet.)
  void _showStack(String id) {
    final winner = _readable(ChangeKind.stack, id);
    final value = winner?.value;
    final live = _liveEntries(id);
    final deleted =
        winner != null && (value is! Map || value['deleted'] == true);
    final shown = !deleted || live.any((entry) => entry.hlc > winner.hlc);
    final row =
        _db.select('SELECT id FROM stacks WHERE sync_id = ?', [
              id,
            ]).firstOrNull?['id']
            as int?;
    if (!shown) {
      // Its entries go with it (ON DELETE CASCADE).
      _db.execute('DELETE FROM stacks WHERE sync_id = ?', [id]);
      return;
    }
    if (row != null) {
      if (value is Map) {
        _db.execute(
          'UPDATE stacks SET name = ?, created_at_ms = ? WHERE id = ?',
          [value['name'] ?? '', value['createdMs'] ?? 0, row],
        );
      }
      return;
    }
    final firstAdded = live
        .map((entry) => (entry.value as Map)['addedMs'] as int? ?? 0)
        .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    _db.execute(
      'INSERT INTO stacks (name, created_at_ms, sync_id) VALUES (?, ?, ?)',
      [
        value is Map ? value['name'] ?? '' : '',
        value is Map ? value['createdMs'] ?? 0 : firstAdded ?? 0,
        id,
      ],
    );
    final stackRow = _db.lastInsertRowId;
    for (final entry in live) {
      _putEntry(entry.key, entry.value as Map<String, Object?>, stackRow);
    }
  }

  /// Applies entry [id]'s winner. A shown Stack takes it directly; a Stack
  /// not shown here is worked out again, since an entry added after a
  /// deletion brings the Stack back, and removing such an entry may take
  /// it away again.
  void _applyEntry(String id, Map<String, Object?>? value) {
    if (value == null) {
      _db.execute('DELETE FROM stack_entries WHERE sync_id = ?', [id]);
      final stack =
          _db.select(
                "SELECT json_extract(change, '\$.value.stack') AS stack "
                "FROM sync_changes WHERE kind = 'stackEntry' AND key = ? "
                "AND json_extract(change, '\$.value.stack') IS NOT NULL "
                'LIMIT 1',
                [id],
              ).firstOrNull?['stack']
              as String?;
      if (stack != null) _showStack(stack);
      return;
    }
    final stackId = value['stack'] as String;
    final row =
        _db.select('SELECT id FROM stacks WHERE sync_id = ?', [
              stackId,
            ]).firstOrNull?['id']
            as int?;
    if (row == null) return _showStack(stackId);
    _putEntry(id, value, row);
  }

  void _putEntry(String id, Map<String, Object?> value, int stackRow) {
    final addedMs = value['addedMs'] as int? ?? 0;
    final track = _songRow(value['song'] as String);
    final args = [stackRow, track, addedMs, id];
    _db.execute(
      'UPDATE stack_entries SET stack_id = ?, track_id = ?, added_at_ms = ? '
      'WHERE sync_id = ?',
      args,
    );
    if (_db.updatedRows == 0) {
      _db.execute(
        'INSERT INTO stack_entries (stack_id, track_id, added_at_ms, sync_id) '
        'VALUES (?, ?, ?, ?)',
        args,
      );
    }
  }

  void _applyVersion(String songKey, Map<String, Object?>? value, int atMs) {
    final track = trackOfSong(songKey);
    // A song not in this library plays nowhere here; its pick is applied
    // when VK sync adds the song (_adoptElsewhere).
    if (track == null || isElsewhere(track)) return;
    if (value == null) {
      _db.execute(
        "DELETE FROM song_versions WHERE track_id = ? AND state = 'picked'",
        [track],
      );
      return;
    }
    final own = printedFileOf(track);
    _db.execute(
      '''
      INSERT OR REPLACE INTO song_versions (track_id, state, file_key,
        file_access_key, file_seconds, own_seconds, own_bytes, listed_sec,
        decided_at_ms)
      VALUES (?, 'picked', ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        track,
        value['file'],
        value['access'],
        value['fileSeconds'],
        own?.seconds ?? 0,
        own?.bytes,
        value['listedSec'],
        atMs,
      ],
    );
  }

  void _applyHeard(String ref, Map<String, Object?>? value) {
    if (value == null) {
      _db.execute('DELETE FROM heard_lyrics WHERE ref = ?', [ref]);
      return;
    }
    String? text(Object? json) => json == null ? null : jsonEncode(json);
    _db.execute(
      '''
      INSERT OR REPLACE INTO heard_lyrics
        (ref, outcome, body, words, model, language, confidence,
         ru_confidence, rough, word_count, loud_s, audio_bytes, bundles,
         heard_at_ms, asked_language)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        ref,
        value['outcome'],
        text(value['body']),
        text(value['words']),
        value['model'],
        value['language'],
        value['confidence'],
        value['ruConfidence'],
        value['rough'] == true ? 1 : 0,
        value['wordCount'],
        value['loudS'],
        value['audioBytes'],
        value['bundles'],
        value['heardMs'],
        value['askedLanguage'],
      ],
    );
  }

  /// Shows the later of the edits' heads as the newest save; the undo
  /// steps already here stay.
  void _applyEdit(String key) {
    final heads = _editHeads(key);
    if (heads.isEmpty) return;
    final shown = heads.reduce(
      (a, b) =>
          b.hlc > a.hlc || (b.hlc == a.hlc && b.device.compareTo(a.device) < 0)
          ? b
          : a,
    );
    final ref = _refOf(key);
    final value = shown.value;
    if (value is! Map || value['body'] == null) {
      _db.execute('DELETE FROM lyrics_edits WHERE ref = ?', [ref]);
      return;
    }
    final body = jsonEncode(value['body']);
    final current = _db.select(
      'SELECT body, based_on FROM lyrics_edits WHERE ref = ? '
      'ORDER BY seq DESC LIMIT 1',
      [ref],
    ).firstOrNull;
    if (current != null &&
        jsonEncode(jsonDecode(current['body'] as String)) == body &&
        current['based_on'] == value['basedOn']) {
      return;
    }
    _db.execute(
      'INSERT INTO lyrics_edits (ref, seq, body, based_on, saved_at_ms) '
      'VALUES (?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM lyrics_edits '
      'WHERE ref = ?), ?, ?, ?)',
      [ref, ref, body, value['basedOn'], shown.atMs],
    );
    _db.execute(
      'DELETE FROM lyrics_edits WHERE ref = ? AND seq NOT IN '
      '(SELECT seq FROM lyrics_edits WHERE ref = ? '
      'ORDER BY seq DESC LIMIT ?)',
      [ref, ref, lyricsEditsKept],
    );
  }

  /// Puts the view into the kept list (or takes it out), listed by
  /// creation time; the views place reads the list again (E1).
  void _applyView(String id, Map<String, Object?>? value) {
    const key = savedViewsSetting;
    List<Object?> views;
    try {
      final json = jsonDecode(readSetting(key) ?? '[]');
      views = json is List ? json : [];
    } on FormatException {
      views = [];
    }
    views = [
      for (final view in views)
        if (view is! Map || savedViewSyncId(view.cast()) != id) view,
      ?value,
    ];
    int created(Object? view) =>
        view is Map ? view['createdMs'] as int? ?? 0 : 0;
    views.sort((a, b) => created(a).compareTo(created(b)));
    writeSetting(key, jsonEncode(views));
  }
}
