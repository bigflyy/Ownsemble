import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/backup/backup_remote.dart';
import 'package:ownsemble/backup/library_backup.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// Plan 13 D2: the library database goes to the user's private GitHub
/// repository: a consistent copy, nothing secret, on the chosen timing, a
/// failure shown and tried again later, never in the way of the app.

const _token = 'github_pat_TESTSECRET_0123456789';

/// A remote kept in memory: what is stored and every commit made.
class _FolderRemote implements BackupRemote {
  Uint8List? stored;
  final commits = <String>[];
  Object? failWith;
  Completer<void>? hold;

  @override
  String get place => 'tester/ownsemble-backup';

  @override
  DateTime? get tokenExpires => DateTime.utc(2027, 12, 4);

  @override
  Future<String?> storedSha() async {
    final failure = failWith;
    if (failure != null) throw failure;
    final bytes = stored;
    return bytes == null ? null : gitBlobSha(bytes);
  }

  @override
  Future<void> store(
    Uint8List bytes, {
    required String message,
    String? replacing,
  }) async {
    await hold?.future;
    final failure = failWith;
    if (failure != null) throw failure;
    final now = stored;
    expect(replacing, now == null ? isNull : gitBlobSha(now));
    stored = Uint8List.fromList(bytes);
    commits.add(message);
  }
}

class _BrokenTokens implements TokenVault {
  @override
  String? read() => null;

  @override
  void save(String token) => throw const FileSystemException('denied');

  @override
  void forget() => throw const FileSystemException('denied');
}

class _MemoryTokens implements TokenVault {
  String? token;

  @override
  String? read() => token;

  @override
  void save(String token) => this.token = token;

  @override
  void forget() => token = null;
}

NewTrack _song(int i) => NewTrack(
  sourceKey: '1_$i',
  artist: 'Земфира',
  title: 'Песня $i',
  durationSec: 200,
  addedAt: i,
);

