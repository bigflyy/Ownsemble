// Stats by device (plan 16, B2): the device buttons above the tiles and the
// "Where you listen" bar under them, as the user picked (option 1 of the
// mock-up, 2026-12-10: "i think option 1 for now").
import 'package:flutter/material.dart';

import '../library/play_stats.dart';
import 'devices_screens.dart' show deviceIcon;
import 'song_filters.dart';
import 'stat_text.dart';
import 'theme.dart';

/// What Stats knows of the user's devices: this device's sync id (null
/// while sync is off), the devices of its group now, every device's name by
/// id (devices of old groups too), and whether this device is a phone (it
/// is "This phone", else "This PC").
typedef StatsDevices = ({
  String? self,
  List<String> group,
  Map<String, String> names,
  bool phone,
});

/// The devices Stats offers, this one first, then by name: the group's,
/// and any other that has plays in [split] (one removed from the group, or
/// of a group left); empty when there is only this one (or sync is off).
List<String> statsDeviceList(
  StatsDevices devices,
  Map<String?, DeviceListening> split,
) {
  final self = devices.self;
  if (self == null) return const [];
  final others = {...devices.group, for (final id in split.keys) ?id}
    ..remove(self);
  if (others.isEmpty) return const [];
  final sorted = others.toList()
    ..sort(
      (a, b) => statsDeviceName(
        a,
        devices,
      ).toLowerCase().compareTo(statsDeviceName(b, devices).toLowerCase()),
    );
  return [self, ...sorted];
}

/// The name Stats shows for device [id]: "This PC" or "This phone" for this
/// one (or null, a play from before sync), else the name it gave, without
/// the "(Android)" the phone adds for the icon.
String statsDeviceName(String? id, StatsDevices devices) {
  if (id == null || id == devices.self) {
    return devices.phone ? 'This phone' : 'This PC';
  }
  final name = devices.names[id];
  if (name == null || name.trim().isEmpty) return 'Other device';
  const android = ' (Android)';
  return name.endsWith(android)
      ? name.substring(0, name.length - android.length)
      : name;
}

/// One device's part of a period's listening: its plays and time heard
/// and its share (0 to 1) of all devices'.
typedef DeviceShare = ({String id, DeviceListening heard, double share});

/// Each device's share of the time heard in [split], biggest first, only
/// devices with some; this device's plays from before sync join its own.
/// [byTime] is false when no time was recorded in these days (plays from
/// before schema 9 have none): the shares are then of plays, so the bar
/// never says nothing while the totals count plays.
({bool byTime, List<DeviceShare> rows}) deviceShares(
  StatsDevices devices,
  Map<String?, DeviceListening> split,
) {
  final byDevice = <String, DeviceListening>{};
  for (final MapEntry(:key, :value) in split.entries) {
    final id = key ?? devices.self ?? '';
    final had = byDevice[id];
    byDevice[id] = had == null
        ? value
        : (
            plays: had.plays + value.plays,
            listenedMs: had.listenedMs + value.listenedMs,
          );
  }
  final heardMs = byDevice.values.fold<int>(0, (n, d) => n + d.listenedMs);
  final byTime = heardMs > 0;
  int measure(DeviceListening d) => byTime ? d.listenedMs : d.plays;
  final total = byDevice.values.fold<int>(0, (n, d) => n + measure(d));
  final rows = [
    for (final MapEntry(key: id, value: heard) in byDevice.entries)
      if (measure(heard) > 0)
        (id: id, heard: heard, share: measure(heard) / total),
  ]..sort((a, b) => b.share.compareTo(a.share));
  return (byTime: byTime, rows: rows);
}

/// The icon of device [id] (null: this one).
IconData statsDeviceIcon(String? id, StatsDevices devices) =>
    _iconOf(id, devices);

IconData _iconOf(String? id, StatsDevices devices) =>
    id == null || id == devices.self
    ? (devices.phone ? Icons.smartphone : Icons.computer)
    : deviceIcon(devices.names[id] ?? '');

/// "All devices", then one button per device; the chosen one is lit.
class StatsDeviceButtons extends StatelessWidget {
  const StatsDeviceButtons({
    super.key,
    required this.filters,
    required this.devices,
    required this.list,
  });

  final SongFilters filters;
  final StatsDevices devices;

  /// From [statsDeviceList].
  final List<String> list;

