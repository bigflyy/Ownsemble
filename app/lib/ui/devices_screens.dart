/// The screens of "Your devices" (plan 15 E1f, approved mock-ups: canvas
/// pages Revision 3 and 4, docs/mockups/15-sync): the dialogs Turn on with
/// the server pass, the recovery code shown once and Add a device with its
/// QR; the phone's pages Scan a code, Recovery code, Your old devices
/// and Getting your library; the status words for Settings and the bottom
/// bar; and the Continue bar for what another device plays.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../devices/pairing.dart' show PairCode, pairPrefix;
import '../devices/recovery_code.dart';
import '../devices/sync_engine.dart';
import '../devices/sync_flows.dart';
import '../devices/sync_seal.dart';
import '../library/clock_text.dart';
import '../library/track.dart';
import '../playback/playback_controller.dart';
import 'devices_controller.dart';
import 'theme.dart';

/// "PC" or "phone": how the texts name this device.
String deviceWord({required bool phone}) => phone ? 'phone' : 'PC';

/// The mock-up's green, amber and red dots.
Color statusOk(BuildContext context) => OwnColors.of(context).isDark
    ? const Color(0xFF6FD39A)
    : const Color(0xFF1E7A46);
Color statusWarn(BuildContext context) => OwnColors.of(context).isDark
    ? const Color(0xFFF2B866)
    : const Color(0xFF9A5B00);
Color statusError(BuildContext context) => Theme.of(context).colorScheme.error;

enum StatusTone { ok, waiting, warn, error }

/// What Settings and the bottom bar say about sync.
class DevicesStatus {
  const DevicesStatus(this.title, this.hint, this.bar, this.tone);

  final String title;
  final String hint;

  /// The bottom bar's short form.
  final String bar;
  final StatusTone tone;

  Color color(BuildContext context) => switch (tone) {
    StatusTone.ok => statusOk(context),
    StatusTone.waiting => OwnColors.of(context).dim,
    StatusTone.warn => statusWarn(context),
    StatusTone.error => statusError(context),
  };
}

String _hhmm(int ms) {
  final at = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(at.hour)}:${two(at.minute)}';
}

/// "just now", "5 minutes ago", "3 hours ago", "12 days ago".
String agoText(int ms, DateTime now) {
  final minutes = now.difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (minutes.inMinutes < 1) return 'just now';
  if (minutes.inMinutes < 60) {
    final n = minutes.inMinutes;
    return '$n ${n == 1 ? 'minute' : 'minutes'} ago';
  }
  if (minutes.inHours < 24) {
    final n = minutes.inHours;
    return '$n ${n == 1 ? 'hour' : 'hours'} ago';
  }
  final n = minutes.inDays;
  return '$n ${n == 1 ? 'day' : 'days'} ago';
}

/// The status of [devices] in words (mock-up Main-r4, its problem Tweaks).
DevicesStatus devicesStatus(DevicesController devices, {required bool phone}) {
  final here = 'this ${deviceWord(phone: phone)}';
  if (devices.unreadable) {
    return DevicesStatus(
      'Cannot open the sync key of $here',
      '${phone ? 'Android' : 'Windows'} refused to open it in this run, so '
          'nothing syncs. Restart the app; if it stays, Stop syncing here and '
          'add $here again from another device.',
      'Devices: key not opened',
      StatusTone.error,
    );
  }
  if (devices.rolledBack) {
    return DevicesStatus(
      'Sync stopped: the library is older than what it sent',
      'The library on $here was restored from a backup older than the '
          'changes it already sent. Stop syncing here, then add it again '
          'from another device with Add a device.',
      'Devices stopped',
      StatusTone.error,
    );
  }
  final last = devices.last;
  if (last == null) {
    return DevicesStatus(
      devices.busy ? 'Checking...' : 'Not checked yet',
      'Checks every minute while the app is open, and a few seconds after '
      'a change here.',
      devices.busy ? 'Checking devices...' : 'Devices',
      StatusTone.waiting,
    );
  }
  final at = _hhmm(last.checkedMs);
  return switch (last.state) {
    // Protocol section 9: changes of a newer app wait here unread.
    SyncState.upToDate when last.held > 0 => DevicesStatus(
      'Update Ownsemble to receive ${last.held} '
          'change${last.held == 1 ? '' : 's'}',
      'Checked $at. Another device has a newer version of Ownsemble; its '
          'newer changes wait on $here until this app is updated. Everything '
          'else syncs.',
      'Update to receive changes',
      StatusTone.warn,
    ),
    SyncState.upToDate => DevicesStatus(
      'Up to date',
      'Checked $at · all changes are on the server',
      'Devices up to date',
      StatusTone.ok,
    ),
    SyncState.offline => DevicesStatus(
      'Cannot reach the sync server',
      'Last tried $at. Changes stay on $here and go up by themselves.',
      'Devices offline',
      StatusTone.warn,
    ),
    SyncState.behind => DevicesStatus(
      'Some changes are still waiting',
      'Checked $at. The server did not take every change of $here yet; it '
          'tries again in a minute. Nothing is lost.',
      'Changes waiting',
      StatusTone.warn,
    ),
    SyncState.updateApp => DevicesStatus(
      last.held > 0
          ? 'Update Ownsemble to receive ${last.held} '
                'change${last.held == 1 ? '' : 's'}'
          : 'Update Ownsemble to go on syncing',
      'Another device has a newer version of Ownsemble. '
          '${phone ? 'This phone' : 'This PC'} still sends its own changes.',
      'Update to receive changes',
      StatusTone.warn,
    ),
    SyncState.serverAhead => DevicesStatus(
      'The sync server does not match $here',
      'It claims more changes of $here than $here ever made, so nothing is '
          'sent until that is sorted out. Nothing is lost here.',
      'Sync server mismatch',
      StatusTone.error,
    ),
    SyncState.noGroup => DevicesStatus(
      'The sync server lost your devices',
      'It was restored from an older backup. Stop syncing here, then turn '
          'it on again; your other devices join again from Add a device.',
      'Devices: turn on again',
      StatusTone.error,
    ),
    SyncState.removed => DevicesStatus(
      '${phone ? 'This phone' : 'This PC'} was removed from your devices',
      'Another device removed it. It keeps everything it has. Stop syncing '
          'here; to sync again, add it from another device.',
      'Removed from devices',
      StatusTone.error,
    ),
    SyncState.failed => DevicesStatus(
      'The sync server answers with an error',
      'Last tried $at; tries again in a minute. Nothing is lost: changes '
          'wait on $here.',
      'Sync server error',
      StatusTone.error,
    ),
  };
}

