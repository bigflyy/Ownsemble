import 'dart:math';

import '../library/track.dart';

/// Repeat modes, in the order the repeat button cycles through them.
enum Repeat {
  /// Stop after the last song of the list.
  off,

  /// Start the list again after its last song.
  list,

  /// Play the current song again when it ends.
  one,
}

/// The list a song was played from, as the player names it ("Playing from
/// <label>", user 2026-11-18: "not very clear which playlist is playing
/// now").
class PlayedFrom {
  const PlayedFrom({required this.label, required this.key, this.place});

  /// The list's name: a playlist's title, "Favorites", a Stack's name.
  final String label;

  /// What tells two lists apart, also when their songs or order changed (a
  /// refresh, shuffle).
  final String key;

  /// What the UI opens to show the list; the queue does not read it.
  final Object? place;
}

/// The list a song was started from and the way through it.
///
/// Clicking a song makes the list it is in (as shown at that moment) the
/// play context; next and previous move within that snapshot, so searching
/// or a sync changing the visible list does not change what plays next.
/// With shuffle on, the context is walked in a random order that plays every
/// song once before any repeats; previous goes back along that order.
///
/// Songs the user queued ("Play next", "Add to queue") play before the rest
/// of the context, once each, and stay queued when another song is clicked.
class PlayQueue {
  PlayQueue({Random? random}) : _random = random ?? Random();

  final Random _random;
  List<Track> _context = const [];
  PlayedFrom? _from;

  /// Songs waiting to play, first one next.
  final List<Track> _queued = [];

  /// Queued songs that already started. Kept so that previous can step back
  /// through them; a new round of the context drops them.
  final List<Track> _played = [];

  /// Entries in play order: identity, or shuffled. An entry below
  /// `_context.length` is an index into [_context]; a higher one is a song
  /// of [_played], placed at the moment it started. None lies ahead of
  /// [_position].
  List<int> _order = const [];

  /// Position of the current song in [_order].
  int _position = -1;
  bool _shuffle = false;
  Repeat repeat = Repeat.off;

  /// Previous restarts the current song once it has played longer than this.
  static const restartAfter = Duration(seconds: 3);

  bool get shuffle => _shuffle;
  List<Track> get context => _context;

  /// The list [context] was played from; null when the caller did not say.
  PlayedFrom? get from => _from;

  /// The songs waiting to play, first one next.
  List<Track> get queued => List.unmodifiable(_queued);

  /// The current song, or null before anything was started.
  Track? get current => _position < 0 ? null : _songAt(_order[_position]);

  /// Index in [context] of the current song; during a queued song, of the
  /// list song before it, where the list goes on from. -1 before anything
  /// was started.
  int get contextIndex => _position < 0
      ? -1
      : _order.take(_position + 1).lastWhere(_isListEntry, orElse: () => -1);

  /// Makes [context] the play list and [index] in it the current song, as
  /// played [from] that list. The songs waiting in the queue stay there.
  Track start(List<Track> context, int index, {PlayedFrom? from}) {
    _context = List.unmodifiable(context);
    _from = from;
    _played.clear();
    _order = List.generate(_context.length, (i) => i);
    _position = index;
    if (_shuffle) _shuffleKeepingCurrent();
    return current!;
  }

  /// Takes over a new version of the library: each song is swapped for
  /// [find]'s song with the same id, so the list keeps its songs, order and
  /// place but no longer holds the old version alive. The play list can be
  /// the whole library, so without this a sync that reloads it kept every old
  /// song in memory. A song [find] does not know (gone in the sync) stays.
  void refreshTracks(Track? Function(int id) find) {
    Track fresh(Track track) => find(track.id) ?? track;
    _context = List.unmodifiable(_context.map(fresh));
    for (final songs in [_queued, _played]) {
      for (var i = 0; i < songs.length; i++) {
        songs[i] = fresh(songs[i]);
      }
    }
  }

  /// Adds [more] at the end of the play list, for a list that never ends
  /// (VK Mix, plan 07): they play after the songs already in it, also with
  /// shuffle on. The current song and the queue stay as they are.
  void extend(List<Track> more) {
    if (more.isEmpty) return;
    final oldLength = _context.length;
    _context = List.unmodifiable([..._context, ...more]);
    // Entries past the list name songs of [_played]: they move up with it.
    _order = [
      for (final entry in _order)
        entry >= oldLength ? entry + more.length : entry,
      for (var i = 0; i < more.length; i++) oldLength + i,
    ];
  }

  /// Puts [track] right after the current song, ahead of the queue.
  void playNext(Track track) => _queued.insert(0, track);

  /// Puts [track] at the end of the queue.
  void addToQueue(Track track) => _queued.add(track);

  /// Takes the song at [index] of [queued] out of the queue.
  void removeQueued(int index) => _queued.removeAt(index);

  /// Makes the song at [index] of [queued] the current song.
  Track takeQueued(int index) => _startQueued(_queued.removeAt(index));

  /// Turns shuffle on or off; the current song stays current.
  set shuffle(bool on) {
    if (on == _shuffle) return;
    _shuffle = on;
    if (_position < 0) return;
    if (on) {
      _shuffleKeepingCurrent();
    } else {
      // During a queued song the list goes on from the song before it.
      final entry = _order[_position];
      final listEntry = contextIndex;
      _order = List.generate(_context.length, (i) => i);
      _position = listEntry;
      if (entry != listEntry) _order.insert(++_position, entry);
    }
  }