  @override
  Widget build(BuildContext context) {
    final chosen = filters.statsDevice;
    return SingleChildScrollView(
      key: const ValueKey('stats-devices'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _DeviceButton(
            key: const ValueKey('stats-device-all'),
            label: 'All devices',
            icon: null,
            on: chosen == null,
            onTap: () => filters.setStatsDevice(null),
          ),
          for (final id in list) ...[
            const SizedBox(width: 8),
            _DeviceButton(
              key: ValueKey('stats-device-$id'),
              label: statsDeviceName(id, devices),
              icon: _iconOf(id, devices),
              on: chosen == id,
              onTap: () => filters.setStatsDevice(id),
            ),
          ],
        ],
      ),
    );
  }
}

class _DeviceButton extends StatelessWidget {
  const _DeviceButton({
    super.key,
    required this.label,
    required this.icon,
    required this.on,
    required this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final fg = on ? colors.accent : colors.text;
    return Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? colors.accentBg : Colors.transparent,
        shape: StadiumBorder(
          side: BorderSide(color: on ? colors.accent : colors.line),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 8),
                ],
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Each device's share of the time heard in the period, biggest first; a
/// row picks that device (again: every device). [periodName] says which
/// days ("December 2026").
class WhereYouListen extends StatelessWidget {
  const WhereYouListen({
    super.key,
    required this.filters,
    required this.devices,
    required this.split,
    required this.periodName,
    required this.narrow,
  });

  final SongFilters filters;
  final StatsDevices devices;
  final Map<String?, DeviceListening> split;
  final String periodName;

  /// The phone and a small window: the plays go under the name.
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final (:byTime, :rows) = deviceShares(devices, split);
    final chosen = filters.statsDevice;
    final thisName = devices.phone ? 'this phone' : 'this PC';
    return Container(
      key: const ValueKey('stats-where'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              const Text(
                'Where you listen',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
              Text(
                '${byTime ? 'Share of time heard' : 'Share of plays'}, '
                '$periodName',
                style: TextStyle(fontSize: 12, color: colors.dim),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (rows.isEmpty)
            Text(
              'Nothing played on any device in these days.',
              style: TextStyle(fontSize: 13, color: colors.dim),
            )
          else
            for (final (:id, :heard, :share) in rows)
              _ShareRow(
                key: ValueKey('stats-where-$id'),
                icon: _iconOf(id, devices),
                name: statsDeviceName(id, devices),
                share: share,
                time: listenedText(heard.listenedMs),
                plays: heard.plays == 1 ? '1 play' : '${heard.plays} plays',
                on: chosen == id,
                narrow: narrow,
                onTap: () => filters.setStatsDevice(chosen == id ? null : id),
              ),
          const SizedBox(height: 6),
          Text(
            'Plays from before sync was turned on count as $thisName\'s.',
            style: TextStyle(fontSize: 12, color: colors.dim2),
          ),
        ],
      ),
    );
  }
}

class _ShareRow extends StatelessWidget {
  const _ShareRow({
    super.key,
    required this.icon,
    required this.name,
    required this.share,
    required this.time,
    required this.plays,
    required this.on,
    required this.narrow,
    required this.onTap,
  });

  final IconData icon;
  final String name;
  final double share;
  final String time;
  final String plays;
  final bool on;
  final bool narrow;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = OwnColors.of(context);
    final percent = '${(share * 100).round()}%';
    final bar = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 8,
        child: LinearProgressIndicator(
          value: share,
          color: colors.accent,
          backgroundColor: colors.line,
        ),
      ),
    );
    final dim = TextStyle(fontSize: 13, color: colors.dim);
    final nameText = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    );
    final percentText = Text(
      percent,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
    return Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? colors.accentBg : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(icon, size: 16, color: colors.text),
                          const SizedBox(width: 10),
                          Expanded(child: nameText),
                          percentText,
                        ],
                      ),
                      const SizedBox(height: 6),
                      bar,
                      const SizedBox(height: 4),
                      Text('$time, $plays', style: dim),
                    ],
                  )
                : Row(
                    children: [
                      Icon(icon, size: 16, color: colors.text),
                      const SizedBox(width: 12),
                      SizedBox(width: 170, child: nameText),
                      const SizedBox(width: 12),
                      Expanded(child: bar),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 44,
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: percentText,
                        ),
                      ),
                      SizedBox(
                        width: 96,
                        child: Text(
                          time,
                          textAlign: TextAlign.right,
                          style: dim,
                        ),
                      ),
                      SizedBox(
                        width: 80,
                        child: Text(
                          plays,
                          textAlign: TextAlign.right,
                          style: dim,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
