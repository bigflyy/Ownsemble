// How the Your devices controller starts (plan 15 E1e, review of session
// 102): a kept identity that does not open is tried again and then shown
// as such, with recording left as it was; Turn on waits for the identity
// to be read; Stop forgets an identity that cannot be opened.
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/change_log.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/ui/devices_controller.dart';

/// An identity file that exists but does not open [failures] times.
class _Stubborn implements IdentityKeeper {
  _Stubborn(this.failures);

  int failures;
  SyncIdentity? identity;
  bool stored = true;
  int loads = 0;

  @override
  Future<SyncIdentity?> load() async {
    loads++;
    if (failures > 0) {
      failures--;
      return null;
    }
    return identity;
  }

  @override
  Future<void> save(SyncIdentity identity) async => this.identity = identity;

  @override
  Future<void> clear() async {
    identity = null;
    stored = false;
  }

  @override
  Future<bool> hasStored() async => stored;
}

void main() {
  late LibraryStore store;

  setUp(() => store = LibraryStore.open(':memory:'));
  tearDown(() => store.close());

  DevicesController make(IdentityKeeper keeper) => DevicesController(
    store: store,
    dbPath: ':memory:',
    keeper: keeper,
    deviceName: 'PC (Windows)',
    onLibraryChanged: (_) {},
  );

  test(
    'an identity that never opens leaves recording on and says so',
    () async {
      store.changes.start(DeviceIdentity('dev-1'));
      expect(store.changes.recording, isTrue);
      final keeper = _Stubborn(99);
      final devices = make(keeper);
      expect(devices.loaded, isFalse);
      await devices.start();
      expect(devices.loaded, isTrue);
      expect(keeper.loads, DevicesController.openTries);
      expect(devices.unreadable, isTrue);
      expect(devices.on, isFalse);
      expect(store.changes.recording, isTrue);
      await expectLater(devices.turnOn('pass'), throwsStateError);

      // Stop forgets it: recording ends and the file goes.
      await devices.stopSyncing();
      expect(devices.unreadable, isFalse);
      expect(store.changes.recording, isFalse);
      expect(keeper.stored, isFalse);
      devices.dispose();
    },
  );

  test('no identity at all: recording stops, sync is off', () async {
    store.changes.start(DeviceIdentity('dev-1'));
    final keeper = _Stubborn(0)..stored = false;
    final devices = make(keeper);
    await devices.start();
    expect(keeper.loads, 1);
    expect(devices.unreadable, isFalse);
    expect(store.changes.recording, isFalse);
    devices.dispose();
  });

  test('Turn on waits until the identity was read', () async {
    final devices = make(MemoryIdentity());
    await expectLater(devices.turnOn('pass'), throwsStateError);
    devices.dispose();
  });
}