void main() {
  late Directory dir;
  late LibraryStore store;
  late int vk;
  late _FolderRemote remote;
  late _MemoryTokens tokens;
  late DateTime now;
  late List<String> connectedWith;
  late LibraryBackup backup;

  LibraryBackup makeBackup() => LibraryBackup(
    store: store,
    dataDir: dir.path,
    tokens: tokens,
    connect: (token) async {
      connectedWith.add(token);
      return remote;
    },
    clock: () => now,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_backup');
    store = LibraryStore.open(p.join(dir.path, 'library.db'));
    vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [for (var i = 0; i < 50; i++) _song(i)]);
    remote = _FolderRemote();
    tokens = _MemoryTokens()..token = _token;
    now = DateTime(2026, 12, 4, 12);
    connectedWith = [];
    backup = makeBackup();
  });

  tearDown(() {
    backup.dispose();
    store.close();
    dir.deleteSync(recursive: true);
  });

  /// The stored copy opened as a database.
  Database openStored() {
    final file = File(p.join(dir.path, 'restored-${remote.commits.length}.db'))
      ..writeAsBytesSync(remote.stored!);
    return sqlite3.open(file.path);
  }

  int songsIn(Database db) =>
      db.select('SELECT count(*) AS n FROM tracks').first['n'] as int;

  test('Back up now stores a whole copy of the library', () async {
    final outcome = await backup.backUpNow();
    expect(outcome, BackupOutcome.stored);
    expect(remote.commits, hasLength(1));
    final copy = openStored();
    addTearDown(copy.close);
    expect(copy.select('PRAGMA integrity_check').first.values.first, 'ok');
    expect(songsIn(copy), 50);
    // Cyrillic survives the trip.
    expect(
      copy
          .select("SELECT title FROM tracks WHERE source_key = '1_7'")
          .first['title'],
      'Песня 7',
    );
    expect(backup.lastDone, now);
    expect(backup.error, isNull);
    expect(backup.place, 'tester/ownsemble-backup');
    // No copy is left behind in the data folder.
    expect(
      dir.listSync(recursive: true).map((e) => p.basename(e.path)),
      isNot(contains(startsWith('backup-copy'))),
    );
  });

  test('the copy is consistent while the app keeps writing', () async {
    // A big library takes several steps to copy; the app writes between them.
    store.upsertAll(vk, [
      for (var i = 50; i < 6000; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Исполнитель $i ' * 8,
          title: 'Песня $i ' * 8,
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    var writes = 0;
    var done = false;
    final running = backup.backUpNow().whenComplete(() => done = true);
    while (!done) {
      store.upsertAll(vk, [_song(10000 + writes)]);
      writes++;
      // Short: a fast computer (CI on Linux) copies in under 20 ms.
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(await running, BackupOutcome.stored);
    expect(writes, greaterThan(1), reason: 'the app wrote during the copy');
    final copy = openStored();
    addTearDown(copy.close);
    expect(copy.select('PRAGMA integrity_check').first.values.first, 'ok');
    // Every song written before the copy finished is in it or none of the
    // later ones: a snapshot, never half a write.
    final n = songsIn(copy);
    expect(n, greaterThanOrEqualTo(6000));
    expect(n, lessThanOrEqualTo(6000 + writes));
  });

  test('the sync writing through its own connection does not keep the '
      'copy going (review 1)', () async {
    store.upsertAll(vk, [
      for (var i = 50; i < 12000; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Исполнитель $i ' * 10,
          title: 'Песня $i ' * 10,
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    final sync = sqlite3.open(p.join(dir.path, 'library.db'))
      ..execute('PRAGMA busy_timeout = 5000');
    addTearDown(sync.close);
    var done = false;
    final running = backup.backUpNow().whenComplete(() => done = true);
    final clock = Stopwatch()..start();
    var n = 0;
    while (!done && clock.elapsed < const Duration(seconds: 20)) {
      sync.execute("INSERT INTO settings (key, value) VALUES ('sync.$n', 'x')");
      n++;
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(done, isTrue, reason: 'the copy finished while the sync wrote');
    expect(await running, BackupOutcome.stored);
    final copy = openStored();
    addTearDown(copy.close);
    expect(copy.select('PRAGMA integrity_check').first.values.first, 'ok');
  });

  test('nothing secret goes up: no token, only the library copy', () async {
    await backup.backUpNow();
    final text = latin1.decode(remote.stored!);
    expect(text, isNot(contains(_token)));
    expect(text, isNot(contains('TESTSECRET')));
    // Where the last backup went and when is not in the library either,
    // or every backup would differ from the one before.
    final copy = openStored();
    addTearDown(copy.close);
    final keys = [
      for (final row in copy.select('SELECT key FROM settings')) row['key'],
    ];
    expect(keys.where((k) => '$k'.contains('token')), isEmpty);
    expect(keys.where((k) => '$k'.contains('last')), isEmpty);
  });

  test('a backup with nothing changed makes no commit', () async {
    expect(await backup.backUpNow(), BackupOutcome.stored);
    now = now.add(const Duration(days: 1));
    expect(await backup.backUpNow(), BackupOutcome.unchanged);
    expect(remote.commits, hasLength(1));
    expect(backup.lastDone, now, reason: 'checked today, still up to date');
    store.upsertAll(vk, [_song(500)]);
    now = now.add(const Duration(days: 1));
    expect(await backup.backUpNow(), BackupOutcome.stored);
    expect(remote.commits, hasLength(2));
  });

  group('timing', () {
    setUp(() => backup.setOn(true));

    test('every day: due when never done, then a day after the last', () async {
      expect(backup.often, BackupOften.day, reason: 'the default');
      await backup.tick();
      expect(remote.commits, hasLength(1));
      store.upsertAll(vk, [_song(501)]);
      now = now.add(const Duration(hours: 23));
      await backup.tick();
      expect(remote.commits, hasLength(1));
      now = now.add(const Duration(hours: 1));
      await backup.tick();
      expect(remote.commits, hasLength(2));
    });

    test('every week: a week after the last', () async {
      backup.setOften(BackupOften.week);
      await backup.tick();
      store.upsertAll(vk, [_song(502)]);
      now = now.add(const Duration(days: 6, hours: 23));
      await backup.tick();
      expect(remote.commits, hasLength(1));
      now = now.add(const Duration(hours: 1));
      await backup.tick();
      expect(remote.commits, hasLength(2));
    });

    test('only by hand, or switched off: never by itself', () async {
      backup.setOften(BackupOften.hand);
      await backup.tick();
      expect(remote.commits, isEmpty);
      expect(backup.nextAuto, isNull);
      backup
        ..setOften(BackupOften.day)
        ..setOn(false);
      await backup.tick();
      expect(remote.commits, isEmpty);
      expect(
        await backup.backUpNow(),
        BackupOutcome.stored,
        reason: 'Back up now works while switched off',
      );
    });

    test('without a token nothing runs by itself', () async {
      tokens.forget();
      backup.dispose();
      backup = makeBackup()..setOn(true);
      await backup.tick();
      expect(connectedWith, isEmpty);
      expect(backup.nextAuto, isNull);
      expect(await backup.backUpNow(), BackupOutcome.failed);
      expect(backup.error, contains('token'));
    });

    test('the choices are kept in the library and read again', () {
      backup.setOften(BackupOften.week);
      backup.dispose();
      backup = makeBackup();
      expect(backup.on, isTrue);
      expect(backup.often, BackupOften.week);
    });
  });

  group('a failure', () {
    setUp(() => backup.setOn(true));

    test('is shown and tried again an hour later, not sooner', () async {
      remote.failWith = BackupException('No connection to GitHub.');
      await backup.tick();
      expect(backup.error, 'No connection to GitHub.');
      expect(backup.lastDone, isNull);
      expect(backup.nextAuto, now.add(LibraryBackup.retryAfter));
      remote.failWith = null;
      now = now.add(const Duration(minutes: 59));
      await backup.tick();
      expect(remote.commits, isEmpty);
      now = now.add(const Duration(minutes: 1));
      await backup.tick();
      expect(remote.commits, hasLength(1));
      expect(backup.error, isNull);
    });

    test('an unexpected error is shown too, the app goes on', () async {
      remote.failWith = const SocketException('reset');
      expect(await backup.backUpNow(), BackupOutcome.failed);
      expect(backup.error, isNotNull);
      expect(backup.running, isFalse);
      // The library itself is untouched.
      expect(store.readSetting(LibraryBackup.onSetting), 'on');
    });

    test('survives a restart: the error and times are kept', () async {
      await backup.backUpNow();
      final done = backup.lastDone;
      remote.failWith = BackupException('GitHub answered 500.');
      now = now.add(const Duration(days: 1));
      await backup.backUpNow();
      backup.dispose();
      backup = makeBackup();
      expect(backup.lastDone, done);
      expect(backup.error, 'GitHub answered 500.');
      expect(backup.place, 'tester/ownsemble-backup');
      expect(backup.tokenExpires, DateTime.utc(2027, 12, 4));
    });
  });

  test('a second Back up now while one runs joins it', () async {
    remote.hold = Completer<void>();
    final first = backup.backUpNow();
    final second = backup.backUpNow();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(backup.running, isTrue);
    // The library stays usable meanwhile.
    store.upsertAll(vk, [_song(503)]);
    remote.hold!.complete();
    expect(await first, BackupOutcome.stored);
    expect(await second, BackupOutcome.stored);
    expect(remote.commits, hasLength(1));
    expect(backup.running, isFalse);
  });

  group('the token', () {
    test('is saved only when GitHub accepts it', () async {
      tokens.forget();
      Object? refuse = BackupException(
        'GitHub did not accept the token.',
        tokenRefused: true,
      );
      final checking = LibraryBackup(
        store: store,
        dataDir: dir.path,
        tokens: tokens,
        connect: (token) async {
          final failure = refuse;
          if (failure != null) throw failure;
          return remote;
        },
        clock: () => now,
      );
      addTearDown(checking.dispose);
      expect(
        await checking.setToken('  bad  '),
        'GitHub did not accept the token.',
      );
      expect(tokens.token, isNull);
      expect(checking.hasToken, isFalse);
      refuse = null;
      expect(await checking.setToken('  $_token\n'), isNull);
      expect(tokens.token, _token, reason: 'pasted spaces are trimmed');
      expect(checking.hasToken, isTrue);
      expect(checking.place, 'tester/ownsemble-backup');
      expect(checking.tokenExpires, DateTime.utc(2027, 12, 4));
      expect(await checking.setToken('   '), isNotNull);
      expect(tokens.token, _token);
    });

    test('cancelled while checking: nothing kept (review 2)', () async {
      tokens.forget();
      backup.dispose();
      backup = makeBackup();
      expect(await backup.setToken(_token, stillWanted: () => false), isNull);
      expect(tokens.token, isNull);
      expect(backup.hasToken, isFalse);
    });

    test('a token that cannot be saved says so (review 3)', () async {
      final broken = _BrokenTokens();
      final checking = LibraryBackup(
        store: store,
        dataDir: dir.path,
        tokens: broken,
        connect: (token) async => remote,
        clock: () => now,
      );
      addTearDown(checking.dispose);
      expect(await checking.setToken(_token), contains('could not be saved'));
      expect(checking.hasToken, isFalse);
      checking.forgetToken();
      expect(checking.hasToken, isFalse);
    });

    test('a pasted token with characters no token has is refused before '
        'GitHub (review 9)', () async {
      tokens.forget();
      expect(await backup.setToken('github_pat_ab\ncd'), contains('paste'));
      expect(await backup.setToken('github_pat_ab cd'), contains('paste'));
      expect(connectedWith, isEmpty);
    });

    test('a new token pasted during a backup is not marked refused by that '
        'backup (review 5)', () async {
      remote.hold = Completer<void>();
      remote.failWith = BackupException('refused', tokenRefused: true);
      final run = backup.backUpNow();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      // The new token connects to a working remote.
      final fresh = _FolderRemote();
      backup.dispose();
      final swapping = LibraryBackup(
        store: store,
        dataDir: dir.path,
        tokens: tokens,
        connect: (token) async => token == 'github_pat_NEW' ? fresh : remote,
        clock: () => now,
      );
      backup = swapping;
      final old = swapping.backUpNow();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await swapping.setToken('github_pat_NEW'), isNull);
      remote.hold!.complete();
      await run;
      await old;
      expect(swapping.tokenRefused, isFalse);
      expect(swapping.error, isNull);
    });

    test(
      'an offline or refused try connects before copying (review 6)',
      () async {
        final calls = <String>[];
        final checking = LibraryBackup(
          store: store,
          dataDir: dir.path,
          tokens: tokens,
          connect: (token) async {
            calls.add('connect');
            throw BackupException('No connection to GitHub.');
          },
          clock: () => now,
        );
        addTearDown(checking.dispose);
        final watcher = dir.watch().listen((e) {
          if (p.basename(e.path).startsWith('backup-copy')) calls.add('copy');
        });
        addTearDown(watcher.cancel);
        expect(await checking.backUpNow(), BackupOutcome.failed);
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(calls, ['connect']);
      },
    );

    test('refused later: the error says to paste a new one', () async {
      remote.failWith = BackupException(
        'GitHub did not accept the token: it may have expired.',
        tokenRefused: true,
      );
      expect(await backup.backUpNow(), BackupOutcome.failed);
      expect(backup.tokenRefused, isTrue);
      expect(tokens.token, _token, reason: 'kept until a new one is pasted');
    });

    test('forgetting it stops the backups', () async {
      backup
        ..setOn(true)
        ..forgetToken();
      expect(tokens.token, isNull);
      expect(backup.hasToken, isFalse);
      await backup.tick();
      expect(remote.commits, isEmpty);
    });
  });

  test('the token file is encrypted for this Windows user', () {
    final vault = ProtectedTokenFile(dir.path);
    expect(vault.read(), isNull);
    vault.save(_token);
    final file = File(p.join(dir.path, 'backup-token.bin'));
    expect(
      latin1.decode(file.readAsBytesSync()),
      isNot(contains('TESTSECRET')),
    );
    expect(ProtectedTokenFile(dir.path).read(), _token);
    // A broken file reads as no token, so Settings asks again.
    file.writeAsBytesSync([1, 2, 3]);
    expect(vault.read(), isNull);
    vault.forget();
    expect(file.existsSync(), isFalse);
  }, skip: Platform.isWindows ? false : 'DPAPI is Windows only');

  test('gitBlobSha matches git hash-object', () {
    // printf 'hello\n' | git hash-object --stdin
    expect(
      gitBlobSha(Uint8List.fromList(utf8.encode('hello\n'))),
      'ce013625030ba8dba906f756967f9e9ca394464a',
    );
    expect(
      gitBlobSha(Uint8List(0)),
      'e69de29bb2d1d6434b8b29ae775ad8c2e48c5391',
    );
  });
}
