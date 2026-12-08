import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium.dart';

import 'device_list.dart';
import 'sync_seal.dart';

/// The recovery code (docs/SYNC-PROTOCOL.md section 7): 15 random bytes
/// shown once at Turn on as 24 characters in groups of 4. From it come the
/// key that seals the recovery box (the group id and group key), the
/// recovery signing key that may sign a next device list, and the lookup id
/// the server finds the group by. A fresh install that has the code but no
/// other device gets the group back with it.

/// What is mixed into the code's master and the box's associated data.
const recoveryContext = 'ownsemble-recovery-1';

/// The code's characters: no 0, 1, I or O, which look like others.
const codeAlphabet = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';

/// The subkey contexts of the code's master (section 7).
const recoveryBoxContext = 'osrbox__';
const recoverySignContext = 'osrsign_';
const recoveryIdContext = 'osrid___';

/// Why typed text is not a recovery code.
enum CodeProblem {
  /// A 0, 1, I or O: never in a code ("this character is never in a code").
  neverInCode,

  /// Another character that is not in the alphabet.
  notInCode,

  /// Fewer or more than 24 characters.
  length,
}

/// Typed text that is not a recovery code; [character] names the first
/// character that is not allowed.
class RecoveryCodeError implements Exception {
  const RecoveryCodeError(this.problem, {this.character});

  final CodeProblem problem;
  final String? character;

  @override
  String toString() => 'RecoveryCodeError(${problem.name} $character)';
}

/// The 15 bytes of a recovery code.
class RecoveryCode {
  RecoveryCode(this.bytes) {
    if (bytes.length != 15) {
      throw ArgumentError.value(bytes.length, 'bytes', 'is 15 bytes');
    }
  }

  factory RecoveryCode.random(Sodium sodium) =>
      RecoveryCode(sodium.randombytes.buf(15));

  /// Reads what the user typed: case, spaces and dashes do not matter.
  /// Throws [RecoveryCodeError] at the first character that is not allowed,
  /// or for a wrong length.
  factory RecoveryCode.read(String typed) {
    final chars = <int>[];
    for (final rune in typed.runes) {
      final char = String.fromCharCode(rune);
      if (char == '-' || char.trim().isEmpty) continue;
      final upper = char.toUpperCase();
      if ('01IO'.contains(upper) && upper.length == 1) {
        throw RecoveryCodeError(CodeProblem.neverInCode, character: upper);
      }
      final index = upper.length == 1 ? codeAlphabet.indexOf(upper) : -1;
      if (index < 0) {
        throw RecoveryCodeError(CodeProblem.notInCode, character: char);
      }
      chars.add(index);
    }
    if (chars.length != 24) {
      throw const RecoveryCodeError(CodeProblem.length);
    }
    // 24 groups of 5 bits, first bit first, are the 120 bits of 15 bytes.
    var number = BigInt.zero;
    for (final value in chars) {
      number = (number << 5) | BigInt.from(value);
    }
    final bytes = Uint8List(15);
    for (var i = 14; i >= 0; i--) {
      bytes[i] = (number & BigInt.from(0xff)).toInt();
      number >>= 8;
    }
    return RecoveryCode(bytes);
  }

  final Uint8List bytes;

  /// The code as shown: 24 characters in groups of 4 joined by dashes.
  String get text {
    var number = BigInt.zero;
    for (final byte in bytes) {
      number = (number << 8) | BigInt.from(byte);
    }
    final chars = StringBuffer();
    for (var i = 0; i < 24; i++) {
      if (i > 0 && i % 4 == 0) chars.write('-');
      final value = (number >> (5 * (23 - i))) & BigInt.from(31);
      chars.write(codeAlphabet[value.toInt()]);
    }
    return chars.toString();
  }
}

/// What a recovery box holds.
typedef RecoveredGroup = ({String group, Uint8List groupKey});

