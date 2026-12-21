import 'package:sqlite3/sqlite3.dart';

import 'hybrid_clock.dart';
import 'sync_change.dart';
import 'sync_ids.dart';

/// What the device's identity file says (docs/SYNC-PROTOCOL.md section 1):
/// its id and the highest sequence number it saw committed. The file lives
/// outside the library (DPAPI, the keystore, libsecret) and is updated after
/// each commit, so it may lag behind the library, never lead.
class DeviceIdentity {
  const DeviceIdentity(this.device, {this.committedSeq = 0});

  final String device;
  final int committedSeq;
}

/// How [ChangeLog.start] began recording.
class RecordingStart {
  const RecordingStart(this.device, {this.previousDevice});

  /// The id the library records under from now on.
  final String device;

  /// Set when the library was rolled back (an older backup restored): the
  /// identity's id, which this install no longer uses. The caller saves
  /// [device] in the identity file and puts a next device list that adds it
  /// and moves this one to `left`.
  final String? previousDevice;

  bool get rolledBack => previousDevice != null;
}

/// The change log of "Your devices" in the library database (plan 15, B1;
/// schema 29): numbers and stamps each change a write path records, keeps
/// changes received from other devices, and sums up what is held.
///
/// Every call runs on the caller's connection, inside the caller's
/// transaction when there is one, so a change is committed with the edit it
/// records or not at all.
class ChangeLog {
  ChangeLog(this._db);

  final Database _db;

  /// The device's own clock, Unix milliseconds; tests set their own.
  int Function() wallMs = () => DateTime.now().millisecondsSinceEpoch;

  /// The time zone offset recorded with a change, seconds; for showing.
  int Function() offsetSec = () => DateTime.now().timeZoneOffset.inSeconds;

  /// Called after this connection recorded a change, so the app can sync
  /// soon after (about 5 s later, docs/SYNC-PROTOCOL.md section 4). It may
  /// run inside the write's transaction: it must only schedule work.
  void Function()? onRecorded;

