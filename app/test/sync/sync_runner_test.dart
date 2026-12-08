// Turn on and a round in a background isolate with its own library
// connection (plan 15 E1c), against the real server code on a local port.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_runner.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:path/path.dart' as p;
import 'package:sodium/sodium.dart';

import '../sync_support.dart' show song;
import 'local_server.dart';

void main() {
  final missing = localServerMissing();

  test('Turn on and a round run off this isolate', () async {
    final server = await LocalSyncServer.start();
    final dir = Directory.systemTemp.createTempSync('ownsemble_runner_');
    try {
      final dbPath = p.join(dir.path, 'library.sqlite3');
      final store = LibraryStore.open(dbPath);
      final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      final ids = store.upsertAll(vk, [song('1_1', 'Кино', 'Группа крови')]);
      store.addFavorite(ids.single, atMs: 1000);

      final on = await turnOnInBackground(
        dbPath: dbPath,
        plan: TurnOnPlan.make(await SodiumInit.init(), server: server.url),
        pass: localServerPass,
        deviceName: 'PC',
      );
      // The UI's own connection sees what the background one recorded.
      expect(store.changes.device, on.identity.device);
      expect(store.changes.ownSeq, greaterThanOrEqualTo(2));

      final report = await syncRoundInBackground(
        dbPath: dbPath,
        identity: on.identity,
      );
      expect(report.state, SyncState.upToDate, reason: report.detail);
      expect(report.sent, store.changes.ownSeq);
      expect(report.identity.committedSeq, store.changes.ownSeq);
      store.close();
    } finally {
      await server.stop();
      dir.deleteSync(recursive: true);
    }
  }, skip: missing);
}
