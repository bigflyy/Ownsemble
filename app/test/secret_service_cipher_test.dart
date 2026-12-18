import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/platform/secret_service_cipher.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

/// The keyring as a map; [failReads] and [failStores] make it answer with an
/// error, as a locked or missing Secret Service would.
class FakeKeyring implements SecretKeyStore {
  final keys = <String, String>{};
  var reads = 0;
  var stores = 0;
  var failReads = 0;
  var failStores = 0;

  @override
  Future<String?> read(String dataDir) async {
    reads++;
    if (failReads > 0) {
      failReads--;
      throw const SessionCipherException('readKey: no_service');
    }
    return keys[dataDir];
  }

  @override
  Future<void> store(String dataDir, String key) async {
    stores++;
    if (failStores > 0) {
      failStores--;
      throw const SessionCipherException('storeKey: no_service');
    }
    keys[dataDir] = key;
  }
}

Uint8List bytesOf(String text) => Uint8List.fromList(utf8.encode(text));

void main() {
  late FakeKeyring keyring;

  setUp(() => keyring = FakeKeyring());

  test('seals and opens, Cyrillic too; the key is made once', () async {
    final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
    const text = '{"name":"remixsid","value":"значение"}';
    final sealed = await cipher.seal(bytesOf(text));
    expect(
      utf8.decode(sealed, allowMalformed: true),
      isNot(contains('remixsid')),
    );
    expect(utf8.decode(await cipher.open(sealed)), text);
    await cipher.seal(bytesOf('again'));
    expect(keyring.stores, 1);
    // Read, then read once more right before making it; then known.
    expect(keyring.reads, 2);
    expect(base64.decode(keyring.keys[p.canonicalize('/d')]!), hasLength(32));
  });

  test('two seals of the same text differ (a fresh nonce each)', () async {
    final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
    final a = await cipher.seal(bytesOf('same'));
    final b = await cipher.seal(bytesOf('same'));
    expect(a, isNot(equals(b)));
  });

  test('the next start opens with the kept key', () async {
    final first = SecretServiceCipher(dataDir: '/d', store: keyring);
    final sealed = await first.seal(bytesOf('kept'));
    final next = SecretServiceCipher(dataDir: '/d', store: keyring);
    expect(utf8.decode(await next.open(sealed)), 'kept');
    expect(keyring.stores, 1);
  });

  test("another data folder's file is not ours", () async {
    final sealed = await SecretServiceCipher(
      dataDir: '/a',
      store: keyring,
    ).seal(bytesOf('a'));
    final other = SecretServiceCipher(dataDir: '/b', store: keyring);
    await other.seal(bytesOf('b has its own key'));
    await expectLater(
      other.open(sealed),
      throwsA(
        isA<SessionCipherException>().having((e) => e.notOurs, 'notOurs', true),
      ),
    );
  });

  test('a changed byte or a cut file is not ours', () async {
    final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
    final sealed = await cipher.seal(bytesOf('text'));
    final changed = Uint8List.fromList(sealed)..[sealed.length - 1] ^= 1;
    for (final bad in [changed, Uint8List.sublistView(sealed, 0, 10)]) {
      await expectLater(
        cipher.open(bad),
        throwsA(
          isA<SessionCipherException>().having(
            (e) => e.notOurs,
            'notOurs',
            true,
          ),
        ),
      );
    }
  });

  test(
    'a keyring fault may pass: not "not ours", asked again next time',
    () async {
      final sealed = await SecretServiceCipher(
        dataDir: '/d',
        store: keyring,
      ).seal(bytesOf('kept'));
      final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
      keyring.failReads = 1;
      await expectLater(
        cipher.open(sealed),
        throwsA(
          isA<SessionCipherException>().having(
            (e) => e.notOurs,
            'notOurs',
            false,
          ),
        ),
      );
      expect(utf8.decode(await cipher.open(sealed)), 'kept');
    },
  );

  test('a key that could not be stored is never used', () async {
    final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
    keyring.failStores = 1;
    await expectLater(
      cipher.seal(bytesOf('x')),
      throwsA(isA<SessionCipherException>()),
    );
    expect(keyring.keys, isEmpty);
    final sealed = await cipher.seal(bytesOf('x'));
    expect(utf8.decode(await cipher.open(sealed)), 'x');
    expect(keyring.keys, hasLength(1));
  });

  test('sessions survive a restart in the sealed folder', () async {
    final dir = await Directory.systemTemp.createTemp('secret-cipher');
    addTearDown(() => dir.delete(recursive: true));
    final cookies = [SessionCookie('remixsid', 'значение', '.vk.ru')];
    final first = await SealedSessionFolder.open(
      dir.path,
      SecretServiceCipher(dataDir: dir.path, store: keyring),
    );
    first.save('42', cookies);
    await first.settled;
    final again = await SealedSessionFolder.open(
      dir.path,
      SecretServiceCipher(dataDir: dir.path, store: keyring),
    );
    final loaded = again.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.cookies.single.value, 'значение');
  });

  test('no key when opening: files are kept and no key is made', () async {
    // A locked keyring can look like "none"; a new key would make every
    // kept login unopenable (review of 78bd223).
    final dir = await Directory.systemTemp.createTemp('secret-cipher');
    addTearDown(() => dir.delete(recursive: true));
    final first = await SealedSessionFolder.open(
      dir.path,
      SecretServiceCipher(dataDir: dir.path, store: keyring),
    );
    first.save('42', [SessionCookie('remixsid', 'v', '.vk.ru')]);
    await first.settled;
    final keptKey = keyring.keys.values.single;
    keyring.keys.clear();
    final again = await SealedSessionFolder.open(
      dir.path,
      SecretServiceCipher(dataDir: dir.path, store: keyring),
    );
    expect(again.load(), isEmpty);
    expect(File('${dir.path}/sessions/42.sealed').existsSync(), isTrue);
    expect(keyring.keys, isEmpty, reason: 'opening never makes a key');
    // The key is back (the keyring unlocked): the login is too.
    keyring.keys[p.canonicalize(dir.path)] = keptKey;
    final later = await SealedSessionFolder.open(
      dir.path,
      SecretServiceCipher(dataDir: dir.path, store: keyring),
    );
    expect(later.load().single.cookies.single.value, 'v');
  });

  test('a locked keyring while sealing makes no key', () async {
    final cipher = SecretServiceCipher(dataDir: '/d', store: keyring);
    keyring.failReads = 1;
    await expectLater(
      cipher.seal(bytesOf('x')),
      throwsA(isA<SessionCipherException>()),
    );
    expect(keyring.stores, 0);
  });

  test('one folder written two ways has one key', () async {
    final sealed = await SecretServiceCipher(
      dataDir: '/home/u/data/',
      store: keyring,
    ).seal(bytesOf('same folder'));
    final other = SecretServiceCipher(
      dataDir: '/home/u/x/../data/.',
      store: keyring,
    );
    expect(utf8.decode(await other.open(sealed)), 'same folder');
    expect(keyring.keys.keys, [p.canonicalize('/home/u/data')]);
  });
}
