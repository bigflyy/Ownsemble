/// The device-list flows of "Your devices" (plan 15 E1d;
/// docs/SYNC-PROTOCOL.md section 7): adding a device by QR (both sides),
/// recovering with the recovery code, removing a device, a new recovery
/// code, and stopping sync on this device. Each returns the identity to
/// keep; the caller saves it on the main isolate.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium.dart';

import 'device_list.dart';
import 'pairing.dart';
import 'recovery_code.dart';
import 'sync_api.dart';
import 'sync_identity.dart';
import 'sync_ids.dart';
import 'sync_seal.dart';

/// Why adding a device or recovering stopped.
enum FlowProblem {
  /// The scanned text is not an Ownsemble pairing code.
  notACode,

  /// The code's mailbox is gone (10 minutes passed, or it was used).
  expired,

  /// No group has this recovery code (or a newer code replaced it).
  noGroup,

  /// The server could not be reached.
  noServer,

  /// A message, list or code did not check out.
  refused,

  /// The user of the device that showed the code refused this device
  /// (the check number did not match, or it was not theirs).
  declined,

  /// Another device used the code first (a pasted code someone else read):
  /// the other device's user should refuse it.
  taken,
}

class FlowFailed implements Exception {
  const FlowFailed(this.problem, this.detail);

  final FlowProblem problem;
  final String detail;

  @override
  String toString() => 'FlowFailed(${problem.name}: $detail)';
}

/// Puts [next] as the list after [identity]'s newest. When another device
/// changed the list first (409 `notNext`), follows the server's lists and
/// lets [remake] build the next list again on the new one, once. Returns
/// the identity with the lists the server now holds.
Future<SyncIdentity> putNextList(
  Sodium sodium,
  SyncApi api,
  SyncIdentity identity,
  SignedDeviceList Function(DeviceList current) remake,
) async {
  var lists = [...identity.lists];
  for (var tries = 0; ; tries++) {
    final next = remake(lists.last.list);
    try {
      await api.putLists(identity.group, [next]);
      return identity.copyWith(lists: [...lists, next]);
    } on SyncApiError catch (error) {
      if (error.code != 'notNext' || tries > 0) rethrow;
      for (final newer in await api.lists(lists.last.list.epoch)) {
        checkNext(sodium, lists.last.list, newer);
        lists = [...lists, newer];
      }
    }
  }
}

// --------------------------------------------------------- adding a device

/// How long the device in the group asks its user to compare the check
/// number of a copied code; no answer by then counts as a no. The joining
/// device waits [pairConfirmJoinWait] for the welcome, so it never gives
/// up on a device that is then added.
const pairConfirmWait = Duration(minutes: 2);
const pairConfirmJoinWait = Duration(minutes: 3);

/// Mailbox time a yes must leave for the list and the welcome; less, and
/// the device is refused instead of added without ever getting the key.
const pairWelcomeMargin = Duration(seconds: 30);

/// The device in the group showing a QR (Your devices > Add a device).
class ShowingPairing {
  ShowingPairing._(
    this._sodium,
    this._api,
    this._shower,
    this._token,
    this.expiresMs,
  );

  /// Opens a mailbox on the server and makes the QR.
  static Future<ShowingPairing> open(
    Sodium sodium,
    SyncApi api,
    SyncIdentity identity,
  ) async {
    final mailbox = await api.openMailbox();
    final shower = PairShower(
      sodium,
      server: identity.server,
      token: fromB64url(mailbox.token),
    );
    return ShowingPairing._(
      sodium,
      api,
      shower,
      mailbox.token,
      mailbox.expiresMs,
    );
  }

  final Sodium _sodium;
  final SyncApi _api;
  final PairShower _shower;
  final String _token;

  /// When the mailbox closes (server time).
  final int expiresMs;

  bool _cancelled = false;

  /// The text the QR shows.
  String get qrText => _shower.code.text;

  /// Stops [waitAndWelcome] at its next poll.
  void cancel() => _cancelled = true;

  /// Mailbox time left, by the server's clock as far as it is known.
  Duration _left() => Duration(
    milliseconds:
        expiresMs -
        DateTime.now().millisecondsSinceEpoch -
        (_api.clockOffsetMs ?? 0),
  );

