import 'package:flutter/material.dart';

import '../library/library_store.dart';
import 'source_editor.dart';
import 'sync_controller.dart';
import 'sync_status_bar.dart';
import 'theme.dart';
import 'vk_accounts.dart';

/// Opens the list of VK accounts: add one, or rename, recolor, log out of or
/// remove one.
Future<void> showAccountsDialog(
  BuildContext context, {
  required VkAccounts accounts,
  required SyncController sync,
  required SourceEditor? sources,
  VoidCallback? onOpenSettings,
}) => showDialog<void>(
  context: context,
  builder: (context) => Dialog(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480, maxHeight: 520),
      child: ListenableBuilder(
        listenable: Listenable.merge([accounts, sync, ?sources]),
        builder: (context, _) => _AccountList(
          accounts: accounts,
          sync: sync,
          sources: sources,
          onOpenSettings: onOpenSettings,
        ),
      ),
    ),
  ),
);

/// The accounts as a page's part, for the VK accounts page of the phone's
/// Settings (plan 17 B13): the same rows, Merge likely copies and Add VK
/// account, without the dialog's title and Close.
class AccountsPanel extends StatelessWidget {
  const AccountsPanel({
    super.key,
    required this.accounts,
    required this.sync,
    required this.sources,
  });

  final VkAccounts accounts;
  final SyncController sync;
  final SourceEditor? sources;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([accounts, sync, ?sources]),
    builder: (context, _) => _AccountList(
      key: const ValueKey('accounts-panel'),
      accounts: accounts,
      sync: sync,
      sources: sources,
      onOpenSettings: null,
      page: true,
    ),
  );
}

class _AccountList extends StatelessWidget {
  const _AccountList({
    super.key,
    required this.accounts,
    required this.sync,
    required this.sources,
    required this.onOpenSettings,
    this.page = false,
  });

  /// Part of a page ([AccountsPanel]): no title, no Close, and the rows
  /// in the page's own scroll.
  final bool page;

  final VkAccounts accounts;
  final SyncController sync;
  final SourceEditor? sources;

