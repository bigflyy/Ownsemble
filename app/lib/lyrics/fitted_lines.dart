/// Timed lines fitted to a recording (plan 10 G2), as they are kept and
/// shown.
///
/// A fit gives new starts for the sung lines only (recording_fit.dart).
/// Here every line, gaps too, gets a start, never out of order, and the
/// result is kept per upload and source together with a hash of the lyrics
/// it was made for: when the source's lyrics change, the fit is not used.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'line_fit.dart' show isUnsungLine;
import 'lyrics.dart';
import 'recording_fit.dart';

/// A kept fit of one source's lyrics to one upload's recording.
class StoredFit {
  const StoredFit({
    required this.lyricsHash,
    required this.audioBytes,
    this.audioMs,
    required this.starts,
    required this.sureShare,
    required this.fittedAtMs,
    this.words,
    this.placed,
  });

  /// The rows of a user's edit without a usable time of their own
  /// ([LyricLine.passed]) that the fit placed, by index (plan 10 K2): they
  /// are lit at their fitted starts ([withStarts]); the edit's other such
  /// rows stay passed over. Null when there are none, or for a fit kept
  /// before.
  final List<int>? placed;

  String? placedToJson() =>
      placed == null || placed!.isEmpty ? null : jsonEncode(placed);

  static List<int>? placedFromJson(String? json) => json == null
      ? null
      : [for (final index in jsonDecode(json) as List) (index as num).toInt()];

  /// [lyricsHashOf] of the lyrics that were fitted.
  final String lyricsHash;

  /// The size of the recording's file that was fitted: VK can swap an
  /// upload's audio, and a fit of the old recording is wrong for the new.
  final int audioBytes;

  /// How long the fitted file plays, by its MP3 frames (mp3_length.dart
  /// measureFile), milliseconds; null for a fit kept before this was (plan
  /// 18 B3a). VK rewrites an upload's file over time with other bytes of
  /// the same recording, so a copy of another size that plays as long is
  /// the recording that was fitted ([playsAsLong]).
  final int? audioMs;

  /// Whether a stored copy of another size that plays [seconds] (null: not
  /// readable) is the recording that was fitted (plan 18 B3a): within
  /// [fitSameLengthSeconds] of the fitted file, or, for a fit that has no
  /// length, within [fitListedLengthSeconds] of the song's [listedSeconds]
  /// (whole seconds, so a wider margin).
  bool playsAsLong(double? seconds, {required int listedSeconds}) {
    if (seconds == null) return false;
    final fitted = audioMs;
    return fitted == null
        ? (seconds - listedSeconds).abs() <= fitListedLengthSeconds
        : (seconds - fitted / 1000).abs() <= fitSameLengthSeconds;
  }

  /// The new start of every line, by index; null when the lyrics did not
  /// fit the recording (fewer than half the lines were sure), so nothing
  /// moves.
  final List<int>? starts;

  /// The share of placed lines that were sure.
  final double sureShare;
  final int fittedAtMs;

  /// Where each word of every line is sung, by line index as [starts]
  /// (plan 10 J4): null for a line the aligner was not sure of; null as a
  /// whole for a fit kept before word times were, or one that did not fit.
  final List<List<WordTime?>?>? words;

  /// Whether the fit gave word times to at least one line.
  bool get hasWords => words?.any((line) => line != null) ?? false;

  /// [words] as stored: a list by line of null or `[[start, end] or null
  /// per word]`; null when there are none.
  String? wordsToJson() => !hasWords
      ? null
      : jsonEncode([
          for (final line in words!)
            line == null
                ? null
                : [
                    for (final word in line)
                      word == null ? null : [word.startMs, word.endMs],
                  ],
        ]);

  /// Reads words written by [wordsToJson].
  static List<List<WordTime?>?>? wordsFromJson(String? json) {
    if (json == null) return null;
    return [
      for (final line in jsonDecode(json) as List)
        line is List
            ? [
                for (final word in line)
                  if (word case [final num start, final num end])
                    WordTime(start.round(), end.round())
                  else
                    null,
              ]
            : null,
    ];
  }

  /// Whether the lyrics fit the recording and their lines were moved.
  bool get fits => starts != null;

  /// Whether this fit was made for [lyrics] as they are now and, when
  /// [audioBytes] of the stored recording are known, for that recording.
  bool isFor(Lyrics lyrics, {int? audioBytes}) =>
      lyricsHash == lyricsHashOf(lyrics) &&
      (audioBytes == null || audioBytes == this.audioBytes) &&
      (starts == null || starts!.length == lyrics.lines.length);

