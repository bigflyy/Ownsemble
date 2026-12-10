// Every play knows the device it was heard on (plan 16, stage A), so Stats
// can split listening by device. Only the device that began a play ever
// records changes about it, so the author of a play's changes is the
// device that played it; no new field travels in the play changes.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/library_schema.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'sync_support.dart';

/// The two songs every test plays: Cyrillic, so names round trip too.
final songs = [
  song('-1_2', 'Кино', 'Звезда по имени Солнце'),
  song('3_4', 'Ария', 'Беспечный ангел'),
];

/// Which device each play in [store]'s History is from, by song key and
/// play time.
Map<String, String?> devicesOf(LibraryStore store) => {
  for (final h in store.history())
    '${store.songKeyOf(h.trackId)}@${h.playedAtMs}': h.device,
};

void main() {
  test('a play while sync is off has no device: it is this device', () {
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    final vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK');
    final [star, _] = store.upsertAll(vk, songs);
    store.beginPlay(star, start: PlayStart.chosen, shuffle: false, atMs: 1000);
    store.addPlay(star, atMs: 2000);
    expect(devicesOf(store), {'vk:-1_2@2000': null, 'vk:-1_2@1000': null});
  });

  test('a play while sync is on is stamped with this device', () {
    final pc = Install(pcId, songs, account: 42);
    addTearDown(pc.close);
    final star = pc.ids.first;
    pc.store.beginPlay(
      star,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 1000,
    );
    pc.store.addPlay(pc.ids.last, atMs: 2000);
    expect(devicesOf(pc.store), {'vk:3_4@2000': pcId, 'vk:-1_2@1000': pcId});
  });

  test('Turn on stamps the plays from before sync with this device', () {
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    store.changes.wallMs = () => 1700000000000;
    final vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK');
    final [star, angel] = store.upsertAll(vk, songs);
    final play = store.beginPlay(
      star,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 1000,
    );
    store.updatePlay(play, listenedMs: 225000, ended: PlayEnd.finished);
    store.addPlay(angel, atMs: 2000);
    store.changes.start(const DeviceIdentity(pcId));
    store.recordExistingRows(viewsKey: viewsKey);
    expect(devicesOf(store), {'vk:3_4@2000': pcId, 'vk:-1_2@1000': pcId});
  });

  test('a play received from another device names that device', () {
    final pc = Install(pcId, songs, account: 42);
    final phone = Install(phoneId, songs, account: 42);
    addTearDown(pc.close);
    addTearDown(phone.close);
    final onPc = pc.store.beginPlay(
      pc.ids.first,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 1000,
    );
    phone.now += 10;
    phone.store.beginPlay(
      phone.ids.last,
      start: PlayStart.auto,
      shuffle: true,
      atMs: 2000,
    );
    pc.takeFrom(phone);
    phone.takeFrom(pc);
    expect(devicesOf(pc.store), {'vk:3_4@2000': phoneId, 'vk:-1_2@1000': pcId});
    expect(devicesOf(phone.store), devicesOf(pc.store));

    // The play goes on and ends on the PC: the phone still names the PC.
    pc.now += 10;
    pc.store.updatePlay(onPc, listenedMs: 225000, ended: PlayEnd.finished);
    phone.takeFrom(pc);
    expect(devicesOf(phone.store)['vk:-1_2@1000'], pcId);
  });

  test('a play change carries no new field, so 0.1.0 devices read it', () {
    final pc = Install(pcId, songs, account: 42);
    addTearDown(pc.close);
    pc.store.addPlay(pc.ids.first, atMs: 1000);
    final play = pc.held().singleWhere((c) => c.kind == ChangeKind.play.name);
    expect((play.value as Map).keys.toSet(), {
      'song',
      'atMs',
      'started',
      'shuffle',
      'heardMs',
      'ended',
    });

    // A change as a 0.1.0 phone writes it lands with its author.
    final other = Install(phoneId, songs, account: 42);
    addTearDown(other.close);
    other.store.applyReceived([SyncChange.parse(play.wire)]);
    expect(devicesOf(other.store), {'vk:-1_2@1000': pcId});
  });

  test('a device name in Cyrillic round trips beside its plays', () {
    final pc = Install(pcId, songs, account: 42);
    final phone = Install(phoneId, songs, account: 42);
    addTearDown(pc.close);
    addTearDown(phone.close);
    phone.store.changes.record(ChangeKind.device, phoneId, {
      'name': 'Телефон Кирилла (Android)',
    });
    phone.store.addPlay(phone.ids.first, atMs: 1000);
    pc.takeFrom(phone);
    expect(pc.store.deviceNames()[phoneId], 'Телефон Кирилла (Android)');
    final device = pc.store.history().single.device;
    expect(pc.store.deviceNames()[device], 'Телефон Кирилла (Android)');
  });

  group('a synced library from before plays knew their device', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ownsemble_plays'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('gets each play\'s device from its winning change', () {
      final path = p.join(dir.path, 'library.db');
      final phone = Install(phoneId, songs, account: 42);
      addTearDown(phone.close);
      phone.store.addPlay(phone.ids.last, atMs: 3000);

      var store = LibraryStore.open(path);
      store.changes.wallMs = () => 1700000000000;
      final vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK');
      final [star, _] = store.upsertAll(vk, songs);
      store.addPlay(star, atMs: 1000); // before Turn on, never recorded
      store.changes.start(const DeviceIdentity(pcId));
      store.addPlay(star, atMs: 2000);
      store.applyReceived(phone.held());
      store.close();

      // Back to schema 29: History had no device column.
      final db = sqlite3.open(path);
      final columns = db.select('PRAGMA table_info(history)');
      if (columns.any((column) => column['name'] == 'device')) {
        // As version 12 made the play indexes: SQLite drops no indexed column.
        db.execute('DROP INDEX history_by_time');
        db.execute('DROP INDEX history_by_track');
        db.execute(
          'CREATE INDEX history_by_time '
          'ON history (played_at_ms, track_id, listened_ms, ended)',
        );
        db.execute(
          'CREATE INDEX history_by_track '
          'ON history (track_id, played_at_ms, listened_ms, ended)',
        );
        db.execute('ALTER TABLE history DROP COLUMN device');
      }
      db.execute('PRAGMA user_version = 29');
      db.dispose();

      store = LibraryStore.open(path);
      addTearDown(store.close);
      expect(librarySchemaVersion, greaterThan(29));
      expect(devicesOf(store), {
        'vk:3_4@3000': phoneId,
        'vk:-1_2@2000': pcId,
        'vk:-1_2@1000': null,
      });
    });
  });
}
