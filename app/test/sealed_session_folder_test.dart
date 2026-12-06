import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

/// A stand-in for Android's Keystore: "seals" by reversing the bytes behind
/// a marker, and refuses what it did not seal, as a key that is gone would
/// (the app reinstalled, or the file copied from another phone).
class FakeKeystore implements SessionCipher {
  var seals = 0;
  var opens = 0;
  static const marker = [0x53, 0x45, 0x41, 0x4c];

  @override
  Future<Uint8List> seal(Uint8List plain) async {
    seals++;
    return Uint8List.fromList([...marker, ...plain.reversed]);
  }

  @override
  Future<Uint8List> open(Uint8List sealed) async {
    opens++;
    if (sealed.length < marker.length ||
        !List.generate(
          marker.length,
          (i) => sealed[i] == marker[i],
        ).every((same) => same)) {
      throw const SessionCipherException(
        'not sealed by this key',
        notOurs: true,
      );
    }
    return Uint8List.fromList(sealed.sublist(marker.length).reversed.toList());
  }
}

List<SessionCookie> cookies(String value) => [
  SessionCookie('remixsid', value, '.vk.ru'),
  const SessionCookie('remixlang', '0', '.vk.ru'),
];

void main() {
  late Directory dataDir;
  late FakeKeystore keystore;

  setUp(() {
    dataDir = Directory.systemTemp.createTempSync('sealed-sessions-');
    keystore = FakeKeystore();
  });

  tearDown(() => dataDir.deleteSync(recursive: true));

  Directory sessions() => Directory(p.join(dataDir.path, 'sessions'));

  test('no folder yet: no sessions, nothing written', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(vault.load(), isEmpty);
    expect(sessions().existsSync(), isFalse);
  });

  test('a saved session is there after a restart', () async {
    final first = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(first.save('42', cookies('abc')), '42');
    await first.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    final loaded = again.load();
    expect(loaded, hasLength(1));
    expect(loaded.single.id, '42');
    expect(loaded.single.account, '42');
    expect(loaded.single.cookies.map((c) => c.value), ['abc', '0']);
    expect(loaded.single.cookies.first.domain, '.vk.ru');
  });

  test('Cyrillic and other non-ASCII values come back unchanged', () async {
    final first = await SealedSessionFolder.open(dataDir.path, keystore);
    first.save('7', cookies('Плейлист ё 漢字 🎵'));
    await first.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().single.cookies.first.value, 'Плейлист ё 漢字 🎵');
  });

  test('the file on disk never holds the session in plain text', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault.save('42', cookies('secret-session-value'));
    await vault.settled;

    final files = sessions().listSync().whereType<File>().toList();
    expect(files, hasLength(1));
    expect(p.basename(files.single.path), '42.sealed');
    final bytes = files.single.readAsStringSync(encoding: latin1);
    expect(bytes, isNot(contains('secret-session-value')));
    expect(keystore.seals, 1);
  });

  test('the newer save of an account replaces the older one', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault
      ..save('42', cookies('old'))
      ..save('42', cookies('new'));
    expect(vault.load().single.cookies.first.value, 'new');
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().single.cookies.first.value, 'new');
  });

  test('several accounts are kept apart', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault
      ..save('42', cookies('a'))
      ..save('7', cookies('b'));
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    final byAccount = {
      for (final s in again.load()) s.account: s.cookies.first.value,
    };
    expect(byAccount, {'42': 'a', '7': 'b'});
  });

  test('a removed session stays gone after a restart', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault
      ..save('42', cookies('a'))
      ..save('7', cookies('b'));
    await vault.settled;
    vault.remove('42');
    expect(vault.load().map((s) => s.id), ['7']);
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().map((s) => s.id), ['7']);
    expect(File(p.join(sessions().path, '42.sealed')).existsSync(), isFalse);
  });

  test('a save right after a remove of the same account wins', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault.save('42', cookies('first'));
    vault.remove('42');
    vault.save('42', cookies('second'));
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().single.cookies.first.value, 'second');
  });

  test('a session the key cannot open is forgotten, not a crash', () async {
    final good = await SealedSessionFolder.open(dataDir.path, keystore);
    good.save('7', cookies('value-of-seven'));
    await good.settled;
    // Sealed by a key that is gone: the app was reinstalled.
    File(p.join(sessions().path, '42.sealed'))
        .writeAsBytesSync([1, 2, 3, 4, 5, 6]);

    final logged = <String>[];
    final vault = await SealedSessionFolder.open(
      dataDir.path,
      keystore,
      log: logged.add,
    );
    expect(vault.load().map((s) => s.id), ['7']);
    // Deleted, so the next start does not try it again; the user logs in.
    expect(File(p.join(sessions().path, '42.sealed')).existsSync(), isFalse);
    expect(logged.single, contains('could not be opened'));
    // The log names no cookie values.
    expect(logged.single, isNot(contains('value-of-seven')));
  });

  test('a session that opens to broken text is forgotten too', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    sessions().createSync(recursive: true);
    File(p.join(sessions().path, '42.sealed')).writeAsBytesSync(
      await keystore.seal(Uint8List.fromList('not json ['.codeUnits)),
    );
    expect(vault.load(), isEmpty);

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load(), isEmpty);
    expect(File(p.join(sessions().path, '42.sealed')).existsSync(), isFalse);
  });

  test(
    'a half-written file from a closed app is ignored and removed',
    () async {
      sessions().createSync(recursive: true);
      File(p.join(sessions().path, '42.sealed.part')).writeAsBytesSync([1, 2]);
      final vault = await SealedSessionFolder.open(dataDir.path, keystore);
      expect(vault.load(), isEmpty);
      expect(
        File(p.join(sessions().path, '42.sealed.part')).existsSync(),
        isFalse,
      );
    },
  );

  test('adopt keeps a session under its account', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    final id = vault.save('42', cookies('a'));
    final saved = vault.load().single;
    expect(vault.adopt(saved, '42'), id);
    await vault.settled;
    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().single.account, '42');
  });

  test('a passing Keystore fault keeps the file for the next start', () async {
    final first = await SealedSessionFolder.open(dataDir.path, keystore);
    first.save('42', cookies('value-of-42'));
    await first.settled;

    final logged = <String>[];
    final glitch = await SealedSessionFolder.open(
      dataDir.path,
      _BrokenKeystore(),
      log: logged.add,
    );
    // Not usable this run, but not proven foreign either: kept.
    expect(glitch.load(), isEmpty);
    expect(File(p.join(sessions().path, '42.sealed')).existsSync(), isTrue);
    expect(logged.single, contains('next start'));
    expect(logged.single, isNot(contains('value-of-42')));

    final later = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(later.load().single.cookies.first.value, 'value-of-42');
  });

  test('a failed write does not stop the writes after it', () async {
    final flaky = _FailFirstSeal(keystore);
    final vault = await SealedSessionFolder.open(
      dataDir.path,
      flaky,
      log: (_) {},
    );
    vault
      ..save('42', cookies('lost'))
      ..save('7', cookies('kept'));
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().map((s) => s.account), ['7']);
  });

  test('adopt moves a session kept under another id', () async {
    final vault = await SealedSessionFolder.open(dataDir.path, keystore);
    vault.save('old', cookies('a'));
    final saved = vault.load().single;
    expect(vault.adopt(saved, '42'), '42');
    expect(vault.load().map((s) => s.id), ['42']);
    await vault.settled;

    final again = await SealedSessionFolder.open(dataDir.path, keystore);
    expect(again.load().map((s) => s.id), ['42']);
    expect(again.load().single.cookies.first.value, 'a');
    expect(File(p.join(sessions().path, 'old.sealed')).existsSync(), isFalse);
  });

  test('a failed seal keeps the session for this run and says so', () async {
    final logged = <String>[];
    final vault = await SealedSessionFolder.open(
      dataDir.path,
      _BrokenKeystore(),
      log: logged.add,
    );
    vault.save('42', cookies('a'));
    await vault.settled;
    expect(vault.load().single.cookies.first.value, 'a');
    expect(logged.single, contains('could not be kept'));
    expect(
      sessions().existsSync()
          ? sessions().listSync().whereType<File>().toList()
          : const <File>[],
      isEmpty,
    );
  });
}

class _BrokenKeystore implements SessionCipher {
  @override
  Future<Uint8List> seal(Uint8List plain) async =>
      throw const SessionCipherException('keystore locked');

  @override
  Future<Uint8List> open(Uint8List sealed) async =>
      throw const SessionCipherException('keystore locked');
}

/// Fails its first seal only, then seals as [inner] does.
class _FailFirstSeal implements SessionCipher {
  _FailFirstSeal(this.inner);

  final SessionCipher inner;
  var failed = false;

  @override
  Future<Uint8List> seal(Uint8List plain) async {
    if (!failed) {
      failed = true;
      throw const SessionCipherException('keystore busy');
    }
    return inner.seal(plain);
  }

  @override
  Future<Uint8List> open(Uint8List sealed) => inner.open(sealed);
}
