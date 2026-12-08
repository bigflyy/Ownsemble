// The identity file of "Your devices" (plan 15 E1a): round trips, sealing,
// and what a file this install cannot read counts as.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/device_list.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:path/path.dart' as p;

/// Flips every byte: enough to prove the file is not stored plain, and a
/// "wrong key" when [refuse] is set.
class FlipCipher implements SessionCipher {
  FlipCipher({this.refuse = false});

  final bool refuse;

  @override
  Future<Uint8List> seal(Uint8List plain) async =>
      Uint8List.fromList([for (final b in plain) b ^ 0xff]);

  @override
  Future<Uint8List> open(Uint8List sealed) async {
    if (refuse) {
      throw const SessionCipherException('not ours', notOurs: true);
    }
    return Uint8List.fromList([for (final b in sealed) b ^ 0xff]);
  }
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('identity_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Uint8List bytes(int fill) => Uint8List.fromList(List.filled(32, fill));

  // A real signed list, so the file keeps exact list text and signature.
  final listText = jsonEncode({
    'protocol': 1,
    'group': '019ae0c0-0000-7000-8000-0000000000a1',
    'epoch': 1,
    'by': '019ae0c0-0000-7000-8000-0000000000d1',
    'devices': [
      {
        'device': '019ae0c0-0000-7000-8000-0000000000d1',
        'sign': b64url(bytes(1)),
        'token': b64url(bytes(2)),
      },
    ],
    'left': <Object>[],
    'recovery': {
      'id': '0' * 32,
      'sign': b64url(bytes(3)),
      'nonce': b64url(Uint8List(24)),
      'box': b64url(Uint8List(40)),
    },
  });

  SyncIdentity sample() => SyncIdentity(
    server: 'https://ownsemble.example.org',
    group: '019ae0c0-0000-7000-8000-0000000000a1',
    device: '019ae0c0-0000-7000-8000-0000000000d1',
    seed: bytes(7),
    token: bytes(8),
    groupKey: bytes(9),
    committedSeq: 42,
    lists: [
      SignedDeviceList.read(listText, Uint8List.fromList(List.filled(64, 5))),
    ],
  );

  test('round trip keeps every field and the exact list text', () {
    final back = SyncIdentity.parse(sample().toJson());
    expect(back.server, 'https://ownsemble.example.org');
    expect(back.device, sample().device);
    expect(back.seed, bytes(7));
    expect(back.token, bytes(8));
    expect(back.groupKey, bytes(9));
    expect(back.committedSeq, 42);
    expect(back.lists.single.text, listText);
    expect(back.lists.single.signature, List.filled(64, 5));
    expect(back.current!.epoch, 1);
  });

  test('a newer format or another shape is refused', () {
    final json = jsonDecode(sample().toJson()) as Map<String, dynamic>;
    json['format'] = 2;
    expect(
      () => SyncIdentity.parse(jsonEncode(json)),
      throwsFormatException,
    );
    expect(() => SyncIdentity.parse('{"a":1}'), throwsFormatException);
  });

  test('keys of the wrong length are refused', () {
    expect(
      () => SyncIdentity(
        server: 's',
        group: 'g',
        device: 'd',
        seed: Uint8List(31),
        token: bytes(1),
        groupKey: bytes(1),
      ),
      throwsArgumentError,
    );
  });

  test('the sealed file is not plain and reads back', () async {
    final file = File(p.join(dir.path, 'devices', 'identity.sealed'));
    final keeper = SealedIdentityFile(file, FlipCipher());
    expect(await keeper.load(), isNull);
    await keeper.save(sample());
    final raw = file.readAsBytesSync();
    expect(utf8.decode(raw, allowMalformed: true), isNot(contains('server')));
    expect((await keeper.load())!.committedSeq, 42);
    expect(File('${file.path}.part').existsSync(), isFalse);
    await keeper.clear();
    expect(file.existsSync(), isFalse);
  });

  test('a file another install sealed counts as none and stays', () async {
    final file = File(p.join(dir.path, 'identity.sealed'));
    await SealedIdentityFile(file, FlipCipher()).save(sample());
    final other = SealedIdentityFile(file, FlipCipher(refuse: true));
    expect(await other.load(), isNull);
    expect(file.existsSync(), isTrue);
  });

  test(
    'DPAPI seals for this Windows user',
    () async {
      final file = File(p.join(dir.path, 'identity.dpapi'));
      final keeper = SealedIdentityFile(file, const DpapiCipher());
      await keeper.save(sample());
      expect((await keeper.load())!.groupKey, bytes(9));
    },
    skip: Platform.isWindows ? false : 'Windows only',
  );
}
