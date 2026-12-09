// A Your devices controller for the screens' tests and shots: every state
// set by hand, no server, no rounds.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'package:ownsemble/devices/recovery_code.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/devices/sync_flows.dart';
import 'package:ownsemble/devices/sync_identity.dart';
import 'package:ownsemble/devices/sync_seal.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/ui/devices_controller.dart';

SyncIdentity fakeIdentity() => SyncIdentity(
  server: 'https://sync.example.org',
  group: 'group',
  device: 'this',
  seed: Uint8List(32),
  token: Uint8List(32),
  groupKey: Uint8List(32),
);

class FakeDevices extends DevicesController {
  FakeDevices(LibraryStore store)
    : super(
        store: store,
        dbPath: ':memory:',
        keeper: MemoryIdentity(),
        deviceName: 'PC (Windows)',
        onLibraryChanged: (_) {},
      );

  bool isOn = false;
  bool isBusy = false;
  RoundReport? report;
  List<DeviceRow> rows = const [];
  Map<String, String> names = const {};
  Map<String, int> seen = const {};
  List<({String device, NowPlaying now})> others = const [];

  /// What turnOn does: returns the code, or throws this.
  Object? turnOnError;
  String code = 'K7QM-2XRP-9VDA-4HTW-LN3E-8CJF';
  Object? recoveryError;
  int turnOnCalls = 0;
  Set<String>? removed;
  bool stopped = false;

  /// What joinByQr does (plan 15 E2): gives [joinNumber], waits for
  /// [joinWelcome] when set, throws [joinError] or says joined, then waits
  /// for [joinLibrary] when set.
  String joinNumber = '4821';
  Completer<void>? joinWelcome;
  Object? joinError;
  Completer<void>? joinLibrary;
  final joinedCodes = <String>[];

  void set({
    SyncState? state,
    bool? on,
    bool? busy,
    int held = 0,
    int received = 0,
    int checkedMs = 0,
  }) {
    if (on != null) isOn = on;
    if (busy != null) isBusy = busy;
    if (state != null) {
      report = RoundReport(
        state: state,
        identity: fakeIdentity(),
        checkedMs: checkedMs,
        held: held,
        received: received,
      );
    }
    notifyListeners();
  }

  @override
  bool get on => isOn;

  @override
  bool get loaded => true;

  @override
  bool get busy => isBusy;

  @override
  RoundReport? get last => report;

  @override
  List<DeviceRow> devices() => rows;

  @override
  Map<String, String> deviceNames() => names;

  @override
  Map<String, int> deviceLastSeen() => seen;

  @override
  List<({String device, NowPlaying now})> get othersPlaying => others;

  @override
  Future<void> start() async {}

  @override
  Future<RoundReport?> syncNow({bool forceSnapshot = false}) async => report;

  @override
  Future<String> turnOn(String pass) async {
    turnOnCalls++;
    if (turnOnError case final error?) throw error;
    isOn = true;
    notifyListeners();
    return code;
  }

  @override
  Future<RecoveryFound> findRecovery(String typed) async {
    if (recoveryError case final error?) throw error;
    RecoveryCode.read(typed);
    return RecoveryFound('s', 'g', Uint8List(32), const []);
  }

  @override
  Future<void> joinByQr(
    String qrText, {
    void Function(String number)? onNumber,
    VoidCallback? onJoined,
  }) async {
    joinedCodes.add(qrText);
    onNumber?.call(joinNumber);
    if (joinWelcome case final welcome?) await welcome.future;
    if (joinError case final error?) throw error;
    onJoined?.call();
    if (joinLibrary case final library?) await library.future;
    isOn = true;
    notifyListeners();
  }

  @override
  Future<void> removeDevices(Set<String> devices) async {
    removed = devices;
  }

  @override
  Future<void> stopSyncing() async {
    stopped = true;
    isOn = false;
    notifyListeners();
  }

  @override
  void playing(NowPlaying now, {bool force = false}) {}
}
