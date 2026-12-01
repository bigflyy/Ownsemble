/// The lyrics editor's working copy (plan 10 I2g, mockup board 1 picked
/// 2026-11-25): one row per line with its start time and text, every
/// change undoable, Tap to time on the same rows, and editing as one text
/// with the times kept where the lines stay the same.
///
/// Pure logic: the editor place (lib/ui/lyrics_edit_page.dart) draws it and
/// passes in the player's position; nothing here plays or stores.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'lyrics.dart';

/// One row of the editor. [id] stays with the row through edits, so the
/// page keeps each row's text field.
@immutable
class EditLine {
  const EditLine(this.id, this.text, this.startMs, [this.words]);

  final int id;
  final String text;

  /// When the line starts, milliseconds; null when it has no time yet.
  final int? startMs;

  /// The word times the line came with (plan 10 J5): kept while its words
  /// stay as they were, moved with its start; gone once its text changes
  /// or its time is cleared.
  final List<WordTime?>? words;

  bool get isBreak => text.trim().isEmpty;

  /// The word times as they light: one per word of [text], null for a
  /// word without a time; null when the line has none (or they do not
  /// count the same words).
  List<WordTime?>? get timedWords =>
      LyricLine(text, startMs: startMs, words: words).words;

  EditLine withText(String value) =>
      EditLine(id, value, startMs, value == text ? words : null);

  /// This line with [value] as its word times, its start kept.
  EditLine withWords(List<WordTime?>? value) =>
      EditLine(id, text, startMs, value);

  EditLine withStart(int? value) => EditLine(
    id,
    text,
    value,
    LyricLine(text, startMs: startMs, words: words).movedTo(value).words,
  );
}

/// What one row's time says about it, for the row's note.
enum EditTimeNote {
  fine,

  /// No time: lit with the line above.
  none,

  /// Earlier than a line above: passed over, never lit.
  early,
}

/// One press of - or + moves a line's start this much.
const editNudgeMs = 100;

/// R in Tap to time plays from this far back.
const tapReplayMs = 3000;

/// Moved by hand, a word stays at least this far after the word before it
/// and before the word after it, so the words keep their order (J7).
const wordGapMs = 20;

/// A word given a time when it had none, with no timed word after it,
/// lasts this long.
const wordDefaultMs = 300;

/// Lines from "Edit as text" and how many kept a time.
typedef TextLines = ({
  List<LyricLine> lines,
  int kept,
  int corrected,
  int added,
});

class LyricsEditor extends ChangeNotifier {
  LyricsEditor(List<LyricLine> start)
    : _lines = [
        for (final line in start)
          EditLine(_nextId++, line.text, line.startMs, line.words),
      ] {
    _saved = _lines;
  }

  static int _nextId = 1;

  List<EditLine> _lines;
  late List<EditLine> _saved;
  final _undo = <List<EditLine>>[];
  final _redo = <List<EditLine>>[];

  /// The row whose text is being typed into, so a run of keystrokes is one
  /// undo step.
  int? _typingId;

  List<EditLine> get lines => List.unmodifiable(_lines);

  /// Whether anything differs from the lines the editor opened with.
  bool get changed => !_same(_lines, _saved);

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// The edit as lines to keep (LyricsController.saveEdit).
  List<LyricLine> get result => [
    for (final line in _lines)
      LyricLine(line.text, startMs: line.startMs, words: line.words),
  ];

