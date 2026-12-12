/// The sync engine of "Your devices" (plan 15 E1c; docs/SYNC-PROTOCOL.md
/// sections 4 and 5): Turn on, and one sync round against the server.
///
/// It works on a library connection and a [SyncApi] it is given and never
/// saves the identity itself: a round returns the identity as it should be
/// kept, and the caller saves it on the main isolate (Android's Keystore
/// answers only there). Rounds run in a background isolate with their own
/// connection (sync_runner.dart), like the VK sync.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium.dart';

import '../library/library_store.dart';
import 'device_list.dart';
import 'recovery_code.dart';
import 'sync_api.dart';
import 'sync_change.dart';
import 'sync_identity.dart';
import 'sync_ids.dart';
import 'sync_seal.dart';
import 'sync_snapshot.dart';

/// How a round ended, for the status line on Your devices.
enum SyncState {
  /// Every own change is on the server and nothing more was there.
  upToDate,

  /// The server could not be reached, or was busy: tried again later.
  offline,

  /// The server does not know the group: it was restored from a backup
  /// older than the group (open point 12). "Turn on again".
  noGroup,

  /// The server refuses this device: another device removed it.
  removed,

  /// The server says it holds more of this device's changes than this
  /// device ever made (open point 11): uploading stops, nothing is
  /// believed.
  serverAhead,

  /// The round went through, but some of this device's changes are not on
  /// the server yet (another device holds the snapshot slot while the caps
  /// are full, or the server kept refusing a batch): tried again later.
  behind,

  /// The server or another device speaks a newer protocol: "Update the
  /// app".
  updateApp,

  /// Something else went wrong; [RoundReport.detail] says what.
  failed,
}

/// What a round's received items touched, so the app reloads only that
/// (plan 15 E1h): their kinds, and the rows whose plays changed (null when
/// there are more than [playRowsKept]: then every play number is read).
typedef ReceivedChanges = ({Set<ChangeKind> kinds, Set<int>? playRows});

/// The most rows a round names in [ReceivedChanges.playRows].
const playRowsKept = 200;

/// What one round did.
class RoundReport {
  const RoundReport({
    required this.state,
    required this.identity,
    required this.checkedMs,
    this.detail,
    this.sent = 0,
    this.received = 0,
    this.wroteSnapshot = false,
    this.appliedSnapshot = false,
    this.held = 0,
    this.now = const [],
    this.kinds = const {},
    this.playRows = const {},
  });

  final SyncState state;

  /// The identity to keep: new device lists and the committed sequence
  /// number. The caller saves it when it differs from what it holds.
  final SyncIdentity identity;

  /// When the round ended (this device's clock).
  final int checkedMs;

  /// For logs and the error line; never holds keys, tokens or content.
  final String? detail;

  /// Own changes uploaded, and changes of other devices newly stored.
  final int sent;
  final int received;

  final bool wroteSnapshot;
  final bool appliedSnapshot;

  /// Changes this build keeps but cannot read ("Update the app to receive
  /// N changes").
  final int held;

  /// What the other devices are playing, with each message's number (the
  /// caller keeps the highest seen per device: a server could hand back an
  /// older signed message).
  final List<({String device, int number, NowPlaying now})> now;

  /// The kinds of the received items this build applied, so the app
  /// reloads only what they touch (plan 15 E1h).
  final Set<ChangeKind> kinds;

  /// The rows whose plays changed; null for more than [playRowsKept].
  final Set<int>? playRows;

  ReceivedChanges get changes => (kinds: kinds, playRows: playRows);

  /// The library changed, so the app reloads what it shows.
  bool get libraryChanged => received > 0;

  RoundReport withIdentity(SyncIdentity kept) => RoundReport(
    state: state,
    identity: kept,
    checkedMs: checkedMs,
    detail: detail,
    sent: sent,
    received: received,
    wroteSnapshot: wroteSnapshot,
    appliedSnapshot: appliedSnapshot,
    held: held,
    now: now,
    kinds: kinds,
    playRows: playRows,
  );
}

/// Turn on could not make the group.
enum TurnOnProblem {
  /// The server pass was wrong (403 `pass`).
  wrongPass,

  /// The server holds as many groups as it takes (403 `full`), or makes
  /// none (403 `closed`).
  serverFull,

  /// The server could not be reached.
  noServer,

  /// Any other refusal.
  other,
}

class TurnOnFailed implements Exception {
  const TurnOnFailed(this.problem, this.detail);

  final TurnOnProblem problem;
  final String detail;

  @override
  String toString() => 'TurnOnFailed(${problem.name}: $detail)';
}

