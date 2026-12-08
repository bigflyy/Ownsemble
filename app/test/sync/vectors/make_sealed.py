"""Writes sealed.json: Ownsemble's sync vectors for sealed batches, snapshots and now playing.

docs/SYNC-PROTOCOL.md sections 5 and 6 (plan 15 stage C1). Made apart from the Dart code, with PyNaCl (libsodium) for
XChaCha20-Poly1305 IETF and Ed25519 and Python's own hashlib for crypto_kdf, BLAKE2b and SHA-256, so the vectors check
the Dart code (test/sync/sync_seal_test.dart) against a second implementation, not against itself. Built like
YouTwo's sync/vectors/make_sealed.py, with Ownsemble's own contexts.

Every key, id and song here is made up. Cases with "refuse" must not open; "why" says which check stops them.

Usage: python -I make_sealed.py <folder holding PyNaCl, e.g. from `pip install --target DIR pynacl`>
"""

import base64
import gzip
import hashlib
import json
import os
import struct
import sys

sys.path.insert(0, sys.argv[1])
from nacl.bindings import crypto_aead_xchacha20poly1305_ietf_encrypt  # noqa: E402
from nacl.signing import SigningKey  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

GROUP = "019ae0c0-0000-7000-8000-0000000000a1"
PC = "019ae0c0-0000-7000-8000-0000000000d1"
PHONE = "019ae0c0-0000-7000-8000-0000000000d2"


def derive(master: bytes, context: str, subkey_id: int = 1) -> bytes:
    """libsodium's crypto_kdf_derive_from_key: keyed BLAKE2b with the id as salt and the context as personal."""
    assert len(context) == 8
    return hashlib.blake2b(
        b"",
        digest_size=32,
        key=master,
        salt=struct.pack("<Q", subkey_id) + bytes(8),
        person=context.encode() + bytes(8),
    ).digest()


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def wire(value) -> str:
    """The wire's JSON (section 1): no spaces, keys in the order given, non-ASCII kept as it is."""
    return json.dumps(value, separators=(",", ":"), ensure_ascii=False)


def signed_in(context: str, message: bytes) -> bytes:
    """What a signature covers (section 6): the context, a zero byte, the message."""
    return context.encode() + b"\x00" + message


def framed(header: str, rest: bytes) -> bytes:
    """The header's length (4 bytes big-endian), the header's bytes, then the rest."""
    h = header.encode()
    return struct.pack(">I", len(h)) + h + rest


def change(device, seq, kind, key, hlc_ms, value, base=()):
    """One change string (section 2), in the field order SyncChange.write uses."""
    return wire({
        "device": device,
        "seq": seq,
        "kind": kind,
        "key": key,
        "format": 1,
        "at": {"ms": hlc_ms, "offset": 10800},
        "hlc": {"ms": hlc_ms, "n": 0},
        "base": list(base),
        "value": value,
    })


