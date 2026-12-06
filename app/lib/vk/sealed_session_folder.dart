/// Kept VK sessions on Android (plan 14 B2): one file per account, sealed
/// by a key that never leaves Android's Keystore.
///
/// The Keystore is reached through a channel, which only answers
/// asynchronously, while the accounts read their vault synchronously. So
/// [SealedSessionFolder.open] opens every file once, before the accounts
/// start, and keeps the sessions in memory; saves and removals change the
/// memory at once and reach the disk in the order they were made.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'vk_client.dart';
import 'vk_session.dart';

/// Seals and opens bytes with a key this app alone can use.
abstract class SessionCipher {
  Future<Uint8List> seal(Uint8List plain);

  /// Throws [SessionCipherException] when the bytes were not sealed by this
  /// key (the app was reinstalled, or the file came from another phone).
  Future<Uint8List> open(Uint8List sealed);
}

/// The key could not seal or open.
class SessionCipherException implements Exception {
  const SessionCipherException(this.reason, {this.notOurs = false});

  final String reason;

  /// The bytes were proven not sealed by this app's key (the tag check
  /// failed, or the key is gone after a reinstall). Any other failure may
  /// pass, so the file is kept for the next start.
  final bool notOurs;

  @override
  String toString() => 'SessionCipherException: $reason';
}

/// The Android Keystore, through MainActivity.kt's channel: AES-GCM with a
/// key made in the Keystore that cannot be read out of it.
class AndroidKeystoreCipher implements SessionCipher {
  /// MainActivity.kt's codes for bytes this key did not seal.
  static const _notOursCodes = {'not_ours', 'no_key'};

  const AndroidKeystoreCipher([
    this.channel = const MethodChannel('ownsemble/android'),
  ]);

  final MethodChannel channel;

  @override
  Future<Uint8List> seal(Uint8List plain) => _call('seal', plain);

  @override
  Future<Uint8List> open(Uint8List sealed) => _call('open', sealed);

  Future<Uint8List> _call(String method, Uint8List bytes) async {
    try {
      final result = await channel.invokeMethod<Uint8List>(method, bytes);
      if (result == null) throw SessionCipherException('$method: no answer');
      return result;
    } on PlatformException catch (error) {
      // The code only: the message could carry nothing useful, and never
      // the bytes.
      throw SessionCipherException(
        '$method: ${error.code}',
        notOurs: _notOursCodes.contains(error.code),
      );
    } on MissingPluginException {
      throw SessionCipherException('$method: no Android side');
    }
  }
}

/// The sessions in `sessions/<account>.sealed` under the data folder.
class SealedSessionFolder implements VkSessionVault {
  SealedSessionFolder._(this._folder, this._cipher, this._log);

  /// Opens every kept session. A file that cannot be opened, or opens to
  /// something that is not a session, is deleted: the user logs in again.
  static Future<SealedSessionFolder> open(
    String dataDir,
    SessionCipher cipher, {
    void Function(String line)? log,
  }) async {
    final vault = SealedSessionFolder._(
      Directory(p.join(dataDir, 'sessions')),
      cipher,
      log ?? (_) {},
    );
    await vault._readAll();
    return vault;
  }

  static const _extension = '.sealed';

  final Directory _folder;
  final SessionCipher _cipher;
  final void Function(String line) _log;

  /// The sessions by account, in the order they were read or saved.
  final _sessions = <String, List<SessionCookie>>{};

  /// The disk work not done yet, one step after another.
  Future<void> _writes = Future.value();

  /// Done when every save and removal made so far is on the disk (or has
  /// failed and been logged).
  Future<void> get settled => _writes;

  File _fileOf(String account) =>
      File(p.join(_folder.path, '$account$_extension'));

  Future<void> _readAll() async {
    if (!_folder.existsSync()) return;
    final files = _folder.listSync().whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in files) {
      final name = p.basename(file.path);
      // What a save cut short left behind.
      if (name.endsWith('$_extension.part')) {
        _deleteQuietly(file);
        continue;
      }
      if (!name.endsWith(_extension)) continue;
      final account = name.substring(0, name.length - _extension.length);
      final Uint8List plain;
      try {
        plain = await _cipher.open(file.readAsBytesSync());
      } on Object catch (error) {
        if (error is SessionCipherException && error.notOurs) {
          _forget(file, error);
          continue;
        }
        // Maybe a passing Keystore fault: kept, tried again next start.
        _log(
          'a kept VK session could not be opened now '
          '(${error.runtimeType}); tried again at the next start',
        );
        continue;
      }
      try {
        _sessions[account] = SessionCookie.listFromJson(utf8.decode(plain));
      } on Object catch (error) {
        // Opened, so it is ours, but it is no session: never will be.
        _forget(file, error);
      }
    }
  }

  void _forget(File file, Object error) {
    // The error's type only: no account, no cookie values.
    _log(
      'a kept VK session could not be opened (${error.runtimeType}); '
      'forgotten, log in again',
    );
    _deleteQuietly(file);
  }

  @override
  List<SavedSession> load() => [
    for (final entry in _sessions.entries)
      SavedSession(entry.key, entry.key, entry.value),
  ];

  @override
  String save(String account, List<SessionCookie> cookies) {
    _sessions.remove(account);
    _sessions[account] = cookies;
    final json = SessionCookie.listToJson(cookies);
    _then(() async {
      try {
        final sealed = await _cipher.seal(utf8.encode(json));
        _folder.createSync(recursive: true);
        final target = _fileOf(account);
        final partial = File('${target.path}.part');
        partial.writeAsBytesSync(sealed, flush: true);
        partial.renameSync(target.path);
      } on Object catch (error) {
        _log(
          'a VK session could not be kept (${error.runtimeType}); '
          'it lasts until the app closes',
        );
      }
    });
    return account;
  }

  @override
  String adopt(SavedSession session, String account) {
    if (session.id == account) return account;
    save(account, session.cookies);
    remove(session.id);
    return account;
  }

  @override
  void remove(String id) {
    _sessions.remove(id);
    _then(() async => _deleteQuietly(_fileOf(id)));
  }

  void _then(Future<void> Function() step) {
    _writes = _writes.then((_) => step());
  }

  void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Tried again at the next start.
    }
  }
}
