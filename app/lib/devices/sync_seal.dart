import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sodium/sodium.dart';

import 'device_list.dart' show BatchSigner, DeviceList;
import 'sync_change.dart';
import 'sync_snapshot.dart';

/// Sealing and signing for "Your devices" (docs/SYNC-PROTOCOL.md sections 5
/// and 6): batches of changes, the snapshot in chunks and the now-playing
/// message, all sealed with XChaCha20-Poly1305 IETF under subkeys of the
/// group key and signed with the writing device's Ed25519 key. Checked
/// against vectors made apart from this code (test/sync/vectors).
///
/// The server sees the headers in clear (ids, numbers, sizes) and nothing
/// else. Every header's exact bytes are kept: they are the associated data
/// and part of what is signed, so nothing is re-encoded to be checked.

/// Why a sealed message was not taken.
enum SealRefusal {
  /// Written by a newer protocol: refused whole ("Update the app").
  newerProtocol,

  /// Not of this group, or a header or body that is not the protocol's.
  form,

  /// The signer is not in the device list.
  unknownDevice,

  /// The signature does not verify with the named device's key.
  signature,

  /// It does not open: another key, a changed header, a chunk moved or cut.
  open,

  /// The body disagrees with its header, a change does not fit the batch's
  /// device and sequence range, or a removed device's batch reaches past the
  /// last sequence its `left` entry allows.
  range,

  /// A device list that may not follow the previous one (section 7).
  notNext,

  /// A pairing message whose tag was not made with the QR's secret.
  tag,
}

/// A sealed message that must not be taken (section 6).
class SealRefused implements Exception {
  const SealRefused(this.reason, this.detail);

  final SealRefusal reason;
  final String detail;

  @override
  String toString() => 'SealRefused(${reason.name}: $detail)';
}

/// The subkey contexts (section 6): 8 bytes each, id 1. Never YouTwo's.
const batchContext = 'osbatch_';
const snapshotContext = 'ossnap__';
const nowContext = 'osnow___';

/// The signature contexts (section 6).
const batchSigning = 'ownsemble-batch-1';
const snapshotSigning = 'ownsemble-snapshot-1';
const nowSigning = 'ownsemble-now-1';

/// The size of a snapshot chunk the app writes (section 5).
const snapshotChunkSize = 1 << 20;

/// Batch caps (section 8): sealed size and change count, and one change.
const batchMaxBytes = 1 << 20;
const batchMaxChanges = 5000;
const changeMaxBytes = 256 * 1024;

/// The largest snapshot (plain form) a device writes or takes (section 8):
/// the server's cap, so the old snapshot, its replacement and 50 MB of
/// batches fit a group's 250 MB (D1 review; was 200 MB).
const snapshotMaxBytes = 96 << 20;

/// The Poly1305 tag that sealing adds to every message and chunk.
const _tagBytes = 16;

/// The subkeys of one group key, derived with libsodium's crypto_kdf.
class SyncKeys {
  SyncKeys._(this.batch, this.snapshot, this.now);

  factory SyncKeys.fromGroupKey(Sodium sodium, Uint8List groupKey) {
    if (groupKey.length != 32) {
      throw ArgumentError.value(groupKey.length, 'groupKey', 'is 32 bytes');
    }
    final master = sodium.secureCopy(groupKey);
    try {
      SecureKey derive(String context) => sodium.crypto.kdf.deriveFromKey(
        masterKey: master,
        context: context,
        subkeyId: BigInt.one,
        subkeyLen: 32,
      );
      return SyncKeys._(
        derive(batchContext),
        derive(snapshotContext),
        derive(nowContext),
      );
    } finally {
      master.dispose();
    }
  }

  final SecureKey batch;
  final SecureKey snapshot;
  final SecureKey now;

  void dispose() {
    batch.dispose();
    snapshot.dispose();
    now.dispose();
  }
}

/// This device's Ed25519 signing key (kept in the identity file as its
/// 32-byte seed).
class SyncSigner {
  SyncSigner._(this._sodium, this._pair);

  factory SyncSigner.fromSeed(Sodium sodium, Uint8List seed) {
    final key = sodium.secureCopy(seed);
    try {
      return SyncSigner._(sodium, sodium.crypto.sign.seedKeyPair(key));
    } finally {
      key.dispose();
    }
  }

  final Sodium _sodium;
  final KeyPair _pair;

