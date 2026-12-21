/// Which lyrics the Lyrics place shows, fetched when needed (plan 10, C3, E1).
///
/// Lyrics are asked only for the song the place shows (the playing one) and
/// for a song being downloaded: VK refuses many calls in a row (error 9), so
/// never all at once. What the sources answer is kept in the library, so
/// lyrics seen once show again at once and without a network.
///
/// Lyrics belong to one VK upload: they are asked for the upload that plays
/// (the player's first stream route: the account that has the song, or the
/// version chosen for it), so the words and their times fit what is heard.
/// Asks go one at a time, an ask for the same upload is shared, and an ask
/// for a song no longer shown is dropped before it starts (Codex review of
/// session 36).
///
/// Outside sources (E1): when VK has no timed lyrics, LRCLIB is asked, and
/// when it has none either, NetEase and QQ Music together. What shows is the
/// best answer by the user's "timed first" (2026-11-22): VK timed, outside
/// timed, VK plain, outside plain. Every source's answer is stored, so the
/// pick is made again from the stored rows, also offline.
///
/// The chooser (E2, user pick 2026-11-22 "List like Versions"): every
/// source's answer for the song is listed ([choices]), the sources not asked
/// yet are asked ([askAll]), and the user's choice ([use]) is kept per upload
/// and shown instead of the automatic pick until [useAutomatic].
///
/// Fit to this recording (G2): a source's timed lines fitted to the upload's
/// recording are kept per upload and source ([keepFit]) and shown instead
/// of the source's own times ([timedOf]) while they are for these lyrics and
/// this recording. A fit has its own hand offset: the one set for the
/// source's own timing stays for when the fit is undone ([forgetFit]).
///
/// The model's lyrics win (plan 18, user 2026-12-12: "Yes, the model's
/// result wins"): a source's lines fitted to the recording, else the heard
/// words, show over every source's own answer, found before or later and on
/// every device, so a device that asks LRCLIB for the first time never
/// replaces what the model made on another. Only the user's pick in the
/// chooser and their own edit come first. A fitted source is not asked
/// again, so its text, which the fit belongs to, stays.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' show min;

import 'package:flutter/foundation.dart';

import '../library/library_records.dart' show StoredLyrics;
import '../library/track.dart';
import '../library/upload_ref.dart';
import '../vk/vk_client.dart';
import '../vk/vk_lyrics.dart';
import 'fitted_lines.dart';
import 'heard_lyrics.dart';
import 'lyrics.dart';
import 'lyrics_edit.dart';
import 'lyrics_sources.dart';

/// What the Lyrics place shows for its song.
sealed class LyricsState {
  const LyricsState();
}

/// Nothing to show yet: no song, or before the first answer.
class LyricsLoading extends LyricsState {
  const LyricsLoading();
}

/// The song's lyrics. [refreshing] while sources are still asked.
class LyricsShown extends LyricsState {
  const LyricsShown(this.lyrics, {this.refreshing = false});
  final Lyrics lyrics;
  final bool refreshing;
}

/// No source has lyrics for the song. [heard] when "Hear the words" ran
/// and found no words: no singing, or none it could make out (I2e).
class LyricsMissing extends LyricsState {
  const LyricsMissing({this.heard});
  final HeardLyrics? heard;
}

/// Asking failed and nothing is stored. [slowDown] when a source refused
/// more calls for now.
class LyricsFailed extends LyricsState {
  const LyricsFailed(this.reason, {this.slowDown = false});
  final String reason;
  final bool slowDown;
}

/// Stored VK lyrics older than this are shown and asked again in the
/// background (only the time moves when they did not change). Outside
/// lyrics are kept for good: crowd lyrics seldom change.
const lyricsRefreshAfter = Duration(days: 30);

/// A source's word that it has no lyrics for a song is trusted this long;
/// VK adds lyrics to songs now and then, LRCLIB grows every day.
const lyricsMissingRecheckAfter = Duration(days: 7);

/// The fetch time schema 26 gives found outside lyrics kept before word
/// times were read (plan 10 J4): they are asked once more when they show.
const lyricsWordsDueAtMs = 0;

/// The VK upload a song's lyrics are asked for: its key, its access key and
/// the account to ask through (null when no account of it is logged in:
/// stored lyrics still show). Outside sources store their answer under the
/// same key.
typedef LyricsRoute = ({String key, String? accessKey, VkApiCall? call});

/// The route of [track]'s own row through [apiOfSource]: for tests and
/// tools; the app asks the player which upload plays.
LyricsRoute? Function(Track track) lyricsRouteBySource(
  VkApiCall? Function(int sourceId) apiOfSource,
) => (track) {
  final key = track.sourceKey;
  if (track.source != TrackSource.vk || key == null || key.isEmpty) {
    return null;
  }
  return (
    key: key,
    accessKey: track.accessKey,
    call: apiOfSource(track.sourceId),
  );
};

/// How one source stands for the song in the chooser.
enum LyricsChoiceStatus {
  /// Never asked for this song.
  notAsked,

  /// Being asked now (with nothing stored yet).
  asking,

  /// Its lyrics are stored.
  found,

  /// It said it has none.
  none,

  /// Asking it failed and nothing is stored.
  failed,
}

/// One source's lyrics for the song shown, as the chooser lists them.
class LyricsChoice {
  const LyricsChoice({
    required this.source,
    required this.status,
    this.lyrics,
    this.artist,
    this.title,
    this.seconds,
    this.lengthDiff,
    this.otherVersion = false,
    this.exact = false,
    this.asking = false,
  });

  /// 'vk', 'lrclib', 'netease' or 'qq'.
  final String source;
  final LyricsChoiceStatus status;
  final Lyrics? lyrics;

  /// The names and length of the source's song the lyrics belong to (VK:
  /// the song's own).
  final String? artist;
  final String? title;
  final int? seconds;

  /// Seconds between that length and the played song's; null when unknown.
  final int? lengthDiff;

  /// Another version's lyrics (G4a): a song of another length.
  final bool otherVersion;

  /// Whether the names agree exactly (not only after transliteration).
  final bool exact;

  /// Whether the source is being asked again while its lyrics show.
  final bool asking;

  String get label => lyricsSourceLabel(source);
}

/// An ask dropped before it started: its song is no longer shown.
/// Why a kept fit of a source's lines does not place them on this device
/// (plan 18 B2).
enum FitMissReason {
  /// The fit is for another text from the source than the one stored here.
  otherWords,

  /// The fit is for these words, but the file stored here is not the size
  /// of the recording that was fitted (StoredFit.audioBytes).
  otherRecording,

  /// The fit is kept for another upload of the song: another account's
  /// copy, or another version picked to play.
  otherUpload,
}

/// A kept fit that does not hold here, and why (plan 18 B2).
class FitMiss {
  const FitMiss(this.reason, {required this.fromAnotherDevice});

  final FitMissReason reason;

  /// The fit came from another of the user's devices by sync.
  final bool fromAnotherDevice;
}

class _Dropped implements Exception {
  const _Dropped();
}

/// One press of "earlier" or "later" moves timed lines this much (F1), as
/// in VLC's subtitle delay and Musixmatch's sync.
const lyricsOffsetStepMs = 500;

/// Lines move at most this far either way: past it the words belong to
/// another version.
const lyricsOffsetLimitMs = 60000;

