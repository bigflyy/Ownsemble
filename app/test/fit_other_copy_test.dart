// Plan 18 B3a (session 119): a fit holds on a stored copy of another size
// when that copy plays as long as the fitted file. VK rewrites an upload's
// file over time (tool/probe_file_drift.dart: 10 of 12 files stored six
// weeks earlier came back with other bytes, the same length to 0.1 s), so a
// device that saved the song later holds other bytes of the same recording.
// User, session 119: "can we use the fit when the length matches". The
// words are made up.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';

import 'sync_support.dart';

class _StoredOnly implements OutsideLyricsSource {
  const _StoredOnly(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

const text = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Строка один', startMs: 10000),
    LyricLine('Строка два', startMs: 20000),
  ],
);

/// A fit of [text] made on a file of 4,000,000 bytes that played
/// [audioMs] (null: a fit kept before lengths were).
StoredFit fitOf({int? audioMs = 199600}) => StoredFit(
  lyricsHash: lyricsHashOf(text),
  audioBytes: 4000000,
  audioMs: audioMs,
  starts: const [12000, 23000],
  sureShare: 0.9,
  fittedAtMs: 1,
);

void main() {
  late LibraryStore store;
  late Track song;
  int? bytes;
  double? seconds;
  var measured = 0;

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
    bytes = null;
    seconds = null;
    measured = 0;
    store
      ..saveLyrics('vk', '1_0', null)
      ..saveLyrics('lrclib', '1_0', text, meta: '{"exact":true}');
  });
  tearDown(() => store.close());

  LyricsController controller() => LyricsController(
    load: store.lyricsOf,
    save: store.saveLyrics,
    loadFit: store.lyricsFitOf,
    saveFit: store.saveLyricsFit,
    audioBytesOf: (_) => bytes,
    audioSecondsOf: (_) {
      measured++;
      return seconds;
    },
    sources: const [_StoredOnly('lrclib')],
    routeOf: (track) => (key: '1_0', accessKey: null, call: null),
  );

  Future<(LyricsController, Lyrics)> shown() async {
    final lyrics = controller()..show(song);
    await pumpEventQueue();
    return (lyrics, (lyrics.state as LyricsShown).lyrics);
  }

  group('another copy of the recording', () {
    test(
      'holds when it plays within half a second of the fitted file',
      () async {
        store.saveLyricsFit('1_0', 'lrclib', fitOf());
        bytes = 4001046;
        seconds = 199.9;
        final (lyrics, lines) = await shown();
        expect(lyrics.isFitted(lines), isTrue);
        expect(lyrics.fitMissOf(lines), isNull);
        expect(lyrics.timedOf(lines).lines.first.startMs, 12000);
      },
    );

    test('does not hold when it plays longer than that', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4001046;
      seconds = 200.3;
      final (lyrics, lines) = await shown();
      expect(lyrics.isFitted(lines), isFalse);
      expect(lyrics.fitMissOf(lines)!.reason, FitMissReason.otherRecording);
    });

    test('does not hold when its length cannot be read', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4001046;
      seconds = null;
      final (lyrics, lines) = await shown();
      expect(lyrics.isFitted(lines), isFalse);
    });

    test('a fit kept before lengths were compares with the listed length, '
        'within a second', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(audioMs: null));
      bytes = 4001046;
      seconds = 200.8;
      final (lyrics, lines) = await shown();
      expect(lyrics.isFitted(lines), isTrue);
      seconds = 201.2;
      final (again, lines2) = await shown();
      expect(again.isFitted(lines2), isFalse);
    });

    test('the same size never measures the file', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4000000;
      final (lyrics, lines) = await shown();
      expect(lyrics.isFitted(lines), isTrue);
      expect(measured, 0);
    });
  });

  group('the fitted length is kept and synced', () {
    test('the store keeps it', () {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(audioMs: 181234));
      expect(store.lyricsFitOf('1_0', 'lrclib')!.audioMs, 181234);
      store.saveLyricsFit('1_0', 'lrclib', fitOf(audioMs: null));
      expect(store.lyricsFitOf('1_0', 'lrclib')!.audioMs, isNull);
    });

    test('another device gets it with the fit', () {
      final pc = Install(pcId, [song_('-1_2')], account: 1);
      final phone = Install(phoneId, [song_('-1_2')], account: 1);
      addTearDown(pc.close);
      addTearDown(phone.close);
      pc.store
        ..saveLyrics('lrclib', '-1_2', text)
        ..saveLyricsFit('-1_2', 'lrclib', fitOf(audioMs: 181234));
      phone.takeFrom(pc);
      expect(phone.store.lyricsFitOf('-1_2', 'lrclib')!.audioMs, 181234);
    });
  });
}

NewTrack song_(String key) => song(key, 'Артист', 'Песня');
