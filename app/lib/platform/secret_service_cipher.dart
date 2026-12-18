/// Kept VK sessions and the sync identity on Linux (plan 23 B2): sealed with
/// XChaCha20-Poly1305 by a key that lives in the desktop's Secret Service
/// (the login keyring on Ubuntu), never on disk.
///
/// The Linux runner reads and stores the key (linux/runner/secret_key.cc,
/// channel "ownsemble/linux"); this side makes it, seals and opens. One key
/// per data folder, so a check's folder never touches the owner's key.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium.dart';

import '../vk/sealed_session_folder.dart';

/// Where the key is kept: the runner's channel in the app, a map in tests.
abstract interface class SecretKeyStore {
  /// The key kept for [dataDir], or null when there is none yet. Throws
  /// [SessionCipherException] when the keyring could not be asked.
  Future<String?> read(String dataDir);

  /// Keeps [key] for [dataDir]. Throws [SessionCipherException].
  Future<void> store(String dataDir, String key);
}

/// The Linux runner's keyring calls (linux/runner/secret_key.cc).
class RunnerSecretKeyStore implements SecretKeyStore {
  const RunnerSecretKeyStore([
    this.channel = const MethodChannel('ownsemble/linux'),
  ]);

  final MethodChannel channel;

  @override
  Future<String?> read(String dataDir) =>
      _call<String>('readKey', {'dataDir': dataDir});

  @override
  Future<void> store(String dataDir, String key) async {
    final stored = await _call<bool>('storeKey', {
      'dataDir': dataDir,
      'key': key,
    });
    if (stored != true) {
      throw const SessionCipherException('storeKey: not stored');
    }
  }

  Future<T?> _call<T>(String method, Map<String, String> arguments) async {
    try {
      return await channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      // The code only: never the key.
      throw SessionCipherException('$method: ${error.code}');
    } on MissingPluginException {
      throw SessionCipherException('$method: no Linux side');
    }
  }
}

/// A [SessionCipher] whose key is in the Secret Service.
class SecretServiceCipher implements SessionCipher {
  /// [dataDir] is made absolute and plain first: the key is found by the
  /// folder's name, so `./x`, `x/` and `/home/u/x` must name one key.
  SecretServiceCipher({
    required String dataDir,
    this.store = const RunnerSecretKeyStore(),
    Future<Sodium> Function()? sodium,
  }) : dataDir = p.canonicalize(dataDir),
       _loadSodium = sodium ?? (() async => SodiumInit.init());

  final String dataDir;
  final SecretKeyStore store;
  final Future<Sodium> Function() _loadSodium;

  /// Marks the format, and is checked with the tag: bytes sealed for
  /// something else never open as a session.
  static final _additionalData = Uint8List.fromList(
    utf8.encode('ownsemble-linux-seal-1'),
  );

  /// The key once found or made; asked again while there is none.
  (Sodium, SecureKey)? _key;

  /// The read or the making under way, so two callers wait for one.
  Future<(Sodium, SecureKey)?>? _pending;

  /// The kept key, or null when the keyring has none for this folder.
  /// Throws [SessionCipherException] (never "not ours") when the keyring
  /// could not be asked or keeps the key locked.
  Future<(Sodium, SecureKey)?> _existing() => _once(() async {
    final sodium = await _loadSodium();
    final text = await store.read(dataDir);
    return text == null ? null : (sodium, _parse(sodium, text));
  });

  /// The kept key, made and kept first when there is none. Only sealing
  /// makes a key: a key missing when a file is opened may only be locked
  /// away, and a new one would leave every kept file unopenable.
  Future<(Sodium, SecureKey)> _existingOrNew() async {
    final found = await _existing();
    if (found != null) return found;
    return (await _once(() async {
      final sodium = await _loadSodium();
      // Asked once more right before making one: another start of the
      // app may have made it meanwhile.
      final again = await store.read(dataDir);
      if (again != null) return (sodium, _parse(sodium, again));
      final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
      final fresh = Uint8List(aead.keyBytes);
      final random = Random.secure();
      for (var i = 0; i < fresh.length; i++) {
        fresh[i] = random.nextInt(256);
      }
      await store.store(dataDir, base64.encode(fresh));
      return (sodium, SecureKey.fromList(sodium, fresh));
    }))!;
  }

  /// Runs [find] unless the key is known, one at a time; a found key is
  /// kept, a failure or "none" is asked again next time.
  Future<(Sodium, SecureKey)?> _once(
    Future<(Sodium, SecureKey)?> Function() find,
  ) async {
    if (_key != null) return _key;
    final waiting = _pending;
    if (waiting != null) {
      await waiting.then((_) {}, onError: (Object _) {});
      if (_key != null) return _key;
    }
    final running = find();
    _pending = running;
    try {
      final found = await running;
      if (found != null) _key = found;
      return found;
    } finally {
      if (identical(_pending, running)) _pending = null;
    }
  }

  SecureKey _parse(Sodium sodium, String text) {
    final Uint8List bytes;
    try {
      bytes = base64.decode(text);
    } on FormatException {
      throw const SessionCipherException('the kept key is not a key');
    }
    if (bytes.length != sodium.crypto.aeadXChaCha20Poly1305IETF.keyBytes) {
      throw const SessionCipherException('the kept key has the wrong length');
    }
    return SecureKey.fromList(sodium, bytes);
  }

  @override
  Future<Uint8List> seal(Uint8List plain) async {
    final (sodium, key) = await _existingOrNew();
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    final nonce = sodium.randombytes.buf(aead.nonceBytes);
    final box = aead.encrypt(
      message: plain,
      nonce: nonce,
      key: key,
      additionalData: _additionalData,
    );
    return Uint8List.fromList([...nonce, ...box]);
  }

  @override
  Future<Uint8List> open(Uint8List sealed) async {
    final kept = await _existing();
    if (kept == null) {
      // No key: the files stay (not "not ours"). A new key is made only by
      // the next seal, whose file then replaces this account's old one.
      throw const SessionCipherException('no key kept for this folder');
    }
    final (sodium, key) = kept;
    final aead = sodium.crypto.aeadXChaCha20Poly1305IETF;
    if (sealed.length < aead.nonceBytes + aead.aBytes) {
      throw const SessionCipherException('too short', notOurs: true);
    }
    try {
      return aead.decrypt(
        cipherText: Uint8List.sublistView(sealed, aead.nonceBytes),
        nonce: Uint8List.sublistView(sealed, 0, aead.nonceBytes),
        key: key,
        additionalData: _additionalData,
      );
    } on SodiumException {
      // The tag check failed: another key sealed it (a new keyring, another
      // data folder's file), or it was changed. It will never open.
      throw const SessionCipherException(
        'not sealed by this key',
        notOurs: true,
      );
    }
  }
}