class LyricsController extends ChangeNotifier {
  LyricsController({
    required this.load,
    required this.save,
    required this.routeOf,
    this.sources = const [],
    this.loadPick,
    this.savePick,
    this.loadOffset,
    this.saveOffset,
    this.loadFit,
    this.saveFit,
    this.audioBytesOf,
    this.audioSecondsOf,
    this.loadFitChoice,
    this.saveFitChoice,
    this.uploadKeysOf,
    this.fitFromAnotherDevice,
    this.loadHeard,
    this.edits,
    int Function()? now,
    this.log,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// The stored lyrics of a song (LibraryStore.lyricsOf).
  final StoredLyrics? Function(String source, String ref) load;

  /// Keeps a source's answer (LibraryStore.saveLyrics).
  final void Function(
    String source,
    String ref,
    Lyrics? lyrics, {
    String? md5,
    String? meta,
  })
  save;

  /// The upload a song's lyrics come from; null when no source can have
  /// them (a generated song).
  final LyricsRoute? Function(Track track) routeOf;

  /// The outside sources in the order they are asked (outsideLyricsSources):
  /// the first alone after VK, the others together after it.
  final List<OutsideLyricsSource> sources;

  /// The source the user chose for an upload (LibraryStore.lyricsPickOf).
  final String? Function(String ref)? loadPick;

  /// Keeps the user's choice, null for automatic (LibraryStore
  /// .saveLyricsPick). Without it choices last for this run only.
  final void Function(String ref, String? source)? savePick;

  /// Choices made in this run when no [savePick] keeps them.
  final _picks = <String, String?>{};

  /// How far the user moved a source's timed lines for an upload
  /// (LibraryStore.lyricsOffsetOf), milliseconds, > 0 later (F1).
  final int Function(String ref, String source)? loadOffset;

  /// Keeps a moved timing, 0 to forget it (LibraryStore.saveLyricsOffset).
  /// Without it offsets last for this run only.
  final void Function(String ref, String source, int offsetMs)? saveOffset;

  /// Offsets set in this run when no [saveOffset] keeps them, as
  /// "upload key|source".
  final _offsets = <String, int>{};

  /// A source's lines fitted to an upload's recording (LibraryStore
  /// .lyricsFitOf), and keeping one, null to forget it (.saveLyricsFit).
  /// Without [saveFit] fits last for this run only.
  final StoredFit? Function(String ref, String source)? loadFit;
  final void Function(String ref, String source, StoredFit? fit)? saveFit;
  final _fits = <String, StoredFit>{};

  /// The size of a song's stored audio file, null when none is stored: a
  /// fit of another file is not used.
  final int? Function(Track track)? audioBytesOf;

  /// How long a song's stored file plays (mp3_length.dart measureFile),
  /// null when none is stored or it cannot be read: a fit holds on a copy
  /// of another size that plays as long as the fitted file (plan 18 B3a).
  /// Asked only when the sizes differ.
  final double? Function(Track track)? audioSecondsOf;

  /// The user's choice on this device for a source's fit of an upload
  /// (plan 18 B3b; LibraryStore.lyricsFitChoiceOf): true uses it although
  /// it does not hold here, false never uses it, null is automatic; and
  /// keeping one (.saveLyricsFitChoice). Without [saveFitChoice] choices
  /// last for this run only.
  final bool? Function(String ref, String source)? loadFitChoice;
  final void Function(String ref, String source, bool? use)? saveFitChoice;
  final _fitChoices = <String, bool>{};

  bool? _fitChoiceAt(String key, String source) => saveFitChoice == null
      ? _fitChoices['$key|$source']
      : loadFitChoice?.call(key, source);

  /// The kept fit that places [lyrics] for the upload [key] (plan 18 B3):
  /// none when the user turned it off on this device; else this upload's
  /// fit for these words on this file ([track] null: the file is not
  /// checked), or, when the user chose to use it anyway, this upload's fit
  /// for these words on any file, or another upload's.
  StoredFit? _usedFit(String key, Track? track, Lyrics lyrics) {
    final source = lyrics.source;
    final choice = _fitChoiceAt(key, source);
    if (choice == false) return null;
    final fit = _fitAt(key, source);
    if (fit != null && fit.isFor(lyrics)) {
      if (choice == true) {
        // Used anyway: only a fit that moved lines; a failed one here
        // leaves room for another upload's (review of B3).
        if (fit.fits) return fit;
      } else if (track == null || _isFittedFile(fit, track)) {
        return fit;
      }
    }
    if (choice != true || track == null) return null;
    for (final other in uploadKeysOf?.call(track) ?? const <String>[]) {
      if (other == key) continue;
      final found = _fitAt(other, source);
      if (found != null && found.fits && found.isFor(lyrics)) return found;
    }
    return null;
  }

  /// Whether the file stored for [track] is the recording [fit] was made
  /// on: none is stored (it streams), it has the fitted size, or it plays
  /// as long (plan 18 B3a).
  bool _isFittedFile(StoredFit fit, Track track) {
    final bytes = audioBytesOf?.call(track);
    if (bytes == null || bytes == fit.audioBytes) return true;
    return fit.playsAsLong(
      audioSecondsOf?.call(track),
      listedSeconds: track.durationSec,
    );
  }

  /// Every upload a song may play from on any device (its copies, the
  /// version picked to play): a fit kept for one of them that is not the
  /// one [routeOf] gives here is named as such ([fitMissOf]).
  final Iterable<String> Function(Track track)? uploadKeysOf;

  /// Whether the kept fit of a source's lines for an upload came from
  /// another device (LibraryStore.lyricsFitFromAnotherDevice).
  final bool Function(String ref, String source)? fitFromAnotherDevice;

  /// What "Hear the words" heard in an upload (LibraryStore
  /// .heardLyricsOf), I2e. Kept apart from the sources: the chooser's
  /// [choices] and every ask leave it alone. Its words show over every
  /// source's (plan 18) unless a fitted source shows or the user picks one.
  final HeardLyrics? Function(String ref)? loadHeard;

  /// Where the user's own edits are kept (LibraryStore), I2g. An edit is
  /// kept apart from the sources like heard words, and shows first: over
  /// the automatic pick and heard words, until the user picks a source.
  final LyricsEditStore? edits;

  /// Edits read from [edits], by upload key, with their lines as shown;
  /// only this controller changes edits, so it drops an entry when it does.
  final _editCache = <String, ({LyricsEdit? edit, Lyrics? shown})>{};

  /// Sources being asked by [askAll], and those whose ask failed, as
  /// "upload key|source".
  final _choiceAsking = <String>{};
  final _choiceFailed = <String>{};

  /// One line to perf.log: times and outcomes only, never words or keys.
  final void Function(String line)? log;

  final int Function() _now;

  Track? _track;
  LyricsState _state = const LyricsLoading();

  /// Raised for every new ask for the place, so an answer for a song no
  /// longer shown is dropped.
  int _asking = 0;

  /// The upload whose lyrics the place shows (or waits for).
  String? _shownKey;

  /// Picks running or waiting, by upload key: a second ask shares the first.
  final _asks = <String, Future<Lyrics?>>{};

  /// The end of the line of picks: each waits for the one before.
  Future<void> _line = Future<void>.value();

  /// The last pick's failure for an upload when stored lyrics covered it,
  /// for [askSongLyrics]; by upload key.
  final _coveredFailures = <String, Object>{};

  /// The song the place shows.
  Track? get track => _track;

  LyricsState get state => _state;

  /// The sources in turn: VK, then the first outside source, then the
  /// others together. The walk stops after the first stage that gives timed
  /// lyrics.
  List<List<String>> get _stages => [
    ['vk'],
    if (sources.isNotEmpty) [sources.first.id],
    if (sources.length > 1) [for (final source in sources.skip(1)) source.id],
  ];

  /// Shows the lyrics of [track] (the playing song; null for none): stored
  /// ones at once, else asked. The same song from the same upload again
  /// changes nothing, unless [again] (the place opened anew): then a
  /// failure or an old answer is looked at again. The same song from
  /// another upload (another version chosen: the player starts the same
  /// row again) shows that upload's lyrics (Codex review, session 54).
  void show(Track? track, {bool again = false}) {
    final route = track == null ? null : routeOf(track);
    final sameSong =
        track != null &&
        _track != null &&
        track.id == _track!.id &&
        track.sourceKey == _track!.sourceKey &&
        route?.key == _shownKey;
    if (sameSong && !(again && _state is! LyricsShown)) return;
    _track = track;
    _asking++;
    if (track == null) {
      _shownKey = null;
      _set(const LyricsLoading());
      return;
    }
    if (route == null) {
      _shownKey = null;
      _set(const LyricsMissing());
      return;
    }
    _shownKey = route.key;
    final picked = _ownLyrics(route.key);
    if (picked != null) {
      _set(LyricsShown(picked));
      return;
    }
    final unasked = _pickUnasked(route.key);
    if (unasked != null) {
      final meanwhile =
          _editLyrics(route.key) ??
          _modelLyrics(route.key) ??
          _storedPick(route.key).best;
      _set(_whileAsking(route.key, meanwhile));
      unawaited(_askPicked(route, track, unasked));
      return;
    }
    final stored = _storedPick(route.key);
    final best = stored.best;
    if (!stored.mustAsk) {
      _set(best == null ? _withoutSources(route.key) : LyricsShown(best));
      return;
    }
    _set(_whileAsking(route.key, best));
    unawaited(_ask(route, track));
  }

  /// Shows the shown song's lyrics again from what is stored, after
  /// another device's picks, edits, fits or heard words arrived (plan 15).
  void storedChanged() {
    final track = _track;
    if (track == null) return;
    _shownKey = null;
    show(track);
  }

  /// Asks again for the song shown, after a failure.
  void retry() {
    final track = _track;
    final route = track == null ? null : routeOf(track);
    if (track == null || route == null) return;
    _asking++;
    _set(const LyricsLoading());
    unawaited(_ask(route, track));
  }

  /// Fetches and keeps [track]'s lyrics so a downloaded song has them
  /// offline, unless timed lyrics are stored already or every source the
  /// walk reaches answered lately. Failures are ignored.
  Future<void> keepFor(Track track) async {
    final route = routeOf(track);
    if (route == null) return;
    final stored = _storedPick(route.key);
    if (!stored.mustAsk || stored.settled) return;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        await _shared(route, track);
        return;
      } on _Dropped {
        // It shared an ask of the place that was dropped: ask on its own.
        continue;
      } on Object {
        return; // The place asks again when it is opened with a network.
      }
    }
  }

