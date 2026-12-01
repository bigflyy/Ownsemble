// Unit tests for plan 10 J7: fixing word times by hand in the lyrics
// editor (user 2026-11-30): a line's words open in its row; every time
// feature a line has works on one word (-0.1 s, +0.1 s, Starts now, Remove
// its time, Tap the words, undo); moving a word moves only that word, the
// word before is cut where they would overlap, and the first word's start
// is the line's start. Every line with a start opens (J7b, user
// 2026-12-01): words without a time show none until one is given.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_editor.dart';

void main() {
  // Line 2 has no word times; the others do.
  List<LyricLine> start() => const [
    LyricLine(
      'Ночь улица фонарь',
      startMs: 1000,
      words: [WordTime(1000, 1400), WordTime(1500, 2000), WordTime(2100, 2600)],
    ),
    LyricLine(
      'Somebody sings across',
      startMs: 3000,
      words: [WordTime(3000, 3400), WordTime(3500, 3900), WordTime(4000, 4600)],
    ),
    LyricLine('a line lit whole', startMs: 6000),
    LyricLine(
      'и снова',
      startMs: 8000,
      words: [WordTime(8000, 8400), WordTime(8500, 9000)],
    ),
  ];

  List<WordTime?> wordsOf(LyricsEditor editor, int line) =>
      editor.result[line].words!;

  test('every line with a start opens, word times or not; one at a time', () {
    final editor = LyricsEditor(start());
    expect(
      [for (var i = 0; i < 4; i++) editor.canTimeWords(i)],
      [true, true, true, true],
    );
    editor.openWords(2);
    expect(editor.wordsOpen, 2);
    expect(editor.wordTimesOf(2), [null, null, null, null]);
    editor.openWords(1);
    expect(editor.wordsOpen, 1);
    expect(editor.pickedWord, 0);
    editor.openWords(3, picked: 1);
    expect(editor.wordsOpen, 3);
    expect(editor.pickedWord, 1);
    editor.closeWords();
    expect(editor.wordsOpen, -1);
  });

  test('a nudge moves only that word, and undo takes it back', () {
    final editor = LyricsEditor(start())..nudgeWord(1, 1, 300);
    expect(wordsOf(editor, 1), const [
      WordTime(3000, 3400),
      WordTime(3800, 3900),
      WordTime(4000, 4600),
    ]);
    expect(editor.result[1].startMs, 3000);
    expect(editor.changed, isTrue, reason: 'a word change is a change');
    expect(editor.canUndo, isTrue);
    editor.undo();
    expect(wordsOf(editor, 1), start()[1].words);
    expect(editor.changed, isFalse);
    editor.redo();
    expect(wordsOf(editor, 1)[1], const WordTime(3800, 3900));
  });

  test('moved earlier, the word before is cut where they would overlap', () {
    final editor = LyricsEditor(start())..nudgeWord(1, 1, -200);
    expect(wordsOf(editor, 1), const [
      WordTime(3000, 3300),
      WordTime(3300, 3900),
      WordTime(4000, 4600),
    ]);
  });

  test('a word never passes the next one; its end follows its start', () {
    final editor = LyricsEditor(start())..nudgeWord(1, 1, 1000);
    final words = wordsOf(editor, 1);
    expect(words[1]!.startMs, 4000 - wordGapMs);
    expect(words[1]!.endMs, 4000, reason: 'up to the next word');
    expect(words[2], const WordTime(4000, 4600), reason: 'stays');
    // Nor goes before the word before it.
    editor.nudgeWord(1, 1, -5000);
    expect(wordsOf(editor, 1)[1]!.startMs, 3000 + wordGapMs);
    expect(wordsOf(editor, 1)[0]!.endMs, 3000 + wordGapMs);
  });

  test("the first word's start is the line's start", () {
    final editor = LyricsEditor(start())..nudgeWord(1, 0, -500);
    expect(editor.result[1].startMs, 2500);
    expect(wordsOf(editor, 1), const [
      WordTime(2500, 3400),
      WordTime(3500, 3900),
      WordTime(4000, 4600),
    ]);
    // The line's own buttons still move all of its words.
    editor.nudge(1, 100);
    expect(wordsOf(editor, 1)[2], const WordTime(4100, 4700));
  });

  test('Starts now sets a word; Remove its time clears it', () {
    final editor = LyricsEditor(start())..setWordStart(0, 1, 1700);
    expect(wordsOf(editor, 0)[1], const WordTime(1700, 2000));
    editor.clearWordTime(0, 1);
    expect(wordsOf(editor, 0), const [
      WordTime(1000, 1400),
      null,
      WordTime(2100, 2600),
    ]);
    // Starts now gives a word without a time one again, up to the next.
    editor.setWordStart(0, 1, 1600);
    expect(wordsOf(editor, 0)[1], const WordTime(1600, 2100));
    // With every time gone the line lights whole, and stays open to be
    // timed again.
    editor.openWords(0, picked: 2);
    for (var i = 0; i < 3; i++) {
      editor.clearWordTime(0, i);
    }
    expect(editor.result[0].words, isNull);
    expect(editor.canTimeWords(0), isTrue);
    expect(editor.wordsOpen, 0);
    expect(editor.wordTimesOf(0), [null, null, null]);
  });

  test('a changed text drops the words; the line stays open with its new '
      'words', () {
    final editor = LyricsEditor(start())
      ..openWords(1, picked: 2)
      ..setText(1, 'Somebody sang');
    expect(editor.result[1].words, isNull);
    expect(editor.wordsOpen, 1);
    expect(editor.wordTimesOf(1), [null, null]);
    expect(editor.pickedWord, 1, reason: 'kept inside the new words');
  });

  test('J7b: a line without word times gets them by hand', () {
    final editor = LyricsEditor(start())..openWords(2);
    // Starts now on the first word: its start is the line's start.
    editor.setWordStart(2, 0, 6100);
    expect(editor.result[2].startMs, 6100);
    expect(wordsOf(editor, 2), const [WordTime(6100, 6400), null, null, null]);
    // A later word: up to the next timed word or 300 ms.
    editor.setWordStart(2, 2, 6900);
    expect(wordsOf(editor, 2)[2], const WordTime(6900, 7200));
    expect(wordsOf(editor, 2)[0], const WordTime(6100, 6400), reason: 'kept');
    // A nudge moves a word with a time; one without stays.
    editor.nudgeWord(2, 1, 100);
    expect(wordsOf(editor, 2)[1], isNull);
    editor.nudgeWord(2, 2, 100);
    expect(wordsOf(editor, 2)[2], const WordTime(7000, 7200));
    editor.undo();
    editor.undo();
    editor.undo();
    expect(editor.result[2].words, isNull, reason: 'undone back to none');
    expect(editor.result[2].startMs, 6000);
  });

  test('J7b: a line with no start, a break or no words does not open', () {
    final editor = LyricsEditor(const [
      LyricLine('not timed yet'),
      LyricLine(''),
      LyricLine('timed', startMs: 2000),
    ]);
    expect(
      [for (var i = 0; i < 3; i++) editor.canTimeWords(i)],
      [false, false, true],
    );
    editor.openWords(0);
    expect(editor.wordsOpen, -1);
    // Removing the line's time closes its open words.
    editor
      ..openWords(2)
      ..setStart(2, null);
    expect(editor.wordsOpen, -1);
  });

  test('Tap the words: Space times each word, then the next timed line', () {
    final editor = LyricsEditor(start())
      ..openWords(1)
      ..startTappingWords();
    expect(editor.tapping, isTrue);
    expect(editor.tappingWords, isTrue);
    expect(editor.nextWord, 0);
    editor.tap(3100);
    expect(editor.result[1].startMs, 3100, reason: 'first word = line');
    editor
      ..tap(3600)
      ..tap(4200);
    // A word tapped right after the one before ends that one: tapped in a
    // row, each word lasts until the next starts.
    expect(wordsOf(editor, 1), const [
      WordTime(3100, 3600),
      WordTime(3600, 4200),
      WordTime(4200, 4600),
    ]);
    expect(editor.wordTapped(editor.lines[1].id, 2), isTrue);
    // Line 2 has no word times yet: the taps go on in it (J7b).
    expect(editor.wordsOpen, 2);
    expect(editor.nextWord, 0);
    editor.tap(6200);
    expect(wordsOf(editor, 2)[0], const WordTime(6200, 6500));
    expect(editor.result[2].startMs, 6200);
    editor.tapBack();
    editor.tapBack();
    expect(editor.wordsOpen, 1);
    expect(editor.nextWord, 2);
    for (var i = 0; i < 6; i++) {
      editor.tapSkip();
    }
    expect(editor.wordsOpen, 3);
    expect(editor.nextWord, 1);
    editor.tap(8600);
    expect(editor.nextWord, 2, reason: 'past the last word: all done');
    expect(editor.wordsDone, isTrue);
    editor.tap(9500);
    expect(wordsOf(editor, 3)[1], const WordTime(8600, 9000));
    editor.stopTapping();
    expect(editor.tappingWords, isFalse);
  });

  test('a tap past later words pushes them after it, in order', () {
    final editor = LyricsEditor(start())
      ..openWords(1)
      ..startTappingWords()
      ..tap(3700);
    final words = wordsOf(editor, 1);
    expect(words[0]!.startMs, 3700);
    expect(words[1]!.startMs, 3700 + wordGapMs, reason: 'pushed');
    expect(words[1]!.endMs, greaterThan(words[1]!.startMs));
    expect(words[2], const WordTime(4000, 4600), reason: 'still after');
  });

  test('a tap on a word picks where tapping goes on', () {
    final editor = LyricsEditor(start())
      ..openWords(0)
      ..startTappingWords()
      ..tapWordFrom(2);
    expect(editor.nextWord, 2);
    editor.tap(2300);
    expect(wordsOf(editor, 0)[2]!.startMs, 2300);
  });

  test('Tap to time on lines still times lines', () {
    final editor = LyricsEditor(start())
      ..openWords(1)
      ..startTapping(0);
    expect(editor.tappingWords, isFalse);
    editor.tap(1200);
    expect(editor.result[0].startMs, 1200);
    expect(wordsOf(editor, 0)[0], const WordTime(1200, 1600));
  });

  group('review fixes', () {
    test(
      'opening another line while tapping words starts at its picked word',
      () {
        final editor = LyricsEditor(start())
          ..openWords(1)
          ..startTappingWords()
          ..tapSkip()
          ..tapSkip();
        expect(editor.nextWord, 2);
        editor.openWords(3);
        expect(editor.nextWord, 0, reason: 'not word 2 of the old line');
        expect(editor.wordsDone, isFalse);
        editor.tap(8100);
        expect(wordsOf(editor, 3)[0]!.startMs, 8100);
      },
    );

    test('tapping words stops when the open line loses its words', () {
      final editor = LyricsEditor(start())
        ..openWords(3)
        ..startTappingWords()
        ..delete(3);
      expect(editor.tapping, isFalse, reason: 'row deleted');
      expect(editor.tappingWords, isFalse);
      editor.undo();
      expect(editor.wordsOpen, -1, reason: 'an undo does not reopen it');

      editor
        ..openWords(0)
        ..startTappingWords();
      for (var i = 0; i < 3; i++) {
        editor.clearWordTime(0, i);
      }
      // J7b: a line without word times can still be timed.
      expect(editor.tapping, isTrue, reason: 'no word time left, still open');
      editor.setStart(0, null);
      expect(editor.tapping, isFalse, reason: "the line's time removed");
    });

    test('only a tap right after the word before ends that word', () {
      final editor = LyricsEditor(start())
        ..openWords(1, picked: 1)
        ..startTappingWords()
        ..tap(3600)
        ..stopTapping()
        ..openWords(1, picked: 2)
        ..startTappingWords()
        ..tap(4100);
      expect(
        wordsOf(editor, 1)[1],
        const WordTime(3600, 3900),
        reason: 'tapped in another run: its end stays',
      );
    });

    test('a word never starts before 0', () {
      final editor = LyricsEditor(const [
        LyricLine(
          'a b',
          startMs: 0,
          words: [WordTime(0, 10), WordTime(10, 400)],
        ),
      ])..nudgeWord(0, 0, -100);
      expect(wordsOf(editor, 0)[0]!.startMs, 0);
      editor.setWordStart(0, 0, 5000);
      expect(wordsOf(editor, 0)[0]!.startMs, greaterThanOrEqualTo(0));
      expect(editor.result[0].startMs, greaterThanOrEqualTo(0));
    });

    test('later never moves a word earlier', () {
      final editor = LyricsEditor(const [
        LyricLine(
          'a b c',
          startMs: 1000,
          words: [
            WordTime(1000, 1040),
            WordTime(1050, 1060),
            WordTime(1060, 1400),
          ],
        ),
      ])..nudgeWord(0, 1, 100);
      expect(wordsOf(editor, 0)[1]!.startMs, 1050, reason: 'no room: stays');
      expect(editor.canUndo, isFalse, reason: 'nothing changed');
    });
  });
}
