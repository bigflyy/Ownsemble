// Stats on the phone's new layout (plan 17 B12, Design 2 of the canvas,
// D2-stats): tonal cards in place of the PC's outlined tiles. One card
// with the time heard as the big number, the plays and the change against
// the days compared, then songs, artists and days listened; "Where you
// listen" as one bar; the year report's card; the top five songs with
// "See all", which opens the full lists (Songs, Artists, Albums, Calendar)
// as a place of their own. "Counting since" is said once, at the bottom.
import 'package:flutter/material.dart';

import '../library/listening_stats.dart';
import '../library/play_period.dart';
import '../library/play_stats.dart' show DeviceListening;
import '../library/track.dart';
import 'cover_tile.dart';
import 'menu_sheet.dart';
import 'playing_mark.dart';
import 'song_filters.dart';
import 'stat_text.dart';
import 'stats_calendar.dart';
import 'stats_devices.dart';
import 'stats_page.dart';

/// How many top songs the Stats card shows before "See all".
const phoneTopSongs = 5;

/// The Stats page of the phone's new layout. The period line above it is
/// the frame's (PhonePeriodLine); the period and the device are the
/// Songs page's own filters, as on the PC.
class PhoneStatsPage extends StatefulWidget {
  const PhoneStatsPage({
    super.key,
    required this.filters,
    required this.songs,
    required this.onPlay,
    required this.onSeeAll,
    this.onOpenYear,
    this.artistsOf,
    this.devices,
  });

  final SongFilters filters;

  /// The library's songs, to name the played ones.
  final List<Track> songs;

  /// A top song was tapped: play [list] from [index].
  final void Function(List<Track> list, int index) onPlay;

  /// "See all" was tapped: open the full top lists.
  final VoidCallback onSeeAll;

  /// The year card was tapped: open the report of [year]. Without it there
  /// is no year card.
  final void Function(int year)? onOpenYear;

  final SongArtists? artistsOf;

  /// The user's devices (plan 16); null or a single device shows no device
  /// chips and no "Where you listen".
  final StatsDevices? devices;

  @override
  State<PhoneStatsPage> createState() => _PhoneStatsPageState();
}

class _PhoneStatsPageState extends State<PhoneStatsPage> {
  final _keep = StatsKeep();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filters = widget.filters;
    if (!filters.loaded) return const SizedBox.shrink();
    final now = filters.now;
    final byId = _keep.byIdOf(widget.songs);
    final stats = ListeningStats(
      byId,
      filters.statsInPeriod,
      artistsOf: widget.artistsOf,
    );
    final totals = stats.totals;
    final compared = filters.compared();
    final before = compared == null
        ? null
        : ListeningStats(
            byId,
            compared.plays,
            artistsOf: widget.artistsOf,
          ).totals;
    final first = filters.firstPlayMs;
    final change = changeAgainst(
      totals.listenedMs,
      before?.listenedMs,
      compared?.range,
      firstPlayMs: first,
    );
    final since = countingSinceText(first);
    final periodRange = filters.period.rangeAt(now);
    final periodName = filters.period.kind == PeriodKind.all
        ? 'all time'
        : filters.period.label(now);
    final played = totals.listenedMs > 0 || totals.plays > 0;

    // The year report's card: the year of the period's last day.
    final year = (periodRange?.last ?? now).year;
    final openYear = widget.onOpenYear;
    final yearStats = openYear == null
        ? null
        : _keep.yearStats(
            year,
            stats,
            periodRange,
            filters: filters,
            byId: byId,
            artistsOf: widget.artistsOf,
          );

