// Plan 11 F1: the lines of a karaoke video of a song the Lyrics place
// does not show. LyricsController.songLyricsOf reads a song's lyrics the
// way the place reads them for the song it shows (the pick, a kept fit,
// the hand offsets, the heard words), without moving the place; a song
// never asked is asked first (askSongLyrics). The words are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_match.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/ui/karaoke_source.dart';
import 'package:ownsemble/ui/lyrics_page.dart' show lyricsLeadMs;

Track _song(int id, String key) => Track(
  id: id,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист',
  title: 'Песня $id',
  durationSec: 180,
  sourceKey: key,
);

final _first = _song(5, '1_2');
final _second = _song(6, '3_4');
final _third = _song(7, '5_6');

const _lrclib = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Первая строка', startMs: 10000, endMs: 12000),
    LyricLine('Вторая строка', startMs: 20000, endMs: 23000),
    LyricLine('Third line here', startMs: 30000, endMs: 33000),
  ],
);

const _plain = Lyrics(
  source: 'lrclib',
  lines: [LyricLine('Только слова'), LyricLine('без времени')],
);

/// An outside source that answers from [answers] by title and counts asks.
class CountingSource implements OutsideLyricsSource {
  CountingSource(this.answers);

  final Map<String, LyricsCandidate?> answers;
  final asked = <String>[];
  Object? fails;

  @override
  String get id => 'lrclib';

  @override
  Future<LyricsCandidate?> find(SongNames song) async {
    asked.add(song.title);
    if (fails != null) throw fails!;
    return answers[song.title];
  }
}

StoredLyrics _row(Lyrics? lyrics) => (
  lyrics: lyrics,
  md5: null,
  fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
  meta: null,
);

