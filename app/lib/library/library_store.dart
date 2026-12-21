import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../devices/change_log.dart';
import '../devices/hybrid_clock.dart';
import '../devices/sync_change.dart';
import '../devices/sync_ids.dart';
import '../devices/sync_snapshot.dart';
import '../lyrics/fitted_lines.dart' show StoredFit, lyricsHashOf;
import '../lyrics/heard_lyrics.dart';
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_edit.dart';
import '../playback/mp3_length.dart' show FileFacts, otherRecordingSeconds;

import 'artist_credit.dart';
import 'file_print.dart';
import 'library_records.dart';
import 'library_schema.dart';
import 'day_range.dart';
import 'merge_plan.dart';
import 'play_stats.dart';
import 'same_song.dart';
import 'song_version.dart';
import 'track.dart';
import 'upload_ref.dart';

export 'library_records.dart';
export 'library_schema.dart'
    show NewerLibraryException, resolveAudioPath, sourceColorCount;
export '../devices/change_log.dart' show DeviceIdentity, RecordingStart;

part 'library_store_devices.dart';

/// A song to add or update, before it has a library id.
class NewTrack {
  const NewTrack({
    required this.artist,
    required this.title,
    required this.durationSec,
    required this.addedAt,
    required this.sourceKey,
    this.album,
    this.accessKey,
    this.coverUrl,
    this.coverLargeUrl,
    this.coverMidUrl,
    this.coverFullUrl,
    this.tint,
    this.vkTrackId,
    this.vkAlbumKey,
    this.vkAlbumAccessKey,
    this.artists = const [],
  });

  final String artist;
  final String title;
  final String? album;
  final int durationSec;

  /// When the song was added to its source library, Unix seconds.
  final int addedAt;

  /// Id inside the source, unique per source.
  final String sourceKey;
  final String? accessKey;
  final String? coverUrl;
  final String? coverLargeUrl;
  final String? coverMidUrl;
  final String? coverFullUrl;
  final int? tint;

  /// VK's id of the recording, for finding the song in other accounts.
  final int? vkTrackId;

  /// The VK album the song is from, "ownerId_albumId", and the key VK needs
  /// to list that album's songs.
  final String? vkAlbumKey;
  final String? vkAlbumAccessKey;

  /// The artists VK names on the song (plan 09), main ones first.
  final List<ArtistCredit> artists;

  /// This song with other cover links.
  NewTrack withCovers({
    required String? coverUrl,
    required String? coverLargeUrl,
    required String? coverMidUrl,
    required String? coverFullUrl,
  }) => NewTrack(
    artist: artist,
    title: title,
    album: album,
    durationSec: durationSec,
    addedAt: addedAt,
    sourceKey: sourceKey,
    accessKey: accessKey,
    coverUrl: coverUrl,
    coverLargeUrl: coverLargeUrl,
    coverMidUrl: coverMidUrl,
    coverFullUrl: coverFullUrl,
    tint: tint,
    vkTrackId: vkTrackId,
    vkAlbumKey: vkAlbumKey,
    vkAlbumAccessKey: vkAlbumAccessKey,
    artists: artists,
  );

  /// The account's own copy of this found song, as the add answered: the
  /// same song under [newKey], added at [addedAt] (Unix seconds). Its access
  /// key is left empty: the copy has a key of its own that VK gives only on
  /// the next read, and the account's own songs play without one. The next
  /// sync fills in VK's key and date on the same row.
  NewTrack asAddedCopy(String newKey, {required int addedAt}) => NewTrack(
    artist: artist,
    title: title,
    album: album,
    durationSec: durationSec,
    addedAt: addedAt,
    sourceKey: newKey,
    coverUrl: coverUrl,
    coverLargeUrl: coverLargeUrl,
    coverMidUrl: coverMidUrl,
    coverFullUrl: coverFullUrl,
    tint: tint,
    vkTrackId: vkTrackId,
    vkAlbumKey: vkAlbumKey,
    vkAlbumAccessKey: vkAlbumAccessKey,
    artists: artists,
  );
}

/// The library database.
///
/// SQLite calls are synchronous; at 10,000 songs every query here takes a few
/// milliseconds, so the UI thread calls them directly.
class LibraryStore implements PlayLog, PlayStatsSource, LyricsEditStore {
  LibraryStore._(this._db);

