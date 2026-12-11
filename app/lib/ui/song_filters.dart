import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../devices/sync_ids.dart';
import '../library/day_range.dart';
import '../library/listening_stats.dart';
import '../library/play_period.dart';
import '../library/play_stats.dart';
import '../library/song_filter.dart';
import '../library/track.dart';

/// What the song list is sorted by. [library] is the library's own order,
/// newest added first.
enum SongSort {
  library,
  title,
  album,
  plays,
  listened,
  lastPlayed,
  added,
  length,
}

/// [sort]'s name as the PC's column titles say it; the library's own order
/// is "Recently added" (the phone's Order choices and its songs line).
String songSortName(SongSort sort) => switch (sort) {
  SongSort.library => 'Recently added',
  SongSort.title => 'Title',
  SongSort.album => 'Album',
  SongSort.plays => 'Plays',
  SongSort.listened => 'Listened',
  SongSort.lastPlayed => 'Last played',
  SongSort.added => 'Added',
  SongSort.length => 'Length',
};

/// A filter the user saved, in the sidebar under Views.
class SavedView {
  const SavedView({
    required this.id,
    required this.name,
    required this.filter,
    required this.period,
    this.sort = SongSort.library,
    this.descending = true,
    this.createdMs = 0,
  });

  /// The view's id on every device (plan 15): a UUIDv7, or for a view saved
  /// before views had text ids, the id from its content
  /// ([savedViewSyncId]).
  final String id;
  final String name;
  final SongFilter filter;

  /// Fixed dates, or the current week, month or year, which move with time
  /// (see [PlayPeriod.fixedAt]).
  final PlayPeriod period;
  final SongSort sort;
  final bool descending;

  /// When it was saved, Unix milliseconds; views list in this order. A view
  /// saved before this was kept has its place in the list instead.
  final int createdMs;

  SavedView renamed(String name) => SavedView(
    id: id,
    name: name,
    filter: filter,
    period: period,
    sort: sort,
    descending: descending,
    createdMs: createdMs,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'filter': filter.toJson(),
    'period': period.toJson(),
    'sort': sort.name,
    'desc': descending,
    'createdMs': createdMs,
  };

  /// Reads a kept view; [index] is its place in the kept list, the
  /// creation time of a view kept without one.
  static SavedView? fromJson(Object? json, {int index = 0}) {
    if (json is! Map<String, Object?> ||
        (json['id'] is! int && json['id'] is! String) ||
        json['name'] is! String) {
      return null;
    }
    return SavedView(
      id: savedViewSyncId(json),
      name: json['name'] as String,
      filter: SongFilter.fromJson(json['filter']),
      period: PlayPeriod.fromJson(json['period']) ?? const PlayPeriod.all(),
      sort: SongSort.values.asNameMap()[json['sort']] ?? SongSort.library,
      descending: json['desc'] != false,
      createdMs: json['createdMs'] as int? ?? index,
    );
  }
}

/// The song list's filter chips, period, sort and saved views, with the
/// play numbers they need (plan 04, C2).
///
/// Play numbers are read when the period or a chip's own dates change, and
/// for one song when its play begins or ends ([playsChanged]); a keystroke
/// in the search box never reads them, so search stays fast. The order of
/// the list follows new plays only when something here changes, so rows do
/// not move under the pointer while a song ends.
class SongFilters extends ChangeNotifier {
  SongFilters(
    this._source, {
    String? Function(String key)? readSetting,
    this._writeSetting,
    this._writeView,
    DateTime Function()? clock,
    bool Function(Track track)? isOffline,
    bool Function(Track track)? isFavorite,
  }) : _clock = clock ?? DateTime.now,
       isFavorite = isFavorite ?? ((track) => false),
       isOffline = isOffline ?? ((track) => track.isCached) {
    _views = _readViews(readSetting?.call(viewsSetting));
    _readState(readSetting?.call(stateSetting));
  }

  /// Setting with the chips, period and sort shown when the app closed.
  static const stateSetting = 'ui.filters';

  /// Setting with the saved views.
  static const viewsSetting = savedViewsSetting;

  final PlayStatsSource _source;
  final void Function(String key, String? value)? _writeSetting;