  Future<void> _ask(LyricsRoute route, Track track) async {
    final asking = _asking;
    final clock = Stopwatch()..start();
    try {
      final lyrics = await _shared(
        route,
        track,
        // The upload shown when the pick's turn comes, whichever ask of the
        // place started it (A, then B, then A again shares the first pick).
        wanted: () => _shownKey == route.key,
        // A better answer while the walk goes on shows at once (VK's words
        // first, then LRCLIB's timed lines).
        onBetter: (lyrics) {
          if (asking == _asking &&
              _shownKey == route.key &&
              _ownLyrics(route.key) == null) {
            _set(LyricsShown(lyrics, refreshing: true));
          }
        },
      );
      log?.call(
        'lyrics pick '
        '${lyrics == null ? 'none' : '${lyrics.source} ${_kind(lyrics)}'} '
        '${clock.elapsedMilliseconds} ms',
      );
      if (asking != _asking) return;
      final shown = _ownLyrics(route.key) ?? lyrics;
      _set(shown == null ? _withoutSources(route.key) : LyricsShown(shown));
    } on _Dropped {
      return;
    } on Object catch (error) {
      if (asking != _asking) return;
      final shown = _state;
      if (shown is LyricsShown) {
        // What is stored stays; it is asked again next time.
        _set(LyricsShown(shown.lyrics));
        return;
      }
      // "No singing found" says more than a failed ask.
      if (_heardOf(route.key) != null) {
        _set(_withoutSources(route.key));
        return;
      }
      _set(_failedOf(error));
    }
  }

  /// What a failed ask shows: a "wait a minute" from VK or the sources
  /// apart from other failures.
  static LyricsFailed _failedOf(Object error) => switch (error) {
    VkException(:final slowDown) when slowDown => const LyricsFailed(
      'VK asks to wait a minute before more lyrics.',
      slowDown: true,
    ),
    LyricsSourceException(:final slowDown) when slowDown => const LyricsFailed(
      'The lyrics sources ask to wait a minute.',
      slowDown: true,
    ),
    _ => LyricsFailed(_reasonOf(error)),
  };

  /// The pick for [route]'s upload: a running one is shared, a new one waits
  /// its turn and, when [wanted] says no by then, is dropped unasked.
  Future<Lyrics?> _shared(
    LyricsRoute route,
    Track track, {
    bool Function()? wanted,
    void Function(Lyrics lyrics)? onBetter,
  }) {
    final running = _asks[route.key];
    if (running != null) return running;
    final ask = _line.then((_) {
      if (wanted != null && !wanted()) throw const _Dropped();
      return _pick(route, track, onBetter: onBetter);
    });
    _line = ask.then<void>((_) {}, onError: (Object _) {});
    _asks[route.key] = ask;
    // Block bodies: Map.remove returns the (failing) ask, which must not
    // become this chain's result.
    unawaited(
      ask.then<void>(
        (_) {
          _asks.remove(route.key);
        },
        onError: (Object _) {
          _asks.remove(route.key);
        },
      ),
    );
    return ask;
  }

  /// What one source has stored for [key]: its lyrics and facts, and
  /// whether it must be asked (never asked, an old "none", old VK lyrics).
  ({Lyrics? lyrics, String? meta, bool ask}) _storedOf(
    String source,
    String key,
  ) {
    final stored = load(source, key);
    if (stored == null) return (lyrics: null, meta: null, ask: true);
    final age = _now() - stored.fetchedAtMs;
    final lyrics = stored.lyrics;
    if (lyrics != null) {
      // Lyrics the model fitted stay as they are (plan 18).
      if (_fitHolds(source, key, lyrics)) {
        return (lyrics: lyrics, meta: stored.meta, ask: false);
      }
      // Another version is asked again like a "none": the source may have
      // the song's own length by now (Codex review).
      final old = source == 'vk'
          ? age > lyricsRefreshAfter.inMilliseconds
          : stored.fetchedAtMs == lyricsWordsDueAtMs ||
                _isOtherVersion(stored.meta) &&
                    age > lyricsMissingRecheckAfter.inMilliseconds;
      return (lyrics: lyrics, meta: stored.meta, ask: old);
    }
    return (
      lyrics: null,
      meta: null,
      ask: age > lyricsMissingRecheckAfter.inMilliseconds,
    );
  }

  /// The pick from stored rows only, and whether a source the walk reaches
  /// must still be asked.
  ({Lyrics? best, bool settled, bool mustAsk}) _storedPick(String key) {
    final pick = _Best(_rank);
    var mustAsk = false;
    for (final stage in _stages) {
      for (final source in stage) {
        final stored = _storedOf(source, key);
        final lyrics = stored.lyrics;
        if (lyrics != null) pick.consider(lyrics, stored.meta);
        if (stored.ask) mustAsk = true;
      }
      if (pick.settled) break;
    }
    return (best: pick.best, settled: pick.settled, mustAsk: mustAsk);
  }

  /// Walks the sources for [route]'s upload: stored answers first, asking
  /// only what is missing or old, stopping after the first stage with timed
  /// lyrics. Returns the best lyrics or null; throws only when nothing was
  /// found and some source failed (VK's failure first: it names the reason
  /// best).
  Future<Lyrics?> _pick(
    LyricsRoute route,
    Track track, {
    void Function(Lyrics lyrics)? onBetter,
  }) async {
    final pick = _Best(_rank, onBetter: onBetter);
    final failures = <(String, Object)>[];
    final names = SongNames(
      artist: track.artist,
      title: track.title,
      album: track.album,
      seconds: track.durationSec,
    );
    Future<void> walk(String source) async {
      final stored = _storedOf(source, route.key);
      final storedLyrics = stored.lyrics;
      if (!stored.ask) {
        if (storedLyrics != null) pick.consider(storedLyrics, stored.meta);
        return;
      }
      // Asked again: the answer takes the stored lyrics' place (an answer
      // of the same rank must not lose to the copy it refreshes); they
      // count only when the ask fails.
      final clock = Stopwatch()..start();
      try {
        final (lyrics, meta) = source == 'vk'
            ? await _askVk(route)
            : await _askOutside(
                source,
                route.key,
                names,
                // Found lyrics asked again for their word times (schema
                // 26) are kept when the source now says none.
                keepFound:
                    load(source, route.key)?.fetchedAtMs == lyricsWordsDueAtMs,
              );
        log?.call(
          'lyrics $source ${lyrics == null ? 'none' : _kind(lyrics)} '
          '${clock.elapsedMilliseconds} ms',
        );
        if (lyrics != null) pick.consider(lyrics, meta);
      } on Object catch (error) {
        log?.call(
          'lyrics $source failed ${error.runtimeType}'
          '${error is VkException ? ' ${error.code}' : ''} '
          '${clock.elapsedMilliseconds} ms',
        );
        failures.add((source, error));
        if (storedLyrics != null) pick.consider(storedLyrics, stored.meta);
      }
    }

    for (final stage in _stages) {
      await Future.wait([for (final source in stage) walk(source)]);
      if (pick.settled) break;
    }
    if (failures.isNotEmpty) {
      final vk = failures.where((failure) => failure.$1 == 'vk');
      final first = (vk.isNotEmpty ? vk.first : failures.first).$2;
      if (pick.best == null) throw first;
      // Stored lyrics cover the failure; a run over many songs still
      // needs to hear a "wait a minute" (plan 11 F2, review finding).
      _coveredFailures[route.key] = first;
    } else {
      _coveredFailures.remove(route.key);
    }
    return pick.best;
  }

  /// Asks VK and keeps its answer. A "none" (or a reply without words)
  /// never erases lyrics stored before: they stay for offline use, only
  /// their time moves.
  Future<(Lyrics?, String?)> _askVk(LyricsRoute route) async {
    final fitted = _keptFitted('vk', route.key);
    if (fitted != null) return fitted;
    // A version on another service (plan 24 B2b): VK cannot read its key.
    if (!isVkUploadKey(route.key)) return (null, null);
    final call = route.call;
    if (call == null) throw StateError('no VK account for this song');
    final answer = await fetchVkLyrics(
      call,
      sourceKey: route.key,
      accessKey: route.accessKey,
    );
    switch (answer) {
      case VkLyricsFound(:final lyrics, :final md5):
        save('vk', route.key, lyrics, md5: md5);
        return (lyrics, null);
      case VkLyricsNone():
        final kept = load('vk', route.key);
        final keptLyrics = kept?.lyrics;
        if (keptLyrics != null) {
          save('vk', route.key, keptLyrics, md5: kept!.md5);
          return (keptLyrics, null);
        }
        save('vk', route.key, null);
        return (null, null);
    }
  }

