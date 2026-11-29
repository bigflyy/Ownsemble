/// Which lines a karaoke video of the song shown is made of (plan 11 D2)
/// and how they are timed (D1b, the dialog's Timing choice of D2a):
/// as they show, fitted to this recording first, or the lyrics' own
/// timing.
library;

import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_script.dart';
import '../library/track.dart';
import '../lyrics/fitted_lines.dart' show withStarts;
import '../lyrics/heard_lyrics.dart';
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_fitter.dart';
import '../lyrics/lyrics_sources.dart' show lyricsSourceLabel;
import '../lyrics/recording_fit.dart' show canFitLines;
import '../platform/work_rates.dart';
import 'lyrics_page.dart' show lyricsLeadMs;

/// The lines of the song shown that a karaoke video would show.
class KaraokeSource {
  const KaraokeSource({
    required this.key,
    this.lyrics,
    this.shiftMs = 0,
    this.label = '',
    this.timing = '',
    this.lines,
    this.reason,
    this.hearable = false,
    this.heardWords = false,
    this.fitLyrics,
    this.fitted = false,
    this.fitWords = false,
    this.noMatch = false,
    this.otherVersion = false,
    this.ownLines,
    this.ownShiftMs = 0,
    this.fitShiftMs = -lyricsLeadMs,
    this.fitModelMegabytes = 0,
    this.quickFit = false,
  });

  /// The upload the lines are for.
  final String key;

  /// The lyrics as they show (fitted when a fit is kept); null when the
  /// song has no timed lines to show.
  final Lyrics? lyrics;

  /// The user's offset for these lyrics minus the page's lead.
  final int shiftMs;

  /// Where the lyrics come from ("LRCLIB") and how they are timed
  /// ("fitted to this recording").
  final String label;
  final String timing;

  final KaraokeLines? lines;

  /// Why there are no lines, for the dialog.
  final String? reason;

  /// Whether hearing the words first would give lines (no lines yet, and
  /// the song was not heard as having no singing).
  final bool hearable;

  /// The lines are the words the app heard (their times are this
  /// recording's).
  final bool heardWords;

  /// The lyrics as stored (not fitted) that a fit to this recording would
  /// time; null when they cannot be fitted (heard words, the song not in
  /// the library, letters the fit cannot read, no fit in this build).
  final Lyrics? fitLyrics;

  /// A kept fit placed these lyrics in this recording; [fitWords] when it
  /// timed words too.
  final bool fitted;
  final bool fitWords;

  /// A kept fit for this recording found these lyrics do not match it.
  final bool noMatch;

  /// The lyrics are another version's (their own times are not this
  /// recording's).
  final bool otherVersion;

  /// The lines with the lyrics' own timing (never a fit), and the user's
  /// offset for it minus the page's lead; null when they have none for
  /// this recording.
  final List<LyricLine>? ownLines;
  final int ownShiftMs;

  /// The shift for the lines a new fit gives: a fit made again keeps the
  /// hand offset of the fit it replaces; a first fit starts at none.
  final int fitShiftMs;

  /// The fit model's download, 0 when it is there.
  final int fitModelMegabytes;

  /// The model's output for this recording is kept: a fit takes moments.
  final bool quickFit;

  bool get ready => lines != null && !lines!.isEmpty;
}

/// What the video of the song [lyrics] shows would be made of: the lyrics
/// on show when they are timed; else the words the app heard, when they
/// are; else none, with the reason. Null when no song is shown. With
/// [fitter], the lyrics shown can be fitted to the recording first.
KaraokeSource? karaokeSourceOf(
  LyricsController lyrics, {
  LyricsFitter? fitter,
}) {
  final shown = lyrics.shownSong;
  return shown == null ? null : karaokeSourceFor(shown, fitter: fitter);
}