  /// Repeat off, then list, then one, then off again.
  Repeat cycleRepeat() =>
      repeat = Repeat.values[(repeat.index + 1) % Repeat.values.length];

  /// The song to play when the current one ends by itself ([auto]) or Next
  /// is pressed, or null to stop. A queued song comes first, even on repeat
  /// one: a song the user asked for must not wait forever.
  ///
  /// With [playable] set, songs it refuses are passed over: a queued one
  /// stays queued for later, a list song is skipped.
  Track? next({required bool auto}) {
    final keep = playable;
    if (keep == null) {
      if (_queued.isNotEmpty) return _startQueued(_queued.removeAt(0));
      return _nextInList(auto: auto);
    }
    final queuedIndex = _queued.indexWhere(keep);
    if (queuedIndex >= 0) return _startQueued(_queued.removeAt(queuedIndex));
    // Nothing found leaves the current song current, in the same order.
    final order = [..._order];
    final at = _position;
    Track? none() {
      _order = order;
      _position = at;
      return null;
    }

    // A new round of shuffle may start on the way: up to the rest of this
    // round and a whole next one.
    for (var tries = 0; tries <= 2 * order.length; tries++) {
      final track = _nextInList(auto: auto);
      if (track == null) return none();
      if (keep(track)) return track;
      // Repeat one would only find the same song again.
      if (auto && repeat == Repeat.one) return none();
    }
    return none();
  }

  /// Which songs may play now; null for all. Offline mode (plan 20) sets it
  /// to the songs that play without internet.
  bool Function(Track track)? playable;

  /// [next] past the queue: the next song of the list.
  Track? _nextInList({required bool auto}) {
    if (_position < 0) return null;
    if (auto && repeat == Repeat.one) return current;
    var position = _position + 1;
    if (position >= _order.length) {
      if (auto && repeat == Repeat.off) return null;
      // A new round of shuffle gets a new order, not the same one again.
      if (_shuffle && _context.length > 1) {
        _reshuffleRound();
      } else {
        _order.removeWhere((entry) => !_isListEntry(entry));
      }
      position = 0;
    }
    _position = position;
    return current;
  }

  /// What Previous does at [position] into the current song: null means
  /// restart the current song; otherwise the song to play instead.
  ///
  /// With [playable] set, songs it refuses are stepped over; with none
  /// before the current song that may play, the current song restarts.
  Track? previous(Duration position) {
    if (_position < 0) return null;
    if (position > restartAfter) return null;
    final keep = playable;
    if (keep == null) return _stepBack();
    final order = [..._order];
    final at = _position;
    // Previous wraps: every other song once, not the current one again.
    for (var tries = 0; tries < order.length - 1; tries++) {
      final track = _stepBack();
      if (track != null && keep(track)) return track;
    }
    _order = order;
    _position = at;
    return null;
  }

  /// One step back along the play order.
  Track? _stepBack() {
    // A queued song plays once: going back past it takes it out of the way.
    if (!_isListEntry(_order[_position])) _order.removeAt(_position);
    if (_order.isEmpty) return null;
    _position = (_position - 1) % _order.length;
    return current;
  }

  /// Indexes into [context] of up to [count] songs of the list that play
  /// after the queue (Up next), without moving. Wraps only with repeat list.
  List<int> upcoming(int count) {
    if (_position < 0) return const [];
    if (repeat == Repeat.one) {
      final entry = _order[_position];
      return _queued.isEmpty && _isListEntry(entry) ? [entry] : const [];
    }
    final result = <int>[];
    var position = _position;
    while (result.length < count) {
      position++;
      if (position >= _order.length) {
        if (repeat == Repeat.off || _order.length < 2) break;
        position = 0;
      }
      if (position == _position) break;
      final entry = _order[position];
      if (_isListEntry(entry) && (playable?.call(_context[entry]) ?? true)) {
        result.add(entry);
      }
    }
    return result;
  }

  /// Whether an entry of [_order] is a song of [_context].
  bool _isListEntry(int entry) => entry < _context.length;

  Track _songAt(int entry) =>
      _isListEntry(entry) ? _context[entry] : _played[entry - _context.length];

  /// Makes queued [track] the current song, placed right after the song
  /// that was current. With nothing started it becomes a list of its own.
  Track _startQueued(Track track) {
    if (_position < 0) return start([track], 0);
    _played.add(track);
    _order.insert(++_position, _context.length + _played.length - 1);
    return track;
  }

  /// Puts the current song first and the rest in random order after it.
  void _shuffleKeepingCurrent() {
    final currentIndex = _order[_position];
    final rest = [
      for (var i = 0; i < _context.length; i++)
        if (i != currentIndex) i,
    ]..shuffle(_random);
    _order = [currentIndex, ...rest];
    _position = 0;
  }

  /// A fresh random order for the next round, not starting with the song
  /// that just ended (it would play twice in a row).
  void _reshuffleRound() {
    final last = _order.last;
    final order = List.generate(_context.length, (i) => i)..shuffle(_random);
    if (order.first == last) {
      final swap = 1 + _random.nextInt(order.length - 1);
      order[0] = order[swap];
      order[swap] = last;
    }
    _order = order;
  }
}
