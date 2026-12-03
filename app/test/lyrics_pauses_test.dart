// Tests for plan 10 L: after a fit, the Lyrics place shows a "..." row
// (an empty timed row) wherever nothing is sung for fitPauseMs or more:
// a long intro, a long music part between lines, the end of the song. The
// words are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/ui/library_controller.dart';

/// A sung line "[text] la" from [startMs] to [endMs] with both words
/// timed, as a sure line of a fit has them (word times must count the
/// line's words, or the line drops them).
LyricLine sung(String text, int startMs, int endMs) => LyricLine(
  '$text la',
  startMs: startMs,
  words: [
    WordTime(startMs, (startMs + endMs) ~/ 2),
    WordTime((startMs + endMs) ~/ 2, endMs),
  ],
);

Lyrics lyricsOf(List<LyricLine> lines) =>
    Lyrics(source: 'lrclib', lines: lines);

/// The rows as "start text" ("..." for an empty row), to compare at a look.
List<String> rowsOf(Lyrics lyrics) => [
  for (final line in lyrics.lines)
    '${line.startMs} ${line.isGap ? '...' : line.text}'
        '${line.label ? ' (label)' : ''}',
];

class StoredOnlySource implements OutsideLyricsSource {
  StoredOnlySource(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

void main() {
  group('withPauses', () {
    test('a long music part between two lines gets a row where the first '
        'line ends; a short one does not', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        sung('Two', 4000, 6000), // 1 s after One: no row
        sung('Three', 6000 + fitPauseMs, 16000 + fitPauseMs),
      ]);
      final paused = withPauses(lyrics);
      expect(rowsOf(paused), [
        '1000 One la',
        '4000 Two la',
        '6000 ...',
        '${6000 + fitPauseMs} Three la',
      ]);
      expect(paused.lines[2].endMs, 6000 + fitPauseMs);
      // The row is lit during the music, the line before is not.
      expect(paused.lineAt(9000), 2);
    });

    test('a pause just under the length gets no row', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        sung('Two', 3000 + fitPauseMs - 1, 20000),
      ]);
      expect(withPauses(lyrics), same(lyrics));
    });

    test('a long intro gets a row at 0, so "..." is lit before the first '
        'line', () {
      final lyrics = lyricsOf([
        sung('One', fitPauseMs + 2000, fitPauseMs + 4000),
        sung('Two', fitPauseMs + 4000, fitPauseMs + 6000),
      ]);
      final paused = withPauses(lyrics);
      expect(rowsOf(paused).first, '0 ...');
      expect(paused.lineAt(1000), 0);
      expect(lyrics.lineAt(1000), -1, reason: 'nothing was lit before');
    });

    test('a short intro gets no row', () {
      final lyrics = lyricsOf([
        sung('One', 3000, 5000),
        sung('Two', 5000, 7000),
      ]);
      expect(withPauses(lyrics), same(lyrics));
    });

    test('the end of the song after the last line gets a row when the song '
        'goes on that long', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        sung('Two', 3000, 5000),
      ]);
      expect(
        rowsOf(withPauses(lyrics, songMs: 5000 + fitPauseMs)).last,
        '5000 ...',
      );
      expect(withPauses(lyrics, songMs: 4999 + fitPauseMs), same(lyrics));
      expect(withPauses(lyrics), same(lyrics), reason: 'length not known');
    });

    test('a gap row the lyrics have already is kept and not doubled', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        const LyricLine('', startMs: 5000),
        sung('Two', 30000, 32000),
      ]);
      expect(withPauses(lyrics), same(lyrics));
    });

    test('no row after a line without word times: the fit was not sure '
        'where it ends', () {
      final lyrics = lyricsOf([
        const LyricLine('One', startMs: 1000),
        sung('Two', 30000, 32000),
      ]);
      expect(withPauses(lyrics), same(lyrics));
    });

    test('a header label before the next line stays after the row, in time '
        'order', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        const LyricLine('[Chorus]', startMs: 30000, label: true),
        sung('Two', 30000, 32000),
      ]);
      final paused = withPauses(lyrics);
      expect(rowsOf(paused), [
        '1000 One la',
        '3000 ...',
        '30000 [Chorus] (label)',
        '30000 Two la',
      ]);
      expect(paused.lineAt(10000), 1);
      expect(paused.lineAt(30500), 3);
    });

    test("an edit's header, which carries the start of the line above, comes "
        'after the row, above the part it heads (review)', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        const LyricLine('[Chorus]', startMs: 1000, label: true),
        sung('Two', 30000, 32000),
      ]);
      final paused = withPauses(lyrics);
      expect(rowsOf(paused), [
        '1000 One la',
        '3000 ...',
        '3000 [Chorus] (label)',
        '30000 Two la',
      ]);
      expect(paused.lineAt(10000), 1);
    });

    test('the hand offset counts for the intro and the end: the song is '
        'heard with it (review)', () {
      final lyrics = lyricsOf([
        sung('One', 10000, 12000),
        sung('Two', 12000, 14000),
      ]);
      // Sung 6 s earlier: a 4 s intro, 16 s left after the last line.
      final earlier = withPauses(lyrics, songMs: 24000, offsetMs: -6000);
      expect(rowsOf(earlier), ['10000 One la', '12000 Two la', '14000 ...']);
      // Sung 6 s later: a 16 s intro, 4 s left.
      final later = withPauses(lyrics, songMs: 24000, offsetMs: 6000);
      expect(rowsOf(later), ['0 ...', '10000 One la', '12000 Two la']);
    });

    test('a passed row (an edit line the fit did not place) keeps its place '
        'before the row', () {
      final lyrics = lyricsOf([
        sung('One', 1000, 3000),
        const LyricLine('Typed', startMs: 1000, passed: true),
        sung('Two', 30000, 32000),
      ]);
      final paused = withPauses(lyrics);
      expect(rowsOf(paused), [
        '1000 One la',
        '1000 Typed',
        '3000 ...',
        '30000 Two la',
      ]);
      expect(paused.lineAt(2000), 0);
      expect(paused.lineAt(10000), 2);
    });

    test('plain lyrics are left alone', () {
      final lyrics = lyricsOf([const LyricLine('One'), const LyricLine('Two')]);
      expect(withPauses(lyrics, songMs: 100000), same(lyrics));
    });
  });

  group('the Lyrics place', () {
    late LibraryStore store;
    late Track playing;
    const timed = Lyrics(
      source: 'lrclib',
      lines: [
        LyricLine('Первая строка', startMs: 10000),
        LyricLine('Вторая строка', startMs: 14000),
        LyricLine('Третья строка', startMs: 40000),
      ],
    );

    setUp(() {
      store = LibraryStore.open(':memory:');
      final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      store.upsertAll(vk, [
        NewTrack(
          sourceKey: '1_1',
          artist: 'Артист',
          title: 'Песня',
          durationSec: 60,
          addedAt: 1,
        ),
      ]);
      playing = LibraryController(store.loadAll()).all.single;
      store.saveLyrics('lrclib', '1_1', timed, meta: '{"exact":true}');
    });
    tearDown(() => store.close());

    LyricsController controllerOf() => LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      loadOffset: store.lyricsOffsetOf,
      saveOffset: store.saveLyricsOffset,
      loadFit: store.lyricsFitOf,
      saveFit: store.saveLyricsFit,
      audioBytesOf: (_) => 4000000,
      routeOf: (track) => (key: '1_1', accessKey: null, call: null),
      sources: [StoredOnlySource('lrclib')],
      now: () => 1000,
    );

    test('lyrics a fit timed show "..." rows; the same lyrics unfitted do '
        'not, and the fitted lines themselves keep their rows', () {
      final lyrics = controllerOf()..show(playing);
      final shown = (lyrics.state as LyricsShown).lyrics;
      expect(lyrics.pausedOf(shown), same(shown), reason: 'not fitted');
      lyrics.keepFit(
        '1_1',
        'lrclib',
        StoredFit(
          lyricsHash: lyricsHashOf(shown),
          audioBytes: 4000000,
          starts: const [12000, 15000, 41000],
          sureShare: 1,
          fittedAtMs: 1,
          words: const [
            [WordTime(12000, 13000), WordTime(13000, 14000)],
            [WordTime(15000, 16000), WordTime(16000, 17000)],
            [WordTime(41000, 42000), WordTime(42000, 43000)],
          ],
        ),
      );
      final paused = lyrics.pausedOf(shown);
      expect(rowsOf(paused), [
        '0 ...',
        '12000 Первая строка',
        '15000 Вторая строка',
        '17000 ...',
        '41000 Третья строка',
        '43000 ...',
      ]);
      expect(
        lyrics.timedOf(shown).lines,
        hasLength(3),
        reason:
            'the editor '
            'and the karaoke export read these: no rows added there',
      );
      expect(
        lyrics.pausedOf(shown),
        same(paused),
        reason: 'not made again on every build',
      );
    });
  });
}
