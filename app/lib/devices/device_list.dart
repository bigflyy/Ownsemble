import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium.dart';

import 'sync_snapshot.dart' show syncProtocol;
import 'sync_seal.dart';

/// The device list of a group (docs/SYNC-PROTOCOL.md section 7): which
/// devices may write, with their signing keys and the hashes of their
/// request tokens, the removed devices (`left`, with the last sequence
/// number of theirs that counts, open point 8) and the recovery entry.
///
/// Every list is signed: epoch 1 by its one device, a next list by a device
/// of the previous list or by the previous list's recovery key. A device
/// keeps every list it saw, so it can check each next one against the one
/// before.

/// The signature context of a device list (section 6).
const devicesSigning = 'ownsemble-devices-1';

/// The `by` of a list signed by the recovery key.
const recoveryBy = 'recovery';

/// At most this many devices in a group (section 8).
const maxDevices = 10;

/// Whether [id] has the form of a device id: a UUID in lowercase hex
/// (section 1), so it never holds the `:` of a change id or another form.
bool isDeviceId(String id) => _deviceId.hasMatch(id);

final _deviceId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

/// A device that may write: its id, its Ed25519 public key and the SHA-256
/// of its request token.
class ListedDevice {
  ListedDevice({required this.device, required this.sign, required this.token})
    : assert(sign.length == 32 && token.length == 32);

  final String device;
  final Uint8List sign;
  final Uint8List token;

  bool sameAs(ListedDevice other) =>
      device == other.device &&
      _same(sign, other.sign) &&
      _same(token, other.token);

  Map<String, Object?> toJson() => {
    'device': device,
    'sign': b64url(sign),
    'token': b64url(token),
  };
}

/// A removed device: its key stays, so its batches up to [last] stay
/// readable; a batch reaching past [last] is refused (open point 8).
class LeftDevice {
  LeftDevice({required this.device, required this.sign, required this.last})
    : assert(sign.length == 32 && last >= 0);

  final String device;
  final Uint8List sign;
  final int last;

  bool sameAs(LeftDevice other) =>
      device == other.device && _same(sign, other.sign) && last == other.last;

  Map<String, Object?> toJson() => {
    'device': device,
    'sign': b64url(sign),
    'last': last,
  };
}

/// The recovery entry (section 7): the lookup id the server indexes the
/// group by, the recovery key's public half and the sealed recovery box.
class RecoveryEntry {
  RecoveryEntry({
    required this.id,
    required this.sign,
    required this.nonce,
    required this.box,
  }) : assert(sign.length == 32 && nonce.length == 24);

  final String id;
  final Uint8List sign;
  final Uint8List nonce;
  final Uint8List box;

  Map<String, Object?> toJson() => {
    'id': id,
    'sign': b64url(sign),
    'nonce': b64url(nonce),
    'box': b64url(box),
  };
}

/// What [SyncSeal.openBatch] needs of a batch's writer: its key and, for a
/// removed device, the last sequence number that counts.
typedef BatchSigner = ({Uint8List key, int? last});

/// One device list (section 7).
class DeviceList {
  DeviceList({
    required this.group,
    required this.epoch,
    required this.by,
    required List<ListedDevice> devices,
    required List<LeftDevice> left,
    required this.recovery,
  }) : devices = List.unmodifiable(devices),
       left = List.unmodifiable(left);

  /// Epoch 1: [device] alone, signed by itself.
  factory DeviceList.first({
    required String group,
    required ListedDevice device,
    required RecoveryEntry recovery,
  }) => DeviceList(
    group: group,
    epoch: 1,
    by: device.device,
    devices: [device],
    left: const [],
    recovery: recovery,
  );

  final String group;
  final int epoch;
  final String by;
  final List<ListedDevice> devices;
  final List<LeftDevice> left;
  final RecoveryEntry recovery;

