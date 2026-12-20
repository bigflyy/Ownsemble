import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/file_print.dart';
import 'package:ownsemble/library/library_schema.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Takes back what version 6 added, for tests that rebuild an older library
/// from a new one.
void dropVersion6(Database db) {
  dropVersion7(db);
  db.execute('DROP TABLE song_versions');
}

/// Takes back what version 12 added (play count indexes).
void dropVersion12(Database db) {
  db.execute('DROP INDEX history_by_time');
  db.execute('DROP INDEX history_by_track');
  db.execute(
    'CREATE INDEX history_by_track ON history (track_id, played_at_ms)',
  );
}

/// Takes back what version 10 added (album links of found uploads).
void dropVersion10(Database db) {
  dropVersion12(db);
  db.execute('ALTER TABLE found_versions DROP COLUMN album_key');
  db.execute('ALTER TABLE found_versions DROP COLUMN album_access_key');
}

/// Takes back what version 9 added (play details).
void dropVersion9(Database db) {
  dropVersion10(db);
  for (final column in ['listened_ms', 'started', 'shuffle', 'ended']) {
    db.execute('ALTER TABLE history DROP COLUMN $column');
  }
}

/// Takes back what version 8 added (found versions).
void dropVersion8(Database db) {
  dropVersion9(db);
  db.execute('DROP TABLE found_versions');
}

/// Takes back what version 7 added (file prints, Stage L).
void dropVersion7(Database db) {
  dropVersion8(db);
  db.execute('DROP TABLE vk_file_prints');
  db.execute('ALTER TABLE tracks DROP COLUMN same_likely');
}

/// Takes back what versions 5 and 6 added, for tests that rebuild an older
/// library from a new one.
void dropVersion5(Database db) {
  dropVersion6(db);
  db.execute('DROP INDEX tracks_by_album');
  db.execute('ALTER TABLE tracks DROP COLUMN vk_album_key');
  db.execute('ALTER TABLE tracks DROP COLUMN vk_album_access_key');
}

/// Takes back what versions 4 and 5 added, for tests that rebuild an older
/// library from a new one.
void dropVersion4(Database db) {
  dropVersion5(db);
  db.execute('DROP INDEX tracks_copies');
  db.execute('ALTER TABLE tracks DROP COLUMN same_as');
  db.execute('ALTER TABLE tracks DROP COLUMN vk_track_id');
  db.execute('ALTER TABLE sources DROP COLUMN color');
  db.execute('ALTER TABLE sources DROP COLUMN removed_at_ms');
}

/// Writes a library in the speed-gate format (schema version 0).
void writeGateLibrary(String path) {
  final db = sqlite3.open(path);
  db.execute('''
    CREATE TABLE tracks (
      id INTEGER PRIMARY KEY,
      source TEXT NOT NULL,
      source_key TEXT,
      access_key TEXT,
      artist TEXT NOT NULL,
      title TEXT NOT NULL,
      album TEXT,
      duration_sec INTEGER NOT NULL,
      added_at INTEGER NOT NULL,
      local_path TEXT,
      UNIQUE (source, source_key)
    )
  ''');
  db.execute('CREATE INDEX tracks_by_added ON tracks (added_at DESC, id DESC)');
  final cached = p.join('cache', 'vk_1_10.mp3');
  final insert = db.prepare('''
    INSERT INTO tracks (id, source, source_key, access_key, artist, title,
                        album, duration_sec, added_at, local_path)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
  ''');
  insert.execute([
    5, 'vk', '1_10', 'key', 'Кино', 'Звезда по имени Солнце', 'Звезда', //
    225, 300, cached,
  ]);
  insert.execute([
    6, 'vk', '1_11', null, 'Сплин', 'Выхода нет', null, 236, 200, //
    p.join('cache', 'missing.mp3'),
  ]);
  insert.execute([
    7, 'generated', 'gen-2026-0', null, 'Группа Ёж', 'Ёлка', null, 180, //
    100, cached,
  ]);
  insert.close();
  db.close();
}

