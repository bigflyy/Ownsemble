// Real check of plan 14 B2 on the Android emulator: the data folder is the
// app's own files folder, and kept VK sessions are sealed by the real
// Android Keystore (MainActivity.kt), come back, keep Cyrillic, and a file
// the key cannot open is forgotten. Uses made-up cookies, never a real
// session, in a folder of its own beside the app's data folder.
//
//   flutter test integration_test/android_keep_test.dart -d emulator-5660
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('the data folder is the app\'s own and holds Cyrillic', () async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    final dir = await defaultDataDir();
    expect(dir, startsWith('/data/'));
    expect(dir, endsWith('/dev.ownsemble.ownsemble/files/v2'));
    final probe = File(p.join(dir, 'keep-check', 'Проверка ё.txt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('Песня - Исполнитель', flush: true);
    expect(probe.readAsStringSync(), 'Песня - Исполнитель');
    probe.parent.deleteSync(recursive: true);
  });

  test('the Keystore seals and opens, and refuses a foreign file', () async {
    const keystore = AndroidKeystoreCipher();
    final plain = Uint8List.fromList(utf8.encode('сессия ё 🎵'));
    final sealed = await keystore.seal(plain);
    expect(sealed, isNot(equals(plain)));
    expect(utf8.decode(await keystore.open(sealed)), 'сессия ё 🎵');
    // Two seals of the same bytes differ (a new IV each time).
    expect(await keystore.seal(plain), isNot(equals(sealed)));
    // A flipped byte fails the tag check.
    final broken = Uint8List.fromList(sealed)..[sealed.length - 1] ^= 1;
    await expectLater(
      keystore.open(broken),
      throwsA(
        isA<SessionCipherException>().having((e) => e.notOurs, 'notOurs', true),
      ),
    );
  });

  test('kept sessions come back after reopening, broken ones go', () async {
    final root = p.join(p.dirname(await defaultDataDir()), 'keep-check');
    final dir = Directory(root);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    const keystore = AndroidKeystoreCipher();
    try {
      final first = await SealedSessionFolder.open(root, keystore);
      first.save('42', const [
        SessionCookie('remixsid', 'проверка-сессии', '.vk.ru'),
      ]);
      await first.settled;
      File(p.join(root, 'sessions', '7.sealed'))
          .writeAsBytesSync(List.filled(40, 3));

      final logged = <String>[];
      final again = await SealedSessionFolder.open(
        root,
        keystore,
        log: logged.add,
      );
      expect(again.load().map((s) => s.account), ['42']);
      expect(again.load().single.cookies.single.value, 'проверка-сессии');
      expect(File(p.join(root, 'sessions', '7.sealed')).existsSync(), isFalse);
      expect(logged, hasLength(1));
      final onDisk = File(p.join(root, 'sessions', '42.sealed'))
          .readAsBytesSync();
      expect(latin1.decode(onDisk), isNot(contains('remixsid')));
    } finally {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  });
}
