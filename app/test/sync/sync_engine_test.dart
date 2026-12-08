// The sync engine (plan 15 E1c) with real libraries and the real server
// code on a local port (local_server.dart): Turn on, rounds between two
// and three devices, a server restored from an older backup, a group the
// server lost, and a server that claims too much of a device.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/device_list.dart';
import 'package:ownsemble/devices/sync_api.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/devices/sync_ids.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/devices/sync_snapshot.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium.dart';

import 'device_support.dart';
import 'local_server.dart';

void main() {
  final missing = localServerMissing();
  late Sodium sodium;

  setUpAll(() async {
    if (missing != null) return;
    sodium = await SodiumInit.init();
  });

  /// [joiner] joins [shower]'s group the way pairing ends (E1d builds the
  /// QR exchange): [shower] puts the next list adding it, [joiner] gets the
  /// group key and starts recording.
  Future<void> join(Device joiner, Device shower, String url) async {
    final seed = sodium.randombytes.buf(32);
    final token = DeviceToken.random(sodium);
    final signer = SyncSigner.fromSeed(sodium, seed);
    final mine = shower.identity!;
    final showerSigner = SyncSigner.fromSeed(sodium, mine.seed);
    final device = uuidV7();
    final next = SignedDeviceList.sign(
      mine.current!.next(
        by: mine.device,
        add: ListedDevice(
          device: device,
          sign: signer.publicKey,
          token: fromB64url(token.hash),
        ),
      ),
      showerSigner,
    );
    final anonymous = SyncApi(url);
    await anonymous.putLists(mine.group, [next]);
    anonymous.close();
    joiner.identity = SyncIdentity(
      server: url,
      group: mine.group,
      device: device,
      seed: seed,
      token: token.bytes,
      groupKey: mine.groupKey,
      lists: [...mine.lists, next],
    );
    startRecording(joiner.store, joiner.identity!, deviceName: joiner.name);
  }

  test('Turn on refuses a wrong pass and a missing server', () async {
    final server = await LocalSyncServer.start();
    try {
      final pc = Device('PC');
      final api = SyncApi(server.url);
      await expectLater(
        turnOn(
          store: pc.store,
          sodium: sodium,
          api: api,
          server: server.url,
          pass: 'wrong',
          deviceName: 'PC',
        ),
        throwsA(
          isA<TurnOnFailed>().having(
            (e) => e.problem,
            'problem',
            TurnOnProblem.wrongPass,
          ),
        ),
      );
      api.close();
      expect(pc.store.changes.recording, isFalse);
    } finally {
      await server.stop();
    }
    final gone = SyncApi(server.url);
    await expectLater(
      turnOn(
        store: Device('PC').store,
        sodium: sodium,
        api: gone,
        server: server.url,
        pass: localServerPass,
        deviceName: 'PC',
      ),
      throwsA(
        isA<TurnOnFailed>().having(
          (e) => e.problem,
          'problem',
          TurnOnProblem.noServer,
        ),
      ),
    );
    gone.close();
  }, skip: missing);

  test(
    'two devices: rows from before sync, then edits both ways, then a '
    'server restored from an older backup, and a third device from its '
    'snapshot',
    () async {
      var server = await LocalSyncServer.start();
      final backup = Directory.systemTemp.createTempSync('ownsemble_backup_');
      try {
        final pc = Device('PC (Windows)');
        final phone = Device('Redmi Note 14 Pro');
        // Made before sync: they travel through the Turn-on step.
        pc.store.addFavorite(pc.ids[0], atMs: 1000);
        pc.store.addPlay(pc.ids[1], atMs: 2000);
        pc.store.addPlay(pc.ids[2], atMs: 3000);

        final on = await pc.turnOnAt(sodium, server.url, server: server.url);
        expect(
          on.recoveryCode,
          matches(RegExp(r'^([2-9A-Z]{4}-){5}[2-9A-Z]{4}$')),
        );
        expect(on.recorded, greaterThanOrEqualTo(3));
        var report = await pc.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);
        expect(report.sent, pc.store.changes.ownSeq);
        expect(report.identity.committedSeq, pc.store.changes.ownSeq);

        await join(phone, pc, server.url);
        report = await phone.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);
        expect(phone.favorites(), {'vk:1_1'});
        expect(phone.plays(), 2);
        expect(phone.store.deviceNames(), {
          pc.identity!.device: 'PC (Windows)',
          phone.identity!.device: 'Redmi Note 14 Pro',
        });

        // The PC follows the list that added the phone and gets its name.
        report = await pc.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);
        expect(pc.identity!.current!.epoch, 2);
        expect(pc.store.deviceNames().values, contains('Redmi Note 14 Pro'));

        // The server's nightly backup, taken now.
        await server.stop(keepData: true);
        _copyDir(server.data, backup);
        server = await LocalSyncServer.start(data: server.data);

        // Edits on both sides after the backup.
        phone.store.addFavorite(phone.ids[2]);
        phone.store.addPlay(phone.ids[0]);
        pc.store.removeFavorite(pc.ids[0]);
        expect(
          (await phone.round(sodium, server.url)).state,
          SyncState.upToDate,
        );
        expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
        expect(
          (await phone.round(sodium, server.url)).state,
          SyncState.upToDate,
        );
        expect(pc.favorites(), {'vk:1_3'});
        expect(phone.favorites(), {'vk:1_3'});
        expect(pc.plays(), 3);
        expect(phone.plays(), 3);

        // The server comes back from the backup: it lost the phone's edits
        // and the PC's removal. The PC notices and writes a snapshot.
        await server.stop();
        final restored = Directory.systemTemp.createTempSync('ownsemble_rest_');
        _copyDir(backup, restored);
        server = await LocalSyncServer.start(data: restored);
        report = await pc.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);
        expect(report.wroteSnapshot, isTrue);
        report = await phone.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);

        // A third device starts from the snapshot: the phone's changes from
        // before the restore are in no batch, so the server answers 410.
        final laptop = Device('Laptop');
        await join(laptop, pc, server.url);
        report = await laptop.round(sodium, server.url);
        expect(report.state, SyncState.upToDate, reason: report.detail);
        expect(report.appliedSnapshot, isTrue);
        expect(laptop.favorites(), {'vk:1_3'});
        expect(laptop.plays(), 3);
        expect(laptop.store.deviceNames().length, 3);
      } finally {
        await server.stop();
        backup.deleteSync(recursive: true);
      }
    },
    skip: missing,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('a group the server does not have: Turn on again', () async {
    var server = await LocalSyncServer.start();
    try {
      final pc = Device('PC');
      await pc.turnOnAt(sodium, server.url, server: server.url);
      expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
      // Restored from a backup older than the group.
      await server.stop();
      server = await LocalSyncServer.start();
      final report = await pc.round(sodium, server.url);
      expect(report.state, SyncState.noGroup, reason: report.detail);
    } finally {
      await server.stop();
    }
  }, skip: missing);

  test('a snapshot claiming more of this device than it made stops its '
      'uploads (open point 11)', () async {
    final server = await LocalSyncServer.start();
    try {
      final pc = Device('PC');
      final phone = Device('Phone');
      await pc.turnOnAt(sodium, server.url, server: server.url);
      await join(phone, pc, server.url);
      expect((await phone.round(sodium, server.url)).state, SyncState.upToDate);
      // A buggy PC writes a snapshot covering 1,000,000 of the phone.
      final identity = pc.identity!;
      final api = pc.api(server.url);
      final upload = await api.openUpload();
      final keys = SyncKeys.fromGroupKey(sodium, identity.groupKey);
      final sealed = SyncSeal(sodium, keys, group: identity.group).sealSnapshot(
        SyncSnapshot(
          group: identity.group,
          by: identity.device,
          number: upload.number,
          covers: {phone.identity!.device: 1000000},
          changes: const [],
        ),
        SyncSigner.fromSeed(sodium, identity.seed),
      );
      await api.putChunk(upload.number, 0, sealed.chunks.single);
      await api.commitUpload(upload.number, sealed.header, sealed.signature);
      api.close();
      phone.store.addFavorite(phone.ids[1]);
      pc.store.addFavorite(pc.ids[2]);
      expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
      final report = await phone.round(sodium, server.url);
      expect(report.state, SyncState.serverAhead, reason: report.detail);
      expect(report.sent, 0);
      // Uploads stop, downloads go on.
      expect(phone.favorites(), containsAll(['vk:1_3']));
    } finally {
      await server.stop();
    }
  }, skip: missing);

  test('a retried Turn on with the same plan makes no second group', () async {
    final server = await LocalSyncServer.start(maxGroups: 1);
    try {
      final pc = Device('PC');
      final plan = TurnOnPlan.make(sodium, server: server.url);
      Future<TurnedOn> attempt(Device device, TurnOnPlan plan) async {
        final api = SyncApi(server.url);
        try {
          return await turnOn(
            store: device.store,
            sodium: sodium,
            api: api,
            server: server.url,
            pass: localServerPass,
            deviceName: device.name,
            plan: plan,
          );
        } finally {
          api.close();
        }
      }

      final first = await attempt(pc, plan);
      // The answer was lost; the user tries again: the same group.
      final again = await attempt(pc, plan);
      expect(again.identity.group, first.identity.group);
      expect(again.recoveryCode, first.recoveryCode);
      // A fresh plan would need a second place, and this server has one.
      await expectLater(
        attempt(Device('Other'), TurnOnPlan.make(sodium, server: server.url)),
        throwsA(
          isA<TurnOnFailed>().having(
            (e) => e.problem,
            'problem',
            TurnOnProblem.serverFull,
          ),
        ),
      );
      pc.identity = again.identity;
      expect(again.identity.committedSeq, pc.store.changes.ownSeq);
      expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
    } finally {
      await server.stop();
    }
  }, skip: missing);

  test('a library restored from an older backup sends nothing', () async {
    final server = await LocalSyncServer.start();
    try {
      final pc = Device('PC');
      await pc.turnOnAt(sodium, server.url, server: server.url);
      expect((await pc.round(sodium, server.url)).state, SyncState.upToDate);
      // The identity saw more committed than the library now holds.
      pc.identity = pc.identity!.copyWith(
        committedSeq: pc.store.changes.ownSeq + 5,
      );
      pc.store.addFavorite(pc.ids[1]);
      final report = await pc.round(sodium, server.url);
      expect(report.state, SyncState.failed);
      expect(report.detail, startsWith('rolled back'));
      expect(report.sent, 0);
    } finally {
      await server.stop();
    }
  }, skip: missing);
}

void _copyDir(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final entity in from.listSync()) {
    if (entity is File) {
      entity.copySync(p.join(to.path, p.basename(entity.path)));
    }
  }
}
