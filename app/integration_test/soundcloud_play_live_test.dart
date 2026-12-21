// Plan 24 B1 in the app: SoundCloud songs played by media_kit (the app's
// libmpv, muted, the app's mpv options), three ways:
//   ours   - a local playlist whose parts our PartReader fetches several at
//            a time (LocalHls), the way the app is meant to play them;
//   direct - mpv on SoundCloud's own playlist (the baseline: 10-18 s with
//            the mpv command line, session 139);
//   file   - the joined file (init + parts) saved by the reader, from disk.
// Also a seek far ahead while the reader still fetches, and the saved
// file's length against the playlist's.
//
// Queries come from a file (OWNSEMBLE_SC_QUERIES: "artist title<TAB>listed
// seconds" per line). Prints song numbers and times only: no titles, links
// or ids.
//
//   flutter test integration_test/soundcloud_play_live_test.dart -d linux \
//     --dart-define=OWNSEMBLE_SC_QUERIES=... --dart-define=OWNSEMBLE_SC_OUT=...
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/soundcloud/hls_playlist.dart';
import 'package:ownsemble/soundcloud/local_hls.dart';
import 'package:ownsemble/soundcloud/part_reader.dart';
import 'package:ownsemble/soundcloud/soundcloud_client.dart';
import 'package:path/path.dart' as p;

const queriesFile = String.fromEnvironment('OWNSEMBLE_SC_QUERIES');
const outDir = String.fromEnvironment('OWNSEMBLE_SC_OUT');

void say(String line) {
  // ignore: avoid_print
  print('sc: $line');
}

String spread(List<int> values) {
  if (values.isEmpty) return 'none';
  final sorted = [...values]..sort();
  return 'median ${sorted[sorted.length ~/ 2]}, min ${sorted.first}, '
      'max ${sorted.last} ms (n=${values.length})';
}