void main() {
  late Directory dir;
  late String dbPath;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_migration');
    dbPath = p.join(dir.path, 'library.db');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  int versionOf(String path) {
    final db = sqlite3.open(path);
    try {
      return db.select('PRAGMA user_version').first.values.first as int;
    } finally {
      db.close();
    }
  }

  test('a new library starts at the current version', () {
    LibraryStore.open(dbPath).close();
    expect(versionOf(dbPath), librarySchemaVersion);
  });

  test('the speed-gate library moves over with ids, text and files', () {
    writeGateLibrary(dbPath);
    final audio = File(p.join(dir.path, 'cache', 'vk_1_10.mp3'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List.filled(1234, 0));

    final store = LibraryStore.open(dbPath);
    addTearDown(store.close);
    expect(versionOf(dbPath), librarySchemaVersion);

    final tracks = {for (final t in store.loadAll()) t.id: t};
    expect(tracks.keys, [5, 6, 7]);
    expect(tracks[5]!.title, 'Звезда по имени Солнце');
    expect(tracks[5]!.album, 'Звезда');
    expect(tracks[5]!.accessKey, 'key');
    expect(tracks[7]!.artist, 'Группа Ёж');

    // The existing file is kept as plain cache; the missing one is dropped.
    expect(tracks[5]!.localPath, p.join('cache', 'vk_1_10.mp3'));
    expect(tracks[5]!.isDownloaded, isFalse);
    expect(tracks[6]!.isCached, isFalse);
    // Filler songs borrow that file and are pinned so it is never evicted.
    expect(tracks[7]!.localPath, p.join('cache', 'vk_1_10.mp3'));
    expect(tracks[7]!.isDownloaded, isTrue);
    expect(audio.existsSync(), isTrue);

    final sources = {for (final s in store.sources()) s.kind: s};
    expect(sources[TrackSource.vk]!.account, isNull);
    expect(sources[TrackSource.vk]!.songCount, 2);
    expect(sources[TrackSource.generated]!.account, 'generator');
    expect(tracks[5]!.sourceId, sources[TrackSource.vk]!.id);

    // The first sync of the test account takes over the carried-over songs.
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    expect(vk, sources[TrackSource.vk]!.id);
    expect(
      store.upsertAll(vk, [
        const NewTrack(
          sourceKey: '1_10',
          artist: 'Кино',
          title: 'Звезда по имени Солнце',
          durationSec: 225,
          addedAt: 300,
        ),
      ]),
      [5],
    );
  });

  test('opening an upgraded library again changes nothing', () {
    writeGateLibrary(dbPath);
    LibraryStore.open(dbPath).close();
    final store = LibraryStore.open(dbPath);
    addTearDown(store.close);
    expect(store.count(), 3);
    expect(store.sources(), hasLength(2));
  });

  test('version 1 gains the cover sizes and keeps its songs', () {
    // A current library taken back to version 1.
    final store = LibraryStore.open(dbPath);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Сплин',
        title: 'Выхода нет',
        durationSec: 236,
        addedAt: 5,
        coverUrl: 'https://example.invalid/135.jpg',
      ),
    ]);
    store.close();
    final db = sqlite3.open(dbPath);
    db.execute('ALTER TABLE tracks DROP COLUMN cover_mid_url');
    db.execute('ALTER TABLE tracks DROP COLUMN cover_full_url');
    db.execute('DROP TABLE vk_album_titles');
    dropVersion4(db);
    db.execute('PRAGMA user_version = 1');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final track = migrated.loadAll().single;
    expect(track.title, 'Выхода нет');
    expect(track.coverUrl, 'https://example.invalid/135.jpg');
    expect(track.coverMidUrl, isNull);
    expect(track.coverFullUrl, isNull);
  });

  test('version 2 gains the album titles and keeps its songs', () {
    // A current library taken back to version 2.
    final store = LibraryStore.open(dbPath);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Сплин',
        title: 'Выхода нет',
        album: 'unnamed',
        durationSec: 236,
        addedAt: 5,
      ),
    ]);
    store.close();
    final db = sqlite3.open(dbPath);
    db.execute('DROP TABLE vk_album_titles');
    dropVersion4(db);
    db.execute('PRAGMA user_version = 2');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.loadAll().single.title, 'Выхода нет');
    expect(migrated.vkAlbumTitles(), isEmpty);

    migrated.saveVkAlbumTitle('-2_7', 'Молодость и панк-рок');
    expect(migrated.vkAlbumTitles(), {'-2_7': 'Молодость и панк-рок'});
  });

  test('version 5 gains the song versions and keeps its songs', () {
    final store = LibraryStore.open(dbPath);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final id = store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_10788',
        artist: 'Операция Пластилин',
        title: 'Ты и я',
        durationSec: 219,
        addedAt: 5,
      ),
    ]).single;
    store.close();
    final db = sqlite3.open(dbPath);
    dropVersion6(db);
    db.execute('PRAGMA user_version = 5');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.loadAll().single.title, 'Ты и я');
    expect(migrated.versionChoices(), isEmpty);
    migrated.saveVersionChoice(
      VersionChoice(
        trackId: id,
        state: VersionState.suggested,
        fileKey: '-2001_42',
        fileAccessKey: 'k',
        fileSeconds: 219.2,
        ownSeconds: 226.5,
        ownBytes: 9062443,
        listedSec: 219,
        decidedAtMs: 7,
      ),
    );
    final choice = migrated.versionChoices()[id]!;
    expect(choice.state, VersionState.suggested);
    expect(choice.fileKey, '-2001_42');
    expect(choice.fileSeconds, 219.2);
    expect(choice.ownBytes, 9062443);
    migrated.removeVersionChoice(id);
    expect(migrated.versionChoices(), isEmpty);
  });

  test('version 6 gains file prints and keeps its merges', () {
    final store = LibraryStore.open(dbPath);
    final first = store.ensureSource(TrackSource.vk, account: '1', name: 'A');
    final second = store.ensureSource(TrackSource.vk, account: '2', name: 'B');
    NewTrack song(String key) => NewTrack(
      sourceKey: key,
      artist: 'Земфира',
      title: 'Хочешь?',
      durationSec: 200,
      addedAt: 5,
      vkTrackId: 7,
    );
    final a = store.upsertAll(first, [song('1_1')]).single;
    final b = store.upsertAll(second, [song('2_1')]).single;
    store.close();
    final db = sqlite3.open(dbPath);
    dropVersion7(db);
    db.execute('PRAGMA user_version = 6');
    // A merge made by the old rule (track_id and length only).
    db.execute('UPDATE tracks SET same_as = ? WHERE id = ?', [a, b]);
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    // The old merge stays until the next sync has read both files.
    expect(migrated.loadAll().single.copies.single.likely, isFalse);
    expect(migrated.mergeSameSongs().changed, isFalse);
    expect(migrated.printsToRead().map((row) => row.trackId), [a, b]);
    migrated.savePrints({
      a: const FilePrint(bytes: 10, sample: 1, seconds: 200),
      b: const FilePrint(bytes: 12, sample: 2, seconds: 200),
    });
    expect(migrated.mergeSameSongs().unmerged, 1);
    expect(migrated.loadAll(), hasLength(2));
  });

  test('version 7 gains the found versions and keeps its choices', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'A');
    final id = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Kaleo',
        title: 'Way Down We Go',
        durationSec: 219,
        addedAt: 5,
      ),
    ]).single;
    store.saveVersionChoice(
      VersionChoice(
        trackId: id,
        state: VersionState.suggested,
        fileKey: '2_2',
        fileSeconds: 219.6,
        ownSeconds: 213.7,
        listedSec: 219,
        decidedAtMs: 1,
      ),
    );
    // "Nothing matches", stored when VK's search answered with no songs.
    final none = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_2',
        artist: 'Операция Пластилин',
        title: 'Ты и я',
        durationSec: 219,
        addedAt: 6,
      ),
    ]).single;
    store.saveVersionChoice(
      VersionChoice(
        trackId: none,
        state: VersionState.none,
        ownSeconds: 226.5,
        listedSec: 219,
        decidedAtMs: 1,
      ),
    );
    store.close();
    final db = sqlite3.open(dbPath);
    dropVersion8(db);
    db.execute('PRAGMA user_version = 7');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.versionChoices()[id]?.fileKey, '2_2');
    expect(migrated.foundVersions(id), isNull);
    // Decided again by the next check.
    expect(migrated.versionChoices().containsKey(none), isFalse);
  });

  test('version 8 gains play details and keeps its plays', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'A');
    final id = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Сплин',
        title: 'Выхода нет',
        durationSec: 230,
        addedAt: 5,
      ),
    ]).single;
    store
      ..addPlay(id, atMs: 100)
      ..addPlay(id, atMs: 200)
      ..close();
    final db = sqlite3.open(dbPath);
    dropVersion9(db);
    db.execute('PRAGMA user_version = 8');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final plays = migrated.history();
    expect(plays.map((e) => e.playedAtMs), [200, 100]);
    expect(plays.map((e) => e.listenedMs), [null, null]);
    expect(plays.map((e) => e.ended), [null, null]);
  });

  test('version 9 gains album links for found uploads, keeping the lists', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'A');
    final id = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Сплин',
        title: 'Выхода нет',
        durationSec: 230,
        addedAt: 5,
      ),
    ]).single;
    store
      ..saveFoundVersions(id, [
        const SongVersion(
          key: '5_9',
          artist: 'Сплин',
          title: 'Выхода нет',
          album: 'Гранатовый альбом',
          listedSec: 230,
        ),
      ])
      ..close();
    final db = sqlite3.open(dbPath);
    dropVersion10(db);
    db.execute('PRAGMA user_version = 9');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final found = migrated.foundVersions(id)!.versions.single;
    expect(found.album, 'Гранатовый альбом');
    expect(found.albumKey, isNull);
  });

  test('version 10 expires found lists whose named albums have no link', () {
    // User, 2026-11-06: an upload's album opened empty, since the list was
    // found before version 10 kept album links. Searched again, it gets them.
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'A');
    final ids = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Аффинаж',
        title: 'Отличник',
        durationSec: 200,
        addedAt: 5,
      ),
      const NewTrack(
        sourceKey: '1_2',
        artist: 'Сплин',
        title: 'Выхода нет',
        durationSec: 230,
        addedAt: 4,
      ),
    ]);
    store
      ..saveFoundVersions(ids[0], [
        const SongVersion(
          key: '5_9',
          artist: 'Аффинаж',
          title: 'Отличник',
          album: 'Снаружи мажор внутри минор',
          listedSec: 200,
        ),
      ], atMs: 1000)
      ..saveFoundVersions(ids[1], [
        const SongVersion(
          key: '6_9',
          artist: 'Сплин',
          title: 'Выхода нет',
          album: 'Гранатовый альбом',
          albumKey: '-7_1',
          listedSec: 230,
        ),
        const SongVersion(
          key: '6_8',
          artist: 'Сплин',
          title: 'Выхода нет',
          listedSec: 230,
        ),
      ], atMs: 1000)
      ..close();
    final db = sqlite3.open(dbPath);
    db.execute('PRAGMA user_version = 10');
    db.close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.foundVersions(ids[0])?.foundAtMs, 0, reason: 'expired');
    expect(migrated.foundVersions(ids[0])?.versions, hasLength(1));
    expect(migrated.foundVersions(ids[1])?.foundAtMs, 1000, reason: 'kept');
  });

  test('version 11 gets the play count indexes and keeps its plays', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final id = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Кино',
        title: 'Кукушка',
        durationSec: 398,
        addedAt: 0,
      ),
    ]).single;
    store
      ..addPlay(id, atMs: 1000)
      ..close();
    final db = sqlite3.open(dbPath);
    dropVersion12(db);
    db
      ..execute('PRAGMA user_version = 11')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.songPlays()[id]?.plays, 1);
    expect(migrated.explainSongPlays(), contains('COVERING INDEX'));
  });

  test('version 12 gains favorites and keeps its songs', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    final id = store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Земфира',
        title: 'Хочешь?',
        durationSec: 197,
        addedAt: 0,
      ),
    ]).single;
    store.close();
    final db = sqlite3.open(dbPath);
    db
      ..execute('DROP TABLE favorites')
      ..execute('PRAGMA user_version = 12')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.favorites(), isEmpty);
    migrated.addFavorite(id, atMs: 5);
    expect(migrated.favorites(), [(trackId: id, addedAtMs: 5)]);
    expect(migrated.loadAll().single.title, 'Хочешь?');
  });

  test('version 13 gains removed marks and keeps its songs listed', () {
    final store = LibraryStore.open(dbPath);
    final source = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(source, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Земфира',
        title: 'Хочешь?',
        durationSec: 197,
        addedAt: 0,
      ),
    ]);
    store.close();
    final db = sqlite3.open(dbPath);
    db
      ..execute('ALTER TABLE tracks DROP COLUMN removed_at_ms')
      ..execute('PRAGMA user_version = 13')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.loadAll().single.title, 'Хочешь?');
    expect(migrated.markRemoved(source, ['1_1']), 1);
    expect(migrated.loadAll(), isEmpty);
  });

  test('version 17 lyrics gain a meta column and keep their words', () {
    final store = LibraryStore.open(dbPath);
    const lyrics = Lyrics(source: 'vk', lines: [LyricLine('Строка')]);
    store.saveLyrics('vk', '1_1', lyrics, md5: 'm', atMs: 7);
    store.close();
    final db = sqlite3.open(dbPath);
    db
      ..execute('ALTER TABLE lyrics DROP COLUMN meta')
      ..execute('PRAGMA user_version = 17')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final kept = migrated.lyricsOf('vk', '1_1')!;
    expect(kept.lyrics, lyrics);
    expect(kept.meta, isNull);
    migrated.saveLyrics('lrclib', '1_1', lyrics, meta: '{"id":"5"}', atMs: 8);
    expect(migrated.lyricsOf('lrclib', '1_1')!.meta, '{"id":"5"}');
  });

  test('version 18 gains kept lyrics picks; lyrics rows stay', () {
    final store = LibraryStore.open(dbPath);
    const lyrics = Lyrics(source: 'lrclib', lines: [LyricLine('Строка')]);
    store.saveLyrics('lrclib', '1_1', lyrics, meta: '{"id":"5"}', atMs: 7);
    store.close();
    final db = sqlite3.open(dbPath);
    db
      ..execute('DROP TABLE lyrics_picks')
      ..execute('PRAGMA user_version = 18')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.lyricsOf('lrclib', '1_1')!.lyrics, lyrics);
    expect(migrated.lyricsPickOf('1_1'), isNull);
    migrated.saveLyricsPick('1_1', 'netease');
    expect(migrated.lyricsPickOf('1_1'), 'netease');
    migrated.saveLyricsPick('1_1', 'qq');
    expect(migrated.lyricsPickOf('1_1'), 'qq');
    migrated.saveLyricsPick('1_1', null);
    expect(migrated.lyricsPickOf('1_1'), isNull);
  });

  test('version 19 gains moved lyrics timings; picks stay', () {
    final store = LibraryStore.open(dbPath);
    store.saveLyricsPick('1_1', 'lrclib');
    store.close();
    final db = sqlite3.open(dbPath);
    db
      ..execute('DROP TABLE lyrics_offsets')
      ..execute('PRAGMA user_version = 19')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.lyricsPickOf('1_1'), 'lrclib');
    expect(migrated.lyricsOffsetOf('1_1', 'lrclib'), 0);
    migrated.saveLyricsOffset('1_1', 'lrclib', 1500);
    migrated.saveLyricsOffset('1_1', 'netease', -500);
    expect(migrated.lyricsOffsetOf('1_1', 'lrclib'), 1500);
    migrated.saveLyricsOffset('1_1', 'lrclib', 2000);
    expect(migrated.lyricsOffsetOf('1_1', 'lrclib'), 2000);
    migrated.saveLyricsOffset('1_1', 'lrclib', 0);
    expect(migrated.lyricsOffsetOf('1_1', 'lrclib'), 0);
    expect(migrated.lyricsOffsetOf('1_1', 'netease'), -500);
  });

  test('version 21 forgets outside "none" answers; the rest stays', () {
    // Before plan 10 G4a an outside source answered none for every song
    // whose lyrics have another length (live uploads): asked again now.
    final store = LibraryStore.open(dbPath);
    const lyrics = Lyrics(source: 'lrclib', lines: [LyricLine('Строка')]);
    store
      ..saveLyrics('lrclib', '1_1', null, atMs: 7)
      ..saveLyrics('netease', '1_1', null, atMs: 7)
      ..saveLyrics('vk', '1_1', null, atMs: 7)
      ..saveLyrics('lrclib', '2_2', lyrics, meta: '{"id":"5"}', atMs: 7)
      ..close();
    sqlite3.open(dbPath)
      ..execute('PRAGMA user_version = 21')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.lyricsOf('lrclib', '1_1'), isNull);
    expect(migrated.lyricsOf('netease', '1_1'), isNull);
    expect(migrated.lyricsOf('vk', '1_1'), isNotNull, reason: 'VK keeps its');
    expect(migrated.lyricsOf('vk', '1_1')!.lyrics, isNull);
    expect(migrated.lyricsOf('lrclib', '2_2')!.lyrics, lyrics);
  });

  test('version 24 gains picked hear languages; heard rows stay', () {
    final store = LibraryStore.open(dbPath);
    store.saveHeardLyrics(
      '1_1',
      HeardLyrics(
        outcome: HeardOutcome.noSinging,
        lines: [],
        words: [],
        model: null,
        language: null,
        confidence: 0,
        russianConfidence: 0.99,
        rough: false,
        wordCount: 0,
        loudSeconds: 0.4,
        heardAtMs: 7,
      ),
    );
    store.close();
    sqlite3.open(dbPath)
      ..execute('DROP TABLE hear_languages')
      ..execute('ALTER TABLE heard_lyrics DROP COLUMN asked_language')
      ..execute('PRAGMA user_version = 24')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final heard = migrated.heardLyricsOf('1_1')!;
    expect(heard.outcome, HeardOutcome.noSinging);
    expect(heard.askedLanguage, isNull);
    expect(migrated.hearLanguageOf('1_1'), isNull);
    migrated.saveHearLanguage('1_1', 'en');
    expect(migrated.hearLanguageOf('1_1'), 'en');
  });

  test('version 25 gains fit word times; outside lyrics are asked again', () {
    final store = LibraryStore.open(dbPath);
    const lyrics = Lyrics(source: 'lrclib', lines: [LyricLine('Строка')]);
    store
      ..saveLyrics('lrclib', '1_1', lyrics, atMs: 7)
      ..saveLyrics('vk', '1_1', lyrics, atMs: 7)
      ..saveLyrics('netease', '2_2', null, atMs: 7)
      ..saveLyricsFit(
        '1_1',
        'lrclib',
        const StoredFit(
          lyricsHash: 'x',
          audioBytes: 5,
          starts: [10],
          sureShare: 1,
          fittedAtMs: 7,
        ),
      )
      ..close();
    sqlite3.open(dbPath)
      ..execute('ALTER TABLE lyrics_fits DROP COLUMN words')
      ..execute('PRAGMA user_version = 25')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    final fit = migrated.lyricsFitOf('1_1', 'lrclib')!;
    expect(fit.starts, [10]);
    expect(fit.words, isNull);
    // Found outside lyrics show as before but count as due for a refresh.
    expect(migrated.lyricsOf('lrclib', '1_1')!.lyrics, lyrics);
    expect(migrated.lyricsOf('lrclib', '1_1')!.fetchedAtMs, 0);
    expect(migrated.lyricsOf('vk', '1_1')!.fetchedAtMs, 7, reason: 'VK');
    expect(migrated.lyricsOf('netease', '2_2')!.fetchedAtMs, 7, reason: 'none');
  });

  test('version 31 gains outdated marks; stored files stay current', () {
    final store = LibraryStore.open(dbPath);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, const [
      NewTrack(
        sourceKey: '1_1',
        artist: 'Сплин',
        title: 'Романс',
        durationSec: 200,
        addedAt: 1,
      ),
    ]);
    final id = store.loadAll().single.id;
    store
      ..saveAudioFile(id, 'cache/vk_1_1.mp3', 10, pinned: true)
      ..close();
    sqlite3.open(dbPath)
      ..execute('ALTER TABLE audio_files DROP COLUMN outdated')
      ..execute('PRAGMA user_version = 31')
      ..close();

    final migrated = LibraryStore.open(dbPath);
    addTearDown(migrated.close);
    expect(versionOf(dbPath), librarySchemaVersion);
    expect(migrated.audioOutdated(id), isFalse);
    migrated.markAudioOutdated(id);
    expect(migrated.audioOutdated(id), isTrue);
    migrated.saveAudioFile(id, 'cache/vk_1_1.v2.mp3', 12);
    expect(migrated.audioOutdated(id), isFalse);
  });

  test('a library from a newer build is refused and left alone', () {
    final db = sqlite3.open(dbPath);
    db.execute('PRAGMA user_version = ${librarySchemaVersion + 1}');
    db.close();
    expect(
      () => LibraryStore.open(dbPath),
      throwsA(isA<NewerLibraryException>()),
    );
    expect(versionOf(dbPath), librarySchemaVersion + 1);
  });
}
