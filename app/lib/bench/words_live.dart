/// Plan 10 J8: word sync in the release app, on real songs of the test
/// account, muted, with the audio decoded.
///
/// Each song is given with what it should show: `heard` (words the app heard
/// before, kept in the data folder), `lrc` (LRCLIB lyrics with word stamps)
/// or `fit` (timed lyrics fitted to the recording here, with the real
/// aligner: the fit model must be in the data folder). For each: the song
/// plays the way a click plays it; the Lyrics place opens; the lyrics shown
/// are checked for word times (how many lines and words, in order, inside
/// their lines); the song moves into a word-timed line and the place is
/// checked for the word-lit line; the player's position reports are timed;
/// frames are timed while the words fill; then the song is paused and the
/// frames drawn while paused are counted (none are wanted).
///
/// Results hold numbers, sources and yes/no only, never words or names.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../lyrics/line_fit.dart' show isUnsungLine, romanize;
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_edit.dart' show editedSource;
import '../lyrics/lyrics_fitter.dart';
import '../playback/playback_controller.dart';
import '../playback/player_service.dart';
import '../ui/library_controller.dart';

class WordsLiveBench {
  WordsLiveBench({
    required this.library,
    required this.player,
    required this.playback,
    required this.lyrics,
    required this.fitter,
    required this.keys,
  });

  final LibraryController library;
  final PlayerService player;
  final PlaybackController playback;
  final LyricsController lyrics;
  final LyricsFitter? fitter;

  /// "kind=ownerId_audioId", kind one of heard, lrc, fit, mixed, pauses.
  final List<String> keys;

  Future<Map<String, Object?>> run() async {
    final songs = <Map<String, Object?>>[];
    for (final entry in keys) {
      final cut = entry.indexOf('=');
      if (cut < 0) {
        songs.add({'error': 'give kind=key'});
        continue;
      }
      final kind = entry.substring(0, cut);
      final key = entry.substring(cut + 1);
      final row = <String, Object?>{'kind': kind};
      songs.add(row);
      try {
        await _song(kind, key, row);
      } on Object catch (error) {
        row['error'] = '${error.runtimeType}: ${_short('$error')}';
      } finally {
        await player.stop();
        // Only the check's own save goes: the data folder stays as it was.
        final saved = _savedEditOf;
        if (saved != null) {
          lyrics.undoLastSave(key: saved);
          _savedEditOf = null;
          row['editUndone'] = lyrics.edit == null;
        }
      }
    }
    return {'songs': songs, 'memoryMB': ProcessInfo.currentRss ~/ (1 << 20)};
  }

