/// The identity file of "Your devices" (docs/SYNC-PROTOCOL.md section 1;
/// plan 15 E1a): what this install needs to sync and must never lose or
/// share. It lives outside the library database, so a library backup or a
/// copy on another machine never carries the keys, and a rolled-back
/// library is noticed by [SyncIdentity.committedSeq].
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../vk/sealed_session_folder.dart' show SessionCipher;
import '../vk/vk_session.dart' show protectForThisUser, unprotectForThisUser;
import 'device_list.dart';
import 'sync_seal.dart' show b64url, fromB64url;

/// One install's place in a sync group.
class SyncIdentity {
  /// The byte fields are copied: libsodium's own lists live in native
  /// memory that goes when the isolate that made them ends.
  SyncIdentity({
    required this.server,
    required this.group,
    required this.device,
    required Uint8List seed,
    required Uint8List token,
    required Uint8List groupKey,
    this.committedSeq = 0,
    List<SignedDeviceList> lists = const [],
  }) : seed = Uint8List.fromList(seed),
       token = Uint8List.fromList(token),
       groupKey = Uint8List.fromList(groupKey),
       lists = List.unmodifiable(lists) {
    for (final (name, bytes) in [
      ('seed', seed),
      ('token', token),
      ('groupKey', groupKey),
    ]) {
      if (bytes.length != 32) {
        throw ArgumentError.value(bytes.length, name, 'is 32 bytes');
      }
    }
  }

  /// The format of the file; a newer one is not read (the app was
  /// downgraded), so sync shows as off instead of losing fields.
  static const format = 1;

  /// The server's address, for example `https://ownsemble.example.org`.
  final String server;
  final String group;
  final String device;

  /// The Ed25519 seed of this device's signing key.
  final Uint8List seed;

  /// The request token; the device list holds only its SHA-256.
  final Uint8List token;

  /// The group key `Kg`: never sent to the server.
  final Uint8List groupKey;

  /// The highest own sequence number this file saw committed. It may lag
  /// behind the library, never lead: a library below it was rolled back.
  final int committedSeq;

  /// Every device list this device saw, epoch 1 first, each checked as the
  /// next of the one before. Re-sent after a server restore (section 4).
  final List<SignedDeviceList> lists;

  /// The newest list; null only before the first one is kept.
  DeviceList? get current => lists.lastOrNull?.list;

  SyncIdentity copyWith({
    String? device,
    Uint8List? seed,
    Uint8List? token,
    int? committedSeq,
    List<SignedDeviceList>? lists,
  }) => SyncIdentity(
    server: server,
    group: group,
    device: device ?? this.device,
    seed: seed ?? this.seed,
    token: token ?? this.token,
    groupKey: groupKey,
    committedSeq: committedSeq ?? this.committedSeq,
    lists: lists ?? this.lists,
  );

  String toJson() => jsonEncode({
    'format': format,
    'server': server,
    'group': group,
    'device': device,
    'seed': b64url(seed),
    'token': b64url(token),
    'groupKey': b64url(groupKey),
    'committedSeq': committedSeq,
    'lists': [
      for (final signed in lists)
        {'text': signed.text, 'signature': b64url(signed.signature)},
    ],
  });

  /// Reads what [toJson] wrote. Throws [FormatException] for anything else,
  /// including a newer [format].
  static SyncIdentity parse(String text) {
    final json = jsonDecode(text);
    if (json case {
      'format': final int fileFormat,
      'server': final String server,
      'group': final String group,
      'device': final String device,
      'seed': final String seed,
      'token': final String token,
      'groupKey': final String groupKey,
      'committedSeq': final int committedSeq,
      'lists': final List<Object?> lists,
    }) {
      if (fileFormat != format) {
        throw FormatException('identity format $fileFormat');
      }
      return SyncIdentity(
        server: server,
        group: group,
        device: device,
        seed: fromB64url(seed),
        token: fromB64url(token),
        groupKey: fromB64url(groupKey),
        committedSeq: committedSeq,
        lists: [
          for (final entry in lists)
            if (entry case {
              'text': final String listText,
              'signature': final String signature,
            })
              SignedDeviceList.read(listText, fromB64url(signature))
            else
              throw const FormatException('a list without text'),
        ],
      );
    }
    throw const FormatException('not an identity file');
  }
}

/// Where the identity is kept between runs.
abstract class IdentityKeeper {
  /// The kept identity; null when there is none, or none this install can
  /// read (another Windows user, a reinstalled Android app, a newer format):
  /// sync then shows as off.
  Future<SyncIdentity?> load();

  Future<void> save(SyncIdentity identity);

  /// Forgets the identity (Stop syncing).
  Future<void> clear();

  /// Whether an identity is kept at all, opened or not: a file this run
  /// could not open is not "sync off".
  Future<bool> hasStored();
}

/// The identity in one file sealed by [cipher]: DPAPI on Windows, the
/// Keystore on Android. Written to a side file first and renamed, so a
/// crash leaves the old file or the new one, never half of one.
class SealedIdentityFile implements IdentityKeeper {
  SealedIdentityFile(this.file, this.cipher);

  final File file;
  final SessionCipher cipher;

  @override
  Future<SyncIdentity?> load() async {
    if (!file.existsSync()) return null;
    try {
      final plain = await cipher.open(file.readAsBytesSync());
      return SyncIdentity.parse(utf8.decode(plain));
    } on FormatException {
      return null;
    } catch (_) {
      // Another user's or another install's file; it stays on disk, so a
      // passing failure loses nothing.
      return null;
    }
  }

  @override
  Future<void> save(SyncIdentity identity) async {
    final sealed = await cipher.seal(utf8.encode(identity.toJson()));
    file.parent.createSync(recursive: true);
    final partial = File('${file.path}.part');
    partial.writeAsBytesSync(sealed, flush: true);
    partial.renameSync(file.path);
  }

  @override
  Future<void> clear() async {
    if (file.existsSync()) file.deleteSync();
  }

  @override
  Future<bool> hasStored() async => file.existsSync();
}

/// The identity in memory only: a platform with no way to seal it (Linux
/// for now) syncs until the app closes; tests use it too.
class MemoryIdentity implements IdentityKeeper {
  MemoryIdentity([this._identity]);

  SyncIdentity? _identity;

  @override
  Future<SyncIdentity?> load() async => _identity;

  @override
  Future<void> save(SyncIdentity identity) async => _identity = identity;

  @override
  Future<void> clear() async => _identity = null;

  @override
  Future<bool> hasStored() async => _identity != null;
}

/// DPAPI as a [SessionCipher]: only this Windows user can open what it
/// sealed.
class DpapiCipher implements SessionCipher {
  const DpapiCipher();

  @override
  Future<Uint8List> seal(Uint8List plain) async => protectForThisUser(plain);

  @override
  Future<Uint8List> open(Uint8List sealed) async =>
      unprotectForThisUser(sealed);
}
