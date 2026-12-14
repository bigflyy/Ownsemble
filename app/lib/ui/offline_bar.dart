import 'package:flutter/material.dart';

import '../storage/offline_mode.dart';
import 'theme.dart';

/// The text of the bar while offline mode is on, by why it is on.
String offlineBarText(OfflineReason reason) => switch (reason) {
  OfflineReason.byHand => 'Offline mode: only songs that play without internet',
  OfflineReason.noInternet => 'No internet: only songs that play without it',
};

/// The bar's question when the connection is slow (plan 20 B3).
/// Short: on a phone it shares the bar with two buttons (121c cut the
/// longer one).
const offlineOfferText = 'Slow connection. Turn on offline mode?';

/// A thin bar at the top of every page while offline mode is on (plan 20),
/// so missing songs never look like a fault: what is on, and Turn off. On a
/// slow connection it offers offline mode instead (Turn on, Not now). It
/// takes no room otherwise.
class OfflineBar extends StatelessWidget {
  const OfflineBar({super.key, required this.offline});

  final OfflineMode offline;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: offline,
    builder: (context, _) {
      final reason = offline.reason;
      final colors = OwnColors.of(context);
      if (reason == null) {
        if (!offline.offered) return const SizedBox.shrink();
        return _bar(
          colors,
          key: const ValueKey('offline-offer'),
          icon: Icons.network_check,
          text: offlineOfferText,
          buttons: [
            TextButton(
              key: const ValueKey('offline-offer-no'),
              onPressed: offline.decline,
              child: const Text('Not now'),
            ),
            TextButton(
              key: const ValueKey('offline-offer-on'),
              onPressed: () => offline.setByHand(true),
              child: const Text('Turn on'),
            ),
          ],
        );
      }
      return _bar(
        colors,
        key: const ValueKey('offline-bar'),
        icon: reason == OfflineReason.byHand
            ? Icons.cloud_off_outlined
            : Icons.wifi_off,
        text: offlineBarText(reason),
        buttons: [
          TextButton(
            key: const ValueKey('offline-bar-off'),
            onPressed: () => offline.setByHand(false),
            child: const Text('Turn off'),
          ),
        ],
      );
    },
  );

  Widget _bar(
    OwnColors colors, {
    required Key key,
    required IconData icon,
    required String text,
    required List<Widget> buttons,
  }) => Material(
    key: key,
    color: colors.accentBg,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          ...buttons,
        ],
      ),
    ),
  );
}
