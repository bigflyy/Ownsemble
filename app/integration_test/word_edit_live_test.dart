// Real check of plan 10 J7: fixing word times by hand in the lyrics
// editor, in the real app with the test account's library (a copy of it),
// a song with word times playing (muted, off-screen). TEST ACCOUNT ONLY,
// nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 \
//   flutter test integration_test/word_edit_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json \
//       --dart-define=OWNSEMBLE_KARAOKE=<a song whose lyrics have word times>
//
// Steps: the song plays and its lyrics show; Edit; the first line with
// three or more timed words, 5 s or more into the song, opens its words
// from its menu; word 1 picked, +0.1 s three times (only it moves); Tap
// the words from word 0 while the song plays from 2 s before the line,
// Space at each word's old start (each time is the player's position at
// the key); Save; the shown lyrics and the stored edit carry the new
// times, and the Lyrics page lights the tapped word at its new time.
// J7b (user 2026-12-01): a later line has every word time removed in the
// strip (it stays open, every word "--"), then Tap the words gives its
// words times again; they are saved too.
// Results go to <copy>/word-edit-live.json (times and counts only).

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_edit.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/lyrics_edit_page.dart';
import 'package:ownsemble/ui/lyrics_page.dart' show lyricsWordLeadMs;
import 'package:path/path.dart' as p;

import 'karaoke_live_tools.dart';
import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const songKey = String.fromEnvironment('OWNSEMBLE_KARAOKE');

