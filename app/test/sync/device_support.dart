// Installs for the sync engine and flow tests (plan 15 E1): each a library
// in memory with the same three VK songs, an identity, and rounds against
// the local server (local_server.dart).
import 'package:ownsemble/devices/sync_api.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:sodium/sodium.dart';

import '../sync_support.dart' show song;
import 'local_server.dart';

/// The server name identities carry in tests: pairing codes take only
/// https servers, while the client talks to the local server's url.
const testServerName = 'https://sync.test';

/// One install.
class Device {
  Device(this.name) {
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    ids = store.upsertAll(vk, [
      song('1_1', 'Кино', 'Группа крови'),
      song('1_2', 'Ada Reyes', 'Glass Harbour'),
      song('1_3', 'Mira', 'Slow'),
    ]);
  }

  final String name;
  final store = LibraryStore.open(':memory:');
  late final List<int> ids;
  SyncIdentity? identity;

  Set<String?> favorites() => {
    for (final f in store.favorites()) store.songKeyOf(f.trackId),
  };

  int plays() => store.history().length;

  SyncApi api(String url) => SyncApi(
    url,
    auth: SyncAuth(
      group: identity!.group,
      device: identity!.device,
      token: DeviceToken(identity!.token),
    ),
  );

  /// One round against [url]; keeps the identity it returns.
  Future<RoundReport> round(
    Sodium sodium,
    String url, {
    bool forceSnapshot = false,
  }) async {
    final client = api(url);
    try {
      final report = await SyncEngine(
        store: store,
        sodium: sodium,
        identity: identity!,
        api: client,
      ).round(forceSnapshot: forceSnapshot);
      identity = report.identity;
      return report;
    } finally {
      client.close();
    }
  }

  /// Turns sync on as the group's first device.
  Future<TurnedOn> turnOnAt(
    Sodium sodium,
    String url, {
    String server = testServerName,
  }) async {
    final client = SyncApi(url);
    try {
      final on = await turnOn(
        store: store,
        sodium: sodium,
        api: client,
        server: server,
        pass: localServerPass,
        deviceName: name,
      );
      identity = on.identity;
      return on;
    } finally {
      client.close();
    }
  }
}
