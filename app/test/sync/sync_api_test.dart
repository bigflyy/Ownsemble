// SyncApi (plan 15 E1b) against the real server code on a local port
// (local_server.dart): every route the app uses, and the errors it must
// tell apart.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/device_list.dart';
import 'package:ownsemble/devices/recovery_code.dart';
import 'package:ownsemble/devices/sync_api.dart';
import 'package:ownsemble/devices/sync_ids.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/devices/sync_snapshot.dart';
import 'package:sodium/sodium.dart';

import 'local_server.dart';

/// One test device: its id, signing key and token.
class TestDevice {
  TestDevice(this.sodium)
    : id = uuidV7(),
      signer = SyncSigner.fromSeed(sodium, sodium.randombytes.buf(32)),
      token = DeviceToken.random(sodium);

  final Sodium sodium;
  final String id;
  final SyncSigner signer;
  final DeviceToken token;

  ListedDevice get entry => ListedDevice(
    device: id,
    sign: signer.publicKey,
    token: fromB64url(token.hash),
  );

  SyncApi api(String url, String group) => SyncApi(
    url,
    auth: SyncAuth(group: group, device: id, token: token),
  );
}

String change(String device, int seq) => jsonEncode({
  'device': device,
  'seq': seq,
  'kind': 'favorite',
  'key': 'vk:1_$seq',
  'format': 1,
  'at': {'ms': 1000 + seq, 'offset': 0},
  'hlc': {'ms': 1000 + seq, 'n': 0},
  'base': <String>[],
  'value': {'on': true, 'addedMs': 1000 + seq},
});

