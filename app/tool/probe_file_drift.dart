// Plan 18 B1 (session 119): does VK give the same bytes for one upload over
// time? For songs stored weeks ago in a test data folder, reads VK's file of
// the same upload now (into memory, never saved or played) and compares it
// with the stored file: size, whole-file equality, the ID3v2 tag's size, the
// MP3 audio after the tag, the first frame's bitrate and the length.
//
// Read-only on VK and on the data folder. Prints only track ids, dates and
// numbers: no titles, links, tokens or keys.
//
// Run from app/:
//   dart run tool/probe_file_drift.dart --data-dir DIR --vk-session FILE
//     [--limit N]

// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ownsemble/library/library_schema.dart' show resolveAudioPath;
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'probe_own_file.dart' show fetchAll, mp3Seconds;

/// The ID3v2 tag's length at the start of [bytes], 0 when there is none.
int id3v2Length(Uint8List bytes) =>
    bytes.length > 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33
    ? 10 + ((bytes[6] << 21) | (bytes[7] << 14) | (bytes[8] << 7) | bytes[9])
    : 0;

/// Whether [bytes] end with a 128-byte ID3v1 tag.
bool hasId3v1(Uint8List bytes) =>
    bytes.length > 128 &&
    bytes[bytes.length - 128] == 0x54 &&
    bytes[bytes.length - 127] == 0x41 &&
    bytes[bytes.length - 126] == 0x47;

/// The MP3 audio of [bytes]: without the ID3v2 tag in front and an ID3v1
/// tag at the end.
Uint8List audioOf(Uint8List bytes) {
  final start = id3v2Length(bytes).clamp(0, bytes.length);
  final end = hasId3v1(bytes) ? bytes.length - 128 : bytes.length;
  return Uint8List.sublistView(bytes, start, end < start ? start : end);
}

/// The first MP3 frame's bitrate in kbit/s, after the ID3v2 tag.
int? firstKbps(Uint8List bytes) {
  const v1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320];
  for (var i = id3v2Length(bytes); i + 3 < bytes.length; i++) {
    if (bytes[i] == 0xFF && (bytes[i + 1] & 0xE0) == 0xE0) {
      final index = bytes[i + 2] >> 4;
      final mpeg1 = ((bytes[i + 1] >> 3) & 3) == 3;
      if (mpeg1 && index > 0 && index < 15) return v1[index];
    }
  }
  return null;
}

String shortHash(Uint8List bytes) =>
    sha256.convert(bytes).toString().substring(0, 12);

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  final dataDir = valueOf('--data-dir');
  final sessionPath = valueOf('--vk-session');
  final limit = int.tryParse(valueOf('--limit') ?? '') ?? 10;
  // --twice: compares two reads of VK's file made now, instead of the
  // stored file with one read now (does VK vary its bytes per request?).
  final twice = args.contains('--twice');
  if (dataDir == null || sessionPath == null) {
    stderr.writeln('--data-dir and --vk-session are required');
    exitCode = 2;
    return;
  }
  final db = sqlite3.open(
    p.join(dataDir, 'library.db'),
    mode: OpenMode.readOnly,
  );
  final rows = db.select(
    'SELECT a.track_id, a.path, a.bytes, a.stored_at_ms, t.source_key, '
    't.access_key, t.duration_sec FROM audio_files a '
    'JOIN tracks t ON t.id = a.track_id '
    'WHERE t.source_key IS NOT NULL ORDER BY a.stored_at_ms ASC LIMIT ?',
    [limit],
  );
  db.close();
  final vk = VkClient(SessionCookie.loadAll(File(sessionPath)));
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  var same = 0, tagOnly = 0, audioDiffers = 0, failed = 0;
  print(
    'track stored_on stored_bytes now_bytes whole_equal '
    'tag_old/tag_new v1_old/v1_new audio_equal kbps_old/kbps_new '
    'seconds_old/seconds_new listed_s',
  );
  for (final row in rows) {
    final id = row['track_id'] as int;
    final storedOn = DateTime.fromMillisecondsSinceEpoch(
      row['stored_at_ms'] as int,
    ).toIso8601String().substring(0, 10);
    final file = File(resolveAudioPath(dataDir, row['path'] as String));
    if (!file.existsSync()) {
      print('$id $storedOn stored file missing');
      failed++;
      continue;
    }
    var old = file.readAsBytesSync();
    Uint8List now;
    try {
      final link = (await vk.resolveStream(
        row['source_key'] as String,
        row['access_key'] as String?,
      )).link;
      if (link == null) {
        print('$id $storedOn no link now');
        failed++;
        continue;
      }
      now = await fetchAll(http, link);
      if (twice) {
        old = now;
        final again = (await vk.resolveStream(
          row['source_key'] as String,
          row['access_key'] as String?,
        )).link;
        if (again == null) throw StateError('no second link');
        now = await fetchAll(http, again);
      }
    } on Object catch (error) {
      print('$id $storedOn fetch failed ${error.runtimeType}');
      failed++;
      continue;
    }
    final wholeEqual =
        old.length == now.length && shortHash(old) == shortHash(now);
    final oldAudio = audioOf(old), nowAudio = audioOf(now);
    final audioEqual =
        oldAudio.length == nowAudio.length &&
        shortHash(oldAudio) == shortHash(nowAudio);
    if (wholeEqual) {
      same++;
    } else if (audioEqual) {
      tagOnly++;
    } else {
      audioDiffers++;
    }
    print(
      '$id $storedOn ${old.length} ${now.length} $wholeEqual '
      '${id3v2Length(old)}/${id3v2Length(now)} '
      '${hasId3v1(old)}/${hasId3v1(now)} $audioEqual '
      '${firstKbps(old)}/${firstKbps(now)} '
      '${mp3Seconds(old)?.toStringAsFixed(1)}/'
      '${mp3Seconds(now)?.toStringAsFixed(1)} ${row['duration_sec']}',
    );
  }
  http.close(force: true);
  print(
    'summary: ${rows.length} songs, identical $same, only tags differ '
    '$tagOnly, audio differs $audioDiffers, not compared $failed',
  );
}