  /// Opens (and if needed creates or upgrades) the library at [path].
  /// Pass ':memory:' for tests. Relative audio paths are resolved against
  /// the folder of [path].
  factory LibraryStore.open(String path) {
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA foreign_keys = ON');
      // The background sync writes through its own connection; wait for it
      // instead of failing with "database is locked".
      db.execute('PRAGMA busy_timeout = 5000');
      migrateLibrary(db, dataDir: path == ':memory:' ? null : p.dirname(path));
    } catch (_) {
      db.close();
      rethrow;
    }
    return LibraryStore._(db);
  }

  final Database _db;

  /// The change log of "Your devices" (plan 15): the write paths of synced
  /// items record their edits here while sync is on.
  late final changes = ChangeLog(_db);

  /// Received items the merge could not write (LibraryMerge.unappliedItems).
  final _unappliedItems = <String>{};

  /// Kinds of received items applied since the sync round cleared it
  /// (LibraryDevices.appliedKinds), so the app reloads only what they touch.
  final _appliedKinds = <ChangeKind>{};

  /// Rows whose plays received items added, moved or deleted since then.
  final _appliedPlayRows = <int>{};

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  /// [_transaction], for tests.
  T transactionForTest<T>(T Function() body) => _transaction(body);

  /// Runs [body] in one transaction, or inside the one already open. The
  /// write lock is taken at once: the background sync writes through its
  /// own connection, and in WAL mode a transaction that read first and then
  /// writes after that connection committed fails at once (SQLITE_BUSY_
  /// SNAPSHOT, no busy wait), so a path that reads before it writes (as
  /// the recording of a change does) would lose the user's edit.
  T _transaction<T>(T Function() body) {
    if (!_db.autocommit) return body();
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  // Sources.

  /// The library id of the source [kind] + [account], created if missing.
  ///
  /// A VK source carried over from the speed-gate library has no account; the
  /// first account asked for takes it over, with its songs. An account removed
  /// earlier comes back with what stayed of its songs.
  int ensureSource(
    TrackSource kind, {
    required String? account,
    required String name,
  }) {
    final existing = _db.select(
      'SELECT id FROM sources WHERE kind = ? AND account IS ?',
      [kind.name, account],
    );
    if (existing.isNotEmpty) {
      final id = existing.first['id'] as int;
      _db.execute('UPDATE sources SET removed_at_ms = NULL WHERE id = ?', [id]);
      return id;
    }
    if (account != null) {
      final unclaimed = _db.select(
        'SELECT id FROM sources WHERE kind = ? AND account IS NULL',
        [kind.name],
      );
      if (unclaimed.isNotEmpty) {
        final id = unclaimed.first['id'] as int;
        _db.execute('UPDATE sources SET account = ? WHERE id = ?', [
          account,
          id,
        ]);
        return id;
      }
    }
    _db.execute(
      'INSERT INTO sources (kind, account, name, color) VALUES (?, ?, ?, ?)',
      [kind.name, account, name, _freeColor()],
    );
    return _db.lastInsertRowId;
  }

  /// The lowest color slot no source uses; with every slot taken they repeat.
  int _freeColor() {
    final used = _db
        .select('SELECT color FROM sources WHERE removed_at_ms IS NULL')
        .map((row) => row['color'] as int?)
        .nonNulls
        .toList();
    for (var slot = 1; slot <= sourceColorCount; slot++) {
      if (!used.contains(slot)) return slot;
    }
    return used.length % sourceColorCount + 1;
  }

  /// All sources with their song counts and last sync result. Removed accounts
  /// are left out, though songs of theirs may stay in History or Stacks.
  List<SourceInfo> sources() {
    final rows = _db.select('''
      SELECT s.id, s.kind, s.account, s.name, s.color, s.last_sync_at_ms,
             s.last_sync_error,
             count(t.id) AS songs, count(t.gone_at_ms) AS gone
      FROM sources s
      LEFT JOIN tracks t ON t.source_id = s.id AND t.removed_at_ms IS NULL
      WHERE s.removed_at_ms IS NULL
      GROUP BY s.id ORDER BY s.id
    ''');
    return [
      for (final row in rows)
        SourceInfo(
          id: row['id'] as int,
          kind: TrackSource.values.byName(row['kind'] as String),
          account: row['account'] as String?,
          name: row['name'] as String,
          color: row['color'] as int? ?? 1,
          lastSyncAtMs: row['last_sync_at_ms'] as int?,
          lastSyncError: row['last_sync_error'] as String?,
          songCount: row['songs'] as int,
          goneCount: row['gone'] as int,
        ),
    ];
  }

  /// Gives [sourceId] the name the user chose.
  void renameSource(int sourceId, String name) =>
      _db.execute('UPDATE sources SET name = ? WHERE id = ?', [name, sourceId]);

  /// Replaces the name of [sourceId] if it still is [placeholder], so a name
  /// the user chose stays.
  void nameSource(int sourceId, String name, {required String placeholder}) =>
      _db.execute('UPDATE sources SET name = ? WHERE id = ? AND name = ?', [
        name,
        sourceId,
        placeholder,
      ]);

  /// Gives [sourceId] the color slot [color].
  void setSourceColor(int sourceId, int color) => _db.execute(
    'UPDATE sources SET color = ? WHERE id = ?',
    [color, sourceId],
  );

  /// Takes the account of [sourceId] out of the library. Its songs leave the
  /// lists, except what the user made of them: a song in History, on a Stack or
  /// stored stays, marked gone, unless another account's copy takes its place.
  /// Returns stored audio that no row points at any more, for the caller to
  /// delete.
  List<String> removeSource(int sourceId) => _transaction(() {
    final unused = <String>[];
    final merged = _db.select(
      'SELECT DISTINCT t.id FROM tracks t '
      'JOIN tracks c ON c.same_as = t.id WHERE t.source_id = ?',
      [sourceId],
    );
    for (final row in merged) {
      final id = row['id'] as int;
      final heir =
          _db.select('SELECT min(id) AS id FROM tracks WHERE same_as = ?', [
                id,
              ]).first['id']
              as int;
      _db.execute('UPDATE tracks SET same_as = NULL WHERE id = ?', [heir]);
      _db.execute('UPDATE tracks SET same_as = ? WHERE same_as = ?', [
        heir,
        id,
      ]);
      final file = _moveReferences(id, heir);
      if (file != null) unused.add(file);
    }
    _db.execute(
      '''
      DELETE FROM tracks WHERE source_id = ?
        AND id NOT IN (SELECT track_id FROM history)
        AND id NOT IN (SELECT track_id FROM stack_entries)
        AND id NOT IN (SELECT track_id FROM audio_files)
        AND id NOT IN (SELECT track_id FROM favorites)
      ''',
      [sourceId],
    );
    final now = _now();
    _db.execute(
      'UPDATE tracks SET gone_at_ms = coalesce(gone_at_ms, ?) '
      'WHERE source_id = ?',
      [now, sourceId],
    );
    final left = _db.select(
      'SELECT 1 FROM tracks WHERE source_id = ? LIMIT 1',
      [sourceId],
    );
    if (left.isEmpty) {
      _db.execute('DELETE FROM sources WHERE id = ?', [sourceId]);
    } else {
      _db.execute('UPDATE sources SET removed_at_ms = ? WHERE id = ?', [
        now,
        sourceId,
      ]);
    }
    return unused;
  });

  /// Makes History, Stacks, Favorites and stored audio of row [from] point at
  /// row [to]. A favorite on both keeps the earlier date. When both have
  /// stored audio, [to]'s stays, kept if either was a download, and the path
  /// of [from]'s file is returned.
  String? _moveReferences(int from, int to) {
    _forgetVersion(from);
    _db.execute(
      'INSERT INTO favorites (track_id, added_at_ms) '
      'SELECT ?, added_at_ms FROM favorites WHERE track_id = ? '
      'ON CONFLICT (track_id) DO UPDATE SET '
      'added_at_ms = min(added_at_ms, excluded.added_at_ms)',
      [to, from],
    );
    _db.execute('DELETE FROM favorites WHERE track_id = ?', [from]);
    _db.execute('UPDATE history SET track_id = ? WHERE track_id = ?', [
      to,
      from,
    ]);
    _db.execute('UPDATE stack_entries SET track_id = ? WHERE track_id = ?', [
      to,
      from,
    ]);
    final audio = _db.select(
      'SELECT path, pinned FROM audio_files WHERE track_id = ?',
      [from],
    );
    if (audio.isEmpty) return null;
    final theirs = _db.select(
      'SELECT path FROM audio_files WHERE track_id = ?',
      [to],
    );
    if (theirs.isEmpty) {
      _db.execute('UPDATE audio_files SET track_id = ? WHERE track_id = ?', [
        to,
        from,
      ]);
      return null;
    }
    _db.execute(
      'UPDATE audio_files SET pinned = max(pinned, ?) WHERE track_id = ?',
      [audio.first['pinned'], to],
    );
    _db.execute('DELETE FROM audio_files WHERE track_id = ?', [from]);
    final path = audio.first['path'] as String;
    return path == theirs.first['path'] ? null : path;
  }

  /// Forgets the version chosen for row [from] when it hands over to another
  /// row: that row has its own file, checked again when it plays.
  void _forgetVersion(int from) {
    _db.execute('DELETE FROM song_versions WHERE track_id = ?', [from]);
    _db.execute('DELETE FROM found_versions WHERE track_id = ?', [from]);
    _db.execute('DELETE FROM version_searches WHERE track_id = ?', [from]);
  }

  // Merging songs of several accounts (Stage L).

  /// The setting that also merges likely copies, "on" or unset.
  static const mergeLikelySetting = 'library.mergeLikely';

  /// Whether copies are also merged by the likely rule (see [planMerges]).
  /// Off by default: only the same file makes one row.
  bool get mergeLikely => readSetting(mergeLikelySetting) == 'on';

  /// How long the print of a file is trusted: VK can swap a song's file
  /// (Stage K). A song VK gave no file for is asked about again sooner.
  static const printLifetime = Duration(days: 7);
  static const noFilePrintLifetime = Duration(days: 1);

  /// The VK rows of the accounts in the library, in id order, as the merge
  /// sees them, each with its access key. A print read for another listed
  /// length counts as not read.
  List<(MergeRow, String?)> _mergeRows() => [
    for (final row in _db.select('''
      SELECT t.id, t.source_id, t.source_key, t.access_key, t.artist, t.title,
             t.duration_sec, t.vk_track_id, t.same_as, t.same_likely,
             p.listed_sec, p.bytes, p.sample, p.seconds
      FROM tracks t
      JOIN sources s ON s.id = t.source_id
      LEFT JOIN vk_file_prints p ON p.track_id = t.id
      WHERE s.kind = 'vk' AND s.removed_at_ms IS NULL
      ORDER BY t.id
    '''))
      (
        MergeRow(
          SongRow(
            id: row['id'] as int,
            sourceId: row['source_id'] as int,
            sourceKey: row['source_key'] as String,
            text: songMatchText(
              row['artist'] as String,
              row['title'] as String,
            ),
            seconds: row['duration_sec'] as int,
            vkTrackId: row['vk_track_id'] as int?,
            sameAs: row['same_as'] as int?,
          ),
          print: _printOf(row),
          likely: row['same_likely'] == 1,
        ),
        row['access_key'] as String?,
      ),
  ];

  /// The stored print in [row] of [_mergeRows]; null when there is none or
  /// it was read when VK listed another length.
  static FilePrint? _printOf(Row row) {
    if (row['listed_sec'] != row['duration_sec']) return null;
    final (bytes, sample) = (row['bytes'] as int?, row['sample'] as int?);
    if (bytes == null || sample == null) return const FilePrint.noFile();
    return FilePrint(
      bytes: bytes,
      sample: sample,
      seconds: (row['seconds'] as num?)?.toDouble(),
    );
  }

  /// The rows whose VK file the sync should print now: rows that may be
  /// one song with a row of another account (see [rowsToPrint]) and have no
  /// print, or an old one, or one read for another listed length.
  List<PrintRequest> printsToRead({int? nowMs}) {
    final rows = _mergeRows();
    if ({for (final (row, _) in rows) row.song.sourceId}.length < 2) {
      return const [];
    }
    final wanted = rowsToPrint([for (final (row, _) in rows) row.song]);
    final now = nowMs ?? _now();
    final fresh = {
      for (final row in _db.select(
        'SELECT track_id, bytes, checked_at_ms FROM vk_file_prints',
      ))
        row['track_id'] as int:
            now - (row['checked_at_ms'] as int) <
            (row['bytes'] == null ? noFilePrintLifetime : printLifetime)
                .inMilliseconds,
    };
    return [
      for (final (row, accessKey) in rows)
        if (wanted.contains(row.id) &&
            (row.print == null || fresh[row.id] != true))
          (
            trackId: row.id,
            sourceId: row.song.sourceId,
            sourceKey: row.song.sourceKey,
            accessKey: accessKey,
          ),
    ];
  }

  /// Stores the prints read for rows, by row id, each with the length its
  /// row lists now.
  void savePrints(Map<int, FilePrint> prints, {int? atMs}) {
    if (prints.isEmpty) return;
    final at = atMs ?? _now();
    final save = _db.prepare('''
      INSERT INTO vk_file_prints
        (track_id, listed_sec, bytes, sample, seconds, checked_at_ms)
      SELECT id, duration_sec, ?, ?, ?, ? FROM tracks WHERE id = ?
      ON CONFLICT (track_id) DO UPDATE SET
        listed_sec = excluded.listed_sec,
        bytes = excluded.bytes,
        sample = excluded.sample,
        seconds = excluded.seconds,
        checked_at_ms = excluded.checked_at_ms
    ''');
    try {
      _transaction(() {
        for (final MapEntry(key: id, value: print) in prints.entries) {
          save.execute([print.bytes, print.sample, print.seconds, at, id]);
        }
      });
    } finally {
      save.close();
    }
  }

  // Checking every song's file (Stage M2).

  /// The listed VK songs whose file the background check reads now: every
  /// listed, not gone row of an account in the library with no print, an
  /// old one (see [printLifetime]) or one read for another listed length.
  /// Newest added first, as the songs most likely played soon.
  List<PrintRequest> filesToCheck({int? nowMs}) {
    final now = nowMs ?? _now();
    return [
      for (final row in _db.select(
        '''
        SELECT t.id, t.source_id, t.source_key, t.access_key
        FROM tracks t
        JOIN sources s ON s.id = t.source_id
        LEFT JOIN vk_file_prints p ON p.track_id = t.id
        WHERE s.kind = 'vk' AND s.removed_at_ms IS NULL
          AND t.same_as IS NULL AND t.gone_at_ms IS NULL
          AND (p.track_id IS NULL
            OR p.listed_sec != t.duration_sec
            OR p.checked_at_ms <= ? - CASE WHEN p.bytes IS NULL
                                      THEN ? ELSE ? END)
        ORDER BY t.added_at DESC, t.id
        ''',
        [now, noFilePrintLifetime.inMilliseconds, printLifetime.inMilliseconds],
      ))
        (
          trackId: row['id'] as int,
          sourceId: row['source_id'] as int,
          sourceKey: row['source_key'] as String,
          accessKey: row['access_key'] as String?,
        ),
    ];
  }

  /// The listed VK songs whose stored print plays more than 3 s off the
  /// listed length and that have no version chosen for that length: the
  /// background check searches VK for their uploads.
  List<SwappedSong> swappedToDecide() {
    final rows = _db.select(
      '''
      SELECT t.id, t.source_id, t.source_key, t.access_key, t.artist,
             t.title, t.duration_sec, t.vk_track_id, p.seconds, p.bytes
      FROM tracks t
      JOIN sources s ON s.id = t.source_id
      JOIN vk_file_prints p
        ON p.track_id = t.id AND p.listed_sec = t.duration_sec
      LEFT JOIN song_versions v
        ON v.track_id = t.id AND v.listed_sec = t.duration_sec
      WHERE s.kind = 'vk' AND s.removed_at_ms IS NULL
        AND t.same_as IS NULL AND t.gone_at_ms IS NULL
        AND p.seconds IS NOT NULL AND abs(p.seconds - t.duration_sec) > ?
        AND v.track_id IS NULL
      ORDER BY t.added_at DESC, t.id
      ''',
      [otherRecordingSeconds],
    );
    final copies = _db.prepare(
      'SELECT source_key FROM tracks WHERE same_as = ?',
    );
    try {
      return [
        for (final row in rows)
          SwappedSong(
            trackId: row['id'] as int,
            sourceId: row['source_id'] as int,
            sourceKey: row['source_key'] as String,
            accessKey: row['access_key'] as String?,
            artist: row['artist'] as String,
            title: row['title'] as String,
            listedSec: row['duration_sec'] as int,
            vkTrackId: row['vk_track_id'] as int?,
            ownSeconds: (row['seconds'] as num).toDouble(),
            ownBytes: row['bytes'] as int?,
            ownKeys: {
              row['source_key'] as String,
              for (final copy in copies.select([row['id']]))
                copy['source_key'] as String,
            },
          ),
      ];
    } finally {
      copies.close();
    }
  }

  /// Forgets the automatic choices (suggested or none) of songs whose
  /// stored print now plays within 3 s of the listed length: VK gave the
  /// listed recording back. A version the user picked stays. Returns how
  /// many were forgotten.
  int forgetFixedChoices() {
    _db.execute(
      '''
      DELETE FROM song_versions
      WHERE state != 'picked' AND track_id IN (
        SELECT t.id FROM tracks t
        JOIN vk_file_prints p
          ON p.track_id = t.id AND p.listed_sec = t.duration_sec
        WHERE p.seconds IS NOT NULL
          AND abs(p.seconds - t.duration_sec) <= ?)
      ''',
      [otherRecordingSeconds],
    );
    return _db.updatedRows;
  }

  /// Makes the stored merges of songs that several accounts share what
  /// [planMerges] decides now: new copies join their listed row, and copies
  /// whose rule no longer holds are listed on their own again (what had
  /// moved to their listed row stays there). Does nothing with fewer than
  /// two accounts. Needs no network: it reads the stored prints.
  MergeResult mergeSameSongs() {
    final rows = [for (final (row, _) in _mergeRows()) row];
    if ({for (final row in rows) row.song.sourceId}.length < 2) {
      return const MergeResult(0, []);
    }
    final plan = planMerges(rows, mergeLikely: mergeLikely);
    final changed = [
      for (final row in rows)
        if (plan.copies[row.id] != row.song.sameAs ||
            plan.likely.contains(row.id) != row.likely)
          row,
    ];
    if (changed.isEmpty) return const MergeResult(0, []);
    return _transaction(() {
      final unused = <String>[];
      var merged = 0;
      var unmerged = 0;
      for (final row in changed) {
        final listed = plan.copies[row.id];
        _db.execute(
          'UPDATE tracks SET same_as = ?, same_likely = ? WHERE id = ?',
          [listed, plan.likely.contains(row.id) ? 1 : 0, row.id],
        );
        if (listed == null) {
          unmerged++;
        } else if (listed != row.song.sameAs) {
          merged++;
          final file = _moveReferences(row.id, listed);
          if (file != null) unused.add(file);
        }
      }
      // A copy kept from a removed account points at its listed row, which
      // may have become a copy itself just now.
      _db.execute('''
        UPDATE tracks SET same_as =
          (SELECT h.same_as FROM tracks h WHERE h.id = tracks.same_as)
        WHERE same_as IN (SELECT id FROM tracks WHERE same_as IS NOT NULL)
      ''');
      return MergeResult(
        merged,
        unused,
        unmerged: unmerged,
        marked: changed.length - merged - unmerged,
      );
    });
  }

  /// Records how the last sync of [sourceId] ended; null [error] is success.
  void recordSync(int sourceId, {String? error, int? atMs}) => _db.execute(
    'UPDATE sources SET last_sync_at_ms = ?, last_sync_error = ? WHERE id = ?',
    [atMs ?? _now(), error, sourceId],
  );

  // Songs.

  /// Number of songs in the library.
  int count() =>
      _db.select('SELECT count(*) AS n FROM tracks').first['n'] as int;

  /// Adds songs of [sourceId], or updates songs already present (same source
  /// and key). An updated song is no longer marked gone. Returns library ids
  /// in input order. Runs in one transaction.
  List<int> upsertAll(int sourceId, Iterable<NewTrack> tracks) =>
      upsertTracks(sourceId, tracks).ids;

  /// Like [upsertAll], and also tells which songs were added or changed.
  ///
  /// A song whose stored fields already match is not written again, so a
  /// sync that finds nothing new leaves the database untouched.
  UpsertResult upsertTracks(int sourceId, Iterable<NewTrack> tracks) {
    // The WHERE clause skips the update when nothing differs; RETURNING then
    // yields no row and the id is looked up instead.
    final upsert = _db.prepare('''
      INSERT INTO tracks (source_id, source_key, access_key, artist, title,
                          album, duration_sec, added_at, cover_url,
                          cover_large_url, cover_mid_url, cover_full_url, tint,
                          vk_track_id, vk_album_key, vk_album_access_key)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (source_id, source_key) DO UPDATE SET
        access_key = excluded.access_key,
        artist = excluded.artist,
        title = excluded.title,
        album = excluded.album,
        duration_sec = excluded.duration_sec,
        added_at = excluded.added_at,
        cover_url = excluded.cover_url,
        cover_large_url = excluded.cover_large_url,
        cover_mid_url = excluded.cover_mid_url,
        cover_full_url = excluded.cover_full_url,
        tint = excluded.tint,
        vk_album_key = excluded.vk_album_key,
        vk_album_access_key = excluded.vk_album_access_key,
        gone_at_ms = NULL
      WHERE tracks.access_key IS NOT excluded.access_key
         OR tracks.artist IS NOT excluded.artist
         OR tracks.title IS NOT excluded.title
         OR tracks.album IS NOT excluded.album
         OR tracks.duration_sec IS NOT excluded.duration_sec
         OR tracks.added_at IS NOT excluded.added_at
         OR tracks.cover_url IS NOT excluded.cover_url
         OR tracks.cover_large_url IS NOT excluded.cover_large_url
         OR tracks.cover_mid_url IS NOT excluded.cover_mid_url
         OR tracks.cover_full_url IS NOT excluded.cover_full_url
         OR tracks.tint IS NOT excluded.tint
         OR tracks.gone_at_ms IS NOT NULL
      RETURNING id
    ''');
    final findId = _db.prepare(
      'SELECT id FROM tracks WHERE source_id = ? AND source_key = ?',
    );
    final credits = _ArtistCreditWriter(_db);
    try {
      return _transaction(() {
        final ids = <int>[];
        final changedIds = <int>[];
        var creditsChanged = false;
        for (final track in tracks) {
          final written = upsert.select([
            sourceId,
            track.sourceKey,
            track.accessKey,
            track.artist,
            track.title,
            track.album,
            track.durationSec,
            track.addedAt,
            track.coverUrl,
            track.coverLargeUrl,
            track.coverMidUrl,
            track.coverFullUrl,
            track.tint,
            track.vkTrackId,
            track.vkAlbumKey,
            track.vkAlbumAccessKey,
          ]);
          final int id;
          if (written.isNotEmpty) {
            id = written.first['id'] as int;
            changedIds.add(id);
          } else {
            id = findId.select([sourceId, track.sourceKey]).first['id'] as int;
          }
          ids.add(id);
          // Written for every row, unchanged songs too: the first sync after
          // the upgrade to version 15 fills the artists in this way (R1).
          if (credits.write(id, track.artists)) creditsChanged = true;
        }
        _recordRenames(changedIds);
        _adoptElsewhere(sourceId);
        return UpsertResult(ids, changedIds, creditsChanged: creditsChanged);
      });
    } finally {
      upsert.close();
      findId.close();
      credits.close();
    }
  }

  /// The artists VK names on each row that has any (plan 09), by library
  /// row id, copies included, in VK's order: main artists, then featured.
  Map<int, List<ArtistCredit>> artistCredits() {
    final byRow = <int, List<ArtistCredit>>{};
    for (final row in _db.select(
      'SELECT track_id, vk_artist_id, name, domain, featured '
      'FROM track_artists ORDER BY track_id, position',
    )) {
      (byRow[row['track_id'] as int] ??= []).add(
        ArtistCredit(
          vkId: row['vk_artist_id'] as String,
          name: row['name'] as String,
          domain: row['domain'] as String?,
          featured: row['featured'] == 1,
        ),
      );
    }
    return byRow;
  }

  /// The artists of each listed song (plan 09, review R9), by the listed
  /// row's id: one row's credits, never a mix of rows, so a likely merge of
  /// two different recordings cannot give a song both artists. The row is
  /// the song's own when it is not removed and has credits, else its copy
  /// merged for certain, else a likely copy; the oldest row first among
  /// equals. Removed rows give none. Read again after every change, so a
  /// removal, a promotion or an unmerge shows on the next index.
  Map<int, List<ArtistCredit>> songArtistCredits() {
    final rows = <int, List<ArtistCredit>>{};
    final rankOf = <int, int>{};
    final listedOf = <int, int>{};
    for (final row in _db.select('''
      SELECT a.track_id, a.vk_artist_id, a.name, a.domain, a.featured,
             t.same_as, t.same_likely
      FROM track_artists a JOIN tracks t ON t.id = a.track_id
      WHERE t.removed_at_ms IS NULL
      ORDER BY a.track_id, a.position
    ''')) {
      final id = row['track_id'] as int;
      final sameAs = row['same_as'] as int?;
      listedOf[id] = sameAs ?? id;
      rankOf[id] = sameAs == null
          ? 0
          : row['same_likely'] == 1
          ? 2
          : 1;
      (rows[id] ??= []).add(
        ArtistCredit(
          vkId: row['vk_artist_id'] as String,
          name: row['name'] as String,
          domain: row['domain'] as String?,
          featured: row['featured'] == 1,
        ),
      );
    }
    final chosen = <int, int>{};
    for (final id in rows.keys) {
      final listed = listedOf[id]!;
      final best = chosen[listed];
      if (best == null || rankOf[id]! < rankOf[best]!) chosen[listed] = id;
    }
    return {
      for (final MapEntry(key: listed, value: id) in chosen.entries)
        listed: rows[id]!,
    };
  }

  /// How long a VK artist's photo, or the word that it has none, is kept
  /// before it is asked again (plan 09, B1 point 4).
  static const artistPhotoLifetime = Duration(days: 30);

  /// The stored photos of VK artists by artist id: small (about 135 px)
  /// and large (about 270 px) links, both null when VK had none, and when
  /// that was read.
  Map<String, StoredArtistPhoto> artistPhotos() => {
    for (final row in _db.select(
      'SELECT vk_artist_id, small_url, large_url, fetched_at_ms, missing '
      'FROM artist_photos',
    ))
      row['vk_artist_id'] as String: (
        small: row['missing'] == 1 ? null : row['small_url'] as String?,
        large: row['missing'] == 1 ? null : row['large_url'] as String?,
        fetchedAtMs: row['fetched_at_ms'] as int,
      ),
  };

  /// Stores what one photo lookup gave for each artist id of [photos]: its
  /// links, or null when VK has no photo for it. An artist whose lookup
  /// failed is not in [photos] and keeps what it had.
  void saveArtistPhotos(
    Map<String, ({String small, String large})?> photos, {
    int? atMs,
  }) {
    if (photos.isEmpty) return;
    final at = atMs ?? _now();
    final upsert = _db.prepare('''
      INSERT INTO artist_photos
        (vk_artist_id, small_url, large_url, fetched_at_ms, missing)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT (vk_artist_id) DO UPDATE SET
        small_url = excluded.small_url, large_url = excluded.large_url,
        fetched_at_ms = excluded.fetched_at_ms, missing = excluded.missing
    ''');
    try {
      _transaction(() {
        for (final MapEntry(key: id, value: photo) in photos.entries) {
          upsert.execute([
            id,
            photo?.small,
            photo?.large,
            at,
            if (photo == null) 1 else 0,
          ]);
        }
      });
    } finally {
      upsert.close();
    }
  }

  /// The lyrics stored for the song [ref] at [source] (plan 10): found
  /// lyrics, the word that the source has none, or null when never asked.
  StoredLyrics? lyricsOf(String source, String ref) {
    final row = _db.select(
      'SELECT found, body, md5, fetched_at_ms, meta FROM lyrics '
      'WHERE source = ? AND ref = ?',
      [source, ref],
    ).firstOrNull;
    if (row == null) return null;
    final body = row['body'] as String?;
    return (
      lyrics: row['found'] == 1 && body != null
          ? Lyrics(source: source, lines: Lyrics.linesFromJson(body))
          : null,
      md5: row['md5'] as String?,
      fetchedAtMs: row['fetched_at_ms'] as int,
      meta: row['meta'] as String?,
    );
  }

  /// Stores what [source] answered for the song [ref]: its [lyrics], or
  /// null when it has none.
  void saveLyrics(
    String source,
    String ref,
    Lyrics? lyrics, {
    String? md5,
    String? meta,
    int? atMs,
  }) {
    _db.execute(
      '''
      INSERT INTO lyrics
        (source, ref, found, timed, body, md5, fetched_at_ms, meta)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (source, ref) DO UPDATE SET
        found = excluded.found, timed = excluded.timed, body = excluded.body,
        md5 = excluded.md5, fetched_at_ms = excluded.fetched_at_ms,
        meta = excluded.meta
    ''',
      [
        source,
        ref,
        if (lyrics == null) 0 else 1,
        if (lyrics?.timed ?? false) 1 else 0,
        lyrics?.linesToJson(),
        md5,
        atMs ?? _now(),
        meta,
      ],
    );
  }

  /// The source whose lyrics the user chose for the song [ref] (plan 10,
  /// E2), or null for the automatic pick.
  String? lyricsPickOf(String ref) =>
      _db.select('SELECT source FROM lyrics_picks WHERE ref = ?', [
            ref,
          ]).firstOrNull?['source']
          as String?;

  /// Keeps [source] as the lyrics to show for the song [ref]; null goes
  /// back to the automatic pick.
  void saveLyricsPick(String ref, String? source) => _recorded(
    ChangeKind.lyricsPick,
    _Recording.uploadKey(ref),
    () => _pickValue(ref),
    () {
      if (source == null) {
        _db.execute('DELETE FROM lyrics_picks WHERE ref = ?', [ref]);
        return;
      }
      _db.execute(
        '''
      INSERT INTO lyrics_picks (ref, source, picked_at_ms) VALUES (?, ?, ?)
      ON CONFLICT (ref) DO UPDATE SET
        source = excluded.source, picked_at_ms = excluded.picked_at_ms
    ''',
        [ref, source, _now()],
      );
    },
  );

  /// How far the user moved [source]'s timed lines for the song [ref]
  /// (plan 10, F1), milliseconds; > 0 is later, 0 when never moved.
  int lyricsOffsetOf(String ref, String source) =>
      _db.select(
            'SELECT offset_ms FROM lyrics_offsets WHERE ref = ? AND source = ?',
            [ref, source],
          ).firstOrNull?['offset_ms']
          as int? ??
      0;

  /// Keeps [offsetMs] for [source]'s lines of the song [ref]; 0 forgets it.
  void saveLyricsOffset(String ref, String source, int offsetMs) => _recorded(
    ChangeKind.lyricsOffset,
    '${_Recording.uploadKey(ref)}/$source',
    () => _offsetValue(ref, source),
    () {
      if (offsetMs == 0) {
        _db.execute('DELETE FROM lyrics_offsets WHERE ref = ? AND source = ?', [
          ref,
          source,
        ]);
        return;
      }
      _db.execute(
        '''
      INSERT INTO lyrics_offsets (ref, source, offset_ms, set_at_ms)
      VALUES (?, ?, ?, ?)
      ON CONFLICT (ref, source) DO UPDATE SET
        offset_ms = excluded.offset_ms, set_at_ms = excluded.set_at_ms
    ''',
        [ref, source, offsetMs, _now()],
      );
    },
  );

  /// [source]'s lines of the song [ref] fitted to its recording (plan 10,
  /// G2), or null when never fitted.
  StoredFit? lyricsFitOf(String ref, String source) {
    final row = _db.select(
      'SELECT lyrics_hash, audio_bytes, audio_ms, starts, sure_share, '
      'fitted_at_ms, words, placed FROM lyrics_fits '
      'WHERE ref = ? AND source = ?',
      [ref, source],
    ).firstOrNull;
    if (row == null) return null;
    try {
      return StoredFit(
        lyricsHash: row['lyrics_hash'] as String,
        audioBytes: row['audio_bytes'] as int,
        audioMs: row['audio_ms'] as int?,
        starts: StoredFit.startsFromJson(row['starts'] as String?),
        sureShare: (row['sure_share'] as num).toDouble(),
        fittedAtMs: row['fitted_at_ms'] as int,
        words: StoredFit.wordsFromJson(row['words'] as String?),
        placed: StoredFit.placedFromJson(row['placed'] as String?),
      );
    } on FormatException {
      return null; // Unreadable starts: as if never fitted.
    }
  }

  /// Whether the kept fit of [source]'s lines of the upload [ref] came from
  /// another of the user's devices (plan 18 B2): the first change that
  /// carried this very fit (the same fitting time) was another device's.
  /// Not the newest: a device sends received fits again under its own id
  /// after an update (plan 18 A3), and they stay the device's that made
  /// them, on both sides (B3c, review of B3). False while sync is off and
  /// when none is kept.
  bool lyricsFitFromAnotherDevice(String ref, String source) {
    final own = changes.device;
    if (own == null) return false;
    final fitted = _db.select(
      'SELECT fitted_at_ms FROM lyrics_fits WHERE ref = ? AND source = ?',
      [ref, source],
    ).firstOrNull?['fitted_at_ms'];
    if (fitted == null) return false;
    for (final row in _db.select(
      'SELECT device, change FROM sync_changes WHERE kind = ? AND key = ? '
      'ORDER BY hlc_ms ASC, hlc_n ASC, device ASC, seq ASC',
      [ChangeKind.lyricsFit.name, '${_Recording.uploadKey(ref)}/$source'],
    )) {
      try {
        final value = SyncChange.parse(row['change'] as String).value;
        if (value is! Map || value['fittedMs'] != fitted) continue;
      } on FormatException {
        // A change this build cannot read says nothing about the fit.
        continue;
      }
      final device = row['device'] as String;
      return device != own &&
          _db.select('SELECT 1 FROM sync_own_devices WHERE device = ?', [
            device,
          ]).isEmpty;
    }
    return false;
  }

  /// The user's choice on this device for [source]'s fit of the upload
  /// [ref] (plan 18 B3b): true uses it although it does not hold here,
  /// false never uses it, null leaves it to the automatic rule.
  bool? lyricsFitChoiceOf(String ref, String source) => switch (_db.select(
    'SELECT use FROM lyrics_fit_choices WHERE ref = ? AND source = ?',
    [ref, source],
  ).firstOrNull) {
    null => null,
    final row => row['use'] == 1,
  };

  /// Keeps the choice of [lyricsFitChoiceOf]; null forgets it. Never
  /// recorded for sync: it is about this device's own file (user, session
  /// 119).
  void saveLyricsFitChoice(String ref, String source, bool? use) {
    if (use == null) {
      _db.execute(
        'DELETE FROM lyrics_fit_choices WHERE ref = ? AND source = ?',
        [ref, source],
      );
      return;
    }
    _db.execute(
      'INSERT INTO lyrics_fit_choices (ref, source, use, chosen_at_ms) '
      'VALUES (?, ?, ?, ?) ON CONFLICT (ref, source) DO UPDATE SET '
      'use = excluded.use, chosen_at_ms = excluded.chosen_at_ms',
      [ref, source, use ? 1 : 0, _now()],
    );
  }

  /// Keeps [fit] for [source]'s lines of the song [ref]; null forgets it.
  void saveLyricsFit(String ref, String source, StoredFit? fit) => _recorded(
    ChangeKind.lyricsFit,
    '${_Recording.uploadKey(ref)}/$source',
    () => _fitValue(ref, source),
    () {
      if (fit == null) {
        _db.execute('DELETE FROM lyrics_fits WHERE ref = ? AND source = ?', [
          ref,
          source,
        ]);
        return;
      }
      _db.execute(
        '''
      INSERT INTO lyrics_fits
        (ref, source, lyrics_hash, audio_bytes, starts, sure_share,
         fitted_at_ms, words, placed, audio_ms)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (ref, source) DO UPDATE SET
        lyrics_hash = excluded.lyrics_hash,
        audio_bytes = excluded.audio_bytes, starts = excluded.starts,
        sure_share = excluded.sure_share, fitted_at_ms = excluded.fitted_at_ms,
        words = excluded.words, placed = excluded.placed,
        audio_ms = excluded.audio_ms
    ''',
        [
          ref,
          source,
          fit.lyricsHash,
          fit.audioBytes,
          fit.startsToJson(),
          fit.sureShare,
          fit.fittedAtMs,
          fit.wordsToJson(),
          fit.placedToJson(),
          fit.audioMs,
        ],
      );
    },
  );

  /// The newest save of the user's edit of the upload [ref]'s lyrics
  /// (plan 10, I2g), or null for none (or a row that cannot be read).
  @override
  LyricsEdit? editOf(String ref) {
    final row = _db.select(
      'SELECT body, based_on, saved_at_ms, '
      '(SELECT COUNT(*) FROM lyrics_edits WHERE ref = ?) AS saves '
      'FROM lyrics_edits WHERE ref = ? ORDER BY seq DESC LIMIT 1',
      [ref, ref],
    ).firstOrNull;
    if (row == null) return null;
    try {
      return LyricsEdit(
        lines: Lyrics.linesFromJson(row['body'] as String),
        basedOn: row['based_on'] as String?,
        savedAtMs: row['saved_at_ms'] as int,
        saves: row['saves'] as int,
      );
    } on Object {
      // A row a newer or broken build wrote: as if never edited.
      return null;
    }
  }

  /// Keeps [lines] as the newest save of [ref]'s edit; saves past the last
  /// [lyricsEditsKept] are dropped.
  @override
  void saveEdit(
    String ref,
    List<LyricLine> lines, {
    String? basedOn,
    required int atMs,
  }) {
    final body = Lyrics(
      source: editedSource,
      lines: storableEditLines(lines),
    ).linesToJson();
    _transaction(() {
      _db.execute(
        'INSERT INTO lyrics_edits (ref, seq, body, based_on, saved_at_ms) '
        'VALUES (?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM lyrics_edits '
        'WHERE ref = ?), ?, ?, ?)',
        [ref, ref, body, basedOn, atMs],
      );
      _db.execute(
        'DELETE FROM lyrics_edits WHERE ref = ? AND seq NOT IN '
        '(SELECT seq FROM lyrics_edits WHERE ref = ? '
        'ORDER BY seq DESC LIMIT ?)',
        [ref, ref, lyricsEditsKept],
      );
      _recordEdit(ref);
    });
  }

  /// Takes back the newest save: the one before shows, on every device (a
  /// new edit); the undo steps themselves stay on this device.
  @override
  void undoEdit(String ref) => _transaction(() {
    _db.execute(
      'DELETE FROM lyrics_edits WHERE ref = ? AND seq = '
      '(SELECT MAX(seq) FROM lyrics_edits WHERE ref = ?)',
      [ref, ref],
    );
    if (_db.updatedRows > 0) _recordEdit(ref);
  });

  @override
  void forgetEdit(String ref) => _transaction(() {
    _db.execute('DELETE FROM lyrics_edits WHERE ref = ?', [ref]);
    if (_db.updatedRows > 0) _recordEdit(ref);
  });

  /// What "Hear the words" heard in the recording [ref] (plan 10, I2e), or
  /// null when it was never heard (or the row cannot be read).
  HeardLyrics? heardLyricsOf(String ref) {
    final row = _db.select('SELECT * FROM heard_lyrics WHERE ref = ?', [
      ref,
    ]).firstOrNull;
    if (row == null) return null;
    try {
      final outcome = HeardOutcome.values.byName(row['outcome'] as String);
      final body = row['body'] as String?;
      final model = row['model'] as String?;
      return HeardLyrics(
        outcome: outcome,
        lines: body == null ? const [] : Lyrics.linesFromJson(body),
        words: HeardLyrics.wordsFromJson(row['words'] as String?),
        model: model == null ? null : HeardModel.values.byName(model),
        language: row['language'] as String?,
        confidence: (row['confidence'] as num).toDouble(),
        russianConfidence: (row['ru_confidence'] as num).toDouble(),
        rough: row['rough'] == 1,
        wordCount: row['word_count'] as int,
        loudSeconds: (row['loud_s'] as num).toDouble(),
        audioBytes: row['audio_bytes'] as int?,
        bundles: row['bundles'] as String,
        heardAtMs: row['heard_at_ms'] as int,
        askedLanguage: row['asked_language'] as String?,
      );
    } on Object {
      // A row a newer or broken build wrote: as if never heard.
      return null;
    }
  }

  /// Keeps [heard] for the recording [ref]; null forgets it.
  void saveHeardLyrics(String ref, HeardLyrics? heard) => _recorded(
    ChangeKind.heard,
    _Recording.uploadKey(ref),
    () => _heardValue(ref),
    () {
      if (heard == null) {
        _db.execute('DELETE FROM heard_lyrics WHERE ref = ?', [ref]);
        return;
      }
      final words = heard.outcome == HeardOutcome.words;
      _db.execute(
        '''
      INSERT INTO heard_lyrics
        (ref, outcome, body, words, model, language, confidence,
         ru_confidence, rough, word_count, loud_s, audio_bytes, bundles,
         heard_at_ms, asked_language)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT (ref) DO UPDATE SET
        outcome = excluded.outcome, body = excluded.body,
        words = excluded.words, model = excluded.model,
        language = excluded.language, confidence = excluded.confidence,
        ru_confidence = excluded.ru_confidence, rough = excluded.rough,
        word_count = excluded.word_count, loud_s = excluded.loud_s,
        audio_bytes = excluded.audio_bytes, bundles = excluded.bundles,
        heard_at_ms = excluded.heard_at_ms,
        asked_language = excluded.asked_language
    ''',
        [
          ref,
          heard.outcome.name,
          if (words) heard.lyrics!.linesToJson() else null,
          if (words) heard.wordsToJson() else null,
          heard.model?.name,
          heard.language,
          heard.confidence,
          heard.russianConfidence,
          if (heard.rough) 1 else 0,
          heard.wordCount,
          heard.loudSeconds,
          heard.audioBytes,
          heard.bundles,
          heard.heardAtMs,
          heard.askedLanguage,
        ],
      );
    },
  );

  /// The language the user picked for hearing the song [ref] (plan 10
  /// I2j): 'ru' or a Whisper language code; null for Automatic.
  String? hearLanguageOf(String ref) =>
      _db.select('SELECT language FROM hear_languages WHERE ref = ?', [
            ref,
          ]).firstOrNull?['language']
          as String?;

  /// Keeps [language] for hearing the song [ref]; null goes back to
  /// Automatic.
  void saveHearLanguage(String ref, String? language) => _recorded(
    ChangeKind.hearLanguage,
    _Recording.uploadKey(ref),
    () => _languageValue(ref),
    () {
      if (language == null) {
        _db.execute('DELETE FROM hear_languages WHERE ref = ?', [ref]);
        return;
      }
      _db.execute(
        '''
      INSERT INTO hear_languages (ref, language, chosen_at_ms) VALUES (?, ?, ?)
      ON CONFLICT (ref) DO UPDATE SET
        language = excluded.language, chosen_at_ms = excluded.chosen_at_ms
    ''',
        [ref, language, _now()],
      );
    },
  );

  /// The VK album key of each listed song that has one, by the listed row's
  /// id: the row [vkAlbumOf] opens the album through (the song's own row
  /// first, then a copy not gone, then the oldest).
  Map<int, String> listedVkAlbumKeys() {
    final keys = <int, String>{};
    for (final row in _db.select('''
      SELECT coalesce(same_as, id) AS listed, vk_album_key FROM tracks
      WHERE vk_album_key IS NOT NULL
      ORDER BY same_as IS NOT NULL, gone_at_ms IS NOT NULL, id
    ''')) {
      keys.putIfAbsent(
        row['listed'] as int,
        () => row['vk_album_key'] as String,
      );
    }
    return keys;
  }

  /// Stores the cover links, VK track ids and album links of [tracks], for
  /// songs that exist already. No change the UI has to know about: a new host
  /// of the same image only matters the next time the library loads, a track
  /// id only to [mergeSameSongs], and an album link only when the album is
  /// opened, which reads it from here.
  void updateQuietDetails(int sourceId, Iterable<NewTrack> tracks) {
    final update = _db.prepare('''
      UPDATE tracks SET cover_url = ?, cover_large_url = ?, cover_mid_url = ?,
                        cover_full_url = ?, vk_track_id = ?, vk_album_key = ?,
                        vk_album_access_key = ?
      WHERE source_id = ? AND source_key = ?
    ''');
    try {
      _transaction(() {
        for (final track in tracks) {
          update.execute([
            track.coverUrl,
            track.coverLargeUrl,
            track.coverMidUrl,
            track.coverFullUrl,
            track.vkTrackId,
            track.vkAlbumKey,
            track.vkAlbumAccessKey,
            sourceId,
            track.sourceKey,
          ]);
        }
      });
    } finally {
      update.close();
    }
  }

  /// Every song key of [sourceId] with its gone mark, VK access key and
  /// cover links, for comparing the library with what the source lists now.
  Map<String, KnownTrack> trackKeys(int sourceId) => {
    for (final row in _db.select(
      'SELECT source_key, access_key, cover_url, cover_large_url, '
      'cover_mid_url, cover_full_url, gone_at_ms '
      'FROM tracks WHERE source_id = ?',
      [sourceId],
    ))
      row['source_key'] as String: (
        accessKey: row['access_key'] as String?,
        coverUrl: row['cover_url'] as String?,
        coverLargeUrl: row['cover_large_url'] as String?,
        coverMidUrl: row['cover_mid_url'] as String?,
        coverFullUrl: row['cover_full_url'] as String?,
        goneAtMs: row['gone_at_ms'] as int?,
      ),
  };

  /// The VK album the listed song [trackId] is from, as one of its rows
  /// knows it: the row itself first, then a copy another account still has.
  /// Null when no row has an album link (not synced since version 5, or VK
  /// names no album).
  VkAlbumLink? vkAlbumOf(int trackId) {
    final rows = _db.select(
      '''
      SELECT source_id, vk_album_key, vk_album_access_key FROM tracks
      WHERE (id = ? OR same_as = ?) AND vk_album_key IS NOT NULL
      ORDER BY id = ? DESC, gone_at_ms IS NOT NULL, id
      LIMIT 1
      ''',
      [trackId, trackId, trackId],
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return (
      sourceId: row['source_id'] as int,
      key: row['vk_album_key'] as String,
      accessKey: row['vk_album_access_key'] as String?,
    );
  }

  /// Ids of the listed songs that some row (the song's own or a copy's) puts
  /// in the VK album [albumKey], in library order.
  List<int> listedIdsInVkAlbum(String albumKey) => [
    for (final row in _db.select(
      '''
      SELECT l.id FROM tracks l
      WHERE l.same_as IS NULL AND l.id IN (
        SELECT coalesce(same_as, id) FROM tracks
        WHERE vk_album_key = ? AND removed_at_ms IS NULL)
      ORDER BY l.added_at DESC, l.id DESC
      ''',
      [albumKey],
    ))
      row['id'] as int,
  ];

  /// Ids of the listed songs with album title [album] and artist [artist], in
  /// library order: an album for songs without an album link.
  List<int> listedIdsWithAlbum(String album, String artist) => [
    for (final row in _db.select(
      'SELECT id FROM tracks '
      'WHERE same_as IS NULL AND album = ? AND artist = ? '
      'AND removed_at_ms IS NULL '
      'ORDER BY added_at DESC, id DESC',
      [album, artist],
    ))
      row['id'] as int,
  ];

  /// The listed song of each of [vkTrackIds] the library has, by VK track
  /// id: the row itself, or the row a copy with that id belongs to.
  Map<int, int> listedIdsByVkTrackId(Iterable<int> vkTrackIds) {
    final wanted = vkTrackIds.toSet();
    if (wanted.isEmpty) return const {};
    final found = <int, int>{};
    // In chunks: SQLite allows a limited number of parameters per statement.
    final ids = wanted.toList();
    for (var at = 0; at < ids.length; at += 500) {
      final chunk = ids.sublist(at, (at + 500).clamp(0, ids.length));
      for (final row in _db.select(
        'SELECT vk_track_id, coalesce(same_as, id) AS listed FROM tracks '
        'WHERE vk_track_id IN (${List.filled(chunk.length, '?').join(', ')}) '
        'AND removed_at_ms IS NULL '
        'ORDER BY same_as IS NOT NULL, id',
        chunk,
      )) {
        found.putIfAbsent(
          row['vk_track_id'] as int,
          () => row['listed'] as int,
        );
      }
    }
    return found;
  }

  /// The album titles VK gave so far, by "ownerId_albumId".
  Map<String, String> vkAlbumTitles() => {
    for (final row in _db.select(
      'SELECT album_key, title FROM vk_album_titles',
    ))
      row['album_key'] as String: row['title'] as String,
  };

  /// Keeps the [title] of the album [albumKey].
  void saveVkAlbumTitle(String albumKey, String title) => _db.execute(
    'INSERT INTO vk_album_titles (album_key, title) VALUES (?, ?) '
    'ON CONFLICT (album_key) DO UPDATE SET title = excluded.title',
    [albumKey, title],
  );

  /// Marks the songs [keys] of [sourceId] as gone from their source. Songs
  /// stay in the library (with their History, Stacks and stored audio);
  /// songs already marked keep their first mark. Returns how many were
  /// newly marked.
  int markGone(int sourceId, Iterable<String> keys, {int? atMs}) {
    final at = atMs ?? _now();
    final mark = _db.prepare(
      'UPDATE tracks SET gone_at_ms = ? '
      'WHERE source_id = ? AND source_key = ? AND gone_at_ms IS NULL',
    );
    try {
      return _transaction(() {
        var marked = 0;
        for (final key in keys) {
          mark.execute([at, sourceId, key]);
          marked += _db.updatedRows;
        }
        return marked;
      });
    } finally {
      mark.close();
    }
  }

  /// Marks the songs [keys] of [sourceId] as removed by the user, after VK
  /// removed them from the account (plan 06, C2). A removed row is no longer
  /// listed ([loadAll]) nor counted as in the library ([songRows]), but it
  /// stays, so History, Stats, Stacks and stored audio still point at it,
  /// and [restoreRemoved] can bring it back. It is also marked gone, as the
  /// account no longer has it, so a sync does not look for it again. Returns
  /// how many rows were newly marked.
  int markRemoved(int sourceId, Iterable<String> keys, {int? atMs}) {
    final at = atMs ?? _now();
    final mark = _db.prepare(
      'UPDATE tracks SET removed_at_ms = ?1, '
      'gone_at_ms = coalesce(gone_at_ms, ?1) '
      'WHERE source_id = ?2 AND source_key = ?3 AND removed_at_ms IS NULL',
    );
    try {
      return _transaction(() {
        var marked = 0;
        for (final key in keys) {
          mark.execute([at, sourceId, key]);
          marked += _db.updatedRows;
        }
        return marked;
      });
    } finally {
      mark.close();
    }
  }

  /// Undo of [markRemoved] once VK restored the song: the same row (same
  /// key, so the same plays, favorite and stored audio) is listed again with
  /// [restored]'s details and no gone mark. A song with no row is added.
  /// Returns the row's id.
  int restoreRemoved(int sourceId, NewTrack restored) {
    // Two steps, not one transaction (the upsert runs its own): the row is
    // at worst back but still hidden, and the database is used from one
    // thread, so nothing reads it in between.
    final id = upsertAll(sourceId, [restored]).single;
    _db.execute('UPDATE tracks SET removed_at_ms = NULL WHERE id = ?', [id]);
    return id;
  }

  /// Puts the copy that VK just made in the account [sourceId] (under
  /// [newKey], added at [addedAt], Unix seconds) into the listed song
  /// [listedId], made from the copy [fromKey] of the account [fromSource]
  /// (plan 06, E1: "add another account's song to your own"). The new row
  /// takes the source row's details, artists and file print, and joins the
  /// listed row at once, so the song stays one row with both accounts' dots:
  /// the add copies VK's upload, so the files are the same and the next
  /// merge keeps them together. When the account still has a removed copy of
  /// this song, or one VK dropped (gone), that row comes back under the new
  /// key instead, with its plays and favorite. When a sync running meanwhile
  /// already stored the new copy, that row joins the song. Its access key
  /// stays empty until the next sync (see [NewTrack.asAddedCopy]). Returns
  /// the account's row id, or null when the source copy is not in the
  /// library.
  int? addCopyOf({
    required int listedId,
    required int fromSource,
    required String fromKey,
    required int sourceId,
    required String newKey,
    required int addedAt,
  }) => _transaction(() {
    final from = _db.select(
      'SELECT id, coalesce(same_as, id) AS home FROM tracks '
      'WHERE source_id = ? AND source_key = ?',
      [fromSource, fromKey],
    );
    if (from.isEmpty) return null;
    final fromId = from.first['id'] as int;
    final home = from.first['home'] as int;
    if (home != listedId) return null;
    // A copy this account had and the user removed (plan 06, C5), or that
    // VK dropped from it.
    final old = _db.select(
      'SELECT id FROM tracks WHERE source_id = ? AND (id = ? OR same_as = ?) '
      'AND (removed_at_ms IS NOT NULL OR gone_at_ms IS NOT NULL) '
      'ORDER BY id LIMIT 1',
      [sourceId, home, home],
    );
    // The new copy a sync read from VK while the add was being answered.
    final synced = _db.select(
      'SELECT id FROM tracks WHERE source_id = ? AND source_key = ?',
      [sourceId, newKey],
    );
    final int id;
    if (synced.isNotEmpty) {
      id = synced.first['id'] as int;
      if (id != home) {
        _db.execute('UPDATE tracks SET same_as = ? WHERE id = ?', [home, id]);
      }
    } else if (old.isNotEmpty) {
      id = old.first['id'] as int;
      _db.execute(
        'UPDATE tracks SET source_key = ?, access_key = NULL, added_at = ?, '
        'gone_at_ms = NULL, removed_at_ms = NULL WHERE id = ?',
        [newKey, addedAt, id],
      );
    } else {
      _db.execute(
        '''
        INSERT INTO tracks (source_id, source_key, access_key, artist, title,
                            album, duration_sec, added_at, cover_url,
                            cover_large_url, cover_mid_url, cover_full_url,
                            tint, vk_track_id, vk_album_key,
                            vk_album_access_key, same_as)
        SELECT ?, ?, NULL, artist, title, album, duration_sec, ?, cover_url,
               cover_large_url, cover_mid_url, cover_full_url, tint,
               vk_track_id, vk_album_key, vk_album_access_key, ?
        FROM tracks WHERE id = ?
        ''',
        [sourceId, newKey, addedAt, home, fromId],
      );
      id = _db.lastInsertRowId;
      _db.execute(
        'INSERT INTO track_artists '
        '(track_id, position, vk_artist_id, name, domain, featured) '
        'SELECT ?, position, vk_artist_id, name, domain, featured '
        'FROM track_artists WHERE track_id = ?',
        [id, fromId],
      );
    }
    _db.execute(
      '''
      INSERT OR REPLACE INTO vk_file_prints
        (track_id, listed_sec, bytes, sample, seconds, checked_at_ms)
      SELECT ?, listed_sec, bytes, sample, seconds, checked_at_ms
      FROM vk_file_prints WHERE track_id = ?
      ''',
      [id, fromId],
    );
    return id;
  });

  /// Undo of [markRemoved] for a song VK no longer had when it was removed
  /// (gone), so there is nothing to restore on VK: the row is listed again
  /// and keeps its gone mark. Returns whether a removed row came back.
  bool unmarkRemoved(int sourceId, String key) {
    _db.execute(
      'UPDATE tracks SET removed_at_ms = NULL '
      'WHERE source_id = ? AND source_key = ? AND removed_at_ms IS NOT NULL',
      [sourceId, key],
    );
    return _db.updatedRows > 0;
  }

  /// Brings back every song removed at or after [sinceMs] that a sync had
  /// already found gone before it was removed: build 6511BD13D982 asked VK
  /// to delete such songs, VK said yes for songs it did not have, and Undo
  /// then failed (user, 2026-11-16: "restore them"). A song removed while
  /// VK had it has its gone mark set at the same moment, so it stays
  /// removed. Returns how many came back.
  int restoreGoneRemovedSince(int sinceMs) {
    _db.execute(
      'UPDATE tracks SET removed_at_ms = NULL '
      'WHERE removed_at_ms >= ? AND gone_at_ms < removed_at_ms',
      [sinceMs],
    );
    return _db.updatedRows;
  }

  /// The accounts' copies of the listed song [id] that are not removed: its
  /// own row first, then the rows merged into it, by row id. [gone]: the
  /// account no longer has that copy, so removing it touches only the
  /// library. Remove from library (plan 06, C5) removes these.
  List<({int sourceId, String sourceKey, bool gone})> holdersOf(int id) => [
    for (final row in _db.select(
      '''
      SELECT source_id, source_key, gone_at_ms FROM tracks
      WHERE (id = ?1 OR same_as = ?1) AND removed_at_ms IS NULL
      ORDER BY id = ?1 DESC, id
    ''',
      [id],
    ))
      (
        sourceId: row['source_id'] as int,
        sourceKey: row['source_key'] as String,
        gone: row['gone_at_ms'] != null,
      ),
  ];

  /// Every row of the library that is not removed, as the same-song key reads
  /// it ([FoundMatcher] tells by these which found songs the library has).
  /// Gone rows are in: the listed song says it is gone, and the caller may
  /// offer to add it again.
  List<SongRow> songRows() => [
    for (final row in _db.select('''
      SELECT t.id, t.source_id, t.source_key, t.artist, t.title,
             t.duration_sec, t.vk_track_id, t.same_as
      FROM tracks t WHERE t.removed_at_ms IS NULL
      ORDER BY t.id
    '''))
      SongRow(
        id: row['id'] as int,
        sourceId: row['source_id'] as int,
        sourceKey: row['source_key'] as String,
        text: songMatchText(row['artist'] as String, row['title'] as String),
        seconds: row['duration_sec'] as int,
        vkTrackId: row['vk_track_id'] as int?,
        sameAs: row['same_as'] as int?,
      ),
  ];

  /// The whole library, newest first, with each song's stored audio and its
  /// copies in other accounts. Copies themselves are not listed, nor are
  /// rows the user removed ([markRemoved]): a song is listed while its own
  /// row or a copy is not removed.
  List<Track> loadAll() => _loadTracks('''
      t.removed_at_ms IS NULL OR EXISTS (
        SELECT 1 FROM tracks c
        WHERE c.same_as = t.id AND c.removed_at_ms IS NULL)
    ''');

  /// The songs the user removed ([markRemoved]) and [loadAll] leaves out,
  /// newest first: History and Stacks still show the plays and entries that
  /// point at them.
  List<Track> loadRemoved() => _loadTracks('''
      t.removed_at_ms IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM tracks c
        WHERE c.same_as = t.id AND c.removed_at_ms IS NULL)
    ''');

  /// The listed rows (not copies) that match [where], an SQL condition on
  /// `t`, newest first, with their stored audio and their copies that are
  /// not removed.
  List<Track> _loadTracks(String where) {
    final copies = <int, List<TrackCopy>>{};
    for (final row in _db.select('''
      SELECT same_as, source_id, source_key, access_key, gone_at_ms,
             same_likely
      FROM tracks
      WHERE same_as IS NOT NULL AND removed_at_ms IS NULL
      ORDER BY id
    ''')) {
      (copies[row['same_as'] as int] ??= []).add(
        TrackCopy(
          sourceId: row['source_id'] as int,
          sourceKey: row['source_key'] as String,
          accessKey: row['access_key'] as String?,
          goneAtMs: row['gone_at_ms'] as int?,
          likely: row['same_likely'] == 1,
        ),
      );
    }
    final rows = _db.select('''
      SELECT t.id, t.source_id, s.kind, t.source_key, t.access_key, t.artist,
             t.title, t.album, t.duration_sec, t.cover_url, t.cover_large_url,
             t.cover_mid_url, t.cover_full_url, t.tint, t.gone_at_ms, a.path,
             a.pinned, t.added_at, t.removed_at_ms
      FROM tracks t
      JOIN sources s ON s.id = t.source_id
      LEFT JOIN audio_files a ON a.track_id = t.id
      WHERE t.same_as IS NULL AND ($where)
      ORDER BY t.added_at DESC, t.id DESC
    ''');
    return [
      for (final row in rows)
        Track(
          id: row['id'] as int,
          sourceId: row['source_id'] as int,
          source: TrackSource.values.byName(row['kind'] as String),
          sourceKey: row['source_key'] as String,
          accessKey: row['access_key'] as String?,
          artist: row['artist'] as String,
          title: row['title'] as String,
          album: row['album'] as String?,
          durationSec: row['duration_sec'] as int,
          coverUrl: row['cover_url'] as String?,
          coverLargeUrl: row['cover_large_url'] as String?,
          coverMidUrl: row['cover_mid_url'] as String?,
          coverFullUrl: row['cover_full_url'] as String?,
          tint: row['tint'] as int?,
          goneAtMs: row['gone_at_ms'] as int?,
          localPath: row['path'] as String?,
          pinned: row['pinned'] == 1,
          copies: copies[row['id'] as int] ?? const [],
          addedAt: row['added_at'] as int,
          ownRemoved: row['removed_at_ms'] != null,
        ),
    ];
  }

  // Stored audio (cache and downloads).

  /// Records that the audio of [trackId] is stored at [path] ([bytes] long).
  /// A song that is already downloaded stays downloaded.
  ///
  /// A new file is never outdated (see [markAudioOutdated]).
  void saveAudioFile(
    int trackId,
    String path,
    int bytes, {
    bool pinned = false,
    int? atMs,
  }) => _db.execute(
    '''
    INSERT INTO audio_files (track_id, path, bytes, pinned, stored_at_ms)
    VALUES (?, ?, ?, ?, ?)
    ON CONFLICT (track_id) DO UPDATE SET
      path = excluded.path,
      bytes = excluded.bytes,
      pinned = max(audio_files.pinned, excluded.pinned),
      stored_at_ms = excluded.stored_at_ms,
      outdated = 0
    ''',
    [trackId, path, bytes, pinned ? 1 : 0, atMs ?? _now()],
  );

  /// Marks the stored file of [trackId] as holding the version the user
  /// chose before (plan 24 B0): its replacement by the one chosen now has
  /// not finished, so a play streams the new one instead. Cleared when a
  /// new file is stored.
  void markAudioOutdated(int trackId) => _db.execute(
    'UPDATE audio_files SET outdated = 1 WHERE track_id = ?',
    [trackId],
  );

  /// Whether the stored file of [trackId] is outdated (see
  /// [markAudioOutdated]).
  bool audioOutdated(int trackId) => _db.select(
    'SELECT 1 FROM audio_files WHERE track_id = ? AND outdated = 1',
    [trackId],
  ).isNotEmpty;

  /// Marks the stored audio of [trackId] as downloaded (kept) or as plain
  /// cache. Does nothing when the song has no stored audio.
  void setPinned(int trackId, bool pinned) => _db.execute(
    'UPDATE audio_files SET pinned = ? WHERE track_id = ?',
    [pinned ? 1 : 0, trackId],
  );

  /// Forgets the stored audio of [trackId]; the caller deletes the file.
  void removeAudioFile(int trackId) =>
      _db.execute('DELETE FROM audio_files WHERE track_id = ?', [trackId]);

  /// Bytes of stored audio that is plain cache (not downloaded), counting
  /// each file once even when several songs point at it.
  int cachedBytes() =>
      _db.select('''
        SELECT coalesce(sum(bytes), 0) AS total FROM (
          SELECT path, max(bytes) AS bytes FROM audio_files
          WHERE pinned = 0 AND path NOT IN (
            SELECT path FROM audio_files WHERE pinned = 1
          )
          GROUP BY path
        )
      ''').first['total']
          as int;

  /// Bytes of downloaded audio, counting each file once even when several
  /// songs point at it.
  int downloadedBytes() =>
      _db.select('''
        SELECT coalesce(sum(bytes), 0) AS total FROM (
          SELECT path, max(bytes) AS bytes FROM audio_files
          WHERE pinned = 1
          GROUP BY path
        )
      ''').first['total']
          as int;

  /// Cached (not downloaded) songs in the order the cache limit removes
  /// them: played longest ago first; never played counts from when the
  /// file was stored. Files a downloaded song also uses are left out: they
  /// stay anyway.
  List<CachedAudio> evictionOrder() => [
    for (final row in _db.select('''
      SELECT a.track_id, a.path, a.bytes,
             max(coalesce(max(h.played_at_ms), 0), a.stored_at_ms) AS used
      FROM audio_files a LEFT JOIN history h ON h.track_id = a.track_id
      WHERE a.pinned = 0 AND a.path NOT IN (
        SELECT path FROM audio_files WHERE pinned = 1
      )
      GROUP BY a.track_id
      ORDER BY used, a.track_id
    '''))
      CachedAudio(
        trackId: row['track_id'] as int,
        path: row['path'] as String,
        bytes: row['bytes'] as int,
        lastUsedMs: row['used'] as int,
      ),
  ];

  /// The downloaded songs (stored audio kept for good), newest first, each
  /// with its stored file's size in bytes.
  List<({Track track, int bytes})> downloadedSongs() {
    final bytes = {
      for (final row in _db.select(
        'SELECT track_id, bytes FROM audio_files WHERE pinned = 1',
      ))
        row['track_id'] as int: row['bytes'] as int,
    };
    if (bytes.isEmpty) return const [];
    return [
      for (final track in _loadTracks('a.pinned = 1'))
        (track: track, bytes: bytes[track.id] ?? 0),
    ];
  }

  // Readable song files (plan 13, D3).

  /// Every readable song file the app wrote and still knows of.
  List<ReadableFileRecord> readableFiles() => [
    for (final row in _db.select(
      'SELECT track_id, own_id, folder, name, audio_path, audio_bytes, bytes '
      'FROM readable_files ORDER BY track_id',
    ))
      ReadableFileRecord(
        trackId: row['track_id'] as int,
        ownId: row['own_id'] as String,
        folder: row['folder'] as String,
        name: row['name'] as String,
        audioPath: row['audio_path'] as String,
        audioBytes: row['audio_bytes'] as int,
        bytes: row['bytes'] as int,
      ),
  ];

  /// Records (or replaces) the readable file of [record]'s song.
  void saveReadableFile(ReadableFileRecord record) => _db.execute(
    '''
    INSERT INTO readable_files
      (track_id, own_id, folder, name, audio_path, audio_bytes, bytes)
    VALUES (?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT (track_id) DO UPDATE SET
      own_id = excluded.own_id,
      folder = excluded.folder,
      name = excluded.name,
      audio_path = excluded.audio_path,
      audio_bytes = excluded.audio_bytes,
      bytes = excluded.bytes
    ''',
    [
      record.trackId,
      record.ownId,
      record.folder,
      record.name,
      record.audioPath,
      record.audioBytes,
      record.bytes,
    ],
  );

  /// Forgets the readable file of [trackId]; the caller deletes the file.
  void removeReadableFile(int trackId) =>
      _db.execute('DELETE FROM readable_files WHERE track_id = ?', [trackId]);

  /// How many songs point at each stored file, read once for a whole
  /// clearing of the cache.
  Map<String, int> audioPathUseCounts() => {
    for (final row in _db.select(
      'SELECT path, count(*) AS n FROM audio_files GROUP BY path',
    ))
      row['path'] as String: row['n'] as int,
  };

  /// Forgets the stored audio of [trackIds], in one transaction.
  void removeAudioFiles(Iterable<int> trackIds) => _transaction(() {
    final delete = _db.prepare('DELETE FROM audio_files WHERE track_id = ?');
    try {
      for (final id in trackIds) {
        delete.execute([id]);
      }
    } finally {
      delete.close();
    }
  });

  /// How many songs' stored audio is the file at [path].
  int audioPathUsers(String path) =>
      _db.select('SELECT count(*) AS n FROM audio_files WHERE path = ?', [
            path,
          ]).first['n']
          as int;

  // History.

  /// Records a play of [trackId]; returns the History entry id.
  int addPlay(int trackId, {int? atMs}) => _transaction(() {
    _db.execute('INSERT INTO history (track_id, played_at_ms) VALUES (?, ?)', [
      trackId,
      atMs ?? _now(),
    ]);
    final id = _db.lastInsertRowId;
    _recordPlay(id, fresh: true);
    return id;
  });

  @override
  int beginPlay(
    int trackId, {
    required PlayStart start,
    required bool shuffle,
    int? atMs,
  }) => _transaction(() {
    _db.execute(
      'INSERT INTO history (track_id, played_at_ms, started, shuffle, '
      'listened_ms) VALUES (?, ?, ?, ?, 0)',
      [trackId, atMs ?? _now(), start.name, shuffle ? 1 : 0],
    );
    final id = _db.lastInsertRowId;
    _recordPlay(id, fresh: true);
    return id;
  });

  @override
  void updatePlay(
    int playId, {
    required int listenedMs,
    PlayEnd? ended,
    bool checkpoint = false,
  }) => _transaction(() {
    // A checkpoint travels only when it makes the play count: an app killed
    // mid-song never pauses or ends it, and the other devices would keep
    // it uncounted (review 96).
    final counted = checkpoint && changes.recording && playCounts(playId);
    _db.execute('UPDATE history SET listened_ms = ?, ended = ? WHERE id = ?', [
      listenedMs,
      ended?.name,
      playId,
    ]);
    if (_db.updatedRows == 0) return;
    if (!checkpoint || (changes.recording && playCounts(playId) != counted)) {
      _recordPlay(playId);
    }
  });

  /// The id play [playId] has on every device; null before Turn on.
  String? playSyncId(int playId) =>
      _db.select('SELECT sync_id FROM history WHERE id = ?', [
            playId,
          ]).firstOrNull?['sync_id']
          as String?;

  /// This device's newest play: one it began itself (no change about it
  /// is held, or the first one is this device's). A play received from
  /// another device is never gone on with here, or this device would
  /// rewrite it (now playing is not merged, docs/SYNC-PROTOCOL.md section
  /// 5). While sync is off every play counts as this device's.
  @override
  HistoryEntry? lastPlay() => _plays(
    where:
        'WHERE NOT EXISTS (SELECT 1 FROM sync_self) '
        'OR coalesce((SELECT c.device FROM sync_changes c '
        "WHERE c.kind = 'play' AND c.key = h.sync_id "
        'ORDER BY c.hlc_ms, c.hlc_n, c.device, c.seq LIMIT 1), '
        '(SELECT device FROM sync_self)) = (SELECT device FROM sync_self)',
    limit: 1,
  ).firstOrNull;

  /// Plays, newest first.
  List<HistoryEntry> history({int limit = 1000}) => _plays(limit: limit);

  List<HistoryEntry> _plays({String where = '', required int limit}) => [
    for (final row in _db.select(
      'SELECT h.id, h.track_id, h.played_at_ms, h.started, h.shuffle, '
      'h.listened_ms, h.ended, h.device FROM history h $where '
      'ORDER BY h.played_at_ms DESC, h.id DESC LIMIT ?',
      [limit],
    ))
      HistoryEntry(
        row['id'] as int,
        row['track_id'] as int,
        row['played_at_ms'] as int,
        started: PlayStart.values.asNameMap()[row['started']],
        shuffle: switch (row['shuffle']) {
          final int value => value != 0,
          _ => null,
        },
        listenedMs: row['listened_ms'] as int?,
        ended: PlayEnd.values.asNameMap()[row['ended']],
        device: row['device'] as String?,
      ),
  ];

  // Play counts (plan 04, C1).

  /// What each song's plays add up to in [range] (null: all time), by
  /// library id. Songs with no play in it are left out; a song heard only
  /// in plays that did not count is in, with no plays (see [SongPlays]).
  ///
  /// With [trackId], only that song (in the map when it has a play there).
  @override
  Map<int, SongPlays> songPlays({
    DayRange? range,
    int? trackId,
    String? device,
  }) {
    final rows = _db.select(
      _songPlaysSql(range, oneSong: trackId != null, device: device),
      [
        ?trackId,
        if (range != null) ...[range.startMs, range.endMs],
        ..._deviceArgs(device),
      ],
    );
    return {
      for (final row in rows)
        row['track_id'] as int: SongPlays(
          plays: row['plays'] as int,
          listenedMs: row['listened'] as int,
          firstMs: row['first_ms'] as int?,
          lastMs: row['last_ms'] as int?,
          starts: row['starts'] as int,
          earlySkips: row['early_skips'] as int,
        ),
    };
  }

  /// Which device a play of `history` was heard on, by the id Stats
  /// shows (plan 16): a play with no device, or one this library recorded
  /// under an id it had before (sync turned on again, another group), is
  /// this device's. Takes this device's id as its one argument; while sync
  /// is off that is null, and so is the device of this one's plays.
  static String _whoSql({String table = 'h.'}) =>
      'CASE WHEN ${table}device IS NULL OR ${table}device IN '
      '(SELECT device FROM sync_own_devices) THEN ? ELSE ${table}device END';

  /// Keeps only device [device]'s plays (null: every device's).
  static String _deviceSql(String? device, {String table = 'h.'}) =>
      device == null ? '' : 'AND ${_whoSql(table: table)} = ?';

  /// The arguments of [_deviceSql].
  List<Object?> _deviceArgs(String? device) =>
      device == null ? const [] : [changes.device, device];

  static String _songPlaysSql(
    DayRange? range, {
    bool oneSong = false,
    String? device,
  }) =>
      '''
      SELECT h.track_id,
             sum($countedPlaySql) AS plays,
             coalesce(sum(h.listened_ms), 0) AS listened,
             min(CASE WHEN $countedPlaySql THEN h.played_at_ms END) AS first_ms,
             max(CASE WHEN $countedPlaySql THEN h.played_at_ms END) AS last_ms,
             count(*) AS starts,
             sum($earlySkipSql) AS early_skips
      FROM history h
        INDEXED BY ${_readsBySong(range, oneSong) ? 'history_by_track' : 'history_by_time'}
      JOIN tracks t ON t.id = h.track_id
      WHERE ${oneSong ? 'h.track_id = ?' : '1'}
        ${range == null ? '' : 'AND h.played_at_ms >= ? AND h.played_at_ms < ?'}
        ${_deviceSql(device)}
      GROUP BY h.track_id
      ''';

  /// Whether [songPlays] reads plays song by song rather than by time.
  ///
  /// By time reads only the range's plays but must sort them by song; by
  /// song reads every play, already in song order. On 3 years of 100 plays
  /// a day (plan 04, D1) by time won up to 62 days (12 vs 13 ms) and lost
  /// beyond (a year 63 vs 36 ms, two years 145 vs 54 ms).
  static bool _readsBySong(DayRange? range, bool oneSong) =>
      range == null || oneSong || range.dayCount > 62;

  /// The query plan of [songPlays] for [range], for tests.
  String explainSongPlays({DayRange? range, String? device}) => _db
      .select('EXPLAIN QUERY PLAN ${_songPlaysSql(range, device: device)}', [
        if (range != null) ...[range.startMs, range.endMs],
        ..._deviceArgs(device),
      ])
      .map((row) => row['detail'])
      .join('\n');

  /// Time heard in each of [ranges], in the same order, milliseconds.
  @override
  List<int> listenedIn(List<DayRange> ranges, {String? device}) {
    if (ranges.isEmpty) return const [];
    final statement = _db.prepare(
      'SELECT coalesce(sum(listened_ms), 0) FROM history '
      'WHERE played_at_ms >= ? AND played_at_ms < ? '
      '${_deviceSql(device, table: '')}',
    );
    final deviceArgs = _deviceArgs(device);
    try {
      return [
        for (final range in ranges)
          statement
                  .select([range.startMs, range.endMs, ...deviceArgs])
                  .first
                  .values
                  .first
              as int,
      ];
    } finally {
      statement.close();
    }
  }

  @override
  List<PlayMoment> playsIn(DayRange? range, {String? device}) => [
    for (final row in _db.select(
      '''
      SELECT h.track_id, h.played_at_ms, coalesce(h.listened_ms, 0) AS heard,
             h.ended, $countedPlaySql AS counted,
             h.listened_ms IS NOT NULL AS timed
      FROM history h INDEXED BY history_by_time
      JOIN tracks t ON t.id = h.track_id
      WHERE 1
        ${range == null ? '' : 'AND h.played_at_ms >= ? AND h.played_at_ms < ?'}
        ${_deviceSql(device)}
      ORDER BY h.played_at_ms, h.id
      ''',
      [
        if (range != null) ...[range.startMs, range.endMs],
        ..._deviceArgs(device),
      ],
    ))
      PlayMoment(
        trackId: row['track_id'] as int,
        atMs: row['played_at_ms'] as int,
        listenedMs: row['heard'] as int,
        counted: row['counted'] == 1,
        ended: PlayEnd.values.asNameMap()[row['ended']],
        timed: row['timed'] == 1,
      ),
  ];

  @override
  List<int> heardByDay(DayRange range, {String? device}) => listenedIn([
    for (final day in range.days) DayRange.day(day),
  ], device: device);

  @override
  List<int> heardByWeekHour(DayRange? range, {String? device}) {
    final grid = List.filled(7 * 24, 0);
    // strftime's %w counts from Sunday (0); localtime is the computer's
    // time zone, as Dart's DateTime uses.
    for (final row in _db.select(
      '''
      SELECT strftime('%w %H', played_at_ms / 1000, 'unixepoch', 'localtime')
               AS slot,
             sum(listened_ms) AS heard
      FROM history INDEXED BY history_by_time
      WHERE listened_ms > 0
        ${range == null ? '' : 'AND played_at_ms >= ? AND played_at_ms < ?'}
        ${_deviceSql(device, table: '')}
      GROUP BY slot
      ''',
      [
        if (range != null) ...[range.startMs, range.endMs],
        ..._deviceArgs(device),
      ],
    )) {
      final slot = (row['slot'] as String).split(' ');
      final sunday0 = int.parse(slot[0]);
      final weekday = sunday0 == 0 ? DateTime.sunday : sunday0;
      grid[weekHour(weekday, int.parse(slot[1]))] = row['heard'] as int;
    }
    return grid;
  }

  /// What the phone's History says of each of the newest [limit] plays
  /// (plan 17 B11), by play id: its device as Stats counts it ([_whoSql]:
  /// [self], this device's id, for a play with none or one under an id
  /// this library had before) and whether it counts ([countedPlaySql]).
  Map<int, ({String? device, bool counts})> historyDetails(
    String? self, {
    int limit = 1000,
  }) => {
    for (final row in _db.select(
      'SELECT h.id, ${_whoSql()} AS who, $countedPlaySql AS counts '
      'FROM history h JOIN tracks t ON t.id = h.track_id '
      'ORDER BY h.played_at_ms DESC, h.id DESC LIMIT ?',
      [self, limit],
    ))
      row['id'] as int: (
        device: row['who'] as String?,
        counts: row['counts'] == 1,
      ),
  };

  /// Whether play [playId] counts as a play of its song now
  /// ([countedPlaySql]).
  bool playCounts(int playId) =>
      _db.select(
        'SELECT $countedPlaySql AS counts FROM history h '
        'JOIN tracks t ON t.id = h.track_id WHERE h.id = ?',
        [playId],
      ).firstOrNull?['counts'] ==
      1;

  @override
  Map<String?, DeviceListening> listeningByDevice(DayRange? range) => {
    for (final row in _db.select(
      '''
      SELECT ${_whoSql()} AS device,
             sum($countedPlaySql) AS plays,
             coalesce(sum(h.listened_ms), 0) AS listened
      FROM history h INDEXED BY history_by_time
      JOIN tracks t ON t.id = h.track_id
      ${range == null ? '' : 'WHERE h.played_at_ms >= ? AND h.played_at_ms < ?'}
      GROUP BY 1
      ''',
      [
        changes.device,
        if (range != null) ...[range.startMs, range.endMs],
      ],
    ))
      row['device'] as String?: (
        plays: row['plays'] as int,
        listenedMs: row['listened'] as int,
      ),
  };

  @override
  int daysListened(DayRange? range, {String? device}) =>
      _db
              .select(
                '''
      SELECT count(DISTINCT
               date(played_at_ms / 1000, 'unixepoch', 'localtime'))
      FROM history INDEXED BY history_by_time
      WHERE (listened_ms > 0 OR listened_ms IS NULL)
        ${range == null ? '' : 'AND played_at_ms >= ? AND played_at_ms < ?'}
        ${_deviceSql(device, table: '')}
      ''',
                [
                  if (range != null) ...[range.startMs, range.endMs],
                  ..._deviceArgs(device),
                ],
              )
              .first
              .values
              .first
          as int;

  @override
  int? firstPlayMs() =>
      _db.select('SELECT min(played_at_ms) FROM history').first.values.first
          as int?;

  /// Writes many plays at once: song id, start (Unix ms), heard ms and how
  /// it ended (a [PlayEnd] name); null heard ms and end for a play as
  /// recorded before schema 9. For generated test and gate libraries.
  void addPlays(Iterable<(int, int, int?, String?)> plays) => _transaction(() {
    final statement = _db.prepare(
      'INSERT INTO history (track_id, played_at_ms, started, shuffle, '
      "listened_ms, ended) VALUES (?, ?, 'chosen', 0, ?, ?)",
    );
    try {
      for (final (trackId, atMs, listenedMs, ended) in plays) {
        statement.execute([trackId, atMs, listenedMs, ended]);
      }
    } finally {
      statement.close();
    }
  });

  // Stacks.

  /// Creates an empty Stack; returns its id.
  int createStack(String name, {int? atMs}) => _transaction(() {
    final at = atMs ?? _now();
    _db.execute('INSERT INTO stacks (name, created_at_ms) VALUES (?, ?)', [
      name,
      at,
    ]);
    final id = _db.lastInsertRowId;
    if (changes.recording) {
      changes.record(ChangeKind.stack, _stackSyncId(id, fresh: true)!, {
        'name': name,
        'createdMs': at,
        'deleted': false,
      });
    }
    return id;
  });

  /// All Stacks in creation order, with their entry counts.
  List<StackInfo> stacks() => [
    for (final row in _db.select('''
      SELECT s.id, s.name, s.created_at_ms, count(e.id) AS entries
      FROM stacks s LEFT JOIN stack_entries e ON e.stack_id = s.id
      GROUP BY s.id ORDER BY s.created_at_ms, s.id
    '''))
      StackInfo(
        id: row['id'] as int,
        name: row['name'] as String,
        createdAtMs: row['created_at_ms'] as int,
        entryCount: row['entries'] as int,
      ),
  ];

  /// Puts [trackId] on top of [stackId], also when it is already on the
  /// Stack (the older entry stays where it is). Returns the entry id.
  int addToStack(int stackId, int trackId, {int? atMs}) => _transaction(() {
    _db.execute(
      'INSERT INTO stack_entries (stack_id, track_id, added_at_ms) '
      'VALUES (?, ?, ?)',
      [stackId, trackId, atMs ?? _now()],
    );
    final id = _db.lastInsertRowId;
    if (changes.recording) {
      final entry = _entrySync(id, fresh: true)!;
      changes.record(ChangeKind.stackEntry, entry.id, {
        'stack': entry.stack,
        'song': entry.song,
        'addedMs': entry.addedMs,
      });
    }
    return id;
  });

  /// Removes one entry from a Stack; other entries of the same song stay.
  void removeStackEntry(int entryId) => _transaction(() {
    final entry = changes.recording ? _entrySync(entryId) : null;
    _db.execute('DELETE FROM stack_entries WHERE id = ?', [entryId]);
    if (entry != null) changes.record(ChangeKind.stackEntry, entry.id, null);
  });

  /// Entries of [stackId], top (newest added) first. Ordered by the add
  /// time, not the row id: an entry received from another device may get
  /// its row after newer ones made here. Entries added in the same
  /// millisecond go by their sync id, which every device shares (the row
  /// id last, for entries made while sync was off).
  List<StackEntry> stackEntries(int stackId) => [
    for (final row in _db.select(
      'SELECT id, track_id, added_at_ms FROM stack_entries '
      'WHERE stack_id = ? ORDER BY added_at_ms DESC, sync_id DESC, id DESC',
      [stackId],
    ))
      StackEntry(
        row['id'] as int,
        row['track_id'] as int,
        row['added_at_ms'] as int,
      ),
  ];

  // Favorites (plan 05).

  /// Makes [trackId] a favorite; a song that already is one keeps its date.
  void addFavorite(int trackId, {int? atMs}) => _transaction(() {
    final at = atMs ?? _now();
    _db.execute(
      'INSERT OR IGNORE INTO favorites (track_id, added_at_ms) VALUES (?, ?)',
      [trackId, at],
    );
    if (_db.updatedRows > 0 && changes.recording) {
      changes.record(ChangeKind.favorite, _nameSong(trackId)!, {
        'on': true,
        'addedMs': at,
      });
    }
  });

  /// Makes [trackId] no longer a favorite.
  void removeFavorite(int trackId) => _transaction(() {
    _db.execute('DELETE FROM favorites WHERE track_id = ?', [trackId]);
    if (_db.updatedRows > 0 && changes.recording) {
      changes.record(ChangeKind.favorite, _nameSong(trackId)!, {'on': false});
    }
  });

  /// Every favorite, the newest first.
  List<Favorite> favorites() => [
    for (final row in _db.select(
      'SELECT track_id, added_at_ms FROM favorites '
      'ORDER BY added_at_ms DESC, track_id DESC',
    ))
      (trackId: row['track_id'] as int, addedAtMs: row['added_at_ms'] as int),
  ];

  // Song versions (Stage K).

  /// The version chosen for each song whose VK file was swapped.
  Map<int, VersionChoice> versionChoices() => {
    for (final row in _db.select('SELECT * FROM song_versions'))
      row['track_id'] as int: VersionChoice(
        trackId: row['track_id'] as int,
        state: VersionState.values.byName(row['state'] as String),
        fileKey: row['file_key'] as String?,
        fileAccessKey: row['file_access_key'] as String?,
        fileSeconds: (row['file_seconds'] as num?)?.toDouble(),
        ownSeconds: (row['own_seconds'] as num).toDouble(),
        ownBytes: row['own_bytes'] as int?,
        listedSec: row['listed_sec'] as int,
        decidedAtMs: row['decided_at_ms'] as int,
      ),
  };

  /// No choice made for the song's listed length (a choice for an earlier
  /// length is stale and is replaced, as [swappedToDecide] lists it).
  static const _noChoiceForListedLength = '''
    AND NOT EXISTS (SELECT 1 FROM song_versions v
      WHERE v.track_id = ?1
        AND v.listed_sec = (SELECT duration_sec FROM tracks WHERE id = ?1))''';

  /// Stores [choice], replacing the song's earlier one. Only the user's
  /// pick travels to the other devices; automatic choices are each device's
  /// own.
  ///
  /// [onlyIfNone]: the choice was decided from a search that started when
  /// the song had none (the file check); a choice stored meanwhile (the
  /// user's pick, B0 of plan 24) stays. Returns whether [choice] was stored.
  bool saveVersionChoice(VersionChoice choice, {bool onlyIfNone = false}) =>
      _transaction(() {
        _db.execute(
          '''
    INSERT OR REPLACE INTO song_versions (track_id, state, file_key,
      file_access_key, file_seconds, own_seconds, own_bytes, listed_sec,
      decided_at_ms)
    SELECT ?, ?, ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (
      SELECT 1 FROM tracks WHERE id = ?1)
    ${onlyIfNone ? _noChoiceForListedLength : ''}
    ''',
          [
            choice.trackId,
            choice.state.name,
            choice.fileKey,
            choice.fileAccessKey,
            choice.fileSeconds,
            choice.ownSeconds,
            choice.ownBytes,
            choice.listedSec,
            choice.decidedAtMs,
          ],
        );
        final stored = _db.updatedRows > 0;
        if (stored &&
            choice.state == VersionState.picked &&
            changes.recording) {
          changes.record(
            ChangeKind.songVersion,
            _nameSong(choice.trackId)!,
            _versionValue(choice.trackId),
          );
        }
        return stored;
      });

  /// Forgets the version chosen for [trackId]: its own file plays again.
  /// [byUser]: the user went back to Automatic, which the other devices
  /// follow when the choice was their pick; otherwise the app forgot it by
  /// itself (VK changed the file) and each device decides on its own.
  void removeVersionChoice(
    int trackId, {
    bool byUser = false,
  }) => _transaction(() {
    final picked =
        byUser &&
        changes.recording &&
        _db.select(
          "SELECT 1 FROM song_versions WHERE track_id = ? AND state = 'picked'",
          [trackId],
        ).isNotEmpty;
    _forgetVersion(trackId);
    if (picked) {
      changes.record(ChangeKind.songVersion, _nameSong(trackId)!, null);
    }
  });

  /// How long a song's found versions are shown without searching again.
  static const foundVersionsLifetime = Duration(days: 7);

  /// Replaces the uploads of [trackId]'s song that [provider]'s search found
  /// with [versions] (VK's current file for the row itself is not kept: its
  /// print says how it plays). Other services' rows stay (plan 24 B2b).
  void saveFoundVersions(
    int trackId,
    List<SongVersion> versions, {
    UploadProvider provider = UploadProvider.vk,
    int? atMs,
  }) {
    final at = atMs ?? _now();
    _transaction(() {
      _db.execute(
        'DELETE FROM found_versions WHERE track_id = ? '
        'AND ${_providerKeys(provider)}',
        [trackId],
      );
      if (provider != UploadProvider.vk) {
        // Kept also when nothing was found (VK's search always finds the
        // song itself, so its time sits on its rows).
        _db.execute(
          'INSERT INTO version_searches (track_id, provider, searched_at_ms) '
          'SELECT ?1, ?2, ?3 WHERE EXISTS (SELECT 1 FROM tracks WHERE id = ?1) '
          'ON CONFLICT (track_id, provider) '
          'DO UPDATE SET searched_at_ms = excluded.searched_at_ms',
          [trackId, provider.name, at],
        );
      }
      final insert = _db.prepare('''
        INSERT OR IGNORE INTO found_versions (track_id, position, file_key,
          access_key, artist, title, album, cover_url, cover_large_url,
          listed_sec, seconds, bytes, official, vk_track_id, found_at_ms,
          album_key, album_access_key, artists)
        SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
        WHERE EXISTS (SELECT 1 FROM tracks WHERE id = ?1)
      ''');
      try {
        var position = 0;
        for (final version in versions) {
          if (version.isCurrentFile) continue;
          insert.execute([
            trackId,
            position++,
            version.key,
            version.accessKey,
            version.artist,
            version.title,
            version.album,
            version.coverUrl,
            version.coverLargeUrl,
            version.listedSec,
            version.file?.seconds,
            version.file?.bytes,
            version.official ? 1 : 0,
            version.vkTrackId,
            at,
            version.albumKey,
            version.albumAccessKey,
            switch (creditsToJson(version.artists)) {
              null => null,
              final credits => jsonEncode(credits),
            },
          ]);
        }
      } finally {
        insert.close();
      }
    });
  }

  /// The uploads of [trackId]'s song [provider]'s search found last, in the
  /// order found, and when; null when it was never searched there. Another
  /// service's search that found nothing gives an empty list and its time.
  ({List<SongVersion> versions, int foundAtMs})? foundVersions(
    int trackId, {
    UploadProvider provider = UploadProvider.vk,
  }) {
    final rows = _db.select(
      'SELECT * FROM found_versions WHERE track_id = ? '
      'AND ${_providerKeys(provider)} ORDER BY position',
      [trackId],
    );
    final int foundAtMs;
    if (provider == UploadProvider.vk) {
      if (rows.isEmpty) return null;
      foundAtMs = rows.first['found_at_ms'] as int;
    } else {
      final searched = _db.select(
        'SELECT searched_at_ms FROM version_searches '
        'WHERE track_id = ? AND provider = ?',
        [trackId, provider.name],
      );
      if (searched.isEmpty) return null;
      foundAtMs = searched.first['searched_at_ms'] as int;
    }
    return (
      versions: [
        for (final row in rows)
          SongVersion(
            key: row['file_key'] as String,
            accessKey: row['access_key'] as String?,
            artist: row['artist'] as String,
            title: row['title'] as String,
            album: row['album'] as String?,
            albumKey: row['album_key'] as String?,
            albumAccessKey: row['album_access_key'] as String?,
            coverUrl: row['cover_url'] as String?,
            coverLargeUrl: row['cover_large_url'] as String?,
            listedSec: row['listed_sec'] as int,
            file: switch ((row['seconds'], row['bytes'])) {
              (final num seconds, final int bytes) => FileFacts(
                bytes: bytes,
                seconds: seconds.toDouble(),
              ),
              _ => null,
            },
            official: row['official'] == 1,
            vkTrackId: row['vk_track_id'] as int?,
            artists: switch (row['artists']) {
              final String json => creditsFromJson(jsonDecode(json)),
              _ => const [],
            },
          ),
      ],
      foundAtMs: foundAtMs,
    );
  }

  /// How VK's file for row [trackId] plays, from its stored print; null
  /// when there is none, it found no file, or it was read when VK listed
  /// another length.
  FileFacts? printedFileOf(int trackId) {
    final rows = _db.select(
      '''
      SELECT p.bytes, p.seconds FROM vk_file_prints p
      JOIN tracks t ON t.id = p.track_id AND t.duration_sec = p.listed_sec
      WHERE p.track_id = ?
      ''',
      [trackId],
    );
    if (rows.isEmpty) return null;
    return switch ((rows.first['seconds'], rows.first['bytes'])) {
      (final num seconds, final int bytes) => FileFacts(
        bytes: bytes,
        seconds: seconds.toDouble(),
      ),
      _ => null,
    };
  }

  /// VK's `track_id` of row [trackId]; null when VK gave none.
  int? vkTrackIdOf(int trackId) =>
      _db.select('SELECT vk_track_id FROM tracks WHERE id = ?', [
            trackId,
          ]).firstOrNull?['vk_track_id']
          as int?;

  // Settings.

  /// The stored value of setting [key], or null when never set.
  String? readSetting(String key) {
    final rows = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  /// Stores [value] for [key]; null removes the setting.
  void writeSetting(String key, String? value) => value == null
      ? _db.execute('DELETE FROM settings WHERE key = ?', [key])
      : _db.execute(
          'INSERT INTO settings (key, value) VALUES (?, ?) '
          'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
          [key, value],
        );

  /// Writes a consistent copy of the library to [path] (replacing a file
  /// there), for a backup: one self-contained file (no WAL beside it).
  ///
  /// The whole library goes in one step. In steps, every write by another
  /// connection (the sync) starts the copy over, so it could run as long as
  /// a sync does (review 1); one step of a few MB takes a few milliseconds.
  Future<void> copyTo(String path) async {
    for (final suffix in const ['', '-wal', '-shm', '-journal']) {
      final file = File('$path$suffix');
      if (file.existsSync()) file.deleteSync();
    }
    final copy = sqlite3.open(path);
    try {
      await _db.backup(copy, nPage: -1).drain<void>();
      copy.execute('PRAGMA journal_mode = DELETE');
    } finally {
      copy.close();
    }
  }

  void close() => _db.close();
}

/// Replaces the stored artists of one library row when they differ.
class _ArtistCreditWriter {
  _ArtistCreditWriter(Database db)
    : _read = db.prepare(
        'SELECT vk_artist_id, name, domain, featured FROM track_artists '
        'WHERE track_id = ? ORDER BY position',
      ),
      _clear = db.prepare('DELETE FROM track_artists WHERE track_id = ?'),
      _insert = db.prepare(
        'INSERT INTO track_artists '
        '(track_id, position, vk_artist_id, name, domain, featured) '
        'VALUES (?, ?, ?, ?, ?, ?)',
      );

  final PreparedStatement _read;
  final PreparedStatement _clear;
  final PreparedStatement _insert;

  /// Stores [credits] for row [trackId]; true when that changed anything.
  bool write(int trackId, List<ArtistCredit> credits) {
    final stored = [
      for (final row in _read.select([trackId]))
        ArtistCredit(
          vkId: row['vk_artist_id'] as String,
          name: row['name'] as String,
          domain: row['domain'] as String?,
          featured: row['featured'] == 1,
        ),
    ];
    if (sameCredits(stored, credits)) return false;
    _clear.execute([trackId]);
    for (final (position, credit) in credits.indexed) {
      _insert.execute([
        trackId,
        position,
        credit.vkId,
        credit.name,
        credit.domain,
        if (credit.featured) 1 else 0,
      ]);
    }
    return true;
  }

  void close() {
    _read.close();
    _clear.close();
    _insert.close();
  }
}

/// One readable song file the app wrote: [name] in [folder], [bytes] long,
/// made from the stored audio at [audioPath] when it was [audioBytes] long;
/// its tag carries [ownId].
class ReadableFileRecord {
  const ReadableFileRecord({
    required this.trackId,
    required this.ownId,
    required this.folder,
    required this.name,
    required this.audioPath,
    required this.audioBytes,
    required this.bytes,
  });

  final int trackId;
  final String ownId;
  final String folder;
  final String name;
  final String audioPath;
  final int audioBytes;
  final int bytes;
}

/// The SQL condition on `file_key` for [provider]'s uploads (see
/// [UploadRef.parse]: VK keys hold no colon).
String _providerKeys(UploadProvider provider) => switch (provider) {
  UploadProvider.vk => "instr(file_key, ':') = 0",
  UploadProvider.soundcloud =>
    "file_key LIKE '${UploadRef.soundCloudPrefix}:%'",
  UploadProvider.unknown =>
    "instr(file_key, ':') > 0 "
        "AND file_key NOT LIKE '${UploadRef.soundCloudPrefix}:%'",
};
