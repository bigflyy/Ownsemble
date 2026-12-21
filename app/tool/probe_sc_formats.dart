// Plan 24 B4 (session 141): which stream formats SoundCloud lists for the
// uploads of one library row, in search and by id. Prints numbers, flags and
// formats only: no titles, ids or links.
//   dart run tool/probe_sc_formats.dart LIBRARY_DB ROW_ID
import 'dart:io';

import 'package:ownsemble/soundcloud/soundcloud_client.dart';
import 'package:ownsemble/soundcloud/soundcloud_match.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  final db = sqlite3.open(args[0], mode: OpenMode.readOnly);
  final row = db.select(
    'SELECT artist, title, duration_sec FROM tracks WHERE id = ?',
    [int.parse(args[1])],
  ).single;
  db.close();
  final http = HttpClient();
  final sc = SoundCloudClient(http: http);
  final query = SoundCloudQuery(
    artist: row['artist'] as String,
    title: row['title'] as String,
    seconds: row['duration_sec'] as int,
  );
  final found = await sc.search(query.text);
  var n = 0;
  for (final t in soundCloudMatches(query, found, anyLength: true)) {
    n++;
    String formats(SoundCloudTrack t) =>
        [for (final s in t.streams) '${s.protocol}/${s.mimeType}/${s.preset}']
            .join(', ');
    stdout.writeln(
      'upload $n: ${t.seconds.toStringAsFixed(1)} s, full ${t.full}, '
      'playable ${t.playable != null}; search: ${formats(t)}',
    );
    try {
      final byId = await sc.track(t.id);
      stdout.writeln(
        '  by id: full ${byId.full}, playable ${byId.playable != null}; '
        '${formats(byId)}',
      );
    } on SoundCloudException catch (e) {
      stdout.writeln('  by id: $e');
    }
  }
  http.close(force: true);
}