  /// The public key the device list carries.
  Uint8List get publicKey => _pair.publicKey;

  /// A detached signature over [context], a zero byte and [message].
  Uint8List sign(String context, List<int> message) =>
      _sodium.crypto.sign.detached(
        message: _signedIn(context, message),
        secretKey: _pair.secretKey,
      );

  void dispose() => _pair.secretKey.dispose();
}

/// Whether [signature] is [publicKey]'s over [context], a zero byte and
/// [message].
bool verifySigned(
  Sodium sodium,
  String context,
  List<int> message,
  Uint8List signature,
  Uint8List publicKey,
) {
  if (signature.length != 64 || publicKey.length != 32) return false;
  return sodium.crypto.sign.verifyDetached(
    message: _signedIn(context, message),
    signature: signature,
    publicKey: publicKey,
  );
}

/// The request token of a device (section 6): 32 random bytes, sent as
/// `Authorization: Ownsemble <device>.<token>`; the device list holds only
/// its SHA-256, so the server can check it but not make it.
class DeviceToken {
  DeviceToken(this.bytes) {
    if (bytes.length != 32) {
      throw ArgumentError.value(bytes.length, 'bytes', 'is 32 bytes');
    }
  }

  factory DeviceToken.random(Sodium sodium) =>
      DeviceToken(sodium.randombytes.buf(32));

  final Uint8List bytes;

  String authorization(String device) => 'Ownsemble $device.${b64url(bytes)}';

  /// The SHA-256 of the token, base64url without padding.
  String get hash => b64url(sha256.convert(bytes).bytes);
}

/// One device's changes from [from] to [to], in order (section 4).
class SyncBatch {
  SyncBatch({
    required this.group,
    required this.device,
    required this.from,
    required this.to,
    required List<String> changes,
  }) : changes = List.unmodifiable(changes);

  final String group;
  final String device;
  final int from;
  final int to;

  /// The change strings, exactly as recorded.
  final List<String> changes;

  String toWire() => jsonEncode({
    'protocol': syncProtocol,
    'group': group,
    'device': device,
    'from': from,
    'to': to,
    'changes': changes,
  });
}

/// Splits one device's own changes, numbered from [from] in order, into
/// batches under the caps (section 8): at most [batchMaxChanges] changes and
/// a sealed body of at most [batchMaxBytes]. A change too big to share a
/// batch goes alone (one change is at most [changeMaxBytes], section 6).
List<SyncBatch> splitIntoBatches({
  required String group,
  required String device,
  required int from,
  required List<String> changes,
}) {
  // Room for the body's own fields and the 16-byte tag.
  const budget = batchMaxBytes - 1024;
  final batches = <SyncBatch>[];
  var start = 0;
  var bytes = 0;
  void close(int end) {
    if (end == start) return;
    batches.add(
      SyncBatch(
        group: group,
        device: device,
        from: from + start,
        to: from + end - 1,
        changes: changes.sublist(start, end),
      ),
    );
    start = end;
    bytes = 0;
  }

  for (var i = 0; i < changes.length; i++) {
    // The change as an escaped JSON string, and the comma before it.
    final size = utf8.encode(jsonEncode(changes[i])).length + 1;
    if (i > start && (i - start == batchMaxChanges || bytes + size > budget)) {
      close(i);
    }
    bytes += size;
  }
  close(changes.length);
  return batches;
}

/// A batch as it travels: the header in clear, the sealed body and the
/// signature (section 6).
class SealedBatch {
  const SealedBatch(this.header, this.body, this.signature);

  final String header;
  final Uint8List body;
  final Uint8List signature;
}

/// A snapshot as it travels: the header in clear, the sealed chunks in
/// order and the signature (section 5).
class SealedSnapshot {
  SealedSnapshot(this.header, List<Uint8List> chunks, this.signature)
    : chunks = List.unmodifiable(chunks);

  final String header;
  final List<Uint8List> chunks;
  final Uint8List signature;
}

/// What a device is playing (section 5): not a change, one per device.
class NowPlaying {
  const NowPlaying({
    required this.song,
    required this.positionMs,
    required this.playing,
    required this.queue,
    required this.index,
    required this.atMs,
  });

  /// At most this many song keys travel in [queue].
  static const maxQueue = 500;

  final String song;
  final int positionMs;
  final bool playing;
  final List<String> queue;
  final int index;
  final int atMs;

