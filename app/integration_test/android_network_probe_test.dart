// Plan 14 B4 probe on the Android emulator: where the first audio chunk's
// time goes (Windows ~280 ms, the emulator ~1650 ms in sound-88a). One VK
// audio link is asked for through the kept session; then its host is looked
// up, connected to over IPv4 and IPv6, the TLS handshake timed, and the
// first byte fetched with dart:io's HttpClient, three times each.
// Prints times and address counts only: never the link, host or addresses.
//
//   flutter test integration_test/android_network_probe_test.dart \
//       -d emulator-5660 --no-uninstall
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/stream_route.dart';
import 'package:ownsemble/vk/sealed_session_folder.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:path/path.dart' as p;

void say(String line) {
  // ignore: avoid_print
  print('probe: $line');
}

Future<int> timed(Future<void> Function() step) async {
  final clock = Stopwatch()..start();
  await step();
  return clock.elapsedMilliseconds;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('where the first chunk time goes', () async {
    final dataDir = await defaultDataDir();
    final kept = (await SealedSessionFolder.open(
      dataDir,
      const AndroidKeystoreCipher(),
    )).load();
    final clients = {for (final s in kept) s.account: VkClient(s.cookies)};
    final store = LibraryStore.open(p.join(dataDir, 'library.db'));
    final sources = store.sources();
    VkClient? clientOfSource(int id) {
      final source = sources.where((s) => s.id == id).firstOrNull;
      return source?.kind == TrackSource.vk ? clients[source!.account] : null;
    }

    final tracks = store
        .loadAll()
        .where((t) => t.source == TrackSource.vk && !t.isGone)
        .toList();
    Uri? link;
    for (final track in tracks.take(10)) {
      final routed = await resolveRouted(streamRoutes(track, clientOfSource));
      link = routed?.stream.link;
      if (link != null) break;
    }
    expect(link, isNotNull);
    final host = link!.host;
    final port = link.hasPort ? link.port : 443;

    for (var round = 1; round <= 3; round++) {
      late List<InternetAddress> addresses;
      final lookupMs = await timed(() async {
        addresses = await InternetAddress.lookup(host);
      });
      final v4 = addresses.where((a) => a.type == InternetAddressType.IPv4);
      final v6 = addresses.where((a) => a.type == InternetAddressType.IPv6);
      say(
        'round $round: lookup $lookupMs ms, ${v4.length} IPv4, ${v6.length} '
        'IPv6, first is ${addresses.first.type.name}',
      );
      for (final family in [v4, v6]) {
        if (family.isEmpty) continue;
        final name = family.first.type.name;
        try {
          final ms = await timed(() async {
            final socket = await Socket.connect(
              family.first,
              port,
              timeout: const Duration(seconds: 5),
            );
            socket.destroy();
          });
          say('  TCP $name: $ms ms');
        } on Object catch (e) {
          say('  TCP $name: failed (${e.runtimeType})');
        }
      }
      final byName = await timed(() async {
        final socket = await Socket.connect(
          host,
          port,
          timeout: const Duration(seconds: 6),
        );
        socket.destroy();
      });
      say('  TCP by name: $byName ms');
      final tls = await timed(() async {
        final socket = await SecureSocket.connect(
          host,
          port,
          timeout: const Duration(seconds: 6),
        );
        socket.destroy();
      });
      say('  TCP + TLS by name: $tls ms');
      final http = HttpClient()..connectionTimeout = const Duration(seconds: 6);
      var headersMs = 0;
      var firstByteMs = 0;
      final clock = Stopwatch()..start();
      final request = await http.getUrl(link);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-65535');
      final response = await request.close();
      headersMs = clock.elapsedMilliseconds;
      await response.first;
      firstByteMs = clock.elapsedMilliseconds;
      http.close(force: true);
      say(
        '  HttpClient: status ${response.statusCode}, headers $headersMs ms, '
        'first bytes $firstByteMs ms',
      );
    }
    store.close();
    for (final c in clients.values) {
      c.close();
    }
  });
}