  /// Waits for the joining device's message 1, adds it to the device list
  /// and sends it the welcome. Returns the identity to keep and the new
  /// device's name; null when cancelled, refused or the mailbox closed
  /// first. With [confirm] (the code was copied as text, plan 15 E2) the
  /// user first sees the joining device's name and the check number it
  /// also shows; a no sends the sealed refusal and adds nothing.
  Future<({SyncIdentity identity, String name, String device})?> waitAndWelcome(
    SyncIdentity identity, {
    Future<bool> Function(String name, String number)? confirm,
  }) async {
    try {
      Uint8List? message;
      while (message == null) {
        if (_cancelled) return null;
        try {
          message = await _api.takePairMessage(_token, 1);
        } on SyncApiError catch (error) {
          if (error.code == 'mailbox') return null; // closed
          rethrow;
        }
      }
      if (_cancelled) return null;
      final hello = _shower.openMessage1(utf8.decode(message));
      if (confirm != null) {
        // The answer must leave time for the list and the welcome before
        // the mailbox closes, or the device would be listed keyless.
        final left = _left() - pairWelcomeMargin;
        final yes =
            left > Duration.zero &&
            await confirm(hello.name, _shower.checkNumber).timeout(
              left < pairConfirmWait ? left : pairConfirmWait,
              onTimeout: () => false,
            );
        if (!yes || _cancelled || _left() < pairWelcomeMargin) {
          try {
            await _api.postPairMessage(
              _token,
              2,
              utf8.encode(_shower.refusal()),
            );
          } on SyncApiError catch (error) {
            if (error.code != 'mailbox') rethrow; // closed: nothing to tell
          }
          return null;
        }
      }
      final signer = SyncSigner.fromSeed(_sodium, identity.seed);
      try {
        final kept = await putNextList(
          _sodium,
          _api,
          identity,
          (current) => SignedDeviceList.sign(
            current.next(by: identity.device, add: hello.entry),
            signer,
          ),
        );
        final welcome = _shower.message2(
          PairWelcome(
            group: identity.group,
            groupKey: identity.groupKey,
            devices: kept.lists.last,
          ),
        );
        try {
          await _api.postPairMessage(_token, 2, utf8.encode(welcome));
        } on SyncApiError catch (error) {
          if (error.code != 'mailbox') rethrow;
          // The mailbox closed after the list took the device: it never
          // gets the key, so it leaves the list again (the next round
          // follows the server's lists).
          await putNextList(
            _sodium,
            _api,
            kept,
            (current) => SignedDeviceList.sign(
              current.next(by: identity.device, remove: {hello.device: 0}),
              signer,
            ),
          );
          return null;
        }
        return (identity: kept, name: hello.name, device: hello.device);
      } finally {
        signer.dispose();
      }
    } finally {
      _shower.dispose();
    }
  }
}

