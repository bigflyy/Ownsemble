// Checks plan 15 B1 on a copy of a real library: the upgrade to schema 29,
// the Turn-on step (every synced item becomes one change) and the cost a
// recorded play adds. The library given is copied first and never written.
// Prints counts and times only: no titles, keys or ids.
//
// Run from app/:
//   dart run tool/check_turn_on.dart --library FILE --copy FILE

// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ownsemble/library/library_store.dart';
import 'package:sqlite3/sqlite3.dart';

void main(List<String> args) {
  String valueOf(String name) {
    final index = args.indexOf(name);
    if (index < 0 || index + 1 >= args.length) {
      stderr.writeln('missing $name');
      exit(2);
    }
    return args[index + 1];
  }

  final source = valueOf('--library');
  final copy = valueOf('--copy');
  for (final suffix in ['', '-wal', '-shm']) {
    final file = File('$copy$suffix');
    if (file.existsSync()) file.deleteSync();
  }
  // A consistent copy, as the app's backup makes it.
  final from = sqlite3.open(source, mode: OpenMode.readOnly);
  from.execute('VACUUM INTO ?', [copy]);
  from.close();

  final version = sqlite3.open(copy)
    ..select('PRAGMA user_version').first.values.first;
  final before = version.select('PRAGMA user_version').first.values.first;
  version.close();

  final open = Stopwatch()..start();
  final store = LibraryStore.open(copy);
  open.stop();
  final db = sqlite3.open(copy, mode: OpenMode.readOnly);
  int count(String sql) => db.select(sql).first.values.first as int;
  print(
    'schema $before -> ${db.select('PRAGMA user_version').first.values.first}',
  );
  print('open with upgrade: ${open.elapsedMilliseconds} ms');
  print(
    'rows: songs ${count('SELECT count(*) FROM tracks')}, '
    'plays ${count('SELECT count(*) FROM history')}, '
    'favorites ${count('SELECT count(*) FROM favorites')}, '
    'stacks ${count('SELECT count(*) FROM stacks')}, '
    'entries ${count('SELECT count(*) FROM stack_entries')}, '
    'lyrics edits ${count('SELECT count(DISTINCT ref) FROM lyrics_edits')}',
  );

  store.changes.start(
    const DeviceIdentity('0189abcd-ef01-7000-8000-0000000000c1'),
  );
  final turnOn = Stopwatch()..start();
  final recorded = store.recordExistingRows(viewsKey: 'library.views');
  turnOn.stop();
  print('Turn-on step: $recorded changes in ${turnOn.elapsedMilliseconds} ms');
  for (final row in db.select(
    'SELECT kind, count(*) AS n, sum(length(change)) AS bytes '
    'FROM sync_changes GROUP BY kind ORDER BY kind',
  )) {
    print('  ${row['kind']}: ${row['n']} (${row['bytes']} bytes)');
  }
  final again = store.recordExistingRows(viewsKey: 'library.views');
  print('Turn-on again: $again changes');

  final song = store.loadAll().first;
  final plays = Stopwatch()..start();
  for (var i = 0; i < 50; i++) {
    final play = store.beginPlay(
      song.id,
      start: PlayStart.chosen,
      shuffle: false,
    );
    store.updatePlay(play, listenedMs: 1000, ended: PlayEnd.finished);
  }
  plays.stop();
  print(
    'a recorded play (begin + end): '
    '${(plays.elapsedMicroseconds / 50 / 1000).toStringAsFixed(2)} ms',
  );
  print(
    'own seq ${store.changes.ownSeq}, summary devices '
    '${store.changes.summary().length}',
  );
  final changeBytes = db
      .select("SELECT sum(pgsize) FROM dbstat WHERE name LIKE 'sync_%'")
      .first
      .values
      .first;
  store.close();
  db.close();
  print(
    'library file after close ${(File(copy).lengthSync() / 1048576).toStringAsFixed(1)} MB'
    '${changeBytes is int ? ', sync tables and indexes ${(changeBytes / 1048576).toStringAsFixed(1)} MB' : ''}',
  );
}
