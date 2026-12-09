part of 'settings_page.dart';

// Settings > Your devices (plan 15 E1f, mock-ups Main-r4 and Phone-r4):
// off, the PC turns sync on with the server pass and the phone scans the
// PC's code or types a recovery code; on, the status, the devices, the
// recovery code and Stop.

extension _DevicesSection on _SettingsPageState {
  _Section? _devices(BuildContext context) {
    final devices = widget.devices;
    if (devices == null) return null;
    final phone = widget._offered.phoneLayout;
    final word = deviceWord(phone: phone);
    final colors = OwnColors.of(context);
    if (!devices.loaded) {
      // Nothing to press until the identity is read: a Turn on now would
      // replace a kept one.
      return _Section(
        title: 'Your devices',
        rows: [
          _SettingRow(
            key: const ValueKey('devices-loading'),
            label: 'Reading...',
            hint: 'Sync with your other devices',
            control: null,
          ),
        ],
      );
    }
    if (!devices.on && !devices.rolledBack && !devices.unreadable) {
      const what =
          'History and stats, favorites, Stacks, lyrics work and what is '
          'playing, between your devices. Encrypted on each device: the '
          'server cannot read it. Never logins or audio.';
      if (phone) {
        return _Section(
          title: 'Your devices',
          rows: [
            _SettingRow(
              label: 'Sync with your other devices',
              hint: what,
              words: const ['Scan a code', 'I have a recovery code'],
              below: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('devices-scan-open'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      icon: const Icon(Icons.qr_code_scanner),
                      label: const Text('Scan a code'),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => ScanCodePage(devices: devices),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const ValueKey('devices-recovery-open'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => RecoveryCodePage(devices: devices),
                        ),
                      ),
                      child: const Text('I have a recovery code'),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'First device? Turn it on on your PC: it shows the code '
                      'to scan.',
                      style: TextStyle(fontSize: 13, color: colors.dim),
                    ),
                  ],
                ),
              ),
              control: null,
            ),
          ],
        );
      }
      // A PC joins a group by a code copied on another device (plan 15
      // E2, mock-up PC-join-r5): it has no camera for the QR.
      return _Section(
        title: 'Your devices',
        rows: [
          _SettingRow(
            label: 'Sync with your other devices',
            hint: what,
            words: const ['Turn on', 'Paste a code'],
            below: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Already syncing on your phone? Paste a code from it. First '
                'device? Turn on.',
                style: TextStyle(fontSize: 13, color: colors.dim),
              ),
            ),
            control: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  key: const ValueKey('devices-paste-open'),
                  onPressed: () => showPasteCode(context, devices),
                  child: const Text('Paste a code...'),
                ),
                FilledButton(
                  key: const ValueKey('devices-turn-on-open'),
                  onPressed: () => showTurnOn(context, devices),
                  child: const Text('Turn on'),
                ),
              ],
            ),
          ),
        ],
      );
    }
    final status = devicesStatus(devices, phone: phone);
    final now = widget.clock?.call() ?? DateTime.now();
    final rows = devices.devices();
    final state = devices.last?.state;
    final canChange =
        devices.on &&
        !devices.rolledBack &&
        state != SyncState.removed &&
        state != SyncState.noGroup;
    return _Section(
      title: 'Your devices',
      rows: [
        _SettingRow(
          key: const ValueKey('devices-status'),
          label: status.title,
          hint: status.hint,
          words: const ['Check now'],
          below: null,
          control: canChange
              ? OutlinedButton(
                  key: const ValueKey('devices-check-now'),
                  onPressed: devices.busy
                      ? null
                      : () => unawaited(devices.syncNow()),
                  child: const Text('Check now'),
                )
              : null,
          dot: status.color(context),
        ),
        if (canChange)
          _SettingRow(
            label: 'Devices',
            words: ['Add a device', 'Remove', for (final row in rows) row.name],
            below: Column(
              children: [
                for (final row in rows)
                  Padding(
                    key: ValueKey('devices-row-${row.device}'),
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: colors.raised,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            deviceIcon(row.name),
                            size: 18,
                            color: colors.dim,
                          ),
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                deviceTitle(row),
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                seenText(row, now),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.dim,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!row.isThis)
                          TextButton(
                            key: ValueKey('devices-remove-${row.device}'),
                            onPressed: () =>
                                _removeDevice(context, devices, row),
                            child: Text(
                              'Remove',
                              style: TextStyle(color: colors.dim),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            control: OutlinedButton.icon(
              key: const ValueKey('devices-add-open'),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('Add a device'),
              onPressed: () => showAddDevice(context, devices, phone: phone),
            ),
          ),
        if (canChange)
          _SettingRow(
            label: 'Recovery code',
            hint:
                'For when every device is lost. Shown once, when you turned '
                'this on. Lost it? A new one makes the old one stop working.',
            words: const ['New code'],
            control: OutlinedButton(
              key: const ValueKey('devices-new-code'),
              onPressed: () => _newCode(context, devices),
              child: const Text('New code...'),
            ),
          ),
        _SettingRow(
          label: 'Stop syncing this $word',
          hint:
              'This $word keeps everything it has. Your other devices go on '
              'syncing.',
          words: const ['Stop'],
          control: OutlinedButton(
            key: const ValueKey('devices-stop'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => _stopSyncing(context, devices, word),
            child: const Text('Stop...'),
          ),
        ),
      ],
    );
  }

  Future<void> _removeDevice(
    BuildContext context,
    DevicesController devices,
    DeviceRow row,
  ) async {
    final yes = await confirmDevices(
      context,
      title: 'Remove ${row.name}?',
      text:
          'It stops syncing and can never sync again with its current key. '
          'It keeps what it has. To sync it again later, add it anew with '
          'Add a device.',
      yes: 'Remove',
      danger: true,
      yesKey: const ValueKey('devices-remove-confirm'),
    );
    if (!yes || !context.mounted) return;
    try {
      await devices.removeDevices({row.device});
    } on Object catch (error) {
      if (context.mounted) _devicesMessage(context, flowProblemText(error));
    }
  }

  Future<void> _newCode(BuildContext context, DevicesController devices) async {
    final yes = await confirmDevices(
      context,
      title: 'Make a new recovery code?',
      text:
          'The old code stops working at once. The new one is shown only '
          'once: have your password manager ready.',
      yes: 'Make a new code',
      yesKey: const ValueKey('devices-new-code-confirm'),
    );
    if (!yes || !context.mounted) return;
    // A modal wait while the code is made: the old code stops working at
    // once, so the page must not be left before the new one shows.
    final navigator = Navigator.of(context, rootNavigator: true);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => const PopScope(
          canPop: false,
          child: AlertDialog(
            key: ValueKey('devices-new-code-wait'),
            content: Row(
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 16),
                Text('Making a new code...'),
              ],
            ),
          ),
        ),
      ),
    );
    String? code;
    Object? failure;
    try {
      code = await devices.newCode();
    } on Object catch (error) {
      failure = error;
    }
    navigator.pop();
    if (!navigator.mounted) return;
    if (code != null) {
      await showRecoveryCode(navigator.context, code);
    } else if (failure != null) {
      _devicesMessage(navigator.context, flowProblemText(failure));
    }
  }

  Future<void> _stopSyncing(
    BuildContext context,
    DevicesController devices,
    String word,
  ) async {
    final yes = await confirmDevices(
      context,
      title: 'Stop syncing this $word?',
      text:
          'This $word keeps everything it has and leaves your devices. Your '
          'other devices go on syncing. To sync it again, add it from another '
          'device with Add a device.',
      yes: 'Stop syncing',
      danger: true,
      yesKey: const ValueKey('devices-stop-confirm'),
    );
    if (!yes || !context.mounted) return;
    await devices.stopSyncing();
  }

  void _devicesMessage(BuildContext context, String text) =>
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(text)));
}