  Future<void> _song(String kind, String key, Map<String, Object?> row) async {
    final track = library.all
        .where((t) => t.sourceKey == key && t.inLibrary)
        .firstOrNull;
    if (track == null) {
      row['error'] = 'not in the library';
      return;
    }
    final timing = await playback.playFrom([track], 0);
    row['play'] = {
      'ok': timing?.ok,
      'toSoundMs': timing?.toSoundMs,
      'sampleRate': timing?.sampleRate,
    };
    if (library.view.kind != ViewKind.lyrics) library.toggleLyrics();
    lyrics.show(track);
    final asked = Stopwatch()..start();
    while (!(lyrics.state is LyricsShown &&
            !(lyrics.state as LyricsShown).refreshing) &&
        !(kind == 'pauses' &&
            (lyrics.state is LyricsMissing || lyrics.state is LyricsFailed)) &&
        asked.elapsed < const Duration(seconds: 40)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final state = lyrics.state;
    if (state is! LyricsShown) {
      row['lyrics'] = '${state.runtimeType}';
      return;
    }
    if (kind == 'pauses') {
      // Plan 10 L: fitted lyrics, the "..." rows the Lyrics place adds.
      if (!lyrics.isFitted(state.lyrics)) row['fit'] = await _fit(state.lyrics);
      row['pauses'] = await _pauses(state.lyrics);
      return;
    }
    if (kind == 'fit') {
      row['fit'] = await _fit(state.lyrics);
    }
    int? litLine;
    if (kind == 'mixed') {
      final facts = await _mixed(state.lyrics);
      row['mixed'] = facts;
      litLine = facts['litLine'] as int?;
      if (facts.containsKey('error')) return;
    }
    final shown = lyrics.timedOf((lyrics.state as LyricsShown).lyrics);
    row['lyrics'] = _wordFacts(shown, (lyrics.state as LyricsShown).lyrics);
    row['fitted'] = lyrics.isFitted((lyrics.state as LyricsShown).lyrics);

    // Into a word-timed line: the middle of its second timed word.
    final index =
        litLine ??
        shown.lines.indexWhere(
          (line) => (line.words?.whereType<WordTime>().length ?? 0) >= 3,
        );
    if (index < 0) {
      row['lit'] = 'no line with 3 timed words';
      return;
    }
    final word = shown.lines[index].words!.whereType<WordTime>().elementAt(1);
    final offset = lyrics.offsetOf((lyrics.state as LyricsShown).lyrics.source);
    final at = word.startMs + (word.endMs - word.startMs) ~/ 2 + offset;
    await playback.seek(Duration(milliseconds: at));
    await Future<void>.delayed(const Duration(milliseconds: 900));
    row['lit'] = {
      'line': index,
      'wordLitLineShown': _sungClips() == 1,
      'stillPlaying': player.playing.value,
    };

    // The player's position reports while playing.
    final reports = <int>[];
    final clock = Stopwatch()..start();
    final listening = player.positions.listen(
      (_) => reports.add(clock.elapsedMilliseconds),
    );
    final frames = <FrameTiming>[];
    void onTimings(List<FrameTiming> timings) => frames.addAll(timings);
    SchedulerBinding.instance.addTimingsCallback(onTimings);
    await Future<void>.delayed(const Duration(seconds: 3));
    await listening.cancel();
    SchedulerBinding.instance.removeTimingsCallback(onTimings);
    final gaps = [
      for (var i = 1; i < reports.length; i++) reports[i] - reports[i - 1],
    ]..sort();
    row['positionReports'] = {
      'in3s': reports.length,
      'medianGapMs': gaps.isEmpty ? null : gaps[gaps.length ~/ 2],
      'maxGapMs': gaps.isEmpty ? null : gaps.last,
    };
    row['framesWhileLit'] = _frameFacts(frames, 3);

    // Paused: no frames wanted once the clock has stopped.
    await playback.playOrPause();
    await Future<void>.delayed(const Duration(seconds: 1));
    final paused = <FrameTiming>[];
    void onPaused(List<FrameTiming> timings) => paused.addAll(timings);
    SchedulerBinding.instance.addTimingsCallback(onPaused);
    await Future<void>.delayed(const Duration(seconds: 2));
    SchedulerBinding.instance.removeTimingsCallback(onPaused);
    row['paused'] = {
      'playing': player.playing.value,
      'framesIn2s': paused.length,
      'wordLitLineShown': _sungClips() == 1,
    };
    row['memoryMB'] = ProcessInfo.currentRss ~/ (1 << 20);
  }

  /// Fits [shown] to the recording with the real aligner.
  Future<Map<String, Object?>> _fit(Lyrics shown) async {
    final fitter = this.fitter;
    if (fitter == null) return {'error': 'no fitter'};
    if (!fitter.modelReady) return {'error': 'no fit model in the data folder'};
    final clock = Stopwatch()..start();
    final outcome = await fitter.fitShown();
    final fit = lyrics.fitFor(shown);
    final words = fit?.words;
    final starts = fit?.starts;
    // How far each fitted line's first timed word is from its fitted start.
    final firstWordMs = <int>[];
    if (words != null && starts != null) {
      for (var i = 0; i < words.length && i < starts.length; i++) {
        final first = words[i]?.whereType<WordTime>().firstOrNull;
        if (first != null) firstWordMs.add((first.startMs - starts[i]).abs());
      }
    }
    firstWordMs.sort();
    return {
      'outcome': outcome.runtimeType.toString(),
      'ms': clock.elapsedMilliseconds,
      'sure': fit?.sureShare,
      'linesWithWords': words?.where((line) => line != null).length,
      'firstWordFromLineStartMs': firstWordMs.isEmpty
          ? null
          : {
              'median': firstWordMs[firstWordMs.length ~/ 2],
              'max': firstWordMs.last,
            },
    };
  }

  /// The upload whose edit [_mixed] saved, until the check undoes it.
  String? _savedEditOf;

  /// Plan 10 K4: an edit whose lines are partly without times, fitted. The
  /// source's timed lyrics are fitted first as they are (the reference);
  /// then an edit of them is saved with three sung lines' times removed
  /// (at 30, 50 and 70% of the song's sung lines), as typed lines have
  /// none, and fitted. Each such line must be lit at its own place (not
  /// passed over), near where the reference fit put it; the other lines
  /// must stay where the reference put them. Gives the line to seek into
  /// ('litLine': the first such line with 2 or more timed words).
  Future<Map<String, Object?>> _mixed(Lyrics source) async {
    final fitter = this.fitter;
    if (fitter == null) return {'error': 'no fitter'};
    if (!fitter.modelReady) return {'error': 'no fit model in the data folder'};
    if (!source.timed) return {'error': 'the lyrics shown are not timed'};
    if (lyrics.edit != null) return {'error': 'the song has an edit already'};
    final referenceOutcome = await fitter.fitShown();
    final reference = lyrics.fitFor(source)?.starts;
    if (reference == null) {
      return {
        'error': 'the source lyrics did not fit',
        'referenceOutcome': referenceOutcome.runtimeType.toString(),
      };
    }
    final sung = [
      for (var i = 0; i < source.lines.length; i++)
        if (!source.lines[i].isGap &&
            !isUnsungLine(source.lines[i].text) &&
            romanize(source.lines[i].text).words.isNotEmpty)
          i,
    ];
    if (sung.length < 12) return {'error': 'fewer than 12 sung lines'};
    final cleared = [
      for (final share in const [0.3, 0.5, 0.7])
        sung[(sung.length * share).floor()],
    ];
    _savedEditOf = lyrics.shownKey;
    lyrics.saveEdit([
      for (var i = 0; i < source.lines.length; i++)
        LyricLine(
          source.lines[i].text,
          startMs: cleared.contains(i) ? null : source.lines[i].startMs,
        ),
    ]);
    bool editShown() => switch (lyrics.state) {
      LyricsShown(:final lyrics) => lyrics.source == editedSource,
      _ => false,
    };
    final asked = Stopwatch()..start();
    while (!editShown() && asked.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final state = lyrics.state;
    if (state is! LyricsShown || state.lyrics.source != editedSource) {
      return {'error': 'the edit did not show'};
    }
    final edit = state.lyrics;
    final passedBefore = [for (final i in cleared) edit.lines[i].passed];
    final clock = Stopwatch()..start();
    final outcome = await fitter.fitShown();
    final ms = clock.elapsedMilliseconds;
    final fit = lyrics.fitFor(edit);
    final starts = fit?.starts;
    if (starts == null || starts.length != reference.length) {
      return {
        'error': 'the edit did not fit',
        'outcome': outcome.runtimeType.toString(),
        'sure': fit?.sureShare,
      };
    }
    final shown = lyrics.timedOf(edit);
    int? litLine;
    final lines = <Map<String, Object?>>[];
    for (final i in cleared) {
      final line = shown.lines[i];
      final timedWords = line.words?.whereType<WordTime>().length ?? 0;
      if (litLine == null && timedWords >= 2) litLine = i;
      lines.add({
        'line': i,
        'passedOver': line.passed,
        'litAtItsStart': shown.lineAt(starts[i] + 150) == i,
        'fromReferenceMs': (starts[i] - reference[i]).abs(),
        'timedWords': timedWords,
        'words': lineWords(line.text).length,
      });
    }
    final others = [
      for (final i in sung)
        if (!cleared.contains(i)) (starts[i] - reference[i]).abs(),
    ]..sort();
    return {
      'referenceOutcome': referenceOutcome.runtimeType.toString(),
      'outcome': outcome.runtimeType.toString(),
      'ms': ms,
      'sure': fit!.sureShare,
      'passedBeforeFit': passedBefore,
      'newLines': lines,
      'otherLinesFromReferenceMs': {
        'median': others[others.length ~/ 2],
        'p90': others[(others.length * 0.9).floor()],
        'max': others.last,
        'over1s': others.where((d) => d > 1000).length,
        'of': others.length,
      },
      'litLine': litLine,
    };
  }

  /// What the lyrics shown hold in word times.
  Map<String, Object?> _wordFacts(Lyrics shown, Lyrics source) {
    var linesWithWords = 0, words = 0, timedWords = 0, outOfOrder = 0;
    var outsideLine = 0;
    for (var i = 0; i < shown.lines.length; i++) {
      final line = shown.lines[i];
      final lineWords = line.words;
      if (lineWords == null) continue;
      linesWithWords++;
      words += lineWords.length;
      var previous = -1;
      final next = i + 1 < shown.lines.length
          ? shown.lines[i + 1].startMs
          : null;
      for (final word in lineWords.whereType<WordTime>()) {
        timedWords++;
        if (word.startMs < previous || word.endMs < word.startMs) outOfOrder++;
        previous = word.startMs;
        final start = line.startMs ?? 0;
        if (word.startMs < start - 1000 ||
            (next != null && word.startMs > next + 1000)) {
          outsideLine++;
        }
      }
    }
    return {
      'source': source.source,
      'timed': shown.timed,
      'lines': shown.lines.where((line) => !line.isGap).length,
      'linesWithWords': linesWithWords,
      'words': words,
      'timedWords': timedWords,
      'outOfOrder': outOfOrder,
      'outsideTheirLine': outsideLine,
    };
  }

  /// Plan 10 L: the "..." rows the Lyrics place shows for [source] after its
  /// fit, and for the intro, the first pause between lines and the end: the
  /// song moved into the middle of the row, the row lit there in the window.
  Future<Map<String, Object?>> _pauses(Lyrics source) async {
    final timed = lyrics.timedOf(source);
    final shown = lyrics.pausedOf(source);
    final offset = lyrics.offsetOf(source.source);
    final facts = <String, Object?>{
      'fitted': lyrics.isFitted(source),
      'rowsFitted': timed.lines.length,
      'rowsShown': shown.lines.length,
    };
    // Why rows were added or not: the gap rows the lyrics have already,
    // the intro, the longest pause after a line with word times, and the
    // song after the last such line.
    bool lit(LyricLine line) => !line.label && !line.passed;
    int? endOf(LyricLine line) =>
        line.words?.whereType<WordTime>().lastOrNull?.endMs;
    final firstLit = timed.lines.where(lit).firstOrNull;
    int? longest;
    int? lastEnd;
    var lastTimed = -1;
    for (var i = 0; i < timed.lines.length; i++) {
      final line = timed.lines[i];
      final end = endOf(line);
      if (!lit(line) || line.isGap || end == null) continue;
      lastEnd = end;
      lastTimed = i;
      final next = timed.lines.skip(i + 1).where(lit).firstOrNull;
      if (next == null || next.isGap) continue;
      final pause = next.startMs! - end;
      if (longest == null || pause > longest) longest = pause;
    }
    final songMs = lyrics.track == null
        ? null
        : lyrics.track!.durationSec * 1000;
    facts['why'] = {
      'gapRowsAlready': timed.lines.where((l) => l.isGap && lit(l)).length,
      'firstLitStartMs': firstLit?.startMs,
      'firstLitIsGap': firstLit?.isGap,
      'linesWithWordTimes': timed.lines.where((l) => endOf(l) != null).length,
      'longestPauseAfterTimedLineMs': longest,
      // After the last line with word times: lit rows (lines the fit was
      // not sure of, or a gap row of the lyrics' own) mean no end row.
      'litRowsAfterLastTimedLine': lastTimed < 0
          ? null
          : timed.lines.skip(lastTimed + 1).where(lit).length,
      'gapRowAfterLastTimedLine': lastTimed < 0
          ? null
          : timed.lines.skip(lastTimed + 1).any((l) => l.isGap && lit(l)),
      'songAfterLastTimedLineMs': songMs == null || lastEnd == null
          ? null
          : songMs - lastEnd,
    };
    // The rows the place added: gap rows past the fitted ones, in order.
    final added = <int>[];
    var t = 0;
    for (var i = 0; i < shown.lines.length; i++) {
      // A header or passed row moved to a row's start is not new.
      if (t < timed.lines.length &&
          (identical(shown.lines[i], timed.lines[t]) ||
              !shown.lines[i].isGap)) {
        t++;
      } else {
        added.add(i);
      }
    }
    String kindOf(int i) => i == 0
        ? 'intro'
        : shown.lines.skip(i + 1).every((line) => line.label || line.passed)
        ? 'end'
        : 'between';
    facts['added'] = [
      for (final i in added)
        {
          'row': i,
          'kind': kindOf(i),
          'atMs': shown.lines[i].startMs,
          'lengthMs': shown.lines[i].endMs! - shown.lines[i].startMs!,
        },
    ];
    final checked = <Map<String, Object?>>[];
    for (final want in ['intro', 'between', 'end']) {
      final i = added.where((i) => kindOf(i) == want).firstOrNull;
      if (i == null) continue;
      final line = shown.lines[i];
      final middle = (line.startMs! + line.endMs!) ~/ 2;
      await playback.seek(Duration(milliseconds: middle + offset));
      await Future<void>.delayed(const Duration(milliseconds: 900));
      final lit = _litRow();
      checked.add({
        'kind': want,
        'row': i,
        'litRow': lit?.row,
        'litShowsDots': lit?.dots,
        'ok': lit?.row == i && lit?.dots == true,
        'stillPlaying': player.playing.value,
      });
    }
    facts['checked'] = checked;
    return facts;
  }

  /// The row the Lyrics place lights now (its index there) and whether it
  /// shows "..."; null when no row is lit.
  ({int row, bool dots})? _litRow() {
    ({int row, bool dots})? found;
    void visit(Element element) {
      final widget = element.widget;
      final child = widget is Semantics ? widget.child : null;
      final key = child?.key;
      if (widget is Semantics &&
          widget.properties.selected == true &&
          key is ValueKey<String> &&
          key.value.startsWith('lyrics-line-')) {
        var dots = false;
        void text(Element element) {
          final widget = element.widget;
          if (widget is Text && widget.data == '...') dots = true;
          element.visitChildren(text);
        }

        element.visitChildren(text);
        found = (
          row: int.parse(key.value.substring('lyrics-line-'.length)),
          dots: dots,
        );
        return;
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  /// How many word-lit lines the window shows now.
  int _sungClips() {
    var count = 0;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is ClipPath &&
          '${widget.clipper.runtimeType}' == '_SungClip') {
        count++;
      }
      element.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return count;
  }

  static Map<String, Object?> _frameFacts(List<FrameTiming> frames, int s) {
    if (frames.isEmpty) return {'frames': 0};
    final build = [for (final f in frames) f.buildDuration.inMicroseconds]
      ..sort();
    final raster = [for (final f in frames) f.rasterDuration.inMicroseconds]
      ..sort();
    int p95(List<int> sorted) =>
        sorted[(sorted.length * 0.95).floor().clamp(0, sorted.length - 1)];
    return {
      'frames': frames.length,
      'perSecond': frames.length / s,
      'buildP95Us': p95(build),
      'rasterP95Us': p95(raster),
      'over16ms': frames
          .where(
            (f) =>
                f.buildDuration.inMicroseconds > 16667 ||
                f.rasterDuration.inMicroseconds > 16667,
          )
          .length,
    };
  }

  /// An error's text without links (stream links carry signatures).
  static String _short(String text) {
    final cut = text.replaceAll(RegExp(r'https?://\S+'), '<link>');
    return cut.length > 160 ? cut.substring(0, 160) : cut;
  }
}