    final devices = widget.devices;
    final split = devices == null
        ? const <String?, DeviceListening>{}
        : filters.devicesInPeriod;
    final deviceList = devices == null
        ? const <String>[]
        : statsDeviceList(devices, split);
    if (deviceList.isEmpty && filters.statsDevice != null) {
      // The device chosen is not offered any more (sync turned off).
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => filters.setStatsDevice(null),
      );
    }
    final shares = devices == null ? null : deviceShares(devices, split);

    final order = filters.statsOrder;
    final top = stats.top(RankBy.songs, order: order, limit: phoneTopSongs);

    final notes = [
      if (since != null) '$since.',
      'A play counts once you have heard half the song or 4 minutes.',
      if (deviceList.isNotEmpty)
        'Plays from before sync was turned on count as '
            '${devices!.phone ? 'this phone' : 'this PC'}\'s.',
    ];

    return ListView(
      key: const ValueKey('stats-page'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (deviceList.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _DeviceChips(
              filters: filters,
              devices: devices!,
              list: deviceList,
            ),
          ),
        _Card(
          key: const ValueKey('stats-summary'),
          child: played
              ? _Summary(
                  periodName: periodName,
                  totals: totals,
                  days: filters.statsDaysListened,
                  change: change == null || change.text == since
                      ? null
                      : change.text,
                )
              : Text(
                  filters.period.kind == PeriodKind.all
                      ? 'Nothing played yet.'
                      : 'Nothing played in $periodName.',
                  key: const ValueKey('stats-nothing'),
                  style: TextStyle(
                    fontSize: 16,
                    height: 24 / 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
        ),
        if (deviceList.isNotEmpty && shares!.rows.isNotEmpty) ...[
          const SizedBox(height: 8),
          _Card(
            key: const ValueKey('stats-where'),
            child: _WhereYouListen(
              filters: filters,
              devices: devices!,
              shares: shares,
            ),
          ),
        ],
        if (yearStats != null && yearStats.totals.listenedMs > 0) ...[
          const SizedBox(height: 8),
          _YearCard(
            title: yearBannerTitle(year, now),
            line: '${listenedText(yearStats.totals.listenedMs)} listened',
            onOpen: () => openYear!(year),
          ),
        ],
        if (top.isNotEmpty) ...[
          const SizedBox(height: 8),
          _Card(
            key: const ValueKey('stats-top'),
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Top songs',
                          style: TextStyle(
                            fontSize: 16,
                            height: 24 / 16,
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey('stats-see-all'),
                        onPressed: widget.onSeeAll,
                        child: const Text('See all'),
                      ),
                    ],
                  ),
                ),
                for (final (n, row) in top.indexed)
                  PhoneRankRow(
                    key: ValueKey('stats-row-$n'),
                    rank: n + 1,
                    row: row,
                    order: order,
                    song: true,
                    onTap: () => widget.onPlay([
                      for (final r in stats.top(RankBy.songs, order: order))
                        r.songs.single,
                    ], n),
                  ),
              ],
            ),
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 0),
          child: Text(
            notes.join(' '),
            key: const ValueKey('stats-notes'),
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

/// A tonal card: the surface container tone, 16 dp corners, no outline.
class _Card extends StatelessWidget {
  const _Card({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(16),
    ),
    child: child,
  );
}

/// The summary card's inside: "Listened in December 2026", the time heard
/// as the big number, the plays and the change, then songs, artists and
/// days listened in a row of three.
class _Summary extends StatelessWidget {
  const _Summary({
    required this.periodName,
    required this.totals,
    required this.days,
    required this.change,
  });

  final String periodName;
  final PeriodTotals totals;
  final int days;
  final String? change;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const numbers = [FontFeature.tabularFigures()];
    final dim = TextStyle(
      fontSize: 14,
      height: 20 / 14,
      color: scheme.onSurfaceVariant,
    );
    Widget count(String key, int value, String one, String many) => Expanded(
      child: Column(
        key: ValueKey(key),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$value',
            style: TextStyle(
              fontSize: 22,
              height: 28 / 22,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
              fontFeatures: numbers,
            ),
          ),
          Text(
            value == 1 ? one : many,
            maxLines: 2,
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          periodName == 'all time'
              ? 'Listened, all time'
              : 'Listened in $periodName',
          style: dim,
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            listenedText(totals.listenedMs),
            key: const ValueKey('stats-tile-listened'),
            style: TextStyle(
              fontSize: 45,
              height: 52 / 45,
              fontWeight: FontWeight.w600,
              color: scheme.primary,
              fontFeatures: numbers,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          [
            totals.plays == 1 ? '1 play' : '${totals.plays} plays',
            ?change,
          ].join(' · '),
          key: const ValueKey('stats-tile-plays'),
          style: dim,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Divider(height: 1, color: scheme.outlineVariant),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            count('stats-tile-songs', totals.songs, 'song', 'songs'),
            const SizedBox(width: 12),
            count('stats-tile-artists', totals.artists, 'artist', 'artists'),
            const SizedBox(width: 12),
            count(
              'stats-tile-days',
              days,
              'day you listened',
              'days you listened',
            ),
          ],
        ),
      ],
    );
  }
}

