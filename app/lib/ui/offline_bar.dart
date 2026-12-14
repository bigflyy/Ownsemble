import 'package:flutter/material.dart';

import '../storage/offline_mode.dart';
import 'theme.dart';

/// The text of the bar while offline mode is on, by why it is on.
String offlineBarText(OfflineReason reason) => switch (reason) {
  OfflineReason.byHand => 'Offline mode: only songs that play without internet',
  OfflineReason.noInternet => 'No internet: only songs that play without it',
};

/// A thin bar at the top of every page while offline mode is on (plan 20),
/// so missing songs never look like a fault: what is on, and Turn off. It
/// takes no room while offline mode is off.
class OfflineBar extends StatelessWidget {
  const OfflineBar({super.key, required this.offline});

  final OfflineMode offline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: offline,
    builder: (context, _) {
      final reason = offline.reason;
      if (reason == null) return const SizedBox.shrink();
      final colors = OwnColors.of(context);
      return Material(
        key: const ValueKey('offline-bar'),
        color: colors.accentBg,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
          child: Row(
            children: [
              Icon(
                reason == OfflineReason.byHand
                    ? Icons.cloud_off_outlined
                    : Icons.wifi_off,
                size: 18,
                color: colors.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  offlineBarText(reason),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              TextButton(
                key: const ValueKey('offline-bar-off'),
                onPressed: () => offline.setByHand(false),
                child: const Text('Turn off'),
              ),
            ],
          ),
        ),
      );
    },
  );
}
