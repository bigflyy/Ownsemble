import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../library/library_records.dart';
import '../library/track.dart';
import 'play_queue.dart';
import 'player_service.dart';

/// What the player controls do: playing from a list, previous and next,
/// shuffle, repeat, auto-advance, seeking and volume. Records every song
/// that starts playing in the History, with how it started, how long it was
/// heard and how it ended.
class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required this.player,
    this.plays,
    int Function()? clockMs,
    PlayQueue? queue,
    String? Function(String key)? readSetting,
    this._writeSetting,
  }) : queue = queue ?? PlayQueue(),
       _readSetting = readSetting,
       _clockMs = clockMs ?? _sinceStartMs {
    final saved = double.tryParse(readSetting?.call(volumeSetting) ?? '');
    if (saved != null) _volume = saved.clamp(0, 100);
    _mutedByUser = readSetting?.call(muteSetting) == 'on';
    _showRemaining = readSetting?.call(remainingSetting) == 'on';
    this.queue.shuffle = readSetting?.call(shuffleSetting) == 'on';
    this.queue.repeat =
        Repeat.values.asNameMap()[readSetting?.call(repeatSetting)] ??
        Repeat.off;
    _ended = player.ended.listen((_) => unawaited(_onEnded()));
    _cut = player.cut.listen((_) => _onCut());
    player.playing.addListener(_onPlayingChanged);
  }

  /// Settings with the chosen volume and whether the user muted.
  static const volumeSetting = 'player.volume';
  static const muteSetting = 'player.mute';

  /// Settings with the shuffle and repeat buttons' state and whether the time
  /// label shows the remaining time.
  static const shuffleSetting = 'player.shuffle';
  static const repeatSetting = 'player.repeat';
  static const remainingSetting = 'player.remaining';

  /// Settings with the song to restore: `{"id", "ms", "index"}` (library id,
  /// position, index in the list), written often and so kept small; the
  /// list's song ids, written when the list changes (up to 60 KB at 10,000
  /// songs); and the queued songs' ids.
  static const songSetting = 'player.song';
  static const listSetting = 'player.list';
  static const queuedSetting = 'player.queued';

  /// While a song plays its position is saved this often, so a crash or a
  /// forced end loses at most this much. A normal close saves the exact place.
  static const saveEvery = Duration(seconds: 5);

  /// A song closer to its end than this comes back from its start: going on
  /// from there would end it at once and move to the next song.
  static const nearEnd = Duration(seconds: 3);

  final PlayerService player;
  final PlayQueue queue;
  final String? Function(String key)? _readSetting;
  final void Function(String key, String? value)? _writeSetting;

  /// Writes a History entry for a song that started playing.
  /// Where plays are written; null records nothing.
  final PlayLog? plays;

  /// A clock that only moves forward, in milliseconds, for heard time.
  final int Function() _clockMs;
  static final _sinceStart = Stopwatch()..start();
  static int _sinceStartMs() => _sinceStart.elapsedMilliseconds;

  /// The play being heard now (or paused): its History id and song.
  ({int id, int trackId})? _open;

  /// The History play of the song loaded now, while it is open: the
  /// phone's History marks it "Now" (plan 17 B11).
  int? get openPlayId => _open?.id;

  /// Heard time of [_open] before the sound now playing started.
  int _heardMs = 0;

  /// When the sound now playing started, on [_clockMs]; null while silent.
  int? _soundSinceMs;

  late final StreamSubscription<void> _ended;
  late final StreamSubscription<Duration> _cut;

  /// The song waiting for the connection to come back (plan 20 D1): its
  /// stream broke off mid-song, or it could not start for a lost
  /// connection. It goes on from where it stopped; null when none waits.
  Track? _waiting;

  /// How the waiting song starts once it can: [_waitRecord] is false when
  /// it goes on in the play it already has (a song cut off mid-song).
  bool _waitRecord = false;
  PlayStart _waitStart = PlayStart.auto;

  /// The next try at [_waiting], and how many tries have failed so far.
  Timer? _retryTimer;
  int _retries = 0;
  bool _retrying = false;

  /// Set when the connection came back while a try ran: a failed try then
  /// tries again at once.
  bool _backDuringTry = false;
  bool _disposed = false;

  /// Failed tries, while offline mode stays off, after which the song stops
  /// waiting: a song that gets no sound on a line that works (a stalled
  /// audio server, review finding) must not be tried for good. A wait
  /// started by auto-advance then moves on to the next song, as a song that
  /// cannot play always did. Tries offline mode skips do not count, and a
  /// connection that comes back starts the count over.
  static const maxTries = 6;

  /// Waits between the tries at a song waiting for the connection; the
  /// last one repeats. A connection that comes back ([connectionBack])
  /// tries at once.
  static const retryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 5),
    Duration(seconds: 10),
    Duration(seconds: 20),
    Duration(seconds: 30),
  ];

  /// What the screen says when a song's connection is lost mid-song.
  static const connectionLostText =
      'Connection lost. The song goes on from here once it is back';

  /// Whether a song waits for the connection to come back (plan 20 D1).
  bool get waitingForConnection => _waiting != null;

  /// Counts play requests, so an automatic skip stops when the user picks
  /// another song meanwhile.
  int _request = 0;

  /// Saves the position while a song plays; null while none does.
  Timer? _saveTimer;

  /// The list and queue as last saved, to write them only when they change.
  List<Track>? _savedList;
  String? _savedQueued;

  /// True while a restored song is starting, so a second press of Play does
  /// not start it again.
  bool _resuming = false;

  /// Whether nothing plays or is about to: nothing started yet, the list
  /// ended, or the last song failed. A paused song does not count.
  bool _idle = true;

  double _volume = 100;
  bool _mutedByUser = false;
  bool _showRemaining = false;

  /// At most this many songs in a row are skipped because they cannot play
  /// (blocked by VK, gone and not stored) before auto-advance gives up.
  static const maxSkips = 20;

  double get volume => _volume;
  bool get mutedByUser => _mutedByUser;
  bool get shuffle => queue.shuffle;
  Repeat get repeat => queue.repeat;

  /// Whether the time label shows the remaining time instead of the total.
  bool get showRemaining => _showRemaining;

  /// A click on the song at [index] of [list]: the song that is already
  /// loaded pauses or resumes; any other song starts, and [list] becomes the
  /// list next and previous move in. A song that failed is retried.
  Future<PlayTiming?> playFrom(
    List<Track> list,
    int index, {
    PlayedFrom? from,
  }) async {
    if (!player.isReady) return null;
    final track = list[index];
    if (track.id == player.current?.id &&
        (player.currentLoaded || player.resumeAt != null)) {
      await playOrPause();
      return null;
    }
    // Offline mode (plan 20): only songs that play without internet make
    // the list. A Play button (the list's start) begins at its first such
    // song; a song clicked that needs internet is refused in [_play].
    final keep = queue.playable;
    if (keep != null && !keep(track) && index == 0) {
      final playable = list.where(keep).toList();
      if (playable.isNotEmpty) {
        return _play(
          queue.start(playable, 0, from: from),
          start: PlayStart.chosen,
        );
      }
    }
    if (keep != null && keep(track)) {
      final playable = list.where(keep).toList();
      return _play(
        queue.start(playable, playable.indexOf(track), from: from),
        start: PlayStart.chosen,
      );
    }
    if (keep != null) return _needsInternet();
    return _play(queue.start(list, index, from: from), start: PlayStart.chosen);
  }

  /// What a song that needs internet says while offline mode is on.
  static const needsInternetText =
      'This song needs internet. Offline mode is on';

  /// A start refused while offline mode is on: nothing changes, and the
  /// screen says why.
  PlayTiming _needsInternet() {
    const refused = PlayTiming(
      ok: false,
      cached: false,
      resolveMs: 0,
      toSoundMs: 0,
      error: needsInternetText,
    );
    player.reportRefused(refused);
    return refused;
  }

  /// Continue from another device (plan 15): [list] becomes the play list
  /// and its song at [index] starts at [at].
  Future<PlayTiming?> continueAt(
    List<Track> list,
    int index,
    Duration at, {
    PlayedFrom? from,
  }) async {
    if (!player.isReady || index < 0 || index >= list.length) return null;
    if (!(queue.playable?.call(list[index]) ?? true)) return _needsInternet();
    return _play(queue.start(list, index, from: from), from: at);
  }

  /// Pauses or resumes. A song restored from the last run starts here, at
  /// its saved position; that is not a new play, so History does not change.
  /// A song that is still starting is paused or let go by the player: a
  /// start from a saved place is not asked again (B24).
  Future<void> playOrPause() async {
    if (!player.isReady) return;
    final track = player.current;
    final resumeAt = player.resumeAt;
    // A song waiting for the connection (plan 20 D1): Play tries it now.
    // While offline mode is on that only says why it cannot play yet; the
    // song stays, unlike a song kept from the last run (below).
    if (track != null && !player.loading && _waiting?.id == track.id) {
      return _tryWaiting(now: true);
    }
    if (track == null || resumeAt == null || player.loading) {
      return player.playOrPause();
    }
    if (_resuming) return;
    // The song kept from the last run needs internet while offline mode is
    // on (plan 20): the list goes on with the next song that plays offline.
    if (!(queue.playable?.call(track) ?? true)) {
      await next();
      return;
    }
    _resuming = true;
    try {
      await _play(track, from: resumeAt, record: false);
    } finally {
      _resuming = false;
    }
  }

  /// Pauses (the lock screen, a call, a headset unplugged): a song waiting
  /// for the connection stops waiting, so it does not start by itself once
  /// the connection is back (plan 20 D1); Play goes on from its place.
  Future<void> pause() async {
    if (_waiting != null) {
      _stopWaiting();
      notifyListeners();
    }
    await player.setPaused(true);
  }

  /// The Next button: the next song of the list (wraps at the end).
  Future<PlayTiming?> next() async {
    if (!player.isReady) return null;
    final track = queue.next(auto: false);
    return track == null ? null : _play(track, start: PlayStart.next);
  }

  /// The Previous button: back to the start of the song after 3 s of it,
  /// else the previous song of the list.
  Future<PlayTiming?> previous() async {
    if (!player.isReady || queue.current == null) return null;
    final track = queue.previous(player.position);
    if (track == null) {
      await player.seek(Duration.zero);
      return null;
    }
    return _play(track, start: PlayStart.previous);
  }

  /// Moving back in a song that ended leaves it paused there, which is not
  /// idle: the song can go on from that place.
  Future<void> seek(Duration to) async {
    _idle = false;
    await player.seek(to);
    onSeeked?.call();
    // A restored or loading song reports no positions, so the seek bar
    // waits for this.
    if (player.resumeAt != null || player.loading) notifyListeners();
  }

  /// Moves by [offset] within the song, for the arrow keys.
  Future<void> seekBy(Duration offset) async {
    await player.seekBy(offset);
    onSeeked?.call();
    if (player.resumeAt != null || player.loading) notifyListeners();
  }

  /// Sound from any cause means something plays, for example the last song
  /// of a list resumed after it ended.
  void _onPlayingChanged() {
    if (player.playing.value) {
      _idle = false;
      _startHearing();
      _saveTimer ??= Timer.periodic(saveEvery, (_) {
        saveSession();
        _writePlay(checkpoint: true);
      });
    } else {
      _saveTimer?.cancel();
      _saveTimer = null;
      saveSession();
      _stopHearing();
      _writePlay();
    }
  }

  /// "Play next": [track] plays right after the current song.
  Future<void> playNext(Track track) {
    queue.playNext(track);
    return _queueGrew();
  }

  /// "Add to queue": [track] plays after the songs already queued.
  Future<void> addToQueue(Track track) {
    queue.addToQueue(track);
    return _queueGrew();
  }

  /// Takes the song at [index] of the queue out of it.
  void removeQueued(int index) {
    queue.removeQueued(index);
    saveSession();
    notifyListeners();
  }

  /// A click on a queued song in Up next: it plays now.
  Future<PlayTiming?> playQueued(int index) async {
    if (!player.isReady) return null;
    // Stays queued while offline mode keeps it from playing (plan 20).
    if (!(queue.playable?.call(queue.queued[index]) ?? true)) {
      return _needsInternet();
    }
    return _play(queue.takeQueued(index), start: PlayStart.chosen);
  }

  /// With nothing playing a song just queued starts at once, since no song
  /// will end to make room for it.
  Future<void> _queueGrew() async {
    notifyListeners();
    saveSession();
    if (!_idle || !player.isReady) return;
    final track = queue.next(auto: false);
    if (track != null) await _play(track, start: PlayStart.queued);
  }

  /// Called after a song is downloaded, so its lyrics are kept for offline
  /// use too (plan 10). Its failures are its own.
  Future<void> Function(Track track)? onDownloaded;

  /// Told after a seek, so the other devices learn the new place (plan 15).
  void Function()? onSeeked;

  /// Downloads [track] (keeps its audio for good). Returns why it failed,
  /// or null on success. Without [pin] the song is only saved as cache,
  /// for lyrics fitting (plan 10 G2), and its lyrics are not fetched.
  Future<String?> download(Track track, {bool pin = true}) async {
    final storage = player.storage;
    if (storage == null) return 'no storage';
    if (!track.inLibrary) return 'not in your library';
    try {
      // A Download does not go through the player's check of the file:
      // a song whose VK file was swapped keeps its chosen version instead.
      // A file already on disk was measured when it played, so it is only
      // marked kept, at once and without asking VK.
      if (!storage.hasFile(track)) await player.checkVersion(track);
      final soundCloud = player.downloadFetchOf(track);
      await storage.download(
        track,
        () => _linkOf(track),
        pin: pin,
        fetch: soundCloud?.fetch,
        extension: soundCloud?.extension ?? '.mp3',
      );
      final downloaded = onDownloaded;
      if (pin && downloaded != null) unawaited(downloaded(track));
      return null;
    } catch (error) {
      return describePlayError(error);
    }
  }

  /// The version that plays for [track] changed (the user picked one, or
  /// went back to automatic): the song starts again with the new one when
  /// it is the song playing. A version playing from the versions list goes
  /// on as it is.
  ///
  /// The saved file is of the version saved before (B46: the player keeps
  /// a saved file whose length is within 3 s of the chosen version's, so a
  /// picked version of about the same length went on playing the old one).
  /// A saved song's file goes, with any save of it still running; a
  /// downloaded song gets the new version first and loses the old file
  /// only then. Returns why that download failed (the old one stays), or
  /// null.
  Future<String?> versionChanged(Track track) async {
    final storage = player.storage;
    String? error;
    String? leftover;
    if (storage != null) {
      // A Download running now fetches the version chosen before.
      try {
        await storage.downloadOf(track);
      } on Object {
        // Its error was the old version's.
      }
      player.stopSaving(track, 'another version was chosen');
      // The stopped save ends shortly; until then the new version's play
      // would not save itself.
      try {
        await storage.savingOf(track)?.timeout(const Duration(seconds: 2));
      } on Object {
        // Still ending, or failed: the play streams without saving.
      }
      final state = storage.stateOf(track);
      if (state.path != null && state.pinned) {
        // Until the new version's file is whole the old one is outdated:
        // a play streams the new version, and a failed replacement neither
        // plays the old recording as the new one nor loses it (plan 24 B0).
        storage.markOutdated(track);
        try {
          final soundCloud = player.downloadFetchOf(track);
          await storage.replaceDownload(
            track,
            () => _linkOf(track),
            fetch: soundCloud?.fetch,
            extension: soundCloud?.extension ?? '.mp3',
          );
          final downloaded = onDownloaded;
          if (downloaded != null) unawaited(downloaded(track));
        } catch (failure) {
          error = describePlayError(failure);
        }
      } else {
        leftover = state.path;
        storage.removeStored(track);
      }
    }
    if (player.current?.id == track.id) await _play(track, record: false);
    // Windows does not delete a file the player has open: now it is closed.
    if (leftover != null) storage?.deleteLeftover(leftover);
    return error;
  }

  /// The link a Download of [track] fetches: the version that plays.
  Future<Uri?> _linkOf(Track track) async {
    final resolved = await player.resolveStream(track);
    if (resolved == null) return null;
    if (resolved.stream.link == null) {
      throw StateError(noStreamReason(resolved.stream));
    }
    return resolved.stream.link;
  }

  /// Makes a downloaded song plain cache again.
  void removeDownload(Track track) =>
      player.storage?.removeDownload(track, keep: {?player.current?.id});

  void toggleShuffle() {
    queue.shuffle = !queue.shuffle;
    _writeSetting?.call(shuffleSetting, queue.shuffle ? 'on' : 'off');
    notifyListeners();
  }

  void cycleRepeat() {
    queue.cycleRepeat();
    _writeSetting?.call(repeatSetting, queue.repeat.name);
    notifyListeners();
  }

  void toggleRemaining() {
    _showRemaining = !_showRemaining;
    _writeSetting?.call(remainingSetting, _showRemaining ? 'on' : 'off');
    notifyListeners();
  }

  /// Sets the volume (0 to 100); moving the slider also unmutes. Called for
  /// every step of a drag, so it does not save: see [saveVolume].
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 100);
    if (_mutedByUser && _volume > 0) {
      _mutedByUser = false;
      await player.setMuted(false);
    }
    notifyListeners();
    await player.setVolume(_volume);
  }

  /// Moves the volume by [by] and keeps it, for the arrow keys.
  Future<void> stepVolume(double by) async {
    await setVolume(_volume + by);
    saveVolume();
  }

  /// Keeps the volume for the next run, once the slider is let go.
  void saveVolume() {
    _writeSetting?.call(volumeSetting, _volume.toStringAsFixed(1));
    _saveMute();
  }

  void _saveMute() =>
      _writeSetting?.call(muteSetting, _mutedByUser ? 'on' : 'off');

  Future<void> toggleMute() async {
    _mutedByUser = !_mutedByUser;
    _saveMute();
    notifyListeners();
    await player.setMuted(_mutedByUser);
  }

  /// Takes over a new version of the library after a sync: the play list and
  /// the queue get [find]'s songs, so the old version can be freed. The ids
  /// stay the same, so a list already saved is not written again.
  void refreshTracks(Track? Function(int id) find) {
    final listSaved = identical(queue.context, _savedList);
    queue.refreshTracks(find);
    // The saved list was the old one: holding it would keep the old songs.
    _savedList = listSaved ? queue.context : null;
    notifyListeners();
  }

  /// Adds [more] at the end of the play list when [isFor] says the list
  /// playing is its own (VK Mix keeps adding songs while it plays, plan 07).
  /// Returns whether it did.
  bool extendList(bool Function(List<Track> list) isFor, List<Track> more) {
    if (more.isEmpty || queue.current == null || !isFor(queue.context)) {
      return false;
    }
    final listSaved = identical(queue.context, _savedList);
    queue.extend(more);
    _savedList = listSaved ? queue.context : null;
    notifyListeners();
    return true;
  }

  /// Songs outside the library that + just added ([copies]: the outside
  /// song's id to the library's copy). The play list, the queue and the
  /// player take the copies, so the song playing now goes on as the library's
  /// song: its row keeps the playing mark and the rest of the listen goes
  /// into History. The sound is not reloaded.
  void adoptAdded(Map<int, Track> copies) {
    if (copies.isEmpty) return;
    final listSaved = identical(queue.context, _savedList);
    queue.refreshTracks((id) => copies[id]);
    _savedList = listSaved ? queue.context : null;
    final current = player.current;
    final copy = current == null ? null : copies[current.id];
    if (copy != null) {
      player.adopt(copy);
      // An outside song has no play in History (see [_play]): one starts now.
      if (player.currentLoaded && _open == null) {
        _beginPlay(copy, PlayStart.chosen);
      }
      saveSession();
    }
    notifyListeners();
  }

  /// Saves the current song and its place, so the next run can go on from
  /// there. A song that failed is left out: the last one that played stays.
  void saveSession() {
    final write = _writeSetting;
    final track = queue.current;
    if (write == null || track == null || track.id != player.current?.id) {
      return;
    }
    if (!player.currentLoaded && player.resumeAt == null) return;
    final position = player.position;
    final length = player.duration;
    final atEnd = length > Duration.zero && position >= length - nearEnd;
    write(
      songSetting,
      jsonEncode({
        'id': track.id,
        'ms': atEnd ? 0 : position.inMilliseconds,
        'index': queue.contextIndex,
      }),
    );
    if (!identical(queue.context, _savedList)) {
      _savedList = queue.context;
      write(listSetting, jsonEncode([for (final t in queue.context) t.id]));
    }
    final queued = jsonEncode([for (final t in queue.queued) t.id]);
    if (queued != _savedQueued) {
      _savedQueued = queued;
      write(queuedSetting, queued);
    }
  }

  /// Brings back the song, list and queue of the last run, paused at the
  /// saved position; [find] gives the library's song for an id. Songs no
  /// longer in the library are left out, and without the song nothing comes
  /// back. Runs before the first frame, and nothing loads until Play.
  void restoreSession(Track? Function(int id) find) {
    final read = _readSetting;
    final song = _decode(read?.call(songSetting));
    if (read == null || song is! Map<String, Object?>) return;
    final id = song['id'];
    final track = id is int ? find(id) : null;
    if (track == null) return;
    final savedIndex = song['index'];
    final ms = song['ms'];

    final ids = _decode(read(listSetting));
    final list = <Track>[];
    var index = 0;
    if (ids is List<Object?>) {
      for (final (i, listId) in ids.indexed) {
        // Songs before the saved one may have left the library.
        if (i == savedIndex) index = list.length;
        final listed = listId is int ? find(listId) : null;
        if (listed != null) list.add(listed);
      }
    }
    if (list.isEmpty) list.add(track);
    queue.start(list, index.clamp(0, list.length - 1));
    if (queue.current?.id != track.id) {
      // A queued song was playing, or its place in the list is gone.
      queue.playNext(track);
      queue.next(auto: false);
    }
    final queued = _decode(read(queuedSetting));
    if (queued is List<Object?>) {
      for (final queuedId in queued) {
        final waiting = queuedId is int ? find(queuedId) : null;
        if (waiting != null) queue.addToQueue(waiting);
      }
    }
    // Not idle: a song queued now waits for this one, as for any paused song.
    _idle = false;
    player.restore(track, Duration(milliseconds: ms is int ? ms : 0));
  }

  /// [text] parsed as JSON, or null when it is missing or broken.
  static Object? _decode(String? text) {
    if (text == null) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      return null;
    }
  }

  /// Plays [track] from [from] (the start when null). Once sound starts it
  /// is saved for the next run and, when [record], added to the History as
  /// started by [start]. A recorded play ends the one before it (skipped,
  /// unless it already finished), even when this song then fails: the old
  /// one stops sounding either way. Not [record]: the same song goes on (a
  /// resume after a restart, another version), in its own play.
  Future<PlayTiming> _play(
    Track track, {
    Duration? from,
    bool record = true,
    PlayStart start = PlayStart.chosen,
    bool retry = false,
  }) async {
    // Every start passes here: offline mode refuses songs that need
    // internet (plan 20), also ones a caller did not ask about.
    if (!(queue.playable?.call(track) ?? true)) return _needsInternet();
    // Another song ends the wait for the connection; the same song (Play
    // pressed while it waits, a try) keeps it until it plays.
    if (_waiting?.id != track.id) _stopWaiting();
    final request = ++_request;
    _idle = false;
    if (record) _endPlay(PlayEnd.skipped);
    final timing = await player.play(track, from: from, retry: retry);
    // A song waiting for the connection: tried again later, or given up
    // (another failure, or too many tries on a line that seems to work).
    var giveUp = false;
    if (request == _request && _waiting?.id == track.id && !timing.ok) {
      _retries++;
      if (timing.noConnection && _retries < maxTries) {
        _scheduleTry();
      } else {
        giveUp = true;
      }
    } else if (request == _request && timing.ok) {
      _stopWaiting();
    }
    final advance = giveUp && _waitRecord;
    if (giveUp) _stopWaiting();
    if (request == _request) {
      if (timing.ok) {
        // History points at library rows; an album's song outside the
        // library has none.
        if (!record) {
          _goOn(track);
        } else if (track.inLibrary) {
          _beginPlay(track, start);
        }
        saveSession();
      } else {
        // Not idle while the song waits for the connection: a song queued
        // meanwhile waits behind it (review finding).
        _idle = _waiting == null;
      }
    }
    notifyListeners();
    // A song auto-advance waited at that cannot play after all: the list
    // moves on, as for any song that cannot play.
    if (advance) unawaited(_onEnded());
    return timing;
  }

  /// While true a song that ends starts again (the lyrics editor is open,
  /// plan 10 I2g), whatever the repeat setting says.
  bool holdSong = false;

  /// A song played to its end: the next one per shuffle and repeat. Songs
  /// that cannot play are skipped, up to [maxSkips] in a row.
  Future<void> _onEnded() async {
    _endPlay(PlayEnd.finished);
    for (var skips = 0; skips < maxSkips; skips++) {
      // The lyrics editor keeps its song playing (plan 10 I2g): the song
      // starts again instead of the next one; the repeat setting stays.
      final held = holdSong ? queue.current : null;
      final fromQueue = held == null && queue.queued.isNotEmpty;
      final track = held ?? queue.next(auto: true);
      if (track == null) {
        _idle = true;
        saveSession();
        return;
      }
      final request = _request + 1;
      final timing = await _play(
        track,
        start: fromQueue ? PlayStart.queued : PlayStart.auto,
      );
      // Stop once a song plays, when the user picked another song meanwhile,
      // or when repeat one would retry the same failing song.
      if (timing.ok || request != _request) return;
      // A lost connection is no reason to skip the song (plan 20 D1): it
      // waits and starts once the connection is back.
      if (timing.noConnection) {
        _wait(
          track,
          record: true,
          start: fromQueue ? PlayStart.queued : PlayStart.auto,
        );
        return;
      }
      if (held != null) return;
      if (queue.repeat == Repeat.one && queue.queued.isEmpty) return;
    }
  }

  /// The song's stream broke off before its end (plan 20 D1): it stays, and
  /// goes on from where it stopped, in the play it already has.
  void _onCut() {
    final track = player.current;
    if (track == null) return;
    player.reportRefused(
      const PlayTiming(
        ok: false,
        cached: false,
        resolveMs: 0,
        toSoundMs: 0,
        error: connectionLostText,
        noConnection: true,
      ),
    );
    _waiting = track;
    _waitRecord = false;
    _retries = 0;
    notifyListeners();
    unawaited(_tryWaiting());
  }

  /// [track] could not start for a lost connection: it waits, and the
  /// next try comes after a while.
  void _wait(Track track, {required bool record, required PlayStart start}) {
    _waiting = track;
    _waitRecord = record;
    _waitStart = start;
    _retries = 0;
    _scheduleTry();
    notifyListeners();
  }

  void _scheduleTry() {
    _retryTimer?.cancel();
    if (_disposed) return;
    final delay = _backDuringTry
        ? Duration.zero
        : retryDelays[(_retries - 1).clamp(0, retryDelays.length - 1)];
    _backDuringTry = false;
    _retryTimer = Timer(delay, () => unawaited(_tryWaiting()));
  }

  void _stopWaiting() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _waiting = null;
  }

  /// The connection is back (offline mode turned off): a song waiting for
  /// it is tried at once.
  void connectionBack() {
    if (_waiting == null) return;
    _retries = 0;
    if (_retrying) {
      _backDuringTry = true;
      return;
    }
    unawaited(_tryWaiting());
  }

  /// One try at the waiting song, from where it stopped. While offline
  /// mode keeps it from playing nothing is tried: [connectionBack] comes
  /// when the connection is back.
  /// With [now] (Play pressed), offline mode does not hold it back: the
  /// refusal then says why.
  Future<void> _tryWaiting({bool now = false}) async {
    _retryTimer?.cancel();
    _retryTimer = null;
    final track = _waiting;
    if (track == null || _retrying || _disposed) return;
    if (player.current?.id != track.id) {
      _stopWaiting();
      return;
    }
    if (!now && !(queue.playable?.call(track) ?? true)) return;
    _retrying = true;
    try {
      await _play(
        track,
        from: player.resumeAt,
        record: _waitRecord,
        start: _waitStart,
        retry: true,
      );
    } finally {
      _retrying = false;
    }
  }

  /// The app closes: the play now loaded ends as closed. Played again in the
  /// next run, it goes on (see [_goOn]).
  void closePlay() => _endPlay(PlayEnd.closed);

  void _beginPlay(Track track, PlayStart start) {
    final log = plays;
    if (log == null) return;
    _open = (
      id: log.beginPlay(track.id, start: start, shuffle: queue.shuffle),
      trackId: track.id,
    );
    _heardMs = 0;
    _soundSinceMs = null;
    if (player.playing.value) _startHearing();
  }

  /// [track] sounds again without a new play: the open play goes on, or the
  /// newest one when it is this song's and the app closed (or crashed)
  /// during it.
  void _goOn(Track track) {
    if (_open?.trackId != track.id) {
      final last = plays?.lastPlay();
      if (last == null ||
          last.trackId != track.id ||
          last.started == null ||
          last.ended == PlayEnd.finished ||
          last.ended == PlayEnd.skipped) {
        return;
      }
      _open = (id: last.id, trackId: track.id);
      _heardMs = last.listenedMs ?? 0;
      _soundSinceMs = null;
    }
    if (player.playing.value) _startHearing();
    _writePlay();
  }

  void _startHearing() {
    if (_open != null) _soundSinceMs ??= _clockMs();
  }

  void _stopHearing() {
    final since = _soundSinceMs;
    if (since == null) return;
    _heardMs += _clockMs() - since;
    _soundSinceMs = null;
  }

  /// Writes the open play's heard time, and [ended] when it ends;
  /// [checkpoint] for the write every few seconds while it plays.
  void _writePlay({PlayEnd? ended, bool checkpoint = false}) {
    final open = _open;
    if (open == null) return;
    final since = _soundSinceMs;
    final heard = _heardMs + (since == null ? 0 : _clockMs() - since);
    plays?.updatePlay(
      open.id,
      listenedMs: heard,
      ended: ended,
      checkpoint: checkpoint,
    );
  }

  void _endPlay(PlayEnd how) {
    if (_open == null) return;
    _stopHearing();
    _writePlay(ended: how);
    _open = null;
    _heardMs = 0;
  }

  @override
  void dispose() {
    player.playing.removeListener(_onPlayingChanged);
    _disposed = true;
    _saveTimer?.cancel();
    _retryTimer?.cancel();
    _ended.cancel();
    _cut.cancel();
    super.dispose();
  }
}