/// "All devices", then one chip per device; the chosen one is selected.
class _DeviceChips extends StatelessWidget {
  const _DeviceChips({
    required this.filters,
    required this.devices,
    required this.list,
  });

  final SongFilters filters;
  final StatsDevices devices;
  final List<String> list;

  @override
  Widget build(BuildContext context) {
    final chosen = filters.statsDevice;
    Widget chip(String key, String label, bool on, String? id) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        key: ValueKey(key),
        label: Text(label),
        selected: on,
        onSelected: (_) => filters.setStatsDevice(id),
      ),
    );
    return SingleChildScrollView(
      key: const ValueKey('stats-devices'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip('stats-device-all', 'All devices', chosen == null, null),
          for (final id in list)
            chip(
              'stats-device-$id',
              statsDeviceName(id, devices),
              chosen == id,
              id,
            ),
        ],
      ),
    );
  }
}

/// "Where you listen": one bar split by device, and a key under it whose
/// items pick that device (again: every device).
class _WhereYouListen extends StatelessWidget {
  const _WhereYouListen({
    required this.filters,
    required this.devices,
    required this.shares,
  });

  final SongFilters filters;
  final StatsDevices devices;
  final ({bool byTime, List<DeviceShare> rows}) shares;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tones = [
      scheme.primary,
      scheme.tertiary,
      scheme.secondary,
      scheme.outline,
    ];
    Color toneOf(int i) => tones[i % tones.length];
    final chosen = filters.statsDevice;
    final rows = shares.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Where you listen',
          style: TextStyle(
            fontSize: 16,
            height: 24 / 16,
            fontWeight: FontWeight.w600,
            color: scheme.onSurface,
          ),
        ),
        Text(
          shares.byTime ? 'Share of time heard' : 'Share of plays',
          style: TextStyle(
            fontSize: 12,
            height: 16 / 12,
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            height: 8,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0) const SizedBox(width: 2),
                  Expanded(
                    flex: (row.share * 1000).round().clamp(1, 1000),
                    child: ColoredBox(color: toneOf(i)),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 4,
          children: [
            for (final (i, row) in rows.indexed)
              _KeyItem(
                key: ValueKey('stats-where-${row.id}'),
                tone: toneOf(i),
                name: statsDeviceName(row.id, devices),
                percent: '${(row.share * 100).round()}%',
                about:
                    '${listenedText(row.heard.listenedMs)}, '
                    '${row.heard.plays == 1 ? '1 play' : '${row.heard.plays} plays'}',
                on: chosen == row.id,
                onTap: () =>
                    filters.setStatsDevice(chosen == row.id ? null : row.id),
              ),
          ],
        ),
      ],
    );
  }
}

class _KeyItem extends StatelessWidget {
  const _KeyItem({
    super.key,
    required this.tone,
    required this.name,
    required this.percent,
    required this.about,
    required this.on,
    required this.onTap,
  });

  final Color tone;
  final String name;
  final String percent;

