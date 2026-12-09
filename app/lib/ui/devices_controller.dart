/// "Your devices" on the UI side (plan 15 E1e): keeps the identity, runs
/// sync rounds in the background at the right moments, saves what a round
/// returns, reloads the library after a merge, sends this device's now
/// playing, and runs the flows the screens start (Turn on, Add a device,
/// join, recovery, remove, new code, stop).
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:sodium/sodium.dart';

import '../devices/sync_api.dart';
import '../devices/sync_engine.dart';
import '../devices/sync_flows.dart';
import '../devices/sync_identity.dart';
import '../devices/sync_runner.dart';
import '../devices/sync_seal.dart';
import '../library/library_store.dart';
import '../library/track.dart';

/// The name of [track]'s song on every device (docs/SYNC-PROTOCOL.md
/// section 3): `vk:<owner_id>_<audio_id>`; null for a song that has none
/// (the speed gate's made-up songs).
String? songKeyOfTrack(Track track) {
  final key = track.sourceKey;
  if (track.source != TrackSource.vk || key == null || key.isEmpty) {
    return null;
  }
  return 'vk:$key';
}

/// What the player plays, as the other devices see it: [current] and up to
/// [NowPlaying.maxQueue] songs of [list] from a little before [index] (the
/// list song the list goes on from; -1 for none). The message's `index` is
/// that song's place in `queue`, -1 when it is not there. Null when
/// [current] has no song key.
NowPlaying? nowPlayingOf({
  required Track current,
  required List<Track> list,
  required int index,
  required Duration position,
  required bool playing,
  required int atMs,
}) {
  final song = songKeyOfTrack(current);
  if (song == null) return null;
  const before = 50;
  final start = index < 0
      ? 0
      : math.max(
          0,
          math.min(index - before, list.length - NowPlaying.maxQueue),
        );
  final queue = <String>[];
  var queueIndex = -1;
  for (
    var i = start;
    i < list.length && queue.length < NowPlaying.maxQueue;
    i++
  ) {
    final key = songKeyOfTrack(list[i]);
    if (key == null) continue;
    if (i == index) queueIndex = queue.length;
    queue.add(key);
  }
  return NowPlaying(
    song: song,
    positionMs: position.inMilliseconds,
    playing: playing,
    queue: queue,
    index: queueIndex,
    atMs: atMs,
  );
}

/// One row of the Devices list.
class DeviceRow {
  const DeviceRow({
    required this.device,
    required this.name,
    required this.isThis,
    this.lastSeenMs,
  });

  final String device;

  /// The name the device gave itself ("Redmi Note 14 Pro"); "Device" until
  /// its name arrived.
  final String name;
  final bool isThis;

  /// When its newest change here was made; null when none arrived yet.
  final int? lastSeenMs;
}

class DevicesController extends ChangeNotifier {
  DevicesController({
    required this.store,
    required this.dbPath,
    required this.keeper,
    required this.deviceName,
    required this.onLibraryChanged,
    this.server = defaultSyncServer,
    this.mayWriteSnapshot,
    this.log,
  });

  /// The UI's own library connection (the rounds use their own).
  final LibraryStore store;
  final String dbPath;
  final IdentityKeeper keeper;

  /// This device's name for the others ("PC (Windows)", the phone model).
  final String deviceName;

  /// Called after a round, a join or a recovery brought changes in, with
  /// what the items it applied touched (the app reloads only that).
  final void Function(ReceivedChanges changes) onLibraryChanged;

  /// The server new groups are made on.
  final String server;

  /// Whether a round may write a snapshot now (a phone on mobile data
  /// waits for Wi-Fi unless a cap was hit); null: always.
  final bool Function()? mayWriteSnapshot;

  /// One line per round for perf.log: states and counts only.
  final void Function(String line)? log;

  /// The library song a song key names here, for Continue; null when this
  /// library has no playable copy.
  Track? Function(String songKey)? trackOf;

  /// How often rounds run while the app is open, and how long after a
  /// local change (docs/SYNC-PROTOCOL.md section 4).
  static const every = Duration(seconds: 60);
  static const afterChange = Duration(seconds: 5);

  /// At most one now-playing message this often while a song plays.
  static const nowEvery = Duration(seconds: 15);

