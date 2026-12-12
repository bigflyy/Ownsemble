// Plan 18 (session 115): what the model made for a song (Hear the words, or
// a fit of a source's lines to the recording) shows on every device, over
// VK and LRCLIB lyrics found before or later; only the user's pick in the
// chooser or their own edit comes first. User: "initially the lyrics were
// right and from pc but then it seems it got them from lrclib and overwrote
// the word timings". The words are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_match.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';

import 'stt_fakes.dart';

/// An outside source that has timed lyrics for every song: [text] lines,
/// one every 10 s.
class _FoundSource implements OutsideLyricsSource {
  _FoundSource(this.id, this.text);

  @override
  final String id;
  String text;
  var asked = 0;

  @override
  Future<LyricsCandidate?> find(SongNames song) async {
    asked++;
    return LyricsCandidate(
      lyrics: Lyrics(
        source: id,
        lines: [
          for (final (i, line) in text.split('|').indexed)
            LyricLine(line, startMs: 10000 * (i + 1)),
        ],
      ),
      id: '5',
      artist: song.artist,
      title: song.title,
      seconds: song.seconds,
      names: NameMatch.exact,
      lengthDiff: 0,
    );
  }
}

void main() {
  late LibraryStore store;
  late Track song;
  late _FoundSource lrclib;

  setUp(() {
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_0',
        artist: 'Артист',
        title: 'Песня',
        durationSec: 200,
        addedAt: 1,
      ),
    ]);
    song = store.loadAll().single;
    lrclib = _FoundSource('lrclib', 'Строка LRCLIB один|Строка LRCLIB два');
  });
  tearDown(() => store.close());

  LyricsController controller() => LyricsController(
    load: store.lyricsOf,
    save: store.saveLyrics,
    loadPick: store.lyricsPickOf,
    savePick: store.saveLyricsPick,
    loadFit: store.lyricsFitOf,
    saveFit: store.saveLyricsFit,
    loadHeard: store.heardLyricsOf,
    audioBytesOf: (_) => null,
    sources: [lrclib],
    routeOf: (track) => (key: '1_0', accessKey: null, call: null),
  );

  HeardLyrics heardWords() => judgeHeard(
    model: HeardModel.gigaam,
    words: said('Я здесь. ${words(25, 'снова')}', 1, 0.95),
    confidence: 0.95,
    russianConfidence: 0.95,
    language: 'ru',
    loud: 100,
    songMs: 200000,
    heardAtMs: 1,
  );

  Lyrics shownOf(LyricsController lyrics) =>
      (lyrics.state as LyricsShown).lyrics;

  group('heard words', () {
    test('stay when LRCLIB answers for the first time later: the phone got '
        "the PC's heard words by sync and had asked no source yet", () async {
      // VK said none lately; LRCLIB was never asked on this device.
      store
        ..saveLyrics('vk', '1_0', null)
        ..saveHeardLyrics('1_0', heardWords());
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(shownOf(lyrics).source, heardSource);
      expect(lyrics.automatic, heardSource);
      expect(lyrics.chosen, isNull, reason: 'not a pick the user made');
    });

    test('show over a source stored before; a pick of the source still '
        'wins and stays', () async {
      store
        ..saveLyrics(
          'vk',
          '1_0',
          const Lyrics(source: 'vk', lines: [LyricLine('Слова VK')]),
        )
        ..saveLyrics('lrclib', '1_0', null)
        ..saveHeardLyrics('1_0', heardWords());
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(shownOf(lyrics).source, heardSource);
      lyrics.use('vk');
      expect(shownOf(lyrics).source, 'vk');
      final again = controller()..show(song);
      expect(shownOf(again).source, 'vk');
      // Automatic again: the heard words.
      again.useAutomatic();
      await pumpEventQueue();
      expect(shownOf(again).source, heardSource);
    });

    test('a pick of LRCLIB made on the PC wins on a phone that never asked '
        'LRCLIB: it is asked, and its lyrics show (review)', () async {
      // Picks sync, source answers do not.
      store
        ..saveLyrics('vk', '1_0', null)
        ..saveHeardLyrics('1_0', heardWords())
        ..saveLyricsPick('1_0', 'lrclib');
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(lrclib.asked, 1);
      expect(shownOf(lyrics).source, 'lrclib');
      expect(lyrics.chosen, 'lrclib');
    });

    test('arriving while LRCLIB lyrics show take their place', () async {
      store.saveLyrics('vk', '1_0', null);
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(shownOf(lyrics).source, 'lrclib');
      store.saveHeardLyrics('1_0', heardWords());
      lyrics.heardChanged('1_0');
      expect(shownOf(lyrics).source, heardSource);
    });
  });

  group('a fit to the recording', () {
    const vkTimed = Lyrics(
      source: 'vk',
      lines: [
        LyricLine('Строка VK один', startMs: 5000),
        LyricLine('Строка VK два', startMs: 9000),
      ],
    );
    final lrclibLyrics = Lyrics(
      source: 'lrclib',
      lines: const [
        LyricLine('Строка LRCLIB один', startMs: 10000),
        LyricLine('Строка LRCLIB два', startMs: 20000),
      ],
    );
    StoredFit fitOf(Lyrics lyrics) => StoredFit(
      lyricsHash: lyricsHashOf(lyrics),
      audioBytes: 4000000,
      starts: const [12000, 23000],
      sureShare: 0.9,
      fittedAtMs: 1,
    );

    test("a fitted source shows over VK's timed lyrics, which rank higher "
        'on their own', () async {
      store
        ..saveLyrics('vk', '1_0', vkTimed)
        ..saveLyrics('lrclib', '1_0', lrclibLyrics, meta: '{"exact":true}')
        ..saveLyricsFit('1_0', 'lrclib', fitOf(lrclibLyrics));
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      final shown = shownOf(lyrics);
      expect(shown.source, 'lrclib');
      expect(lyrics.isFitted(shown), isTrue);
      expect(lyrics.timedOf(shown).lines.first.startMs, 12000);
      expect(lyrics.automatic, 'lrclib');
    });

    test('a fitted source is not asked again, and asking again in the '
        'chooser keeps the fitted text', () async {
      // Kept before word times were read: normally asked once more.
      store
        ..saveLyrics('vk', '1_0', null)
        ..saveLyrics(
          'lrclib',
          '1_0',
          lrclibLyrics,
          meta: '{"exact":true}',
          atMs: lyricsWordsDueAtMs,
        )
        ..saveLyricsFit('1_0', 'lrclib', fitOf(lrclibLyrics));
      lrclib.text = 'Другая строка один|Другая строка два';
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(lrclib.asked, 0);
      await lyrics.askAll(again: true);
      final stored = store.lyricsOf('lrclib', '1_0')!.lyrics!;
      expect(stored.lines.first.text, 'Строка LRCLIB один');
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
    });
  });
}