/// What Turn on made: the identity to keep and the recovery code to show
/// once.
class TurnedOn {
  const TurnedOn(this.identity, this.recoveryCode, this.recorded);

  final SyncIdentity identity;

  /// "K7QM-2XRP-9VDA-4HTW-LN3E-8CJF": shown once, never stored.
  final String recoveryCode;

  /// How many changes the Turn-on step recorded from existing rows.
  final int recorded;
}

/// What Turn on will create: the device's keys, the group key, the epoch 1
/// list and the recovery code, made once per Turn-on dialog. A retry sends
/// the very same list, which the server takes again, so an answer lost on
/// the way never makes a second group (the server holds 3 at most).
class TurnOnPlan {
  const TurnOnPlan(this.identity, this.recoveryCode);

  /// Makes a fresh plan for [server].
  factory TurnOnPlan.make(Sodium sodium, {required String server}) {
    final group = uuidV7();
    final device = uuidV7();
    final seed = sodium.randombytes.buf(32);
    final token = DeviceToken.random(sodium);
    final groupKey = sodium.randombytes.buf(32);
    final code = RecoveryCode.random(sodium);
    final recovery = RecoveryKeys.of(sodium, code);
    final signer = SyncSigner.fromSeed(sodium, seed);
    try {
      final first = SignedDeviceList.sign(
        DeviceList.first(
          group: group,
          device: ListedDevice(
            device: device,
            sign: signer.publicKey,
            token: fromB64url(token.hash),
          ),
          recovery: recovery.seal(group: group, groupKey: groupKey),
        ),
        signer,
      );
      return TurnOnPlan(
        SyncIdentity(
          server: server,
          group: group,
          device: device,
          seed: seed,
          token: token.bytes,
          groupKey: groupKey,
          lists: [first],
        ),
        code.text,
      );
    } finally {
      signer.dispose();
      recovery.dispose();
    }
  }

  /// The identity to keep once the group exists (its only list: epoch 1).
  final SyncIdentity identity;

  /// Shown once after Turn on, never stored.
  final String recoveryCode;
}

/// Turns sync on for the first device (section 7, "Creating a group"):
/// creates the group of [plan] (a fresh one when null) on the server with
/// [pass], then starts recording and turns the library's existing rows into
/// changes (7.5 s on 110,000 plays: run it off the UI isolate). Throws
/// [TurnOnFailed]; retry with the same plan.
Future<TurnedOn> turnOn({
  required LibraryStore store,
  required Sodium sodium,
  required SyncApi api,
  required String server,
  required String pass,
  required String deviceName,
  TurnOnPlan? plan,
}) async {
  final made = plan ?? TurnOnPlan.make(sodium, server: server);
  try {
    await api.createGroup(pass, made.identity.lists.single);
  } on SyncUnreachable catch (error) {
    throw TurnOnFailed(TurnOnProblem.noServer, error.reason);
  } on SyncApiError catch (error) {
    throw TurnOnFailed(switch (error.code) {
      'pass' => TurnOnProblem.wrongPass,
      'full' || 'closed' => TurnOnProblem.serverFull,
      _ => TurnOnProblem.other,
    }, '${error.status} ${error.code}');
  }
  final int recorded;
  try {
    recorded = startRecording(
      store,
      made.identity,
      deviceName: deviceName,
      existingRows: true,
    );
  } on Object catch (error) {
    // The group exists: the same plan picks it up again on a retry.
    throw TurnOnFailed(TurnOnProblem.other, 'recording: ${error.runtimeType}');
  }
  // What was recorded counts as committed at once, so a library restored
  // from an older backup before the first round is noticed too.
  return TurnedOn(
    made.identity.copyWith(committedSeq: store.changes.ownSeq),
    made.recoveryCode,
    recorded,
  );
}

/// Starts recording as [identity]'s device and names it; with
/// [existingRows], turns the rows made before sync into changes. Returns
/// how many changes that recorded.
int startRecording(
  LibraryStore store,
  SyncIdentity identity, {
  required String deviceName,
  bool existingRows = false,
}) {
  final start = store.changes.start(
    DeviceIdentity(identity.device, committedSeq: identity.committedSeq),
  );
  if (start.rolledBack) {
    // A fresh identity has nothing committed, so this cannot happen here.
    throw StateError('a new identity cannot be rolled back');
  }
  store.changes.record(ChangeKind.device, identity.device, {
    'name': deviceName,
  });
  return existingRows
      ? store.recordExistingRows(viewsKey: savedViewsSetting)
      : 0;
}