  /// Time heard and plays, for the tooltip and screen readers.
  final String about;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: on,
      child: Tooltip(
        message: about,
        child: Material(
          color: on ? scheme.secondaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: tone,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 200),
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: on
                              ? scheme.onSecondaryContainer
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      percent,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: on
                            ? scheme.onSecondaryContainer
                            : scheme.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The year report's card: "Your 2026 so far" and the time heard, opening
/// the report.
class _YearCard extends StatelessWidget {
  const _YearCard({
    required this.title,
    required this.line,
    required this.onOpen,
  });

  final String title;
  final String line;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final on = scheme.onPrimaryContainer;
    return Material(
      key: const ValueKey('stats-year-banner'),
      color: scheme.primaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: const ValueKey('stats-open-year'),
        borderRadius: BorderRadius.circular(16),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.auto_awesome, color: on),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 16,
                        height: 24 / 16,
                        fontWeight: FontWeight.w600,
                        color: on,
                      ),
                    ),
                    Text(
                      line,
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        color: on.withValues(alpha: 0.8),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: on),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row of a phone top list: rank, cover, name and detail, then the
/// number the list is ordered by and the other one under it.
class PhoneRankRow extends StatelessWidget {
  const PhoneRankRow({
    super.key,
    required this.rank,
    required this.row,
    required this.order,
    required this.song,
    required this.onTap,
  });

  final int rank;
  final RankedRow row;
  final RankOrder order;

  /// A song's row, which shows the playing mark while that song is on.
  final bool song;
  final VoidCallback onTap;

