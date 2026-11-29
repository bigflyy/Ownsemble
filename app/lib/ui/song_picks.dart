import 'package:flutter/foundation.dart';

import '../library/track.dart';

/// The songs picked in a list (plan 11 F3): Ctrl-click toggles one, Shift-
/// click adds the range from the last clicked row, and while any is picked a
/// plain click toggles too (user, 2026-11-29: "Picks or unpicks it"). The
/// songs are kept in the order they were picked, once each, also while a
/// search hides some of them; the list's change of place clears them
/// (LibraryController).
class SongPicks extends ChangeNotifier {
  /// Picked songs by library id, in the order they were picked.
  final _picked = <int, Track>{};

  /// Id of the song last clicked, where a Shift-click's range starts, and
  /// its row: History and Stacks list a song more than once, so the row
  /// says which of them (review finding).
  int? _anchor;
  int? _anchorRow;

  /// Whether any song is picked: the list is in picking mode.
  bool get active => _picked.isNotEmpty;

  int get count => _picked.length;

  /// The picked songs, in the order they were picked.
  List<Track> get tracks => List.unmodifiable(_picked.values);

  bool isPicked(Track track) => _picked.containsKey(track.id);

  /// Whether every song of [rows] is picked (and there is one).
  bool allPicked(List<Track> rows) =>
      rows.isNotEmpty && rows.every((track) => _picked.containsKey(track.id));

  /// Picks [track], or unpicks it when it is picked; [row] is where the
  /// list shows it.
  void toggle(Track track, {int? row}) {
    if (_picked.remove(track.id) == null) _picked[track.id] = track;
    _anchor = track.id;
    _anchorRow = row;
    notifyListeners();
  }

  /// Adds the rows of [rows] from the last clicked one to row [to], both
  /// included. With no last clicked row among [rows] (none yet, or a search
  /// hides it) only row [to] is picked.
  void pickRange(List<Track> rows, int to) {
    final row = _anchorRow;
    final from = _anchor == null
        ? -1
        : row != null && row < rows.length && rows[row].id == _anchor
        ? row
        : rows.indexWhere((track) => track.id == _anchor);
    final (start, end) = from < 0
        ? (to, to)
        : from <= to
        ? (from, to)
        : (to, from);
    for (var row = start; row <= end; row++) {
      _picked.putIfAbsent(rows[row].id, () => rows[row]);
    }
    _anchor = rows[to].id;
    _anchorRow = to;
    notifyListeners();
  }

  /// Adds every song of [rows].
  void pickAll(List<Track> rows) {
    for (final track in rows) {
      _picked.putIfAbsent(track.id, () => track);
    }
    notifyListeners();
  }

  /// Ends picking.
  void clear() {
    _anchor = null;
    _anchorRow = null;
    if (_picked.isEmpty) return;
    _picked.clear();
    notifyListeners();
  }

  /// After the library's songs were replaced (a sync): each picked song as
  /// [find] has it now; songs it no longer has are dropped.
  void refresh(Track? Function(int id) find) {
    if (_picked.isEmpty) return;
    // A song outside the library (an album's VK song) is not in [find]:
    // it stays as it is.
    final now = <int, Track>{};
    for (final MapEntry(:key, :value) in _picked.entries) {
      final track = find(key) ?? (value.inLibrary ? null : value);
      if (track != null) now[key] = track;
    }
    _picked
      ..clear()
      ..addAll(now);
    notifyListeners();
  }
}