/// 12480 as "12,480".
String groupedCount(int n) {
  final digits = n.abs().toString();
  final out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// The first line of a device in the list: "This PC (Windows)", "This
/// phone (Redmi Note 14 Pro)" for this device (the mock-ups' words), else
/// its own name.
String deviceTitle(DeviceRow row) {
  if (!row.isThis) return row.name;
  const android = ' (Android)';
  if (row.name.endsWith(android)) {
    return 'This phone (${row.name.substring(0, row.name.length - android.length)})';
  }
  return 'This ${row.name}';
}

/// One device's second line: "This device", "Seen 5 minutes ago".
String seenText(DeviceRow row, DateTime now) {
  if (row.isThis) return 'This device';
  final seen = row.lastSeenMs;
  if (seen == null) return 'Not seen yet';
  return 'Seen ${agoText(seen, now)}';
}

/// The icon of a device by its name: a phone for "(Android)", else a PC.
IconData deviceIcon(String name) => name.endsWith('(Android)')
    ? Icons.smartphone_outlined
    : Icons.computer_outlined;

/// Asks one yes-or-no question; true for yes.
Future<bool> confirmDevices(
  BuildContext context, {
  required String title,
  required String text,
  required String yes,
  bool danger = false,
  Key? yesKey,
}) async {
  final answer = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(width: 460, child: Text(text)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: yesKey,
          style: danger
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                )
              : null,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(yes),
        ),
      ],
    ),
  );
  return answer ?? false;
}

// ------------------------------------------------------------- Turn on

/// The PC's Turn on (mock-up Main-r4): the server pass, then the recovery
/// code once.
Future<void> showTurnOn(BuildContext context, DevicesController devices) async {
  final code = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _TurnOnDialog(devices: devices),
  );
  if (code == null || !context.mounted) return;
  await showRecoveryCode(context, code);
}

class _TurnOnDialog extends StatefulWidget {
  const _TurnOnDialog({required this.devices});

  final DevicesController devices;

  @override
  State<_TurnOnDialog> createState() => _TurnOnDialogState();
}

class _TurnOnDialogState extends State<_TurnOnDialog> {
  final _pass = TextEditingController();
  bool _shown = false;
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _pass.dispose();
    super.dispose();
  }

  static String problemText(TurnOnProblem problem) => switch (problem) {
    TurnOnProblem.wrongPass =>
      'That pass is not right. Nothing was sent: check it in your password '
          'manager and try again.',
    TurnOnProblem.serverFull =>
      'The server already holds all the groups it takes. Nothing was sent.',
    TurnOnProblem.noServer =>
      'Cannot reach the sync server. Nothing was sent: check the connection '
          'and try again.',
    TurnOnProblem.other =>
      'The sync server refused. Nothing was sent; try again later.',
  };

  Future<void> _turnOn() async {
    final pass = _pass.text.trim();
    if (pass.isEmpty || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final code = await widget.devices.turnOn(pass);
      if (mounted) Navigator.of(context).pop(code);
    } on TurnOnFailed catch (failed) {
      if (mounted) setState(() => _error = problemText(failed.problem));
    } on Object {
      if (mounted) {
        setState(() => _error = problemText(TurnOnProblem.other));
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return AlertDialog(
      key: const ValueKey('devices-turn-on'),
      title: const Text('Turn on syncing'),
      content: SizedBox(
        width: 464,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Type the server pass from your password manager. It keeps '
              'strangers off your sync server and is needed only here, once. '
              'Your phone joins later by scanning a code from this PC, '
              'without it.',
              style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('devices-pass'),
              controller: _pass,
              obscureText: !_shown,
              autofocus: true,
              readOnly: _working,
              decoration: InputDecoration(
                labelText: 'Server pass',
                errorText: _error,
                errorMaxLines: 3,
                suffixIcon: IconButton(
                  tooltip: _shown ? 'Hide the pass' : 'Show the pass',
                  icon: Icon(
                    _shown
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                  ),
                  onPressed: () => setState(() => _shown = !_shown),
                ),
              ),
              onSubmitted: (_) => _turnOn(),
            ),
            if (_working)
              const Padding(
                padding: EdgeInsets.only(top: 14),
                child: LinearProgressIndicator(),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _working ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('devices-turn-on-confirm'),
          onPressed: _working ? null : _turnOn,
          child: const Text('Turn on'),
        ),
      ],
    );
  }
}