  static bool _same(List<EditLine> a, List<EditLine> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].text != b[i].text || a[i].startMs != b[i].startMs) return false;
      if (!listEquals(a[i].timedWords, b[i].timedWords)) return false;
    }
    return true;
  }

  /// Takes [next] as the lines, one undo step (a run of typing in one row
  /// stays one step).
  void _apply(List<EditLine> next, {int? typing}) {
    if (_same(next, _lines) && typing == null) return;
    if (typing == null || typing != _typingId) _undo.add(_lines);
    _typingId = typing;
    _redo.clear();
    _lines = next;
    _settleWords();
    notifyListeners();
  }

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(_lines);
    _lines = _undo.removeLast();
    _typingId = null;
    _lastTapped = null;
    _settleWords();
    notifyListeners();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_lines);
    _lines = _redo.removeLast();
    _typingId = null;
    _lastTapped = null;
    _settleWords();
    notifyListeners();
  }

  /// The row of [id], -1 when it is gone.
  int indexOf(int id) => _lines.indexWhere((line) => line.id == id);

  /// The text of row [index] as typed.
  void setText(int index, String text) {
    if (index < 0 || index >= _lines.length) return;
    final line = _lines[index];
    if (line.text == text) return;
    _apply([..._lines]..[index] = line.withText(text), typing: line.id);
  }

  /// Splits row [index] at [at] (Enter): the row keeps its time and the
  /// text before; the new row below gets the rest and no time. Returns the
  /// new row's index.
  int split(int index, int at) {
    final line = _lines[index];
    final cut = at.clamp(0, line.text.length);
    final next = [..._lines]
      ..[index] = line.withText(line.text.substring(0, cut).trimRight())
      ..insert(
        index + 1,
        EditLine(_nextId++, line.text.substring(cut).trimLeft(), null),
      );
    _apply(next);
    return index + 1;
  }

  /// Joins row [index] to the row above (Backspace at its start): the row
  /// above keeps its time. Returns where the join is in the row above's
  /// text, or -1 when there is no row above.
  int joinUp(int index) {
    if (index <= 0 || index >= _lines.length) return -1;
    final above = _lines[index - 1];
    final line = _lines[index];
    final gap = above.text.isEmpty || line.text.isEmpty ? '' : ' ';
    final next = [..._lines]
      ..[index - 1] = above.withText('${above.text}$gap${line.text}')
      ..removeAt(index);
    _apply(next);
    return above.text.length + gap.length;
  }

  /// A new empty row above [index] (at the end for [index] == length),
  /// one undo step. Without [startMs] it is a gap between verses; with one
  /// it is a music break (the words go dark there). Returns its index.
  int insertAt(int index, {int? startMs}) {
    final at = index.clamp(0, _lines.length);
    final start = startMs == null ? null : math.max(0, startMs);
    _apply([..._lines]..insert(at, EditLine(_nextId++, '', start)));
    return at;
  }

  void delete(int index) {
    if (index < 0 || index >= _lines.length) return;
    _apply([..._lines]..removeAt(index));
  }

  /// Sets row [index]'s start ("now", a tap); null takes the time away.
  void setStart(int index, int? ms) {
    if (index < 0 || index >= _lines.length) return;
    final start = ms == null ? null : math.max(0, ms);
    if (_lines[index].startMs == start) return;
    _apply([..._lines]..[index] = _lines[index].withStart(start));
  }

  /// Moves row [index]'s start by [deltaMs]; a row without a time stays.
  void nudge(int index, int deltaMs) {
    final start = _lines[index].startMs;
    if (start != null) setStart(index, start + deltaMs);
  }

  /// What row [index]'s time says: none, earlier than a line above, fine.
  /// Breaks without a time are verse breaks, fine as they are.
  EditTimeNote noteOf(int index) {
    final line = _lines[index];
    final start = line.startMs;
    if (start == null) {
      return line.isBreak || !anyStart ? EditTimeNote.fine : EditTimeNote.none;
    }
    for (var i = index - 1; i >= 0; i--) {
      final above = _lines[i].startMs;
      if (above != null && above > start) return EditTimeNote.early;
    }
    return EditTimeNote.fine;
  }

  /// Whether any row has a time: without one the words are plain, and no
  /// row is missing a time (nor can an empty row be a music break).
  bool get anyStart => _lines.any((line) => line.startMs != null);

  // Tap to time.

  bool _tapping = false;
  int _nextTap = 0;
  final _tapped = <int>{};

  bool get tapping => _tapping;

  /// The row the next tap times; == lines.length after the last.
  int get nextTap => _nextTap;

  /// Whether row [id] got its time from a tap in this session.
  bool tapped(int id) => _tapped.contains(id);

  /// Starts Tap to time from where the song is ([positionMs]): the next
  /// row is the first one after the rows already sung, or the first row
  /// without a time when that comes earlier.
  void startTapping(int positionMs) {
    _tapping = true;
    _tappingWords = false;
    _typingId = null;
    var next = _lines.indexWhere(
      (line) => line.startMs == null || line.startMs! > positionMs,
    );
    if (next < 0) next = _lines.length;
    _nextTap = next;
    notifyListeners();
  }

  void stopTapping() {
    if (!_tapping) return;
    _tapping = false;
    _tappingWords = false;
    _lastTapped = null;
    notifyListeners();
  }

  /// The row [nextTap] starts at [positionMs] (Space); the next row is up.
  /// In Tap the words, the word [nextWord] of the open row starts then.
  void tap(int positionMs) {
    if (_tappingWords) {
      _tapWord(positionMs);
      return;
    }
    if (!_tapping || _nextTap >= _lines.length) return;
    final line = _lines[_nextTap];
    _tapped.add(line.id);
    _nextTap++;
    if (line.startMs == positionMs) {
      notifyListeners();
      return;
    }
    _apply([..._lines]..[_nextTap - 1] = line.withStart(positionMs));
  }

  /// Back a row (Left): that row is up again; its time stays until tapped.
  /// In Tap the words, back a word (into the timed row above).
  void tapBack() {
    if (_tappingWords) {
      _wordBack();
      return;
    }
    if (!_tapping || _nextTap == 0) return;
    _nextTap--;
    notifyListeners();
  }

  /// Skips the row up (Down): it keeps its time. In Tap the words, skips
  /// a word.
  void tapSkip() {
    if (_tappingWords) {
      _wordSkip();
      return;
    }
    if (!_tapping || _nextTap >= _lines.length) return;
    _nextTap++;
    notifyListeners();
  }

  /// Makes row [index] the next to tap (a click on it while tapping).
  void tapFrom(int index) {
    if (!_tapping) return;
    _nextTap = index.clamp(0, _lines.length);
    notifyListeners();
  }

  // A line's words (plan 10 J7, user 2026-11-30): every time feature of a
  // line, on one word of the row opened.

  int? _wordsId;
  int _pickedWord = 0;
  bool _tappingWords = false;
  int _nextWord = 0;
  final _wordsTapped = <(int, int)>{};

  /// The word (row id, word) the last tap of this run timed: a tap on the
  /// word after it ends it (tapped in a row, each word lasts until the next).
  (int, int)? _lastTapped;

  /// After a change: an open row that can no longer be timed (deleted, its
  /// time removed, its text gone) closes, and Tap the words with it, so
  /// Space and the text fields are not left held by a strip that is gone.
  /// An open row whose words changed (a changed text) keeps the picked and
  /// next word inside its words.
  void _settleWords() {
    if (_wordsId == null) return;
    final open = wordsOpen;
    if (open >= 0) {
      final count = wordTimesOf(open)!.length;
      _pickedWord = math.min(_pickedWord, count - 1);
      _nextWord = math.min(_nextWord, count);
      return;
    }
    _wordsId = null;
    if (_tappingWords) {
      _tapping = false;
      _tappingWords = false;
      _lastTapped = null;
    }
  }

  /// Whether row [index]'s words can be timed: a row with a start and
  /// words, whether or not they have times yet (J7b, user 2026-12-01: "i
  /// need word times for setting word times why?"). A row without a start
  /// gets one first.
  bool canTimeWords(int index) =>
      index >= 0 &&
      index < _lines.length &&
      _lines[index].startMs != null &&
      lineWords(_lines[index].text).isNotEmpty;

  /// Row [index]'s word times, one per word, null for a word without a time
  /// (every word, for a row that has none yet); null for a row whose words
  /// cannot be timed ([canTimeWords]).
  List<WordTime?>? wordTimesOf(int index) {
    if (!canTimeWords(index)) return null;
    final line = _lines[index];
    return line.timedWords ??
        List<WordTime?>.filled(lineWords(line.text).length, null);
  }

  /// The row whose words are open, -1 for none (also once its words are
  /// gone: a changed text, every time removed).
  int get wordsOpen {
    final id = _wordsId;
    if (id == null) return -1;
    final index = indexOf(id);
    return canTimeWords(index) ? index : -1;
  }

  /// The word picked in the open row: the one the buttons move.
  int get pickedWord => _pickedWord;

  /// Opens row [index]'s words with word [picked] picked; another open row
  /// closes. Rows that cannot be timed ([canTimeWords]) do not open.
  void openWords(int index, {int picked = 0}) {
    if (!canTimeWords(index)) return;
    _wordsId = _lines[index].id;
    _pickedWord = picked.clamp(0, wordTimesOf(index)!.length - 1);
    // Tapping goes on from the picked word of the row opened.
    if (_tappingWords) {
      _nextWord = _pickedWord;
      _lastTapped = null;
    }
    notifyListeners();
  }

  /// Closes the open row's words (and Tap the words with them).
  void closeWords() {
    if (_wordsId == null) return;
    if (_tappingWords) {
      _tapping = false;
      _tappingWords = false;
    }
    _wordsId = null;
    notifyListeners();
  }

  void pickWord(int word) {
    final open = wordsOpen;
    if (open < 0) return;
    _pickedWord = word.clamp(0, wordTimesOf(open)!.length - 1);
    notifyListeners();
  }

  /// Word [word] of row [index] starts at [ms]: only that word moves (user:
  /// "Only that word moves"), kept after the word before it and before the
  /// word after it; the word before ends where it starts when they would
  /// overlap; its own end stays unless the start passes it. The first
  /// timed word's start is the line's start. With [push] (Tap the words)
  /// later words it passes move after it instead, as they are about to be
  /// tapped. With [joinBefore] (the word before was just tapped) the word
  /// before lasts until this one starts.
  void setWordStart(
    int index,
    int word,
    int ms, {
    bool push = false,
    bool joinBefore = false,
  }) {
    if (!canTimeWords(index)) return;
    final line = _lines[index];
    final words = [...wordTimesOf(index)!];
    if (word < 0 || word >= words.length) return;
    final old = words[word];
    int? timedBefore() {
      for (var i = word - 1; i >= 0; i--) {
        if (words[i] != null) return i;
      }
      return null;
    }

    int? timedAfter() {
      for (var i = word + 1; i < words.length; i++) {
        if (words[i] != null) return i;
      }
      return null;
    }

    final prev = timedBefore();
    final lower = prev == null ? 0 : words[prev]!.startMs + wordGapMs;
    int start = math.max(lower, ms);
    if (push) {
      var floor = start;
      for (var i = word + 1; i < words.length; i++) {
        final later = words[i];
        if (later == null) continue;
        if (later.startMs >= floor + wordGapMs) break;
        final moved = floor + wordGapMs;
        words[i] = WordTime(moved, math.max(later.endMs, moved + wordGapMs));
        floor = moved;
      }
    } else {
      // No room between its neighbours (or before the next one at 0).
      final room = _roomOf(words, word);
      if (room == null) return;
      start = start.clamp(room.lower, room.upper);
    }
    final next = timedAfter();
    final nextStart = next == null ? null : words[next]!.startMs;
    int end = old == null
        ? nextStart ?? start + wordDefaultMs
        : old.endMs > start
        ? old.endMs
        : start + math.max(old.endMs - old.startMs, wordGapMs);
    if (nextStart != null && end > nextStart) end = nextStart;
    if (end <= start) end = start + wordGapMs;
    words[word] = WordTime(start, end);
    if (prev != null && (joinBefore || words[prev]!.endMs > start)) {
      words[prev] = WordTime(words[prev]!.startMs, start);
    }
    final first = words.indexWhere((time) => time != null);
    final startMs = first == word ? start : line.startMs;
    _apply([..._lines]..[index] = EditLine(line.id, line.text, startMs, words));
  }

  /// Moves word [word] of row [index] by [deltaMs]; a word without a time
  /// stays.
  void nudgeWord(int index, int word, int deltaMs) {
    if (!canTimeWords(index)) return;
    final words = wordTimesOf(index)!;
    if (word < 0 || word >= words.length) return;
    final time = words[word];
    if (time == null) return;
    // Kept between its neighbours; with no room the way it was sent it
    // stays (later never makes it earlier, nor earlier later).
    final room = _roomOf(words, word);
    if (room == null) return;
    final start = (time.startMs + deltaMs).clamp(room.lower, room.upper);
    if (deltaMs > 0 ? start <= time.startMs : start >= time.startMs) return;
    setWordStart(index, word, start);
  }

  /// Where word [word] may start when moved by hand: at least [wordGapMs]
  /// after the timed word before it (or at 0) and before the timed word
  /// after it; null when there is no room.
  static ({int lower, int upper})? _roomOf(List<WordTime?> words, int word) {
    var lower = 0;
    for (var i = word - 1; i >= 0; i--) {
      if (words[i] case final time?) {
        lower = time.startMs + wordGapMs;
        break;
      }
    }
    var upper = 1 << 31;
    for (var i = word + 1; i < words.length; i++) {
      if (words[i] case final time?) {
        upper = time.startMs - wordGapMs;
        break;
      }
    }
    return upper < lower ? null : (lower: lower, upper: upper);
  }

  /// Takes word [word]'s time away: it lights with the word before it; with
  /// no word time left the whole line lights at once.
  void clearWordTime(int index, int word) {
    if (!canTimeWords(index)) return;
    final words = [...wordTimesOf(index)!];
    if (word < 0 || word >= words.length || words[word] == null) return;
    words[word] = null;
    final kept = words.any((time) => time != null) ? words : null;
    _apply([..._lines]..[index] = _lines[index].withWords(kept));
  }

  // Tap the words.

  /// Whether Space times words (true) or lines; [tapping] is on for both.
  bool get tappingWords => _tappingWords;

  /// The word of the open row the next tap times; its word count once the
  /// last word of the last row that can be timed is tapped.
  int get nextWord => _nextWord;

  /// Whether Tap the words is past the last word of the last row.
  bool get wordsDone {
    final open = wordsOpen;
    return open < 0 || _nextWord >= wordTimesOf(open)!.length;
  }

  /// Whether word [word] of row [id] got its time from a tap.
  bool wordTapped(int id, int word) => _wordsTapped.contains((id, word));

  /// Starts Tap the words in the open row, from the picked word.
  void startTappingWords() {
    if (wordsOpen < 0) return;
    _tapping = true;
    _tappingWords = true;
    _typingId = null;
    _nextWord = _pickedWord;
    _lastTapped = null;
    notifyListeners();
  }

  /// Makes word [word] of the open row the next to tap (a click on it).
  void tapWordFrom(int word) {
    final open = wordsOpen;
    if (!_tappingWords || open < 0) return;
    final count = wordTimesOf(open)!.length;
    _nextWord = word.clamp(0, count);
    _pickedWord = math.min(_nextWord, count - 1);
    notifyListeners();
  }

  /// The first row after [index] whose words can be timed, -1 for none.
  int _timedRowAfter(int index) {
    for (var i = index + 1; i < _lines.length; i++) {
      if (canTimeWords(i)) return i;
    }
    return -1;
  }

  /// The last row before [index] whose words can be timed, -1 for none.
  int _timedRowBefore(int index) {
    for (var i = index - 1; i >= 0; i--) {
      if (canTimeWords(i)) return i;
    }
    return -1;
  }

  /// The next word up: after the open row's last word, the first word of
  /// the next row whose words can be timed (it opens); with none, past the end.
  void _wordForward() {
    final open = wordsOpen;
    final count = wordTimesOf(open)!.length;
    if (_nextWord < count - 1) {
      _nextWord++;
    } else {
      final next = _timedRowAfter(open);
      if (next < 0) {
        _nextWord = count;
      } else {
        _wordsId = _lines[next].id;
        _nextWord = 0;
      }
    }
    final now = wordsOpen;
    _pickedWord = math.min(_nextWord, wordTimesOf(now)!.length - 1);
  }

  void _tapWord(int positionMs) {
    final open = wordsOpen;
    if (open < 0 || wordsDone) return;
    final word = _nextWord;
    final id = _lines[open].id;
    final afterTapped = word > 0 && _lastTapped == (id, word - 1);
    _wordsTapped.add((id, word));
    _lastTapped = (id, word);
    _wordForward();
    if (wordTimesOf(open)![word]?.startMs == positionMs && !afterTapped) {
      notifyListeners();
      return;
    }
    setWordStart(open, word, positionMs, push: true, joinBefore: afterTapped);
    // setWordStart notifies only on a change.
    notifyListeners();
  }

  void _wordBack() {
    final open = wordsOpen;
    if (open < 0) return;
    if (_nextWord > 0) {
      _nextWord--;
    } else {
      final before = _timedRowBefore(open);
      if (before < 0) return;
      _wordsId = _lines[before].id;
      _nextWord = wordTimesOf(before)!.length - 1;
    }
    _pickedWord = _nextWord;
    notifyListeners();
  }

  void _wordSkip() {
    if (wordsOpen < 0 || wordsDone) return;
    _lastTapped = null;
    _wordForward();
    notifyListeners();
  }

  // Edit as text.

  /// The rows as one text: one line per row, a break an empty row.
  String get text => _lines.map((line) => line.text).join('\n');

  /// Takes [text] as the rows, one undo step; times kept as
  /// [linesFromText] keeps them. Returns its counts.
  TextLines applyText(String text) {
    final made = linesFromText(result, text);
    _apply([
      for (final line in made.lines)
        EditLine(_nextId++, line.text, line.startMs, line.words),
    ]);
    return made;
  }
}

