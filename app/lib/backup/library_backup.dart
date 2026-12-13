import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../library/library_store.dart';
import '../vk/vk_session.dart' show protectForThisUser, unprotectForThisUser;
import 'backup_remote.dart';

/// How often the library is backed up by itself.
enum BackupOften { day, week, hand }

/// What one backup did.
enum BackupOutcome {
  /// A new copy went up in one commit.
  stored,

  /// The copy on GitHub is the same as the library now; no commit.
  unchanged,

  /// It failed; [LibraryBackup.error] says why.
  failed,
}

/// Keeps the GitHub token.
abstract interface class TokenVault {
  String? read();
  void save(String token);
  void forget();
}

/// The token in the data folder, encrypted so only this Windows user can
/// read it (DPAPI, as the VK sessions). Never in the library database, so
/// it never goes up with a backup.
class ProtectedTokenFile implements TokenVault {
  ProtectedTokenFile(String dataDir)
    : _file = File(p.join(dataDir, 'backup-token.bin'));

  final File _file;

  @override
  String? read() {
    try {
      if (!_file.existsSync()) return null;
      return utf8.decode(unprotectForThisUser(_file.readAsBytesSync()));
    } on Object {
      // Unreadable (another Windows user, a broken file): paste it again.
      return null;
    }
  }

  @override
  void save(String token) {
    final plain = Uint8List.fromList(utf8.encode(token));
    final temp = File('${_file.path}.tmp')
      ..writeAsBytesSync(protectForThisUser(plain), flush: true);
    plain.fillRange(0, plain.length, 0);
    temp.renameSync(_file.path);
  }

  @override
  void forget() {
    if (_file.existsSync()) _file.deleteSync();
  }
}

/// Backs the library database up to the user's private GitHub repository
/// (plan 13 D2): a consistent copy made a few MB at a time on the app's own
/// connection, so the app keeps playing and writing meanwhile; one commit per
/// backup and none when nothing changed; never logins, tokens or audio.
///
/// The choices (on, how often) are settings in the library. When the last
/// backup ran, and its error, are kept in `backup-state.json` beside it, not
/// in the library: otherwise every backup would differ from the one before.
class LibraryBackup extends ChangeNotifier {
  LibraryBackup({
    required this._store,
    required this._dataDir,
    required this._tokens,
    required this._connect,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _hasToken = _tokens.read() != null;
    _readState();
  }

  /// Setting: "on" when backups run by themselves.
  static const onSetting = 'backup.on';

  /// Setting: "day", "week" or "hand".
  static const oftenSetting = 'backup.often';

  /// A failed backup is tried again this long after.
  static const retryAfter = Duration(hours: 1);

  /// Largest copy sent: GitHub's API takes a file in one request, base64
  /// in JSON (a third larger), and the encoding runs on the UI thread; real
  /// libraries are a few MB (review 7).
  static const maxBytes = 50 * 1024 * 1024;

  final LibraryStore _store;
  final String _dataDir;
  final TokenVault _tokens;
  final Future<BackupRemote> Function(String token) _connect;
  final DateTime Function() _clock;

  bool _hasToken = false;
  Future<BackupOutcome>? _running;
  DateTime? _lastDone;
  DateTime? _lastTried;
  String? _error;
  bool _tokenRefused = false;
  String? _place;
  DateTime? _tokenExpires;
  bool _disposed = false;

  bool get on => _store.readSetting(onSetting) == 'on';

  BackupOften get often => switch (_store.readSetting(oftenSetting)) {
    'week' => BackupOften.week,
    'hand' => BackupOften.hand,
    _ => BackupOften.day,
  };

  /// Whether a token is kept.
  bool get hasToken => _hasToken;

  /// Whether a backup runs now.
  bool get running => _running != null;

  /// When the last backup succeeded (with or without a commit).
  DateTime? get lastDone => _lastDone;

  /// Why the last try failed; null when it worked.
  String? get error => _error;

  /// Whether the last failure was GitHub refusing the token.
  bool get tokenRefused => _error != null && _tokenRefused;

  /// The repository backups go to, "owner/ownsemble-backup", once known.
  String? get place => _place;

  /// When the token stops working, when GitHub said.
  DateTime? get tokenExpires => _tokenExpires;

  void setOn(bool value) {
    _store.writeSetting(onSetting, value ? 'on' : null);
    _changed();
  }

  void setOften(BackupOften value) {
    _store.writeSetting(oftenSetting, value.name);
    _changed();
  }

  /// Checks [pasted] with GitHub and keeps it when it works; returns why it
  /// does not, or null. When [stillWanted] says no once GitHub has answered
  /// (the dialog was cancelled meanwhile), nothing is kept.
  Future<String?> setToken(
    String pasted, {
    bool Function()? stillWanted,
  }) async {
    final token = pasted.trim();
    if (token.isEmpty) return 'Paste the token first.';
    // GitHub tokens are letters, digits and "_"; a space or a line break
    // inside is a broken paste, and would also fail in the request header
    // (review 9).
    if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(token)) {
      return 'The token has spaces or characters a GitHub token never has: '
          'paste it again.';
    }
    final BackupRemote remote;
    try {
      remote = await _connect(token);
    } on BackupException catch (e) {
      return e.reason;
    } on Object {
      return 'GitHub could not be reached; try again.';
    }
    if (stillWanted != null && !stillWanted()) return null;
    try {
      _tokens.save(token);
    } on Object {
      return 'The token could not be saved on this computer; try again.';
    }
    _hasToken = true;
    _place = remote.place;
    _tokenExpires = remote.tokenExpires;
    if (_tokenRefused) {
      _error = null;
      _tokenRefused = false;
    }
    _writeState();
    _changed();
    return null;
  }

