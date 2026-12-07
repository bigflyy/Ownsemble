import 'dart:convert';
import 'dart:math';

import 'blake2b.dart';

/// The id of an item recorded before sync was turned on, made from its
/// content (docs/SYNC-PROTOCOL.md section 3): BLAKE2b-128, as 32 hex
/// digits, of the UTF-8 wire JSON of [parts] (a kind word, then the item's
/// own facts, for example `['play', songKey, playedAtMs]`). A library
/// restored from a pre-sync backup on a new install gives the same ids, so
/// nothing counts twice.
String contentId(List<Object?> parts) {
  final digest = blake2b(utf8.encode(jsonEncode(parts)), outLength: 16);
  return [for (final byte in digest) byte.toRadixString(16).padLeft(2, '0')]
      .join();
}

/// The library setting the saved views are kept under, as a JSON list.
const savedViewsSetting = 'library.views';

/// The id a kept saved view has on every device: its text id, or for a
/// view kept with an int id (made as the largest id + 1, which two devices
/// would both use) the content id of `view` and its whole kept JSON, the
/// old id included, so two identical views saved on one device stay two.
String savedViewSyncId(Map<String, Object?> json) => switch (json['id']) {
  final String id => id,
  _ => contentId(['view', json]),
};

final _secure = Random.secure();

/// A UUIDv7 (RFC 9562): 48 bits of Unix milliseconds, then random bits, as
/// lowercase text. Ids made later sort later as text, within a millisecond
/// in no order. For devices, groups and items made after Turn on.
String uuidV7({int? ms, Random? random}) {
  final time = ms ?? DateTime.now().millisecondsSinceEpoch;
  final rng = random ?? _secure;
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  for (var i = 0; i < 6; i++) {
    bytes[i] = (time >> (8 * (5 - i))) & 0xff;
  }
  bytes[6] = 0x70 | (bytes[6] & 0x0f);
  bytes[8] = 0x80 | (bytes[8] & 0x3f);
  final hex = [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')]
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
