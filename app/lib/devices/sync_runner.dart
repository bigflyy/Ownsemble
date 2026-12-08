/// Runs sync work in a background isolate with its own library connection
/// (plan 15 E1c), like the VK sync (background_sync.dart): network waits,
/// sealing a snapshot and the Turn-on step (7.5 s on 110,000 plays) never
/// block the UI. Only plain data crosses: the identity goes in, a report
/// with the identity to keep comes back, and the caller saves it.
///
/// libsodium's byte lists live in its guarded native memory, freed when
/// the isolate that made them ends, and Isolate.run hands its result over
/// without copying: read after that, they crash the whole app with no
/// message. So the identity crosses as its text, both ways, and comes back
/// as plain Dart bytes.
library;

import 'dart:isolate';

import 'package:sodium/sodium.dart';

import '../library/library_store.dart';
import 'sync_api.dart';
import 'sync_engine.dart';
import 'sync_identity.dart';
import 'sync_seal.dart';

/// One sync round of [identity]'s device on the library at [dbPath].
Future<RoundReport> syncRoundInBackground({
  required String dbPath,
  required SyncIdentity identity,
  bool mayWriteSnapshot = true,
  bool forceSnapshot = false,
}) => _roundOff(dbPath, identity.toJson(), mayWriteSnapshot, forceSnapshot);

Future<RoundReport> _roundOff(
  String dbPath,
  String identityText,
  bool mayWriteSnapshot,
  bool forceSnapshot,
) => Isolate.run(() async {
  final report = await _round(
    dbPath,
    SyncIdentity.parse(identityText),
    mayWriteSnapshot,
    forceSnapshot,
  );
  return report.withIdentity(SyncIdentity.parse(report.identity.toJson()));
});

Future<RoundReport> _round(
  String dbPath,
  SyncIdentity identity,
  bool mayWriteSnapshot,
  bool forceSnapshot,
) async {
  final sodium = await SodiumInit.init();
  final store = LibraryStore.open(dbPath);
  final api = SyncApi(
    identity.server,
    auth: SyncAuth(
      group: identity.group,
      device: identity.device,
      token: DeviceToken(identity.token),
    ),
  );
  try {
    return await SyncEngine(
      store: store,
      sodium: sodium,
      identity: identity,
      api: api,
    ).round(mayWriteSnapshot: mayWriteSnapshot, forceSnapshot: forceSnapshot);
  } finally {
    api.close();
    store.close();
  }
}

/// Turn on for the library at [dbPath] with [plan] (see [turnOn]). Throws
/// [TurnOnFailed]; retry with the same plan.
Future<TurnedOn> turnOnInBackground({
  required String dbPath,
  required TurnOnPlan plan,
  required String pass,
  required String deviceName,
}) => _turnOnOff(
  dbPath,
  plan.identity.toJson(),
  plan.recoveryCode,
  pass,
  deviceName,
);

Future<TurnedOn> _turnOnOff(
  String dbPath,
  String identityText,
  String recoveryCode,
  String pass,
  String deviceName,
) => Isolate.run(() async {
  final sodium = await SodiumInit.init();
  final store = LibraryStore.open(dbPath);
  final identity = SyncIdentity.parse(identityText);
  final api = SyncApi(identity.server);
  try {
    final on = await turnOn(
      store: store,
      sodium: sodium,
      api: api,
      server: identity.server,
      pass: pass,
      deviceName: deviceName,
      plan: TurnOnPlan(identity, recoveryCode),
    );
    return TurnedOn(
      SyncIdentity.parse(on.identity.toJson()),
      on.recoveryCode,
      on.recorded,
    );
  } finally {
    api.close();
    store.close();
  }
});

/// Starts recording on a device that just joined (by QR or recovery code)
/// and turns its own rows from before into changes, off the UI isolate.
/// Returns its own last sequence number afterwards, to keep as committed.
Future<int> startRecordingInBackground({
  required String dbPath,
  required SyncIdentity identity,
  required String deviceName,
}) => _startOff(dbPath, identity.toJson(), deviceName);

Future<int> _startOff(String dbPath, String identityText, String deviceName) =>
    Isolate.run(() {
      final store = LibraryStore.open(dbPath);
      try {
        startRecording(
          store,
          SyncIdentity.parse(identityText),
          deviceName: deviceName,
          existingRows: true,
        );
        return store.changes.ownSeq;
      } finally {
        store.close();
      }
    });