void main() {
  final missing = localServerMissing();
  late Sodium sodium;
  late LocalSyncServer server;

  setUpAll(() async {
    if (missing != null) return;
    sodium = await SodiumInit.init();
    server = await LocalSyncServer.start();
  });
  tearDownAll(() async {
    if (missing != null) return;
    await server.stop();
  });

  test('health answers and sets the clock offset', () async {
    final api = SyncApi(server.url);
    expect(await api.health(), isTrue);
    expect(api.clockOffsetMs, isNotNull);
    expect(api.clockOffsetMs!.abs(), lessThan(5000));
    api.close();
  }, skip: missing);

  test('a closed port is unreachable, not an error answer', () async {
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close();
    final api = SyncApi('http://127.0.0.1:$port');
    await expectLater(api.health(), throwsA(isA<SyncUnreachable>()));
    api.close();
  }, skip: missing);

  test(
    'a whole flow: group, batches, lists, changes, snapshot, now, '
    'pairing mailbox, recovery',
    () async {
      final group = uuidV7();
      final groupKey = sodium.randombytes.buf(32);
      final seal = SyncSeal(
        sodium,
        SyncKeys.fromGroupKey(sodium, groupKey),
        group: group,
      );
      final pc = TestDevice(sodium);
      final phone = TestDevice(sodium);
      final recovery = RecoveryKeys.of(sodium, RecoveryCode.random(sodium));
      final first = SignedDeviceList.sign(
        DeviceList.first(
          group: group,
          device: pc.entry,
          recovery: recovery.seal(group: group, groupKey: groupKey),
        ),
        pc.signer,
      );
      final anonymous = SyncApi(server.url);
      final pcApi = pc.api(server.url, group);
      final phoneApi = phone.api(server.url, group);

      // Group creation: the pass decides.
      await expectLater(
        anonymous.createGroup('wrong', first),
        throwsA(
          isA<SyncApiError>()
              .having((e) => e.status, 'status', 403)
              .having((e) => e.code, 'code', 'pass'),
        ),
      );
      await anonymous.createGroup(localServerPass, first);
      var summary = await pcApi.summary();
      expect(summary.epoch, 1);
      expect(summary.recovery, recovery.lookup);
      expect(summary.have, isEmpty);
      expect(summary.snapshot, isNull);

      // Batches: in order; a gap is refused with how far the server holds.
      SealedBatch batchOf(TestDevice device, int from, int to) =>
          seal.sealBatch(
            SyncBatch(
              group: group,
              device: device.id,
              from: from,
              to: to,
              changes: [for (var s = from; s <= to; s++) change(device.id, s)],
            ),
            device.signer,
          );
      expect(await pcApi.uploadBatch(batchOf(pc, 1, 8)), 8);
      await expectLater(
        pcApi.uploadBatch(batchOf(pc, 10, 10)),
        throwsA(
          isA<SyncApiError>()
              .having((e) => e.code, 'code', 'range')
              .having((e) => e.haveSeq, 'have', 8),
        ),
      );

      // The phone is not in the list yet: its token is refused.
      await expectLater(
        phoneApi.summary(),
        throwsA(isA<SyncApiError>().having((e) => e.status, 'status', 401)),
      );
      final second = SignedDeviceList.sign(
        first.list.next(by: pc.id, add: phone.entry),
        pc.signer,
      );
      expect(await anonymous.putLists(group, [second]), 2);
      // The same list again is taken (devices re-send lists after a restore);
      // another epoch 2 list lost the race.
      expect(await anonymous.putLists(group, [second]), 2);
      final rival = SignedDeviceList.sign(
        first.list.next(by: pc.id, add: TestDevice(sodium).entry),
        pc.signer,
      );
      await expectLater(
        anonymous.putLists(group, [rival]),
        throwsA(
          isA<SyncApiError>()
              .having((e) => e.code, 'code', 'notNext')
              .having((e) => e.epoch, 'epoch', 2),
        ),
      );
      final lists = await phoneApi.lists(0);
      expect(lists.map((l) => l.text), [first.text, second.text]);
      expect(checkChain(sodium, lists, group: group).epoch, 2);

      // Changes: the phone gets the PC's batch and opens it.
      final got = await phoneApi.changes({});
      expect(got.more, isFalse);
      final opened = seal.openBatch(
        got.batches.single,
        second.list.batchSigner,
      );
      expect(opened.changes, [for (var s = 1; s <= 8; s++) change(pc.id, s)]);
      expect((await phoneApi.changes({pc.id: 8})).batches, isEmpty);
      await phoneApi.ack({pc.id: 8});

      // Snapshot: none yet, then one written in two 1 MB chunks (the server
      // takes only that chunk size): big random values gzip cannot shrink.
      String bigChange(int seq) => jsonEncode({
        'device': pc.id,
        'seq': seq,
        'kind': 'note',
        'key': 'k$seq',
        'format': 1,
        'at': {'ms': 1, 'offset': 0},
        'hlc': {'ms': 1, 'n': 0},
        'base': <String>[],
        'value': {'pad': base64Url.encode(sodium.randombytes.buf(180000))},
      });
      expect(await phoneApi.snapshot(), isNull);
      final upload = await pcApi.openUpload();
      expect(upload.have, isEmpty);
      final sealed = seal.sealSnapshot(
        SyncSnapshot(
          group: group,
          by: pc.id,
          number: upload.number,
          covers: {pc.id: 8},
          changes: [for (var s = 1; s <= 8; s++) bigChange(s)],
        ),
        pc.signer,
      );
      expect(sealed.chunks.length, greaterThan(1));
      for (final (i, chunk) in sealed.chunks.indexed) {
        await pcApi.putChunk(upload.number, i, chunk);
      }
      await pcApi.commitUpload(upload.number, sealed.header, sealed.signature);
      final listed = (await phoneApi.snapshot())!;
      expect(listed.number, upload.number);
      expect(listed.chunks, sealed.chunks.length);
      final chunks = [
        for (var i = 0; i < listed.chunks; i++)
          await phoneApi.snapshotChunk(listed.number, i),
      ];
      final snapshot = seal.openSnapshot(
        SealedSnapshot(listed.header, chunks, listed.signature),
        (device) => second.list.current(device)?.sign,
      );
      expect(snapshot.covers, {pc.id: 8});
      expect(snapshot.changes.length, 8);
      summary = await phoneApi.summary();
      expect(summary.snapshot!.covers, {pc.id: 8});

      // Now playing.
      await pcApi.putNow(
        seal.sealNow(
          const NowPlaying(
            song: 'vk:1_2',
            positionMs: 1000,
            playing: true,
            queue: ['vk:1_2'],
            index: 0,
            atMs: 5,
          ),
          device: pc.id,
          number: 1,
          signer: pc.signer,
        ),
      );
      final now = await phoneApi.now();
      final read = seal.openNow(
        now.single,
        (device) => second.list.current(device)?.sign,
        slot: pc.id,
      );
      expect(read.now.song, 'vk:1_2');

      // A pairing mailbox: message 1 by an anonymous joiner, 2 by the opener.
      final mailbox = await pcApi.openMailbox();
      await anonymous.postPairMessage(mailbox.token, 1, utf8.encode('{"m":1}'));
      expect(
        utf8.decode((await pcApi.takePairMessage(mailbox.token, 1))!),
        '{"m":1}',
      );
      await pcApi.postPairMessage(mailbox.token, 2, utf8.encode('{"m":2}'));
      expect(
        utf8.decode((await anonymous.takePairMessage(mailbox.token, 2))!),
        '{"m":2}',
      );

      // Recovery lookup by the code's lookup id.
      final found = await anonymous.recovery(recovery.lookup);
      expect(found.group, group);
      expect(found.lists.length, 2);
      await expectLater(
        anonymous.recovery('0' * 32),
        throwsA(isA<SyncApiError>().having((e) => e.code, 'code', 'recovery')),
      );

      // A group the server does not have (restored from an older backup).
      final stranger = pc.api(server.url, uuidV7());
      await expectLater(
        stranger.summary(),
        throwsA(
          isA<SyncApiError>().having((e) => e.isNoGroup, 'no group', true),
        ),
      );

      for (final api in [anonymous, pcApi, phoneApi, stranger]) {
        api.close();
      }
    },
    skip: missing,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
