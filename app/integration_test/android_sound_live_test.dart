// Real sound check of plan 14 B4 on the Android emulator: the app's own
// player (media_kit with the Android libmpv) plays random songs of the test
// library, muted, streamed through the local stream proxy on 127.0.0.1,
// through the test account's kept session (sealed in the app's data folder
// after the user typed the login once). Each song must start and keep
// playing for a second, with a decoded sample rate: mpv moves the position
// only while decoded audio goes to the audio output. Then a few songs are
// saved into the cache in the app's own folder and played from there.
//
// Prints row ids, times and sample rates only: no titles, links or cookies.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.
//
//   flutter test integration_test/android_sound_live_test.dart \
//       -d emulator-5660 --no-uninstall
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

/// How many streamed songs must play, and how many tries that may take
/// (VK withholds some songs from streaming; each failure is printed).
const wantStreamed = 20;
const maxTries = 30;

/// How many songs are saved to the cache and then played from it.
const wantCached = 3;

void say(String line) {
  // ignore: avoid_print
  print('sound: $line');
}

/// Whether the position still moves a second after the sound started:
/// mpv advances it only while decoded audio is being played.
Future<bool> keepsPlaying(PlayerService player) async {
  final before = player.position;
  await Future<void>.delayed(const Duration(milliseconds: 1000));
  final after = player.position;
  return after - before >= const Duration(milliseconds: 500);
}

double median(List<int> values) {
  if (values.isEmpty) return double.nan;
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid].toDouble()
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

String spread(List<int> values) => values.isEmpty
    ? 'none'
    : 'median ${median(values).round()}, min ${values.reduce(min)}, '
          'max ${values.reduce(max)} ms (n=${values.length})';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('random songs play muted with decoded audio', () async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    final dataDir = await defaultDataDir();
    final kept = (await SealedSessionFolder.open(
      dataDir,
      const AndroidKeystoreCipher(),
    )).load();
    expect(kept, isNotEmpty, reason: 'no kept session: type the login once');
    final clients = {
      for (final session in kept) session.account: VkClient(session.cookies),
    };

    final store = LibraryStore.open(p.join(dataDir, 'library.db'));
    final sources = store.sources();
    VkClient? clientOfSource(int sourceId) {
      final source = sources.where((s) => s.id == sourceId).firstOrNull;
      if (source == null || source.kind != TrackSource.vk) return null;
      return clients[source.account];
    }

    final storage = AudioStorage(dataDir: dataDir, store: store);
    final player = PlayerService(
      accounts: clientOfSource,
      muted: true,
      dataDir: dataDir,
      storage: storage,
      mpvLog: File(p.join(dataDir, 'mpv-sound-check.log')),
    );
    addTearDown(() async {
      await player.dispose();
      store.close();
      for (final client in clients.values) {
        client.close();
      }
    });
    await player.init(mute: true);

    final all = store.loadAll();
    final seed = DateTime.now().millisecondsSinceEpoch % 100000;
    final candidates =
        all
            .where(
              (t) =>
                  t.source == TrackSource.vk &&
                  !t.isGone &&
                  !storage.hasFile(t) &&
                  clientOfSource(t.sourceId) != null,
            )
            .toList()
          ..shuffle(Random(seed));
    say(
      'library ${all.length} songs, ${candidates.length} not stored, '
      'seed $seed, data folder $dataDir',
    );
    expect(candidates.length, greaterThanOrEqualTo(wantStreamed));

    final toSound = <int>[];
    final overhead = <int>[];
    final firstChunk = <int>[];
    final resolve = <int>[];
    final rates = <int>{};
    final failures = <String>[];
    var played = 0;
    var tries = 0;
    for (final track in candidates) {
      if (played == wantStreamed || tries == maxTries) break;
      tries++;
      final timing = await player.play(track);
      final still = timing.ok && await keepsPlaying(player);
      say(
        'stream row ${track.id}: ok ${timing.ok}, link ${timing.resolveMs} '
        'ms, first chunk ${timing.networkFirstChunkMs} ms, to sound '
        '${timing.toSoundMs} ms, app overhead ${timing.appOverheadMs} ms, '
        'rate ${timing.sampleRate}, still playing after 1 s $still'
        '${timing.error == null ? '' : ', error: ${timing.error}'}',
      );
      await player.stop();
      if (timing.ok && still && (timing.sampleRate ?? 0) > 0) {
        played++;
        toSound.add(timing.toSoundMs);
        resolve.add(timing.resolveMs);
        if (timing.networkFirstChunkMs != null) {
          firstChunk.add(timing.networkFirstChunkMs!);
        }
        if (timing.appOverheadMs != null) overhead.add(timing.appOverheadMs!);
        rates.add(timing.sampleRate!);
      } else {
        failures.add(
          'row ${track.id}: ${timing.error ?? (timing.ok ? 'stopped after the start' : 'no sound')}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    say('streamed: $played of $tries tries played with decoded audio');
    say('  click to sound: ${spread(toSound)}');
    say('  VK link: ${spread(resolve)}');
    say('  network first chunk: ${spread(firstChunk)}');
    say('  app overhead: ${spread(overhead)}');
    say('  sample rates: $rates');
    for (final failure in failures) {
      say('  failed $failure');
    }

    // Cached: saved whole into the app's own cache folder, then played
    // from the file.
    final cachedTimes = <int>[];
    final toCache = candidates.skip(tries).take(wantCached).toList();
    for (final track in toCache) {
      final clock = Stopwatch()..start();
      await storage.download(track, () async {
        final routed = await player.resolveStream(track);
        return routed?.stream.link;
      }, pin: false);
      final path = storage.stateOf(track).path;
      expect(path, isNotNull, reason: 'row ${track.id} was not saved');
      final file = storage.fileAt(path!);
      expect(p.isWithin(dataDir, file.path), isTrue, reason: file.path);
      say(
        'saved row ${track.id}: ${file.lengthSync()} bytes in '
        '${clock.elapsedMilliseconds} ms at ${p.relative(file.path, from: dataDir)}',
      );
      final timing = await player.play(track);
      final still = timing.ok && await keepsPlaying(player);
      say(
        'cached row ${track.id}: ok ${timing.ok}, cached ${timing.cached}, '
        'to sound ${timing.toSoundMs} ms, rate ${timing.sampleRate}, still '
        'playing after 1 s $still'
        '${timing.error == null ? '' : ', error: ${timing.error}'}',
      );
      await player.stop();
      expect(timing.ok && timing.cached && still, isTrue);
      cachedTimes.add(timing.toSoundMs);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    say('cached click to sound: ${spread(cachedTimes)}');

    expect(played, wantStreamed, reason: failures.join('; '));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
