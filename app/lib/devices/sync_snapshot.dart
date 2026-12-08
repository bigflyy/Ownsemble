import 'dart:convert';
import 'dart:io' show gzip;

/// The protocol version this build speaks (docs/SYNC-PROTOCOL.md section 10).
const syncProtocol = 1;

/// The full copy of a group's changes (docs/SYNC-PROTOCOL.md section 5,
/// "plain form"): which changes of each device it covers, and the change
/// strings still needed to rebuild the state, exactly as they were
/// received. Sealing it into chunks is stage C's work.
class SyncSnapshot {
  SyncSnapshot({
    required this.group,
    required this.by,
    required this.number,
    required Map<String, int> covers,
    required this.changes,
  }) : covers = Map.unmodifiable({
         for (final device in covers.keys.toList()..sort())
           device: covers[device]!,
       });

  /// The sync group (one per person).
  final String group;

  /// The device that wrote it.
  final String by;

  /// The slot's upload number; only rises.
  final int number;

  /// Per device, the highest sequence number the snapshot settles: every
  /// change up to it is in [changes] or replaced by one that is. Devices in
  /// ascending order, as the header writes them.
  final Map<String, int> covers;

  /// The change strings, in (device, seq) order.
  final List<String> changes;

  /// The plain form: a gzip of JSON lines, the header first, then one
  /// change string per line. A change string holds no line break (JSON
  /// escapes it), so lines split it back exactly.
  List<int> encode() {
    final header = jsonEncode({
      'protocol': syncProtocol,
      'group': group,
      'by': by,
      'number': number,
      'covers': covers,
    });
    return gzip.encode(utf8.encode([header, ...changes].join('\n')));
  }

  /// Reads the plain form. A snapshot of a newer protocol is refused whole
  /// (section 9), as is one that is not a snapshot at all.
  static SyncSnapshot decode(List<int> bytes) {
    final List<String> lines;
    try {
      lines = utf8.decode(gzip.decode(bytes)).split('\n');
    } on Object catch (error) {
      throw FormatException('not a snapshot: $error');
    }
    final header = jsonDecode(lines.first);
    if (header is! Map<String, Object?>) {
      throw const FormatException('snapshot header is not an object');
    }
    final protocol = header['protocol'];
    if (protocol is! int || protocol < 1) {
      throw const FormatException('snapshot header has no protocol');
    }
    if (protocol > syncProtocol) {
      throw FormatException('snapshot of protocol $protocol');
    }
    final covers = header['covers'];
    if (header
        case {
          'group': final String group,
          'by': final String by,
          'number': final int number,
        }
        when covers is Map<String, Object?> &&
            covers.values.every((s) => s is int)) {
      return SyncSnapshot(
        group: group,
        by: by,
        number: number,
        covers: covers.cast<String, int>(),
        changes: [
          for (final line in lines.skip(1))
            if (line.isNotEmpty) line,
        ],
      );
    }
    throw const FormatException('snapshot header lacks a field');
  }
}