  /// Keeps the views ([viewsSetting]'s JSON) after view [id] was saved,
  /// renamed or deleted ([view] null), so the library can record the change
  /// for the other devices (LibraryStore.saveViews). Without it the views
  /// go to [_writeSetting].
  final void Function(String viewsJson, String id, Map<String, Object?>? view)?
  _writeView;
  final DateTime Function() _clock;

  /// Whether a song plays without the network (downloaded or cached).
  bool Function(Track track) isOffline;

  /// Whether a song is a favorite (plan 05).
  bool Function(Track track) isFavorite;

  SongFilter _filter = const SongFilter();
  PlayPeriod _period = const PlayPeriod.month();
  SongSort _sort = SongSort.library;
  RankOrder _statsOrder = RankOrder.plays;
  bool _descending = true;
  List<SavedView> _views = const [];
  String? _viewId;

  Map<int, SongPlays>? _allTime;
  Map<int, SongPlays> _inPeriod = const {};
  DayRange? _loadedRange;
  bool _periodLoaded = false;
  final _own = <PlayPeriod, Map<int, SongPlays>>{};

  /// Bumped whenever what [apply] returns may change.
  int get generation => _generation;
  int _generation = 0;

  DateTime get now => _clock();
  SongFilter get filter => _filter;
  PlayPeriod get period => _period;
  SongSort get sort => _sort;

  /// What the Stats lists are ordered by (a click on their Plays or
  /// Listened header); kept with the rest of this state.
  RankOrder get statsOrder => _statsOrder;

  void setStatsOrder(RankOrder order) {
    if (order == _statsOrder) return;
    _statsOrder = order;
    _writeState();
    _bump();
  }

  /// The device Stats shows, by sync id; null is every device (plan 16).
  /// Only the Stats place follows it: the Songs list counts every device.
  /// Not kept between runs: Stats opens on every device.
  String? get statsDevice => _statsDevice;
  String? _statsDevice;

  void setStatsDevice(String? device) {
    if (device == _statsDevice) return;
    _statsDevice = device;
    _playsVersion++;
    _compared = null;
    _bump();
  }

  /// Every song's plays in the page's period on [statsDevice] (all of them
  /// with no device chosen); what the Stats lists and tiles count.
  Map<int, SongPlays> get statsInPeriod {
    final device = _statsDevice;
    if (device == null) return inPeriod;
    final key = (_loadedRange, device, _playsVersion);
    if (_statsKept?.key != key) {
      _statsKept = (
        key: key,
        plays: _source.songPlays(range: _loadedRange, device: device),
      );
    }
    return _statsKept!.plays;
  }

  ({(DayRange?, String, int) key, Map<int, SongPlays> plays})? _statsKept;

  /// How many days of the page's period had something heard on
  /// [statsDevice] (see [PlayStatsSource.daysListened]): "days you
  /// listened" on the phone's Stats (plan 17 B12).
  int get statsDaysListened {
    final key = (_loadedRange, _statsDevice, _playsVersion);
    if (_daysKept?.key != key) {
      _daysKept = (
        key: key,
        days: _source.daysListened(_loadedRange, device: _statsDevice),
      );
    }
    return _daysKept!.days;
  }

  ({(DayRange?, String?, int) key, int days})? _daysKept;

  /// Counted plays and time heard on each device in the page's period, for
  /// "Where you listen" (see [PlayStatsSource.listeningByDevice]).
  Map<String?, DeviceListening> get devicesInPeriod {
    final key = (_loadedRange, _playsVersion);
    if (_devicesKept?.key != key) {
      _devicesKept = (key: key, split: _source.listeningByDevice(_loadedRange));
    }
    return _devicesKept!.split;
  }

  ({(DayRange?, int) key, Map<String?, DeviceListening> split})? _devicesKept;

  bool get descending => _descending;
  List<SavedView> get views => _views;

  /// The saved view shown, until a chip, the period or the sort changes.
  SavedView? get view => _views.where((v) => v.id == _viewId).firstOrNull;

  /// Whether play numbers are read (see [load]).
  bool get loaded => _allTime != null;

  /// Whether [apply] changes the library's list.
  bool get active => !_filter.isEmpty || _sort != SongSort.library;

  /// Plays of [trackId] in the page's period; null when none (or not read).
  SongPlays? periodPlays(int trackId) => _inPeriod[trackId];