  SyncIdentity? _identity;
  Sodium? _sodium;
  Timer? _periodic;
  Timer? _soon;
  Future<RoundReport?>? _running;
  bool _again = false;

  /// The library was restored from a backup older than what this device
  /// sent: it cannot go on as the same device (protocol section 1).
  bool rolledBack = false;

  /// Whether sync is on here.
  bool get on => _identity != null;

  /// Whether [start] read the identity (or found none): until then
  /// Settings offers nothing, so no Turn on replaces a kept identity.
  bool get loaded => _loaded;
  bool _loaded = false;

  /// An identity is kept but could not be opened in this run (DPAPI or
  /// the Keystore refused, the file was locked): recording is left as it
  /// was, and Settings says so.
  bool unreadable = false;

  /// How often [start] tries to open a kept identity before giving up.
  static const openTries = 3;

  SyncIdentity? get identity => _identity;

  /// The last round's outcome; null before the first one.
  RoundReport? get last => _last;
  RoundReport? _last;

  /// Whether a round runs now.
  bool get busy => _running != null;

  /// What the other devices play: the newest message of each seen so far.
  List<({String device, NowPlaying now})> get othersPlaying => [
    for (final MapEntry(key: device, value: seen) in _othersNow.entries)
      if (_identity?.current?.current(device) != null)
        (device: device, now: seen.now),
  ];

  final _othersNow = <String, ({int number, NowPlaying now})>{};

  void _takeNow(RoundReport report) {
    for (final message in report.now) {
      final seen = _othersNow[message.device];
      // An older signed message handed back again is not shown.
      if (seen != null && seen.number >= message.number) continue;
      _othersNow[message.device] = (number: message.number, now: message.now);
    }
  }

  bool _disposed = false;

  /// Notifies unless disposed: a round still running at dispose ends later.
  void _notify() {
    _rows = null;
    if (!_disposed) notifyListeners();
  }

  /// [devices] as last read: reading the last-seen times scans the change
  /// log, too slow for every rebuild of Settings.
  List<DeviceRow>? _rows;

  Future<Sodium> _sodiumNow() async => _sodium ??= await SodiumInit.init();

  SyncApi _api(SyncIdentity identity) => SyncApi(
    identity.server,
    auth: SyncAuth(
      group: identity.group,
      device: identity.device,
      token: DeviceToken(identity.token),
    ),
  );

  /// Reads the identity and, when sync is on, starts the rounds.
  Future<void> start() async {
    _identity = await keeper.load();
    // A kept identity that did not open may be a passing failure (a file
    // locked by a virus scanner, the Keystore busy): tried again shortly.
    for (var tries = 1; _identity == null && tries < openTries; tries++) {
      if (!await keeper.hasStored()) break;
      await Future<void>.delayed(const Duration(seconds: 1));
      _identity = await keeper.load();
    }
    store.changes.onRecorded = _changedHere;
    _loaded = true;
    final identity = _identity;
    if (identity == null) {
      if (await keeper.hasStored()) {
        // Recording stays as it was: stopping it would lose this run's
        // changes if the next start opens the identity again.
        unreadable = true;
      } else if (store.changes.recording) {
        // Recording without any identity (it was cleared): sync is off.
        store.changes.stop();
      }
      _notify();
      return;
    }
    final started = store.changes.start(
      DeviceIdentity(identity.device, committedSeq: identity.committedSeq),
    );
    if (started.rolledBack) {
      store.changes.stop();
      rolledBack = true;
      _notify();
      return;
    }
    _startRounds();
    _notify();
  }

  void _startRounds() {
    _periodic?.cancel();
    _periodic = Timer.periodic(every, (_) => unawaited(syncNow()));
    unawaited(syncNow());
  }

  void _changedHere() {
    if (_identity == null) return;
    _soon?.cancel();
    _soon = Timer(afterChange, () => unawaited(syncNow()));
  }

