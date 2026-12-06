/// Playing with the screen off and the lock-screen controls on Android
/// (plan 14 C3). The Android side (android/.../MediaBridge.kt) keeps a media
/// session in a foreground service: the notification and the lock screen
/// show the song and its cover with Previous, Play/Pause and Next, and
/// Android keeps the app running while it plays. This file holds the part
/// that decides: what the session shows, what its buttons do, and how a
/// call, another app's sound or unplugged headphones pause the song.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../library/track.dart';

/// What the lock screen and the notification show.
@immutable
class NowPlaying {
  const NowPlaying({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    required this.positionMs,
    required this.playing,
    required this.loading,
    required this.coverFile,
  });

  /// The song's library id.
  final int id;
  final String title;
  final String artist;
  final String? album;
  final int durationMs;

  /// Where the song was when this was made; Android moves it on by itself
  /// while [playing].
  final int positionMs;

  /// Whether the song plays or is about to (still starting, not paused).
  final bool playing;

  /// Whether the song is still starting (no sound yet).
  final bool loading;

  /// The cover's file on disk; null shows no picture.
  final String? coverFile;

  /// The channel's message to the Android side.
  Map<String, Object?> toMap() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'durationMs': durationMs,
    'positionMs': positionMs,
    'playing': playing,
    'loading': loading,
    'coverFile': coverFile,
  };

  /// The same, apart from the position.
  bool sameShown(NowPlaying other) =>
      id == other.id &&
      title == other.title &&
      artist == other.artist &&
      album == other.album &&
      durationMs == other.durationMs &&
      playing == other.playing &&
      loading == other.loading &&
      coverFile == other.coverFile;
}

/// A button of the session: on the lock screen, in the notification, on
/// headphones or a watch. [seek] comes with a place.
enum MediaCommand { play, pause, next, previous, seek, stop }

/// What Android says about the audio focus (who may play sound now).
enum FocusChange {
  /// The focus came back after a short loss (a call ended).
  gain,

  /// Another app took it for good (another player started).
  loss,

  /// Taken for a while (a call, a voice assistant, a navigation prompt
  /// that wants silence).
  lossTransient,

  /// Another sound plays over ours for a moment; Android lowers our volume
  /// itself, so nothing is done.
  duck,
}

/// What the Android side tells the app.
sealed class MediaEvent {
  const MediaEvent();
}

/// A button was pressed.
class MediaButton extends MediaEvent {
  const MediaButton(this.command, {this.to});
  final MediaCommand command;

  /// Where to move for [MediaCommand.seek].
  final Duration? to;
}

/// The audio focus changed.
class FocusChanged extends MediaEvent {
  const FocusChanged(this.change);
  final FocusChange change;
}

/// Headphones were unplugged or a Bluetooth speaker went away: sound would
/// come out of the phone's speaker next.
class BecameNoisy extends MediaEvent {
  const BecameNoisy();
}

/// The Android side of the session.
abstract interface class MediaSessionPort {
  /// Shows [now] on the lock screen and in the notification.
  Future<void> show(NowPlaying now);

  /// Asks for the audio focus; false when Android refuses (a call is on).
  Future<bool> requestFocus();

  /// Told of every button, focus change and unplugging.
  set onEvent(void Function(MediaEvent event)? handler);
}

/// [MediaSessionPort] over the "ownsemble/media" channel.
class ChannelMediaPort implements MediaSessionPort {
  ChannelMediaPort({this._channel = mediaChannel}) {
    _channel.setMethodCallHandler((call) async {
      final event = mediaEventOf(call.method, call.arguments);
      if (event != null) _onEvent?.call(event);
    });
  }

  static const mediaChannel = MethodChannel('ownsemble/media');
  final MethodChannel _channel;
  void Function(MediaEvent event)? _onEvent;

  @override
  set onEvent(void Function(MediaEvent event)? handler) => _onEvent = handler;

  @override
  Future<void> show(NowPlaying now) =>
      _channel.invokeMethod('show', now.toMap());

  @override
  Future<bool> requestFocus() async =>
      await _channel.invokeMethod<bool>('requestFocus') ?? false;
}

/// The event in a call from the Android side; null for one it does not
/// know (a newer Android side, a wrong message).
MediaEvent? mediaEventOf(String method, Object? arguments) {
  final args = arguments is Map ? arguments : const {};
  switch (method) {
    case 'button':
      final command = MediaCommand.values.asNameMap()[args['command']];
      if (command == null) return null;
      if (command == MediaCommand.seek) {
        final ms = args['ms'];
        if (ms is! int || ms < 0) return null;
        return MediaButton(command, to: Duration(milliseconds: ms));
      }
      return MediaButton(command);
    case 'focus':
      final change = FocusChange.values.asNameMap()[args['change']];
      return change == null ? null : FocusChanged(change);
    case 'noisy':
      return const BecameNoisy();
  }
  return null;
}