  /// The next list, signed by [by] (a device of this list, or [recoveryBy]):
  /// [remove] moves devices to `left` with the last sequence number of each
  /// that counts (the remover's own checked count after a download round,
  /// never the server's word), [add] adds at most one new device, [recovery]
  /// replaces the recovery entry (a new code). [by] and [remove] are the
  /// caller's own (ArgumentError); [add] may come from a pairing hello, so a
  /// device that cannot join is refused with [SealRefused].
  DeviceList next({
    required String by,
    Map<String, int> remove = const {},
    ListedDevice? add,
    RecoveryEntry? recovery,
  }) {
    if (by != recoveryBy && current(by) == null) {
      throw ArgumentError.value(by, 'by', 'not a device of this list');
    }
    for (final device in remove.keys) {
      if (current(device) == null) {
        throw ArgumentError.value(device, 'remove', 'not a device of it');
      }
    }
    if (add != null && (seen(add.device) || !isDeviceId(add.device))) {
      throw SealRefused(
        SealRefusal.notNext,
        '${add.device} was in the group before or is not a device id',
      );
    }
    final devices = [
      for (final entry in this.devices)
        if (!remove.containsKey(entry.device)) entry,
      ?add,
    ];
    if (devices.isEmpty) throw ArgumentError('a list keeps one device');
    if (devices.length > maxDevices) {
      throw const SealRefused(
        SealRefusal.notNext,
        'the group has $maxDevices devices',
      );
    }
    return DeviceList(
      group: group,
      epoch: epoch + 1,
      by: by,
      devices: devices,
      left: [
        ...left,
        for (final entry in this.devices)
          if (remove[entry.device] case final last?)
            LeftDevice(device: entry.device, sign: entry.sign, last: last),
      ],
      recovery: recovery ?? this.recovery,
    );
  }

  /// A device that may write now, or null.
  ListedDevice? current(String device) {
    for (final entry in devices) {
      if (entry.device == device) return entry;
    }
    return null;
  }

  /// Whether [device] was ever in the group (now or in `left`).
  bool seen(String device) =>
      current(device) != null || left.any((entry) => entry.device == device);

  /// The key of a device that may write now: what snapshots, now playing
  /// and lists are checked with.
  Uint8List? currentKey(String device) => current(device)?.sign;

  /// The key of a batch's writer, `left` included with its last sequence.
  BatchSigner? batchSigner(String device) {
    if (current(device) case final entry?) return (key: entry.sign, last: null);
    for (final entry in left) {
      if (entry.device == device) return (key: entry.sign, last: entry.last);
    }
    return null;
  }

  String toWire() => jsonEncode({
    'protocol': syncProtocol,
    'group': group,
    'epoch': epoch,
    'by': by,
    'devices': [for (final entry in devices) entry.toJson()],
    'left': [for (final entry in left) entry.toJson()],
    'recovery': recovery.toJson(),
  });