/// [text] as lines with the times of [old] kept: a line left as it was
/// keeps its time and word times; inside a run of changed lines, lines are paired in order
/// and a corrected one (at least half its letters the same) keeps the old
/// time; other new lines have none. Trailing spaces and \r are dropped.
TextLines linesFromText(List<LyricLine> old, String text) {
  final typed = [
    for (final line in text.replaceAll('\r', '').split('\n')) line.trimRight(),
  ];
  // A text that ends with a newline has no empty row after it.
  while (typed.length > 1 && typed.last.isEmpty) {
    typed.removeLast();
  }
  if (typed.length == 1 && typed.single.isEmpty) typed.clear();
  final before = [for (final line in old) line.text.trimRight()];
  // Longest common run of equal lines (n and m are about 100).
  final n = before.length, m = typed.length;
  final common = List.generate(n + 1, (_) => List.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      common[i][j] = before[i] == typed[j]
          ? common[i + 1][j + 1] + 1
          : math.max(common[i + 1][j], common[i][j + 1]);
    }
  }
  final lines = <LyricLine>[];
  var kept = 0, corrected = 0, added = 0;
  var i = 0, j = 0;
  final oldRun = <int>[];
  final newRun = <int>[];
  void flush() {
    for (var k = 0; k < newRun.length; k++) {
      final line = typed[newRun[k]];
      final start = k < oldRun.length ? old[oldRun[k]].startMs : null;
      final close =
          k < oldRun.length && similarLetters(before[oldRun[k]], line) >= 0.5;
      if (close && start != null) {
        corrected++;
        lines.add(LyricLine(line, startMs: start));
      } else {
        if (line.isNotEmpty) added++;
        lines.add(LyricLine(line));
      }
    }
    oldRun.clear();
    newRun.clear();
  }

  while (i < n || j < m) {
    if (i < n && j < m && before[i] == typed[j]) {
      flush();
      if (old[i].startMs != null && typed[j].isNotEmpty) kept++;
      lines.add(
        LyricLine(typed[j], startMs: old[i].startMs, words: old[i].words),
      );
      i++;
      j++;
    } else if (j < m && (i >= n || common[i][j + 1] >= common[i + 1][j])) {
      newRun.add(j++);
    } else {
      oldRun.add(i++);
    }
  }
  flush();
  return (lines: lines, kept: kept, corrected: corrected, added: added);
}

/// How alike two lines are by their letters, 0..1: the letters they share
/// (case and spaces left out) over the longer line's letters.
double similarLetters(String a, String b) {
  List<int> letters(String text) => [
    for (final rune in text.toLowerCase().runes)
      if (String.fromCharCode(rune).trim().isNotEmpty) rune,
  ];
  final left = letters(a), right = letters(b);
  if (left.isEmpty && right.isEmpty) return 1;
  final counts = <int, int>{};
  for (final rune in left) {
    counts[rune] = (counts[rune] ?? 0) + 1;
  }
  var shared = 0;
  for (final rune in right) {
    final count = counts[rune] ?? 0;
    if (count > 0) {
      shared++;
      counts[rune] = count - 1;
    }
  }
  return shared / math.max(left.length, right.length);
}

/// A start time as the editor shows it: m:ss.d ("--:--" for none).
String editTimeText(int? ms) {
  if (ms == null) return '--:--';
  final tenths = (ms / 100).round();
  final minutes = tenths ~/ 600;
  final seconds = (tenths % 600) ~/ 10;
  return '$minutes:${seconds.toString().padLeft(2, '0')}.${tenths % 10}';
}