  /// The row's height, as Design 2's rows.
  static const height = 64.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const numbers = [FontFeature.tabularFigures()];
    final plays = row.plays == 1 ? '1 play' : '${row.plays} plays';
    final heard = listenedText(row.listenedMs);
    final (main, other) = order == RankOrder.plays
        ? (plays, heard)
        : (heard, plays);
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: Text(
                  '$rank',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurfaceVariant,
                    fontFeatures: numbers,
                  ),
                ),
              ),
              song
                  ? MarkedTile(track: row.songs.first, size: 48, radius: 8)
                  : TrackTile(track: row.songs.first, size: 48, radius: 8),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        height: 24 / 16,
                        color: scheme.onSurface,
                      ),
                    ),
                    if (row.detail case final detail?)
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          height: 20 / 14,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    main,
                    style: TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      color: scheme.onSurface,
                      fontFeatures: numbers,
                    ),
                  ),
                  Text(
                    other,
                    style: TextStyle(
                      fontSize: 12,
                      height: 16 / 12,
                      color: scheme.onSurfaceVariant,
                      fontFeatures: numbers,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The phone's full top lists, opened by "See all" (a place with Back):
/// tabs Songs / Artists / Albums / Calendar over the list. The order is
/// in the app bar ([PhoneStatsSortButton]), the period in the line above.
class PhoneStatsTop extends StatefulWidget {
  const PhoneStatsTop({
    super.key,
    required this.filters,
    required this.songs,
    required this.onPlay,
    required this.onOpenArtist,
    required this.onOpenAlbum,
    required this.tab,
    required this.onTab,
    this.artistsOf,
    this.devices,
  });

  final SongFilters filters;
  final List<Track> songs;
  final void Function(List<Track> list, int index) onPlay;
  final void Function(RankedRow row) onOpenArtist;
  final void Function(Track track) onOpenAlbum;

  /// The tab shown (0 Songs, 1 Artists, 2 Albums, 3 Calendar), kept by the
  /// screen so Back from an artist or album comes back to it.
  final int tab;
  final ValueChanged<int> onTab;
  final SongArtists? artistsOf;

  /// To name the device chosen on Stats, if any.
  final StatsDevices? devices;

  @override
  State<PhoneStatsTop> createState() => _PhoneStatsTopState();
}

class _PhoneStatsTopState extends State<PhoneStatsTop>
    with SingleTickerProviderStateMixin {
  static const _tabs = [
    ('stats-tab-songs', 'Songs'),
    ('stats-tab-artists', 'Artists'),
    ('stats-tab-albums', 'Albums'),
    ('stats-tab-calendar', 'Calendar'),
  ];

  late final TabController _controller = TabController(
    length: _tabs.length,
    vsync: this,
    initialIndex: widget.tab.clamp(0, _tabs.length - 1),
  );
  final _keep = StatsKeep();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final filters = widget.filters;
    if (!filters.loaded) return const SizedBox.shrink();
    final byId = _keep.byIdOf(widget.songs);
    final tab = _controller.index;
    final devices = widget.devices;
    final device = filters.statsDevice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TabBar.secondary(
          key: const ValueKey('stats-tabs'),
          controller: _controller,
          onTap: (i) {
            widget.onTab(i);
            setState(() {});
          },
          tabs: [
            for (final (key, label) in _tabs)
              Tab(key: ValueKey(key), text: label),
          ],
        ),
        if (device != null && devices != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'On ${statsDeviceName(device, devices)} only',
              key: const ValueKey('stats-top-device'),
              style: TextStyle(
                fontSize: 14,
                height: 20 / 14,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        Expanded(
          child: tab == 3
              ? ListView(
                  key: const ValueKey('stats-page'),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    StatsCalendar(
                      filters: filters,
                      byId: byId,
                      onPlay: widget.onPlay,
                    ),
                  ],
                )
              : _list(scheme, byId, RankBy.values[tab]),
        ),
      ],
    );
  }

  Widget _list(ColorScheme scheme, Map<int, Track> byId, RankBy by) {
    final filters = widget.filters;
    final stats = ListeningStats(
      byId,
      filters.statsInPeriod,
      artistsOf: widget.artistsOf,
    );
    final order = filters.statsOrder;
    final rows = stats.top(by, order: order);
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          filters.period.kind == PeriodKind.all
              ? 'Nothing played yet.'
              : 'Nothing played in ${filters.period.label(filters.now)}.',
          key: const ValueKey('stats-nothing'),
          style: TextStyle(fontSize: 16, color: scheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('stats-page'),
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      itemExtent: PhoneRankRow.height,
      itemCount: rows.length,
      itemBuilder: (context, n) {
        final row = rows[n];
        return PhoneRankRow(
          key: ValueKey('stats-row-$n'),
          rank: n + 1,
          row: row,
          order: order,
          song: by == RankBy.songs,
          onTap: () => switch (by) {
            RankBy.songs => widget.onPlay([
              for (final r in rows) r.songs.single,
            ], n),
            RankBy.artists => widget.onOpenArtist(row),
            RankBy.albums => widget.onOpenAlbum(row.songs.first),
          },
        );
      },
    );
  }
}

/// The order of Stats' lists, in the app bar of the phone's top lists:
/// a sheet with Most plays first and Most time heard first.
class PhoneStatsSortButton extends StatelessWidget {
  const PhoneStatsSortButton({super.key, required this.filters});

  final SongFilters filters;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      key: const ValueKey('stats-sort'),
      tooltip: 'Order',
      icon: const Icon(Icons.sort),
      onPressed: () async {
        final order = filters.statsOrder;
        Widget label(String text, bool on) => Row(
          children: [
            Expanded(child: Text(text)),
            if (on) Icon(Icons.check, color: scheme.primary),
          ],
        );
        final picked = await showMenuAt<RankOrder>(
          context,
          position: Offset.zero,
          sheet: true,
          items: [
            PopupMenuItem(
              key: const ValueKey('stats-sort-plays'),
              value: RankOrder.plays,
              child: label('Most plays first', order == RankOrder.plays),
            ),
            PopupMenuItem(
              key: const ValueKey('stats-sort-listened'),
              value: RankOrder.listened,
              child: label(
                'Most time heard first',
                order == RankOrder.listened,
              ),
            ),
          ],
        );
        if (picked != null) filters.setStatsOrder(picked);
      },
    );
  }
}