/// One device's sync rounds.
class SyncEngine {
  SyncEngine({
    required this.store,
    required this.sodium,
    required SyncIdentity identity,
    required this.api,
    int Function()? wallMs,
  }) : _identity = identity,
       _wallMs = wallMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final LibraryStore store;
  final Sodium sodium;
  final SyncApi api;
  final int Function() _wallMs;

  SyncIdentity _identity;

  SyncIdentity get identity => _identity;

  String get _device => _identity.device;
  String get _group => _identity.group;

  /// Runs one round (section 4): fetch the summary and follow the device
  /// lists, upload own changes, download and apply the others' (through
  /// the snapshot when the server asks), acknowledge, write a snapshot when
  /// asked and [mayWriteSnapshot] (a phone on mobile data waits for Wi-Fi
  /// unless a cap was hit), read what the others play. [forceSnapshot]
  /// writes one anyway (after removing a device). Errors end the round
  /// with a state; they never throw.
  Future<RoundReport> round({
    bool mayWriteSnapshot = true,
    bool forceSnapshot = false,
  }) async {
    var sent = 0;
    var received = 0;
    var wroteSnapshot = false;
    var appliedSnapshot = false;
    final keys = SyncKeys.fromGroupKey(sodium, _identity.groupKey);
    final signer = SyncSigner.fromSeed(sodium, _identity.seed);
    final seal = SyncSeal(sodium, keys, group: _group);
    store.clearAppliedKinds();
    RoundReport report(SyncState state, [String? detail]) {
      final own = store.changes.ownSeq;
      if (own > _identity.committedSeq) {
        _identity = _identity.copyWith(committedSeq: own);
      }
      return RoundReport(
        state: state,
        identity: _identity,
        checkedMs: _wallMs(),
        detail: detail,
        sent: sent,
        received: received,
        wroteSnapshot: wroteSnapshot,
        appliedSnapshot: appliedSnapshot,
        held: store.heldChanges(),
        kinds: store.appliedKinds,
        playRows: switch (store.appliedPlayRows) {
          final rows when rows.length <= playRowsKept => rows,
          _ => null,
        },
        now: state == SyncState.upToDate || state == SyncState.behind
            ? _now
            : const [],
      );
    }

    try {
      if (store.changes.device != _device) {
        return report(
          SyncState.failed,
          'the library records as another device than the identity',
        );
      }
      // A library below what this device saw committed was restored from
      // an older backup (protocol section 1): its numbers may already be
      // on the server with other bytes, so nothing goes up.
      if (store.changes.ownSeq < _identity.committedSeq) {
        return report(
          SyncState.failed,
          'rolled back: the library has ${store.changes.ownSeq} of '
          '${_identity.committedSeq} own changes',
        );
      }
      // An updated app first applies what an older build had to hold.
      received += store.reapplyAfterUpdate();

      var summary = await _summary();
      if (summary.protocol > syncProtocol) {
        return report(
          SyncState.updateApp,
          'server protocol ${summary.protocol}',
        );
      }
      store.changes.setClockOffset(api.clockOffsetMs ?? 0);
      var restored = await _followLists(summary);
      final list = _identity.current!;
      if (list.current(_device) == null) {
        return report(SyncState.removed, 'this device is in left');
      }
      // A server that lost batches of others it once gave this device was
      // restored from a backup: a snapshot from here brings them back.
      // Only devices of the list count, a removed one up to its `last`
      // (the server deletes its batches past it); ids from before a "Turn
      // on again" are in no list.
      final held = store.changes.summary();
      for (final MapEntry(key: device, value: seq) in held.entries) {
        if (device == _device) continue;
        final left = list.left.where((l) => l.device == device).firstOrNull;
        final counts = list.current(device) != null
            ? seq
            : left == null
            ? 0
            : (seq < left.last ? seq : left.last);
        if ((summary.have[device] ?? 0) < counts) restored = true;
      }

      // Upload own changes above what the server holds, unless the server
      // claims more of this device than it made (open point 11): then
      // nothing goes up, but the round still downloads.
      final ownOnServer = summary.have[_device] ?? 0;
      String? ahead = ownOnServer > store.changes.ownSeq
          ? 'server has $ownOnServer of this device, it made '
                '${store.changes.ownSeq}'
          : null;
      var capHit = false;
      if (ahead == null) {
        try {
          sent = await _upload(seal, signer, ownOnServer);
        } on _ServerAhead catch (error) {
          ahead = error.detail;
        } on SyncApiError catch (error) {
          if (error.status != 507) rethrow;
          capHit = true; // the uncovered batches are full: a snapshot first
        }
      }

      // Download what the others made.
      for (var tries = 0; ; tries++) {
        try {
          received += await _download(seal, ownOnServer);
          break;
        } on SyncApiError catch (error) {
          if (error.status != 410 || error.code != 'snapshot' || tries > 1) {
            rethrow;
          }
          try {
            received += await _applySnapshot(seal);
            appliedSnapshot = true;
          } on _ServerAhead catch (error) {
            ahead = error.detail;
            break;
          }
        }
      }
      await api.ack(store.changes.summary());
      // After an update: this device's fits again, with their text (plan
      // 18), now that what the others changed since is here. They go up in
      // the next round.
      if (ahead == null) store.sendFitsWithTextIfDue();

      if (ahead == null &&
          (((summary.writeSnapshot || restored) && mayWriteSnapshot) ||
              forceSnapshot ||
              capHit)) {
        wroteSnapshot = await _writeSnapshot(seal, signer);
        if (capHit && wroteSnapshot) {
          summary = await _summary();
          sent += await _upload(seal, signer, summary.have[_device] ?? 0);
        }
      }
      await _readNow(seal);
      if (ahead != null) return report(SyncState.serverAhead, ahead);
      // Only "up to date" when every own change is on the server.
      final onServer = (await api.summary()).have[_device] ?? 0;
      if (onServer < store.changes.ownSeq) {
        return report(
          SyncState.behind,
          '${store.changes.ownSeq - onServer} own changes wait to go up',
        );
      }
      return report(SyncState.upToDate);
    } on _ServerAhead catch (ahead) {
      return report(SyncState.serverAhead, ahead.detail);
    } on SyncUnreachable catch (error) {
      return report(SyncState.offline, error.reason);
    } on SyncApiError catch (error) {
      if (error.isNoGroup) return report(SyncState.noGroup, '$error');
      if (error.status == 401) return report(SyncState.removed, '$error');
      if (error.status == 429 || error.status >= 500) {
        return report(SyncState.offline, '$error');
      }
      return report(SyncState.failed, '$error');
    } on SealRefused catch (error) {
      if (error.reason == SealRefusal.newerProtocol) {
        return report(SyncState.updateApp, '$error');
      }
      return report(SyncState.failed, '$error');
    } on Object catch (error) {
      // A malformed answer, a busy database, a bug: the round ends, the
      // next one tries again. Only the type goes to the log, never content.
      return report(SyncState.failed, 'error ${error.runtimeType}');
    } finally {
      signer.dispose();
      keys.dispose();
    }
  }

