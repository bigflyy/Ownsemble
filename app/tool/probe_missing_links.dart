// Asks VK for a link to every song of a library, one song per request as
// the player does, and counts the songs VK answers with no link and no
// restriction code ("VK does not offer this song"). Each such song is asked
// again a few times, so the count shows whether a missing link is VK's
// lasting answer or a passing one that a retry would cure.
//
// Session 97 (2026-12-08): acceptance runs of both the previous and the new
// build lost random songs this way, a different few each run.
//
// Prints only counts, song keys, whether a link came and VK's restriction
// code. Never a link, a token or a reply. The library is opened read-only.
//
// Run from app/:
//   dart run tool/probe_missing_links.dart --data-dir DIR --vk-session FILE
//     [--again N] [--gap-ms MS]

// ignore_for_file: avoid_print

import 'dart:io';

import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  final dataDir = valueOf('--data-dir');
  final sessionPath = valueOf('--vk-session');
  if (dataDir == null || sessionPath == null) {
    stderr.writeln('--data-dir and --vk-session are required');
    exit(64);
  }
  final again = int.parse(valueOf('--again') ?? '3');
  final gap = Duration(milliseconds: int.parse(valueOf('--gap-ms') ?? '1000'));

  final db = sqlite3.open(
    p.join(dataDir, 'library.db'),
    mode: OpenMode.readOnly,
  );
  final songs = db.select(
    'SELECT source_key, access_key FROM tracks '
    'WHERE gone_at_ms IS NULL AND removed_at_ms IS NULL ORDER BY id',
  );
  db.close();

  final vk = VkClient(SessionCookie.loadAll(File(sessionPath)));
  await vk.ensureToken();
  final started = DateTime.now();
  var linked = 0;
  var restricted = 0;
  var errors = 0;
  final missing = <String, String?>{};
  for (final song in songs) {
    final key = song['source_key'] as String;
    try {
      final stream = await vk.resolveStream(key, song['access_key'] as String?);
      if (stream.link != null) {
        linked++;
      } else if (stream.restrictedCode != null) {
        restricted++;
      } else {
        missing[key] = song['access_key'] as String?;
      }
    } on Object catch (error) {
      errors++;
      print('$key: error ${error.runtimeType}');
    }
  }
  print(
    '${songs.length} songs in ${DateTime.now().difference(started).inSeconds} s: '
    '$linked with a link, $restricted restricted, ${missing.length} no link '
    'and no code, $errors errors',
  );
  var cured = 0;
  for (final MapEntry(:key, value: access) in missing.entries) {
    final tries = <String>[];
    var got = false;
    for (var i = 0; i < again && !got; i++) {
      await Future<void>.delayed(gap);
      final stream = await vk.resolveStream(key, access);
      got = stream.link != null;
      tries.add(got ? 'link' : 'none(${stream.restrictedCode})');
    }
    if (got) cured++;
    print('$key: ${tries.join(' ')}');
  }
  print('asked again: $cured of ${missing.length} got a link');
  vk.close();
}
