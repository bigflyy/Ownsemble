// The Your devices controller (plan 15 E1e) with a library file, an
// identity kept in memory and the real server code on a local port: Turn
// on, rounds now and after a local change, the device rows, an app start
// with a kept identity, and Stop.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/devices_controller.dart';
import 'package:path/path.dart' as p;

import '../sync_support.dart' show song;
import 'local_server.dart';

void main() {
  final missing = localServerMissing();

  test(
    'Turn on, rounds, rows, a restart with the kept identity, Stop',
    () async {
      final server = await LocalSyncServer.start();
      final dir = Directory.systemTemp.createTempSync('ownsemble_devices_');
      try {
        final dbPath = p.join(dir.path, 'library.sqlite3');
        final store = LibraryStore.open(dbPath);
        final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
        final ids = store.upsertAll(vk, [
          song('1_1', 'Кино', 'Группа крови'),
          song('1_2', 'Mira', 'Slow'),
        ]);
        store.addFavorite(ids.first, atMs: 1000);
        final keeper = MemoryIdentity();
        var reloads = 0;
        DevicesController make() => DevicesController(
          store: store,
          dbPath: dbPath,
          keeper: keeper,
          deviceName: 'PC (Windows)',
          server: server.url,
          onLibraryChanged: (_) => reloads++,
        );

        final devices = make();
        await devices.start();
        expect(devices.on, isFalse);

        final code = await devices.turnOn(localServerPass);
        expect(code, matches(RegExp(r'^([2-9A-Z]{4}-){5}[2-9A-Z]{4}$')));
        expect(await keeper.load(), isNotNull);
        expect(store.changes.recording, isTrue);
        final first = await devices.syncNow();
        expect(first!.state, SyncState.upToDate, reason: first.detail);
        expect(devices.devices().single.name, 'PC (Windows)');
        expect(devices.devices().single.isThis, isTrue);

        // A local change starts a round about 5 s later (once the rounds
        // Turn on and Check now started are over).
        while (devices.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        final before = devices.last!.checkedMs;
        store.addFavorite(ids.last);
        await Future<void>.delayed(
          DevicesController.afterChange + const Duration(seconds: 3),
        );
        while (devices.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(devices.last!.checkedMs, greaterThan(before));
        // The favorite and the first `song` change naming that song.
        expect(devices.last!.sent, 2);
        devices.dispose();

        // The app starts again: the kept identity picks up where it was.
        final again = make();
        await again.start();
        expect(again.on, isTrue);
        final round = await again.syncNow();
        expect(round!.state, SyncState.upToDate, reason: round.detail);

        await again.stopSyncing();
        expect(again.on, isFalse);
        expect(await keeper.load(), isNull);
        expect(store.changes.recording, isFalse);
        expect(store.favorites().length, 2); // the library keeps everything
        expect(reloads, 0); // nothing came from another device
        again.dispose();
        store.close();
      } finally {
        await server.stop();
        try {
          dir.deleteSync(recursive: true);
        } on FileSystemException {
          // A failed check left the library open; it is a temp folder.
        }
      }
    },
    skip: missing,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