  /// The summary; a 401 first re-sends this device's lists (a server
  /// restored from before this device joined takes them on their
  /// signatures), then asks once more.
  Future<ServerSummary> _summary() async {
    try {
      return await api.summary();
    } on SyncApiError catch (error) {
      if (error.status != 401) rethrow;
      await _resendLists(0);
      return api.summary();
    }
  }

  /// Follows the server's device lists past this device's newest, each
  /// checked as the next of the one before; re-sends this device's lists
  /// when the server holds an older one (restored). Returns whether the
  /// server was behind.
  Future<bool> _followLists(ServerSummary summary) async {
    final mine = _identity.current!;
    if (summary.epoch > mine.epoch) {
      final lists = [..._identity.lists];
      for (final next in await api.lists(mine.epoch)) {
        checkNext(sodium, lists.last.list, next);
        lists.add(next);
      }
      _identity = _identity.copyWith(lists: lists);
      return false;
    }
    if (summary.epoch < mine.epoch) {
      await _resendLists(summary.epoch);
      return true;
    }
    if (summary.recovery != mine.recovery.id) {
      throw SyncApiError(409, 'fork', 'the server holds another list');
    }
    return false;
  }

  Future<void> _resendLists(int after) async {
    final lists = [
      for (final signed in _identity.lists)
        if (signed.list.epoch > after) signed,
    ];
    if (lists.isEmpty) return;
    try {
      await api.putLists(_group, lists);
    } on SyncApiError catch (error) {
      // The server holds these already, or a list after them: the round
      // goes on and follows it.
      if (error.code != 'notNext') rethrow;
    }
  }

  /// Uploads this device's changes above [onServer] in batches. Returns
  /// how many went up.
  Future<int> _upload(SyncSeal seal, SyncSigner signer, int onServer) async {
    var from = onServer;
    var sent = 0;
    for (var restarts = 0; restarts < 3; restarts++) {
      final own = store.changes.changesOf(_device, after: from);
      if (own.isEmpty) return sent;
      final batches = splitIntoBatches(
        group: _group,
        device: _device,
        from: from + 1,
        changes: [for (final change in own) change.wire],
      );
      try {
        for (final batch in batches) {
          final have = await api.uploadBatch(seal.sealBatch(batch, signer));
          sent += batch.to - batch.from + 1;
          from = have;
        }
        return sent;
      } on SyncApiError catch (error) {
        final have = error.haveSeq;
        if (error.code != 'range' || have == null) rethrow;
        if (have > store.changes.ownSeq) {
          throw _ServerAhead('the server has up to $have of this device');
        }
        from = have; // another round of this device got there first
      }
    }
    return sent;
  }