  String toWire() => jsonEncode({
    'song': song,
    'positionMs': positionMs,
    'playing': playing,
    'queue': queue,
    'index': index,
    'atMs': atMs,
  });

  static NowPlaying parse(String wire) {
    final json = jsonDecode(wire);
    if (json
        case {
          'song': final String song,
          'positionMs': final int positionMs,
          'playing': final bool playing,
          'queue': final List<Object?> queue,
          'index': final int index,
          'atMs': final int atMs,
        }
        when queue.every((key) => key is String)) {
      return NowPlaying(
        song: song,
        positionMs: positionMs,
        playing: playing,
        queue: List.unmodifiable(queue.cast<String>()),
        index: index,
        atMs: atMs,
      );
    }
    throw const FormatException('not a now-playing message');
  }
}

/// A now-playing message as it travels (section 5).
class SealedNow {
  const SealedNow(this.header, this.body, this.signature);

  final String header;
  final Uint8List body;
  final Uint8List signature;
}

/// Seals and opens one group's messages.
class SyncSeal {
  SyncSeal(this._sodium, this.keys, {required this.group});

  final Sodium _sodium;
  final SyncKeys keys;
  final String group;

  Aead get _aead => _sodium.crypto.aeadXChaCha20Poly1305IETF;

  Uint8List _nonce(int length, Uint8List? given) {
    if (given == null) return _sodium.randombytes.buf(length);
    if (given.length != length) {
      throw ArgumentError.value(given.length, 'nonce', 'is $length bytes');
    }
    return given;
  }

  /// Seals [batch] with a random nonce (or [nonce], for tests) and signs it
  /// with this device's [signer].
  SealedBatch sealBatch(
    SyncBatch batch,
    SyncSigner signer, {
    Uint8List? nonce,
  }) {
    if (batch.group != group) {
      throw ArgumentError.value(batch.group, 'batch.group', 'not this group');
    }
    if (batch.from < 1 ||
        batch.changes.isEmpty ||
        batch.changes.length != batch.to - batch.from + 1 ||
        batch.changes.length > batchMaxChanges) {
      throw ArgumentError('a batch holds changes ${batch.from} to ${batch.to}');
    }
    final n = _nonce(24, nonce);
    final header = jsonEncode({
      'protocol': syncProtocol,
      'group': group,
      'device': batch.device,
      'from': batch.from,
      'to': batch.to,
      'nonce': b64url(n),
    });
    final headerBytes = utf8.encode(header);
    final body = _aead.encrypt(
      message: utf8.encode(batch.toWire()),
      nonce: n,
      key: keys.batch,
      additionalData: headerBytes,
    );
    final signature = signer.sign(
      batchSigning,
      _join([_framed(headerBytes), body]),
    );
    return SealedBatch(header, body, signature);
  }