  /// Runs a round now ("Check now"); one already running is followed by
  /// one more. Returns its report, or null when sync is off.
  Future<RoundReport?> syncNow({bool forceSnapshot = false}) async {
    if (_disposed) return null;
    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }
    final future = _round(forceSnapshot);
    _running = future;
    _notify();
    try {
      return await future;
    } finally {
      _running = null;
      _notify();
      if (_again && !_disposed) {
        _again = false;
        unawaited(syncNow());
      }
    }
  }

  Future<RoundReport?> _round(bool forceSnapshot) async {
    final identity = _identity;
    if (identity == null) return null;
    final changes = _identityChanges;
    final owed = store.readSetting(snapshotOwedSetting) != null;
    final report = await syncRoundInBackground(
      dbPath: dbPath,
      identity: identity,
      mayWriteSnapshot: mayWriteSnapshot?.call() ?? true,
      forceSnapshot: forceSnapshot || owed,
    );
    if (owed && report.wroteSnapshot) {
      store.writeSetting(snapshotOwedSetting, null);
    }
    // Stopped meanwhile: nothing to keep.
    if (_identity == null) return report;
    if (changes == _identityChanges) {
      await _keep(report.identity);
    } else {
      // A flow (an added device, a new code, a removal) saved a newer
      // identity while this round ran: the next round starts from it.
      _again = true;
    }
    _last = report;
    _takeNow(report);
    log?.call(
      'devices round: ${report.state.name}, sent ${report.sent}, '
      'received ${report.received}, held ${report.held}'
      '${report.wroteSnapshot ? ', wrote snapshot' : ''}'
      '${report.appliedSnapshot ? ', applied snapshot' : ''}',
    );
    if (report.state == SyncState.removed ||
        report.state == SyncState.noGroup) {
      _periodic?.cancel();
    }
    if (report.libraryChanged && !_disposed) onLibraryChanged(report.changes);
    return report;
  }

  Future<void> _keep(SyncIdentity identity, {bool fromFlow = false}) async {
    if (_identity != null && identity.toJson() == _identity!.toJson()) return;
    _identity = identity;
    if (fromFlow) _identityChanges++;
    await keeper.save(identity);
  }

  /// Counts identities the flows saved, so a round that ran meanwhile does
  /// not put back the one it started from.
  int _identityChanges = 0;

  /// Each device's name as it gave it ("Redmi Note 14 Pro (Android)"). A
  /// device added here goes by the name it gave in pairing until its own
  /// name change arrives a round later.
  Map<String, String> deviceNames() => {
    ..._pairedNames,
    ...store.deviceNames(),
  };

  /// Names of devices added in this run, from their pairing hello.
  final _pairedNames = <String, String>{};

  /// When each device's newest change here was made.
  Map<String, int> deviceLastSeen() => store.deviceLastSeen();

  /// The devices of the group, this one first.
  List<DeviceRow> devices() => _rows ??= _readRows();

  List<DeviceRow> _readRows() {
    final identity = _identity;
    if (identity == null) return const [];
    final names = deviceNames();
    final seen = deviceLastSeen();
    final rows = [
      for (final entry in identity.current!.devices)
        DeviceRow(
          device: entry.device,
          name: names[entry.device] ?? 'Device',
          isThis: entry.device == identity.device,
          lastSeenMs: seen[entry.device],
        ),
    ];
    rows.sort((a, b) => a.isThis == b.isThis ? 0 : (a.isThis ? -1 : 1));
    return rows;
  }

  // ------------------------------------------------------------ the flows

  /// What Turn on creates, kept until it worked, so a retry after a lost
  /// answer sends the same group instead of making another.
  TurnOnPlan? _plan;

  /// Turn on with the server pass; returns the recovery code to show once.
  /// Throws [TurnOnFailed]; trying again reuses the same plan.
  Future<String> turnOn(String pass) async {
    if (_identity != null || unreadable || !_loaded) {
      throw StateError('sync is on, or its identity is not read yet');
    }
    final plan = _plan ??= TurnOnPlan.make(await _sodiumNow(), server: server);
    final on = await turnOnInBackground(
      dbPath: dbPath,
      plan: plan,
      pass: pass,
      deviceName: deviceName,
    );
    _plan = null;
    await keeper.save(on.identity);
    _identity = on.identity;
    rolledBack = false;
    _startRounds();
    _notify();
    return on.recoveryCode;
  }

  /// Opens a pairing mailbox and its QR (Add a device). Wait for the other
  /// device with [finishPairing].
  Future<ShowingPairing> addDevice() async =>
      ShowingPairing.open(await _sodiumNow(), _api(_identity!), _identity!);

  /// Waits for the scanning device and lets it in; returns its name, or
  /// null when cancelled, refused or the code expired. [confirm] asks the
  /// user first (the code was copied as text, plan 15 E2).
  Future<String?> finishPairing(
    ShowingPairing showing, {
    Future<bool> Function(String name, String number)? confirm,
  }) async {
    final done = await showing.waitAndWelcome(_identity!, confirm: confirm);
    if (done == null) return null;
    _pairedNames[done.device] = done.name;
    await _keep(done.identity, fromFlow: true);
    _notify();
    return done.name;
  }

  /// Joins by a scanned QR or a pasted code, then starts recording and
  /// fetches the library. [onNumber] gets the check number the other
  /// device asks its user to compare when the code was copied (plan 15
  /// E2). [onJoined] runs once the group let this device in, before the
  /// library comes. Throws [FlowFailed].
  Future<void> joinByQr(
    String qrText, {
    void Function(String number)? onNumber,
    VoidCallback? onJoined,
  }) async {
    final identity = await joinByCode(
      sodium: await _sodiumNow(),
      qrText: qrText,
      deviceName: deviceName,
      wait: pairConfirmJoinWait,
      onNumber: onNumber,
    );
    onJoined?.call();
    await _joined(identity);
  }

  /// Finds the group of a typed recovery code. Throws [RecoveryCodeError]
  /// or [FlowFailed].
  Future<RecoveryFound> findRecovery(String typed) async => findByRecoveryCode(
    sodium: await _sodiumNow(),
    server: server,
    typed: typed,
  );

  /// Joins the group [found] opened as a new device and fetches the
  /// library; the old devices are then removed with [removeDevices] (the
  /// "Your old devices" screen, every one ticked by default).
  Future<void> recover(RecoveryFound found, String typed) async {
    final identity = await joinByRecovery(
      sodium: await _sodiumNow(),
      found: found,
      typed: typed,
    );
    await _joined(identity);
  }

  Future<void> _joined(SyncIdentity joined) async {
    await keeper.save(joined);
    if (store.changes.recording) store.changes.stop();
    final committed = await startRecordingInBackground(
      dbPath: dbPath,
      identity: joined,
      deviceName: deviceName,
    );
    final identity = joined.copyWith(committedSeq: committed);
    await keeper.save(identity);
    _identity = identity;
    rolledBack = false;
    _notify();
    _periodic?.cancel();
    _periodic = Timer.periodic(every, (_) => unawaited(syncNow()));
    await syncNow();
  }

  /// Removes [devices] (Your devices > Remove, or the old devices after a
  /// recovery): first a round, so each removed device's `last` is what this
  /// device holds of it, then the next list, then a snapshot.
  Future<void> removeDevices(Set<String> devices) async {
    if (devices.isEmpty) return;
    final round = await syncNow();
    // Each removed device's `last` is what this device holds of it: after
    // a round that stopped part way (offline, an update needed) it would
    // be too low, and the server would delete batches nobody holds.
    if (round == null ||
        (round.state != SyncState.upToDate &&
            round.state != SyncState.behind)) {
      throw FlowFailed(
        FlowProblem.noServer,
        'round ${round?.state.name ?? 'none'} before removing',
      );
    }
    final held = store.changes.summary();
    final identity = _identity!;
    final api = _api(identity);
    try {
      await _keep(
        await removeDevicesFromList(await _sodiumNow(), api, identity, {
          for (final device in devices) device: held[device] ?? 0,
        }),
        fromFlow: true,
      );
    } finally {
      api.close();
    }
    _notify();
    // Lagging devices get the removed ones' changes from this snapshot, and
    // the old one may be signed by a device no longer listed (only current
    // devices' snapshots open): until one is written, every round tries.
    store.writeSetting(snapshotOwedSetting, '1');
    await syncNow();
  }

  /// Set while a snapshot is owed after a removal.
  static const snapshotOwedSetting = 'sync.snapshotOwed';

  /// A new recovery code (Recovery code > New code...); the old one stops
  /// working. Returns the code to show once.
  Future<String> newCode() async {
    final api = _api(_identity!);
    try {
      final renewed = await newRecoveryCode(
        await _sodiumNow(),
        api,
        _identity!,
      );
      await _keep(renewed.identity, fromFlow: true);
      return renewed.code;
    } finally {
      api.close();
    }
  }

  /// Stop syncing this device: uploads what it has, leaves the group when
  /// the server can be reached, then stops recording and forgets the
  /// identity. The library keeps everything.
  Future<void> stopSyncing() async {
    final identity = _identity;
    if (identity == null) {
      if (unreadable) {
        // The identity cannot be opened: forget it here. The group goes on;
        // another device can remove this one.
        store.changes.stop();
        store.writeSetting(snapshotOwedSetting, null);
        await keeper.clear();
        unreadable = false;
        _notify();
      }
      return;
    }
    _periodic?.cancel();
    _soon?.cancel();
    await syncNow();
    final api = _api(_identity ?? identity);
    try {
      await leaveGroup(
        await _sodiumNow(),
        api,
        _identity ?? identity,
        // After a rollback recording stopped and starts from 0 here; what
        // the server holds of this device is at least what it committed,
        // and `last` below it would delete those batches.
        ownSeq: math.max(
          store.changes.ownSeq,
          (_identity ?? identity).committedSeq,
        ),
      );
    } on Object {
      // Offline or refused: another device can remove this one later.
    } finally {
      api.close();
    }
    store.changes.stop();
    store.writeSetting(snapshotOwedSetting, null);
    await keeper.clear();
    _identity = null;
    _last = null;
    rolledBack = false;
    _notify();
  }

  // ---------------------------------------------------------- now playing

  int _nowNumber = 0;
  int _nowSentMs = 0;
  Timer? _nowLater;
  NowPlaying? _nowPending;

  /// Sends what this device plays: at once when [now] differs in song or
  /// playing state, or after a seek ([force]); otherwise at most every
  /// [nowEvery].
  void playing(NowPlaying now, {bool force = false}) {
    if (_identity == null) return;
    final previous = _nowPending;
    _nowPending = now;
    final changed =
        previous == null ||
        previous.song != now.song ||
        previous.playing != now.playing;
    final wait = _nowSentMs + nowEvery.inMilliseconds - now.atMs;
    _nowLater?.cancel();
    if (force || changed || wait <= 0) {
      unawaited(_sendNow());
    } else {
      _nowLater = Timer(Duration(milliseconds: wait), () => _sendNow());
    }
  }

  /// [playing] for the app's player (see [nowPlayingOf]); nothing when
  /// sync is off or nothing plays.
  void playerChanged({
    required Track? current,
    required List<Track> list,
    required int index,
    required Duration position,
    required bool isPlaying,
    bool force = false,
  }) {
    if (_identity == null || current == null) return;
    final now = nowPlayingOf(
      current: current,
      list: list,
      index: index,
      position: position,
      playing: isPlaying,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (now != null) playing(now, force: force);
  }

  Future<void> _sendNow() async {
    final identity = _identity;
    final now = _nowPending;
    if (identity == null || now == null) return;
    _nowSentMs = now.atMs;
    _nowNumber = now.atMs > _nowNumber ? now.atMs : _nowNumber + 1;
    final sodium = await _sodiumNow();
    final keys = SyncKeys.fromGroupKey(sodium, identity.groupKey);
    final signer = SyncSigner.fromSeed(sodium, identity.seed);
    final api = _api(identity);
    try {
      await api.putNow(
        SyncSeal(sodium, keys, group: identity.group).sealNow(
          now,
          device: identity.device,
          number: _nowNumber,
          signer: signer,
        ),
      );
    } on SyncApiError catch (error) {
      // The slot holds a higher number (a clock that went back): go past it.
      if (error.extra['number'] case final int number) _nowNumber = number;
    } on SyncUnreachable {
      // The next change sends it again.
    } finally {
      api.close();
      signer.dispose();
      keys.dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _periodic?.cancel();
    _soon?.cancel();
    _nowLater?.cancel();
    if (store.changes.onRecorded == _changedHere) {
      store.changes.onRecorded = null;
    }
    super.dispose();
  }
}
