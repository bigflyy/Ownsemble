import 'dart:collection';
import 'dart:convert';

import '../library/upload_ref.dart';
import 'hybrid_clock.dart';

/// The data kinds that sync between the user's devices
/// (docs/SYNC-PROTOCOL.md section 3). The wire name is the enum's name.
enum ChangeKind {
  song,
  play,
  favorite,
  stack,
  stackEntry,
  lyricsPick,
  lyricsOffset,
  lyricsFit,
  hearLanguage,
  heard,
  lyricsEdit,
  songVersion,
  savedView,
  device;

  /// The newest format of this kind's `value` this build reads. A change
  /// of a newer format is held, never read with fields dropped.
  /// lyricsFit 2 (plan 18): the fitted text comes along (`body`, `meta`).
  /// songVersion 2 (plan 24 B3): a pick of an upload on another service
  /// than VK ([formatOf]).
  int get format => switch (this) {
    lyricsFit || songVersion => 2,
    _ => 1,
  };

  /// The format a change of this kind with [value] is written in: the
  /// oldest one that holds it, so older builds read every change they can.
  /// songVersion: 2 only for a pick of another service's upload (`sc:<id>`,
  /// which builds before plan 24 cannot play: they hold it unread); a VK
  /// pick and a reset (null) stay 1. A later service must write a newer
  /// format (3): this build would apply a format-2 pick of it.
  int formatOf(Map<String, Object?>? value) => switch (this) {
    songVersion => switch (value?['file']) {
      final String file when !isVkUploadKey(file) => 2,
      _ => 1,
    },
    _ => format,
  };
}

/// Test hook for the real check of a change from a newer build (plan 15
/// F1d): added to the format of every change this build records, so another
/// device holds it unread. Always 0 in the app.
int debugFormatAhead = 0;

/// One edit of one synced item (docs/SYNC-PROTOCOL.md section 2), with the
/// exact text it travels as. A change is immutable: the same id always has
/// the same text, so it is stored, forwarded and snapshotted as [wire].
class SyncChange {
  SyncChange._({
    required this.wire,
    required this.device,
    required this.seq,
    required this.kind,
    required this.key,
    required this.format,
    required this.atMs,
    required this.offsetSec,
    required this.hlc,
    required this.base,
    required this.value,
  });

  /// A new change recorded on this device, written in the wire order with
  /// no spaces and non-ASCII kept as it is (Dart's JSON encoder escapes
  /// only quotes, backslashes and control characters).
  factory SyncChange.write({
    required String device,
    required int seq,
    required ChangeKind kind,
    required String key,
    required int atMs,
    required int offsetSec,
    required Hlc hlc,
    List<String> base = const [],
    required Map<String, Object?>? value,
  }) {
    final wire = jsonEncode(<String, Object?>{
      'device': device,
      'seq': seq,
      'kind': kind.name,
      'key': key,
      'format': kind.formatOf(value) + debugFormatAhead,
      'at': {'ms': atMs, 'offset': offsetSec},
      'hlc': hlc.toJson(),
      'base': base,
      'value': value,
    });
    return SyncChange._(
      wire: wire,
      device: device,
      seq: seq,
      kind: kind.name,
      key: key,
      format: kind.formatOf(value) + debugFormatAhead,
      atMs: atMs,
      offsetSec: offsetSec,
      hlc: hlc,
      base: UnmodifiableListView(base),
      value: value,
    );
  }

  /// Reads [wire] as written by any build of protocol 1, keeping the text
  /// as it is. Throws a [FormatException] when a field the protocol names
  /// is missing or of the wrong type; other fields are left alone.
  factory SyncChange.parse(String wire) {
    final json = jsonDecode(wire);
    if (json is! Map<String, Object?>) {
      throw const FormatException('A change is a JSON object');
    }
    T field<T>(Map<String, Object?> map, String name) => switch (map[name]) {
      final T value => value,
      _ => throw FormatException('A change needs "$name"'),
    };
    final at = field<Map<String, Object?>>(json, 'at');
    final hlc = field<Map<String, Object?>>(json, 'hlc');
    final base = field<List<Object?>>(json, 'base');
    if (!json.containsKey('value')) {
      throw const FormatException('A change needs "value"');
    }
    return SyncChange._(
      wire: wire,
      device: field<String>(json, 'device'),
      seq: field<int>(json, 'seq'),
      kind: field<String>(json, 'kind'),
      key: field<String>(json, 'key'),
      format: field<int>(json, 'format'),
      atMs: field<int>(at, 'ms'),
      offsetSec: field<int>(at, 'offset'),
      hlc: Hlc(field<int>(hlc, 'ms'), field<int>(hlc, 'n')),
      base: UnmodifiableListView([
        for (final id in base)
          id is String ? id : throw const FormatException('A base id is text'),
      ]),
      value: json['value'],
    );
  }

  /// The exact text of the change.
  final String wire;
  final String device;
  final int seq;

  /// The kind's wire name; a kind this build does not know stays as text.
  final String kind;
  final String key;
  final int format;

  /// When it was recorded and the time zone offset there, for showing.
  final int atMs;
  final int offsetSec;
  final Hlc hlc;

  /// The change ids a lyrics edit replaced; empty for every other kind.
  final List<String> base;

  /// The item's new value, or null for a removal (a tombstone).
  final Object? value;

  /// `<device>:<seq>`.
  String get id => '$device:$seq';
}