// ignore: avoid_print
void say(String line) => print(line);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 60),
    String what = 'condition',
    String Function()? detail,
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > timeout) {
        fail('timed out waiting for $what ${detail?.call() ?? ''}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  testWidgets('word times fixed by hand while the song plays', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(songKey, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_KARAOKE');
    expect(
      session.toLowerCase().contains('session-2'),
      isFalse,
      reason: 'test account',
    );
    expect(
      p.basename(p.dirname(p.normalize(dataDir))),
      'v2-test',
      reason: 'a data folder directly inside .local/v2-test',
    );
    final copy = Directory('$dataDir-wordedit');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in [
      'library.db',
      'library.db-wal',
      'library.db-shm',
      'playlists.json',
    ]) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final covers = Directory(p.join(dataDir, 'covers'));
    if (covers.existsSync()) copyFolder(covers, p.join(copy.path, 'covers'));
    final cache = Directory(p.join(dataDir, 'cache'));
    for (final file in cache.listSync(recursive: true).whereType<File>()) {
      linkFile(
        file.path,
        p.join(copy.path, 'cache', p.relative(file.path, from: cache.path)),
      );
    }

    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      session,
      '--muted',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final playback = screen.playback;
    final lyrics = screen.lyrics!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    final window = OwnWindow.find();
    window.resize((1600 * window.scale).round(), (1000 * window.scale).round());
    await tester.pump(const Duration(seconds: 1));
    final results = <String, Object?>{};

    // 1. The song plays (sound decoded) and its lyrics show.
    final song = library.all.firstWhere(
      (t) =>
          t.source == TrackSource.vk && t.inLibrary && t.sourceKey == songKey,
      orElse: () => fail('the song is not in the library'),
    );
    final timings = <PlayTiming>[];
    final listening = player.timings.listen(timings.add);
    await playback.playFrom([song], 0);
    await waitUntil(tester, () => timings.isNotEmpty, what: 'the sound');
    await listening.cancel();
    expect(timings.first.ok, isTrue, reason: 'sound decoded (see perf.log)');
    results['toSoundMs'] = timings.first.toSoundMs;
    await tester.tap(find.byKey(const ValueKey('lyrics')).first);
    await tester.pump();
    await waitUntil(
      tester,
      () =>
          lyrics.state is LyricsShown &&
          !(lyrics.state as LyricsShown).refreshing,
      timeout: const Duration(seconds: 40),
      what: 'the lyrics',
    );
    final shownBefore = (lyrics.state as LyricsShown).lyrics;
    expect(
      lyrics.timedOf(shownBefore).hasWordTimes,
      isTrue,
      reason: 'the song must have word times',
    );
    results['source'] = shownBefore.source;
    say('1: ${song.durationSec} s song, lyrics from ${shownBefore.source}');

    // 2. Edit; the first line with 3+ timed words 5 s in opens its words.
    await tester.tap(find.byKey(const ValueKey('lyrics-edit')));
    await waitUntil(
      tester,
      () => find.byType(LyricsEditPage).evaluate().isNotEmpty,
      what: 'the editor',
    );
    await tester.pump(const Duration(milliseconds: 600));
    final editor = tester
        .widget<LyricsEditPage>(find.byType(LyricsEditPage))
        .session
        .editor;
    final row = [for (var i = 0; i < editor.lines.length; i++) i].firstWhere(
      (i) =>
          editor.canTimeWords(i) &&
          editor.lines[i].startMs! >= 5000 &&
          editor.lines[i].timedWords!.take(3).every((w) => w != null),
      orElse: () => fail('no line with three timed words'),
    );
    final before = editor.lines[row].timedWords!;
    results['row'] = row;
    results['words'] = before.length;
    final menu = find.byKey(ValueKey('lyrics-edit-menu-$row'));
    await tester.ensureVisible(menu);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(menu);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-words')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(editor.wordsOpen, row);
    expect(find.byKey(ValueKey('lyrics-edit-words-$row')), findsOneWidget);
    say('2: row $row opened, ${before.length} words');

    // 3. Word 1 picked (a click also plays from it), +0.1 s three times.
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.pickedWord, 1);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-later')));
      await tester.pump(const Duration(milliseconds: 150));
    }
    final nudged = editor.lines[row].timedWords!;
    final next = before.length > 2 ? before[2] : null;
    final expected1 = next == null
        ? before[1]!.startMs + 300
        : (before[1]!.startMs + 300).clamp(0, next.startMs - 20);
    expect(nudged[1]!.startMs, expected1);
    expect(nudged[0]!.startMs, before[0]!.startMs, reason: 'word 0 stays');
    for (var i = 2; i < before.length; i++) {
      expect(nudged[i], before[i], reason: 'word $i stays');
    }
    results['nudge'] = {'from': before[1]!.startMs, 'to': nudged[1]!.startMs};
    say('3: word 1 ${before[1]!.startMs} -> ${nudged[1]!.startMs} ms');

    // 4. Tap the words from word 0, the song playing from 2 s before.
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-0')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-tap')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.tappingWords, isTrue);
    expect(editor.nextWord, 0);
    // Paused, moved to 2 s before the line, then played from there.
    if (player.playing.value) await playback.playOrPause();
    final from = before[0]!.startMs - 2000;
    await playback.seek(Duration(milliseconds: from));
    await waitUntil(
      tester,
      () => (player.position.inMilliseconds - from).abs() < 300,
      what: 'the seek to $from ms',
      detail: () => '(position ${player.position.inMilliseconds} ms)',
    );
    await playback.playOrPause();
    results['tapFromMs'] = player.position.inMilliseconds;
    final taps = <List<int>>[];
    final tapCount = before.length < 3 ? before.length : 3;
    for (var w = 0; w < tapCount; w++) {
      // Space at the word's old start + 150 ms (word 1 at its nudged one).
      final at = (w == 1 ? nudged[1]!.startMs : before[w]!.startMs) + 150;
      await waitUntil(
        tester,
        () => player.position.inMilliseconds >= at,
        timeout: const Duration(seconds: 20),
        what: 'word $w at $at ms',
        detail: () =>
            '(position ${player.position.inMilliseconds} ms, playing '
            '${player.playing.value}, song ${player.current?.sourceKey})',
      );
      final pressedAt = player.position.inMilliseconds;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      final got = editor.lines[row].timedWords![w]!.startMs;
      taps.add([pressedAt, got]);
      expect(
        (got - pressedAt).abs(),
        lessThanOrEqualTo(100),
        reason: 'word $w took the position at the key',
      );
    }
    expect(player.playing.value, isTrue, reason: 'Space did not pause');
    expect(editor.lines[row].startMs, taps.first[1], reason: 'first = line');
    results['taps'] = taps;
    say('4: taps [pressed, set] $taps');

    // 4b. J7b: a later line without word times gets them by tapping.
    if (player.playing.value) await playback.playOrPause();
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-tap')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.tapping, isFalse);
    final row2 = [for (var i = row + 1; i < editor.lines.length; i++) i]
        .firstWhere(
          (i) =>
              editor.canTimeWords(i) &&
              editor.lines[i].startMs! >= taps.last[1] + 3000 &&
              (editor.lines[i].timedWords?.take(2).every((w) => w != null) ??
                  false),
          orElse: () => fail('no later line with two timed words'),
        );
    final before2 = editor.lines[row2].timedWords!;
    final menu2 = find.byKey(ValueKey('lyrics-edit-menu-$row2'));
    await tester.ensureVisible(menu2);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(menu2);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-words')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(editor.wordsOpen, row2);
    // Setup: every word time of the line removed (the strip's Remove its
    // time was checked in J7; clicks on chips under its tooltip miss).
    for (var w = 0; w < before2.length; w++) {
      editor.clearWordTime(row2, w);
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.lines[row2].timedWords, isNull, reason: 'every time gone');
    expect(editor.wordsOpen, row2, reason: 'J7b: still open');
    expect(
      find.descendant(
        of: find.byKey(ValueKey('lyrics-edit-words-$row2')),
        matching: find.text('--'),
      ),
      findsNWidgets(before2.length),
    );
    if (player.playing.value) await playback.playOrPause();
    editor.pickWord(0);
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.pickedWord, 0);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-tap')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(editor.tappingWords, isTrue);
    expect(editor.nextWord, 0);
    final from2 = before2[0]!.startMs - 2000;
    await playback.seek(Duration(milliseconds: from2));
    await waitUntil(
      tester,
      () => (player.position.inMilliseconds - from2).abs() < 300,
      what: 'the seek to $from2 ms',
      detail: () => '(position ${player.position.inMilliseconds} ms)',
    );
    await playback.playOrPause();
    final taps2 = <List<int>>[];
    for (var w = 0; w < 2; w++) {
      final at = before2[w]!.startMs + 150;
      await waitUntil(
        tester,
        () => player.position.inMilliseconds >= at,
        timeout: const Duration(seconds: 20),
        what: 'row $row2 word $w at $at ms',
        detail: () => '(position ${player.position.inMilliseconds} ms)',
      );
      final pressedAt = player.position.inMilliseconds;
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      final got = editor.lines[row2].timedWords![w]!.startMs;
      taps2.add([pressedAt, got]);
      expect(
        (got - pressedAt).abs(),
        lessThanOrEqualTo(100),
        reason: 'row $row2 word $w took the position at the key',
      );
    }
    expect(editor.lines[row2].startMs, taps2.first[1], reason: 'first = line');
    results['untimedRow'] = {
      'row': row2,
      'words': before2.length,
      'taps': taps2,
    };
    say('4b: row $row2 cleared (${before2.length} words), taps $taps2');

    // 5. Save: the stored edit and the shown lyrics carry the new times.
    if (player.playing.value) await playback.playOrPause();
    final saved = editor.lines[row].timedWords!;
    final saved2 = editor.lines[row2].timedWords!;
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-save')));
    await waitUntil(
      tester,
      () => library.view.kind == ViewKind.lyrics,
      what: 'back on the Lyrics page',
    );
    await waitUntil(
      tester,
      () =>
          lyrics.state is LyricsShown &&
          (lyrics.state as LyricsShown).lyrics.source == editedSource,
      what: 'the edit shown',
    );
    final shown = lyrics.timedOf((lyrics.state as LyricsShown).lyrics);
    expect(shown.lines[row].words, saved, reason: 'shown as saved');
    final stored = lyrics.edits!.editOf(song.sourceKey!);
    expect(stored, isNotNull);
    expect(stored!.lines[row].words, saved, reason: 'kept in the library');
    expect(shown.lines[row2].words, saved2, reason: 'J7b row shown');
    expect(stored.lines[row2].words, saved2, reason: 'J7b row kept');
    // The Lyrics page lights the tapped word 1 at its new start.
    final word1 = saved[1]!.startMs;
    expect(shown.wordAt(row, word1 + 10), 1);
    expect(shown.wordAt(row, word1 - 10), 0);
    await playback.seek(Duration(milliseconds: word1 - lyricsWordLeadMs + 40));
    await tester.pump(const Duration(milliseconds: 600));
    results['saved'] = [
      for (final w in saved) w == null ? null : [w.startMs, w.endMs],
    ];
    results['helpersLeft'] = (await helperMemory()).length;
    File(p.join(copy.path, 'word-edit-live.json'))
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(results));
    say('5: saved, shown and stored; word 1 lit from $word1 ms');
    expect(tester.takeException(), isNull);
  });
}