  /// Plays of [trackId] of all time.
  SongPlays? allTimePlays(int trackId) => _allTime?[trackId];

  /// Every song's plays in the page's period (empty until [load]).
  Map<int, SongPlays> get inPeriod => UnmodifiableMapView(_inPeriod);

  /// What the Stats tiles compare the period with: the days of
  /// [comparedRange] and their plays on [statsDevice]; null for all time.
  /// Read once per range: those days are over, new plays do not change
  /// them.
  ({DayRange range, Map<int, SongPlays> plays})? compared() {
    final range = comparedRange(_period, now);
    if (range == null) return null;
    final kept = _compared;
    if (kept != null && kept.range == range) return kept;
    return _compared = (
      range: range,
      plays: _source.songPlays(range: range, device: _statsDevice),
    );
  }

  ({DayRange range, Map<int, SongPlays> plays})? _compared;

  /// When the first play was recorded (see [PlayStatsSource.firstPlayMs]).
  int? get firstPlayMs => _firstPlayMs ??= _source.firstPlayMs();
  int? _firstPlayMs;

  /// Reads the play numbers, once. The list can show before: rows show no
  /// numbers yet, and a filter that needs them waits for this.
  void load() {
    if (_allTime != null) return;
    _allTime = _source.songPlays();
    _loadPeriodStats();
    _bump();
  }

  /// Reads all play numbers again (after a sync that merged songs).
  void reload() {
    _playsVersion++;
    _allTime = null;
    _compared = null;
    _firstPlayMs = null;
    _periodLoaded = false;
    _own.clear();
    load();
  }

  /// A play of [trackId] began or ended: its numbers are read again (all
  /// of them when the song is not known).
  void playsChanged(int? trackId) =>
      trackId == null ? reload() : playsChangedOf({trackId}, past: false);

  /// Plays of [trackIds] arrived from another device (plan 15 E1h): only
  /// their numbers are read again, with one notice. Reading every song's
  /// numbers took 120-160 ms on the UI thread at 10,000 songs.
  /// [past]: they may be of earlier days (another device's), so the days
  /// compared on Stats are read again too.
  void playsChangedOf(Set<int> trackIds, {bool past = true}) {
    if (_allTime == null || trackIds.isEmpty) return;
    _playsVersion++;
    if (past) _compared = null;
    void update(Map<int, SongPlays> map, DayRange? range) {
      for (final trackId in trackIds) {
        final fresh = _source.songPlays(range: range, trackId: trackId);
        map.remove(trackId);
        map.addAll(fresh);
      }
    }

    // Another device's plays may be older than any here.
    _firstPlayMs = _source.firstPlayMs();
    update(_allTime!, null);
    if (_periodLoaded && !identical(_inPeriod, _allTime)) {
      update(_inPeriod, _loadedRange);
    }
    for (final MapEntry(key: period, value: map) in _own.entries) {
      update(map, period.rangeAt(now));
    }
    notifyListeners();
  }

  /// Reads the page period's numbers, and each own period's, when the
  /// period changed (or today moved it).
  void _loadPeriodStats() {
    if (_allTime == null) return;
    final range = _period.rangeAt(now);
    if (!_periodLoaded || range != _loadedRange) {
      _inPeriod = range == null
          ? _allTime!
          : Map.of(_source.songPlays(range: range));
      _loadedRange = range;
      _periodLoaded = true;
    }
    final wanted = _filter.ownPeriods.toSet();
    _own.removeWhere((period, _) => !wanted.contains(period));
    for (final period in wanted) {
      _own[period] ??= Map.of(_source.songPlays(range: period.rangeAt(now)));
    }
  }