/// [karaokeSourceOf] for any song (plan 11 F1): its lyrics as the Lyrics
/// place would show them ([LyricsController.songLyricsOf]).
KaraokeSource karaokeSourceFor(SongLyrics lyrics, {LyricsFitter? fitter}) {
  final key = lyrics.key;
  final track = lyrics.track;
  final state = lyrics.state;
  final heard = lyrics.heard;
  final fitModelMegabytes = fitter == null || fitter.modelReady
      ? 0
      : fitter.modelMegabytes;
  final quickFit = fitter?.hasCachedOutput?.call(key) ?? false;
  KaraokeSource? from(Lyrics shown, {String? note}) {
    final timed = lyrics.timedOf(shown);
    if (!timed.timed) return null;
    final shiftMs = lyrics.offsetOf(shown.source) - lyricsLeadMs;
    final lines = KaraokeLines.of(timed.lines, shiftMs: shiftMs);
    if (lines.isEmpty) return null;
    final heardWords = shown.source == heardSource;
    final timing = heardWords
        ? 'times heard by the app'
        : lyrics.isFitted(shown)
        ? 'fitted to this recording'
        : 'their own timing';
    return KaraokeSource(
      key: key,
      lyrics: timed,
      shiftMs: shiftMs,
      label: lyricsSourceLabel(shown.source),
      timing: note == null ? timing : '$timing ($note)',
      lines: lines,
      heardWords: heardWords,
      ownLines: heardWords ? timed.lines : null,
      ownShiftMs: shiftMs,
      fitModelMegabytes: fitModelMegabytes,
      quickFit: quickFit,
    );
  }

  /// [made] with what fitting [shown] to the recording needs.
  KaraokeSource fittable(KaraokeSource made, Lyrics shown) {
    final fit = lyrics.fitFor(shown);
    final fitted = fit?.fits ?? false;
    final otherVersion = lyrics.otherVersionOf(shown) != null;
    final ownShiftMs = lyrics.ownOffsetOf(shown.source) - lyricsLeadMs;
    final hasOwn =
        shown.timed &&
        !otherVersion &&
        !KaraokeLines.of(shown.lines, shiftMs: ownShiftMs).isEmpty;
    final canFit =
        fitter != null && track.inLibrary && canFitLines(shown.lines);
    return KaraokeSource(
      key: made.key,
      lyrics: made.lyrics,
      shiftMs: made.shiftMs,
      label: made.label,
      timing: made.timing,
      lines: made.lines,
      reason: made.reason,
      hearable: made.hearable,
      fitLyrics: canFit ? shown : null,
      fitted: fitted,
      fitWords: fitted && fit!.hasWords,
      noMatch: fit != null && !fit.fits,
      otherVersion: otherVersion,
      ownLines: hasOwn ? shown.lines : null,
      ownShiftMs: ownShiftMs,
      fitShiftMs: (fitted ? lyrics.offsetOf(shown.source) : 0) - lyricsLeadMs,
      fitModelMegabytes: fitModelMegabytes,
      quickFit: quickFit,
    );
  }

  if (state is LyricsShown) {
    final shown = state.lyrics;
    final made = from(shown);
    if (made != null) {
      return shown.source == heardSource ? made : fittable(made, shown);
    }
    // Words without times on show: the heard words, when the app heard
    // the song, have times of their own.
    final heardWords = heard?.lyrics;
    if (heardWords != null && shown.source != heardSource) {
      final usingHeard = from(
        heardWords,
        note: 'the lyrics shown have no timing',
      );
      if (usingHeard != null) return usingHeard;
    }
    final noSinging = heard?.outcome == HeardOutcome.noSinging;
    return fittable(
      KaraokeSource(
        key: key,
        label: lyricsSourceLabel(shown.source),
        timing: 'words only, no timing',
        reason: noSinging
            ? 'These lyrics have no timing, and the app found no singing to '
                  'time them by.'
            : 'These lyrics have no timing.',
        hearable: !noSinging,
      ),
      shown,
    );
  }
  if (heard?.outcome == HeardOutcome.noSinging) {
    return KaraokeSource(
      key: key,
      reason: 'No singing was found in this song, so there are no lines.',
    );
  }
  return switch (state) {
    // Still asked: timed lyrics may come in a moment (review finding).
    LyricsLoading() => KaraokeSource(
      key: key,
      reason: 'The lyrics are still being looked for. Try again in a moment.',
    ),
    LyricsFailed(:final reason) => KaraokeSource(
      key: key,
      reason: 'The lyrics could not be fetched: $reason',
      hearable: true,
    ),
    _ => KaraokeSource(
      key: key,
      reason: 'No timed lyrics were found for this song.',
      hearable: true,
    ),
  };
}

/// The dialog's Timing choice (plan 11 D2a).
enum KaraokeTiming {
  /// What fits this song best ([KaraokePlan.explain] says what).
  automatic,

  /// Always fit the words to this recording, even over the times the
  /// lyrics or an older fit have.
  fitAgain,

  /// The lyrics' own timing, never a fit; words without times fill
  /// evenly over their line.
  ownTimes,
}

/// What a Timing choice does for one song.
class KaraokePlan {
  const KaraokePlan({
    required this.explain,
    this.lines = const [],
    this.shiftMs = 0,
    this.fitFirst = false,
  });

  /// Not possible for this song: [explain] says why.
  const KaraokePlan.none(this.explain)
    : lines = null,
      shiftMs = 0,
      fitFirst = false;

  /// The lines the video is made of, or with [fitFirst] the lines used
  /// when the fit does not place the words (empty for plain words); null
  /// when the choice is not possible.
  final List<LyricLine>? lines;
  final int shiftMs;

  /// The words are fitted to the recording first.
  final bool fitFirst;

  /// One line under the choice: what it does for this song.
  final String explain;

  bool get possible => lines != null;
}

/// About how many seconds fitting the words of a song of [seconds] takes:
/// a moment when the model's output for it is kept ([quick]), else as
/// learned on this PC's CPU (work_rates.dart; before any fit, about 13-40 s
/// for a 3 min song, perf.log, plan 10 G/J).
int karaokeFitSeconds(int seconds, {required bool quick}) =>
    quick ? 3 : workSeconds(WorkKind.fitWords, seconds);

