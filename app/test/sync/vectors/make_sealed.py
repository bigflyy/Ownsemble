"""Writes sealed.json: Ownsemble's sync vectors for sealed batches, snapshots, now playing, device lists, the
recovery code and pairing.

docs/SYNC-PROTOCOL.md sections 5, 6 and 7 (plan 15 stages C1 and C2). Made apart from the Dart code, with PyNaCl
(libsodium) for XChaCha20-Poly1305 IETF, Ed25519 and crypto_kx and Python's own hashlib for crypto_kdf, BLAKE2b and
SHA-256, so the vectors check the Dart code (test/sync/sync_seal_test.dart, test/sync/pairing_test.dart) against a
second implementation, not against itself. Built like YouTwo's sync/vectors/make_sealed.py, with Ownsemble's own
contexts.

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
import urllib.parse

sys.path.insert(0, sys.argv[1])
from nacl.bindings import (  # noqa: E402
    crypto_aead_xchacha20poly1305_ietf_encrypt,
    crypto_kx_client_session_keys,
    crypto_kx_seed_keypair,
    crypto_kx_server_session_keys,
)
from nacl.signing import SigningKey  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

GROUP = "019ae0c0-0000-7000-8000-0000000000a1"
PC = "019ae0c0-0000-7000-8000-0000000000d1"
PHONE = "019ae0c0-0000-7000-8000-0000000000d2"
# The phone reinstalled (a new device), and a fresh install that comes back with the recovery code.
NEW_PHONE = "019ae0c0-0000-7000-8000-0000000000d3"
FRESH = "019ae0c0-0000-7000-8000-0000000000d4"

# Section 7: the recovery code's alphabet (no 0, 1, I, O) and what is mixed into its master and box.
CODE_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"
RECOVERY = "ownsemble-recovery-1"


def derive(master: bytes, context: str, subkey_id: int = 1, length: int = 32) -> bytes:
    """libsodium's crypto_kdf_derive_from_key: keyed BLAKE2b with the id as salt and the context as personal."""
    assert len(context) == 8
    return hashlib.blake2b(
        b"",
        digest_size=length,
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


def code_text(raw: bytes) -> str:
    """15 bytes as 24 characters of CODE_ALPHABET (5 bits each, first bit first), in groups of 4 with dashes."""
    assert len(raw) == 15
    number = int.from_bytes(raw, "big")
    chars = [CODE_ALPHABET[(number >> (5 * (23 - i))) & 31] for i in range(24)]
    return "-".join("".join(chars[i:i + 4]) for i in range(0, 24, 4))


def recovery_parts(raw: bytes, group: str, group_key: bytes, nonce: bytes) -> dict:
    """The master, subkeys, lookup id and sealed box of one recovery code (section 7)."""
    master = hashlib.blake2b(raw, digest_size=32, key=RECOVERY.encode()).digest()
    box_key = derive(master, "osrbox__")
    sign_seed = derive(master, "osrsign_")
    lookup = derive(master, "osrid___", length=16).hex()
    signer = SigningKey(sign_seed)
    box_plain = wire({"group": group, "groupKey": b64url(group_key)})
    box = crypto_aead_xchacha20poly1305_ietf_encrypt(
        box_plain.encode(), RECOVERY.encode() + lookup.encode(), nonce, box_key)
    return {
        "raw": raw,
        "code": code_text(raw),
        "master": master,
        "boxKey": box_key,
        "signSeed": sign_seed,
        "lookup": lookup,
        "signer": signer,
        "boxPlain": box_plain,
        "nonce": nonce,
        "box": box,
        "entry": {"id": lookup, "sign": b64url(signer.verify_key.encode()), "nonce": b64url(nonce),
                  "box": b64url(box)},
    }


def device_list(epoch, by, devices, left, recovery_entry) -> str:
    """A device list's text (section 7), fields in the protocol's order."""
    return wire({
        "protocol": 1,
        "group": GROUP,
        "epoch": epoch,
        "by": by,
        "devices": [{"device": d, "sign": s, "token": t} for d, s, t in devices],
        "left": [{"device": d, "sign": s, "last": last} for d, s, last in left],
        "recovery": recovery_entry,
    })


def signed_list(text: str, signer: SigningKey) -> dict:
    return {"list": text,
            "signature": b64url(signer.sign(signed_in("ownsemble-devices-1", text.encode())).signature)}


def lists_recovery_pairing(group_key: bytes, batch_key: bytes, signers: dict, tokens: dict, changes_of) -> dict:
    """Section 7: device lists (with open point 8), the recovery code, the QR and the two pairing messages."""

    def sign_of(device):
        return b64url(signers[device].verify_key.encode())

    def token_hash(device):
        return b64url(hashlib.sha256(tokens[device]).digest())

    def entry(device):
        return (device, sign_of(device), token_hash(device))

    code = recovery_parts(bytes(range(0xA0, 0xAF)), GROUP, group_key, bytes(range(0x30, 0x48)))
    other_code = recovery_parts(bytes(range(0xB0, 0xBF)), GROUP, group_key, bytes(range(0x50, 0x68)))
    rec = code["entry"]

    # Epoch 1: the PC alone, signed by itself. Epoch 2: the phone paired. Epoch 3: the phone removed with the last
    # sequence the server held of it (open point 8) and the reinstalled phone added in the same list.
    e1 = device_list(1, PC, [entry(PC)], [], rec)
    e2 = device_list(2, PC, [entry(PC), entry(PHONE)], [], rec)
    e3 = device_list(3, PC, [entry(PC), entry(NEW_PHONE)], [(PHONE, sign_of(PHONE), 7)], rec)
    # Epoch 4 after losing every device: signed by the recovery key of epoch 3, the fresh install added, the PC and
    # the reinstalled phone moved to left.
    e4 = device_list(4, "recovery", [entry(FRESH)],
                     [(PHONE, sign_of(PHONE), 7), (PC, sign_of(PC), 20), (NEW_PHONE, sign_of(NEW_PHONE), 3)], rec)
    lists = [
        signed_list(e1, signers[PC]),
        signed_list(e2, signers[PC]),
        signed_list(e3, signers[PC]),
        signed_list(e4, code["signer"]),
    ]

    # Wrong next lists: "after" is the epoch of the list each is offered after; "why" names the rule it breaks.
    wrong = []

    def bad(name, why, after, text, signer):
        wrong.append({"name": name, "why": why, "after": after, **signed_list(text, signer)})

    bad("skips an epoch", "epoch", 2,
        device_list(4, PC, [entry(PC), entry(PHONE), entry(NEW_PHONE)], [], rec), signers[PC])
    changed_pc = (PC, sign_of(PC), b64url(hashlib.sha256(bytes(32)).digest()))
    bad("changes a remaining device's token", "changed", 2,
        device_list(3, PC, [changed_pc, entry(PHONE)], [], rec), signers[PC])
    bad("adds two devices", "added", 1,
        device_list(2, PC, [entry(PC), entry(PHONE), entry(NEW_PHONE)], [], rec), signers[PC])
    bad("gives a removed device back", "left", 3,
        device_list(4, PC, [entry(PC), entry(NEW_PHONE), entry(PHONE)], [], rec), signers[PC])
    bad("drops a left entry", "left", 3,
        device_list(4, PC, [entry(PC), entry(NEW_PHONE)], [], rec), signers[PC])
    bad("raises a removed device's last", "left", 3,
        device_list(4, PC, [entry(PC), entry(NEW_PHONE)], [(PHONE, sign_of(PHONE), 9)], rec), signers[PC])
    bad("signed by a removed device", "signer", 3,
        device_list(4, PHONE, [entry(PC), entry(NEW_PHONE)], [(PHONE, sign_of(PHONE), 7)], rec), signers[PHONE])
    bad("signed by the recovery key it brings itself", "signer", 2,
        device_list(3, "recovery", [entry(PC), entry(PHONE), entry(FRESH)], [], other_code["entry"]),
        other_code["signer"])
    bad("names one device twice", "form", 1,
        device_list(2, PC, [entry(PC), (PC, sign_of(PHONE), token_hash(PHONE))], [], rec), signers[PC])

    # Open point 8: batches of the removed phone, sealed and signed with its own key. Up to its last (7) they open;
    # one reaching past it is refused.
    def phone_batch(first, last, nonce):
        body_changes = changes_of(PHONE, first, last)
        body = wire({"protocol": 1, "group": GROUP, "device": PHONE, "from": first, "to": last,
                     "changes": body_changes})
        header = wire({"protocol": 1, "group": GROUP, "device": PHONE, "from": first, "to": last,
                       "nonce": b64url(nonce)})
        sealed_body = crypto_aead_xchacha20poly1305_ietf_encrypt(body.encode(), header.encode(), nonce, batch_key)
        signature = signers[PHONE].sign(signed_in("ownsemble-batch-1", framed(header, sealed_body))).signature
        return {"header": header, "body": sealed_body.hex(), "signature": signature.hex(), "changes": body_changes}

    removed_batches = {
        "list": 3,
        "within": phone_batch(6, 7, bytes(range(110, 134))),
        "beyond": phone_batch(7, 8, bytes(range(140, 164))),
    }

    typed = code["code"]
    recovery = {
        "raw": code["raw"].hex(),
        "code": typed,
        "typedLoosely": " " + typed.replace("-", " ").lower() + "  ",
        "refusedTyped": [
            {"typed": typed[:5] + "0" + typed[6:], "character": "0"},
            {"typed": typed[:5] + "O" + typed[6:], "character": "O"},
            {"typed": typed[:5] + "1" + typed[6:], "character": "1"},
            {"typed": typed[:5] + "i" + typed[6:], "character": "I"},
        ],
        "master": code["master"].hex(),
        "boxKey": code["boxKey"].hex(),
        "signSeed": code["signSeed"].hex(),
        "signPublicKey": code["signer"].verify_key.encode().hex(),
        "lookup": code["lookup"],
        "boxPlain": code["boxPlain"],
        "nonce": code["nonce"].hex(),
        "box": code["box"].hex(),
        "entry": rec,
    }

    # Section 7, pairing: the PC (in the group) shows the QR, the phone joins. The phone is the crypto_kx client.
    server = "https://ownsemble.example.org/sync"
    token = bytes(range(16))
    secret = bytes(range(0x20, 0x40))
    shower_pk, shower_sk = crypto_kx_seed_keypair(bytes([0x16] * 32))
    joiner_pk, joiner_sk = crypto_kx_seed_keypair(bytes([0x15] * 32))
    qr = ("ownsemble:pair?v=1&r=" + urllib.parse.quote(server, safe="") + "&t=" + b64url(token) + "&k="
          + b64url(shower_pk) + "&s=" + b64url(secret))
    joiner_rx, joiner_tx = crypto_kx_client_session_keys(joiner_pk, joiner_sk, shower_pk)
    shower_rx, shower_tx = crypto_kx_server_session_keys(shower_pk, shower_sk, joiner_pk)
    assert joiner_tx == shower_rx and shower_tx == joiner_rx

    def pair_ad(number):
        return b"ownsemble-pair" + token + bytes([number])

    def tag_of(key, public):
        return hashlib.blake2b(token + public, digest_size=32, key=key).digest()

    hello = wire({"device": PHONE, "name": "Redmi Note 14 Pro", "sign": sign_of(PHONE), "token": token_hash(PHONE)})
    nonce1 = bytes(range(0x60, 0x78))
    sealed_hello = crypto_aead_xchacha20poly1305_ietf_encrypt(hello.encode(), pair_ad(1), nonce1, joiner_tx)
    tag = tag_of(secret, joiner_pk)

    def message1(tag_bytes):
        return wire({"protocol": 1, "key": b64url(joiner_pk), "tag": b64url(tag_bytes), "nonce": b64url(nonce1),
                     "hello": b64url(sealed_hello)})

    welcome = wire({"group": GROUP, "groupKey": b64url(group_key), "devices": lists[1]["list"],
                    "devicesSignature": lists[1]["signature"]})
    nonce2 = bytes(range(0x80, 0x98))

    def message2(number):
        sealed = crypto_aead_xchacha20poly1305_ietf_encrypt(welcome.encode(), pair_ad(number), nonce2, shower_tx)
        return wire({"protocol": 1, "nonce": b64url(nonce2), "welcome": b64url(sealed)})

    pairing = {
        "server": server,
        "token": token.hex(),
        "secret": secret.hex(),
        "showerSeed": bytes([0x16] * 32).hex(),
        "showerPublicKey": shower_pk.hex(),
        "joinerSeed": bytes([0x15] * 32).hex(),
        "joinerPublicKey": joiner_pk.hex(),
        "qr": qr,
        "joinerTx": joiner_tx.hex(),
        "showerTx": shower_tx.hex(),
        "tag": tag.hex(),
        "hello": hello,
        "message1": message1(tag),
        "welcome": welcome,
        "message2": message2(2),
        "refused": [
            {"name": "message 1 with a tag made without the secret", "why": "tag", "message": 1,
             "text": message1(tag_of(bytes(32), joiner_pk))},
            {"name": "message 2 sealed as message 1", "why": "open", "message": 2, "text": message2(1)},
        ],
        "notCodes": [
            qr.replace("v=1", "v=2"),
            qr.replace("ownsemble:pair", "youtwo:pair"),
            qr + "&x=1",
            qr.replace("&t=" + b64url(token), "&t=" + b64url(token[:15])),
            qr.replace(urllib.parse.quote(server, safe=""), urllib.parse.quote("http://ownsemble.example.org",
                                                                              safe="")),
        ],
    }

    return {
        "deviceSigners": {
            d: {"seed": bytes(signers[d]).hex(), "publicKey": signers[d].verify_key.encode().hex(),
                "token": tokens[d].hex()}
            for d in (PC, PHONE, NEW_PHONE, FRESH)
        },
        "lists": lists,
        "wrongLists": wrong,
        "removedBatches": removed_batches,
        "recovery": recovery,
        "pairing": pairing,
    }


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

    signers = {PC: pc_signer, PHONE: phone_signer, NEW_PHONE: SigningKey(bytes([11] * 32)),
               FRESH: SigningKey(bytes([12] * 32))}
    tokens = {PC: token, PHONE: bytes(range(96, 128)), NEW_PHONE: bytes(range(128, 160)),
              FRESH: bytes(range(160, 192))}

    def changes_of(device, first, last):
        return [change(device, seq, "favorite", "vk:-2000001_4562390%02d" % seq, 1765000010000 + seq,
                       {"on": True, "addedMs": 1765000010000 + seq}) for seq in range(first, last + 1)]

    section7 = lists_recovery_pairing(group_key, batch_key, signers, tokens, changes_of)

    out = {
        "about": "Ownsemble sync protocol 1: sealed batches, a sealed snapshot in chunks, a now-playing message, "
        "a device token, device lists, the recovery code and pairing (docs/SYNC-PROTOCOL.md sections 5, 6 and 7). "
        "Made by make_sealed.py with PyNaCl and hashlib, apart from the Dart code. Keys, ids and songs are made up. "
        "A refused case must not open.",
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
        **section7,
    }
    with open(os.path.join(HERE, "sealed.json"), "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
        f.write("\n")


if __name__ == "__main__":
    main()
