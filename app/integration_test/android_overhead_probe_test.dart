// Probe of plan 14 D2 on the Android emulator: why the real app adds more
// time before a streamed song sounds (D1: app overhead median 544 ms) than
// the bare PlayerService did (B4: 138 ms).
//
// Plays random not-stored library songs with the app's PlayerService, muted,
// through the test account's kept session, alternating two setups song by
// song so the network's ups and downs fall on both alike:
// - "checked": with the app's VersionBook, as main.dart builds it, so the
//   stream proxy holds the audio back until the file's length is measured
//   from its first bytes (Stage K);
// - "bare": no VersionBook, as in B4.
// For each play it logs the proxy's requests: when the audio server's first
// bytes came and when mpv got its first bytes (the difference is the time
// held back), bytes held, and how many requests mpv made.
//
// Session 93 (plan 14 D2b): each request is marked "here" when the proxy
// answered it from bytes it had, "net" when it went to the audio server.
//
// Prints row ids, times and byte counts only: no titles, links or cookies.
// Run with --no-uninstall (uninstalling deletes the kept session's key).
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/playback/stream_proxy.dart';
import 'package:ownsemble/playback/version_book.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

/// Songs played in each setup.
const perSetup = 12;
const maxTries = 34;

void say(String line) {
  // ignore: avoid_print
  print('probe: $line');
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
          'max ${values.reduce(max)} (n=${values.length})';

/// Whether the proxy answered [log] from bytes it had (plan 14 D2b).
bool answeredHere(ProxyRequestLog log) =>
    log.tries.isNotEmpty && log.tries.first.startsWith('from ');

/// Whether the position still moves a second after the sound started.
Future<bool> keepsPlaying(PlayerService player) async {
  final before = player.position;
  await Future<void>.delayed(const Duration(milliseconds: 1000));
  return player.position - before >= const Duration(milliseconds: 500);
}

/// The numbers of one setup.
class Setup {
  Setup(this.name);
  final String name;
  final overhead = <int>[];
  final toSound = <int>[];
  final firstChunk = <int>[];
  final held = <int>[];
  final requests = <int>[];

  /// Overhead of plays where mpv asked more than once (plan 14 D2b: its
  /// later requests should be answered by the proxy, "here").
  final multiOverhead = <int>[];

  /// Of those later requests: answered here, and sent to the audio server.
  var laterHere = 0;
  var laterNet = 0;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('app overhead with and without the length check', () async {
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
    VkClient? clientOfSource(int? sourceId) {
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
    );
    // As main.dart builds it, but nothing it decides is saved.
    final book = VersionBook.vk(store, persist: false);
    final logs = <ProxyRequestLog>[];
    StreamSubscription<ProxyRequestLog>? listening;
    addTearDown(() async {
      await listening?.cancel();
      await player.dispose();
      store.close();
      for (final client in clients.values) {
        client.close();
      }
    });
    await player.init(mute: true);
    // The proxy exists once the player is started.
    listening = player.proxyRequests.listen(logs.add);

    final all = store.loadAll();
    final seed = DateTime.now().millisecondsSinceEpoch % 100000;
    final candidates =
        all
            .where(
              (t) =>
                  t.source == TrackSource.vk &&
                  t.inLibrary &&
                  !t.isGone &&
                  !storage.hasFile(t) &&
                  clientOfSource(t.sourceId) != null,
            )
            .toList()
          ..shuffle(Random(seed));
    say('${candidates.length} not stored, seed $seed');
    expect(candidates.length, greaterThanOrEqualTo(perSetup * 2));

    final checked = Setup('checked');
    final bare = Setup('bare');
    var tries = 0;
    for (final track in candidates) {
      if (checked.overhead.length >= perSetup &&
          bare.overhead.length >= perSetup) {
        break;
      }
      if (tries == maxTries) break;
      // Alternate, but fill whichever setup is behind.
      final setup = checked.overhead.length <= bare.overhead.length
          ? checked
          : bare;
      tries++;
      player.versions = identical(setup, checked) ? book : null;
      logs.clear();
      final timing = await player.play(track);
      final still = timing.ok && await keepsPlaying(player);
      await player.stop();
      // The proxy reports a request when mpv hangs up: after the stop.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final first = logs.where((l) => l.fromByte == null).firstOrNull;
      final heldMs =
          first?.firstByteMs == null || timing.networkFirstChunkMs == null
          ? null
          : first!.firstByteMs! - timing.networkFirstChunkMs!;
      say(
        '${setup.name} row ${track.id}: ok ${timing.ok}, still $still, link '
        '${timing.resolveMs} ms, first chunk ${timing.networkFirstChunkMs} ms, '
        'to sound ${timing.toSoundMs} ms, overhead ${timing.appOverheadMs} '
        'ms, held $heldMs ms, requests ${logs.length}: '
        '${logs.map((l) => '[${l.fromByte ?? 'whole'} ${answeredHere(l) ? 'here' : 'net'} hdr ${l.headersMs} '
            'first ${l.firstByteMs} ${l.bytes} B ${l.totalMs} ms ${l.end}]').join(' ')}'
        '${timing.error == null ? '' : ', error: ${timing.error}'}',
      );
      if (timing.ok && still && timing.appOverheadMs != null) {
        setup.overhead.add(timing.appOverheadMs!);
        setup.toSound.add(timing.toSoundMs);
        setup.firstChunk.add(timing.networkFirstChunkMs!);
        if (heldMs != null) setup.held.add(heldMs);
        setup.requests.add(logs.length);
        if (logs.length > 1) {
          setup.multiOverhead.add(timing.appOverheadMs!);
          // The first request mpv made always goes to the audio server.
          for (final log in logs.skip(1)) {
            if (answeredHere(log)) {
              setup.laterHere++;
            } else {
              setup.laterNet++;
            }
          }
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    for (final setup in [checked, bare]) {
      say('${setup.name}: overhead ${spread(setup.overhead)} ms');
      say('${setup.name}: to sound ${spread(setup.toSound)} ms');
      say('${setup.name}: first chunk ${spread(setup.firstChunk)} ms');
      say('${setup.name}: held before mpv ${spread(setup.held)} ms');
      say('${setup.name}: requests per play ${spread(setup.requests)}');
      say(
        '${setup.name}: overhead when mpv asked more than once '
        '${spread(setup.multiOverhead)} ms; later requests answered here '
        '${setup.laterHere}, from the audio server ${setup.laterNet}',
      );
    }
    expect(checked.overhead.length, perSetup);
    expect(bare.overhead.length, perSetup);
  }, timeout: const Timeout(Duration(minutes: 12)));
}