  /// Asks an outside source and keeps its answer.
  ///
  /// With [keepFound] (the chooser asking again) a "none" does not erase
  /// lyrics stored before: they stay, only their time moves, as VK's.
  Future<(Lyrics?, String?)> _askOutside(
    String source,
    String key,
    SongNames names, {
    bool keepFound = false,
  }) async {
    final fitted = _keptFitted(source, key);
    if (fitted != null) return fitted;
    final found = await sources
        .firstWhere((outside) => outside.id == source)
        .find(names);
    if (found == null) {
      final kept = keepFound ? load(source, key) : null;
      final keptLyrics = kept?.lyrics;
      if (keptLyrics != null) {
        save(source, key, keptLyrics, meta: kept!.meta);
        return (keptLyrics, kept.meta);
      }
      save(source, key, null);
      return (null, null);
    }
    if (found.otherVersion) {
      // Another version never replaces lyrics of the song's own length
      // stored before (Codex review: the chooser's ask again); only their
      // time moves.
      final kept = load(source, key);
      final keptLyrics = kept?.lyrics;
      if (keptLyrics != null && !_isOtherVersion(kept!.meta)) {
        save(source, key, keptLyrics, meta: kept.meta);
        return (keptLyrics, kept.meta);
      }
    }
    final meta = found.metaToJson();
    save(source, key, found.lyrics, meta: meta);
    return (found.lyrics, meta);
  }

  /// Every source in the order they are asked: VK, then the outside ones.
  List<String> get _allSources => [
    'vk',
    for (final source in sources) source.id,
  ];

  /// The source the user chose for [key], or null (automatic).
  String? _pickOf(String key) =>
      savePick == null ? _picks[key] : loadPick?.call(key);

  /// The lyrics the user chose for [key], when that source still has them
  /// stored; null means the automatic pick shows.
  Lyrics? _pickedLyrics(String key) {
    final source = _pickOf(key);
    return source == null ? null : _lyricsOf(source, key);
  }

  /// The source the user chose for the song shown, while its lyrics are
  /// stored; null when the automatic pick shows.
  String? get chosen {
    final key = _shownKey;
    if (key == null || _pickedLyrics(key) == null) return null;
    return _pickOf(key);
  }

  /// The source the automatic pick takes for the song shown, from what is
  /// stored; null when none has lyrics.
  String? get automatic {
    final key = _shownKey;
    if (key == null) return null;
    if (_editLyrics(key) != null) return editedSource;
    final model = _modelLyrics(key);
    if (model != null) return model.source;
    return _storedPick(key).best?.source;
  }