  /// Removes the kept token; backups stop until a new one is pasted.
  void forgetToken() {
    try {
      _tokens.forget();
    } on Object {
      // Not deleted: no backups for now all the same; the next start may
      // find it again.
    }
    _hasToken = false;
    _changed();
  }

  /// When the next backup runs by itself; null when none will.
  DateTime? get nextAuto {
    if (!on || often == BackupOften.hand || !_hasToken) return null;
    final period = often == BackupOften.week
        ? const Duration(days: 7)
        : const Duration(days: 1);
    final done = _lastDone;
    var due = done == null ? _clock() : done.add(period);
    final tried = _lastTried;
    if (_error != null && tried != null) {
      final retry = tried.add(retryAfter);
      if (retry.isAfter(due)) due = retry;
    }
    return due;
  }

  /// Runs a backup when one is due; the app calls this now and then.
  Future<void> tick() async {
    final due = nextAuto;
    if (running || due == null || _clock().isBefore(due)) return;
    await backUpNow();
  }

  /// Backs up now, whatever the timing; joins one already running.
  Future<BackupOutcome> backUpNow() => _running ??= _backUp().whenComplete(() {
    _running = null;
    _changed();
  });

  /// Counts copies made in this run of the app, for unique copy names.
  static int _copyNumber = 0;

  Future<BackupOutcome> _backUp() async {
    _changed();
    final started = _clock();
    // Numbered too: two backups started at the same clock time (a test's
    // fixed clock, or a backup swapped in while one runs) never share a
    // copy file; on Windows one deleting it under the other failed with
    // PathAccessException (unit run 118a).
    final copyFile = File(
      p.join(
        _dataDir,
        'backup-copy-${started.microsecondsSinceEpoch}-${_copyNumber++}.db',
      ),
    );
    final token = _tokens.read();
    try {
      if (token == null) {
        throw BackupException('Paste a GitHub token first.');
      }
      // GitHub first: offline or a refused token costs no copy (review 6).
      final remote = await _connect(token);
      _place = remote.place;
      _tokenExpires = remote.tokenExpires ?? _tokenExpires;
      await _store.copyTo(copyFile.path);
      final bytes = await copyFile.readAsBytes();
      if (bytes.length > maxBytes) {
        throw BackupException(
          'The library is ${bytes.length ~/ (1024 * 1024)} MB; backups take '
          'up to ${maxBytes ~/ (1024 * 1024)} MB.',
        );
      }
      final sha = gitBlobSha(bytes);
      final stored = await remote.storedSha();
      final outcome = stored == sha
          ? BackupOutcome.unchanged
          : BackupOutcome.stored;
      if (outcome == BackupOutcome.stored) {
        await remote.store(
          bytes,
          message: 'Back up the library, ${_stamp(_clock())}',
          replacing: stored,
        );
      }
      _lastDone = _clock();
      _lastTried = _lastDone;
      _error = null;
      _tokenRefused = false;
      return outcome;
    } on BackupException catch (e) {
      // A new token pasted meanwhile: this failure was the old one's
      // (review 5).
      if (token != null && _tokens.read() != token) {
        return BackupOutcome.failed;
      }
      _fail(e.reason, tokenRefused: e.tokenRefused);
      return BackupOutcome.failed;
    } on Object catch (e) {
      _fail('The backup failed: ${e.runtimeType}.');
      return BackupOutcome.failed;
    } finally {
      _writeState();
      for (final path in [
        copyFile.path,
        for (final s in const ['-journal', '-wal', '-shm'])
          '${copyFile.path}$s',
      ]) {
        try {
          final file = File(path);
          if (file.existsSync()) file.deleteSync();
        } on FileSystemException {
          // Left for the next start to sweep.
        }
      }
    }
  }

  void _fail(String reason, {bool tokenRefused = false}) {
    _error = reason;
    _tokenRefused = tokenRefused;
    _lastTried = _clock();
  }

  /// Removes copies a backup left when the app stopped during it.
  void sweepLeftovers() {
    try {
      for (final entry in Directory(_dataDir).listSync()) {
        if (entry is File &&
            p.basename(entry.path).startsWith('backup-copy-')) {
          entry.deleteSync();
        }
      }
    } on FileSystemException {
      // Tried again next start.
    }
  }

  File get _stateFile => File(p.join(_dataDir, 'backup-state.json'));

  void _readState() {
    try {
      final file = _stateFile;
      if (!file.existsSync()) return;
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      DateTime? time(String key) {
        final value = json[key];
        return value is String ? DateTime.tryParse(value) : null;
      }

      _lastDone = time('lastDone');
      _lastTried = time('lastTried');
      _tokenExpires = time('tokenExpires');
      _error = json['error'] as String?;
      _tokenRefused = json['tokenRefused'] == true;
      _place = json['place'] as String?;
    } on Object {
      // A broken state file only forgets when the last backup ran.
    }
  }

  void _writeState() {
    try {
      final temp = File('${_stateFile.path}.tmp')
        ..writeAsStringSync(
          jsonEncode({
            'lastDone': _lastDone?.toIso8601String(),
            'lastTried': _lastTried?.toIso8601String(),
            'tokenExpires': _tokenExpires?.toIso8601String(),
            'error': _error,
            'tokenRefused': _tokenRefused,
            'place': _place,
          }),
          flush: true,
        );
      temp.renameSync(_stateFile.path);
    } on FileSystemException {
      // Shown as it is now; written again after the next backup.
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// "2026-12-04 12:10", for commit messages.
String _stamp(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';