/// What [timing] does for [source], a song of [seconds].
KaraokePlan planKaraoke(
  KaraokeSource source,
  KaraokeTiming timing, {
  required int seconds,
}) {
  final shown = source.lyrics?.lines;
  final fitText =
      'about ${karaokeFitSeconds(seconds, quick: source.quickFit)} s';
  KaraokePlan asShown(String explain) => shown == null || !source.ready
      ? KaraokePlan.none(explain)
      : KaraokePlan(explain: explain, lines: shown, shiftMs: source.shiftMs);
  KaraokePlan fitFirst(String explain) => KaraokePlan(
    explain: explain,
    lines: source.ready ? shown! : const [],
    shiftMs: source.ready ? source.shiftMs : 0,
    fitFirst: true,
  );
  switch (timing) {
    case KaraokeTiming.automatic:
      if (source.heardWords) {
        return asShown('Uses the times the app heard in this song.');
      }
      if (source.fitted && source.fitWords) {
        return asShown("Uses this recording's fit of the words.");
      }
      final lines = source.lines;
      if (lines != null && !lines.isEmpty && lines.guessedLines == 0) {
        return asShown("Uses the lyrics' own word times.");
      }
      if (source.fitLyrics != null && !source.noMatch) {
        return fitFirst(
          'Fits the words to this recording first ($fitText), then makes '
          'the video.',
        );
      }
      if (source.noMatch && !source.ready) {
        return const KaraokePlan.none(
          'An earlier fit found these words do not match this recording, '
          'and they have no timing of their own.',
        );
      }
      if (source.noMatch) {
        return asShown(
          "Uses the lyrics' own timing: an earlier fit found these words do "
          'not match this recording.',
        );
      }
      return asShown(
        source.fitted
            ? "Uses this recording's fit of the lines."
            : "Uses the lyrics' own timing: these words cannot be fitted to "
                  'the recording.',
      );
    case KaraokeTiming.fitAgain:
      if (source.fitLyrics == null) {
        return KaraokePlan.none(
          source.heardWords
              ? 'The heard words are timed by this recording already.'
              : 'These lyrics cannot be fitted to this recording.',
        );
      }
      return fitFirst(
        'Fits the words to this recording again ($fitText), even over the '
        'times they have.',
      );
    case KaraokeTiming.ownTimes:
      final own = source.ownLines;
      if (own == null) {
        return KaraokePlan.none(
          source.otherVersion
              ? "These lyrics are another version's: their own times are not "
                    "this recording's."
              : 'These lyrics have no timing of their own.',
        );
      }
      return KaraokePlan(
        explain: source.heardWords
            ? 'Uses the times the app heard in this song.'
            : "Uses the lyrics' own timing, never a fit.",
        lines: own,
        shiftMs: source.ownShiftMs,
      );
  }
}

/// The export's first step for [source] (plan 11 D1b): fits its lyrics to
/// the recording the export saved, keeps the fit (the Lyrics place gets
/// the word times too) and gives the fitted lines. When the fit does not
/// place the words, the lines asked for are used and the note says why.
KaraokeFitFirst karaokeFitFirst(
  LyricsFitter fitter,
  Track track,
  KaraokeSource source,
) {
  final shown = source.fitLyrics!;
  final plain = !shown.timed;
  final hearHint = plain
      ? ' Hear the words on the Lyrics place to time them from the song.'
      : '';
  return (audioPath, onStage, stop) async {
    final result = await fitter.fitForExport(
      track: track,
      key: source.key,
      shown: shown,
      audioPath: audioPath,
      replaced: source.fitted,
      stop: stop,
      onStage: (stage) => onStage(switch (stage) {
        FitDownloading(:final bytes, :final total) => KaraokeDownloading(
          bytes,
          total,
          part: KaraokePart.fitModel,
        ),
        FitSaving() => const KaraokeFitting(0),
        FitRunning(:final share) => KaraokeFitting(share),
      }),
    );
    final fit = result.fit;
    final starts = fit?.starts;
    return switch (result.outcome) {
      FitDone() when fit != null && starts != null => KaraokeFitted(
        lines: withStarts(
          shown,
          starts,
          labelUnsung: plain,
          words: fit.words,
          placed: fit.placed,
          ownWords: !source.otherVersion,
        ).lines,
        shiftMs: source.fitShiftMs,
      ),
      FitNoMatch() => KaraokeFitted(
        note: 'The words did not match this recording.$hearHint',
      ),
      FitFailed(:final message) => KaraokeFitted(
        note: 'Fitting the words failed: $message$hearHint',
      ),
      FitStopped() => const KaraokeFitted(
        note: "The fit model's download was stopped.",
      ),
      _ => const KaraokeFitted(note: 'The words were not fitted.'),
    };
  };
}