  /// Every source's answer for the song shown, for the chooser: found
  /// lyrics best first (the automatic pick's order), then the sources
  /// being asked, without lyrics, failed or not asked, in asking order.
  List<LyricsChoice> get choices {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return const [];
    final found = <(int, LyricsChoice)>[];
    final rest = <LyricsChoice>[];
    for (final source in _allSources) {
      final stored = load(source, key);
      final lyrics = stored?.lyrics;
      final asking = _choiceAsking.contains('$key|$source');
      if (lyrics != null) {
        found.add((
          _rank(lyrics, stored!.meta),
          _choiceOf(source, lyrics, stored.meta, track, asking: asking),
        ));
        continue;
      }
      rest.add(
        LyricsChoice(
          source: source,
          status: asking
              ? LyricsChoiceStatus.asking
              : _choiceFailed.contains('$key|$source')
              ? LyricsChoiceStatus.failed
              : stored == null
              ? LyricsChoiceStatus.notAsked
              : LyricsChoiceStatus.none,
        ),
      );
    }
    found.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final (_, choice) in found) choice, ...rest];
  }

  LyricsChoice _choiceOf(
    String source,
    Lyrics lyrics,
    String? meta,
    Track track, {
    required bool asking,
  }) {
    if (source == 'vk') {
      return LyricsChoice(
        source: source,
        status: LyricsChoiceStatus.found,
        lyrics: lyrics,
        artist: track.artist,
        title: track.title,
        seconds: track.durationSec,
        lengthDiff: 0,
        exact: true,
        asking: asking,
      );
    }
    Map<Object?, Object?> facts = const {};
    try {
      final decoded = meta == null ? null : jsonDecode(meta);
      if (decoded is Map) facts = decoded;
    } on FormatException {
      // Unreadable facts: the lyrics are listed without names.
    }
    return LyricsChoice(
      source: source,
      status: LyricsChoiceStatus.found,
      lyrics: lyrics,
      artist: facts['artist'] as String?,
      title: facts['title'] as String?,
      seconds: (facts['seconds'] as num?)?.toInt(),
      lengthDiff: (facts['diff'] as num?)?.toInt(),
      otherVersion: facts['other'] == true,
      exact: facts['exact'] == true,
      asking: asking,
    );
  }

  /// Asks every source not stored yet or due again for the song shown (all
  /// of them with [again]: the chooser's refresh), each answer shown as it
  /// comes. A "none" never erases lyrics found before.
  Future<void> askAll({bool again = false}) async {
    final track = _track;
    final route = track == null ? null : routeOf(track);
    if (track == null || route == null) return;
    final key = route.key;
    final wanted = [
      for (final source in _allSources)
        if (!_choiceAsking.contains('$key|$source') &&
            (again || _storedOf(source, key).ask))
          source,
    ];
    if (wanted.isEmpty) return;
    for (final source in wanted) {
      _choiceAsking.add('$key|$source');
      _choiceFailed.remove('$key|$source');
    }
    notifyListeners();
    final names = SongNames(
      artist: track.artist,
      title: track.title,
      album: track.album,
      seconds: track.durationSec,
    );
    Future<void> askOne(String source) async {
      final clock = Stopwatch()..start();
      try {
        final (lyrics, _) = source == 'vk'
            ? await _askVk(route)
            : await _askOutside(source, key, names, keepFound: true);
        log?.call(
          'lyrics choose $source ${lyrics == null ? 'none' : _kind(lyrics)} '
          '${clock.elapsedMilliseconds} ms',
        );
      } on Object catch (error) {
        log?.call(
          'lyrics choose $source failed ${error.runtimeType} '
          '${clock.elapsedMilliseconds} ms',
        );
        _choiceFailed.add('$key|$source');
      } finally {
        _choiceAsking.remove('$key|$source');
        if (_shownKey == key) notifyListeners();
      }
    }

    // Not in the line of picks: a slow source here (QQ took 6 s, lyrics-41a)
    // must not hold up the next song's lyrics. It only waits for a pick of
    // this same upload, so no source is asked twice at once; one VK call
    // more is no flood.
    try {
      await _asks[key];
    } on Object {
      // The pick's failure is the place's to show; the chooser asks anew.
    }
    // What that pick asked meanwhile is not asked again.
    final still = [
      for (final source in wanted)
        if (again || _storedOf(source, key).ask) source,
    ];
    for (final source in wanted.where((source) => !still.contains(source))) {
      _choiceAsking.remove('$key|$source');
    }
    await Future.wait([for (final source in still) askOne(source)]);
    // What shows may change: a source asked for the first time can beat the
    // automatic pick. A pick still running for the song sets it itself.
    if (_shownKey != key || _asks.containsKey(key)) return;
    final current = _state;
    final shown =
        _ownLyrics(key) ??
        _storedPick(key).best ??
        (current is LyricsShown ? current.lyrics : null);
    if (shown != null) {
      _set(LyricsShown(shown));
    } else if (current is! LyricsFailed) {
      _set(_withoutSources(key));
    }
  }

  /// Shows [source]'s stored lyrics for the song shown and keeps that
  /// choice for its upload.
  void use(String source) {
    final key = _shownKey;
    if (key == null) return;
    final lyrics = _lyricsOf(source, key);
    if (lyrics == null) return;
    _keepPick(key, source);
    log?.call('lyrics use $source');
    _asking++;
    _set(LyricsShown(lyrics));
  }

  /// Forgets the user's choice for the song shown: the automatic pick shows
  /// again (asked when stored rows are missing or old).
  void useAutomatic() {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return;
    _keepPick(key, null);
    log?.call('lyrics use automatic');
    _asking++;
    // The user's edit is shown first by the automatic pick too (I2g), then
    // what the model made (plan 18).
    final own = _editLyrics(key) ?? _modelLyrics(key);
    if (own != null) {
      _set(LyricsShown(own));
      return;
    }
    final stored = _storedPick(key);
    final best = stored.best;
    final route = routeOf(track);
    if (!stored.mustAsk || route == null) {
      _set(best == null ? _withoutSources(key) : LyricsShown(best));
      return;
    }
    _set(_whileAsking(key, best));
    unawaited(_ask(route, track));
  }

  /// The heard version of [key] (I2e), when one is kept.
  HeardLyrics? _heardOf(String key) => loadHeard?.call(key);

  /// [source]'s lyrics stored for [key]; for [heardSource] the heard words,
  /// for [editedSource] the user's edit as it shows.
  Lyrics? _lyricsOf(String source, String key) => switch (source) {
    heardSource => _heardOf(key)?.lyrics,
    editedSource => _editLyrics(key),
    _ => load(source, key)?.lyrics,
  };

  /// The user's edit of [key] (I2g) with its lines as shown, read once.
  ({LyricsEdit? edit, Lyrics? shown}) _editEntry(String key) =>
      _editCache[key] ??= switch (edits?.editOf(key)) {
        final edit? => (edit: edit, shown: editForShow(edit.lines)),
        null => (edit: null, shown: null),
      };

  Lyrics? _editLyrics(String key) => _editEntry(key).shown;

  /// What shows for [key] before any source's own answer: a source the
  /// user picked, else their edit, else what the model made (plan 18);
  /// null leaves it to the automatic pick.
  Lyrics? _ownLyrics(String key) {
    final picked = _pickedLyrics(key);
    if (picked != null) return picked;
    // A pick made on another device of a source this one never asked:
    // nothing comes first until that source has answered ([show] asks it).
    if (_pickUnasked(key) != null) return null;
    return _editLyrics(key) ?? _modelLyrics(key);
  }

  /// The source the user picked for [key] when this device never asked it
  /// (picks sync, source answers do not: review of plan 18), else null.
  String? _pickUnasked(String key) {
    final source = _pickOf(key);
    if (source == null || !_allSources.contains(source)) return null;
    return load(source, key) == null ? source : null;
  }

  /// Asks [source], the user's pick that this device never asked, then
  /// shows what is stored: its lyrics, or what comes first without them.
  Future<void> _askPicked(LyricsRoute route, Track track, String source) async {
    final asking = _asking;
    final clock = Stopwatch()..start();
    try {
      final (lyrics, _) = source == 'vk'
          ? await _askVk(route)
          : await _askOutside(
              source,
              route.key,
              SongNames(
                artist: track.artist,
                title: track.title,
                album: track.album,
                seconds: track.durationSec,
              ),
            );
      log?.call(
        'lyrics picked $source ${lyrics == null ? 'none' : _kind(lyrics)} '
        '${clock.elapsedMilliseconds} ms',
      );
    } on Object catch (error) {
      log?.call(
        'lyrics picked $source failed ${error.runtimeType} '
        '${clock.elapsedMilliseconds} ms',
      );
    }
    if (asking != _asking || _shownKey != route.key) return;
    final own =
        _ownLyrics(route.key) ??
        _editLyrics(route.key) ??
        _modelLyrics(route.key);
    if (own != null) {
      _set(LyricsShown(own));
      return;
    }
    // The pick has nothing (or could not be asked): the automatic pick,
    // asking the sources as usual.
    final stored = _storedPick(route.key);
    final best = stored.best;
    if (!stored.mustAsk) {
      _set(best == null ? _withoutSources(route.key) : LyricsShown(best));
      return;
    }
    _set(_whileAsking(route.key, best));
    await _ask(route, track);
  }

  /// What the model made for [key] (plan 18): a source's lyrics with a fit
  /// kept for them as stored, else the heard words.
  Lyrics? _modelLyrics(String key) =>
      _fittedLyrics(key) ?? _heardOf(key)?.lyrics;

  /// A source's stored lyrics for [key] that a kept fit placed on the
  /// recording, in asking order. The recording's size is checked only for
  /// the song shown (its track says which file is stored).
  Lyrics? _fittedLyrics(String key) {
    final track = _shownKey == key ? _track : null;
    for (final source in _allSources) {
      // Most songs have no fit and no choice: nothing is read for them.
      if (_fitAt(key, source) == null && _fitChoiceAt(key, source) != true) {
        continue;
      }
      final lyrics = load(source, key)?.lyrics;
      if (lyrics != null && (_usedFit(key, track, lyrics)?.fits ?? false)) {
        return lyrics;
      }
    }
    return null;
  }

  /// Whether a kept fit placed [source]'s lyrics for [key] as stored
  /// ([lyrics] when read already): then they are not asked again.
  bool _fitHolds(String source, String key, [Lyrics? lyrics]) {
    final fit = _fitAt(key, source);
    if (fit == null || !fit.fits) return false;
    final stored = lyrics ?? load(source, key)?.lyrics;
    return stored != null && fit.isFor(stored);
  }

  /// [source]'s stored answer for [key] when a fit holds it (only its time
  /// moves), else null: asking would replace the text the fit is for.
  (Lyrics?, String?)? _keptFitted(String source, String key) {
    if (!_fitHolds(source, key)) return null;
    final kept = load(source, key)!;
    save(source, key, kept.lyrics, md5: kept.md5, meta: kept.meta);
    return (kept.lyrics, kept.meta);
  }

  /// The user's edit of the song shown as it shows, null for none: the
  /// chooser's own row, never one of [choices].
  Lyrics? get editLyrics {
    final key = _shownKey;
    return key == null ? null : _editLyrics(key);
  }

  /// The user's edit of the song shown, null for none.
  LyricsEdit? get edit {
    final key = _shownKey;
    return key == null ? null : _editEntry(key).edit;
  }

  /// The source an edit started now would be based on: the lyrics on show
  /// (an edit's own base when the edit shows); null when nothing shows, so
  /// the editor starts empty (Write).
  String? get editBase => switch (_state) {
    LyricsShown(:final lyrics) when lyrics.source == editedSource =>
      edit?.basedOn,
    LyricsShown(:final lyrics) => lyrics.source,
    _ => null,
  };

  /// The lines the editor starts from: what shows, as it shows (a fit and
  /// the hand offset applied; an edit's own lines with their missing
  /// starts kept); label rows and plain words without starts. Empty when
  /// nothing shows.
  List<LyricLine> editStartLines() {
    final state = _state;
    final key = _shownKey;
    if (state is! LyricsShown || key == null) return const [];
    final lyrics = state.lyrics;
    final offset = offsetOf(lyrics.source);
    if (lyrics.source == editedSource) {
      final own = _editEntry(key).edit;
      if (own != null) {
        return [
          for (final line in own.lines)
            LyricLine(
              line.text,
              startMs: line.startMs,
              words: line.words,
            ).shiftedBy(offset),
        ];
      }
    }
    final shown = timedOf(lyrics);
    return [
      for (final line in shown.lines)
        if (shown.timed && !line.label)
          LyricLine(
            line.text,
            startMs: line.startMs,
            words: line.words,
          ).shiftedBy(offset)
        else
          LyricLine(line.text),
    ];
  }

  /// Keeps [lines] as the user's edit of the song shown and shows it. Its
  /// times are what the user saw, so its own hand offset starts at 0; a
  /// pick of a source gives way (the edit shows first).
  ///
  /// [key] and [basedOn] are the upload and base the editor opened with
  /// (the song may have moved on since); by default the song shown and
  /// [editBase].
  void saveEdit(List<LyricLine> lines, {String? key, String? basedOn}) {
    final upload = key ?? _shownKey;
    final store = edits;
    if (upload == null || store == null) return;
    final base = key == null ? editBase : basedOn;
    store.saveEdit(upload, lines, basedOn: base, atMs: _now());
    _editCache.remove(upload);
    _keepOffset(upload, editedSource, 0);
    if (_pickOf(upload) != null) _keepPick(upload, null);
    log?.call('lyrics edit saved, ${lines.length} lines');
    if (_shownKey == upload) _showStored(upload);
  }

  /// Drops the newest save of the song shown's edit: the save before
  /// shows, or what showed before the edit.
  /// [key]: the upload saved (the toast's Undo), by default the song shown.
  void undoLastSave({String? key}) {
    key ??= _shownKey;
    final store = edits;
    if (key == null || store == null) return;
    store.undoEdit(key);
    _editChanged(key);
    log?.call('lyrics edit undone');
  }

  /// Drops every save of the song shown's edit.
  void forgetEdit() {
    final key = _shownKey;
    final store = edits;
    if (key == null || store == null) return;
    store.forgetEdit(key);
    _editChanged(key);
    log?.call('lyrics edit forgotten');
  }

  /// Whether the lyrics the edit started from are still stored, so
  /// [showOriginal] can show them.
  bool get canShowOriginal {
    final key = _shownKey;
    final base = edit?.basedOn;
    return key != null && base != null && _lyricsOf(base, key) != null;
  }

  /// Shows the lyrics the edit started from, as the user's pick; the edit
  /// stays (the chooser's "Your edit" row shows it again).
  void showOriginal() {
    final base = edit?.basedOn;
    if (base != null && canShowOriginal) use(base);
  }

  void _editChanged(String key) {
    _editCache.remove(key);
    // A pick of an edit no longer kept goes with it.
    if (_pickOf(key) == editedSource && _editLyrics(key) == null) {
      _keepPick(key, null);
    }
    if (_shownKey == key) _showStored(key);
  }

  /// Shows what is stored for [key] without asking: the user's own pick or
  /// edit, the automatic pick, the heard words, or what is missing.
  void _showStored(String key) {
    _asking++;
    final shown =
        _ownLyrics(key) ?? _storedPick(key).best ?? _heardOf(key)?.lyrics;
    _set(shown == null ? _withoutSources(key) : LyricsShown(shown));
  }

  /// What shows for [key] when no source has lyrics: the heard words, or
  /// missing (with what hearing found, if it ran).
  LyricsState _withoutSources(String key) {
    final heard = _heardOf(key);
    final words = heard?.lyrics;
    if (words != null) return LyricsShown(words);
    return LyricsMissing(heard: heard);
  }

  /// What shows for [key] while the sources are asked: the best stored,
  /// else the heard words, else loading.
  LyricsState _whileAsking(String key, Lyrics? best) {
    final shown = best ?? _heardOf(key)?.lyrics;
    return shown == null
        ? const LyricsLoading()
        : LyricsShown(shown, refreshing: true);
  }

  /// The heard version of the song shown, for the chooser's own row (I2f):
  /// never one of [choices].
  HeardLyrics? get heard {
    final key = _shownKey;
    return key == null ? null : _heardOf(key);
  }

  /// A heard version of the upload [ref] was saved or forgotten: what shows
  /// follows while that upload is shown; nothing changes otherwise (a run
  /// started for one version that ends while the song plays another).
  void heardChanged(String ref) {
    if (_shownKey != ref) return;
    final heardWords = _heardOf(ref)?.lyrics;
    // A pick of heard words no longer kept goes with them, so a later
    // hearing does not take over again unasked (Codex review).
    if (_pickOf(ref) == heardSource && heardWords == null) {
      _keepPick(ref, null);
    }
    // An ask of the place's own is under way (an ask dropped by a pick or
    // a new song leaves neither): it sets what shows when it ends.
    final state = _state;
    final pending =
        state is LyricsLoading || (state is LyricsShown && state.refreshing);
    final shown = _ownLyrics(ref) ?? _storedPick(ref).best ?? heardWords;
    if (shown != null) {
      _set(LyricsShown(shown, refreshing: pending));
      return;
    }
    if (pending) {
      _set(const LyricsLoading());
      return;
    }
    // Nothing to show: the sources are asked again when due (a failure the
    // heard words covered, Codex review), else what hearing found shows.
    final track = _track;
    final route = track == null ? null : routeOf(track);
    if (track != null &&
        route != null &&
        route.key == ref &&
        _storedPick(ref).mustAsk) {
      _asking++;
      _set(const LyricsLoading());
      unawaited(_ask(route, track));
      return;
    }
    _set(_withoutSources(ref));
  }

  /// The upload whose lyrics the place shows, null for none.
  String? get shownKey => _shownKey;

  /// The upload [track]'s lyrics come from now: it changes when another
  /// version is chosen for the song.
  String? routeKeyOf(Track track) => routeOf(track)?.key;

  /// The song shown and its lyrics as they show now; null when no song
  /// with lyrics sources is shown.
  SongLyrics? get shownSong {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return null;
    return SongLyrics._(this, key, track, _state, shown: true);
  }

  /// [track]'s lyrics as the Lyrics place would show them, from what is
  /// stored, without asking a source or moving the place (plan 11 F1: a
  /// karaoke video of a song not shown). The song shown gives what shows.
  /// Null when no source can have its lyrics.
  SongLyrics? songLyricsOf(Track track) => _songLyricsOf(track, null);

  SongLyrics? _songLyricsOf(Track track, Object? failure) {
    final route = routeOf(track);
    if (route == null) return null;
    final shown = shownSong;
    if (shown != null && shown.key == route.key && shown.track.id == track.id) {
      return shown;
    }
    return SongLyrics._(
      this,
      route.key,
      track,
      _storedState(route.key, failure),
    );
  }

  /// What shows for [key] from stored rows only, as [show] would show it:
  /// the user's own pick or edit, the automatic pick, the heard words;
  /// else loading while a source was never asked or is due, failed when
  /// [failure] says the ask failed, missing otherwise.
  LyricsState _storedState(String key, Object? failure) {
    final own = _ownLyrics(key);
    if (own != null) return LyricsShown(own);
    final stored = _storedPick(key);
    final best = stored.best;
    if (best != null) return LyricsShown(best);
    final heard = _heardOf(key);
    final words = heard?.lyrics;
    if (words != null) return LyricsShown(words);
    if (failure != null) return _failedOf(failure);
    if (stored.mustAsk && !stored.settled) return const LyricsLoading();
    return LyricsMissing(heard: heard);
  }

  /// Whether [askSongLyrics] would ask a source for [track] (one is due
  /// and no timed lyrics are stored), so a run over many songs can keep
  /// its pace (plan 11 F2: VK refuses many asks in a row).
  bool mustAskFor(Track track) {
    final route = routeOf(track);
    if (route == null) return false;
    final stored = _storedPick(route.key);
    return stored.mustAsk && !stored.settled;
  }

  /// [songLyricsOf] after asking the sources that are due for [track]
  /// (unless timed lyrics are stored already, as [keepFor]), one ask at a
  /// time with the place's own. A failed ask with nothing stored gives
  /// [LyricsFailed]; with stored lyrics they show, and the failure is
  /// [SongLyrics.askFailure].
  Future<SongLyrics?> askSongLyrics(Track track) async {
    final route = routeOf(track);
    if (route == null) return null;
    final stored = _storedPick(route.key);
    Object? failure;
    if (stored.mustAsk && !stored.settled) {
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await _shared(route, track);
          failure = _coveredFailures.remove(route.key);
          break;
        } on _Dropped {
          // It shared an ask of the place that was dropped: ask on its own.
          continue;
        } on Object catch (error) {
          failure = error;
          break;
        }
      }
    }
    final song = _songLyricsOf(track, failure);
    if (song == null) return null;
    // Asked and still nothing: what the sources said, not "still asked".
    final state = song.state is LyricsLoading && !song.shown
        ? _withoutSources(song.key)
        : song.state;
    return SongLyrics._(
      this,
      song.key,
      track,
      state,
      shown: song.shown,
      askFailure: failure == null ? null : _failedOf(failure),
    );
  }

  /// The kept fit of [source]'s lines for the upload [key], whether or
  /// not it is for the lyrics stored now.
  StoredFit? _fitAt(String key, String source) =>
      saveFit == null ? _fits['$key|$source'] : loadFit?.call(key, source);

  /// The fit of [lyrics] for the song shown, when it was made for these
  /// lyrics and the recording stored now.
  StoredFit? fitFor(Lyrics lyrics) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return null;
    return _fitForAt(key, track, lyrics);
  }

  StoredFit? _fitForAt(String key, Track track, Lyrics lyrics) =>
      _usedFit(key, track, lyrics);

  /// Whether [lyrics] show fitted to the recording.
  bool isFitted(Lyrics lyrics) => fitFor(lyrics)?.fits ?? false;

  /// Why a kept fit of [lyrics]' source does not place them on the song
  /// shown (plan 18 B2): a fit for this upload made for other words or
  /// another copy of the recording, else a fit kept for another upload of
  /// the song. Null when the fit holds, when no fit that moved lines is
  /// kept, and for heard words.
  FitMiss? fitMissOf(Lyrics lyrics) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null || lyrics.source == heardSource) {
      return null;
    }
    final source = lyrics.source;
    // The user's choice on this device says it all ([fitChoiceOf]).
    if (_fitChoiceAt(key, source) == false) return null;
    if (_usedFit(key, track, lyrics)?.fits ?? false) return null;
    final fit = _fitAt(key, source);
    if (fit != null) {
      if (fit.isFor(lyrics) && _isFittedFile(fit, track)) {
        return null;
      }
      if (fit.fits) {
        return FitMiss(
          fit.isFor(lyrics)
              ? FitMissReason.otherRecording
              : FitMissReason.otherWords,
          fromAnotherDevice: fitFromAnotherDevice?.call(key, source) ?? false,
        );
      }
    }
    for (final other in uploadKeysOf?.call(track) ?? const <String>[]) {
      final found = other == key ? null : _fitAt(other, source);
      // Only a fit for these very words could be used here (review of B3).
      if (found == null || !found.fits || !found.isFor(lyrics)) continue;
      return FitMiss(
        FitMissReason.otherUpload,
        fromAnotherDevice: fitFromAnotherDevice?.call(other, source) ?? false,
      );
    }
    return null;
  }

  /// The user's choice on this device for [lyrics]' fit of the song shown
  /// (plan 18 B3b): true when they chose to use it anyway, false when they
  /// turned it off, null for the automatic rule.
  bool? fitChoiceOf(Lyrics lyrics) {
    final key = _shownKey;
    return key == null ? null : _fitChoiceAt(key, lyrics.source);
  }

  /// Uses the kept fit of [lyrics]' source for the song shown on this
  /// device although it does not hold here ([use] true: offered for
  /// another copy or another upload, never for other words), never uses
  /// it (false), or goes back to the automatic rule (null). Not synced: it
  /// is about this device's own file (plan 18 B3b). What shows is decided
  /// again, as after any stored change.
  void chooseFit(Lyrics lyrics, bool? use) {
    final key = _shownKey;
    if (key == null) return;
    final source = lyrics.source;
    if (saveFitChoice == null) {
      if (use == null) {
        _fitChoices.remove('$key|$source');
      } else {
        _fitChoices['$key|$source'] = use;
      }
    } else {
      saveFitChoice!(key, source, use);
    }
    log?.call('lyrics fit choice ${use ?? 'automatic'}');
    _showStored(key);
  }

  /// Whether any fit that moved lines is kept on this device for the song
  /// shown, of any source, for any of its uploads, held or not (plan 18
  /// B2): false says no fit of the song has reached this device.
  bool get anyFitKept {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return false;
    final keys = {key, ...?uploadKeysOf?.call(track)};
    for (final upload in keys) {
      for (final source in [..._allSources, editedSource]) {
        if (_fitAt(upload, source)?.fits ?? false) return true;
      }
    }
    return false;
  }

  /// How many seconds longer (> 0) or shorter the song of [lyrics] is than
  /// the song shown, when they are another version's lyrics (G4a): their
  /// times are that version's, not this recording's. Null for lyrics of
  /// the song's own length, VK's, and lyrics not stored for the song shown.
  int? otherVersionOf(Lyrics lyrics) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return null;
    return _otherVersionAt(key, track, lyrics);
  }

  int? _otherVersionAt(String key, Track track, Lyrics lyrics) {
    if (lyrics.source == 'vk') return null;
    // Read once per lyrics object, not on every build, and kept with that
    // object: lyrics stored again later (a refresh) come as a new object
    // with their own facts, and a chooser preview of other lyrics does not
    // move what the lyrics shown are (Codex review).
    final place = '$key|${track.durationSec}';
    final cached = _otherOf[lyrics];
    if (cached != null && cached.place == place) return cached.diff;
    final stored = load(lyrics.source, key);
    // Facts of other lyrics than these say nothing about these.
    if (stored?.lyrics != lyrics) return null;
    final meta = stored!.meta;
    int? diff;
    try {
      final facts = meta == null ? null : jsonDecode(meta);
      if (facts is Map && facts['other'] == true) {
        final seconds = (facts['seconds'] as num?)?.toInt();
        diff = seconds == null
            ? (facts['diff'] as num?)?.toInt() ?? 0
            : seconds - track.durationSec;
      }
    } on FormatException {
      // Unreadable facts: taken as the song's own lyrics, as before G4.
    }
    _otherOf[lyrics] = (place: place, diff: diff);
    return diff;
  }

  final _otherOf = Expando<({String place, int? diff})>();

  /// Whether stored facts mark another version's lyrics (G4a).
  static bool _isOtherVersion(String? meta) {
    if (meta == null) return false;
    try {
      final facts = jsonDecode(meta);
      return facts is Map && facts['other'] == true;
    } on FormatException {
      return false;
    }
  }

  /// How another version's length compares with the song's, in words:
  /// "25 s longer", "60 min shorter" ([otherVersionOf]'s seconds).
  static String otherLengthText(int diffSeconds) {
    final size = diffSeconds.abs();
    final amount = size >= 120 ? '${(size / 60).round()} min' : '$size s';
    return diffSeconds == 0
        ? 'another length'
        : '$amount ${diffSeconds > 0 ? 'longer' : 'shorter'}';
  }

  /// [lyrics] as they show for the song: fitted to its recording when a
  /// fit is kept for them, else as the source timed them; another
  /// version's lyrics (G4c) show their words only until a fit places them.
  Lyrics timedOf(Lyrics lyrics) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return lyrics;
    return _timedAt(key, track, lyrics, cache: true);
  }

  /// What the Lyrics place shows of [lyrics]: [timedOf], and when a fit
  /// timed them, a "..." row wherever nothing is sung for [fitPauseMs] or
  /// more (plan 10 L, [withPauses]). Only the Lyrics place: the editor and
  /// the karaoke export read [timedOf], whose rows match the fit's.
  Lyrics pausedOf(Lyrics lyrics) {
    final timed = timedOf(lyrics);
    final track = _track;
    if (identical(timed, lyrics) ||
        track == null ||
        fitFor(lyrics)?.starts == null) {
      return timed;
    }
    final songMs = track.durationSec > 0 ? track.durationSec * 1000 : null;
    final offset = offsetOf(lyrics.source);
    final last = _lastPaused;
    if (last != null &&
        identical(last.$1, timed) &&
        last.$2 == songMs &&
        last.$3 == offset) {
      return last.$4;
    }
    final paused = withPauses(timed, songMs: songMs, offsetMs: offset);
    _lastPaused = (timed, songMs, offset, paused);
    return paused;
  }

  (Lyrics, int?, int, Lyrics)? _lastPaused;

  /// [timedOf] for the upload [key] of [track]. Only the song shown is
  /// [cache]d: the Lyrics place gets the same object between builds, and
  /// another song read for an export must not take that place.
  Lyrics _timedAt(
    String key,
    Track track,
    Lyrics lyrics, {
    bool cache = false,
  }) {
    final fit = _fitForAt(key, track, lyrics);
    final starts = fit?.starts;
    final otherVersion = _otherVersionAt(key, track, lyrics) != null;
    if (starts == null) {
      if (!lyrics.timed || !otherVersion) return lyrics;
      final words = _lastWords;
      if (cache && words != null && identical(words.$1, lyrics)) {
        return words.$2;
      }
      final plain = Lyrics(
        source: lyrics.source,
        lines: [for (final line in lyrics.lines) LyricLine(line.text)],
      );
      if (cache) _lastWords = (lyrics, plain);
      return plain;
    }
    final words = fit!.words;
    final last = _lastTimed;
    if (cache &&
        last != null &&
        identical(last.$1, lyrics) &&
        listEquals(last.$2, starts) &&
        sameFitWords(last.$3, words)) {
      return last.$4;
    }
    // Plain words timed by the fit show their headers as labels (H5).
    final fitted = withStarts(
      lyrics,
      starts,
      labelUnsung: !lyrics.timed,
      words: fit.words,
      placed: fit.placed,
      ownWords: !otherVersion,
    );
    if (cache) _lastTimed = (lyrics, starts, words, fitted);
    return fitted;
  }

  (Lyrics, List<int>, List<List<WordTime?>?>?, Lyrics)? _lastTimed;
  (Lyrics, Lyrics)? _lastWords;

  /// Keeps [fit] of [source]'s lines for the upload [key] (null forgets
  /// it). A new fit starts with no hand offset of its own; the offset of
  /// the source's own timing is left as it is.
  void keepFit(
    String key,
    String source,
    StoredFit? fit, {
    bool keepOffset = false,
  }) {
    if (saveFit == null) {
      if (fit == null) {
        _fits.remove('$key|$source');
      } else {
        _fits['$key|$source'] = fit;
      }
    } else {
      saveFit!(key, source, fit);
    }
    // A fit made here again is the one to use: a choice made about the
    // fit before it ends (review of B3; else the new fit stays hidden).
    if (fit != null) {
      if (saveFitChoice == null) {
        _fitChoices.remove('$key|$source');
      } else {
        saveFitChoice!(key, source, null);
      }
    }
    if (!keepOffset) _keepOffset(key, _fitted(source), 0);
    log?.call(
      fit == null
          ? 'lyrics fit $source forgotten'
          : 'lyrics fit $source kept, fits ${fit.fits}',
    );
    notifyListeners();
  }

  /// Shows [source]'s own timing again for the song shown, or for the
  /// upload [key] when given (the key the menu was opened for: the song may
  /// have moved on since, Codex review).
  void forgetFit(String source, {String? key}) {
    final upload = key ?? _shownKey;
    if (upload != null) keepFit(upload, source, null);
  }

  /// The offsets' source name for a fit's own hand offset.
  static String _fitted(String source) => '$source@fit';

  /// The name [source]'s hand offset is kept under for the song shown: its
  /// fit's own while its lines show fitted.
  String _offsetName(
    String key,
    Track track,
    LyricsState state,
    String source,
  ) {
    // Another source's lines (the chooser's preview): its fit counts only
    // when it is for its lyrics as stored now (Codex review).
    final lyrics = state is LyricsShown && state.lyrics.source == source
        ? state.lyrics
        : _lyricsOf(source, key);
    final fit = lyrics == null ? null : _fitForAt(key, track, lyrics);
    return fit?.fits ?? false ? _fitted(source) : source;
  }

  /// How far [source]'s timed lines are moved for the song shown,
  /// milliseconds, > 0 later; 0 when not moved or no song is shown. While
  /// they show fitted, this is the fit's own offset.
  int offsetOf(String source) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return 0;
    return _offsetAt(key, track, _state, source);
  }

  int _offsetAt(String key, Track track, LyricsState state, String source) =>
      _storedOffset(key, _offsetName(key, track, state, source));

  int _storedOffset(String key, String name) => saveOffset == null
      ? _offsets['$key|$name'] ?? 0
      : loadOffset?.call(key, name) ?? 0;

  /// How far [source]'s own timing (not its fit's) is moved for the song
  /// shown, milliseconds; 0 when not moved or no song is shown.
  int ownOffsetOf(String source) {
    final key = _shownKey;
    if (key == null) return 0;
    return _storedOffset(key, source);
  }

  void _keepOffset(String key, String name, int offsetMs) {
    if (saveOffset == null) {
      _offsets['$key|$name'] = offsetMs;
    } else {
      saveOffset!(key, name, offsetMs);
    }
  }

  /// The source of the lyrics the place shows now; null when none show.
  String? get shownSource => switch (_state) {
    LyricsShown(:final lyrics) => lyrics.source,
    _ => null,
  };

  /// The offset of the lyrics the place shows now.
  int get shownOffset => switch (_state) {
    LyricsShown(:final lyrics) when timedOf(lyrics).timed => offsetOf(
      lyrics.source,
    ),
    _ => 0,
  };

  /// Moves the shown lyrics' lines by [deltaMs] (> 0 later) and keeps it
  /// for the song and that source; the result stays within
  /// [lyricsOffsetLimitMs] and on [lyricsOffsetStepMs] steps.
  void shiftShown(int deltaMs) {
    final state = _state;
    if (state is! LyricsShown || !timedOf(state.lyrics).timed) return;
    setOffset(state.lyrics.source, offsetOf(state.lyrics.source) + deltaMs);
  }

  /// Sets how far [source]'s lines are moved for the song shown.
  void setOffset(String source, int offsetMs) {
    final key = _shownKey;
    final track = _track;
    if (key == null || track == null) return;
    final steps = (offsetMs / lyricsOffsetStepMs).round();
    final kept = (steps * lyricsOffsetStepMs).clamp(
      -lyricsOffsetLimitMs,
      lyricsOffsetLimitMs,
    );
    if (kept == offsetOf(source)) return;
    final name = _offsetName(key, track, _state, source);
    _keepOffset(key, name, kept);
    log?.call('lyrics offset $name $kept ms');
    notifyListeners();
  }

  void _keepPick(String key, String? source) {
    if (savePick == null) {
      _picks[key] = source;
    } else {
      savePick!(key, source);
    }
  }

  /// How good an answer is to show: VK timed, outside timed, VK plain,
  /// outside plain (the user's "timed first"); among outside answers of one
  /// kind exact names first, then the closer length, then the earlier
  /// source. Another version's lyrics (G4a) come after all of them: their
  /// timing is not this recording's, and they show as words until fitted.
  int _rank(Lyrics lyrics, String? meta) {
    final vk = lyrics.source == 'vk';
    final base = lyrics.timed ? (vk ? 4000 : 3000) : (vk ? 2000 : 1000);
    if (vk) return base;
    var exact = false;
    var other = false;
    int? diff;
    try {
      final facts = meta == null ? null : jsonDecode(meta);
      if (facts is Map) {
        exact = facts['exact'] == true;
        other = facts['other'] == true;
        diff = (facts['diff'] as num?)?.toInt();
      }
    } on FormatException {
      // Unreadable facts rank last among their kind.
    }
    final order = sources.indexWhere((source) => source.id == lyrics.source);
    if (other) {
      // 300-799: below every answer of the song's own length.
      return 500 +
          (lyrics.timed ? 200 : 0) -
          min(diff ?? 99, 99) * 2 -
          (order < 0 ? 9 : order);
    }
    return base +
        (exact ? 100 : 0) -
        (diff ?? 9) * 10 -
        (order < 0 ? 9 : order);
  }

  void _set(LyricsState state) {
    _state = state;
    notifyListeners();
  }
}