/// The joining device's side: scans [qrText], sends its hello, waits for
/// the welcome (up to [wait]) and checks the group's whole chain of lists.
/// Returns the new identity; the caller starts recording with it and runs
/// the first round (which downloads the library). [onNumber] gets the check
/// number once the hello is sent (a pasted code: the other device asks its
/// user to compare it). Throws [FlowFailed].
Future<SyncIdentity> joinByCode({
  required Sodium sodium,
  required String qrText,
  required String deviceName,
  SyncApi Function(String server, SyncAuth? auth)? apiFor,
  Duration wait = const Duration(minutes: 2),
  void Function(String number)? onNumber,
}) async {
  final code = PairCode.parse(qrText.trim());
  if (code == null) {
    throw const FlowFailed(FlowProblem.notACode, 'not a pairing code');
  }
  final makeApi = apiFor ?? (server, auth) => SyncApi(server, auth: auth);
  final device = uuidV7();
  final seed = sodium.randombytes.buf(32);
  final token = DeviceToken.random(sodium);
  final signer = SyncSigner.fromSeed(sodium, seed);
  final hello = PairHello(
    device: device,
    name: _shortName(deviceName),
    sign: signer.publicKey,
    token: fromB64url(token.hash),
  );
  signer.dispose();
  final joiner = PairJoiner(sodium, code, hello);
  final mailbox = b64url(code.token);
  final anonymous = makeApi(code.server, null);
  try {
    final PairWelcome welcome;
    try {
      await anonymous.postPairMessage(
        mailbox,
        1,
        utf8.encode(joiner.message1()),
      );
      onNumber?.call(joiner.checkNumber);
      final until = DateTime.now().add(wait);
      Uint8List? message;
      while (message == null) {
        if (DateTime.now().isAfter(until)) {
          throw const FlowFailed(FlowProblem.expired, 'no welcome in time');
        }
        try {
          message = await anonymous.takePairMessage(mailbox, 2);
        } on SyncUnreachable {
          // A blip while the other device's user compares the number: try
          // again until the wait is over.
          if (DateTime.now().isAfter(until)) rethrow;
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
      welcome = joiner.openMessage2(utf8.decode(message));
    } on SyncUnreachable catch (error) {
      throw FlowFailed(FlowProblem.noServer, error.reason);
    } on SyncApiError catch (error) {
      if (error.code == 'taken') {
        throw FlowFailed(FlowProblem.taken, '$error');
      }
      if (error.code == 'mailbox') {
        throw FlowFailed(FlowProblem.expired, '$error');
      }
      throw FlowFailed(FlowProblem.refused, '$error');
    } on SealRefused catch (error) {
      throw FlowFailed(FlowProblem.refused, '$error');
    } on PairRefused {
      throw const FlowFailed(FlowProblem.declined, 'the other device refused');
    } finally {
      joiner.dispose();
    }
    final identity = SyncIdentity(
      server: code.server,
      group: welcome.group,
      device: device,
      seed: seed,
      token: token.bytes,
      groupKey: welcome.groupKey,
      lists: [welcome.devices],
    );
    return await _withChain(sodium, identity, makeApi);
  } finally {
    anonymous.close();
  }
}

/// [identity] with the group's whole chain of lists from epoch 1, checked
/// link by link, which must hold the list it was given. A device keeps the
/// chain so it can check every next list and re-send them all after a
/// server restore.
Future<SyncIdentity> _withChain(
  Sodium sodium,
  SyncIdentity identity,
  SyncApi Function(String server, SyncAuth? auth) makeApi,
) async {
  final api = makeApi(
    identity.server,
    SyncAuth(
      group: identity.group,
      device: identity.device,
      token: DeviceToken(identity.token),
    ),
  );
  try {
    final chain = await api.lists(0);
    checkChain(sodium, chain, group: identity.group);
    final given = identity.lists.single;
    final at = chain.indexWhere((l) => l.text == given.text);
    if (at < 0) {
      throw const FlowFailed(
        FlowProblem.refused,
        'the server chain lacks the welcome list',
      );
    }
    return identity.copyWith(lists: chain);
  } on SyncUnreachable catch (error) {
    throw FlowFailed(FlowProblem.noServer, error.reason);
  } on SyncApiError catch (error) {
    throw FlowFailed(FlowProblem.refused, '$error');
  } on SealRefused catch (error) {
    throw FlowFailed(FlowProblem.refused, '$error');
  } finally {
    api.close();
  }
}

String _shortName(String name) {
  final trimmed = name.trim().isEmpty ? 'Device' : name.trim();
  return trimmed.length <= deviceNameMaxLength
      ? trimmed
      : trimmed.substring(0, deviceNameMaxLength);
}

// ---------------------------------------------------------------- recovery

/// The group a recovery code opens: its key and checked chain of lists.
class RecoveryFound {
  const RecoveryFound(this.server, this.group, this.groupKey, this.lists);

  final String server;
  final String group;
  final Uint8List groupKey;
  final List<SignedDeviceList> lists;

  /// The devices the newest list holds: all lost, by the user's word.
  List<String> get oldDevices => [
    for (final entry in lists.last.list.devices) entry.device,
  ];
}

/// Reads the typed recovery code, finds its group on [server] (no token:
/// the lookup id comes from the code), checks the whole chain from epoch 1
/// and opens the recovery box. Throws [RecoveryCodeError] for a mistyped
/// code and [FlowFailed] otherwise.
Future<RecoveryFound> findByRecoveryCode({
  required Sodium sodium,
  required String server,
  required String typed,
  SyncApi? api,
}) async {
  final code = RecoveryCode.read(typed);
  final keys = RecoveryKeys.of(sodium, code);
  final client = api ?? SyncApi(server);
  try {
    final found = await client.recovery(keys.lookup);
    final last = checkChain(sodium, found.lists, group: found.group);
    if (last.recovery.id != keys.lookup) {
      throw const FlowFailed(FlowProblem.refused, 'another recovery entry');
    }
    final opened = keys.open(last.recovery);
    if (opened.group != found.group) {
      throw const FlowFailed(
        FlowProblem.refused,
        'the box names another group',
      );
    }
    return RecoveryFound(server, found.group, opened.groupKey, found.lists);
  } on SyncUnreachable catch (error) {
    throw FlowFailed(FlowProblem.noServer, error.reason);
  } on SyncApiError catch (error) {
    if (error.code == 'recovery') {
      throw FlowFailed(FlowProblem.noGroup, '$error');
    }
    throw FlowFailed(FlowProblem.refused, '$error');
  } on SealRefused catch (error) {
    throw FlowFailed(FlowProblem.refused, '$error');
  } finally {
    keys.dispose();
    if (api == null) client.close();
  }
}

/// Joins the group [found] opened as a new device, by a next list the
/// recovery key signs (removing nobody yet: a removed device's `last` must
/// be what this device holds after downloading, so the old devices are
/// removed by [removeDevicesFromList] after the first round). The caller starts
/// recording with the identity and runs that round. Throws [FlowFailed].
Future<SyncIdentity> joinByRecovery({
  required Sodium sodium,
  required RecoveryFound found,
  required String typed,
  SyncApi? api,
}) async {
  final keys = RecoveryKeys.of(sodium, RecoveryCode.read(typed));
  final device = uuidV7();
  final seed = sodium.randombytes.buf(32);
  final token = DeviceToken.random(sodium);
  final signer = SyncSigner.fromSeed(sodium, seed);
  final entry = ListedDevice(
    device: device,
    sign: signer.publicKey,
    token: fromB64url(token.hash),
  );
  signer.dispose();
  final client = api ?? SyncApi(found.server);
  try {
    final identity = SyncIdentity(
      server: found.server,
      group: found.group,
      device: device,
      seed: seed,
      token: token.bytes,
      groupKey: found.groupKey,
      lists: found.lists,
    );
    return await putNextList(
      sodium,
      client,
      identity,
      (current) => SignedDeviceList.sign(
        current.next(by: recoveryBy, add: entry),
        keys.signer,
      ),
    );
  } on SyncUnreachable catch (error) {
    throw FlowFailed(FlowProblem.noServer, error.reason);
  } on SyncApiError catch (error) {
    throw FlowFailed(FlowProblem.refused, '$error');
  } on SealRefused catch (error) {
    throw FlowFailed(FlowProblem.refused, '$error');
  } finally {
    keys.dispose();
    if (api == null) client.close();
  }
}

// ------------------------------------------------------- list maintenance

/// Removes [last]'s devices (device id -> the highest sequence of it this
/// device holds, from its own summary after a download round; never the
/// server's word). The caller writes a snapshot soon after, so devices
/// that lag get the removed devices' changes from it.
Future<SyncIdentity> removeDevicesFromList(
  Sodium sodium,
  SyncApi api,
  SyncIdentity identity,
  Map<String, int> last,
) async {
  if (last.containsKey(identity.device)) {
    throw ArgumentError('use leaveGroup to remove this device');
  }
  if (!last.keys.any((device) => identity.current!.current(device) != null)) {
    return identity;
  }
  final signer = SyncSigner.fromSeed(sodium, identity.seed);
  try {
    return await putNextList(
      sodium,
      api,
      identity,
      (current) => SignedDeviceList.sign(
        current.next(
          by: identity.device,
          remove: {
            for (final MapEntry(:key, :value) in last.entries)
              if (current.current(key) != null) key: value,
          },
        ),
        signer,
      ),
    );
  } finally {
    signer.dispose();
  }
}

/// Makes a new recovery code and puts a list with its entry: the old code
/// finds nothing from then on. Returns the code to show once and the
/// identity to keep.
Future<({String code, SyncIdentity identity})> newRecoveryCode(
  Sodium sodium,
  SyncApi api,
  SyncIdentity identity,
) async {
  final code = RecoveryCode.random(sodium);
  final keys = RecoveryKeys.of(sodium, code);
  final signer = SyncSigner.fromSeed(sodium, identity.seed);
  try {
    final entry = keys.seal(group: identity.group, groupKey: identity.groupKey);
    final kept = await putNextList(
      sodium,
      api,
      identity,
      (current) => SignedDeviceList.sign(
        current.next(by: identity.device, recovery: entry),
        signer,
      ),
    );
    return (code: code.text, identity: kept);
  } finally {
    keys.dispose();
    signer.dispose();
  }
}

/// Stop syncing this device: moves it to `left` with its own last
/// sequence, so the server refuses its token from then on. The caller
/// uploads its changes first (a round) and afterwards stops recording and
/// forgets the identity; when offline it just does that, and another
/// device may remove this one later.
Future<void> leaveGroup(
  Sodium sodium,
  SyncApi api,
  SyncIdentity identity, {
  required int ownSeq,
}) async {
  // The last device keeps the group; the server forgets it after 400 days
  // without a request.
  if (identity.current!.devices.length < 2) return;
  final signer = SyncSigner.fromSeed(sodium, identity.seed);
  try {
    await putNextList(
      sodium,
      api,
      identity,
      (current) => SignedDeviceList.sign(
        current.next(by: identity.device, remove: {identity.device: ownSeq}),
        signer,
      ),
    );
  } finally {
    signer.dispose();
  }
}
