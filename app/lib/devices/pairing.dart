import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium.dart';

import 'device_list.dart';
import 'sync_snapshot.dart' show syncProtocol;
import 'sync_seal.dart';

/// Pairing by QR (docs/SYNC-PROTOCOL.md section 7). The device already in
/// the group (the shower) opens a one-time mailbox on the server and shows
/// a QR with the server, the mailbox token, its crypto_kx public key and a
/// secret that never goes to the server. The joining device scans it and
/// sends message 1: its own crypto_kx public key, a tag only a holder of the
/// secret can make, and its sealed hello. The shower checks the tag, opens
/// the hello, puts the next device list on the server and sends message 2,
/// the sealed welcome with the group key and that list. The joiner is the
/// key exchange's client, the shower its server.

/// What is mixed into every pairing message's associated data.
const pairContext = 'ownsemble-pair';

/// The QR's scheme and path, and the one version this build reads.
const pairPrefix = 'ownsemble:pair?';
const pairVersion = '1';

/// Size caps of the pairing messages (section 8). Message 2 carries the
/// whole device list, whose `left` grows with every removal.
const pairMessage1MaxBytes = 8 * 1024;
const pairMessage2MaxBytes = 64 * 1024;

/// The longest device name a hello may carry, in characters.
const deviceNameMaxLength = 100;

/// What the QR carries.
/// Hosts a QR may name over plain http: this device itself.
const loopbackHosts = {'127.0.0.1', 'localhost', '::1', '[::1]'};

class PairCode {
  PairCode({
    required this.server,
    required this.token,
    required this.key,
    required this.secret,
  }) {
    if (token.length != 16 || key.length != 32 || secret.length != 32) {
      throw ArgumentError('a 16-byte token, 32-byte key and secret');
    }
  }

  /// The sync server, `https://...`.
  final String server;

  /// Names the one-time mailbox on the server.
  final Uint8List token;

  /// The shower's crypto_kx public key.
  final Uint8List key;

  /// Never sent to the server; keys the tag of message 1.
  final Uint8List secret;

  String get text =>
      '${pairPrefix}v=$pairVersion&r=${_percentEncoded(server)}'
      '&t=${b64url(token)}&k=${b64url(key)}&s=${b64url(secret)}';

  /// The code in [text], or null if it is not one: another prefix, another
  /// version, a field missing, twice or unknown, wrong sizes, or a server
  /// that is not https (plain http only for a loopback server).
  static PairCode? parse(String text) {
    if (!text.startsWith(pairPrefix)) return null;
    final fields = <String, String>{};
    for (final part in text.substring(pairPrefix.length).split('&')) {
      final at = part.indexOf('=');
      if (at <= 0) return null;
      final name = part.substring(0, at);
      if (!const {'v', 'r', 't', 'k', 's'}.contains(name)) return null;
      if (fields.containsKey(name)) return null;
      fields[name] = part.substring(at + 1);
    }
    if (fields.length != 5 || fields['v'] != pairVersion) return null;
    try {
      final server = Uri.decodeComponent(fields['r']!);
      final uri = Uri.parse(server);
      if (uri.host.isEmpty) return null;
      // http only for a server on this very device (the agent's real
      // checks run a local server; the phone reaches it by adb reverse).
      if (uri.scheme != 'https' &&
          !(uri.scheme == 'http' && loopbackHosts.contains(uri.host))) {
        return null;
      }
      final token = fromB64url(fields['t']!);
      final key = fromB64url(fields['k']!);
      final secret = fromB64url(fields['s']!);
      if (token.length != 16 || key.length != 32 || secret.length != 32) {
        return null;
      }
      return PairCode(server: server, token: token, key: key, secret: secret);
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}

/// The joining device's hello: its id, its name for the shower's screen,
/// its signing key and the hash of its request token.
class PairHello {
  PairHello({
    required this.device,
    required this.name,
    required this.sign,
    required this.token,
  });

  final String device;
  final String name;
  final Uint8List sign;
  final Uint8List token;

  /// The entry this device must have in the next list.
  ListedDevice get entry =>
      ListedDevice(device: device, sign: sign, token: token);

  String toWire() => jsonEncode({
    'device': device,
    'name': name,
    'sign': b64url(sign),
    'token': b64url(token),
  });

  static PairHello parse(String wire) {
    final Object? json;
    try {
      json = jsonDecode(wire);
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'hello: $error');
    }
    if (json
        case {
          'device': final String device,
          'name': final String name,
          'sign': final String sign,
          'token': final String token,
        }
        when isDeviceId(device) &&
            name.trim().isNotEmpty &&
            name.length <= deviceNameMaxLength) {
      final Uint8List signKey;
      final Uint8List tokenHash;
      try {
        signKey = fromB64url(sign);
        tokenHash = fromB64url(token);
      } on FormatException {
        throw const SealRefused(SealRefusal.form, 'hello keys');
      }
      if (signKey.length == 32 && tokenHash.length == 32) {
        return PairHello(
          device: device,
          name: name,
          sign: signKey,
          token: tokenHash,
        );
      }
    }
    throw const SealRefused(SealRefusal.form, 'not a hello');
  }
}

/// What the joining device gets: the group, its key and the list that
/// holds it.
class PairWelcome {
  const PairWelcome({
    required this.group,
    required this.groupKey,
    required this.devices,
  });