def main() -> None:
    group_key = bytes(range(32))
    pc_signer = SigningKey(bytes([9] * 32))
    phone_signer = SigningKey(bytes([10] * 32))
    batch_key = derive(group_key, "osbatch_")
    snapshot_key = derive(group_key, "ossnap__")
    now_key = derive(group_key, "osnow___")

    # Section 6: a batch of the PC's changes 3 to 5, with Cyrillic Stack and view names, and a view name holding a
    # quote and a backslash, which the wire escapes.
    stack_id = "019ae0c0-1111-7000-8000-000000000001"
    changes = [
        change(PC, 3, "stack", stack_id, 1765000003000,
               {"name": "Вечерние песни ёж", "createdMs": 1765000003000, "deleted": False}),
        change(PC, 4, "stackEntry", "019ae0c0-1111-7000-8000-000000000002", 1765000004000,
               {"stack": stack_id, "song": "vk:-2000001_456239017", "addedMs": 1765000004000}),
        change(PC, 5, "savedView", "019ae0c0-1111-7000-8000-000000000003", 1765000005000,
               {"id": "019ae0c0-1111-7000-8000-000000000003", "name": 'Русский "рок" \\ 90-е',
                "createdMs": 1765000005000}),
    ]

    def seal_batch(device, first, last, body_changes, nonce, signer, protocol=1, header_to=None):
        body = wire({"protocol": protocol, "group": GROUP, "device": device, "from": first, "to": last,
                     "changes": body_changes})
        header = wire({"protocol": protocol, "group": GROUP, "device": device, "from": first,
                       "to": last if header_to is None else header_to, "nonce": b64url(nonce)})
        sealed_body = crypto_aead_xchacha20poly1305_ietf_encrypt(body.encode(), header.encode(), nonce, batch_key)
        return body, header, sealed_body, signer.sign(signed_in("ownsemble-batch-1", framed(header, sealed_body)))

    nonce = bytes(range(200, 224))
    body, header, sealed_body, signature = seal_batch(PC, 3, 5, changes, nonce, pc_signer)
    batch = {
        "device": PC,
        "from": 3,
        "to": 5,
        "changes": changes,
        "nonce": nonce.hex(),
        "batch": body,
        "header": header,
        "body": sealed_body.hex(),
        "signature": signature.signature.hex(),
    }

    refused = []

    def refuse(name, why, header_text, body_bytes, signature_bytes):
        refused.append({"name": name, "why": why, "header": header_text, "body": body_bytes.hex(),
                        "signature": signature_bytes.hex()})

    # The header says 3 to 6 and is signed again by the PC: the signature holds, the body does not open.
    changed = wire({"protocol": 1, "group": GROUP, "device": PC, "from": 3, "to": 6, "nonce": b64url(nonce)})
    refuse("a changed header, signed again", "open", changed, sealed_body,
           pc_signer.sign(signed_in("ownsemble-batch-1", framed(changed, sealed_body))).signature)
    # The batch as it was, but signed by the phone's key: the PC's key does not verify it.
    refuse("another signer", "signature", header, sealed_body,
           phone_signer.sign(signed_in("ownsemble-batch-1", framed(header, sealed_body))).signature)
    # Sealed and signed properly, but its changes are seq 3 and 5 under a header for 3 to 4.
    outside = [changes[0], changes[2]]
    _, h, b, s = seal_batch(PC, 3, 4, outside, bytes(range(10, 34)), pc_signer)
    refuse("a change outside its range", "range", h, b, s.signature)
    # Sealed and signed by the PC, but the second change is the phone's.
    other = [changes[0], change(PHONE, 4, "favorite", "vk:-2000001_456239017", 1765000006000,
                                {"on": True, "addedMs": 1765000006000})]
    _, h, b, s = seal_batch(PC, 3, 4, other, bytes(range(40, 64)), pc_signer)
    refuse("a change of another device", "range", h, b, s.signature)
    # A newer protocol is refused whole, even though it opens.
    _, h, b, s = seal_batch(PC, 3, 5, changes, bytes(range(70, 94)), pc_signer, protocol=2)
    refuse("a newer protocol", "protocol", h, b, s.signature)

    # Section 5: a snapshot by the phone in 3 chunks. The plain form is a gzip of JSON lines (mtime 0, so the bytes
    # stay the same); Dart's gzip writes other bytes for the same lines, which is fine: only the sealed bytes of
    # these plain bytes must match.
    covers = {PC: 5, PHONE: 2}
    snap_changes = changes + [
        change(PHONE, 1, "device", PHONE, 1765000001000, {"name": "Redmi Note 14 Pro"}),
        change(PHONE, 2, "favorite", "vk:-2000001_456239018", 1765000002000, {"on": False}),
    ]
    snap_changes.sort(key=lambda c: (json.loads(c)["device"], json.loads(c)["seq"]))
    plain_header = wire({"protocol": 1, "group": GROUP, "by": PHONE, "number": 4, "covers": covers})
    plain = gzip.compress("\n".join([plain_header] + snap_changes).encode(), mtime=0)
    chunk = (len(plain) + 2) // 3
    count = (len(plain) + chunk - 1) // chunk
    assert count == 3, count
    snap_nonce = bytes(range(100, 116))
    snap_header = wire({"protocol": 1, "group": GROUP, "by": PHONE, "number": 4, "covers": covers,
                        "chunk": chunk, "chunks": count, "size": len(plain), "nonce": b64url(snap_nonce)})
    sealed_chunks = []
    for i in range(count):
        sealed_chunks.append(crypto_aead_xchacha20poly1305_ietf_encrypt(
            plain[i * chunk:(i + 1) * chunk],
            framed(snap_header, struct.pack(">Q", i)),
            snap_nonce + struct.pack(">Q", i),
            snapshot_key,
        ))
    chunks_hash = hashlib.blake2b(b"".join(sealed_chunks), digest_size=32).digest()
    snapshot = {
        "by": PHONE,
        "changes": snap_changes,
        "plainHeader": plain_header,
        "plain": plain.hex(),
        "nonce": snap_nonce.hex(),
        "header": snap_header,
        "chunks": [c.hex() for c in sealed_chunks],
        "chunksHash": chunks_hash.hex(),
        "signature": phone_signer.sign(
            signed_in("ownsemble-snapshot-1", framed(snap_header, chunks_hash))).signature.hex(),
    }

    # Section 5: the PC's now-playing message, signed like a batch.
    now_nonce = bytes(range(150, 174))
    now_header = wire({"protocol": 1, "group": GROUP, "device": PC, "number": 12, "nonce": b64url(now_nonce)})
    now_body = wire({"song": "vk:-2000001_456239017", "positionMs": 83250, "playing": True,
                     "queue": ["vk:-2000001_456239016", "vk:-2000001_456239017", "vk:371745461_456239999"],
                     "index": 1, "atMs": 1765000007000})
    now_sealed = crypto_aead_xchacha20poly1305_ietf_encrypt(now_body.encode(), now_header.encode(), now_nonce, now_key)
    now = {
        "device": PC,
        "body": now_body,
        "nonce": now_nonce.hex(),
        "header": now_header,
        "sealed": now_sealed.hex(),
        "signature": pc_signer.sign(signed_in("ownsemble-now-1", framed(now_header, now_sealed))).signature.hex(),
    }

    # Section 6: a device token, the request header that carries it, and the hash the device list holds.
    token = bytes(range(64, 96))
    device_token = {
        "device": PC,
        "token": token.hex(),
        "authorization": "Ownsemble " + PC + "." + b64url(token),
        "hash": b64url(hashlib.sha256(token).digest()),
    }

    out = {
        "about": "Ownsemble sync protocol 1: sealed batches, a sealed snapshot in chunks, a now-playing message and "
        "a device token (docs/SYNC-PROTOCOL.md sections 5 and 6). Made by make_sealed.py with PyNaCl and hashlib, "
        "apart from the Dart code. Keys, ids and songs are made up. A refused case must not open.",
        "group": GROUP,
        "groupKey": group_key.hex(),
        "signers": {
            PC: {"seed": bytes([9] * 32).hex(), "publicKey": pc_signer.verify_key.encode().hex()},
            PHONE: {"seed": bytes([10] * 32).hex(), "publicKey": phone_signer.verify_key.encode().hex()},
        },
        "subkeys": {
            "osbatch_": batch_key.hex(),
            "ossnap__": snapshot_key.hex(),
            "osnow___": now_key.hex(),
        },
        "batch": batch,
        "refusedBatches": refused,
        "snapshot": snapshot,
        "now": now,
        "deviceToken": device_token,
    }
    with open(os.path.join(HERE, "sealed.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
        f.write("\n")


if __name__ == "__main__":
    main()
