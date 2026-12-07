import 'dart:typed_data';

/// BLAKE2b (RFC 7693) in plain Dart, for the ids "Your devices" derives
/// from content (docs/SYNC-PROTOCOL.md section 3), which are made inside a
/// database transaction where libsodium's asynchronous setup cannot run.
///
/// Uses Dart's 64-bit integers (native platforms only, not the web). Checked
/// against Python's hashlib in test/sync_ids_test.dart.
Uint8List blake2b(List<int> data, {int outLength = 64, List<int>? key}) {
  final keyBytes = key ?? const <int>[];
  if (outLength < 1 || outLength > 64) {
    throw ArgumentError.value(outLength, 'outLength', 'must be 1..64');
  }
  if (keyBytes.length > 64) {
    throw ArgumentError.value(keyBytes.length, 'key', 'at most 64 bytes');
  }
  final state = _Blake2bState(outLength, keyBytes.length);
  if (keyBytes.isNotEmpty) {
    // The key is padded to a whole block and hashed as the first block.
    final block = Uint8List(128)..setRange(0, keyBytes.length, keyBytes);
    state.update(block);
  }
  state.update(data);
  return state.finish();
}

/// The initial chaining values: the fractional parts of the square roots of
/// the first eight primes, as in SHA-512.
const List<int> _iv = [
  0x6a09e667f3bcc908,
  -0x4498517a7b3558c5, // 0xbb67ae8584caa73b
  0x3c6ef372fe94f82b,
  -0x5ab00ac5a0e2c90f, // 0xa54ff53a5f1d36f1
  0x510e527fade682d1,
  -0x64fa9773d4c193e1, // 0x9b05688c2b3e6c1f
  0x1f83d9abfb41bd6b,
  0x5be0cd19137e2179,
];

/// The message word order of each of the 12 rounds.
const List<List<int>> _sigma = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
  [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
  [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
  [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
  [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
  [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
  [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
  [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
  [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
  [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
  [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
];

class _Blake2bState {
  _Blake2bState(this.outLength, int keyLength) {
    for (var i = 0; i < 8; i++) {
      h[i] = _iv[i];
    }
    // Parameter block: digest length, key length, fanout 1, depth 1.
    h[0] ^= 0x01010000 ^ (keyLength << 8) ^ outLength;
  }

  final int outLength;
  final h = List<int>.filled(8, 0);
  final _buffer = Uint8List(128);
  var _filled = 0;

  /// Bytes hashed so far; inputs here stay far below 2^63.
  var _total = 0;

  final _m = List<int>.filled(16, 0);
  final _v = List<int>.filled(16, 0);

  void update(List<int> data) {
    for (final byte in data) {
      // The last block must be compressed with the final flag, so a full
      // buffer waits until more input comes.
      if (_filled == 128) {
        _total += 128;
        _compress(last: false);
        _filled = 0;
      }
      _buffer[_filled++] = byte;
    }
  }

  Uint8List finish() {
    _total += _filled;
    _buffer.fillRange(_filled, 128, 0);
    _compress(last: true);
    final out = Uint8List(outLength);
    for (var i = 0; i < outLength; i++) {
      out[i] = (h[i >> 3] >>> (8 * (i & 7))) & 0xff;
    }
    return out;
  }

  void _compress({required bool last}) {
    final data = ByteData.sublistView(_buffer);
    for (var i = 0; i < 16; i++) {
      _m[i] = data.getUint64(i * 8, Endian.little);
    }
    for (var i = 0; i < 8; i++) {
      _v[i] = h[i];
      _v[i + 8] = _iv[i];
    }
    _v[12] ^= _total;
    if (last) _v[14] = ~_v[14];
    for (final s in _sigma) {
      _mix(0, 4, 8, 12, _m[s[0]], _m[s[1]]);
      _mix(1, 5, 9, 13, _m[s[2]], _m[s[3]]);
      _mix(2, 6, 10, 14, _m[s[4]], _m[s[5]]);
      _mix(3, 7, 11, 15, _m[s[6]], _m[s[7]]);
      _mix(0, 5, 10, 15, _m[s[8]], _m[s[9]]);
      _mix(1, 6, 11, 12, _m[s[10]], _m[s[11]]);
      _mix(2, 7, 8, 13, _m[s[12]], _m[s[13]]);
      _mix(3, 4, 9, 14, _m[s[14]], _m[s[15]]);
    }
    for (var i = 0; i < 8; i++) {
      h[i] ^= _v[i] ^ _v[i + 8];
    }
  }

  static int _rotr(int x, int n) => (x >>> n) | (x << (64 - n));

  void _mix(int a, int b, int c, int d, int x, int y) {
    final v = _v;
    v[a] = v[a] + v[b] + x;
    v[d] = _rotr(v[d] ^ v[a], 32);
    v[c] = v[c] + v[d];
    v[b] = _rotr(v[b] ^ v[c], 24);
    v[a] = v[a] + v[b] + y;
    v[d] = _rotr(v[d] ^ v[a], 16);
    v[c] = v[c] + v[d];
    v[b] = _rotr(v[b] ^ v[c], 63);
  }
}