  final String group;
  final Uint8List groupKey;
  final SignedDeviceList devices;

  String toWire() => jsonEncode({
    'group': group,
    'groupKey': b64url(groupKey),
    'devices': devices.text,
    'devicesSignature': b64url(devices.signature),
  });
}

/// The device in the group: shows the QR, takes message 1, sends message 2.
class PairShower {
  PairShower._(this._sodium, this.code, this._pair);

  /// A new mailbox's QR for [server] and [token] (from the server), with a
  /// fresh key pair and secret ([seed] and [secret] for tests).
  factory PairShower(
    Sodium sodium, {
    required String server,
    required Uint8List token,
    Uint8List? seed,
    Uint8List? secret,
  }) {
    final pair = _kxPair(sodium, seed);
    return PairShower._(
      sodium,
      PairCode(
        server: server,
        token: token,
        key: pair.publicKey,
        secret: secret ?? sodium.randombytes.buf(32),
      ),
      pair,
    );
  }

  final Sodium _sodium;
  final PairCode code;
  final KeyPair _pair;
  SessionKeys? _keys;
  Uint8List? _joiner;

  /// The number both screens show while a copied code joins, after
  /// [openMessage1] ([pairCheckNumber]).
  String get checkNumber {
    final joiner = _joiner;
    if (joiner == null) throw StateError('message 1 was not opened');
    return pairCheckNumber(_sodium, code, joiner);
  }

  /// Checks the tag of message 1 and opens the hello. Throws [SealRefused].
  PairHello openMessage1(String text) {
    if (utf8.encode(text).length > pairMessage1MaxBytes) {
      throw const SealRefused(SealRefusal.form, 'message 1 too big');
    }
    final json = _message(text);
    final joiner = _field(json, 'key', 32);
    final tag = _field(json, 'tag', 32);
    final nonce = _field(json, 'nonce', 24);
    final sealed = _field(json, 'hello', null);
    if (!_sameTime(tag, _tag(_sodium, code, joiner))) {
      throw const SealRefused(SealRefusal.tag, 'not made with the secret');
    }
    _keys?.rx.dispose();
    _keys?.tx.dispose();
    final keys = _sodium.crypto.kx.serverSessionKeys(
      serverPublicKey: _pair.publicKey,
      serverSecretKey: _pair.secretKey,
      clientPublicKey: joiner,
    );
    _keys = keys;
    _joiner = joiner;
    final plain = _openPair(_sodium, sealed, nonce, keys.rx, code.token, 1);
    try {
      return PairHello.parse(utf8.decode(plain));
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'hello: $error');
    }
  }

  /// Seals [welcome] as message 2, after [openMessage1] (the session keys
  /// come from it). [nonce] for tests.
  String message2(PairWelcome welcome, {Uint8List? nonce}) =>
      _sealMessage2(welcome.toWire(), nonce);

  /// Message 2 that says the user refused this device (plan 15 E2: the
  /// check number did not match, or it was not theirs). Sealed like a
  /// welcome, so only the device that sent message 1 can read it; it
  /// carries no key. [nonce] for tests.
  String refusal({Uint8List? nonce}) =>
      _sealMessage2(jsonEncode({'refused': true}), nonce);