String _kind(Lyrics lyrics) => lyrics.timed ? 'timed' : 'plain';

/// The best answer seen so far by a rank; tells [onBetter] when it changes.
/// One song's lyrics as the Lyrics place would show them, for any song
/// (plan 11 F1): what shows ([state]), the heard words, the fit for its
/// recording and the user's offsets, read the way the place reads them for
/// the song it shows ([LyricsController.fitFor], [LyricsController.timedOf]
/// and the rest), without moving the place. A snapshot: read it again
/// after the lyrics change.
class SongLyrics {
  SongLyrics._(
    this._controller,
    this.key,
    this.track,
    this.state, {
    this.shown = false,
    this.askFailure,
  });

  final LyricsController _controller;

  /// The upload the lyrics are for.
  final String key;
  final Track track;
  final LyricsState state;

  /// The song is the one the Lyrics place shows.
  final bool shown;

  /// How the ask of [LyricsController.askSongLyrics] failed, also when
  /// stored lyrics show; null when it did not ask or the ask went well.
  final LyricsFailed? askFailure;

  /// What "Hear the words" heard in the upload, when it is kept.
  HeardLyrics? get heard => _controller._heardOf(key);

  /// The fit of [lyrics] for this upload, when it was made for these
  /// lyrics and the recording stored now.
  StoredFit? fitFor(Lyrics lyrics) => _controller._fitForAt(key, track, lyrics);

