// Probe of plan 14 D2b: does VK's audio server answer a suffix range
// ("bytes=-N", the file's last N bytes) with 206 and a Content-Range that
// names the whole size? The stream proxy wants to fetch a song's last bytes
// beside the main request, before it knows the size.
//
// For a few random songs of the data folder: a suffix request, then the
// same bytes asked as "bytes=START-" for comparison. Prints row ids,
// statuses, sizes and times only: no titles, links or cookies.
//
// Run from app/:
//   dart run tool/probe_tail_range.dart --data-dir DIR --vk-session FILE
//     [--sample N] [--tail BYTES]

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// One answer: status, Content-Range, bytes received, milliseconds.
Future<(int, String?, Uint8List, int)> ask(
  HttpClient http,
  Uri link,
  String range,
) async {
  final clock = Stopwatch()..start();
  final request = await http.getUrl(link);
  request.headers.set(HttpHeaders.rangeHeader, range);
  final response = await request.close();
  final builder = BytesBuilder(copy: false);
  await for (final chunk in response) {
    builder.add(chunk);
    // A server that ignores the range sends the whole file: stop early.
    if (builder.length > 1 << 20) break;
  }
  return (
    response.statusCode,
    response.headers.value(HttpHeaders.contentRangeHeader),
    builder.takeBytes(),
    clock.elapsedMilliseconds,
  );
}

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  final dataDir = valueOf('--data-dir')!;
  final sessionPath = valueOf('--vk-session')!;
  final sample = int.tryParse(valueOf('--sample') ?? '') ?? 6;
  final tail = int.tryParse(valueOf('--tail') ?? '') ?? 16384;
  final db = sqlite3.open(
    p.join(dataDir, 'library.db'),
    mode: OpenMode.readOnly,
  );
  final rows =
      db
          .select(
            'SELECT id, source_key, access_key FROM tracks '
            'WHERE source_key IS NOT NULL AND gone_at_ms IS NULL',
          )
          .toList()
        ..shuffle(Random());
  db.close();
  final vk = VkClient(SessionCookie.loadAll(File(sessionPath)));
  final http = HttpClient();
  var done = 0;
  for (final row in rows) {
    if (done >= sample) break;
    try {
      final link = (await vk.resolveStream(
        row['source_key'] as String,
        row['access_key'] as String?,
      )).link;
      if (link == null) continue;
      done++;
      final (status, range, bytes, ms) = await ask(http, link, 'bytes=-$tail');
      final total = int.tryParse(range?.split('/').last ?? '');
      final id3v1 =
          bytes.length >= 128 &&
          String.fromCharCodes(
                bytes.sublist(bytes.length - 128, bytes.length - 125),
              ) ==
              'TAG';
      print(
        '#${row['id']} suffix: status $status, range $range, '
        '${bytes.length} B in $ms ms, ID3v1 $id3v1',
      );
      if (total != null) {
        final start = total - 128;
        final (s2, r2, b2, ms2) = await ask(http, link, 'bytes=$start-');
        final same =
            b2.length == 128 &&
            bytes.length >= 128 &&
            List.generate(
              128,
              (i) => b2[i] == bytes[bytes.length - 128 + i],
            ).every((x) => x);
        print(
          '#${row['id']} last 128: status $s2, range $r2, '
          '${b2.length} B in $ms2 ms, same bytes $same',
        );
      }
    } on Object catch (error) {
      print('#${row['id']} error: ${error.runtimeType}');
    }
  }
  http.close(force: true);
}