  /// Reads a list's text. Throws [SealRefused]: [SealRefusal.newerProtocol]
  /// for a newer protocol, [SealRefusal.form] for anything not a list
  /// (a device named twice included).
  static DeviceList parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException catch (error) {
      throw SealRefused(SealRefusal.form, 'list: $error');
    }
    if (json is! Map<String, Object?>) {
      throw const SealRefused(SealRefusal.form, 'list is not an object');
    }
    final protocol = json['protocol'];
    if (protocol is! int || protocol < 1) {
      throw const SealRefused(SealRefusal.form, 'list has no protocol');
    }
    if (protocol > syncProtocol) {
      throw SealRefused(SealRefusal.newerProtocol, 'protocol $protocol');
    }
    final devicesJson = json['devices'];
    final leftJson = json['left'];
    final recoveryJson = json['recovery'];
    if (json
        case {
          'group': final String group,
          'epoch': final int epoch,
          'by': final String by,
        }
        when epoch >= 1 &&
            devicesJson is List<Object?> &&
            leftJson is List<Object?> &&
            recoveryJson is Map<String, Object?>) {
      final devices = [
        for (final item in devicesJson)
          switch (item) {
            {
              'device': final String device,
              'sign': final String sign,
              'token': final String token,
            } =>
              ListedDevice(
                device: device,
                sign: _bytes(sign, 32, 'sign'),
                token: _bytes(token, 32, 'token'),
              ),
            _ => throw const SealRefused(SealRefusal.form, 'a device entry'),
          },
      ];
      final left = [
        for (final item in leftJson)
          switch (item) {
            {
              'device': final String device,
              'sign': final String sign,
              'last': final int last,
            }
                when last >= 0 =>
              LeftDevice(
                device: device,
                sign: _bytes(sign, 32, 'sign'),
                last: last,
              ),
            _ => throw const SealRefused(SealRefusal.form, 'a left entry'),
          },
      ];
      final recovery = switch (recoveryJson) {
        {
          'id': final String id,
          'sign': final String sign,
          'nonce': final String nonce,
          'box': final String box,
        }
            when _isHex(id, 32) =>
          RecoveryEntry(
            id: id,
            sign: _bytes(sign, 32, 'recovery sign'),
            nonce: _bytes(nonce, 24, 'recovery nonce'),
            box: _bytes(box, null, 'recovery box'),
          ),
        _ => throw const SealRefused(SealRefusal.form, 'the recovery entry'),
      };
      final ids = [
        for (final entry in devices) entry.device,
        for (final entry in left) entry.device,
      ];
      if (devices.isEmpty ||
          devices.length > maxDevices ||
          ids.toSet().length != ids.length ||
          !ids.every(isDeviceId)) {
        throw const SealRefused(
          SealRefusal.form,
          'a list holds 1 to 10 devices, each once',
        );
      }
      return DeviceList(
        group: group,
        epoch: epoch,
        by: by,
        devices: devices,
        left: left,
        recovery: recovery,
      );
    }
    throw const SealRefused(SealRefusal.form, 'not a device list');
  }
}

/// A list as it travels and is kept: its exact text, which the signature
/// covers, and the signature.
class SignedDeviceList {
  SignedDeviceList._(this.text, this.signature, this.list);

  /// Signs [list] with [signer]: the device named in its `by`, or the
  /// recovery key for [recoveryBy].
  factory SignedDeviceList.sign(DeviceList list, SyncSigner signer) {
    final text = list.toWire();
    return SignedDeviceList._(
      text,
      signer.sign(devicesSigning, utf8.encode(text)),
      list,
    );
  }

  /// Reads a list that came from elsewhere. Its signature is not checked
  /// here: [checkFirst] or [checkNext] does that. Throws [SealRefused].
  factory SignedDeviceList.read(String text, Uint8List signature) =>
      SignedDeviceList._(text, signature, DeviceList.parse(text));

  final String text;
  final Uint8List signature;
  final DeviceList list;

  bool _signedBy(Sodium sodium, Uint8List key) =>
      verifySigned(sodium, devicesSigning, utf8.encode(text), signature, key);
}

/// Checks an epoch 1 list of [group]: one device, signed by itself, nobody
/// left. Throws [SealRefused].
void checkFirst(
  Sodium sodium,
  SignedDeviceList signed, {
  required String group,
}) {
  final list = signed.list;
  if (list.group != group) {
    throw const SealRefused(SealRefusal.form, 'another group');
  }
  if (list.epoch != 1 || list.devices.length != 1 || list.left.isNotEmpty) {
    throw const SealRefused(SealRefusal.notNext, 'not an epoch 1 list');
  }
  final only = list.devices.single;
  if (list.by != only.device) {
    throw SealRefused(SealRefusal.unknownDevice, list.by);
  }
  if (!signed._signedBy(sodium, only.sign)) {
    throw SealRefused(SealRefusal.signature, '$devicesSigning by ${list.by}');
  }
}