  String? startsToJson() => starts == null ? null : jsonEncode(starts);

  static List<int>? startsFromJson(String? json) => json == null
      ? null
      : [for (final start in jsonDecode(json) as List) (start as num).toInt()];
}

/// How far a copy's length may be from the fitted file's for the fit to hold
/// on it (plan 18 B3a; user: "use the fit when the length matches").
const fitSameLengthSeconds = 0.5;

/// The same for a fit kept before fits had a length: the song's listed
/// length is in whole seconds.
const fitListedLengthSeconds = 1.0;

/// A short, stable fingerprint of [lyrics]' words and line times (word
/// times left out: lyrics that gain them are still the lyrics fitted).
/// An edit's rows without a usable time of their own count too (passed or
/// label rows carry the start above, which says nothing of their own: a
/// time cleared must not keep the fit made with it; Codex review of K2);
/// lyrics without such rows keep the fingerprint they had.
String lyricsHashOf(Lyrics lyrics) {
  final untimed = [
    for (var i = 0; i < lyrics.lines.length; i++)
      if (lyrics.lines[i].passed || lyrics.lines[i].label) i,
  ];
  final text =
      lyrics.linesToJson(words: false) +
      (untimed.isEmpty ? '' : '|untimed ${untimed.join(',')}');
  return sha256.convert(utf8.encode(text)).toString().substring(0, 16);
}

/// Every line's start after [fit]: a fitted line takes its new start. Any
/// other line (a gap, or a line without letters the aligner knows) keeps
/// its place between the fitted lines around it: its time is stretched
/// from the source's span between them onto the fitted span, so a gap
/// stays between its lines. Before the first or after the last fitted line
/// it moves as far as that line moved. Starts never go back and stay
/// within the recording's [lengthMs].
///
/// A row of an edit without a usable time of its own ([LyricLine.passed]:
/// typed and not timed; [LyricLine.label]: an untimed header; plan 10 K2)
/// that the fit did not place has no source time to stretch: it keeps the
/// start of the row above (stays passed over, [withStarts]).
List<int> fittedLineStarts(
  List<LyricLine> lines,
  Map<int, FitLine> fit, {
  int? lengthMs,
}) {
  bool timeless(int i) =>
      lines[i].startMs == null || lines[i].passed || lines[i].label;
  // The fitted lines that had a start, in order: the anchors.
  final anchors = [
    for (var i = 0; i < lines.length; i++)
      if (fit[i] != null && !timeless(i)) i,
  ];
  final starts = List<int>.filled(lines.length, 0);
  // Lines without a time that were not fitted, filled in after the rest.
  final unplaced = <int>[];
  var before = -1; // index into anchors of the last anchor at or before i
  for (var i = 0; i < lines.length; i++) {
    while (before + 1 < anchors.length && anchors[before + 1] <= i) {
      before++;
    }
    final fitted = fit[i];
    if (fitted != null) {
      starts[i] = fitted.startMs;
      continue;
    }
    if (timeless(i)) {
      unplaced.add(i);
      continue;
    }
    final old = lines[i].startMs!;
    final after = before + 1 < anchors.length ? anchors[before + 1] : null;
    final prev = before >= 0 ? anchors[before] : null;
    if (prev != null && after != null) {
      final a0 = lines[prev].startMs!, a1 = lines[after].startMs!;
      final b0 = fit[prev]!.startMs, b1 = fit[after]!.startMs;
      starts[i] = a1 > a0
          ? b0 + ((old - a0) * (b1 - b0) / (a1 - a0)).round()
          : b0;
    } else if (prev != null) {
      starts[i] = old + fit[prev]!.startMs - lines[prev].startMs!;
    } else if (after != null) {
      starts[i] = old + fit[after]!.startMs - lines[after].startMs!;
    } else {
      starts[i] = old;
    }
  }
  // In order, so a run of such rows keeps the start above it; a run at the
  // top takes the start of the first other row.
  final isUnplaced = {...unplaced};
  var first = 0;
  while (first < lines.length && isUnplaced.contains(first)) {
    first++;
  }
  for (final i in unplaced) {
    starts[i] = i > first
        ? starts[i - 1]
        : (first < lines.length ? starts[first] : 0);
  }
  for (var i = 0; i < starts.length; i++) {
    if (starts[i] < 0) starts[i] = 0;
    if (lengthMs != null && starts[i] > lengthMs) starts[i] = lengthMs;
    if (i > 0 && starts[i] < starts[i - 1]) starts[i] = starts[i - 1];
  }
  // A row lit on its own time that the order above pushed onto a new line
  // the fit placed would hide it (it comes later at the same start; Codex
  // review of K2: a timed pause after a typed line): it starts where that
  // line ends, or at the next later start.
  for (var f = 0; f < lines.length; f++) {
    if (fit[f] == null || !timeless(f)) continue;
    final at = starts[f];
    var k = f + 1;
    while (k < lines.length &&
        starts[k] == at &&
        (lines[k].passed || lines[k].label || fit[k] != null)) {
      k++;
    }
    if (k >= lines.length || starts[k] != at) continue;
    int? later;
    for (var j = k + 1; j < lines.length && later == null; j++) {
      if (starts[j] > at) later = starts[j];
    }
    final end = fit[f]!.endMs;
    final to = end != null && end > at && (later == null || end <= later)
        ? end
        : later;
    if (to == null) continue;
    for (var j = k; j < lines.length && starts[j] < to; j++) {
      starts[j] = to;
    }
  }
  return starts;
}