/// The player as the session sees it (PlayerService and PlaybackController
/// in the app, fakes in tests).
class SessionPlayer {
  const SessionPlayer({
    required this.current,
    required this.soundWanted,
    required this.loading,
    required this.position,
    required this.duration,
    required this.play,
    required this.pause,
    required this.next,
    required this.previous,
    required this.seek,
  });

  final Track? Function() current;

  /// Whether the song plays or is starting to (a pause while it starts
  /// holds it paused, PlayerService.soundWanted).
  final bool Function() soundWanted;
  final bool Function() loading;
  final Duration Function() position;
  final Duration Function() duration;

  /// Plays (a restored song starts at its place); pressing it again
  /// changes nothing.
  final Future<void> Function() play;

  /// Pauses, also a song still starting; pressing it again changes nothing.
  final Future<void> Function() pause;
  final Future<void> Function() next;
  final Future<void> Function() previous;
  final Future<void> Function(Duration to) seek;
}

/// Keeps the Android media session in step with the player, carries out its
/// buttons, and pauses for calls, other apps and unplugged headphones.
///
/// Interruptions follow Android's guidelines for a music player: another
/// app that starts playing takes over for good (the song pauses and stays
/// paused); a call or a voice assistant pauses it for a while and it goes on
/// by itself afterwards, unless the user played or paused something
/// meanwhile; unplugged headphones pause it. A short sound over ours (a
/// notification) only lowers the volume, which Android does itself.
class PhoneMediaSession {
  PhoneMediaSession({
    required this.port,
    required this.player,
    required this._playing,
    required this._changed,
    required List<Stream<Object?>> moments,
    required Stream<Duration> positions,
    this._storedCover,
    this._fetchCover,
    int Function()? clockMs,
  }) : _clockMs = clockMs ?? _sinceStartMs {
    port.onEvent = _onEvent;
    _playing.addListener(_onPlaying);
    _changed.addListener(refresh);
    _moments = [for (final s in moments) s.listen((_) => refresh())];
    _positions = positions.listen(_onPosition);
  }

  /// A position this far from where the shown one has moved to by now is a
  /// seek or a stall: the session is told, so its bar does not drift.
  static const drift = Duration(milliseconds: 1500);

  /// A song paused by a call goes on after it only if the call was shorter
  /// than this: Media3 keeps the playback service in the foreground this
  /// long after a pause (PlaybackService sets it), and past it Android 12
  /// and later may refuse to bring the service back from the background.
  static const resumeWithin = Duration(minutes: 10);

  /// How long the session's own resume counts as on its way, until mpv
  /// reports the sound.
  static const _resumeReport = Duration(seconds: 2);

  final MediaSessionPort port;
  final SessionPlayer player;
  final ValueListenable<bool> _playing;
  final Listenable _changed;
  final String? Function(String url)? _storedCover;
  final void Function(String url, void Function(String? path) done)?
  _fetchCover;
  final int Function() _clockMs;
  static final _sinceStart = Stopwatch()..start();
  static int _sinceStartMs() => _sinceStart.elapsedMilliseconds;

  late final List<StreamSubscription<Object?>> _moments;
  late final StreamSubscription<Duration> _positions;

  /// What was shown last and when, on [_clockMs]; null until the first song
  /// wanted sound. A song restored from the last run is not shown before it
  /// plays: the lock screen has nothing to offer until then.
  NowPlaying? _shown;
  int _shownAtMs = 0;

  /// Whether the app holds the audio focus.
  bool _hasFocus = false;

  /// Whether a short focus loss paused the song, so it goes on when the
  /// focus comes back, and when it did.
  bool _resumeOnGain = false;
  int _lostAtMs = 0;

  /// When the session itself last resumed the song after a call; null once
  /// mpv reported the sound.
  int? _resumedAtMs;

  bool get _resumeOnItsWay =>
      _resumedAtMs != null &&
      _clockMs() - _resumedAtMs! < _resumeReport.inMilliseconds;

  /// The cover asked for, so it is asked once per song.
  String? _coverAsked;

  /// What was shown last, for checks.
  NowPlaying? get shown => _shown;

  /// Whether the app holds the audio focus, for checks.
  bool get hasFocus => _hasFocus;

  /// Shows the player's state now if it changed (or the position drifted).
  void refresh({bool force = false}) {
    final now = _snapshot();
    if (now == null) return;
    final shown = _shown;
    if (!force &&
        shown != null &&
        shown.sameShown(now) &&
        !_drifted(Duration(milliseconds: now.positionMs))) {
      return;
    }
    _shown = now;
    _shownAtMs = _clockMs();
    unawaited(port.show(now));
  }

