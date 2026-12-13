// Plan 18 B2 (session 119): a fit made on another device that does not show
// here says why, on the Lyrics place's credit line and in the chooser: it is
// for other words, for another copy of the recording, or for another upload
// of the song; and the chooser says when no fit of the song has reached this
// device at all. User, session 118, on the phone: "i cant even find the
// fitted version on the mobile. it isnt even there". The words are made up.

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
import 'package:ownsemble/ui/lyrics_choices_page.dart';
import 'package:ownsemble/ui/lyrics_page.dart';
import 'package:ownsemble/ui/theme.dart';

import 'sync_support.dart';

/// An outside source that is never asked here: its answers are stored.
class _StoredOnly implements OutsideLyricsSource {
  const _StoredOnly(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

const lrclibText = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Строка один', startMs: 10000),
    LyricLine('Строка два', startMs: 20000),
  ],
);

const otherText = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Строка один!', startMs: 10000),
    LyricLine('Строка два', startMs: 20000),
  ],
);

StoredFit fitOf(Lyrics lyrics, {int audioBytes = 4000000, bool fits = true}) =>
    StoredFit(
      lyricsHash: lyricsHashOf(lyrics),
      audioBytes: audioBytes,
      starts: fits ? const [12000, 23000] : null,
      sureShare: fits ? 0.9 : 0.2,
      fittedAtMs: 1,
    );