/// Every line's start after a fit of plain words ([RecordingFit.plain]):
/// a placed line takes its fitted start; a blank line starts where the
/// placed line before it ends (0 before the first), so it lights during
/// the pause; any other line not placed (a section header, a repeat mark,
/// a line the aligner cannot read) starts with the next placed line, and
/// at the end where the last one ends. Starts never go back and stay
/// within the recording's [lengthMs].
List<int> plainLineStarts(
  List<LyricLine> lines,
  Map<int, FitLine> fit, {
  int? lengthMs,
}) {
  // First the placed lines and the blank lines; then every other line
  // takes the start of the next line that has one, a blank line too, so a
  // header just before a pause does not swallow it (Codex review of H2).
  final known = List<int?>.filled(lines.length, null);
  int? endBefore;
  for (var i = 0; i < lines.length; i++) {
    final placed = fit[i];
    if (placed != null) {
      known[i] = placed.startMs;
      endBefore = placed.endMs ?? placed.startMs;
    } else if (lines[i].isGap) {
      known[i] = endBefore ?? 0;
    }
  }
  final starts = List<int>.filled(lines.length, 0);
  int? next;
  int? lastEnd;
  for (final placed in fit.values) {
    final end = placed.endMs ?? placed.startMs;
    if (lastEnd == null || end > lastEnd) lastEnd = end;
  }
  for (var i = lines.length - 1; i >= 0; i--) {
    starts[i] = known[i] ?? next ?? lastEnd ?? 0;
    if (known[i] != null) next = known[i];
  }
  for (var i = 0; i < starts.length; i++) {
    if (starts[i] < 0) starts[i] = 0;
    if (lengthMs != null && starts[i] > lengthMs) starts[i] = lengthMs;
    if (i > 0 && starts[i] < starts[i - 1]) starts[i] = starts[i - 1];
  }
  return starts;
}

/// [lyrics] with their lines at [starts]; each line's end and word times
/// move as far as its start did. With [labelUnsung] (plain words timed by a fit, H5) the
/// rows that are not sung ([isUnsungLine]: headers, repeat marks) become
/// label rows, never lit; lyrics timed by their source keep every row a
/// line, as before.
///
/// [words] (a fit's, by line index) replace a line's own word times where
/// the fit has them: they are where this recording sings the words. Where
/// the fit has none, a line keeps its own (moved with its start) only with
/// [ownWords]: another version's word times are another recording's pace.
///
/// An edit's rows keep their label (an untimed header). A passed row (a
/// line of the edit without a usable time) is lit when the fit placed it
/// ([placed], [StoredFit.placed], plan 10 K2); the others stay passed over.
Lyrics withStarts(
  Lyrics lyrics,
  List<int> starts, {
  bool labelUnsung = false,
  List<List<WordTime?>?>? words,
  bool ownWords = true,
  List<int>? placed,
}) {
  final lines = lyrics.lines;
  final lit = {...?placed};
  return Lyrics(
    source: lyrics.source,
    lines: [
      for (var i = 0; i < lines.length; i++)
        _withWords(
          lines[i].movedTo(
            starts[i],
            label: lines[i].label || labelUnsung && isUnsungLine(lines[i].text),
            passed: lines[i].passed && !lit.contains(i),
          ),
          words != null && i < words.length ? words[i] : null,
          keepOwn: ownWords,
        ),
    ],
  );
}