  /// Downloads and applies the batches above this device's summary until
  /// the server says there are no more. A device never needs its own
  /// changes back, so for itself it names what the server says it holds
  /// ([ownOnServer]) when that is more: a server claiming too much of it
  /// (open point 11) then still hands out the others' batches. Returns how
  /// many changes were new.
  Future<int> _download(SyncSeal seal, int ownOnServer) async {
    var stored = 0;
    while (true) {
      final have = store.changes.summary();
      if ((have[_device] ?? 0) < ownOnServer) have[_device] = ownOnServer;
      final answer = await api.changes(have);
      final list = _identity.current!;
      for (final sealed in answer.batches) {
        final batch = seal.openBatch(sealed, list.batchSigner);
        if (batch.device == _device) continue; // never ours from the server
        stored += store.applyReceived(batch.changes.map(SyncChange.parse));
      }
      if (!answer.more || answer.batches.isEmpty) return stored;
    }
  }

  /// Fetches the committed snapshot, opens it (signed by a current
  /// device) and applies it. Returns how many changes were new.
  Future<int> _applySnapshot(SyncSeal seal) async {
    for (var tries = 0; ; tries++) {
      final listed = await api.snapshot();
      if (listed == null) {
        throw const SyncApiError(404, 'snapshot', 'asked for one, none there');
      }
      final List<Uint8List> chunks;
      try {
        chunks = [
          for (var i = 0; i < listed.chunks; i++)
            await api.snapshotChunk(listed.number, i),
        ];
      } on SyncApiError catch (error) {
        // Replaced while it was read: read the new one.
        if (error.code == 'gone' && tries < 2) continue;
        rethrow;
      }
      final list = _identity.current!;
      final snapshot = seal.openSnapshot(
        SealedSnapshot(listed.header, chunks, listed.signature),
        (device) => list.current(device)?.sign,
      );
      if (snapshot.covers[_device] case final own?
          when own > store.changes.ownSeq) {
        throw _ServerAhead('a snapshot covers $own of this device');
      }
      return store.applySnapshot(snapshot);
    }
  }

  /// Writes this device's full copy into the snapshot slot (section 5).
  /// Returns false when another device holds the slot.
  Future<bool> _writeSnapshot(SyncSeal seal, SyncSigner signer) async {
    final SnapshotUpload upload;
    try {
      upload = await api.openUpload();
    } on SyncApiError catch (error) {
      if (error.code == 'busy') return false;
      rethrow;
    }
    final snapshot = store.writeSnapshot(group: _group, number: upload.number);
    final plain = snapshot.encode();
    if (plain.length > snapshotMaxBytes) {
      throw SyncApiError(
        413,
        'size',
        'a snapshot of ${plain.length} bytes, at most $snapshotMaxBytes',
      );
    }
    final sealed = seal.sealSnapshot(snapshot, signer, plain: plain);
    // A resumed upload's chunks were sealed under another header: every
    // chunk goes again.
    for (final (i, chunk) in sealed.chunks.indexed) {
      for (var tries = 0; ; tries++) {
        try {
          await api.putChunk(upload.number, i, chunk);
          break;
        } on SyncUnreachable {
          if (tries >= 2) rethrow;
        }
      }
    }
    await api.commitUpload(upload.number, sealed.header, sealed.signature);
    return true;
  }

  List<({String device, int number, NowPlaying now})> _now = const [];

  /// Reads what the other current devices play; a message that does not
  /// open is left out.
  Future<void> _readNow(SyncSeal seal) async {
    final list = _identity.current!;
    final now = <({String device, int number, NowPlaying now})>[];
    for (final sealed in await api.now()) {
      final device = _deviceOf(sealed.header);
      if (device == null || device == _device) continue;
      try {
        final opened = seal.openNow(
          sealed,
          (id) => list.current(id)?.sign,
          slot: device,
        );
        now.add((device: device, number: opened.number, now: opened.now));
      } on SealRefused {
        continue;
      }
    }
    _now = now;
  }

  static String? _deviceOf(String header) {
    try {
      return switch (jsonDecode(header)) {
        {'device': final String device} => device,
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }
}

class _ServerAhead implements Exception {
  const _ServerAhead(this.detail);

  final String detail;
}
