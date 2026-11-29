// Tests for plan 10 Stage K: fitting an edit whose lines are partly
// without times (lines typed in the lyrics editor, or a time cleared).
// Every sung line must get a start from the recording, not only the timed
// ones. The fit runs on a made-up recording read from the emission cache,
// as in lyrics_fit_plain_test.dart. The words are made up.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_edit.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';

import 'line_fit_test.dart' show fakeEmission;

/// Nine lines "ab", "cd", ... "qr", line k said at frames 10 + 20k and
/// 11 + 20k (0.2 + 0.4k seconds).
const _letters = 'abcdefghijklmnopqr';
const _lineCount = 9;
final _nine = fakeEmission(10 + 20 * _lineCount, {
  for (var k = 0; k < _lineCount; k++) ...{
    10 + 20 * k: _letters[2 * k],
    11 + 20 * k: _letters[2 * k + 1],
  },
});

/// Where line [k] is sung, in ms.
int sungAt(int k) => (10 + 20 * k) * 20;

String textOf(int k) => _letters.substring(2 * k, 2 * k + 2);

void main() {
  group('fitNow on lyrics partly without times', () {
    late Directory dir;
    late String audio;
    late String cache;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('mixed-fit');
      audio = '${dir.path}/song.mp3';
      File(audio).writeAsBytesSync(List.filled(999, 0));
      cache = '${dir.path}/song.emission';
      writeEmissionCache(cache, 999, (
        emission: _nine,
        seconds: _nine.frames * 0.02,
      ));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    /// The nine lines; those in [timed] have a start 300 ms after where
    /// they are sung, the others none.
    RecordingFit fitOf(Set<int> timed, {List<String>? texts}) => fitNow(
      audio,
      [
        for (var k = 0; k < _lineCount; k++)
          (
            startMs: timed.contains(k) ? sungAt(k) + 300 : null,
            endMs: null,
            text: texts?[k] ?? textOf(k),
          ),
      ],
      const FitTools(
        onnxRuntimePath: 'none.dll',
        modelPath: 'none.onnx',
        mpvPath: 'none.dll',
        tempDir: '.',
      ),
      emissionCachePath: cache,
    );

    test('six timed lines and three new ones: every line is placed', () {
      final result = fitOf({0, 1, 2, 4, 5, 7});
      expect(result.plain, isFalse);
      expect(result.lines.keys.toList()..sort(), [
        for (var k = 0; k < 9; k++) k,
      ]);
      for (var k = 0; k < _lineCount; k++) {
        expect(result.lines[k]!.startMs, sungAt(k), reason: 'line $k');
        expect(result.lines[k]!.sure, isTrue, reason: 'line $k');
      }
      // The new lines light word by word, as the timed ones do.
      for (final k in [3, 6, 8]) {
        expect(result.lines[k]!.words, isNotNull, reason: 'line $k');
        expect(result.lines[k]!.words!.single!.startMs, sungAt(k));
      }
      expect(result.fits, isTrue);
    });

    test('fully timed lyrics fit as before', () {
      final result = fitOf({for (var k = 0; k < 9; k++) k});
      expect(result.plain, isFalse);
      for (var k = 0; k < _lineCount; k++) {
        expect(result.lines[k]!.startMs, sungAt(k), reason: 'line $k');
      }
      expect(result.fits, isTrue);
    });

    test(
      'with fewer timed lines than new ones the edit fits as plain words',
      () {
        final result = fitOf({0, 4});
        expect(result.plain, isTrue);
        expect(result.lines.length, _lineCount);
        for (var k = 0; k < _lineCount; k++) {
          expect(result.lines[k]!.startMs, sungAt(k), reason: 'line $k');
        }
        expect(result.fits, isTrue);
      },
    );

    test('a new section header is not fitted', () {
      final texts = [for (var k = 0; k < _lineCount; k++) textOf(k)];
      texts[3] = '[Chorus]';
      final result = fitOf({0, 1, 2, 4, 5, 7}, texts: texts);
      expect(result.lines.containsKey(3), isFalse);
      expect(result.lines[6]!.startMs, sungAt(6));
      expect(result.lines[8]!.startMs, sungAt(8));
    });
  });

  test(
    'plain words that cannot be checked fit among 3 or more timed lines',
    () {
      // Two different lines over and over: as plain words the shuffled-order
      // check cannot tell, so the fit uses the 3 timed lines (Codex review).
      final texts = fitTextsOf([
        for (var k = 0; k < 7; k++)
          (
            startMs: k < 3 ? 1000 + 2000 * k : null,
            endMs: null,
            text: k.isEven ? 'Stay with me' : 'Come back home',
          ),
      ]);
      expect(texts, isNotNull);
      expect(texts!.plain, isFalse);
      expect(texts.untimed.keys, [3, 4, 5, 6]);
    },
  );

  group('an edit with new lines, as the Lyrics place shows it', () {
    // The edit as typed: new lines and a blank one have no start, a header
    // was added too. editForShow gives them the start above and passes
    // them over until a fit places them.
    final shown = editForShow(const [
      LyricLine('ab', startMs: 1000),
      LyricLine('cd'), // new
      LyricLine(''), // blank, new
      LyricLine('[Chorus]'), // header, new
      LyricLine('ef', startMs: 9000),
    ]);

    test('the fit reads the new rows as lines without a time', () {
      expect(shown.lines[1].passed, isTrue);
      expect(shown.lines[1].startMs, 1000);
      expect(
        [for (final line in fitInputOf(shown.lines)) line.startMs],
        [1000, null, null, null, 9000],
      );
    });

    test('a placed new line takes its start and is lit; rows not placed '
        'keep the start above; the header keeps its label', () {
      const fit = {
        0: FitLine(1200, sure: true),
        1: FitLine(4000, endMs: 5000, sure: true),
        4: FitLine(9200, sure: true),
      };
      final starts = fittedLineStarts(shown.lines, fit);
      expect(starts, [1200, 4000, 4000, 4000, 9200]);
      final fitted = withStarts(shown, starts, placed: const [1]);
      expect(fitted.lines[1].passed, isFalse);
      expect(fitted.lines[2].passed, isTrue);
      expect(fitted.lines[3].label, isTrue);
      expect(fitted.lineAt(4100), 1);
      expect(fitted.lineAt(8000), 1);
      expect(fitted.lineAt(9300), 4);
    });

    test('a new line the fit did not place stays passed over', () {
      const fit = {0: FitLine(1200, sure: true), 4: FitLine(9200, sure: true)};
      final starts = fittedLineStarts(shown.lines, fit);
      expect(starts, [1200, 1200, 1200, 1200, 9200]);
      final fitted = withStarts(shown, starts, placed: const []);
      expect(fitted.lines[1].passed, isTrue);
      expect(fitted.lineAt(4000), 0);
    });

    test('a row not placed above the first start stays passed over', () {
      // Codex review: an unreadable new row at the top.
      final top = editForShow(const [
        LyricLine('123'), // new, the aligner cannot read it
        LyricLine('ab', startMs: 1000),
        LyricLine('cd', startMs: 3000),
      ]);
      const fit = {1: FitLine(1200, sure: true), 2: FitLine(3200, sure: true)};
      final starts = fittedLineStarts(top.lines, fit);
      expect(starts, [1200, 1200, 3200]);
      final fitted = withStarts(top, starts, placed: const []);
      expect(fitted.lines[0].passed, isTrue);
      expect(fitted.lineAt(1300), 1);
    });

    test('a timed pause pushed onto a placed new line moves past it', () {
      // Codex review: the pause's own time, stretched, falls before the new
      // line, so keeping the order puts it on the new line's start, and as
      // the later row it would be lit in its place.
      final paused = editForShow(const [
        LyricLine('ab', startMs: 1000),
        LyricLine('cd'), // new
        LyricLine('', startMs: 2500), // a timed pause
        LyricLine('ef', startMs: 9000),
        LyricLine('gh', startMs: 13000),
      ]);
      const fit = {
        0: FitLine(1000, sure: true),
        1: FitLine(4000, endMs: 5000, sure: true),
        3: FitLine(9000, sure: true),
        4: FitLine(13000, sure: true),
      };
      final starts = fittedLineStarts(paused.lines, fit);
      expect(starts, [1000, 4000, 5000, 9000, 13000]);
      final fitted = withStarts(paused, starts, placed: const [1]);
      expect(fitted.lineAt(4100), 1);
      expect(fitted.lineAt(5100), 2);
    });

    test('a time cleared in an edit does not keep the fit made with it', () {
      // Codex review: B at A's time, then cleared, shows at the same start.
      final timedB = editForShow(const [
        LyricLine('ab', startMs: 1000),
        LyricLine('cd', startMs: 1000),
        LyricLine('ef', startMs: 3000),
      ]);
      final clearedB = editForShow(const [
        LyricLine('ab', startMs: 1000),
        LyricLine('cd'),
        LyricLine('ef', startMs: 3000),
      ]);
      expect(timedB.lines[1].startMs, clearedB.lines[1].startMs);
      expect(lyricsHashOf(timedB), isNot(lyricsHashOf(clearedB)));
    });

    test('lyrics without such rows keep their fingerprint', () {
      const lyrics = Lyrics(
        source: 'lrclib',
        lines: [LyricLine('ab', startMs: 1000)],
      );
      // As before plan 10 K2: the lines' JSON alone.
      expect(lyricsHashOf(lyrics), '6fcb2f4231e123fe');
    });
  });

  test('a whole edit of six timed lines and three new ones: every line is '
      'lit where it is sung, word by word, also as stored and read back', () {
    final dir = Directory.systemTemp.createTempSync('mixed-edit');
    addTearDown(() => dir.deleteSync(recursive: true));
    final audio = '${dir.path}/song.mp3';
    File(audio).writeAsBytesSync(List.filled(999, 0));
    final cache = '${dir.path}/song.emission';
    writeEmissionCache(cache, 999, (
      emission: _nine,
      seconds: _nine.frames * 0.02,
    ));
    const timed = {0, 1, 2, 4, 5, 7};
    final shown = editForShow([
      for (var k = 0; k < _lineCount; k++)
        LyricLine(
          textOf(k),
          startMs: timed.contains(k) ? sungAt(k) + 300 : null,
        ),
    ]);
    final result = fitNow(
      audio,
      fitInputOf(shown.lines),
      const FitTools(
        onnxRuntimePath: 'none.dll',
        modelPath: 'none.onnx',
        mpvPath: 'none.dll',
        tempDir: '.',
      ),
      emissionCachePath: cache,
    );
    expect(result.fits, isTrue);
    final stored = StoredFit(
      lyricsHash: lyricsHashOf(shown),
      audioBytes: 999,
      starts: fittedLineStarts(shown.lines, result.lines),
      sureShare: result.sureShare,
      fittedAtMs: 0,
      words: [for (var k = 0; k < _lineCount; k++) result.lines[k]?.words],
      placed: [
        for (var k = 0; k < _lineCount; k++)
          if (shown.lines[k].passed && result.lines[k] != null) k,
      ],
    );
    expect(stored.placed, [3, 6, 8]);
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    store.saveLyricsFit('1_1', 'edited', stored);
    final back = store.lyricsFitOf('1_1', 'edited')!;
    expect(back.placed, [3, 6, 8]);
    expect(back.isFor(shown), isTrue);
    final fitted = withStarts(
      shown,
      back.starts!,
      words: back.words,
      placed: back.placed,
    );
    for (var k = 0; k < _lineCount; k++) {
      expect(fitted.lines[k].startMs, sungAt(k), reason: 'line $k');
      expect(fitted.lineAt(sungAt(k) + 10), k, reason: 'line $k');
      expect(fitted.lines[k].words, isNotNull, reason: 'line $k');
    }
  });
}
