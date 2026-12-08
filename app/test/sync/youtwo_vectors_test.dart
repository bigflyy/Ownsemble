// Proves the libsodium binding (package sodium) on this platform by opening
// YouTwo's sync vectors (test/sync/vectors/youtwo-sealed.json, copied
// unchanged from YouTwo's sync/vectors/sealed.json, made there with PyNaCl
// and hashlib). Ownsemble's own vectors are in sync_seal_test.dart; this file
// only shows that the same primitives give the same bytes here as in Python:
// crypto_kdf, XChaCha20-Poly1305 IETF, Ed25519 detached signatures,
// keyed BLAKE2b and crypto_kx.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium.dart';

Uint8List unhex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Big-endian length or index of [width] bytes, as the vectors frame them.
Uint8List bigEndian(int value, int width) {
  final out = Uint8List(width);
  for (var i = width - 1; i >= 0; i--) {
    out[i] = value & 0xff;
    value >>= 8;
  }
  return out;
}

Uint8List join(List<List<int>> parts) =>
    Uint8List.fromList([for (final part in parts) ...part]);

/// What a YouTwo signature covers: the context, a zero byte, the message.
Uint8List signedIn(String context, List<int> message) => join([
  utf8.encode(context),
  const [0],
  message,
]);

void main() {
  late Sodium sodium;
  late Map<String, Object?> v;

  setUpAll(() async {
    sodium = await SodiumInit.init();
    v = jsonDecode(
      File('test/sync/vectors/youtwo-sealed.json').readAsStringSync(),
    ) as Map<String, Object?>;
  });

  SecureKey derive(Uint8List master, String context) =>
      sodium.crypto.kdf.deriveFromKey(
        masterKey: sodium.secureCopy(master),
        context: context,
        subkeyId: BigInt.one,
        subkeyLen: 32,
      );

  Uint8List groupKey() =>
      unhex((v['cases'] as List).first['audienceKey'] as String);

  test('crypto_kdf gives the subkeys Python derived', () {
    final subkeys = v['subkeys'] as Map<String, Object?>;
    for (final (name, context) in const [
      ('groupBatches', 'ytbatch_'),
      ('groupBlobs', 'ytblob__'),
      ('groupBlobNames', 'ytname__'),
      ('groupSummaries', 'ytsumry_'),
    ]) {
      expect(
        hex(derive(groupKey(), context).extractBytes()),
        subkeys[name],
        reason: context,
      );
    }
  });

  test('Ed25519 from the seed gives the same public key', () {
    final pair = sodium.crypto.sign.seedKeyPair(
      sodium.secureCopy(unhex(v['seed'] as String)),
    );
    expect(hex(pair.publicKey), v['signPublicKey']);
  });

  test('every sealed batch verifies and opens to its plain text', () {
    final publicKey = unhex(v['signPublicKey'] as String);
    for (final raw in v['cases'] as List) {
      final c = raw as Map<String, Object?>;
      final header = utf8.encode(c['header'] as String);
      final body = unhex(c['body'] as String);
      expect(
        sodium.crypto.sign.verifyDetached(
          message: signedIn(
            'youtwo-batch-1',
            join([bigEndian(header.length, 4), header, body]),
          ),
          signature: unhex(c['signature'] as String),
          publicKey: publicKey,
        ),
        isTrue,
        reason: c['name'] as String,
      );
      final nonceText = jsonDecode(c['header'] as String)['nonce'] as String;
      final nonce = base64Url.decode(base64Url.normalize(nonceText));
      expect(hex(nonce), v['nonce']);
      final opened = sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
        cipherText: body,
        nonce: nonce,
        key: derive(unhex(c['audienceKey'] as String), 'ytbatch_'),
        additionalData: Uint8List.fromList(header),
      );
      expect(utf8.decode(opened), c['batch'], reason: c['name'] as String);
      // One flipped byte in the associated data must not open.
      final changed = Uint8List.fromList(header)..[header.length - 3] ^= 1;
      expect(
        () => sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
          cipherText: body,
          nonce: nonce,
          key: derive(unhex(c['audienceKey'] as String), 'ytbatch_'),
          additionalData: changed,
        ),
        throwsA(isA<SodiumException>()),
      );
    }
  });

  test('blob chunks open at their place and name, keyed BLAKE2b names', () {
    final blob = v['blob'] as Map<String, Object?>;
    final name = sodium.crypto.genericHash(
      message: unhex(blob['sha256'] as String),
      outLen: 32,
      key: derive(groupKey(), 'ytname__'),
    );
    expect(hex(name), blob['name']);
    final nameBytes = utf8.encode(blob['name'] as String);
    final header = utf8.encode(blob['header'] as String);
    final nonce = unhex(blob['nonce'] as String);
    final chunks = [for (final c in blob['chunks'] as List) unhex(c as String)];
    final whole = <int>[];
    for (var i = 0; i < chunks.length; i++) {
      whole.addAll(
        sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
          cipherText: chunks[i],
          nonce: join([nonce, bigEndian(i, 8)]),
          key: derive(groupKey(), 'ytblob__'),
          additionalData: join([
            bigEndian(nameBytes.length, 4),
            nameBytes,
            bigEndian(header.length, 4),
            header,
            bigEndian(i, 8),
          ]),
        ),
      );
    }
    expect(hex(whole), blob['original']);
  });

  test('signed device list and acknowledgement verify', () {
    final signed = v['signed'] as Map<String, Object?>;
    final publicKey = unhex(v['signPublicKey'] as String);
    for (final (text, signature, context) in [
      (signed['devices'], signed['devicesSignature'], 'youtwo-devices-1'),
      (signed['ack'], signed['ackSignature'], 'youtwo-ack-1'),
    ]) {
      expect(
        sodium.crypto.sign.verifyDetached(
          message: signedIn(context, utf8.encode(text as String)),
          signature: unhex(signature as String),
          publicKey: publicKey,
        ),
        isTrue,
        reason: context,
      );
    }
  });

  test('crypto_kx session keys open the pairing offer; the tag matches', () {
    final p = v['pairing'] as Map<String, Object?>;
    final kx = sodium.crypto.kx;
    final joiner = kx.seedKeyPair(
      sodium.secureCopy(unhex(p['joinerSeed'] as String)),
    );
    final inviter = kx.seedKeyPair(
      sodium.secureCopy(unhex(p['inviterSeed'] as String)),
    );
    expect(hex(inviter.publicKey), p['inviterPublicKey']);
    final token = unhex(p['token'] as String);
    final tag = sodium.crypto.genericHash(
      message: join([token, inviter.publicKey]),
      outLen: 32,
      key: sodium.secureCopy(unhex(p['secret'] as String)),
    );
    expect(hex(tag), p['tag']);
    final joinerKeys = kx.serverSessionKeys(
      serverPublicKey: joiner.publicKey,
      serverSecretKey: joiner.secretKey,
      clientPublicKey: inviter.publicKey,
    );
    final inviterKeys = kx.clientSessionKeys(
      clientPublicKey: inviter.publicKey,
      clientSecretKey: inviter.secretKey,
      serverPublicKey: joiner.publicKey,
    );
    expect(
      hex(joinerKeys.rx.extractBytes()),
      hex(inviterKeys.tx.extractBytes()),
    );
    final offer = sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
      cipherText: unhex(p['sealedOffer'] as String),
      nonce: unhex(p['nonce'] as String),
      key: joinerKeys.rx,
      additionalData: join([
        utf8.encode('youtwo-pair'),
        token,
        const [1],
      ]),
    );
    expect(utf8.decode(offer), p['offer']);
  });

  test('the sealed summary verifies and opens', () {
    final s = v['summary'] as Map<String, Object?>;
    final header = utf8.encode(s['header'] as String);
    final body = unhex(s['body'] as String);
    expect(
      sodium.crypto.sign.verifyDetached(
        message: signedIn(
          'youtwo-summary-1',
          join([bigEndian(header.length, 4), header, body]),
        ),
        signature: unhex(s['signature'] as String),
        publicKey: unhex(v['signPublicKey'] as String),
      ),
      isTrue,
    );
    final opened = sodium.crypto.aeadXChaCha20Poly1305IETF.decrypt(
      cipherText: body,
      nonce: unhex(s['nonce'] as String),
      key: derive(groupKey(), 'ytsumry_'),
      additionalData: Uint8List.fromList(header),
    );
    expect(utf8.decode(opened), s['summary']);
  });
}