  /// Runs [body] in a transaction, or inside the one already open.
  T inTransaction<T>(T Function() body) {
    if (!_db.autocommit) return body();
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = body();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Whether sync is on: write paths record changes only then.
  bool get recording => _self() != null;

  /// The device id the library records under; null while sync is off.
  String? get device => _self()?.device;

  /// The last sequence number this device used; 0 while sync is off.
  int get ownSeq => _self()?.seq ?? 0;

  /// Starts recording as the device of [identity], or as a new device when
  /// the library was rolled back: its last own sequence number is below the
  /// one the identity saw committed, so numbers after it may already be on
  /// the server with other bytes. [newDevice] makes the new id (UUIDv7).
  RecordingStart start(
    DeviceIdentity identity, {
    String Function()? newDevice,
  }) => inTransaction(() {
    final self = _self();
    final ownSeq = self?.device == identity.device
        ? self!.seq
        : _highestSeqOf(identity.device);
    final clock = self?.clock ?? _highestStamp();
    if (ownSeq < identity.committedSeq) {
      final fresh = (newDevice ?? uuidV7)();
      _writeSelf(fresh, 0, clock, self?.offsetMs ?? 0);
      return RecordingStart(fresh, previousDevice: identity.device);
    }
    _writeSelf(identity.device, ownSeq, clock, self?.offsetMs ?? 0);
    return RecordingStart(identity.device);
  });

  /// Turn off: nothing more is recorded; what was recorded stays.
  void stop() => _db.execute('DELETE FROM sync_self');

  /// Keeps the server's time minus this device's clock, from the last
  /// answer's `Ownsemble-Time`.
  void setClockOffset(int offsetMs) =>
      _db.execute('UPDATE sync_self SET offset_ms = ?', [offsetMs]);

  /// Records one edit of the item [key] of [kind]: the next sequence number
  /// and a stamp above both the clock and the item's current winner, so the
  /// user's edit beats what they saw. [value] null records a removal. Returns
  /// null, recording nothing, while sync is off.
  ///
  /// [stamp] is for the Turn-on step only: a row recorded before sync gets
  /// its own time (docs/SYNC-PROTOCOL.md section 2) instead of the clock's.
  SyncChange? record(
    ChangeKind kind,
    String key,
    Map<String, Object?>? value, {
    List<String> base = const [],
    Hlc? stamp,
  }) => inTransaction(() {
    // The first statement writes, so the write lock is held before the
    // number is read: another connection cannot take the same one.
    final raised = _db.select(
      'UPDATE sync_self SET seq = seq + 1 '
      'RETURNING device, seq, hlc_ms, hlc_n, offset_ms',
    );
    if (raised.isEmpty) return null;
    final row = raised.single;
    final device = row['device'] as String;
    final seq = row['seq'] as int;
    final clock = HybridClock(
      last: Hlc(row['hlc_ms'] as int, row['hlc_n'] as int),
      wallMs: wallMs,
      offsetMs: row['offset_ms'] as int,
    );
    final hlc = stamp ?? clock.stamp(above: _winnerStamp(kind.name, key));
    final change = SyncChange.write(
      device: device,
      seq: seq,
      kind: kind,
      key: key,
      atMs: wallMs(),
      offsetSec: offsetSec(),
      hlc: hlc,
      base: base,
      value: value,
    );
    if (stamp == null) {
      _db.execute('UPDATE sync_self SET hlc_ms = ?, hlc_n = ?', [
        clock.last.ms,
        clock.last.n,
      ]);
    }
    _insert(change, own: true);
    onRecorded?.call();
    return change;
  });

  /// Records many changes stamped by the caller, for the Turn-on step:
  /// like [record] with a stamp, with each statement prepared once (a
  /// library may hold 100,000 plays). [items] is read lazily, so it may
  /// write other rows as it goes. Returns how many were recorded; 0 while
  /// sync is off.
  int recordAll(
    Iterable<
      ({ChangeKind kind, String key, Map<String, Object?> value, Hlc stamp})
    >
    items,
  ) => inTransaction(() {
    final self = _self();
    if (self == null) return 0;
    final insert = _db.prepare(
      'INSERT INTO sync_changes '
      '(device, seq, kind, key, format, hlc_ms, hlc_n, change) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    );
    var seq = self.seq;
    try {
      final atMs = wallMs();
      final offset = offsetSec();
      for (final item in items) {
        seq++;
        final change = SyncChange.write(
          device: self.device,
          seq: seq,
          kind: item.kind,
          key: item.key,
          atMs: atMs,
          offsetSec: offset,
          hlc: item.stamp,
          value: item.value,
        );
        insert.execute([
          change.device,
          seq,
          change.kind,
          change.key,
          change.format,
          change.hlc.ms,
          change.hlc.n,
          change.wire,
        ]);
      }
    } finally {
      insert.close();
    }
    if (seq == self.seq) return 0;
    onRecorded?.call();
    _db.execute('UPDATE sync_self SET seq = ?', [seq]);
    _db.execute(
      'INSERT INTO sync_have (device, seq) VALUES (?, ?) '
      'ON CONFLICT (device) DO UPDATE SET seq = excluded.seq',
      [self.device, seq],
    );
    return seq - self.seq;
  });

  /// Keeps a change received from another device (or from a snapshot); a
  /// change already held is skipped. Applying it is the merge's work.
  /// Returns whether it was new.
  bool storeReceived(SyncChange change) => inTransaction(() {
    final existing = _db.select(
      'SELECT 1 FROM sync_changes WHERE device = ? AND seq = ?',
      [change.device, change.seq],
    );
    if (existing.isNotEmpty) return false;
    _insert(change);
    return true;
  });

  /// Moves this device's clock past the received [stamps], so its next
  /// edit is later than what it saw; a stamp more than
  /// [HybridClock.aheadLimitMs] ahead is passed over. Nothing while sync
  /// is off.
  void receiveStamps(Iterable<Hlc> stamps) {
    final self = _self();
    if (self == null) return;
    final clock = HybridClock(
      last: self.clock,
      wallMs: wallMs,
      offsetMs: self.offsetMs,
    );
    stamps.forEach(clock.receive);
    if (clock.last == self.clock) return;
    _db.execute('UPDATE sync_self SET hlc_ms = ?, hlc_n = ?', [
      clock.last.ms,
      clock.last.n,
    ]);
  }

  /// The changes a snapshot keeps (docs/SYNC-PROTOCOL.md section 5), as
  /// their exact strings in (device, seq) order: per item of a kind this
  /// build reads, the winner among the changes it reads (a removal too, so
  /// an old value cannot come back), and the winner of each older format
  /// too, for builds that read only that (plan 24 B3: a VK version pick
  /// under a newer SoundCloud one); for `lyricsEdit` the heads instead;
  /// and every change held without being read, as it came (section 9).
  List<String> snapshotChanges() {
    final reads =
        'CASE kind ${[for (final kind in ChangeKind.values) "WHEN '${kind.name}' THEN ${kind.format}"].join(' ')} '
        'ELSE 0 END';
    final kept = <({String device, int seq, String change})>[];
    for (final row in _db.select('''
      SELECT device, seq, change FROM (
        SELECT device, seq, change, kind, format <= $reads AS readable,
          row_number() OVER (
            PARTITION BY kind, key, format
            ORDER BY hlc_ms DESC, hlc_n DESC, device ASC, seq ASC
          ) AS place
        FROM sync_changes
      )
      WHERE NOT readable OR (kind != 'lyricsEdit' AND place = 1)
    ''')) {
      kept.add((
        device: row['device'] as String,
        seq: row['seq'] as int,
        change: row['change'] as String,
      ));
    }
    for (final key in keysOf(ChangeKind.lyricsEdit.name)) {
      final edits = [
        for (final row in _db.select(
          "SELECT change FROM sync_changes WHERE kind = 'lyricsEdit' "
          'AND key = ? AND format <= ?',
          [key, ChangeKind.lyricsEdit.format],
        ))
          SyncChange.parse(row['change'] as String),
      ];
      final replaced = {for (final edit in edits) ...edit.base};
      for (final edit in edits) {
        if (replaced.contains(edit.id)) continue;
        kept.add((device: edit.device, seq: edit.seq, change: edit.wire));
      }
    }
    kept.sort(
      (a, b) => a.device != b.device
          ? a.device.compareTo(b.device)
          : a.seq.compareTo(b.seq),
    );
    return [for (final change in kept) change.change];
  }

  /// After applying a snapshot: per device, the summary rises to what the
  /// snapshot [covers] where that is higher, never lower, then on through
  /// the changes held above it. This device's own number is left alone:
  /// it is its own count.
  void raiseHaveTo(Map<String, int> covers) => inTransaction(() {
    final self = device;
    for (final MapEntry(key: device, value: seq) in covers.entries) {
      if (device == self) continue;
      _db.execute(
        'INSERT INTO sync_have (device, seq) VALUES (?, ?) '
        'ON CONFLICT (device) DO UPDATE SET seq = max(seq, excluded.seq)',
        [device, seq],
      );
      _raiseHave(device);
    }
  });

  /// Per device, the highest sequence number held with none missing below.
  Map<String, int> summary() => {
    for (final row in _db.select(
      'SELECT device, seq FROM sync_have ORDER BY device',
    ))
      row['device'] as String: row['seq'] as int,
  };

  /// The changes of [device] above [after], in sequence order.
  List<SyncChange> changesOf(String device, {int after = 0}) => [
    for (final row in _db.select(
      'SELECT change FROM sync_changes WHERE device = ? AND seq > ? '
      'ORDER BY seq',
      [device, after],
    ))
      SyncChange.parse(row['change'] as String),
  ];

  /// The later change of the item: the higher stamp; an equal stamp goes to
  /// the smaller device id, then the smaller seq.
  SyncChange? winner(String kind, String key) {
    final row = _db.select(
      'SELECT change FROM sync_changes WHERE kind = ? AND key = ? '
      'ORDER BY hlc_ms DESC, hlc_n DESC, device ASC, seq ASC LIMIT 1',
      [kind, key],
    ).firstOrNull;
    return row == null ? null : SyncChange.parse(row['change'] as String);
  }

  /// The ids of the item's changes that no other change of it names in its
  /// `base`: for `lyricsEdit`, the versions shown (one, or two when edited
  /// on two devices before they synced). In device, then seq order.
  List<String> heads(String kind, String key) {
    final all = [
      for (final row in _db.select(
        'SELECT change FROM sync_changes WHERE kind = ? AND key = ? '
        'ORDER BY device, seq',
        [kind, key],
      ))
        SyncChange.parse(row['change'] as String),
    ];
    final replaced = {for (final change in all) ...change.base};
    return [
      for (final change in all)
        if (!replaced.contains(change.id)) change.id,
    ];
  }

  /// Each change's format by its id, for tests.
  Map<String, int> formatsForTest() => {
    for (final row in _db.select(
      'SELECT device, seq, format FROM sync_changes',
    ))
      '${row['device']}:${row['seq']}': row['format'] as int,
  };

  /// Whether any change about the item is held.
  bool holds(String kind, String key) => _db.select(
    'SELECT 1 FROM sync_changes WHERE kind = ? AND key = ? LIMIT 1',
    [kind, key],
  ).isNotEmpty;

  /// Stores [change]; [own]: recorded here, so the summary of this device
  /// is its number (its numbers have no gaps).
  void _insert(SyncChange change, {bool own = false}) {
    _db.execute(
      'INSERT INTO sync_changes '
      '(device, seq, kind, key, format, hlc_ms, hlc_n, change) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        change.device,
        change.seq,
        change.kind,
        change.key,
        change.format,
        change.hlc.ms,
        change.hlc.n,
        change.wire,
      ],
    );
    if (own) {
      _db.execute(
        'INSERT INTO sync_have (device, seq) VALUES (?, ?) '
        'ON CONFLICT (device) DO UPDATE SET seq = excluded.seq',
        [change.device, change.seq],
      );
    } else {
      _raiseHave(change.device);
    }
  }

  /// The keys of [kind] that changes are held about, for steps that check
  /// many items at once; with [aboveFormat], only keys with a change of a
  /// newer format than that.
  Set<String> keysOf(String kind, {int aboveFormat = 0}) => {
    for (final row in _db.select(
      'SELECT DISTINCT key FROM sync_changes WHERE kind = ? AND format > ?',
      [kind, aboveFormat],
    ))
      row['key'] as String,
  };

  /// Moves [device]'s summary up through the changes now held in a row.
  void _raiseHave(String device) {
    var have =
        _db.select('SELECT seq FROM sync_have WHERE device = ?', [
              device,
            ]).firstOrNull?['seq']
            as int? ??
        0;
    final next = _db.prepare(
      'SELECT 1 FROM sync_changes WHERE device = ? AND seq = ?',
    );
    try {
      while (next.select([device, have + 1]).isNotEmpty) {
        have++;
      }
    } finally {
      next.close();
    }
    _db.execute(
      'INSERT INTO sync_have (device, seq) VALUES (?, ?) '
      'ON CONFLICT (device) DO UPDATE SET seq = excluded.seq',
      [device, have],
    );
  }

  Hlc? _winnerStamp(String kind, String key) {
    final row = _db.select(
      'SELECT hlc_ms, hlc_n FROM sync_changes WHERE kind = ? AND key = ? '
      'ORDER BY hlc_ms DESC, hlc_n DESC LIMIT 1',
      [kind, key],
    ).firstOrNull;
    return row == null ? null : Hlc(row['hlc_ms'] as int, row['hlc_n'] as int);
  }

  int _highestSeqOf(String device) =>
      _db.select('SELECT max(seq) AS seq FROM sync_changes WHERE device = ?', [
            device,
          ]).first['seq']
          as int? ??
      0;

  /// The highest stamp held, so a library that starts recording again does
  /// not stamp below changes it already holds; a stamp more than the
  /// clock's limit ahead is passed over, as [HybridClock.receive] does, so
  /// one device's wrong clock cannot pull every later edit ahead.
  Hlc _highestStamp() {
    final row = _db.select(
      'SELECT hlc_ms, hlc_n FROM sync_changes WHERE hlc_ms <= ? '
      'ORDER BY hlc_ms DESC, hlc_n DESC LIMIT 1',
      [wallMs() + HybridClock.aheadLimitMs],
    ).firstOrNull;
    return row == null
        ? const Hlc(0, 0)
        : Hlc(row['hlc_ms'] as int, row['hlc_n'] as int);
  }

  ({String device, int seq, Hlc clock, int offsetMs})? _self() {
    final row = _db
        .select('SELECT device, seq, hlc_ms, hlc_n, offset_ms FROM sync_self')
        .firstOrNull;
    if (row == null) return null;
    return (
      device: row['device'] as String,
      seq: row['seq'] as int,
      clock: Hlc(row['hlc_ms'] as int, row['hlc_n'] as int),
      offsetMs: row['offset_ms'] as int,
    );
  }

  void _writeSelf(String device, int seq, Hlc clock, int offsetMs) {
    _db.execute('DELETE FROM sync_self');
    _db.execute(
      'INSERT INTO sync_self (only, device, seq, hlc_ms, hlc_n, offset_ms) '
      'VALUES (1, ?, ?, ?, ?, ?)',
      [device, seq, clock.ms, clock.n, offsetMs],
    );
    // Plays heard under this id stay this device's after a new one (plan 16).
    _db.execute('INSERT OR IGNORE INTO sync_own_devices (device) VALUES (?)', [
      device,
    ]);
  }
}