/// The recovery code, shown once (after Turn on and after New code).
Future<void> showRecoveryCode(
  BuildContext context,
  String code,
) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (context) {
    final colors = OwnColors.of(context);
    return AlertDialog(
      key: const ValueKey('devices-recovery-code'),
      title: const Text('Save your recovery code'),
      content: SizedBox(
        width: 464,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'If every device is ever lost, this code is the only way '
              'to open your synced data again. Save it in your password '
              'manager now: it is shown only this once.',
              style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.raised,
                borderRadius: BorderRadius.circular(12),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SelectableText(
                  code,
                  key: const ValueKey('devices-code-text'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontFamilyFallback: ['Cascadia Mono', 'monospace'],
                    fontSize: 20,
                    letterSpacing: 1,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('devices-code-copy'),
          onPressed: () {
            unawaited(Clipboard.setData(ClipboardData(text: code)));
            ScaffoldMessenger.maybeOf(context)
                ?.showSnackBar(const SnackBar(content: Text('Code copied')));
          },
          child: const Text('Copy'),
        ),
        FilledButton(
          key: const ValueKey('devices-code-saved'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('I saved it'),
        ),
      ],
    );
  },
);

// ---------------------------------------------------------- Add a device

/// Add a device (mock-up Main-r4 "qr"): a QR for 10 minutes; when the
/// other device scanned it, "NAME was added".
Future<void> showAddDevice(
  BuildContext context,
  DevicesController devices, {
  required bool phone,
}) async {
  final added = await showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _AddDeviceDialog(devices: devices, phone: phone),
  );
  if (added == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('devices-added'),
      title: Text('$added was added'),
      content: SizedBox(
        width: 420,
        child: Text(
          'It is getting your history, favorites and Stacks from the server '
          'now. It needs its own VK login for the songs; it does not get this '
          "${deviceWord(phone: phone)}'s.",
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

/// For the agent's real check (integration_test/sync_pc_live_test.dart):
/// gets the text of each QR code Add a device shows, so the emulator, which
/// has no camera pointed at this screen, can join with it.
@visibleForTesting
void Function(String qrText)? qrShownHook;

/// For the real check: gets the text Copy as text put on the clipboard
/// (the PC test pastes it).
@visibleForTesting
void Function(String text)? codeCopiedHook;

/// For the real check on the emulator: stands in for the camera on Scan
/// a code (the joining itself stays real).
@visibleForTesting
Widget Function(void Function(String text) found)? scanCameraHook;

class _AddDeviceDialog extends StatefulWidget {
  const _AddDeviceDialog({required this.devices, required this.phone});

  final DevicesController devices;
  final bool phone;

  @override
  State<_AddDeviceDialog> createState() => _AddDeviceDialogState();
}

class _AddDeviceDialogState extends State<_AddDeviceDialog> {
  ShowingPairing? _showing;
  String? _error;
  bool _expired = false;
  Timer? _expiry;

  /// The code was copied as text: the joining device is confirmed first.
  bool _copied = false;

  /// The open "Add NAME?" dialog, closed as a no when the code expires or
  /// the time to answer is over.
  Route<Object?>? _asking;

  void _closeAsking() {
    final route = _asking;
    _asking = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  Future<void> _copy() async {
    final showing = _showing;
    if (showing == null) return;
    await Clipboard.setData(ClipboardData(text: showing.qrText));
    codeCopiedHook?.call(showing.qrText);
    if (mounted) setState(() => _copied = true);
  }

  /// "Add NAME?" with the number the joining device shows; no answer in
  /// [pairConfirmWait] closes it as a no.
  Future<bool> _confirm(String name, String number) async {
    if (!_copied) return true;
    if (!mounted) return false;
    final timer = Timer(pairConfirmWait, _closeAsking);
    try {
      final yes = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          _asking = ModalRoute.of(context);
          return ConfirmJoinView(
            name: name,
            number: number,
            phone: widget.phone,
            onAnswer: (yes) => Navigator.of(context).pop(yes),
          );
        },
      );
      return yes ?? false;
    } finally {
      timer.cancel();
      _asking = null;
    }
  }

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    setState(() {
      _showing = null;
      _error = null;
      _expired = false;
      _copied = false;
    });
    try {
      final showing = await widget.devices.addDevice();
      if (!mounted) {
        showing.cancel();
        return;
      }
      setState(() => _showing = showing);
      qrShownHook?.call(showing.qrText);
      final left = showing.expiresMs - DateTime.now().millisecondsSinceEpoch;
      _expiry?.cancel();
      _expiry = Timer(Duration(milliseconds: left.clamp(0, 600000)), () {
        if (mounted && identical(_showing, showing)) {
          showing.cancel();
          _closeAsking();
          setState(() => _expired = true);
        }
      });
      final name = await widget.devices.finishPairing(
        showing,
        confirm: _confirm,
      );
      if (!mounted || !identical(_showing, showing)) return;
      if (name != null) {
        Navigator.of(context).pop(name);
      } else if (!_expired) {
        setState(() => _expired = true);
      }
    } on Object {
      if (mounted) {
        setState(
          () => _error =
              'Cannot reach the sync server. Check the connection and try '
              'again.',
        );
      }
    }
  }

  @override
  void dispose() {
    _expiry?.cancel();
    _showing?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AddDeviceView(
    qrText: _showing?.qrText,
    expired: _expired,
    error: _error,
    phone: widget.phone,
    onAgain: _open,
    onCancel: () => Navigator.of(context).pop(),
    copied: _copied,
    onCopy: () => unawaited(_copy()),
  );
}

/// "Add PC (Windows)?" (mock-up Phone-r5 "PC asks to join"): a device used
/// the code copied as text; the user compares the number it shows.
class ConfirmJoinView extends StatelessWidget {
  const ConfirmJoinView({
    super.key,
    required this.name,
    required this.number,
    required this.phone,
    required this.onAnswer,
  });

  final String name;
  final String number;
  final bool phone;
  final void Function(bool yes) onAnswer;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return AlertDialog(
      key: const ValueKey('devices-confirm-join'),
      title: Text('Add $name?'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'A device used the code you copied. Check that it shows the '
              'same number:',
              style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
            ),
            const SizedBox(height: 14),
            Center(child: CheckNumberBox(number: number)),
            const SizedBox(height: 14),
            Text(
              'Different number, or not your device? Refuse: it gets nothing, '
              'and the code stops working.',
              style: TextStyle(fontSize: 13, height: 1.5, color: colors.dim),
            ),
          ],
        ),
      ),
      actions: [
        OutlinedButton(
          key: const ValueKey('devices-confirm-refuse'),
          style: OutlinedButton.styleFrom(
            foregroundColor: statusError(context),
          ),
          onPressed: () => onAnswer(false),
          child: const Text('Refuse'),
        ),
        FilledButton(
          key: const ValueKey('devices-confirm-add'),
          onPressed: () => onAnswer(true),
          child: const Text('Add'),
        ),
      ],
    );
  }
}