  void dispose() {
    port.onEvent = null;
    _playing.removeListener(_onPlaying);
    _changed.removeListener(refresh);
    for (final moment in _moments) {
      unawaited(moment.cancel());
    }
    unawaited(_positions.cancel());
  }

  NowPlaying? _snapshot() {
    final track = player.current();
    if (track == null) return null;
    final wanted = player.soundWanted();
    if (_shown == null && !wanted) return null;
    return NowPlaying(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      durationMs: player.duration().inMilliseconds,
      positionMs: player.position().inMilliseconds,
      playing: wanted,
      loading: player.loading(),
      coverFile: _coverOf(track),
    );
  }

  /// The biggest stored cover of [track]. When the biggest is not on disk
  /// it is fetched (once per song), a smaller one standing in meanwhile,
  /// and the session is shown again once it comes.
  String? _coverOf(Track track) {
    final stored = _storedCover;
    if (stored == null) return null;
    final urls = [...track.largeCovers, ?track.coverUrl];
    String? found;
    for (final url in urls) {
      found = stored(url);
      if (found != null) {
        if (url == urls.first) return found;
        break;
      }
    }
    final fetch = _fetchCover;
    if (urls.isNotEmpty && fetch != null && _coverAsked != urls.first) {
      _coverAsked = urls.first;
      fetch(urls.first, (path) {
        if (path != null && player.current()?.id == track.id) refresh();
      });
    }
    return found;
  }

  /// Whether [position] is not where the shown position has moved to.
  bool _drifted(Duration position) {
    final shown = _shown;
    if (shown == null) return false;
    final elapsed = shown.playing && !shown.loading
        ? _clockMs() - _shownAtMs
        : 0;
    final expected = shown.positionMs + elapsed;
    return (position.inMilliseconds - expected).abs() > drift.inMilliseconds;
  }

  void _onPosition(Duration position) {
    if (_drifted(position)) refresh(force: true);
  }

  /// Sound started or stopped. Sound that starts takes the focus (refused
  /// during a call). Sound the user started means an earlier interruption
  /// no longer resumes anything; the session's own resume, reported late,
  /// does not count (a second call may have come meanwhile). A pause says
  /// nothing: mpv reports the session's own pause late too.
  void _onPlaying() {
    if (_playing.value) {
      if (_resumeOnItsWay) {
        _resumedAtMs = null;
      } else {
        _resumeOnGain = false;
      }
    }
    refresh();
    if (_playing.value && !_hasFocus) unawaited(_takeFocus());
  }

  Future<void> _takeFocus() async {
    try {
      _hasFocus = await port.requestFocus();
    } on Object {
      // An Android side that cannot answer must not silence the app.
      _hasFocus = true;
    }
    if (!_hasFocus) await _act(player.pause);
  }

  /// Runs the session's own [action], then shows the result.
  Future<void> _act(Future<void> Function() action) async {
    await action();
    refresh();
  }

  void _onEvent(MediaEvent event) {
    switch (event) {
      case MediaButton(:final command, :final to):
        unawaited(_onButton(command, to));
      case FocusChanged(:final change):
        unawaited(_onFocus(change));
      case BecameNoisy():
        _resumeOnGain = false;
        unawaited(_act(player.pause));
    }
  }

  Future<void> _onButton(MediaCommand command, Duration? to) async {
    // A button is the user's: an interruption no longer resumes.
    _resumeOnGain = false;
    switch (command) {
      case MediaCommand.play:
        await player.play();
      case MediaCommand.pause:
      case MediaCommand.stop:
        await player.pause();
      case MediaCommand.next:
        await player.next();
      case MediaCommand.previous:
        await player.previous();
      case MediaCommand.seek:
        if (to != null) await player.seek(to);
    }
    refresh(force: true);
  }

  Future<void> _onFocus(FocusChange change) async {
    switch (change) {
      case FocusChange.duck:
        return;
      case FocusChange.loss:
        _hasFocus = false;
        _resumeOnGain = false;
        await _act(player.pause);
      case FocusChange.lossTransient:
        _hasFocus = false;
        // Sounding, starting, or just resumed by the session after an
        // earlier call (mpv has not said so yet).
        if (player.soundWanted() || _resumeOnItsWay) {
          _resumeOnGain = true;
          _lostAtMs = _clockMs();
        }
        await _act(player.pause);
      case FocusChange.gain:
        _hasFocus = true;
        final resume =
            _resumeOnGain &&
            _clockMs() - _lostAtMs < resumeWithin.inMilliseconds;
        _resumeOnGain = false;
        if (resume) {
          _resumedAtMs = _clockMs();
          await _act(player.play);
        }
    }
  }
}