  /// [all] filtered by the chips and in the chosen order.
  List<Track> apply(List<Track> all) {
    final facts = SongFacts(
      now: now,
      allTime: _allTime ?? const {},
      period: _inPeriod,
      own: _own,
      isOffline: isOffline,
      isFavorite: isFavorite,
    );
    final kept = _filter.isEmpty
        ? all
        : [
            for (final track in all)
              if (_filter.matches(track, facts)) track,
          ];
    if (_sort == SongSort.library) {
      return _descending ? kept : kept.reversed.toList();
    }
    final order = List<int>.generate(kept.length, (i) => i);
    final direction = _descending ? -1 : 1;
    // Dart's sort is not stable: the library's order breaks ties.
    void byKey<K extends Comparable<Object>>(K Function(Track) key) {
      final keys = [for (final track in kept) key(track)];
      order.sort((a, b) {
        final c = keys[a].compareTo(keys[b]) * direction;
        return c != 0 ? c : a - b;
      });
    }

    switch (_sort) {
      case SongSort.library:
        break;
      case SongSort.title:
        byKey((t) => t.title.toLowerCase());
      case SongSort.album:
        byKey((t) => (t.album ?? '').toLowerCase());
      case SongSort.plays:
        byKey((t) => _inPeriod[t.id]?.plays ?? 0);
      case SongSort.listened:
        byKey((t) => _inPeriod[t.id]?.listenedMs ?? 0);
      case SongSort.lastPlayed:
        byKey((t) => _allTime?[t.id]?.lastMs ?? 0);
      case SongSort.added:
        byKey((t) => t.addedAt);
      case SongSort.length:
        byKey((t) => t.durationSec);
    }
    return [for (final i in order) kept[i]];
  }

  // Changes.

  /// Sets the chip for [rule]'s field (removes it when it has no values).
  void setRule(FilterRule rule) => setFilter(_filter.withRule(rule));

  void removeField(FilterField field) => setFilter(_filter.without(field));

  void setFilter(SongFilter filter) {
    if (filter == _filter) return;
    _filter = filter;
    _viewId = null;
    _changed();
  }

  /// Removes every chip; the period and sort stay.
  void clear() => setFilter(const SongFilter());

  void setPeriod(PlayPeriod period) {
    if (period == _period) return;
    _period = period;
    _viewId = null;
    _changed();
  }

  /// The arrows: the period [by] steps later or earlier.
  void stepPeriod(int by) {
    if (by > 0 && !_period.canStepForward(now)) return;
    setPeriod(_period.step(by));
  }

  /// A column title was clicked: sorts by it, or turns the order around.
  /// Names sort A to Z first, numbers and dates largest first.
  void sortBy(SongSort sort) {
    if (sort == _sort) {
      _descending = !_descending;
    } else {
      _sort = sort;
      _descending = sort != SongSort.title && sort != SongSort.album;
    }
    _viewId = null;
    _changed();
  }

  /// All songs: no chips, the library's order, no saved view. The period
  /// stays.
  void showAllSongs() {
    _filter = const SongFilter();
    _sort = SongSort.library;
    _descending = true;
    _viewId = null;
    _changed();
  }

  /// Sorts by [sort] in the given direction (a saved state put back).
  void setSort(SongSort sort, {bool descending = true}) {
    if (sort == _sort && descending == _descending) return;
    _sort = sort;
    _descending = descending;
    _viewId = null;
    _changed();
  }

  /// Back to the library's order.
  void resetSort() {
    if (_sort == SongSort.library && _descending) return;
    _sort = SongSort.library;
    _descending = true;
    _viewId = null;
    _changed();
  }

  // Saved views.

  /// The name a new view gets: the period, then the chips.
  String suggestedName() => autoViewName(_filter, _period, now);

  /// Saves what is shown as a view named [name]; returns its id.
  String saveView(String name) {
    final createdMs = now.millisecondsSinceEpoch;
    final id = uuidV7(ms: createdMs);
    final saved = SavedView(
      id: id,
      name: name.trim().isEmpty ? suggestedName() : name.trim(),
      filter: _filter,
      period: _period.fixedAt(now),
      sort: _sort,
      descending: _descending,
      createdMs: createdMs,
    );
    _views = [..._views, saved];
    _period = saved.period;
    _viewId = id;
    _writeViews(id);
    _changed();
    return id;
  }

  void renameView(String id, String name) {
    if (name.trim().isEmpty) return;
    _views = [for (final v in _views) v.id == id ? v.renamed(name.trim()) : v];
    _writeViews(id);
    notifyListeners();
  }

  void deleteView(String id) {
    _views = [
      for (final v in _views)
        if (v.id != id) v,
    ];
    if (_viewId == id) _viewId = null;
    _writeViews(id);
    _changed();
  }

  /// Shows saved view [id]: its chips, period and sort.
  void openView(String id) {
    final saved = _views.where((v) => v.id == id).firstOrNull;
    if (saved == null) return;
    _filter = saved.filter;
    _period = saved.period;
    _sort = saved.sort;
    _descending = saved.descending;
    _viewId = id;
    _changed();
  }