  bool isFitted(Lyrics lyrics) => fitFor(lyrics)?.fits ?? false;

  /// See [LyricsController.otherVersionOf].
  int? otherVersionOf(Lyrics lyrics) =>
      _controller._otherVersionAt(key, track, lyrics);

  /// [lyrics] as they show for this song: fitted when a fit is kept.
  Lyrics timedOf(Lyrics lyrics) =>
      _controller._timedAt(key, track, lyrics, cache: shown);

  /// How far [source]'s timed lines are moved for this song (the fit's
  /// own offset while they show fitted).
  int offsetOf(String source) =>
      _controller._offsetAt(key, track, state, source);

  /// How far [source]'s own timing (not its fit's) is moved.
  int ownOffsetOf(String source) => _controller._storedOffset(key, source);
}

class _Best {
  _Best(this._rank, {this.onBetter});

  final int Function(Lyrics lyrics, String? meta) _rank;
  final void Function(Lyrics lyrics)? onBetter;

  Lyrics? best;
  int _bestRank = 0;

  /// Whether the walk can stop: the best is timed and of the song's own
  /// length (another version ranks below 1000, see [LyricsController]).
  bool get settled => best != null && best!.timed && _bestRank >= 1000;

  void consider(Lyrics lyrics, String? meta) {
    final rank = _rank(lyrics, meta);
    if (best != null && rank <= _bestRank) return;
    best = lyrics;
    _bestRank = rank;
    onBetter?.call(lyrics);
  }
}

/// A short reason to show for a failed ask.
String _reasonOf(Object error) => switch (error) {
  StateError(:final message) when message.startsWith('no VK account') =>
    'Log in to the VK account of this song to see its lyrics.',
  VkException(:final transient) when transient =>
    'VK did not answer. Check the connection and try again.',
  VkException() => 'VK refused the lyrics of this song.',
  LyricsSourceException() =>
    'Could not reach the lyrics sources. Check the connection and try again.',
  _ => 'Could not reach VK. Check the connection and try again.',
};