/// The 4-digit check number, large, in its box.
class CheckNumberBox extends StatelessWidget {
  const CheckNumberBox({super.key, required this.number});

  final String number;

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('devices-check-number'),
    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
    decoration: BoxDecoration(
      color: OwnColors.of(context).raised,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      number,
      style: const TextStyle(
        fontSize: 36,
        fontWeight: FontWeight.w700,
        letterSpacing: 10,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
  );
}

/// The look of Add a device: the QR of [qrText] (a spinner while null), or
/// why there is none ([expired], [error]).
class AddDeviceView extends StatelessWidget {
  const AddDeviceView({
    super.key,
    required this.qrText,
    required this.expired,
    required this.error,
    required this.phone,
    required this.onAgain,
    required this.onCancel,
    this.copied = false,
    this.onCopy,
  });

  final String? qrText;
  final bool expired;
  final String? error;
  final bool phone;
  final VoidCallback onAgain;
  final VoidCallback onCancel;

  /// Copy as text was pressed (plan 15 E2, mock-up Phone-r5 / PC-add-r5).
  final bool copied;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final qrText = this.qrText;
    final Widget code;
    if (error != null) {
      code = Center(
        child: Icon(Icons.cloud_off_outlined, size: 48, color: colors.dim),
      );
    } else if (expired) {
      code = Center(
        child: Icon(Icons.timer_off_outlined, size: 48, color: colors.dim),
      );
    } else if (qrText == null) {
      code = const Center(child: CircularProgressIndicator());
    } else {
      code = Container(
        color: Colors.white,
        padding: const EdgeInsets.all(8),
        child: QrImageView(
          key: const ValueKey('devices-qr'),
          data: qrText,
          padding: EdgeInsets.zero,
          backgroundColor: Colors.white,
          eyeStyle: const QrEyeStyle(
            eyeShape: QrEyeShape.square,
            color: Color(0xFF151821),
          ),
          dataModuleStyle: const QrDataModuleStyle(
            dataModuleShape: QrDataModuleShape.square,
            color: Color(0xFF151821),
          ),
        ),
      );
    }
    const bold = TextStyle(fontWeight: FontWeight.w700);
    final where = Text.rich(
      TextSpan(
        children: [
          const TextSpan(text: 'A phone: ', style: bold),
          const TextSpan(text: 'Settings › Your devices › Scan a code.\n'),
          TextSpan(text: phone ? 'A PC: ' : 'Another PC: ', style: bold),
          TextSpan(
            text: phone
                ? 'copy this code as text, send it to the PC your own way (a '
                      'message to yourself works), then on the PC: Settings › '
                      'Your devices › Paste a code.'
                : 'copy this code as text and send it there your own way, '
                      'then Settings › Your devices › Paste a code.',
          ),
        ],
      ),
      style: const TextStyle(fontSize: 14, height: 1.5),
    );
    final showing = qrText != null && !expired && error == null;
    final ok = statusOk(context);
    final text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (error != null || expired)
          Text(
            error ?? 'The code expired. Make a new one to add a device.',
            style: const TextStyle(fontSize: 14, height: 1.5),
          )
        else
          where,
        const SizedBox(height: 12),
        if (onCopy != null)
          OutlinedButton.icon(
            key: const ValueKey('devices-copy-code'),
            style: copied
                ? OutlinedButton.styleFrom(
                    foregroundColor: ok,
                    side: BorderSide(color: ok),
                  )
                : null,
            onPressed: showing ? onCopy : null,
            icon: Icon(copied ? Icons.check : Icons.copy_outlined, size: 18),
            label: Text(copied ? 'Copied' : 'Copy as text'),
          ),
        const SizedBox(height: 10),
        Text(
          copied && showing
              ? 'Copied. Paste it on the PC within 10 minutes. Before the PC '
                    'gets anything, this ${deviceWord(phone: phone)} asks you '
                    'to confirm it.'
              : 'The code works for 10 minutes and for one device. The key '
                    'goes from this ${deviceWord(phone: phone)} to the other '
                    'device, never through the server.',
          style: TextStyle(fontSize: 13, height: 1.5, color: colors.dim),
        ),
      ],
    );
    final box = SizedBox(width: 186, height: 186, child: code);
    return AlertDialog(
      key: const ValueKey('devices-add'),
      title: const Text('Add a device'),
      content: SizedBox(
        width: 464,
        child: phone
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [box, const SizedBox(height: 16), text],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  box,
                  const SizedBox(width: 24),
                  Expanded(child: text),
                ],
              ),
      ),
      actions: [
        if (expired || error != null)
          TextButton(
            key: const ValueKey('devices-add-again'),
            onPressed: onAgain,
            child: const Text('New code'),
          ),
        TextButton(
          key: const ValueKey('devices-add-cancel'),
          onPressed: onCancel,
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

// ------------------------------------------------- Paste a code (a PC)

/// Paste a code (mock-up PC-join-r5): a PC with sync off joins with the
/// text another device copied in Add a device (plan 15 E2): it has no
/// camera for the QR. While the other device asks its user, both show the
/// same number; then the library comes, as on the phone's joining page.
Future<void> showPasteCode(BuildContext context, DevicesController devices) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _PasteCodeDialog(devices: devices),
    );

enum _PasteStep { paste, waiting, joined, failed }

class _PasteCodeDialog extends StatefulWidget {
  const _PasteCodeDialog({required this.devices});

  final DevicesController devices;

  @override
  State<_PasteCodeDialog> createState() => _PasteCodeDialogState();
}

class _PasteCodeDialogState extends State<_PasteCodeDialog> {
  final _code = TextEditingController();
  var _step = _PasteStep.paste;
  String? _note;
  String? _error;
  String? _number;
  bool _done = false;
  bool _joinedFirst = false;

  @override
  void initState() {
    super.initState();
    unawaited(_fromClipboard(opening: true));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  /// A code on the clipboard fills the field: when the dialog opens only if
  /// it is one, on Paste whatever is there.
  Future<void> _fromClipboard({required bool opening}) async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (!mounted || text == null || text.isEmpty) return;
    final isCode = text.startsWith(pairPrefix);
    if (opening && !isCode) return;
    setState(() {
      _code.text = text;
      _error = null;
      _note = opening
          ? 'There was a code on the clipboard, so it is filled in.'
          : null;
    });
  }

  Future<void> _join() async {
    final text = _code.text.trim();
    if (text.isEmpty) return;
    if (PairCode.parse(text) == null) {
      setState(
        () => _error =
            'That is not an Ownsemble code. On the phone: Settings › Your '
            'devices › Add a device › Copy as text.',
      );
      return;
    }
    setState(() {
      _step = _PasteStep.waiting;
      _number = null;
      _error = null;
    });
    try {
      await widget.devices.joinByQr(
        text,
        onNumber: (number) {
          if (mounted) setState(() => _number = number);
        },
        onJoined: () {
          if (mounted) setState(() => _step = _PasteStep.joined);
        },
      );
      if (mounted) setState(() => _done = true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        // Let in, but the start after it failed: the group has this PC.
        _joinedFirst = _step == _PasteStep.joined;
        _step = _PasteStep.failed;
        _error = flowProblemText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final dim = TextStyle(fontSize: 14, height: 1.5, color: colors.dim);
    final close = Navigator.of(context).pop;
    switch (_step) {
      case _PasteStep.paste:
        return AlertDialog(
          key: const ValueKey('devices-paste'),
          title: const Text('Join with a code from your other device'),
          content: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: 'On the phone: '),
                      TextSpan(
                        text:
                            'Settings › Your devices › Add a device › Copy as '
                            'text',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(
                        text:
                            '. Send it to this PC your own way, then paste it '
                            'here.',
                      ),
                    ],
                  ),
                  style: TextStyle(fontSize: 14, height: 1.5),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Code',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    OutlinedButton(
                      key: const ValueKey('devices-paste-clipboard'),
                      onPressed: () =>
                          unawaited(_fromClipboard(opening: false)),
                      child: const Text('Paste'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const ValueKey('devices-paste-field'),
                  controller: _code,
                  minLines: 3,
                  maxLines: 3,
                  onChanged: (_) => setState(() {
                    _note = null;
                    _error = null;
                  }),
                  autocorrect: false,
                  enableSuggestions: false,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontFamilyFallback: ['Cascadia Mono', 'monospace'],
                    fontSize: 13,
                    height: 1.45,
                  ),
                  decoration: InputDecoration(
                    hintText: '${pairPrefix}...',
                    filled: true,
                    fillColor: colors.raised,
                    border: const OutlineInputBorder(),
                    errorText: _error,
                    errorMaxLines: 3,
                  ),
                ),
                if (_note case final note?) ...[
                  const SizedBox(height: 8),
                  Text(note, style: dim.copyWith(fontSize: 13)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: close, child: const Text('Cancel')),
            FilledButton(
              key: const ValueKey('devices-paste-join'),
              onPressed: _code.text.trim().isEmpty ? null : _join,
              child: const Text('Join'),
            ),
          ],
        );
      case _PasteStep.waiting:
        final number = _number;
        return AlertDialog(
          key: const ValueKey('devices-paste-waiting'),
          title: const Text('Confirm on your phone'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Your phone now asks "Add ${widget.devices.deviceName}?". '
                  'Check that it shows this number, then tap Add there.',
                  style: dim,
                ),
                const SizedBox(height: 16),
                Center(
                  child: number == null
                      ? const SizedBox(
                          height: 64,
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : CheckNumberBox(number: number),
                ),
                const SizedBox(height: 16),
                Text(
                  'Waiting for the phone... up to '
                  '${pairConfirmJoinWait.inMinutes} minutes',
                  style: dim.copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
        );
      case _PasteStep.joined:
        return AlertDialog(
          key: const ValueKey('devices-paste-joined'),
          title: Text(_done ? 'Your library is here' : 'This PC joined'),
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _done
                      ? 'New changes from your other devices follow by '
                            'themselves.'
                      : 'Getting your history, favorites and Stacks from the '
                            'server, decrypted on this PC. You can use the app '
                            'meanwhile.',
                  style: dim,
                ),
                const SizedBox(height: 18),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    minHeight: 6,
                    value: _done ? 1 : null,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              key: const ValueKey('devices-paste-ok'),
              onPressed: close,
              child: const Text('OK'),
            ),
          ],
        );
      case _PasteStep.failed:
        return AlertDialog(
          key: const ValueKey('devices-paste-failed'),
          title: Text(
            _joinedFirst
                ? 'Joined, but sync did not start'
                : 'PC was not added',
          ),
          content: SizedBox(
            width: 440,
            child: Text(
              _error ?? '',
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: statusError(context),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: close, child: const Text('Close')),
            FilledButton(
              key: const ValueKey('devices-paste-again'),
              onPressed: () => setState(() {
                _step = _PasteStep.paste;
                _error = null;
                _note = null;
                _code.clear();
              }),
              child: const Text('Paste another code'),
            ),
          ],
        );
    }
  }
}

