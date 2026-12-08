// Sealed batches, snapshots and now playing (docs/SYNC-PROTOCOL.md sections
// 5 and 6) against Ownsemble's own vectors, test/sync/vectors/sealed.json,
// made by make_sealed.py with PyNaCl and hashlib apart from this code.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/device_list.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/devices/sync_snapshot.dart';
import 'package:sodium/sodium.dart';

Uint8List unhex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List bigEndian(int value, int width) {
  final out = Uint8List(width);
  for (var i = width - 1; i >= 0; i--) {
    out[i] = value & 0xff;
    value >>= 8;
  }
  return out;
}

Uint8List join(List<List<int>> parts) =>
    Uint8List.fromList([for (final part in parts) ...part]);

Uint8List framed(String header) {
  final bytes = utf8.encode(header);
  return join([bigEndian(bytes.length, 4), bytes]);
}

Matcher refusedFor(SealRefusal reason) =>
    throwsA(isA<SealRefused>().having((e) => e.reason, 'reason', reason));

void main() {
  late Sodium sodium;
  late Map<String, dynamic> v;
  late SyncSeal seal;
  late Map<String, SyncSigner> signers;
  late String groupId;

  Uint8List? keyOf(String device) {
    final entry = (v['signers'] as Map<String, dynamic>)[device];
    return entry == null ? null : unhex(entry['publicKey'] as String);
  }

  BatchSigner? batchKeyOf(String device) => switch (keyOf(device)) {
    final key? => (key: key, last: null),
    null => null,
  };

  setUpAll(() async {
    sodium = await SodiumInit.init();
    v = jsonDecode(
      File('test/sync/vectors/sealed.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    groupId = v['group'] as String;
    seal = SyncSeal(
      sodium,
      SyncKeys.fromGroupKey(sodium, unhex(v['groupKey'] as String)),
      group: groupId,
    );
    signers = {
      for (final MapEntry(:key, :value)
          in (v['signers'] as Map<String, dynamic>).entries)
        key: SyncSigner.fromSeed(sodium, unhex(value['seed'] as String)),
    };
  });

  test('subkeys and signing keys are the ones Python derived', () {
    final subkeys = v['subkeys'] as Map<String, dynamic>;
    expect(hex(seal.keys.batch.extractBytes()), subkeys[batchContext]);
    expect(hex(seal.keys.snapshot.extractBytes()), subkeys[snapshotContext]);
    expect(hex(seal.keys.now.extractBytes()), subkeys[nowContext]);
    for (final MapEntry(:key, :value) in signers.entries) {
      expect(hex(value.publicKey), hex(keyOf(key)!));
    }
  });

  group('batch', () {
    late Map<String, dynamic> b;
    setUp(() => b = v['batch'] as Map<String, dynamic>);

    SyncBatch vectorBatch() => SyncBatch(
      group: groupId,
      device: b['device'] as String,
      from: b['from'] as int,
      to: b['to'] as int,
      changes: (b['changes'] as List).cast<String>(),
    );

    test('sealing gives the vector\'s exact bytes', () {
      final batch = vectorBatch();
      expect(batch.toWire(), b['batch']);
      final sealed = seal.sealBatch(
        batch,
        signers[b['device']]!,
        nonce: unhex(b['nonce'] as String),
      );
      expect(sealed.header, b['header']);
      expect(hex(sealed.body), b['body']);
      expect(hex(sealed.signature), b['signature']);
    });

    test('opens to the changes, Cyrillic, quotes and backslashes intact', () {
      final opened = seal.openBatch(
        SealedBatch(
          b['header'] as String,
          unhex(b['body'] as String),
          unhex(b['signature'] as String),
        ),
        batchKeyOf,
      );
      expect(opened.changes, b['changes']);
      expect((opened.from, opened.to), (3, 5));
      final values = [
        for (final c in opened.changes) SyncChange.parse(c).value as Map,
      ];
      expect(values.first['name'], 'Вечерние песни ёж');
      expect(values.last['name'], 'Русский "рок" \\ 90-е');
    });

    test('every refused vector is refused for its reason', () {
      const reasons = {
        'open': SealRefusal.open,
        'signature': SealRefusal.signature,
        'range': SealRefusal.range,
        'protocol': SealRefusal.newerProtocol,
      };
      final cases = v['refusedBatches'] as List;
      expect(cases, hasLength(5));
      for (final raw in cases) {
        final c = raw as Map<String, dynamic>;
        expect(
          () => seal.openBatch(
            SealedBatch(
              c['header'] as String,
              unhex(c['body'] as String),
              unhex(c['signature'] as String),
            ),
            batchKeyOf,
          ),
          refusedFor(reasons[c['why']]!),
          reason: c['name'] as String,
        );
      }
    });

    test('an unknown device and another group are refused', () {
      final sealed = SealedBatch(
        b['header'] as String,
        unhex(b['body'] as String),
        unhex(b['signature'] as String),
      );
      expect(
        () => seal.openBatch(sealed, (_) => null),
        refusedFor(SealRefusal.unknownDevice),
      );
      final other = SyncSeal(sodium, seal.keys, group: 'another group');
      expect(
        () => other.openBatch(sealed, batchKeyOf),
        refusedFor(SealRefusal.form),
      );
    });

    test('a batch sealed under another group key does not open', () {
      final otherKeys = SyncKeys.fromGroupKey(
        sodium,
        Uint8List.fromList(List.filled(32, 5)),
      );
      final other = SyncSeal(sodium, otherKeys, group: groupId);
      final sealed = other.sealBatch(vectorBatch(), signers[b['device']]!);
      expect(
        () => seal.openBatch(sealed, batchKeyOf),
        refusedFor(SealRefusal.open),
      );
    });

    test('a random nonce each time, and both open', () {
      final batch = vectorBatch();
      final one = seal.sealBatch(batch, signers[b['device']]!);
      final two = seal.sealBatch(batch, signers[b['device']]!);
      expect(one.header, isNot(two.header));
      expect(seal.openBatch(one, batchKeyOf).changes, batch.changes);
      expect(seal.openBatch(two, batchKeyOf).changes, batch.changes);
    });

    test('hostile headers and bodies are refused, never a crash', () {
      final body = unhex(b['body'] as String);
      final signature = unhex(b['signature'] as String);
      String header({int from = 3, int to = 5, int protocol = 1}) =>
          jsonEncode({
            'protocol': protocol,
            'group': groupId,
            'device': b['device'],
            'from': from,
            'to': to,
            'nonce': jsonDecode(b['header'] as String)['nonce'],
          });
      for (final (text, reason) in [
        (header(from: 5, to: 4), SealRefusal.range),
        (
          header(from: 9223372036854775807, to: -9223372036854775808),
          SealRefusal.range,
        ),
        (header(from: 0, to: 2), SealRefusal.range),
        (header(to: 3 + batchMaxChanges), SealRefusal.range),
        (header(protocol: 0), SealRefusal.form),
        ('{"protocol":1', SealRefusal.form),
        ('[1,2]', SealRefusal.form),
        (header().replaceFirst('"nonce":"', '"nonce":"*'), SealRefusal.form),
      ]) {
        expect(
          () => seal.openBatch(SealedBatch(text, body, signature), batchKeyOf),
          refusedFor(reason),
          reason: text,
        );
      }
      // A body shorter than its tag, signed by the device itself.
      final short = Uint8List(5);
      final h = b['header'] as String;
      final signed = signers[b['device']]!.sign(
        batchSigning,
        join([framed(h), short]),
      );
      expect(
        () => seal.openBatch(SealedBatch(h, short, signed), batchKeyOf),
        refusedFor(SealRefusal.open),
      );
      expect(
        () => seal.openBatch(SealedBatch(h, body, Uint8List(3)), batchKeyOf),
        refusedFor(SealRefusal.signature),
      );
    });

    test('sealing refuses a batch whose count is not its range', () {
      expect(
        () => seal.sealBatch(
          SyncBatch(
            group: groupId,
            device: b['device'] as String,
            from: 3,
            to: 6,
            changes: (b['changes'] as List).cast<String>(),
          ),
          signers[b['device']]!,
        ),
        throwsArgumentError,
      );
      expect(
        () => seal.sealBatch(
          SyncBatch(
            group: groupId,
            device: b['device'] as String,
            from: 3,
            to: 2,
            changes: const [],
          ),
          signers[b['device']]!,
        ),
        throwsArgumentError,
      );
    });
  });

  group('snapshot', () {
    late Map<String, dynamic> s;
    setUp(() => s = v['snapshot'] as Map<String, dynamic>);

    SealedSnapshot vectorSealed({List<Uint8List>? chunks, String? header}) =>
        SealedSnapshot(
          header ?? s['header'] as String,
          chunks ?? [for (final c in s['chunks'] as List) unhex(c as String)],
          unhex(s['signature'] as String),
        );

    /// [sealed] signed again by its writer, so the checks after the
    /// signature are reached.
    SealedSnapshot resigned(List<Uint8List> chunks, {String? header}) {
      final h = header ?? s['header'] as String;
      final hash = sodium.crypto.genericHash(message: join(chunks), outLen: 32);
      return SealedSnapshot(
        h,
        chunks,
        signers[s['by']]!.sign(snapshotSigning, join([framed(h), hash])),
      );
    }

    test('sealing the vector\'s plain bytes gives its exact chunks', () {
      final plain = unhex(s['plain'] as String);
      final header = jsonDecode(s['header'] as String) as Map;
      final sealed = seal.sealSnapshot(
        SyncSnapshot.decode(plain),
        signers[s['by']]!,
        chunkSize: header['chunk'] as int,
        nonce: unhex(s['nonce'] as String),
        plain: plain,
      );
      expect(sealed.header, s['header']);
      expect([for (final c in sealed.chunks) hex(c)], s['chunks']);
      expect(hex(sealed.signature), s['signature']);
    });

    test('opens to the snapshot Python wrote', () {
      final snapshot = seal.openSnapshot(vectorSealed(), keyOf);
      expect(snapshot.by, s['by']);
      expect(snapshot.number, 4);
      expect(snapshot.changes, s['changes']);
      expect(
        jsonEncode({
          'protocol': 1,
          'group': snapshot.group,
          'by': snapshot.by,
          'number': snapshot.number,
          'covers': snapshot.covers,
        }),
        s['plainHeader'],
      );
    });

    test('chunks swapped or cut are refused', () {
      final chunks = [for (final c in s['chunks'] as List) unhex(c as String)];
      final swapped = [chunks[1], chunks[0], chunks[2]];
      final cut = [
        chunks[0],
        chunks[1],
        Uint8List.sublistView(chunks[2], 0, chunks[2].length - 1),
      ];
      final dropped = chunks.sublist(0, 2);
      // As they come: swapped, the signature no longer covers them; cut or
      // dropped, the header's sizes are not met (checked before hashing).
      expect(
        () => seal.openSnapshot(vectorSealed(chunks: swapped), keyOf),
        refusedFor(SealRefusal.signature),
      );
      for (final bad in [cut, dropped]) {
        expect(
          () => seal.openSnapshot(vectorSealed(chunks: bad), keyOf),
          refusedFor(SealRefusal.range),
        );
        expect(
          () => seal.openSnapshot(resigned(bad), keyOf),
          refusedFor(SealRefusal.range),
        );
      }
      // Signed again by the writer: a chunk opens only at its own place,
      // and only whole.
      expect(
        () => seal.openSnapshot(resigned(swapped), keyOf),
        refusedFor(SealRefusal.open),
      );
      expect(
        () => seal.openSnapshotChunk(s['header'] as String, 2, cut[2]),
        refusedFor(SealRefusal.open),
      );
      // One chunk at a time, as a download checks them.
      final header = s['header'] as String;
      expect(seal.openSnapshotChunk(header, 1, chunks[1]), isNotEmpty);
      expect(
        () => seal.openSnapshotChunk(header, 0, chunks[1]),
        refusedFor(SealRefusal.open),
      );
    });

    test('a short chunk is refused, also one at a time', () {
      final header = s['header'] as String;
      for (final length in [0, 5, 15]) {
        expect(
          () => seal.openSnapshotChunk(header, 0, Uint8List(length)),
          refusedFor(SealRefusal.open),
        );
      }
      final chunks = [for (final c in s['chunks'] as List) unhex(c as String)];
      expect(
        () => seal.openSnapshot(
          resigned([chunks[0], chunks[1], Uint8List(4)]),
          keyOf,
        ),
        refusedFor(SealRefusal.range),
      );
    });

    test('a header past the size cap is refused before any hashing', () {
      final header = jsonEncode({
        'protocol': 1,
        'group': groupId,
        'by': s['by'],
        'number': 4,
        'covers': <String, int>{},
        'chunk': 1 << 20,
        'chunks': 201,
        'size': 201 << 20,
        'nonce': jsonDecode(s['header'] as String)['nonce'],
      });
      expect(
        () => seal.openSnapshot(
          SealedSnapshot(header, const [], Uint8List(64)),
          keyOf,
        ),
        refusedFor(SealRefusal.range),
      );
    });

    test('changes beyond its covers, out of order or not changes: refused', () {
      SyncSnapshot snap(List<String> changes, Map<String, int> covers) =>
          SyncSnapshot(
            group: groupId,
            by: s['by'] as String,
            number: 4,
            covers: covers,
            changes: changes,
          );
      final changes = (s['changes'] as List).cast<String>();
      final ok = snap(changes, {
        for (final c in changes.map(SyncChange.parse)) c.device: 5,
      });
      final signer = signers[s['by']]!;
      expect(
        seal.openSnapshot(seal.sealSnapshot(ok, signer), keyOf).changes,
        changes,
      );
      final pc = SyncChange.parse(changes.first).device;
      final phone = SyncChange.parse(changes.last).device;
      for (final (bad, reason) in [
        (snap(changes, {pc: 5, phone: 1}), SealRefusal.range),
        (snap(changes, {pc: 5}), SealRefusal.range),
        (snap(changes.reversed.toList(), {pc: 5, phone: 5}), SealRefusal.range),
        (snap([changes.first, changes.first], {pc: 5}), SealRefusal.range),
        (
          snap([...changes, 'not a change'], {pc: 5, phone: 5}),
          SealRefusal.form,
        ),
      ]) {
        expect(
          () => seal.openSnapshot(seal.sealSnapshot(bad, signer), keyOf),
          refusedFor(reason),
        );
      }
    });

    test('a chunk under another header does not open', () {
      final chunks = [for (final c in s['chunks'] as List) unhex(c as String)];
      final header = (s['header'] as String).replaceFirst(
        '"number":4',
        '"number":5',
      );
      expect(
        () => seal.openSnapshot(resigned(chunks, header: header), keyOf),
        refusedFor(SealRefusal.open),
      );
    });

    test('a round trip in many chunks and in one', () {
      final changes = [
        for (var i = 1; i <= 300; i++)
          SyncChange.write(
            device: 'd1',
            seq: i,
            kind: ChangeKind.stack,
            key: 'stack-$i',
            atMs: 1765000000000 + i,
            offsetSec: 10800,
            hlc: Hlc(1765000000000 + i, 0),
            value: {'name': 'Стек №$i', 'createdMs': i, 'deleted': false},
          ).wire,
      ];
      final snapshot = SyncSnapshot(
        group: groupId,
        by: 'd1',
        number: 2,
        covers: {'d1': 300},
        changes: changes,
      );
      final signer = signers.values.first;
      Uint8List? onlyD1(String device) =>
          device == 'd1' ? signer.publicKey : null;
      for (final size in [97, snapshotChunkSize]) {
        final sealed = seal.sealSnapshot(snapshot, signer, chunkSize: size);
        expect(sealed.chunks.length, size == 97 ? greaterThan(10) : 1);
        final opened = seal.openSnapshot(sealed, onlyD1);
        expect(opened.changes, changes);
        expect(opened.covers, {'d1': 300});
      }
    });
  });

  group('now playing', () {
    late Map<String, dynamic> n;
    setUp(() => n = v['now'] as Map<String, dynamic>);

    test('sealing gives the vector\'s bytes, and it opens', () {
      final now = NowPlaying.parse(n['body'] as String);
      expect(now.toWire(), n['body']);
      final header = jsonDecode(n['header'] as String) as Map;
      final sealed = seal.sealNow(
        now,
        device: n['device'] as String,
        number: header['number'] as int,
        signer: signers[n['device']]!,
        nonce: unhex(n['nonce'] as String),
      );
      expect(sealed.header, n['header']);
      expect(hex(sealed.body), n['sealed']);
      expect(hex(sealed.signature), n['signature']);
      final (:number, now: opened) = seal.openNow(
        SealedNow(
          n['header'] as String,
          unhex(n['sealed'] as String),
          unhex(n['signature'] as String),
        ),
        keyOf,
        slot: n['device'] as String,
      );
      expect(number, 12);
      expect(
        (opened.song, opened.positionMs, opened.index),
        (now.song, 83250, 1),
      );
      expect(opened.queue, hasLength(3));
    });

    test('a message moved into another device\'s slot is refused', () {
      final phone = signers.keys.firstWhere((d) => d != n['device']);
      expect(
        () => seal.openNow(
          SealedNow(
            n['header'] as String,
            unhex(n['sealed'] as String),
            unhex(n['signature'] as String),
          ),
          keyOf,
          slot: phone,
        ),
        refusedFor(SealRefusal.range),
      );
    });

    test('signed by another device it is refused', () {
      final phone = signers.keys.firstWhere((d) => d != n['device']);
      expect(
        () => seal.openNow(
          SealedNow(
            n['header'] as String,
            unhex(n['sealed'] as String),
            unhex(n['signature'] as String),
          ),
          (device) => keyOf(phone),
          slot: n['device'] as String,
        ),
        refusedFor(SealRefusal.signature),
      );
    });
  });

  test('device token: request header and the hash the list holds', () {
    final t = v['deviceToken'] as Map<String, dynamic>;
    final token = DeviceToken(unhex(t['token'] as String));
    expect(token.authorization(t['device'] as String), t['authorization']);
    expect(token.hash, t['hash']);
    expect(DeviceToken.random(sodium).bytes, hasLength(32));
  });

  group('splitting into batches', () {
    test('at most 5,000 changes, numbered on from the first', () {
      final changes = [for (var i = 0; i < 12000; i++) '{"seq":$i}'];
      final batches = splitIntoBatches(
        group: groupId,
        device: 'd1',
        from: 41,
        changes: changes,
      );
      expect(
        [for (final b in batches) (b.from, b.to)],
        [(41, 5040), (5041, 10040), (10041, 12040)],
      );
      expect(batches.expand((b) => b.changes).toList(), changes);
    });

    test('under 1 MB sealed; a big change goes alone', () {
      final big = 'x' * 200000;
      final changes = [for (var i = 0; i < 12; i++) '{"v":"$big"}'];
      final batches = splitIntoBatches(
        group: groupId,
        device: 'd1',
        from: 1,
        changes: changes,
      );
      expect(batches.length, greaterThan(2));
      for (final batch in batches) {
        expect(utf8.encode(batch.toWire()).length + 16, lessThan(1 << 20));
      }
      expect(batches.expand((b) => b.changes).toList(), changes);
      final huge = splitIntoBatches(
        group: groupId,
        device: 'd1',
        from: 1,
        changes: ['a', 'b' * (2 << 20), 'c'],
      );
      expect(huge.map((b) => b.changes.length), [1, 1, 1]);
    });
  });
}