LyricLine _withWords(
  LyricLine line,
  List<WordTime?>? words, {
  required bool keepOwn,
}) => words == null && keepOwn
    ? line
    : LyricLine(
        line.text,
        startMs: line.startMs,
        endMs: line.endMs,
        label: line.label,
        passed: line.passed,
        words: words,
      );

/// Whether two fits' [StoredFit.words] are the same.
bool sameFitWords(List<List<WordTime?>?>? a, List<List<WordTime?>?>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    if (x == null || y == null) {
      if (x != y) return false;
      continue;
    }
    if (x.length != y.length) return false;
    for (var j = 0; j < x.length; j++) {
      if (x[j] != y[j]) return false;
    }
  }
  return true;
}

/// How long nothing may be sung before fitted lyrics show a "..." row
/// there (plan 10 L). The user may want it tweaked later (2026-12-03: "not
/// sure about 8s"): this is the one place to change it. The same length as
/// heard lyrics' gap rows.
const fitPauseMs = 8000;

/// [lyrics] (a fit's, as [withStarts] made them) with an empty timed row,
/// shown as "...", wherever nothing is sung for [pauseMs] or more, so the
/// line before does not stay lit through the music (plan 10 L):
///
/// - at 0 when the first lit row starts that late (a long intro);
/// - where a sung line ends when the next lit row starts that much later;
/// - where the last sung line ends when the song ([songMs]) goes on that
///   long after it.
///
/// [offsetMs] is the hand offset the place shows the lyrics with (a row at
/// t is heard at t + [offsetMs]): it changes how long the intro and the end
/// are heard, not the pauses between lines.
///
/// A line's end is its last timed word's: the fit gives word times only to
/// the lines it is sure of, so no row follows a line it was not sure of.
/// A gap row the lyrics have already is kept and nothing is added beside
/// it (its own time may mark a held note the fit's word end misses). A row
/// goes before the first header between the two lines (a header heads the
/// part after the music), else after the rows that start by the line's
/// end (an edit's lines passed over); rows after it that started earlier
/// (never lit, never jumped to) take its start, so the rows stay in time
/// order for [Lyrics.lineAt]. Gives [lyrics] itself when nothing is added,
/// and plain lyrics as they are.
Lyrics withPauses(
  Lyrics lyrics, {
  int? songMs,
  int offsetMs = 0,
  int pauseMs = fitPauseMs,
}) {
  if (!lyrics.timed) return lyrics;
  final lines = [...lyrics.lines];
  bool lit(LyricLine line) => !line.label && !line.passed;
  // Row index -> the gap row to put before it (lines.length: at the end).
  final before = <int, LyricLine>{};

  // Where a row starting at [at] goes among lines[from..to); the rows
  // from there on that start earlier are moved to [at].
  int placeOf(int at, int from, int to) {
    var place = from;
    while (place < to && !lines[place].label && lines[place].startMs! <= at) {
      place++;
    }
    for (var k = place; k < to && lines[k].startMs! < at; k++) {
      lines[k] = lines[k].movedTo(at);
    }
    return place;
  }

  final first = lines.indexWhere(lit);
  if (first >= 0 &&
      !lines[first].isGap &&
      lines[first].startMs! + offsetMs >= pauseMs) {
    before[0] = LyricLine('', startMs: 0, endMs: lines[first].startMs);
  }
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (!lit(line) || line.isGap) continue;
    final end = line.words?.whereType<WordTime>().lastOrNull?.endMs;
    if (end == null) continue;
    var next = i + 1;
    while (next < lines.length && !lit(lines[next])) {
      next++;
    }
    if (next < lines.length) {
      final nextStart = lines[next].startMs!;
      if (lines[next].isGap || nextStart - end < pauseMs) continue;
      before[placeOf(end, i + 1, next)] = LyricLine(
        '',
        startMs: end,
        endMs: nextStart,
      );
    } else if (songMs != null && songMs - (end + offsetMs) >= pauseMs) {
      before[placeOf(end, i + 1, lines.length)] = LyricLine(
        '',
        startMs: end,
        endMs: songMs - offsetMs,
      );
    }
  }
  if (before.isEmpty) return lyrics;
  return Lyrics(
    source: lyrics.source,
    lines: [
      for (var i = 0; i <= lines.length; i++) ...[
        ?before[i],
        if (i < lines.length) lines[i],
      ],
    ],
  );
}