/// Waits until [player] plays decoded audio past [from]: the position moves
/// only while decoded audio goes out. Returns the ms it took, or null.
Future<int?> soundAfter(
  Player player,
  Stopwatch clock, {
  Duration from = Duration.zero,
  Duration limit = const Duration(seconds: 40),
}) async {
  final end = clock.elapsed + limit;
  while (clock.elapsed < end) {
    final at = player.state.position;
    if (at > from + const Duration(milliseconds: 150) &&
        (player.state.audioParams.sampleRate ?? 0) > 0) {
      return clock.elapsedMilliseconds;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('SoundCloud songs play in media_kit through our part reader', () async {
    expect(queriesFile, isNotEmpty, reason: 'OWNSEMBLE_SC_QUERIES');
    final queries = [
      for (final line in File(queriesFile).readAsLinesSync())
        if (line.contains('\t'))
          (line.split('\t').first, int.parse(line.split('\t').last.trim())),
    ];
    MediaKit.ensureInitialized();
    final player = Player(
      configuration: const PlayerConfiguration(
        muted: true,
        bufferSize: 8 * 1024 * 1024,
      ),
    );
    final mpv = player.platform as NativePlayer;
    for (final option in defaultMpvOptions.entries) {
      await mpv.setProperty(option.key, option.value);
    }
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    final sc = SoundCloudClient(http: http);
    final local = await LocalHls.start();
    final out = Directory(
      outDir.isEmpty ? Directory.systemTemp.createTempSync().path : outDir,
    )..createSync(recursive: true);

    final idClock = Stopwatch()..start();
    await sc.ensureClientId();
    say('client id (cold) ${idClock.elapsedMilliseconds} ms');

    final oursCold = <int>[], oursWarm = <int>[], direct = <int>[];
    final file = <int>[], seeks = <int>[];
    var lengthMisses = 0;
    final resolves = <int>[], firstParts = <int>[], wholes = <int>[];
    var tried = 0, failed = 0;
    for (final (index, (query, listed)) in queries.indexed) {
      final n = index + 1;
      final searchClock = Stopwatch()..start();
      final found = await sc.search(query);
      final song = found
          .where(
            (t) =>
                t.full &&
                t.playable != null &&
                (t.seconds - listed).abs() <= max(3, listed * 0.02),
          )
          .firstOrNull;
      if (song == null) {
        say('song $n: no full match (${found.length} found)');
        continue;
      }
      tried++;
      say('song $n: search ${searchClock.elapsedMilliseconds} ms');

      // direct first on odd songs (up to 3), so it meets a cold CDN; ours
      // then plays those songs warm, and the even songs cold.
      final warm = n.isOdd && direct.length < 3;
      if (warm) {
        try {
          final directClock = Stopwatch()..start();
          final stream = await sc.playlistLink(song.playable!);
          await player.open(Media(stream.toString()));
          final heardDirect = await soundAfter(player, directClock);
          say('song $n: direct sound ${heardDirect ?? 'never'} ms');
          if (heardDirect != null) direct.add(heardDirect);
        } on SoundCloudException catch (error) {
          say('song $n: direct: $error');
        }
        await player.stop();
      }

      // ours: resolve + playlist, then the reader and the local playlist.
      final clock = Stopwatch()..start();
      final HlsPlaylist list;
      try {
        list = await sc.playlist(song.playable!);
      } on SoundCloudException catch (error) {
        failed++;
        say('song $n: $error');
        continue;
      }
      final resolved = clock.elapsedMilliseconds;
      resolves.add(resolved);
      final reader = PartReader(
        list,
        http: http,
        headers: {HttpHeaders.userAgentHeader: soundcloudUserAgent},
        folder: Directory(p.join(out.path, 'parts-$n')),
      )..start();
      int? wholeAt;
      unawaited(
        reader.whole.then(
          (_) => wholeAt = clock.elapsedMilliseconds - resolved,
          onError: (_) {},
        ),
      );
      unawaited(
        reader
            .part(min(1, reader.count - 1))
            .then(
              (_) => firstParts.add(clock.elapsedMilliseconds - resolved),
              onError: (_) {},
            ),
      );
      await player.open(Media(local.add(reader).toString()));
      final heard = await soundAfter(player, clock);
      if (heard == null) {
        failed++;
        say(
          'song $n: ours never sounded (${reader.fetched}/${reader.count} '
          'parts in)',
        );
        await player.stop();
        reader.close();
        continue;
      }
      (warm ? oursWarm : oursCold).add(heard);
      say(
        'song $n: ours (${warm ? 'warm' : 'cold'}): resolve+list $resolved ms, sound $heard ms, '
        '${reader.count} files, ${list.seconds.toStringAsFixed(1)} s, '
        'sample rate ${player.state.audioParams.sampleRate}',
      );

      // A seek to 70 % while the reader may still fetch.
      if (reader.fetched < reader.count) {
        final target = Duration(seconds: (list.seconds * 0.7).round());
        final seekClock = Stopwatch()..start();
        await player.seek(target);
        final seeked = await soundAfter(player, seekClock, from: target);
        if (seeked != null) seeks.add(seeked);
        say(
          'song $n: seek to 70 % with ${reader.fetched}/${reader.count} in: '
          '${seeked ?? 'never'} ms',
        );
      }
      await player.stop();

      // The whole song joined from the parts.
      try {
        await reader.whole.timeout(const Duration(seconds: 90));
        wholes.add(wholeAt ?? clock.elapsedMilliseconds - resolved);
        final saved = File(p.join(out.path, 'song-$n.m4a'));
        final bytes = await reader.saveTo(saved);
        final fileClock = Stopwatch()..start();
        await player.open(Media(saved.path));
        final fromDisk = await soundAfter(player, fileClock);
        final length = player.state.duration.inMilliseconds / 1000;
        say(
          'song $n: whole at ${wholes.last} ms after resolve, '
          '${(bytes / 1e6).toStringAsFixed(2)} MB, file sound '
          '${fromDisk ?? 'never'} ms, length ${length.toStringAsFixed(1)} s '
          'vs playlist ${list.seconds.toStringAsFixed(1)} s',
        );
        if (fromDisk != null) file.add(fromDisk);
        if ((length - list.seconds).abs() >= 1.5) lengthMisses++;
        await player.stop();
        saved.deleteSync();
      } on Object catch (error) {
        failed++;
        say('song $n: whole file failed: ${error.runtimeType}');
      }
      reader.close();
    }
    say('tried $tried, failed $failed');
    say('ours, cold (resolve to sound): ${spread(oursCold)}');
    say('ours, warm after direct: ${spread(oursWarm)}');
    say('  resolve+list: ${spread(resolves)}');
    say('  init+first part after list: ${spread(firstParts)}');
    say('  whole song after list: ${spread(wholes)}');
    say('seek to 70 % while reading: ${spread(seeks)}');
    say('direct (mpv on the playlist): ${spread(direct)}');
    say('file from disk: ${spread(file)}');
    await player.dispose();
    await local.close();
    http.close(force: true);
    expect(tried, greaterThanOrEqualTo(4));
    expect(failed, 0);
    expect(lengthMisses, 0, reason: 'saved file length vs playlist');
  }, timeout: const Timeout(Duration(minutes: 20)));
}