// --------------------------------------------------- the phone's pages

/// Text for a failed join or recovery.
String flowProblemText(Object error) => switch (error) {
  FlowFailed(problem: FlowProblem.notACode) =>
    'That is not an Ownsemble code. On the other device: Settings › Your '
        'devices › Add a device.',
  FlowFailed(problem: FlowProblem.expired) =>
    'That code expired or was used. Make a new one with Add a device.',
  FlowFailed(problem: FlowProblem.noGroup) =>
    'No synced data has this code. A newer code may have replaced it.',
  FlowFailed(problem: FlowProblem.noServer) =>
    'Cannot reach the sync server. Check the connection and try again.',
  FlowFailed(problem: FlowProblem.refused) =>
    'The code did not check out. Make a new one and try again.',
  FlowFailed(problem: FlowProblem.declined) =>
    'The other device refused this one. Nothing was shared with it.',
  FlowFailed(problem: FlowProblem.taken) =>
    'Someone else used this code first. If your other device asks "Add '
        '...?", tap Refuse there, then make a new code.',
  RecoveryCodeError(problem: CodeProblem.neverInCode, :final character) =>
    '"$character" is never in a code: 0 and 1 are not used, nor I and O.',
  RecoveryCodeError(problem: CodeProblem.notInCode, :final character) =>
    '"$character" is not in a code.',
  RecoveryCodeError(problem: CodeProblem.length) =>
    'A code has 24 letters and digits in 6 groups of 4.',
  _ => 'Something went wrong. Try again.',
};

