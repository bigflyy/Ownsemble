// Plan 18 B3b (session 119): the user's own choice, per device, to use a
// kept fit that does not hold here or not to use one that does. It never
// syncs. User: "per device setting override in case they differ, just so i
// can choose per device, but it also auto syncs, but in case it is wrong i
// can always manually choose". The words are made up.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/ui/lyrics_page.dart';
import 'package:ownsemble/ui/theme.dart';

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

StoredFit fitOf() => StoredFit(
  lyricsHash: lyricsHashOf(text),
  audioBytes: 4000000,
  audioMs: 199600,
  starts: const [12000, 23000],
  sureShare: 0.9,
  fittedAtMs: 1,
);

void main() {
  late LibraryStore store;
  late Track song;
  int? bytes;
  double? seconds;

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
    loadFitChoice: store.lyricsFitChoiceOf,
    saveFitChoice: store.saveLyricsFitChoice,
    audioBytesOf: (_) => bytes,
    audioSecondsOf: (_) => seconds,
    uploadKeysOf: (_) => const ['1_0', '2_0'],
    sources: const [_StoredOnly('lrclib')],
    routeOf: (track) => (key: '1_0', accessKey: null, call: null),
  );

  Future<LyricsController> shown() async {
    final lyrics = controller()..show(song);
    await pumpEventQueue();
    return lyrics;
  }

  Lyrics shownOf(LyricsController lyrics) =>
      (lyrics.state as LyricsShown).lyrics;

  group('the store', () {
    test('keeps the choice per upload and source, and forgets it', () {
      expect(store.lyricsFitChoiceOf('1_0', 'lrclib'), isNull);
      store.saveLyricsFitChoice('1_0', 'lrclib', true);
      expect(store.lyricsFitChoiceOf('1_0', 'lrclib'), isTrue);
      expect(store.lyricsFitChoiceOf('1_0', 'vk'), isNull);
      store.saveLyricsFitChoice('1_0', 'lrclib', false);
      expect(store.lyricsFitChoiceOf('1_0', 'lrclib'), isFalse);
      store.saveLyricsFitChoice('1_0', 'lrclib', null);
      expect(store.lyricsFitChoiceOf('1_0', 'lrclib'), isNull);
    });

    test('a choice is not a change other devices get', () {
      final pc = Install(pcId, [song_('-1_2')], account: 1);
      addTearDown(pc.close);
      final before = pc.held().length;
      pc.store.saveLyricsFitChoice('-1_2', 'lrclib', true);
      expect(pc.held().length, before);
      expect(
        pc.held().where((c) => c.kind == ChangeKind.lyricsFit.name),
        isEmpty,
      );
    });
  });

  group('use the fit anyway', () {
    test('on another copy that does not play as long', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4001046;
      seconds = 205.0;
      final lyrics = await shown();
      expect(lyrics.isFitted(shownOf(lyrics)), isFalse);
      lyrics.chooseFit(shownOf(lyrics), true);
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      expect(lyrics.fitChoiceOf(shownOf(lyrics)), isTrue);
      expect(lyrics.fitMissOf(shownOf(lyrics)), isNull);
      expect(lyrics.timedOf(shownOf(lyrics)).lines.first.startMs, 12000);
      // It lasts: a new controller (the app started again) reads it.
      final again = await shown();
      expect(again.isFitted(shownOf(again)), isTrue);
    });

    test('of a fit kept for another upload of the song', () async {
      store.saveLyricsFit('2_0', 'lrclib', fitOf());
      final lyrics = await shown();
      expect(
        lyrics.fitMissOf(shownOf(lyrics))!.reason,
        FitMissReason.otherUpload,
      );
      lyrics.chooseFit(shownOf(lyrics), true);
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      expect(lyrics.timedOf(shownOf(lyrics)).lines.last.startMs, 23000);
    });

    test('never for other words', () async {
      store.saveLyricsFit(
        '1_0',
        'lrclib',
        StoredFit(
          lyricsHash: 'another text',
          audioBytes: 4000000,
          starts: const [12000, 23000],
          sureShare: 0.9,
          fittedAtMs: 1,
        ),
      );
      final lyrics = await shown();
      lyrics.chooseFit(shownOf(lyrics), true);
      expect(lyrics.isFitted(shownOf(lyrics)), isFalse);
    });
  });

  group("don't use the fit", () {
    test('turns off a fit that holds, until back to automatic', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4000000;
      final lyrics = await shown();
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      lyrics.chooseFit(shownOf(lyrics), false);
      expect(lyrics.isFitted(shownOf(lyrics)), isFalse);
      expect(lyrics.fitChoiceOf(shownOf(lyrics)), isFalse);
      expect(lyrics.timedOf(shownOf(lyrics)).lines.first.startMs, 10000);
      lyrics.chooseFit(shownOf(lyrics), null);
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      expect(lyrics.fitChoiceOf(shownOf(lyrics)), isNull);
    });
  });

  group('review of B3 (Opus, session 119)', () {
    test(
      'a fit made again on this device ends a "don\'t use" choice',
      () async {
        store.saveLyricsFit('1_0', 'lrclib', fitOf());
        final lyrics = await shown();
        lyrics.chooseFit(shownOf(lyrics), false);
        expect(lyrics.isFitted(shownOf(lyrics)), isFalse);
        lyrics.keepFit('1_0', 'lrclib', fitOf());
        expect(lyrics.fitChoiceOf(shownOf(lyrics)), isNull);
        expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      },
    );

    test("another upload's fit for other words is not offered", () async {
      store.saveLyricsFit(
        '2_0',
        'lrclib',
        StoredFit(
          lyricsHash: 'another text',
          audioBytes: 4000000,
          starts: const [12000, 23000],
          sureShare: 0.9,
          fittedAtMs: 1,
        ),
      );
      final lyrics = await shown();
      expect(lyrics.fitMissOf(shownOf(lyrics)), isNull);
    });

    test(
      "this upload's failed fit does not block another upload's good one",
      () async {
        store
          ..saveLyricsFit(
            '1_0',
            'lrclib',
            StoredFit(
              lyricsHash: lyricsHashOf(text),
              audioBytes: 5000000,
              // Made on another copy: it plays 10 s shorter than this one.
              audioMs: 190000,
              starts: null,
              sureShare: 0.2,
              fittedAtMs: 1,
            ),
          )
          ..saveLyricsFit('2_0', 'lrclib', fitOf());
        bytes = 4001046;
        seconds = 199.7;
        final lyrics = await shown();
        expect(
          lyrics.fitMissOf(shownOf(lyrics))!.reason,
          FitMissReason.otherUpload,
        );
        lyrics.chooseFit(shownOf(lyrics), true);
        expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      },
    );

    test("the PC's own fit stays its own after the phone sent it again", () {
      final pc = Install(pcId, [song_('-1_2')], account: 1);
      final phone = Install(phoneId, [song_('-1_2')], account: 1);
      addTearDown(pc.close);
      addTearDown(phone.close);
      pc.store
        ..saveLyrics('lrclib', '-1_2', text)
        ..saveLyricsFit('-1_2', 'lrclib', fitOf());
      phone.takeFrom(pc);
      phone.store.changes.record(
        ChangeKind.lyricsFit,
        'vk:-1_2/lrclib',
        pc.held().lastWhere((c) => c.kind == ChangeKind.lyricsFit.name).value
            as Map<String, Object?>,
      );
      pc.takeFrom(phone);
      expect(pc.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isFalse);
      expect(phone.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isTrue);
    });
  });

  group('the phone credit line', () {
    final songs = StreamController<Track?>.broadcast();
    tearDownAll(songs.close);

    Future<LyricsController> open(WidgetTester tester) async {
      final lyrics = controller()..show(song);
      await tester.runAsync(pumpEventQueue);
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(
            body: LyricsPage(
              lyrics: lyrics,
              current: () => song,
              currentStream: songs.stream,
              position: () => Duration.zero,
              positions: () => null,
              seek: (_) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      return lyrics;
    }

    String? credit(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const ValueKey('lyrics-credit'))).data;

    testWidgets('offers Use the fit anyway, then Back to automatic', (
      tester,
    ) async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf());
      bytes = 4001046;
      seconds = 205.0;
      await open(tester);
      expect(
        credit(tester),
        'From LRCLIB; not fitted here: the kept fit is for another copy of '
        'the recording',
      );
      await tester.tap(find.byKey(const ValueKey('lyrics-fit-choice')));
      await tester.pump();
      expect(
        credit(tester),
        'From LRCLIB, fitted to this recording (your choice on this device)',
      );
      expect(find.text('Back to automatic'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('lyrics-fit-choice')));
      await tester.pump();
      expect(credit(tester), startsWith('From LRCLIB; not fitted here'));
    });

    testWidgets('a fit turned off says so', (tester) async {
      store
        ..saveLyricsFit('1_0', 'lrclib', fitOf())
        ..saveLyricsFitChoice('1_0', 'lrclib', false);
      await open(tester);
      expect(
        credit(tester),
        'From LRCLIB; the fit is not used on this device (your choice)',
      );
      expect(find.text('Back to automatic'), findsOneWidget);
    });

    testWidgets('no button when there is nothing to choose', (tester) async {
      await open(tester);
      expect(credit(tester), 'From LRCLIB');
      expect(find.byKey(const ValueKey('lyrics-fit-choice')), findsNothing);
    });
  });
}

NewTrack song_(String key) => song(key, 'Артист', 'Песня');