/// Checks that [next] may follow [previous] (section 7): the same group, the
/// epoch one higher, signed by a device of [previous] (not a removed one) or
/// by [previous]'s recovery key; every remaining device unchanged; `left`
/// keeping every entry it had, unchanged, and gaining only devices removed
/// now with their keys; at most one device added, with an id never seen.
/// Throws [SealRefused].
void checkNext(Sodium sodium, DeviceList previous, SignedDeviceList next) {
  final list = next.list;
  if (list.group != previous.group) {
    throw const SealRefused(SealRefusal.form, 'another group');
  }
  if (list.epoch != previous.epoch + 1) {
    throw SealRefused(
      SealRefusal.notNext,
      'epoch ${list.epoch} after ${previous.epoch}',
    );
  }
  final key = list.by == recoveryBy
      ? previous.recovery.sign
      : previous.currentKey(list.by);
  if (key == null) throw SealRefused(SealRefusal.unknownDevice, list.by);
  if (!next._signedBy(sodium, key)) {
    throw SealRefused(SealRefusal.signature, '$devicesSigning by ${list.by}');
  }
  // Each device of the previous list stays as it was or moves to left.
  final moved = <String>{};
  for (final entry in previous.devices) {
    final stays = list.current(entry.device);
    if (stays != null) {
      if (!stays.sameAs(entry)) {
        throw SealRefused(SealRefusal.notNext, '${entry.device} changed');
      }
      continue;
    }
    final gone = list.left.where((l) => l.device == entry.device).firstOrNull;
    if (gone == null || !_same(gone.sign, entry.sign)) {
      throw SealRefused(
        SealRefusal.notNext,
        '${entry.device} dropped without its key in left',
      );
    }
    moved.add(entry.device);
  }
  // Left keeps every entry unchanged and gains only the devices moved now.
  for (final entry in previous.left) {
    final kept = list.left.where((l) => l.device == entry.device).firstOrNull;
    if (kept == null || !kept.sameAs(entry)) {
      throw SealRefused(SealRefusal.notNext, 'left entry ${entry.device}');
    }
  }
  if (list.left.length != previous.left.length + moved.length) {
    throw const SealRefused(SealRefusal.notNext, 'left gained a stranger');
  }
  final added = [
    for (final entry in list.devices)
      if (previous.current(entry.device) == null) entry,
  ];
  if (added.length > 1) {
    throw SealRefused(SealRefusal.notNext, '${added.length} devices added');
  }
  if (added.isNotEmpty && previous.seen(added.single.device)) {
    throw SealRefused(
      SealRefusal.notNext,
      '${added.single.device} was in the group before',
    );
  }
}

/// Checks a whole chain of lists of [group], epoch 1 first, each the next of
/// the one before, and returns the last. A device that has no list of its
/// own yet (a recovery, a server answering for a group) must check the
/// chain, never a lone list: a made-up list copying only the real recovery
/// entry would otherwise pass. A chain the server cut short still passes
/// (section 12, open point 9). Throws [SealRefused].
DeviceList checkChain(
  Sodium sodium,
  List<SignedDeviceList> chain, {
  required String group,
}) {
  if (chain.isEmpty) {
    throw const SealRefused(SealRefusal.form, 'no lists');
  }
  checkFirst(sodium, chain.first, group: group);
  for (var i = 1; i < chain.length; i++) {
    checkNext(sodium, chain[i - 1].list, chain[i]);
  }
  return chain.last.list;
}

Uint8List _bytes(String text, int? length, String name) {
  final Uint8List bytes;
  try {
    bytes = fromB64url(text);
  } on FormatException {
    throw SealRefused(SealRefusal.form, '$name is not base64url');
  }
  if (length != null && bytes.length != length) {
    throw SealRefused(SealRefusal.form, '$name of ${bytes.length} bytes');
  }
  return bytes;
}

bool _isHex(String text, int length) =>
    text.length == length && RegExp(r'^[0-9a-f]+$').hasMatch(text);

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