  String _sealMessage2(String plain, Uint8List? nonce) {
    final keys = _keys;
    if (keys == null) throw StateError('message 1 was not opened');
    final n = nonce ?? _sodium.randombytes.buf(24);
    final sealed = _sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
      message: utf8.encode(plain),
      nonce: n,
      key: keys.tx,
      additionalData: _pairData(code.token, 2),
    );
    final text = jsonEncode({
      'protocol': syncProtocol,
      'nonce': b64url(n),
      'welcome': b64url(sealed),
    });
    if (utf8.encode(text).length > pairMessage2MaxBytes) {
      throw StateError('message 2 is over $pairMessage2MaxBytes bytes');
    }
    return text;
  }

  void dispose() {
    _pair.secretKey.dispose();
    _keys?.rx.dispose();
    _keys?.tx.dispose();
  }
}

/// The joining device: sends message 1, opens message 2.
class PairJoiner {
  PairJoiner._(this._sodium, this.code, this.hello, this._pair, this._keys);

  /// Starts pairing with a scanned [code] ([seed] for tests).
  factory PairJoiner(
    Sodium sodium,
    PairCode code,
    PairHello hello, {
    Uint8List? seed,
  }) {
    final pair = _kxPair(sodium, seed);
    final keys = sodium.crypto.kx.clientSessionKeys(
      clientPublicKey: pair.publicKey,
      clientSecretKey: pair.secretKey,
      serverPublicKey: code.key,
    );
    return PairJoiner._(sodium, code, hello, pair, keys);
  }

  final Sodium _sodium;
  final PairCode code;
  final PairHello hello;
  final KeyPair _pair;
  final SessionKeys _keys;

  /// The number both screens show while a copied code joins
  /// ([pairCheckNumber]).
  String get checkNumber => pairCheckNumber(_sodium, code, _pair.publicKey);

  /// Message 1 ([nonce] for tests).
  String message1({Uint8List? nonce}) {
    final n = nonce ?? _sodium.randombytes.buf(24);
    final sealed = _sodium.crypto.aeadXChaCha20Poly1305IETF.encrypt(
      message: utf8.encode(hello.toWire()),
      nonce: n,
      key: _keys.tx,
      additionalData: _pairData(code.token, 1),
    );
    return jsonEncode({
      'protocol': syncProtocol,
      'key': b64url(_pair.publicKey),
      'tag': b64url(_tag(_sodium, code, _pair.publicKey)),
      'nonce': b64url(n),
      'hello': b64url(sealed),
    });
  }

  /// Opens message 2 and checks the welcome: a list of its group, past
  /// epoch 1, holding this device exactly as its hello said, signed by
  /// another device in it. Throws [SealRefused], or [PairRefused] when the
  /// user of the device in the group refused this one.
  PairWelcome openMessage2(String text) {
    if (utf8.encode(text).length > pairMessage2MaxBytes) {
      throw const SealRefused(SealRefusal.form, 'message 2 too big');
    }
    final json = _message(text);
    final nonce = _field(json, 'nonce', 24);
    final sealed = _field(json, 'welcome', null);
    final plain = _openPair(_sodium, sealed, nonce, _keys.rx, code.token, 2);
    final Object? welcome;
    try {
      welcome = jsonDecode(utf8.decode(plain));
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'welcome: $error');
    }
    if (welcome case {'refused': true}) throw const PairRefused();
    if (welcome case {
      'group': final String group,
      'groupKey': final String groupKeyText,
      'devices': final String listText,
      'devicesSignature': final String signatureText,
    }) {
      final Uint8List groupKey;
      final Uint8List signature;
      try {
        groupKey = fromB64url(groupKeyText);
        signature = fromB64url(signatureText);
      } on FormatException {
        throw const SealRefused(SealRefusal.form, 'welcome keys');
      }
      if (groupKey.length != 32) {
        throw const SealRefused(SealRefusal.form, 'welcome group key');
      }
      final signed = SignedDeviceList.read(listText, signature);
      final list = signed.list;
      if (list.group != group || list.epoch < 2) {
        throw const SealRefused(SealRefusal.form, 'not a list of the group');
      }
      final mine = list.current(hello.device);
      if (mine == null || !mine.sameAs(hello.entry)) {
        throw const SealRefused(
          SealRefusal.notNext,
          'the list does not hold this device as it said',
        );
      }
      final signerKey = list.by == hello.device
          ? null
          : list.currentKey(list.by);
      if (signerKey == null) {
        throw SealRefused(SealRefusal.unknownDevice, list.by);
      }
      if (!verifySigned(
        _sodium,
        devicesSigning,
        utf8.encode(listText),
        signature,
        signerKey,
      )) {
        throw SealRefused(SealRefusal.signature, 'list by ${list.by}');
      }
      return PairWelcome(group: group, groupKey: groupKey, devices: signed);
    }
    throw const SealRefused(SealRefusal.form, 'not a welcome');
  }

  void dispose() {
    _pair.secretKey.dispose();
    _keys.rx.dispose();
    _keys.tx.dispose();
  }
}