  /// Leaves the saved view, keeping what it shows.
  void leaveView() {
    if (_viewId == null) return;
    _viewId = null;
    _writeState();
    notifyListeners();
  }

  /// Monthly or daily listening for the Custom picker's tiles.
  List<int> listenedIn(List<DayRange> ranges) => _source.listenedIn(ranges);

  /// Bumped when a play began, counted or ended, or all numbers were read
  /// again: what the Calendar tab read before may be out of date.
  int get playsVersion => _playsVersion;
  int _playsVersion = 0;

  /// For the Calendar tab (plan 04, D2) and the year report, on
  /// [statsDevice]; see [PlayStatsSource].
  List<PlayMoment> playsIn(DayRange? range) =>
      _source.playsIn(range, device: _statsDevice);
  List<int> heardByDay(DayRange range) =>
      _source.heardByDay(range, device: _statsDevice);
  List<int> heardByWeekHour(DayRange? range) =>
      _source.heardByWeekHour(range, device: _statsDevice);

  /// For the year report and the year tile on Stats: plays of [range]
  /// (null: all time) by song on [statsDevice], and every song's of all
  /// time (empty until [load]).
  Map<int, SongPlays> songPlaysIn(DayRange? range) =>
      _source.songPlays(range: range, device: _statsDevice);
  Map<int, SongPlays> get allTime => UnmodifiableMapView(_allTime ?? const {});

  void _changed() {
    _loadPeriodStats();
    _writeState();
    _bump();
  }

  /// Reads the saved views again after another device's changes arrived
  /// (plan 15): [json] is the views setting as stored now. A shown view
  /// deleted elsewhere stops being shown.
  void reloadViews(String? json) {
    _views = _readViews(json);
    if (_viewId != null && !_views.any((v) => v.id == _viewId)) {
      _viewId = null;
    }
    _bump();
  }

  void _bump() {
    _generation++;
    notifyListeners();
  }

  void _writeState() => _writeSetting?.call(
    stateSetting,
    jsonEncode({
      'filter': _filter.toJson(),
      'period': _period.toJson(),
      'sort': _sort.name,
      'desc': _descending,
      'statsOrder': _statsOrder.name,
      'view': ?_viewId,
    }),
  );

  void _readState(String? text) {
    if (text == null) return;
    try {
      final json = jsonDecode(text);
      if (json is! Map) return;
      _filter = SongFilter.fromJson(json['filter']);
      _period = PlayPeriod.fromJson(json['period']) ?? _period;
      _sort = SongSort.values.asNameMap()[json['sort']] ?? SongSort.library;
      _descending = json['desc'] != false;
      _statsOrder =
          RankOrder.values.asNameMap()[json['statsOrder']] ?? RankOrder.plays;
      // A view kept before views had text ids is named by its place.
      final id = switch (json['view']) {
        final int old => _oldViewIds[old],
        final String id => id,
        _ => null,
      };
      _viewId = _views.any((v) => v.id == id) ? id : null;
    } on FormatException {
      return;
    }
  }

  /// Keeps the views after view [id] changed.
  void _writeViews(String id) {
    final json = jsonEncode([for (final v in _views) v.toJson()]);
    final writeView = _writeView;
    if (writeView == null) {
      _writeSetting?.call(viewsSetting, json);
      return;
    }
    writeView(json, id, _views.where((v) => v.id == id).firstOrNull?.toJson());
  }

  /// The text ids of views kept with int ids, by their old id.
  final _oldViewIds = <int, String>{};

  List<SavedView> _readViews(String? text) {
    if (text == null) return const [];
    try {
      final json = jsonDecode(text);
      if (json is! List) return const [];
      final views = <SavedView>[];
      for (final (index, item) in json.indexed) {
        final view = SavedView.fromJson(item, index: index);
        if (view == null) continue;
        if ((item as Map)['id'] case final int old) _oldViewIds[old] = view.id;
        views.add(view);
      }
      return views..sort(
        (a, b) => a.createdMs != b.createdMs
            ? a.createdMs.compareTo(b.createdMs)
            : a.id.compareTo(b.id),
      );
    } on FormatException {
      return const [];
    }
  }
}