  /// Closes the dialog and opens Settings; no link when null (the dialog
  /// opened from Settings itself).
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final known = [
      for (final source in sync.syncedSources)
        if (!sync.isBeingAdded(source.account)) source,
    ];
    final adding = sync.newAccounts;
    final rows = [
      for (final source in known)
        _AccountRow(
          key: ValueKey('account-${source.id}'),
          source: source,
          accounts: accounts,
          sync: sync,
          sources: sources,
        ),
      for (final added in adding)
        _NewAccountRow(
          key: ValueKey('account-new-${added.account}'),
          added: added,
          accounts: accounts,
        ),
    ];
    return Padding(
      padding: page
          ? const EdgeInsets.fromLTRB(24, 8, 24, 8)
          : const EdgeInsets.fromLTRB(20, 18, 20, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!page) ...[
            const Text(
              'VK accounts',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
          ],
          Text(
            'Each account syncs into one library. A song in several accounts '
            'shows once when VK gives them the very same file.',
            style: TextStyle(fontSize: 13, color: colors.dim),
          ),
          const SizedBox(height: 12),
          if (known.isEmpty && adding.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                accounts.loggedIn
                    ? 'Syncing the account for the first time.'
                    : 'No account yet.',
                style: TextStyle(fontSize: 14, color: colors.dim),
              ),
            )
          else if (page)
            ...rows
          else
            Flexible(child: ListView(shrinkWrap: true, children: rows)),
          // Shown greyed out with one account (user, 2026-11-06), so the
          // setting can be found before a second account is added.
          if (known.isNotEmpty && sources != null) ...[
            const SizedBox(height: 8),
            _MergeLikelySwitch(sources: sources!, enabled: known.length > 1),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              LogInButton(
                account: accounts,
                buttonKey: const ValueKey('vk-add-account'),
                label: 'Add VK account',
              ),
              const Spacer(),
              if (!page) ...[
                // An icon: three buttons with words overflow the dialog.
                if (onOpenSettings case final open?)
                  IconButton(
                    key: const ValueKey('accounts-settings'),
                    tooltip: 'All settings',
                    onPressed: () {
                      Navigator.of(context).pop();
                      open();
                    },
                    icon: const Icon(Icons.settings_outlined),
                  ),
                TextButton(
                  key: const ValueKey('accounts-close'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Close'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// The setting "also merge likely copies" (Stage L, user 2026-11-04: merge
/// only when certain, the closest rule as a choice in settings).
class _MergeLikelySwitch extends StatefulWidget {
  const _MergeLikelySwitch({required this.sources, required this.enabled});

  final SourceEditor sources;

  /// False with one account: there is nothing to merge yet.
  final bool enabled;

  @override
  State<_MergeLikelySwitch> createState() => _MergeLikelySwitchState();
}

class _MergeLikelySwitchState extends State<_MergeLikelySwitch> {
  /// The value asked for while the merge runs; the editor's value after,
  /// so a change made in Settings shows here too.
  bool? _asked;

  Future<void> _set(bool on) async {
    setState(() => _asked = on);
    await widget.sources.setMergeLikely(on);
    if (mounted) setState(() => _asked = null);
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    return CheckboxListTile(
      key: const ValueKey('merge-likely'),
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      value: _asked ?? widget.sources.mergeLikely,
      onChanged: _asked != null || !widget.enabled
          ? null
          : (value) => _set(value ?? false),
      title: const Text(
        'Also merge likely copies',
        style: TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        'Show a song once when the accounts have two files with one VK '
        'song id that play within 1 s of each other. Probably the same '
        'recording, not certainly: such songs are marked "likely same".'
        '${widget.enabled ? '' : ' This needs a second account.'}',
        style: TextStyle(fontSize: 12, color: colors.dim),
      ),
    );
  }
}

enum _AccountAction { rename, logOut, remove }

/// One account: its color, name and state, and its menu.
class _AccountRow extends StatelessWidget {
  const _AccountRow({
    super.key,
    required this.source,
    required this.accounts,
    required this.sync,
    required this.sources,
  });

  final SourceInfo source;
  final VkAccounts accounts;
  final SyncController sync;
  final SourceEditor? sources;

  Future<void> _act(BuildContext context, _AccountAction action) async {
    switch (action) {
      case _AccountAction.rename:
        final name = await _askName(context, source.name);
        if (name != null) sources?.rename(source.id, name);
      case _AccountAction.logOut:
        accounts.logOut(source.account);
      case _AccountAction.remove:
        if (!await _confirmRemove(context, source)) return;
        if (accounts.hasSession(source.account)) {
          accounts.logOut(source.account);
        }
        await sources?.remove(source.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final loggedIn = accounts.hasSession(source.account);
    final state = describeSourceState(
      source,
      lastResult: sync.lastOutcome?.resultOf(source.id),
      now: DateTime.now(),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          PopupMenuButton<int>(
            key: ValueKey('account-color-${source.id}'),
            tooltip: 'Color',
            enabled: sources != null,
            onSelected: (color) => sources?.setColor(source.id, color),
            itemBuilder: (context) => [
              for (var slot = 1; slot <= sourceColorCount; slot++)
                PopupMenuItem(
                  key: ValueKey('account-color-${source.id}-$slot'),
                  value: slot,
                  height: 36,
                  child: _ColorDot(colors.sourceColor(slot), size: 14),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: _ColorDot(colors.sourceColor(source.color), size: 14),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  source.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  loggedIn ? state : 'not logged in · $state',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.dim),
                ),
              ],
            ),
          ),
          PopupMenuButton<_AccountAction>(
            key: ValueKey('account-menu-${source.id}'),
            tooltip: 'Account',
            icon: Icon(Icons.more_vert, size: 18, color: colors.dim),
            onSelected: (action) => _act(context, action),
            itemBuilder: (context) => [
              const PopupMenuItem(
                key: ValueKey('account-rename'),
                value: _AccountAction.rename,
                child: Text('Rename...'),
              ),
              if (loggedIn)
                const PopupMenuItem(
                  key: ValueKey('vk-log-out'),
                  value: _AccountAction.logOut,
                  child: Text('Log out'),
                ),
              const PopupMenuItem(
                key: ValueKey('account-remove'),
                value: _AccountAction.remove,
                child: Text('Remove from the library...'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A new account while its first sync runs: shown at once after the login,
/// with how far the sync is, until its songs are in the library.
class _NewAccountRow extends StatelessWidget {
  const _NewAccountRow({
    super.key,
    required this.added,
    required this.accounts,
  });

  final NewAccount added;

  /// To log out of it: a login made by mistake, or one that cannot sync.
  final VkAccounts accounts;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final failed = added.error != null;
    final progress = added.progress;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: failed
                ? Icon(
                    Icons.error_outline,
                    size: 14,
                    color: Theme.of(context).colorScheme.error,
                  )
                : const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '$newAccountName, logged in',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                ),
                Text(
                  failed
                      ? '${added.state}. Sync now tries again.'
                      : '${added.state}. Its songs appear when VK has '
                            'listed them.',
                  key: ValueKey('account-new-state-${added.account}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: failed
                        ? Theme.of(context).colorScheme.error
                        : colors.dim,
                  ),
                ),
                if (!failed) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: progress?.fraction,
                    minHeight: 2,
                  ),
                ],
              ],
            ),
          ),
          PopupMenuButton<_AccountAction>(
            key: ValueKey('account-new-menu-${added.account}'),
            tooltip: 'Account',
            icon: Icon(Icons.more_vert, size: 18, color: colors.dim),
            onSelected: (_) => accounts.logOut(added.account),
            itemBuilder: (context) => [
              const PopupMenuItem(
                key: ValueKey('vk-log-out-new'),
                value: _AccountAction.logOut,
                child: Text('Log out'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  const _ColorDot(this.color, {required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// Asks for a new name; null when the user cancels.
Future<String?> _askName(BuildContext context, String current) =>
    showDialog<String>(
      context: context,
      builder: (context) => _NameDialog(current: current),
    );

/// Owns its text field's controller, because the field outlives the answer:
/// it stays on screen through the dialog's closing animation.
class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.current});

  final String current;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _text = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Account name'),
    content: TextField(
      key: const ValueKey('account-name'),
      controller: _text,
      autofocus: true,
      onSubmitted: (value) => Navigator.of(context).pop(value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('account-name-save'),
        onPressed: () => Navigator.of(context).pop(_text.text),
        child: const Text('Save'),
      ),
    ],
  );
}

/// Asks before an account leaves the library; it says what stays.
Future<bool> _confirmRemove(BuildContext context, SourceInfo source) async {
  final remove = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text('Remove ${source.name}?'),
      content: Text(
        'Its ${source.songCount} songs leave this library. Songs that are also '
        'in another account stay, and so do songs in History, on a Stack or '
        'stored on this computer. Nothing changes on VK.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('account-remove-confirm'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  return remove ?? false;
}