KeyPair _kxPair(Sodium sodium, Uint8List? seed) {
  if (seed == null) return sodium.crypto.kx.keyPair();
  final key = sodium.secureCopy(seed);
  try {
    return sodium.crypto.kx.seedKeyPair(key);
  } finally {
    key.dispose();
  }
}

/// BLAKE2b-256 keyed with the QR's secret over the token and the joiner's
/// public key: the server, which never sees the secret, cannot make it.
Uint8List _tag(Sodium sodium, PairCode code, Uint8List joiner) {
  final key = sodium.secureCopy(code.secret);
  try {
    return sodium.crypto.genericHash(
      message: Uint8List.fromList([...code.token, ...joiner]),
      outLen: 32,
      key: key,
    );
  } finally {
    key.dispose();
  }
}

/// The 4-digit number both devices show while a copied code joins (plan 15
/// E2): BLAKE2b over a context, the token and both crypto_kx public keys.
/// A stranger who read the copied text and joined first has another key,
/// so the joining PC (which then fails) and the asking device never show
/// the same number by design; the user refuses.
String pairCheckNumber(Sodium sodium, PairCode code, Uint8List joiner) {
  final hash = sodium.crypto.genericHash(
    message: Uint8List.fromList([
      ...utf8.encode('$pairContext-check'),
      ...code.token,
      ...code.key,
      ...joiner,
    ]),
    outLen: 16,
  );
  final value = ByteData.sublistView(hash).getUint32(0) % 10000;
  return value.toString().padLeft(4, '0');
}

/// Message 2 said the user of the device in the group refused this one.
class PairRefused implements Exception {
  const PairRefused();

  @override
  String toString() => 'PairRefused';
}

/// `ownsemble-pair`, the token and the message number as one byte.
Uint8List _pairData(Uint8List token, int number) =>
    Uint8List.fromList([...utf8.encode(pairContext), ...token, number]);

Uint8List _openPair(
  Sodium sodium,
  Uint8List sealed,
  Uint8List nonce,
  SecureKey key,
  Uint8List token,
  int number,
) {
  if (sealed.length < 16) {
    throw const SealRefused(SealRefusal.open, 'shorter than its tag');
  }
  try {
    return sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
      cipherText: sealed,
      nonce: nonce,
      key: key,
      additionalData: _pairData(token, number),
    );
  } on SodiumException {
    throw SealRefused(SealRefusal.open, 'message $number does not open');
  }
}

Map<String, Object?> _message(String text) {
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException catch (error) {
    throw SealRefused(SealRefusal.form, 'message: $error');
  }
  if (json is! Map<String, Object?>) {
    throw const SealRefused(SealRefusal.form, 'message is not an object');
  }
  final protocol = json['protocol'];
  if (protocol is! int || protocol < 1) {
    throw const SealRefused(SealRefusal.form, 'message has no protocol');
  }
  if (protocol > syncProtocol) {
    throw SealRefused(SealRefusal.newerProtocol, 'protocol $protocol');
  }
  return json;
}

Uint8List _field(Map<String, Object?> json, String name, int? length) {
  final value = json[name];
  if (value is! String) {
    throw SealRefused(SealRefusal.form, 'message needs "$name"');
  }
  final Uint8List bytes;
  try {
    bytes = fromB64url(value);
  } on FormatException {
    throw SealRefused(SealRefusal.form, '"$name" is not base64url');
  }
  if (length != null && bytes.length != length) {
    throw SealRefused(SealRefusal.form, '"$name" of ${bytes.length} bytes');
  }
  return bytes;
}

/// Compares in time that does not depend on where they differ.
bool _sameTime(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Percent-encodes everything but RFC 3986's unreserved characters
/// (letters, digits, `-._~`), as the QR's server field is written.
String _percentEncoded(String text) {
  final out = StringBuffer();
  for (final byte in utf8.encode(text)) {
    final unreserved =
        (byte >= 0x30 && byte <= 0x39) ||
        (byte >= 0x41 && byte <= 0x5a) ||
        (byte >= 0x61 && byte <= 0x7a) ||
        byte == 0x2d ||
        byte == 0x2e ||
        byte == 0x5f ||
        byte == 0x7e;
    if (unreserved) {
      out.writeCharCode(byte);
    } else {
      out.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return out.toString();
}