/// Scan a code (mock-up Phone-r4 "scan"): the camera; a found code
/// joins the group, then Getting your library shows.
class ScanCodePage extends StatefulWidget {
  const ScanCodePage({super.key, required this.devices, this.camera});

  final DevicesController devices;

  /// The camera view; the phone's own when null (a test gives another).
  final Widget Function(void Function(String text) found)? camera;

  @override
  State<ScanCodePage> createState() => _ScanCodePageState();
}

class _ScanCodePageState extends State<ScanCodePage> {
  bool _joining = false;
  String? _error;

  Future<void> _found(String text) async {
    if (_joining) return;
    setState(() {
      _joining = true;
      _error = null;
    });
    final navigator = Navigator.of(context);
    unawaited(
      navigator.pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => JoiningPage(
            devices: widget.devices,
            join: (onNumber) =>
                widget.devices.joinByQr(text, onNumber: onNumber),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final camera =
        widget.camera?.call(_found) ??
        scanCameraHook?.call(_found) ??
        MobileScanner(
          onDetect: (capture) {
            for (final code in capture.barcodes) {
              final text = code.rawValue;
              if (text != null && text.isNotEmpty) {
                unawaited(_found(text));
                return;
              }
            }
          },
          errorBuilder: (context, error) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                error.errorCode == MobileScannerErrorCode.permissionDenied
                    ? 'Ownsemble may not use the camera. Allow it in the '
                          "phone's settings for Ownsemble, then try again."
                    : 'The camera does not start.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFECEEF3)),
              ),
            ),
          ),
        );
    return Scaffold(
      key: const ValueKey('devices-scan'),
      backgroundColor: const Color(0xFF08090C),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: const Color(0xFFECEEF3),
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: Column(
            children: [
              const SizedBox(height: 48),
              Container(
                width: 250,
                height: 250,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: const Color(0xFFA594FF), width: 3),
                  color: const Color(0xFF14161C),
                ),
                child: camera,
              ),
              const SizedBox(height: 34),
              const Text(
                'Point at the code on your other device',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFECEEF3),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _error ??
                    'On the other device: Settings › Your devices › Add a '
                        'device',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: Color(0xFFA2A8B6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Getting your library (mock-up Phone-r4 "joining"): runs [join] (the
/// join and the first round, which brings the library) and says how it
/// went. The app can be used meanwhile.
class JoiningPage extends StatefulWidget {
  const JoiningPage({super.key, required this.devices, required this.join});

  final DevicesController devices;

  /// Joins; gets the check number to show if the other device asks its
  /// user to compare it (its code was also copied as text, plan 15 E2).
  final Future<void> Function(void Function(String number) onNumber) join;

  @override
  State<JoiningPage> createState() => _JoiningPageState();
}

class _JoiningPageState extends State<JoiningPage> {
  bool _done = false;

  /// The check number, shown when the welcome is slow to come: the other
  /// device then asks its user to compare it.
  String? _number;
  bool _slow = false;
  Timer? _slowTimer;

  @override
  void dispose() {
    _slowTimer?.cancel();
    super.dispose();
  }

  /// Whether the first round brought everything (not offline part way).
  bool _complete = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    // Out of initState first: the join may report its number at once.
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    try {
      _slowTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _slow = true);
      });
      await widget.join((number) {
        if (mounted) setState(() => _number = number);
      });
      _slowTimer?.cancel();
      final state = widget.devices.last?.state;
      if (mounted) {
        setState(() {
          _done = true;
          _complete = state == SyncState.upToDate || state == SyncState.behind;
        });
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = flowProblemText(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final last = widget.devices.last;
    return Scaffold(
      key: const ValueKey('devices-joining'),
      backgroundColor: colors.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 90, 28, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _error != null
                    ? 'Could not join'
                    : _done && _complete
                    ? 'Your library is here'
                    : _done
                    ? 'Joined'
                    : 'Getting your library',
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _error ??
                    (_done && _complete
                        ? '${groupedCount(last?.received ?? 0)} changes '
                              'arrived from your '
                              'other devices. New ones follow by themselves.'
                        : _done
                        ? 'This phone is one of your devices now. Your '
                              'library comes as soon as the sync server can '
                              'be reached; you can use the app meanwhile.'
                        : 'From the server, decrypted on this phone. You can '
                              'use the app meanwhile.'),
                style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
              ),
              if (_error == null && !_done && _slow && _number != null) ...[
                const SizedBox(height: 16),
                Text(
                  'If the other device asks "Add ...?", check that it shows '
                  'this number:',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: colors.dim,
                  ),
                ),
                const SizedBox(height: 10),
                Center(child: CheckNumberBox(number: _number!)),
              ],
              const SizedBox(height: 20),
              if (_error == null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    minHeight: 6,
                    value: _done && _complete ? 1 : (_done ? 0 : null),
                  ),
                ),
              const SizedBox(height: 28),
              OutlinedButton(
                key: const ValueKey('devices-joining-go'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(_error != null ? 'Back' : 'Go to the library'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Recovery code (mock-up Phone-r4 "recovery"): the typed code finds the
/// group; this device joins it, then Your old devices lists the others.
class RecoveryCodePage extends StatefulWidget {
  const RecoveryCodePage({super.key, required this.devices});

  final DevicesController devices;

  @override
  State<RecoveryCodePage> createState() => _RecoveryCodePageState();
}

class _RecoveryCodePageState extends State<RecoveryCodePage> {
  final _code = TextEditingController();
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _next() async {
    final typed = _code.text;
    if (typed.trim().isEmpty || _working) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final found = await widget.devices.findRecovery(typed);
      // Joins first, so the old devices' names and last changes are here
      // for the next page, and their `last` is what this device holds.
      await widget.devices.recover(found, typed);
      if (!mounted) return;
      final navigator = Navigator.of(context);
      unawaited(
        navigator.pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) =>
                OldDevicesPage(devices: widget.devices, old: found.oldDevices),
          ),
        ),
      );
    } on Object catch (error) {
      if (mounted) setState(() => _error = flowProblemText(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final page = Scaffold(
      key: const ValueKey('devices-recovery'),
      backgroundColor: colors.bg,
      appBar: AppBar(
        backgroundColor: colors.bg,
        title: const Text(
          'Recovery code',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          children: [
            Text(
              'For when no other device is left. Type the code you saved when '
              'sync was turned on.',
              style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('devices-recovery-field'),
              controller: _code,
              autofocus: true,
              readOnly: _working,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 17,
                letterSpacing: 0.5,
              ),
              decoration: InputDecoration(
                labelText: 'Code',
                hintText: 'XXXX-XXXX-XXXX-XXXX-XXXX-XXXX',
                errorText: _error,
                errorMaxLines: 3,
              ),
              onSubmitted: (_) => _next(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('devices-recovery-next'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: _working ? null : _next,
              child: _working
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Next'),
            ),
            const SizedBox(height: 14),
            Text(
              'This phone then joins as a new device.',
              style: TextStyle(fontSize: 13, height: 1.5, color: colors.dim),
            ),
          ],
        ),
      ),
    );
    // Back while the phone joins would skip Your old devices: the old
    // devices would stay in the group without a word.
    return PopScope(canPop: !_working, child: page);
  }
}

/// Your old devices (mock-up Phone-r4 "old devices"): every device the
/// code's data listed, ticked for removal by default (user, 2026-12-08).
class OldDevicesPage extends StatefulWidget {
  const OldDevicesPage({super.key, required this.devices, required this.old});

  final DevicesController devices;

  /// The device ids the group listed before this device joined.
  final List<String> old;

  @override
  State<OldDevicesPage> createState() => _OldDevicesPageState();
}

class _OldDevicesPageState extends State<OldDevicesPage> {
  late final Set<String> _ticked = {...widget.old};
  bool _working = false;
  String? _error;

  Future<void> _open() async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.devices.removeDevices(_ticked);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (error) {
      if (mounted) setState(() => _error = flowProblemText(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final names = widget.devices.deviceNames();
    final seen = widget.devices.deviceLastSeen();
    final now = DateTime.now();
    final removed = _ticked.length;
    final hint = removed == widget.old.length
        ? 'Still have one of them? It can join again later: Add a device on '
              'this phone shows a code to scan.'
        : removed == 0
        ? 'Nothing is removed. Unticked devices stay listed until you remove '
              'them. Untick only a device you still have and trust.'
        : 'Unticked devices stay listed until you remove them. Untick only a '
              'device you still have and trust.';
    // Only the button leaves (the old devices are removed then), or Back
    // after a removal failed, which the error says.
    return PopScope(
      canPop: _error != null,
      child: _page(context, colors, names, seen, now, removed, hint),
    );
  }

  Widget _page(
    BuildContext context,
    OwnColors colors,
    Map<String, String> names,
    Map<String, int> seen,
    DateTime now,
    int removed,
    String hint,
  ) {
    return Scaffold(
      key: const ValueKey('devices-old'),
      backgroundColor: colors.bg,
      appBar: AppBar(
        backgroundColor: colors.bg,
        automaticallyImplyLeading: false,
        title: const Text(
          'Your old devices',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          children: [
            Text(
              'The code is right. These devices synced your data before. '
              'Ticked ones are removed, so a lost or stolen one can never '
              'sync again.',
              style: TextStyle(fontSize: 14, height: 1.5, color: colors.dim),
            ),
            const SizedBox(height: 14),
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.symmetric(
                  horizontal: BorderSide(color: colors.line),
                ),
              ),
              child: Column(
                children: [
                  for (final device in widget.old)
                    CheckboxListTile(
                      key: ValueKey('devices-old-$device'),
                      contentPadding: EdgeInsets.zero,
                      value: _ticked.contains(device),
                      onChanged: _working
                          ? null
                          : (on) => setState(
                              () => on == true
                                  ? _ticked.add(device)
                                  : _ticked.remove(device),
                            ),
                      secondary: Icon(
                        deviceIcon(names[device] ?? ''),
                        color: colors.dim,
                      ),
                      title: Text(names[device] ?? 'Device'),
                      subtitle: Text(switch (seen[device]) {
                        final ms? => 'Last synced ${agoText(ms, now)}',
                        null => 'Never synced a change',
                      }),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _error ?? hint,
              style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: _error != null ? statusError(context) : colors.dim,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('devices-old-open'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: _working ? null : _open,
              child: _working
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      removed == 0
                          ? 'Open my data'
                          : 'Remove $removed and open my data',
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------- Continue bar

/// What another device plays that this one could go on with.
class ContinueOffer {
  const ContinueOffer({
    required this.device,
    required this.deviceName,
    required this.track,
    required this.queue,
    required this.position,
    required this.atMs,
  });

  final String device;

  /// "PC", "Redmi Note 14 Pro": the name without its "(Windows)".
  final String deviceName;
  final Track track;

  /// The other device's list, as songs of this library, and the song's
  /// place in it; read when Continue is pressed (up to 500 look-ups).
  final ({List<Track> list, int index}) Function() queue;

  /// Where the song is now on the other device (counted on while it plays).
  final Duration position;
  final int atMs;
}

/// How long a message from another device is offered.
const continueOfferFor = Duration(hours: 12);

/// The newest offer from [devices], or null: none, too old, a song this
/// library cannot play, or the song that plays here already.
ContinueOffer? continueOffer(
  DevicesController devices, {
  required Track? Function(String songKey) trackOf,
  required Track? playingHere,
  required DateTime now,
}) {
  ({String device, NowPlaying now})? newest;
  for (final seen in devices.othersPlaying) {
    if (newest == null || seen.now.atMs > newest.now.atMs) newest = seen;
  }
  if (newest == null) return null;
  final message = newest.now;
  final age = now.millisecondsSinceEpoch - message.atMs;
  if (age > continueOfferFor.inMilliseconds) return null;
  final track = trackOf(message.song);
  if (track == null) return null;
  if (playingHere != null && songKeyOfTrack(playingHere) == message.song) {
    return null;
  }
  ({List<Track> list, int index}) queue() {
    final list = <Track>[];
    var index = -1;
    // Where the songs after the message's list place start in [list].
    var afterStart = -1;
    for (var i = 0; i < message.queue.length; i++) {
      final song = trackOf(message.queue[i]);
      if (song == null) continue;
      if (i > message.index && afterStart < 0) afterStart = list.length;
      if (i == message.index) index = list.length;
      list.add(song);
    }
    // The song is a queued one, or its list place is gone here: it plays
    // first, then the list songs after that place.
    if (index < 0 || list[index].id != track.id) {
      final after = index >= 0
          ? list.sublist(index + 1)
          : afterStart >= 0
          ? list.sublist(afterStart)
          : const <Track>[];
      return (list: [track, ...after], index: 0);
    }
    return (list: list, index: index);
  }

  var positionMs = message.positionMs + (message.playing ? age : 0);
  final lengthMs = track.durationSec * 1000;
  if (lengthMs > 0 && positionMs > lengthMs - 5000) {
    positionMs = (lengthMs - 5000).clamp(0, lengthMs);
  }
  final name = devices.deviceNames()[newest.device] ?? 'other device';
  final cut = name.indexOf(' (');
  return ContinueOffer(
    device: newest.device,
    deviceName: cut > 0 ? name.substring(0, cut) : name,
    track: track,
    queue: queue,
    position: Duration(milliseconds: positionMs),
    atMs: message.atMs,
  );
}

/// "Iris on PC, at 2:31 [Continue] [x]" above the player (mock-up
/// Continue-bar-r3, chosen 2026-12-07). Dismissed, it stays away until the
/// other device plays something new.
class ContinueBar extends StatefulWidget {
  const ContinueBar({
    super.key,
    required this.devices,
    required this.playback,
    required this.trackOf,
  });

  final DevicesController devices;
  final PlaybackController playback;
  final Track? Function(String songKey) trackOf;

  @override
  State<ContinueBar> createState() => _ContinueBarState();
}

class _ContinueBarState extends State<ContinueBar> {
  /// The message dismissed: device and its time.
  (String, int)? _dismissed;

  /// The message continued: hidden until the other device plays on.
  (String, int)? _taken;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.devices, widget.playback]),
    builder: (context, _) {
      final offer = continueOffer(
        widget.devices,
        trackOf: widget.trackOf,
        playingHere: widget.playback.player.playing.value
            ? widget.playback.player.current
            : null,
        now: DateTime.now(),
      );
      if (offer == null ||
          _dismissed == (offer.device, offer.atMs) ||
          _taken == (offer.device, offer.atMs)) {
        return const SizedBox.shrink();
      }
      final colors = OwnColors.of(context);
      return Padding(
        key: const ValueKey('devices-continue'),
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
        child: Container(
          height: 52,
          padding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
          decoration: BoxDecoration(
            color: colors.accentBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.devices_outlined, size: 18, color: colors.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: offer.track.title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      TextSpan(
                        text:
                            ' on ${offer.deviceName}, at '
                            '${clockText(offer.position.inSeconds)}',
                        style: TextStyle(color: colors.dim),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('devices-continue-play'),
                onPressed: () {
                  setState(() => _taken = (offer.device, offer.atMs));
                  final (:list, :index) = offer.queue();
                  unawaited(
                    widget.playback.continueAt(list, index, offer.position),
                  );
                },
                child: const Text('Continue'),
              ),
              IconButton(
                key: const ValueKey('devices-continue-dismiss'),
                tooltip: 'Dismiss',
                icon: Icon(Icons.close, size: 18, color: colors.dim),
                onPressed: () =>
                    setState(() => _dismissed = (offer.device, offer.atMs)),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// The PC's bottom-bar status (mock-up Main-r4): an icon and a few words;
/// a click opens Settings.
class DevicesStatusChip extends StatelessWidget {
  const DevicesStatusChip({
    super.key,
    required this.devices,
    this.onOpenSettings,
  });

  final DevicesController devices;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: devices,
    builder: (context, _) {
      if (!devices.on && !devices.rolledBack && !devices.unreadable) {
        return const SizedBox.shrink();
      }
      final status = devicesStatus(devices, phone: false);
      final color = status.tone == StatusTone.ok
          ? OwnColors.of(context).dim
          : status.color(context);
      return Tooltip(
        message: '${status.title}\n${status.hint}',
        child: TextButton.icon(
          key: const ValueKey('devices-status-chip'),
          style: TextButton.styleFrom(
            foregroundColor: color,
            textStyle: const TextStyle(fontFamily: appFontFamily, fontSize: 13),
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: onOpenSettings,
          icon: devices.busy
              ? SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.6,
                    color: color,
                  ),
                )
              : const Icon(Icons.devices_outlined, size: 15),
          label: Text(status.bar),
        ),
      );
    },
  );
}