void main() {
  late LibraryStore store;
  late Track song;
  int? storedBytes;
  var fromElsewhere = <String>{};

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
    storedBytes = null;
    fromElsewhere = {};
    // VK has no lyrics; LRCLIB's timed text is stored.
    store
      ..saveLyrics('vk', '1_0', null)
      ..saveLyrics('lrclib', '1_0', lrclibText, meta: '{"exact":true}');
  });
  tearDown(() => store.close());

  /// The song plays from upload 1_0 here; 2_0 is another upload of it
  /// (another account's copy, or the version picked on the other device).
  LyricsController controller() => LyricsController(
    load: store.lyricsOf,
    save: store.saveLyrics,
    loadPick: store.lyricsPickOf,
    savePick: store.saveLyricsPick,
    loadFit: store.lyricsFitOf,
    saveFit: store.saveLyricsFit,
    loadHeard: store.heardLyricsOf,
    audioBytesOf: (_) => storedBytes,
    uploadKeysOf: (_) => const ['1_0', '2_0'],
    fitFromAnotherDevice: (ref, source) =>
        fromElsewhere.contains('$ref|$source'),
    sources: const [_StoredOnly('lrclib')],
    routeOf: (track) => (key: '1_0', accessKey: null, call: null),
  );

  Lyrics shownOf(LyricsController lyrics) =>
      (lyrics.state as LyricsShown).lyrics;

  group('the reason', () {
    test('none when the fit holds', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(lrclibText));
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(lyrics.isFitted(shownOf(lyrics)), isTrue);
      expect(lyrics.fitMissOf(shownOf(lyrics)), isNull);
      expect(lyrics.anyFitKept, isTrue);
    });

    test('other words: the fit is for another text from the source', () async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(otherText));
      fromElsewhere = {'1_0|lrclib'};
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      final shown = shownOf(lyrics);
      expect(shown.source, 'lrclib');
      expect(lyrics.isFitted(shown), isFalse);
      final miss = lyrics.fitMissOf(shown)!;
      expect(miss.reason, FitMissReason.otherWords);
      expect(miss.fromAnotherDevice, isTrue);
    });

    test(
      'another copy: the stored file is not the size that was fitted',
      () async {
        store.saveLyricsFit('1_0', 'lrclib', fitOf(lrclibText));
        storedBytes = 5000000;
        final lyrics = controller()..show(song);
        await pumpEventQueue();
        final miss = lyrics.fitMissOf(shownOf(lyrics))!;
        expect(miss.reason, FitMissReason.otherRecording);
        expect(miss.fromAnotherDevice, isFalse, reason: 'made here');
      },
    );

    test(
      'another upload: the fit is kept for another upload of the song',
      () async {
        store.saveLyricsFit('2_0', 'lrclib', fitOf(lrclibText));
        fromElsewhere = {'2_0|lrclib'};
        final lyrics = controller()..show(song);
        await pumpEventQueue();
        final miss = lyrics.fitMissOf(shownOf(lyrics))!;
        expect(miss.reason, FitMissReason.otherUpload);
        expect(miss.fromAnotherDevice, isTrue);
        expect(lyrics.anyFitKept, isTrue);
      },
    );

    test('no fit reached this device: no reason, and no fit is kept', () async {
      final lyrics = controller()..show(song);
      await pumpEventQueue();
      expect(lyrics.fitMissOf(shownOf(lyrics)), isNull);
      expect(lyrics.anyFitKept, isFalse);
    });

    test(
      'a fit that did not fit is no reason: it moved nothing anywhere',
      () async {
        store.saveLyricsFit('1_0', 'lrclib', fitOf(otherText, fits: false));
        store.saveLyricsFit('2_0', 'lrclib', fitOf(lrclibText, fits: false));
        final lyrics = controller()..show(song);
        await pumpEventQueue();
        expect(lyrics.fitMissOf(shownOf(lyrics)), isNull);
        expect(lyrics.anyFitKept, isFalse);
      },
    );
  });

  group('which device made the fit', () {
    late Install pc;
    late Install phone;

    setUp(() {
      final songs = [song_('-1_2')];
      pc = Install(pcId, songs, account: 1);
      phone = Install(phoneId, songs, account: 1);
    });
    tearDown(() {
      pc.close();
      phone.close();
    });

    test("the PC's own fit is its own; on the phone it came from another "
        'device', () {
      pc.store
        ..saveLyrics('lrclib', '-1_2', lrclibText)
        ..saveLyricsFit('-1_2', 'lrclib', fitOf(lrclibText));
      phone.takeFrom(pc);
      expect(pc.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isFalse);
      expect(phone.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isTrue);
      expect(phone.store.lyricsFitFromAnotherDevice('-1_2', 'vk'), isFalse);
    });

    test('a fit the phone sent again under its own id is still from the PC '
        '(plan 18 B3c: the format-2 resend)', () {
      pc.store
        ..saveLyrics('lrclib', '-1_2', lrclibText)
        ..saveLyricsFit('-1_2', 'lrclib', fitOf(lrclibText));
      phone.takeFrom(pc);
      // The phone records the same fit again (as sendFitsWithTextIfDue
      // does): its own change is now the newest for the item.
      phone.store.changes.record(
        ChangeKind.lyricsFit,
        'vk:-1_2/lrclib',
        pc.held().lastWhere((c) => c.kind == ChangeKind.lyricsFit.name).value
            as Map<String, Object?>,
      );
      expect(phone.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isTrue);
      // A fit the phone made itself afterwards is its own.
      phone.store.saveLyricsFit(
        '-1_2',
        'lrclib',
        StoredFit(
          lyricsHash: lyricsHashOf(lrclibText),
          audioBytes: 5,
          starts: const [1, 2],
          sureShare: 0.9,
          fittedAtMs: 99,
        ),
      );
      expect(phone.store.lyricsFitFromAnotherDevice('-1_2', 'lrclib'), isFalse);
    });

    test('without sync a fit is always made here', () {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(lrclibText));
      expect(store.lyricsFitFromAnotherDevice('1_0', 'lrclib'), isFalse);
    });
  });

  group('on screen', () {
    final songs = StreamController<Track?>.broadcast();
    tearDownAll(songs.close);

    Future<void> pump(WidgetTester tester, Widget page) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(body: page),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<String?> creditOf(WidgetTester tester) async {
      final lyrics = controller()..show(song);
      await tester.runAsync(pumpEventQueue);
      await pump(
        tester,
        LyricsPage(
          lyrics: lyrics,
          current: () => song,
          currentStream: songs.stream,
          position: () => Duration.zero,
          positions: () => null,
          seek: (_) async {},
        ),
      );
      return tester
          .widget<Text>(find.byKey(const ValueKey('lyrics-credit')))
          .data;
    }

    testWidgets('the credit line names the reason', (tester) async {
      store.saveLyricsFit('2_0', 'lrclib', fitOf(lrclibText));
      fromElsewhere = {'2_0|lrclib'};
      expect(
        await creditOf(tester),
        'From LRCLIB; not fitted here: the fit made on another device is '
        'for another upload of this song',
      );
    });

    testWidgets('a fit made here for other words says so', (tester) async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(otherText));
      expect(
        await creditOf(tester),
        'From LRCLIB; not fitted here: the kept fit is for other words',
      );
    });

    testWidgets('another copy of the recording', (tester) async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(lrclibText));
      storedBytes = 5000000;
      fromElsewhere = {'1_0|lrclib'};
      expect(
        await creditOf(tester),
        'From LRCLIB; not fitted here: the fit made on another device is '
        'for another copy of the recording',
      );
    });

    testWidgets('no fit: the credit line stays as it was', (tester) async {
      expect(await creditOf(tester), 'From LRCLIB');
    });

    Future<LyricsController> openChooser(WidgetTester tester) async {
      final lyrics = controller()..show(song);
      await tester.runAsync(pumpEventQueue);
      await pump(
        tester,
        LyricsChoicesPage(
          lyrics: lyrics,
          current: () => song,
          currentStream: songs.stream,
          position: () => Duration.zero,
          positions: () => null,
          seek: (_) async {},
          onUsed: () {},
        ),
      );
      return lyrics;
    }

    testWidgets('the chooser tags a fitted row, so it can be found', (
      tester,
    ) async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(lrclibText));
      await openChooser(tester);
      final row = find.byKey(const ValueKey('lyrics-choice-lrclib'));
      expect(
        find.descendant(of: row, matching: find.text('fitted')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('lyrics-no-fit-note')), findsNothing);
    });

    testWidgets('the chooser tags a fit that does not hold here', (
      tester,
    ) async {
      store.saveLyricsFit('1_0', 'lrclib', fitOf(otherText));
      fromElsewhere = {'1_0|lrclib'};
      await openChooser(tester);
      final row = find.byKey(const ValueKey('lyrics-choice-lrclib'));
      expect(
        find.descendant(of: row, matching: find.text('not fitted here')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('lyrics-no-fit-note')), findsNothing);
    });

    testWidgets('the chooser says when no fit of the song is on this device', (
      tester,
    ) async {
      await openChooser(tester);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('lyrics-no-fit-note')))
            .data,
        'No fit of these lyrics to the recording is on this device.',
      );
      final row = find.byKey(const ValueKey('lyrics-choice-lrclib'));
      expect(
        find.descendant(of: row, matching: find.text('not fitted here')),
        findsNothing,
      );
    });
  });
}

NewTrack song_(String key) => song(key, 'Артист', 'Песня');
