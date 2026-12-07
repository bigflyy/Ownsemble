import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_schema.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const deviceA = '0189abcd-ef01-7000-8000-00000000000a';
const deviceB = '0189abcd-ef01-7000-8000-00000000000b';

NewTrack song(String key, String artist, String title) => NewTrack(
  sourceKey: key,
  artist: artist,
  title: title,
  durationSec: 200,
  addedAt: 0,
);

void main() {
  late LibraryStore store;
  late int wall;

  setUp(() {
    wall = 1700000000000;
    store = LibraryStore.open(':memory:');
    store.changes.wallMs = () => wall;
  });
  tearDown(() => store.close());

  test('a new library is at schema 29 and records nothing before Turn on', () {
    expect(librarySchemaVersion, greaterThanOrEqualTo(29));
    expect(store.changes.recording, isFalse);
    expect(
      store.changes.record(ChangeKind.device, 'x', {'name': 'PC'}),
      isNull,
    );
    expect(store.changes.summary(), isEmpty);
  });

  group('recording', () {
    setUp(() => store.changes.start(const DeviceIdentity(deviceA)));

    test('numbers changes 1, 2, 3 with no gaps and sums them up', () {
      for (var i = 0; i < 3; i++) {
        wall++;
        store.changes.record(ChangeKind.device, deviceA, {'name': 'PC $i'});
      }
      final own = store.changes.changesOf(deviceA);
      expect([for (final c in own) c.seq], [1, 2, 3]);
      expect(store.changes.ownSeq, 3);
      expect(store.changes.summary(), {deviceA: 3});
      expect(own.last.atMs, wall);
      expect((own.last.value as Map)['name'], 'PC 2');
    });

    test('stores the exact text, Cyrillic unescaped', () {
      final change = store.changes.record(ChangeKind.savedView, 'v', {
        'name': 'Русский рок — «лучшее»',
      })!;
      final stored = store.changes.changesOf(deviceA).single;
      expect(stored.wire, change.wire);
      expect(stored.wire, contains('Русский рок — «лучшее»'));
    });

    test('a failed write leaves no number used', () {
      expect(
        () => store.changes.inTransaction(() {
          store.changes.record(ChangeKind.device, deviceA, {'name': 'x'});
          throw StateError('the write failed');
        }),
        throwsStateError,
      );
      store.changes.record(ChangeKind.device, deviceA, {'name': 'y'});
      expect([for (final c in store.changes.changesOf(deviceA)) c.seq], [1]);
    });

    test('stamps rise even when the wall clock goes back', () {
      final a = store.changes.record(ChangeKind.device, 'k1', {'name': 'a'})!;
      wall -= 60000;
      final b = store.changes.record(ChangeKind.device, 'k2', {'name': 'b'})!;
      expect(b.hlc > a.hlc, isTrue);
    });

    test('a local edit stamps above the shown winner, even one far ahead', () {
      final ahead = SyncChange.write(
        device: deviceB,
        seq: 1,
        kind: ChangeKind.favorite,
        key: 'vk:1_1',
        atMs: wall,
        offsetSec: 0,
        hlc: Hlc(wall + 365 * 24 * 3600 * 1000, 0),
        value: {'on': true, 'addedMs': wall},
      );
      store.changes.storeReceived(ahead);
      final mine = store.changes.record(ChangeKind.favorite, 'vk:1_1', {
        'on': false,
      })!;
      expect(mine.hlc > ahead.hlc, isTrue);
      expect(
        store.changes.winner(ChangeKind.favorite.name, 'vk:1_1')!.id,
        mine.id,
      );
      // Another item is stamped with the clock, not pulled a year ahead.
      final other = store.changes.record(ChangeKind.favorite, 'vk:2_2', {
        'on': false,
      })!;
      expect(other.hlc.ms, lessThan(wall + 60000));
    });

    test('the clock offset from the server corrects stamps', () {
      store.changes.setClockOffset(30000);
      final change = store.changes.record(ChangeKind.device, 'k', {
        'name': 'a',
      })!;
      expect(change.hlc, Hlc(wall + 30000, 0));
      expect(change.atMs, wall, reason: 'at is the device own time');
    });

    test('each change keeps its format beside it, for holding newer ones', () {
      store.changes.storeReceived(
        SyncChange.parse(
          '{"device":"$deviceB","seq":1,"kind":"play","key":"k","format":7,'
          '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
          '"value":null}',
        ),
      );
      store.changes.record(ChangeKind.device, deviceA, {'name': 'PC'});
      expect(store.changes.formatsForTest(), {
        '$deviceB:1': 7,
        '$deviceA:1': 1,
      });
    });

    test('a received change counts in the summary of its device', () {
      for (var seq = 1; seq <= 2; seq++) {
        store.changes.storeReceived(
          SyncChange.write(
            device: deviceB,
            seq: seq,
            kind: ChangeKind.device,
            key: deviceB,
            atMs: 1,
            offsetSec: 0,
            hlc: Hlc(seq, 0),
            value: {'name': 'Redmi'},
          ),
        );
      }
      expect(store.changes.summary(), {deviceB: 2});
      // Stored twice, kept once.
      store.changes.storeReceived(store.changes.changesOf(deviceB).first);
      expect(store.changes.changesOf(deviceB), hasLength(2));
    });

    test('Turn on again does not take the clock from a far-ahead change', () {
      // Review 96 #2: a phone a year ahead sent one change.
      store.changes.storeReceived(
        SyncChange.write(
          device: deviceB,
          seq: 1,
          kind: ChangeKind.device,
          key: deviceB,
          atMs: wall,
          offsetSec: 0,
          hlc: Hlc(wall + 365 * 24 * 3600 * 1000, 0),
          value: {'name': 'Redmi'},
        ),
      );
      store.changes.stop();
      store.changes.start(const DeviceIdentity(deviceA));
      final next = store.changes.record(ChangeKind.device, deviceA, {
        'name': 'PC',
      })!;
      expect(next.hlc.ms, lessThan(wall + 60000));
    });

    test('a write path takes the write lock before it reads', () {
      // Review 96 #1: in WAL mode a read-then-write transaction fails with
      // SQLITE_BUSY_SNAPSHOT when another connection commits in between.
      final dir = Directory.systemTemp.createTempSync('ownsemble_lock');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'library.db');
      final file = LibraryStore.open(path);
      addTearDown(file.close);
      final other = sqlite3.open(path);
      addTearDown(other.close);
      file.transactionForTest(() {
        expect(
          () => other.execute("INSERT INTO settings VALUES ('k', 'v')"),
          throwsA(isA<SqliteException>()),
        );
      });
      other.execute("INSERT INTO settings VALUES ('k', 'v')");
    });

    test('Turn off stops recording and keeps what was recorded', () {
      store.changes.record(ChangeKind.device, deviceA, {'name': 'PC'});
      store.changes.stop();
      expect(store.changes.recording, isFalse);
      expect(
        store.changes.record(ChangeKind.device, deviceA, {'name': 'x'}),
        isNull,
      );
      expect(store.changes.changesOf(deviceA), hasLength(1));
    });
  });

  group('the identity check', () {
    late Directory dir;
    late String path;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('ownsemble_changes');
      path = p.join(dir.path, 'library.db');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    LibraryStore openFile() =>
        LibraryStore.open(path)..changes.wallMs = () => wall;

    test('keeps the device when the library is as far as the identity', () {
      final file = openFile();
      file.changes.start(const DeviceIdentity(deviceA));
      file.changes.record(ChangeKind.device, deviceA, {'name': 'PC'});
      file.close();

      final again = openFile();
      final start = again.changes.start(
        const DeviceIdentity(deviceA, committedSeq: 1),
      );
      expect(start.device, deviceA);
      expect(start.rolledBack, isFalse);
      expect(
        again.changes.record(ChangeKind.device, deviceA, {'name': 'x'})!.seq,
        2,
      );
      again.close();
    });

    test(
      'a library restored from an older backup takes a new device id',
      () async {
        final file = openFile();
        file.changes.start(const DeviceIdentity(deviceA));
        file.changes.record(ChangeKind.device, deviceA, {'name': 'one'});
        final backup = p.join(dir.path, 'backup.db');
        await file.copyTo(backup);
        file.changes.record(ChangeKind.device, deviceA, {'name': 'two'});
        file.changes.record(ChangeKind.device, deviceA, {'name': 'three'});
        file.close();

        final restored = LibraryStore.open(backup)..changes.wallMs = () => wall;
        addTearDown(restored.close);
        final start = restored.changes.start(
          const DeviceIdentity(deviceA, committedSeq: 3),
          newDevice: () => deviceB,
        );
        expect(start.rolledBack, isTrue);
        expect(start.device, deviceB);
        expect(start.previousDevice, deviceA);
        final next = restored.changes.record(ChangeKind.device, deviceB, {
          'name': 'two again',
        })!;
        expect(next.device, deviceB);
        expect(next.seq, 1, reason: 'A:2 is never written with other bytes');
        // A's change 1 stays as it was, now another device's.
        expect(restored.changes.changesOf(deviceA).single.seq, 1);
        expect(restored.changes.summary(), {deviceA: 1, deviceB: 1});
      },
    );

    test('a library copied from another device records under this one', () {
      final file = openFile();
      file.changes.start(const DeviceIdentity(deviceA));
      file.changes.record(ChangeKind.device, deviceA, {'name': 'PC'});
      final start = file.changes.start(const DeviceIdentity(deviceB));
      expect(start.device, deviceB);
      expect(start.rolledBack, isFalse);
      expect(
        file.changes.record(ChangeKind.device, deviceB, {'name': 'x'})!.seq,
        1,
      );
      file.close();
    });
  });

  group('schema 29', () {
    test('a library of schema 28 gains the change log, keeping its rows', () {
      final dir = Directory.systemTemp.createTempSync('ownsemble_v28');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = p.join(dir.path, 'library.db');
      final old = LibraryStore.open(path);
      final vk = old.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      final id = old.upsertAll(vk, [song('1_1', 'Кино', 'Звезда')]).single;
      old.beginPlay(id, start: PlayStart.chosen, shuffle: false, atMs: 5);
      old.createStack('Дорога', atMs: 6);
      old.close();
      sqlite3.open(path)
        ..execute('DROP TABLE sync_changes')
        ..execute('DROP TABLE sync_self')
        ..execute('DROP TABLE sync_have')
        ..execute('DROP INDEX history_by_sync_id')
        ..execute('DROP INDEX stacks_by_sync_id')
        ..execute('DROP INDEX stack_entries_by_sync_id')
        ..execute('ALTER TABLE history DROP COLUMN sync_id')
        ..execute('ALTER TABLE stacks DROP COLUMN sync_id')
        ..execute('ALTER TABLE stack_entries DROP COLUMN sync_id')
        ..execute('ALTER TABLE tracks DROP COLUMN elsewhere')
        ..execute('PRAGMA user_version = 28')
        ..close();

      final migrated = LibraryStore.open(path);
      addTearDown(migrated.close);
      expect(migrated.history().single.trackId, id);
      expect(migrated.stacks().single.name, 'Дорога');
      expect(migrated.changes.recording, isFalse);
      migrated.changes.start(const DeviceIdentity(deviceA));
      expect(
        migrated.changes.record(ChangeKind.device, deviceA, {
          'name': 'PC',
        })!.seq,
        1,
      );
    });

    test('running the step again on a current library changes nothing', () {
      final db = sqlite3.openInMemory();
      addTearDown(db.close);
      migrateLibrary(db);
      db.execute('PRAGMA user_version = 28');
      migrateLibrary(db);
      expect(
        db.select('PRAGMA user_version').first.values.first,
        librarySchemaVersion,
      );
    });
  });

  group('songs not in this library', () {
    late int vk;
    setUp(
      () => vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK'),
    );

    test('show in History by name but are not listed nor an account', () {
      final id = store.elsewhereSong(
        'vk:5_6',
        artist: 'Кино',
        title: 'Группа крови',
        album: 'Группа крови',
        durationSec: 285,
      );
      store.beginPlay(id, start: PlayStart.chosen, shuffle: false, atMs: 1);
      expect(store.loadAll(), isEmpty);
      expect([for (final s in store.sources()) s.id], [vk]);
      final shown = store.loadRemoved().single;
      expect(shown.id, id);
      expect(shown.title, 'Группа крови');
      expect(shown.isGone, isTrue);
      expect(store.songKeyOf(id), 'vk:5_6');
      expect(store.isElsewhere(id), isTrue);
    });

    test('one row per key; new details replace the old', () {
      final first = store.elsewhereSong(
        'vk:5_6',
        artist: 'Кино',
        title: 'Звезда',
        album: null,
        durationSec: 200,
      );
      final again = store.elsewhereSong(
        'vk:5_6',
        artist: 'Кино',
        title: 'Звезда по имени Солнце',
        album: null,
        durationSec: 225,
      );
      expect(again, first);
      expect(store.loadRemoved().single.title, 'Звезда по имени Солнце');
    });

    test("a song this device's account holds is that row, not a new one", () {
      final own = store.upsertAll(vk, [song('5_6', 'Кино', 'Звезда')]).single;
      expect(
        store.elsewhereSong(
          'vk:5_6',
          artist: 'x',
          title: 'y',
          album: null,
          durationSec: 1,
        ),
        own,
      );
      expect(store.isElsewhere(own), isFalse);
      expect(store.loadAll().single.title, 'Звезда');
    });

    test('a removed account does not claim the hidden rows', () {
      store.elsewhereSong(
        'vk:5_6',
        artist: 'Кино',
        title: 'Звезда',
        album: null,
        durationSec: 200,
      );
      final next = store.ensureSource(
        TrackSource.vk,
        account: '43',
        name: 'VK 2',
      );
      expect(next, isNot(vk));
      expect(store.sources(), hasLength(2));
    });
  });
}
