// Plan 21 A4: one more song for the letter-level lyrics test page, picked by
// the user, from an account's library without a stored file or fit.
// Read-only on VK (audio.getById, audio.getLyrics only).
//
//   dart run tool/letters_fetch.dart --library DB --vk-session FILE
//       --ref REF --out DIR [--fit MODEL.onnx ONNXRUNTIME.dll LIBMPV.dll]
//       [--plain-lyrics FILE]
//
// DB is a library.db that knows the song (opened read-only); FILE is the
// session of the account that has it. Writes into DIR:
//   vk_REF.mp3     the song's file, as the app stores it;
//   REF.json       its artist, title and timed lyrics, picked as the app
//                  picks them (VK timed first, then LRCLIB, NetEase, QQ;
//                  with none, VK's plain words, timed by --fit);
//   REF.emission   with --fit: the model's output as "Fit to this
//                  recording" caches it (a model run: through agg-queue),
//                  and the fit's sure share is added to REF.json.
// letter_times.dart --add DIR reads these beside a data folder's songs.
// --plain-lyrics FILE (plan 22 A2-1): when no source has timed lyrics and VK
// has no plain words, the lines of FILE are used as plain words (source
// 'file'), placed by --fit like VK's plain words.
// Prints counts, sources and times only: no title, lyric line or link.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/vk/vk_lyrics.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  final library = valueOf('--library');
  final sessionPath = valueOf('--vk-session');
  final ref = valueOf('--ref');
  final outPath = valueOf('--out');
  if (library == null ||
      sessionPath == null ||
      ref == null ||
      outPath == null) {
    print(
      'usage: --library DB --vk-session FILE --ref REF --out DIR '
      '[--fit MODEL ORT MPV] [--plain-lyrics FILE]',
    );
    exit(2);
  }
  final out = Directory(outPath)..createSync(recursive: true);
  final infoFile = File(p.join(out.path, '$ref.json'));
  final audio = File(p.join(out.path, 'vk_$ref.mp3'));

  if (!infoFile.existsSync() || !audio.existsSync()) {
    final db = sqlite3.open(library, mode: OpenMode.readOnly);
    final rows = db.select(
      'SELECT artist, title, album, duration_sec, access_key '
      'FROM tracks WHERE source_key = ?',
      [ref],
    );
    db.close();
    if (rows.isEmpty) {
      print('$ref: not in the library');
      exit(1);
    }
    final row = rows.first;
    final accessKey = row['access_key'] as String?;
    final vk = VkClient(SessionCookie.loadAll(File(sessionPath)));

    if (!infoFile.existsSync()) {
      Lyrics? picked;
      Lyrics? vkPlain;
      final answer = await fetchVkLyrics(
        vk.call,
        sourceKey: ref,
        accessKey: accessKey,
      );
      if (answer case VkLyricsFound(:final lyrics)) {
        print('vk: ${lyrics.lines.length} lines, timed ${lyrics.timed}');
        if (lyrics.timed) picked = lyrics;
        if (!lyrics.timed) vkPlain = lyrics;
      } else {
        print('vk: none');
      }
      if (picked == null) {
        final names = SongNames(
          artist: row['artist'] as String,
          title: row['title'] as String,
          album: row['album'] as String?,
          seconds: row['duration_sec'] as int,
        );
        for (final source in outsideLyricsSources(httpGetJson())) {
          try {
            final found = await source.find(names);
            if (found == null) {
              print('${source.id}: none');
              continue;
            }
            print(
              '${source.id}: ${found.lyrics.lines.length} lines, '
              'timed ${found.lyrics.timed}, names ${found.names.name}, '
              'length diff ${found.lengthDiff} s, '
              'other version ${found.otherVersion}',
            );
            if (found.lyrics.timed) {
              picked = found.lyrics;
              break;
            }
          } on Object catch (error) {
            print('${source.id}: error $error');
          }
        }
      }
      // No timed lyrics anywhere: VK's plain words, which --fit places on
      // the recording as the app's plain-words fit does (plan 10 H2).
      picked ??= vkPlain;
      final plainFile = valueOf('--plain-lyrics');
      if (picked == null && plainFile != null) {
        final lines = File(plainFile)
            .readAsLinesSync()
            .map((line) => line.trim())
            .where((line) => line.isNotEmpty)
            .map(LyricLine.new)
            .toList();
        if (lines.isNotEmpty) picked = Lyrics(source: 'file', lines: lines);
      }
      if (picked == null) {
        print('$ref: no lyrics found');
        exit(1);
      }
      infoFile.writeAsStringSync(
        jsonEncode({
          'artist': row['artist'],
          'title': row['title'],
          'source': picked.source,
          'lines': picked.linesToJson(),
        }),
      );
      print('lyrics: ${picked.source}, ${picked.lines.length} lines');
    }

    if (!audio.existsSync()) {
      final clock = Stopwatch()..start();
      final stream = await vk.resolveStream(ref, accessKey);
      final link = stream.link;
      if (link == null) {
        print('$ref: VK gives no link (restricted ${stream.restricted})');
        exit(1);
      }
      final bytes = await _download(link, audio);
      print('audio: $bytes bytes in ${clock.elapsedMilliseconds} ms');
    }
  }

  final fit = args.indexOf('--fit');
  if (fit < 0) return;
  final info = jsonDecode(infoFile.readAsStringSync()) as Map<String, dynamic>;
  final lines = Lyrics.linesFromJson(info['lines'] as String);
  final tools = FitTools(
    modelPath: File(args[fit + 1]).absolute.path,
    onnxRuntimePath: File(args[fit + 2]).absolute.path,
    mpvPath: File(args[fit + 3]).absolute.path,
    tempDir: Directory.systemTemp.path,
  );
  final result = await fitToRecording(
    audio.path,
    lines,
    tools,
    emissionCachePath: p.join(out.path, '$ref.emission'),
  );
  info['sure'] = result.sureShare;
  if (result.plain) {
    // The fitted starts become the lines' own times, as the app shows a
    // fit of plain words; letter_times.dart then aligns them like any.
    final timed = <LyricLine>[
      for (final (i, line) in lines.indexed)
        if (result.lines[i] case final placed?)
          LyricLine(line.text, startMs: placed.startMs, endMs: placed.endMs),
    ];
    info['lines'] = Lyrics(source: 'fit', lines: timed).linesToJson();
    info['plain_fit'] = true;
    info['shuffle_gain'] = result.shuffleGain;
    print('plain words fitted: ${timed.length} of ${lines.length} lines');
  }
  infoFile.writeAsStringSync(jsonEncode(info));
  print(
    'fit: sure ${(result.sureShare * 100).round()}% of '
    '${result.lines.length} lines, ${result.elapsedMs} ms',
  );
}

/// Fetches [url] whole into [target] through a `.part` file; returns the
/// size. (The app's fetchToFile lives in a Flutter library.)
Future<int> _download(Uri url, File target) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final part = File('${target.path}.part');
  try {
    final response = await (await http.getUrl(url))
        .close()
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('status ${response.statusCode}');
    }
    final sink = part.openWrite();
    await response.timeout(const Duration(seconds: 30)).pipe(sink);
    final bytes = part.lengthSync();
    if (response.contentLength > 0 && bytes != response.contentLength) {
      throw HttpException('short body: $bytes of ${response.contentLength}');
    }
    part.renameSync(target.path);
    return bytes;
  } finally {
    if (part.existsSync()) part.deleteSync();
    http.close();
  }
}
