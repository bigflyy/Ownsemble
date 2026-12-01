// Tests for plan 10 J7 in the real screen: a line's words open from its
// menu in the lyrics editor; a click picks a word, -0.1 s / +0.1 s /
// Starts now / Remove its time change only that word, Save keeps the word
// times; Tap the words takes Space and goes on in the next line with word
// times; lines without word times cannot be opened. Wide and narrow
// windows. The words are made up.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';

/// A source that is never asked here: every answer is stored already.
class StoredOnlySource implements OutsideLyricsSource {
  StoredOnlySource(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

// The first line has no word times.
const lrclibLines = [
  LyricLine('Первая строка', startMs: 1000),
  LyricLine(
    'Second line here',
    startMs: 4000,
    words: [WordTime(4000, 4400), WordTime(4500, 4900), WordTime(5000, 5600)],
  ),
  LyricLine(
    'Третья строка',
    startMs: 8000,
    words: [WordTime(8000, 8600), WordTime(8700, 9400)],
  ),
];

void main() {
  late LibraryStore store;
  late LibraryController library;
  late Track playing;
  late LyricsController lyrics;
  late PlaybackController playback;

  setUp(() {
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      NewTrack(
        sourceKey: '1_1',
        artist: 'Артист',
        title: 'Песня',
        durationSec: 200,
        addedAt: 1,
      ),
    ]);
    library = LibraryController(store.loadAll());
    playing = library.all.single;
    store
      ..saveLyrics('vk', '1_1', null)
      ..saveLyrics(
        'lrclib',
        '1_1',
        const Lyrics(source: 'lrclib', lines: lrclibLines),
        meta: '{"id":"1","exact":true,"diff":0}',
      );
  });
  tearDown(() => store.close());

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pumpEditor(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    lyrics = LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      loadPick: store.lyricsPickOf,
      savePick: store.saveLyricsPick,
      loadOffset: store.lyricsOffsetOf,
      saveOffset: store.saveLyricsOffset,
      edits: store,
      routeOf: lyricsRouteBySource((sourceId) => null),
      sources: [
        StoredOnlySource('lrclib'),
        StoredOnlySource('netease'),
        StoredOnlySource('qq'),
      ],
      now: () => 1000,
    );
    final player = PlayerService(muted: true, dataDir: '.')
      ..restore(playing, const Duration(milliseconds: 4200));
    playback = PlaybackController(player: player);
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryScreen(
          key: ValueKey(size),
          library: library,
          playback: playback,
          lyrics: lyrics,
        ),
      ),
    );
    await tester.pump();
    if (library.view.kind != ViewKind.lyrics) library.toggleLyrics();
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit')));
    await settle(tester);
  }

  Future<void> openWords(WidgetTester tester, int row) async {
    await tester.tap(find.byKey(ValueKey('lyrics-edit-menu-$row')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-words')));
    await settle(tester);
  }

  Finder inWords(int row, String text) => find.descendant(
    of: find.byKey(ValueKey('lyrics-edit-words-$row')),
    matching: find.text(text),
  );

  String picked(WidgetTester tester) => tester
      .widget<Text>(find.byKey(const ValueKey('lyrics-edit-word-picked')))
      .data!;

  testWidgets('J7b: a line without word times opens its words and Starts '
      'now gives one a time', (tester) async {
    await pumpEditor(tester, const Size(1400, 900));
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-menu-0')));
    await settle(tester);
    final item = tester.widget<PopupMenuItem<void>>(
      find.byKey(const ValueKey('lyrics-edit-words')),
    );
    expect(item.enabled, isTrue);
    expect(find.text('Time the words'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-words')));
    await settle(tester);
    expect(inWords(0, '--'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
    // At 4.2 s (the player's position): the picked first word starts now.
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-now')));
    await settle(tester);
    expect(inWords(0, '0:04.2'), findsOneWidget);
    expect(inWords(0, '--'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-save')));
    await settle(tester);
    expect(store.editOf('1_1')!.lines[0].words, const [
      WordTime(4200, 4500),
      null,
    ]);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a word picked, moved and cleared on its own; Save keeps the '
      'word times (wide and narrow)', (tester) async {
    for (final size in const [Size(1400, 900), Size(480, 760)]) {
      store.forgetEdit('1_1');
      await pumpEditor(tester, size);
      await openWords(tester, 1);
      expect(find.byKey(const ValueKey('lyrics-edit-words-1')), findsOneWidget);
      for (final time in ['0:04.0', '0:04.5', '0:05.0']) {
        expect(inWords(1, time), findsOneWidget, reason: '$time at $size');
      }
      expect(picked(tester), '"Second" starts at 0:04.0');
      expect(tester.takeException(), isNull, reason: 'no overflow at $size');

      await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-1')));
      await settle(tester);
      expect(picked(tester), '"line" starts at 0:04.5');
      await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-later')));
      await settle(tester);
      expect(inWords(1, '0:04.6'), findsOneWidget);
      expect(inWords(1, '0:04.0'), findsOneWidget, reason: 'others stay');
      expect(inWords(1, '0:05.0'), findsOneWidget, reason: 'others stay');

      // The last word: Remove its time, then Starts now gives it one again.
      await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-2')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-clear')));
      await settle(tester);
      expect(inWords(1, '--'), findsOneWidget);
      expect(picked(tester), '"here": no time, lit with the word before');

      // Undo brings the time back; Close shuts the words.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
      expect(inWords(1, '0:05.0'), findsOneWidget, reason: 'undone');
      await tester.tap(find.byKey(const ValueKey('lyrics-edit-words-close')));
      await settle(tester);
      expect(find.byKey(const ValueKey('lyrics-edit-words-1')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('lyrics-edit-save')));
      await settle(tester);
      final edit = store.editOf('1_1')!;
      expect(edit.lines[1].words, const [
        WordTime(4000, 4400),
        WordTime(4600, 4900),
        WordTime(5000, 5600),
      ]);
      expect(edit.lines[2].words, lrclibLines[2].words, reason: 'untouched');
      expect(tester.takeException(), isNull, reason: '$size');
      await tester.pump(const Duration(seconds: 5));
    }
  });

  testWidgets('Tap the words: Space times the marked word, Down skips, and '
      'the next line with word times follows', (tester) async {
    await pumpEditor(tester, const Size(1400, 900));
    await openWords(tester, 1);
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-tap')));
    await settle(tester);
    expect(inWords(1, 'next'), findsOneWidget);
    expect(find.text('word starts now'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('lyrics-edit-help')),
      findsOneWidget,
      reason: 'the caption says how',
    );
    // At 4.2 s: the first word starts now, and so does the line.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(tester);
    expect(inWords(1, '0:04.2'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-edit-time-1')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('lyrics-edit-time-1')),
        matching: find.text('0:04.2'),
      ),
      findsOneWidget,
      reason: "the first word's start is the line's start",
    );
    expect(playback.player.playing.value, isFalse, reason: 'not play/pause');
    // Down skips the last two words: the next line's words open.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect(find.byKey(const ValueKey('lyrics-edit-words-1')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-edit-words-2')), findsOneWidget);
    expect(inWords(2, 'next'), findsOneWidget);
    // Left goes back into the line above.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(find.byKey(const ValueKey('lyrics-edit-words-1')), findsOneWidget);
    // The heading's Tap to time switches it off.
    await tester.tap(find.byKey(const ValueKey('lyrics-edit-tap')));
    await settle(tester);
    expect(find.text('word starts now'), findsNothing);
    expect(find.text('next'), findsNothing);
  });
}