/// The keys of one recovery code.
class RecoveryKeys {
  RecoveryKeys._(this._sodium, this.box, this.signer, this.lookup);

  factory RecoveryKeys.of(Sodium sodium, RecoveryCode code) {
    final contextKey = sodium.secureCopy(
      Uint8List.fromList(utf8.encode(recoveryContext)),
    );
    final Uint8List masterBytes;
    try {
      masterBytes = sodium.crypto.genericHash(
        message: code.bytes,
        outLen: 32,
        key: contextKey,
      );
    } finally {
      contextKey.dispose();
    }
    final master = sodium.secureCopy(masterBytes);
    masterBytes.fillRange(0, masterBytes.length, 0);
    try {
      SecureKey derive(String context, int length) =>
          sodium.crypto.kdf.deriveFromKey(
            masterKey: master,
            context: context,
            subkeyId: BigInt.one,
            subkeyLen: length,
          );
      final seed = derive(recoverySignContext, 32);
      final id = derive(recoveryIdContext, 16);
      final seedBytes = seed.extractBytes();
      try {
        return RecoveryKeys._(
          sodium,
          derive(recoveryBoxContext, 32),
          SyncSigner.fromSeed(sodium, seedBytes),
          _hex(id.extractBytes()),
        );
      } finally {
        seedBytes.fillRange(0, seedBytes.length, 0);
        seed.dispose();
        id.dispose();
      }
    } finally {
      master.dispose();
    }
  }

  final Sodium _sodium;

  /// The key that seals the recovery box.
  final SecureKey box;

  /// The recovery key: signs a next device list with `by` "recovery".
  final SyncSigner signer;

  /// The lookup id (32 hex characters) the server indexes the group by.
  final String lookup;

  Uint8List get _additionalData =>
      Uint8List.fromList(utf8.encode('$recoveryContext$lookup'));

  /// The recovery entry of a device list: the box sealing [group] and
  /// [groupKey] with a random nonce (or [nonce], for tests).
  RecoveryEntry seal({
    required String group,
    required Uint8List groupKey,
    Uint8List? nonce,
  }) {
    if (groupKey.length != 32) {
      throw ArgumentError.value(groupKey.length, 'groupKey', 'is 32 bytes');
    }
    final n = nonce ?? _sodium.randombytes.buf(24);
    final plain = jsonEncode({'group': group, 'groupKey': b64url(groupKey)});
    return RecoveryEntry(
      id: lookup,
      sign: signer.publicKey,
      nonce: n,
      box: _sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
        message: utf8.encode(plain),
        nonce: n,
        key: box,
        additionalData: _additionalData,
      ),
    );
  }

  /// Opens the box of [entry], found by this code's lookup id. Throws
  /// [SealRefused] if it is another code's or does not open.
  RecoveredGroup open(RecoveryEntry entry) {
    if (entry.id != lookup || !_same(entry.sign, signer.publicKey)) {
      throw const SealRefused(SealRefusal.form, 'another code\'s entry');
    }
    if (entry.box.length < 16) {
      throw const SealRefused(SealRefusal.open, 'shorter than its tag');
    }
    final Uint8List plain;
    try {
      plain = _sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
        cipherText: entry.box,
        nonce: entry.nonce,
        key: box,
        additionalData: _additionalData,
      );
    } on SodiumException {
      throw const SealRefused(SealRefusal.open, 'the box does not open');
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(plain));
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'box: $error');
    }
    if (json case {'group': final String group, 'groupKey': final String key}) {
      final Uint8List groupKey;
      try {
        groupKey = fromB64url(key);
      } on FormatException {
        throw const SealRefused(SealRefusal.form, 'box group key');
      }
      if (groupKey.length == 32) return (group: group, groupKey: groupKey);
    }
    throw const SealRefused(SealRefusal.form, 'not a recovery box');
  }

  void dispose() {
    box.dispose();
    signer.dispose();
  }
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