  /// Opens [sealed] after checking that it is this group's, of a protocol
  /// this build reads, and signed by the device it names ([signerOf] gives
  /// that device's key from the device list, `left` included, or null; see
  /// [DeviceList.batchSigner]). A removed device's batch must end at or
  /// before its `last` (open point 8). Then checks that the body matches the
  /// header and that its changes are exactly that device's [from]..[to] in
  /// order. Throws [SealRefused].
  SyncBatch openBatch(
    SealedBatch sealed,
    BatchSigner? Function(String device) signerOf,
  ) {
    final head = _readHeader(sealed.header);
    final device = _text(head, 'device');
    final from = _int(head, 'from');
    final to = _int(head, 'to');
    // Before any arithmetic on them: 1 <= from <= to, at most the cap.
    if (from < 1 || to < from || to - from >= batchMaxChanges) {
      throw SealRefused(SealRefusal.range, 'a batch of $from..$to');
    }
    final nonce = _nonceOf(head, 24);
    final headerBytes = utf8.encode(sealed.header);
    final signer = signerOf(device);
    if (signer?.last case final last? when to > last) {
      throw SealRefused(
        SealRefusal.range,
        'removed device $device: $from..$to past its last $last',
      );
    }
    _verify(
      (_) => signer?.key,
      device,
      batchSigning,
      _join([_framed(headerBytes), sealed.body]),
      sealed.signature,
    );
    final plain = _open(sealed.body, nonce, keys.batch, headerBytes);
    final Object? body;
    try {
      body = jsonDecode(utf8.decode(plain));
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'body: $error');
    }
    if (body is! Map<String, Object?>) {
      throw const SealRefused(SealRefusal.form, 'body is not an object');
    }
    for (final name in const ['protocol', 'group', 'device', 'from', 'to']) {
      if (body[name] != head[name]) {
        throw SealRefused(
          SealRefusal.range,
          'body "$name" is not the header\'s',
        );
      }
    }
    final changes = body['changes'];
    if (changes is! List<Object?> || !changes.every((c) => c is String)) {
      throw const SealRefused(SealRefusal.form, 'changes are not text');
    }
    if (changes.length != to - from + 1) {
      throw SealRefused(
        SealRefusal.range,
        '${changes.length} changes for $from..$to',
      );
    }
    for (var i = 0; i < changes.length; i++) {
      final SyncChange change;
      try {
        change = SyncChange.parse(changes[i]! as String);
      } on FormatException catch (error) {
        throw SealRefused(SealRefusal.form, 'change ${from + i}: $error');
      }
      if (change.device != device || change.seq != from + i) {
        throw SealRefused(
          SealRefusal.range,
          'change ${change.id} in $device $from..$to',
        );
      }
    }
    return SyncBatch(
      group: group,
      device: device,
      from: from,
      to: to,
      changes: changes.cast<String>(),
    );
  }

  /// Seals [snapshot] in chunks of [chunkSize] bytes and signs it with the
  /// writing device's [signer] ([snapshot.by]). [plain] is its plain form,
  /// given only by tests that seal bytes another writer gzipped.
  SealedSnapshot sealSnapshot(
    SyncSnapshot snapshot,
    SyncSigner signer, {
    int chunkSize = snapshotChunkSize,
    Uint8List? nonce,
    List<int>? plain,
  }) {
    if (snapshot.group != group) {
      throw ArgumentError.value(snapshot.group, 'snapshot.group', 'not ours');
    }
    if (chunkSize < 1) throw ArgumentError.value(chunkSize, 'chunkSize');
    final bytes = plain ?? snapshot.encode();
    final n = _nonce(16, nonce);
    final count = (bytes.length + chunkSize - 1) ~/ chunkSize;
    final header = jsonEncode({
      'protocol': syncProtocol,
      'group': group,
      'by': snapshot.by,
      'number': snapshot.number,
      'covers': snapshot.covers,
      'chunk': chunkSize,
      'chunks': count,
      'size': bytes.length,
      'nonce': b64url(n),
    });
    final headerBytes = utf8.encode(header);
    final chunks = [
      for (var i = 0; i < count; i++)
        _aead.encrypt(
          message: Uint8List.fromList(
            bytes.sublist(
              i * chunkSize,
              (i + 1) * chunkSize < bytes.length
                  ? (i + 1) * chunkSize
                  : bytes.length,
            ),
          ),
          nonce: _join([n, _bigEndian(i, 8)]),
          key: keys.snapshot,
          additionalData: _join([_framed(headerBytes), _bigEndian(i, 8)]),
        ),
    ];
    final signature = signer.sign(
      snapshotSigning,
      _join([_framed(headerBytes), _chunksHash(chunks)]),
    );
    return SealedSnapshot(header, chunks, signature);
  }

  /// Opens chunk [index] of the snapshot with [header], so a download can
  /// check each chunk as it comes. Throws [SealRefused].
  Uint8List openSnapshotChunk(String header, int index, Uint8List chunk) {
    final head = _readHeader(header);
    final nonce = _nonceOf(head, 16);
    final headerBytes = utf8.encode(header);
    return _open(
      chunk,
      _join([nonce, _bigEndian(index, 8)]),
      keys.snapshot,
      _join([_framed(headerBytes), _bigEndian(index, 8)]),
    );
  }

  /// Checks the signature of the writing device, opens every chunk at its
  /// place and reads the plain form, which must name the same writer,
  /// number and covers as the header, and hold only changes within those
  /// covers. [signKeyOf] gives current devices only: a snapshot carries
  /// every device's changes, so a removed device must not write one.
  /// Throws [SealRefused].
  SyncSnapshot openSnapshot(
    SealedSnapshot sealed,
    Uint8List? Function(String device) signKeyOf,
  ) {
    final head = _readHeader(sealed.header);
    final by = _text(head, 'by');
    final chunk = _int(head, 'chunk');
    final count = _int(head, 'chunks');
    final size = _int(head, 'size');
    _nonceOf(head, 16);
    // The shape first, so nothing is hashed or joined for a header that
    // cannot be right, and memory stays bounded by the size cap.
    if (chunk < 1 ||
        size < 1 ||
        size > snapshotMaxBytes ||
        count != (size + chunk - 1) ~/ chunk ||
        sealed.chunks.length != count) {
      throw SealRefused(
        SealRefusal.range,
        '${sealed.chunks.length} chunks for $size bytes in $chunk',
      );
    }
    for (var i = 0; i < count; i++) {
      final expected = i < count - 1 ? chunk : size - chunk * (count - 1);
      if (sealed.chunks[i].length != expected + _tagBytes) {
        throw SealRefused(
          SealRefusal.range,
          'chunk $i is ${sealed.chunks[i].length} bytes',
        );
      }
    }
    final headerBytes = utf8.encode(sealed.header);
    _verify(
      signKeyOf,
      by,
      snapshotSigning,
      _join([_framed(headerBytes), _chunksHash(sealed.chunks)]),
      sealed.signature,
    );
    final plain = BytesBuilder(copy: false);
    for (var i = 0; i < count; i++) {
      plain.add(openSnapshotChunk(sealed.header, i, sealed.chunks[i]));
    }
    final SyncSnapshot snapshot;
    try {
      snapshot = SyncSnapshot.decode(plain.takeBytes());
    } on FormatException catch (error) {
      final newer = error.message.startsWith('snapshot of protocol');
      throw SealRefused(
        newer ? SealRefusal.newerProtocol : SealRefusal.form,
        error.message,
      );
    }
    final covers = head['covers'];
    if (snapshot.group != group ||
        snapshot.by != by ||
        snapshot.number != _int(head, 'number') ||
        covers is! Map<String, Object?> ||
        !_sameCovers(snapshot.covers, covers)) {
      throw const SealRefused(
        SealRefusal.range,
        'the plain snapshot is not the one its header names',
      );
    }
    // Every line a change of a device it covers, within that cover, in
    // (device, seq) order: a change beyond the cover would be stored and
    // the real one skipped as already held when it comes.
    String? lastDevice;
    var lastSeq = 0;
    for (final wire in snapshot.changes) {
      final SyncChange change;
      try {
        change = SyncChange.parse(wire);
      } on FormatException catch (error) {
        throw SealRefused(SealRefusal.form, 'snapshot change: $error');
      }
      final cover = snapshot.covers[change.device];
      final ordered =
          lastDevice == null ||
          change.device.compareTo(lastDevice) > 0 ||
          (change.device == lastDevice && change.seq > lastSeq);
      if (cover == null || change.seq < 1 || change.seq > cover || !ordered) {
        throw SealRefused(
          SealRefusal.range,
          'change ${change.id} in a snapshot covering ${snapshot.covers}',
        );
      }
      lastDevice = change.device;
      lastSeq = change.seq;
    }
    return snapshot;
  }

  /// Seals this device's now-playing state; [number] only rises.
  SealedNow sealNow(
    NowPlaying now, {
    required String device,
    required int number,
    required SyncSigner signer,
    Uint8List? nonce,
  }) {
    if (now.queue.length > NowPlaying.maxQueue) {
      throw ArgumentError.value(now.queue.length, 'queue', 'at most 500');
    }
    final n = _nonce(24, nonce);
    final header = jsonEncode({
      'protocol': syncProtocol,
      'group': group,
      'device': device,
      'number': number,
      'nonce': b64url(n),
    });
    final headerBytes = utf8.encode(header);
    final body = _aead.encrypt(
      message: utf8.encode(now.toWire()),
      nonce: n,
      key: keys.now,
      additionalData: headerBytes,
    );
    return SealedNow(
      header,
      body,
      signer.sign(nowSigning, _join([_framed(headerBytes), body])),
    );
  }

  /// Opens the now-playing message found in [slot]'s slot: it must be that
  /// device's own (the server could move one device's message to another's
  /// slot). Returns its [number] too, so the caller keeps only rising ones
  /// (an old message replayed). [signKeyOf] gives current devices only.
  /// Throws [SealRefused].
  ({int number, NowPlaying now}) openNow(
    SealedNow sealed,
    Uint8List? Function(String device) signKeyOf, {
    required String slot,
  }) {
    final head = _readHeader(sealed.header);
    final device = _text(head, 'device');
    final number = _int(head, 'number');
    if (device != slot) {
      throw SealRefused(SealRefusal.range, '$device in the slot of $slot');
    }
    final nonce = _nonceOf(head, 24);
    final headerBytes = utf8.encode(sealed.header);
    _verify(
      signKeyOf,
      device,
      nowSigning,
      _join([_framed(headerBytes), sealed.body]),
      sealed.signature,
    );
    final plain = _open(sealed.body, nonce, keys.now, headerBytes);
    try {
      return (number: number, now: NowPlaying.parse(utf8.decode(plain)));
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, error.message);
    }
  }

  /// The header as an object of this group and a protocol this build reads.
  Map<String, Object?> _readHeader(String header) {
    final Object? json;
    try {
      json = jsonDecode(header);
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'header: $error');
    }
    if (json is! Map<String, Object?>) {
      throw const SealRefused(SealRefusal.form, 'header is not an object');
    }
    final protocol = json['protocol'];
    if (protocol is! int || protocol < 1) {
      throw const SealRefused(SealRefusal.form, 'header has no protocol');
    }
    if (protocol > syncProtocol) {
      throw SealRefused(SealRefusal.newerProtocol, 'protocol $protocol');
    }
    if (json['group'] != group) {
      throw const SealRefused(SealRefusal.form, 'another group');
    }
    return json;
  }

  void _verify(
    Uint8List? Function(String device) signKeyOf,
    String device,
    String context,
    List<int> message,
    Uint8List signature,
  ) {
    final key = signKeyOf(device);
    if (key == null) {
      throw SealRefused(SealRefusal.unknownDevice, device);
    }
    if (!verifySigned(_sodium, context, message, signature, key)) {
      throw SealRefused(SealRefusal.signature, '$context by $device');
    }
  }

  Uint8List _open(
    Uint8List cipherText,
    Uint8List nonce,
    SecureKey key,
    Uint8List additionalData,
  ) {
    // libsodium's binding throws a RangeError, not a SodiumException, for
    // less than a tag: a hostile server must get a refusal, not a crash.
    if (cipherText.length < _tagBytes) {
      throw const SealRefused(SealRefusal.open, 'shorter than its tag');
    }
    try {
      return _aead.decrypt(
        cipherText: cipherText,
        nonce: nonce,
        key: key,
        additionalData: additionalData,
      );
    } on SodiumException {
      throw const SealRefused(SealRefusal.open, 'does not open');
    }
  }

  /// BLAKE2b-256 of the sealed chunks in order: what the snapshot's
  /// signature covers besides the header.
  Uint8List _chunksHash(List<Uint8List> chunks) =>
      _sodium.crypto.genericHash(message: _join(chunks), outLen: 32);
}