void main() {
  late Map<String, StoredLyrics> stored;
  late Map<String, HeardLyrics> heard;
  late LyricsController lyrics;

  LyricsController make({List<OutsideLyricsSource>? sources}) =>
      LyricsController(
        load: (source, ref) => stored['$source:$ref'],
        save: (source, ref, lyrics, {md5, meta}) =>
            stored['$source:$ref'] = _row(lyrics),
        routeOf: (track) =>
            (key: track.sourceKey!, accessKey: null, call: null),
        sources: sources ?? [CountingSource({})],
        loadHeard: (ref) => heard[ref],
      );

  setUp(() {
    stored = {
      // VK said none for every song, so only LRCLIB counts.
      for (final key in ['1_2', '3_4', '5_6']) 'vk:$key': _row(null),
      'lrclib:1_2': _row(_lrclib),
    };
    heard = {};
    lyrics = make();
  });

  /// Every field the dialog and the export read.
  Map<String, Object?> facts(KaraokeSource source) => {
    'key': source.key,
    'lyrics': source.lyrics,
    'shiftMs': source.shiftMs,
    'label': source.label,
    'timing': source.timing,
    'lines': [
      for (final line in source.lines?.lines ?? const <KaraokeLine>[])
        [
          line.guessed,
          for (final word in line.words)
            '${word.text} ${word.startMs}-${word.endMs}',
        ],
    ],
    'reason': source.reason,
    'hearable': source.hearable,
    'heardWords': source.heardWords,
    'fitLyrics': source.fitLyrics,
    'fitted': source.fitted,
    'fitWords': source.fitWords,
    'noMatch': source.noMatch,
    'otherVersion': source.otherVersion,
    'ownLines': source.ownLines,
    'ownShiftMs': source.ownShiftMs,
    'fitShiftMs': source.fitShiftMs,
  };

  Future<void> show(Track track) async {
    lyrics.show(track);
    await Future<void>.delayed(Duration.zero);
  }

  test('a song not shown gives the same lines as when it is shown: own '
      'timing with the hand offset', () async {
    await show(_first);
    lyrics.setOffset('lrclib', 500);
    final shown = karaokeSourceOf(lyrics)!;
    expect(shown.ready, isTrue);
    expect(shown.shiftMs, 500 - lyricsLeadMs);
    final whenShown = facts(shown);
    await show(_second);
    final song = lyrics.songLyricsOf(_first)!;
    expect(song.shown, isFalse);
    expect(facts(karaokeSourceFor(song)), whenShown);
    // The place still shows the second song.
    expect(lyrics.shownKey, '3_4');
  });

  test('a kept fit with words and its own offset count for a song not '
      'shown', () async {
    await show(_first);
    lyrics.keepFit(
      '1_2',
      'lrclib',
      StoredFit(
        lyricsHash: lyricsHashOf(_lrclib),
        audioBytes: 4,
        starts: const [10500, 20500, 30500],
        sureShare: 0.9,
        fittedAtMs: 1,
        words: const [
          [WordTime(10500, 11000), WordTime(11100, 11800)],
          null,
          [WordTime(30500, 31000), WordTime(31100, 31500), null],
        ],
      ),
    );
    lyrics.setOffset('lrclib', -300);
    final whenShown = karaokeSourceOf(lyrics)!;
    expect(whenShown.fitted && whenShown.fitWords, isTrue);
    await show(_second);
    final notShown = karaokeSourceFor(lyrics.songLyricsOf(_first)!);
    expect(facts(notShown), facts(whenShown));
    expect(
      planKaraoke(notShown, KaraokeTiming.automatic, seconds: 180).explain,
      contains("this recording's fit of the words"),
    );
  });

  test('the heard words of a song not shown, when its lyrics have no '
      'timing', () async {
    stored['lrclib:3_4'] = _row(_plain);
    heard['3_4'] = HeardLyrics(
      outcome: HeardOutcome.words,
      lines: const [LyricLine('услышано', startMs: 4000, endMs: 6000)],
      words: const [],
      model: HeardModel.gigaam,
      language: 'ru',
      confidence: 0.9,
      russianConfidence: 0.9,
      rough: false,
      wordCount: 1,
      loudSeconds: 100,
      heardAtMs: 1,
    );
    await show(_second);
    final whenShown = facts(karaokeSourceOf(lyrics)!);
    await show(_first);
    final notShown = karaokeSourceFor(lyrics.songLyricsOf(_second)!);
    expect(facts(notShown), whenShown);
    expect(notShown.heardWords, isTrue);
  });

  test('the song shown gives what shows', () async {
    await show(_first);
    final song = lyrics.songLyricsOf(_first)!;
    expect(song.shown, isTrue);
    expect(identical(song.state, lyrics.state), isTrue);
  });

  test('a song never asked: loading until asked, then asked once without '
      'moving the place', () async {
    final source = CountingSource({
      'Песня 7': const LyricsCandidate(
        lyrics: Lyrics(
          source: 'lrclib',
          lines: [LyricLine('найдено', startMs: 1000, endMs: 2000)],
        ),
        id: '7',
        artist: 'Артист',
        title: 'Песня 7',
        seconds: 180,
        names: NameMatch.exact,
        lengthDiff: 0,
      ),
    });
    lyrics = make(sources: [source]);
    stored.remove('vk:5_6');
    await show(_first);
    expect(lyrics.songLyricsOf(_third)!.state, isA<LyricsLoading>());
    final asked = await lyrics.askSongLyrics(_third);
    expect(asked!.state, isA<LyricsShown>());
    expect(karaokeSourceFor(asked).ready, isTrue);
    expect(source.asked, ['Песня 7']);
    expect(lyrics.shownKey, '1_2');
    // Stored now: asked again gives the same, without a new ask.
    await lyrics.askSongLyrics(_third);
    expect(source.asked, hasLength(1));
  });

  test('a song no source has lyrics for: missing, hearable', () async {
    final source = CountingSource({});
    lyrics = make(sources: [source]);
    final asked = await lyrics.askSongLyrics(_third);
    expect(asked!.state, isA<LyricsMissing>());
    final made = karaokeSourceFor(asked);
    expect(made.ready, isFalse);
    expect(made.hearable, isTrue);
    expect(made.reason, contains('No timed lyrics'));
  });

  test('a failed ask with nothing stored says it failed', () async {
    final source = CountingSource({})
      ..fails = const LyricsSourceException('down');
    lyrics = make(sources: [source]);
    final asked = await lyrics.askSongLyrics(_third);
    expect(asked!.state, isA<LyricsFailed>());
    expect(karaokeSourceFor(asked).reason, contains('could not be fetched'));
  });
}