/// Base64url without padding, as every binary field on the wire.
String b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// Reads base64url with or without padding.
Uint8List fromB64url(String text) =>
    base64Url.decode(base64Url.normalize(text));

bool _sameCovers(Map<String, int> covers, Map<String, Object?> header) =>
    covers.length == header.length &&
    covers.entries.every((entry) => header[entry.key] == entry.value);

String _text(Map<String, Object?> head, String name) => switch (head[name]) {
  final String value => value,
  _ => throw SealRefused(SealRefusal.form, 'header needs "$name"'),
};

int _int(Map<String, Object?> head, String name) => switch (head[name]) {
  final int value => value,
  _ => throw SealRefused(SealRefusal.form, 'header needs "$name"'),
};

Uint8List _nonceOf(Map<String, Object?> head, int length) {
  final Uint8List nonce;
  try {
    nonce = fromB64url(_text(head, 'nonce'));
  } on FormatException {
    throw const SealRefused(SealRefusal.form, 'nonce is not base64url');
  }
  if (nonce.length != length) {
    throw SealRefused(SealRefusal.form, 'nonce of ${nonce.length} bytes');
  }
  return nonce;
}

Uint8List _signedIn(String context, List<int> message) => _join([
  utf8.encode(context),
  const [0],
  message,
]);

/// The header's length (4 bytes big-endian) and its bytes.
Uint8List _framed(List<int> header) =>
    _join([_bigEndian(header.length, 4), header]);

Uint8List _bigEndian(int value, int width) {
  final out = Uint8List(width);
  for (var i = width - 1; i >= 0; i--) {
    out[i] = value & 0xff;
    value >>= 8;
  }
  return out;
}

Uint8List _join(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}
