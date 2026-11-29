// Plan 11 D1b and the Timing choice of D2a: what Automatic, Fit again and
// Own times do for a song (planKaraoke), what the source knows of a kept
// fit (karaokeSourceOf), the export's fit step through the real fitter
// (karaokeFitFirst: called once, the fit kept for the Lyrics place, a
// failure falls back to the lines asked for), and the dialog's Timing row.
// The words are made up.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fit_model.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_fitter.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';
import 'package:ownsemble/ui/karaoke_dialog.dart';
import 'package:ownsemble/ui/lyrics_page.dart' show lyricsLeadMs;
import 'package:ownsemble/ui/theme.dart';

const _track = Track(
  id: 5,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист',
  title: 'Песня',
  durationSec: 180,
  sourceKey: '1_2',
);

class StoredOnlySource implements OutsideLyricsSource {
  StoredOnlySource(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

/// LRCLIB-like lyrics: timed lines, no word times.
const _lrclib = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Первая строка', startMs: 10000, endMs: 12000),
    LyricLine('Вторая строка', startMs: 20000, endMs: 23000),
    LyricLine('Third line here', startMs: 30000, endMs: 33000),
  ],
);

/// A fit placing every line 1 s later with its words.
RecordingFit _fitResult(List<LyricLine> lines, {double sure = 0.9}) =>
    RecordingFit(
      lines: {
        for (final (i, line) in lines.indexed)
          i: FitLine(
            line.startMs! + 1000,
            sure: true,
            words: [
              WordTime(line.startMs! + 1000, line.startMs! + 1500),
              WordTime(line.startMs! + 1600, line.startMs! + 2400),
            ],
          ),
      },
      sureShare: sure,
      audioSeconds: 180,
      elapsedMs: 5,
    );

KaraokeLines _linesOf(List<LyricLine> lines) => KaraokeLines.of(lines);

void main() {
  group('planKaraoke', () {
    KaraokeSource source({
      List<LyricLine>? lines,
      bool heard = false,
      Lyrics? fitLyrics,
      bool fitted = false,
      bool fitWords = false,
      bool noMatch = false,
      List<LyricLine>? own,
      bool otherVersion = false,
      bool quick = false,
    }) => KaraokeSource(
      key: '1_2',
      lyrics: lines == null ? null : Lyrics(source: 'lrclib', lines: lines),
      shiftMs: 40,
      lines: lines == null ? null : _linesOf(lines),
      heardWords: heard,
      fitLyrics: fitLyrics,
      fitted: fitted,
      fitWords: fitWords,
      noMatch: noMatch,
      ownLines: own,
      ownShiftMs: -300,
      otherVersion: otherVersion,
      quickFit: quick,
    );

    const worded = [
      LyricLine(
        'one two',
        startMs: 1000,
        words: [WordTime(1000, 1400), WordTime(1500, 1900)],
      ),
    ];

    test('Automatic: heard words, a fit with words and own word times are '
        'used as shown', () {
      for (final (made, says) in [
        (source(lines: worded, heard: true), 'the app heard'),
        (
          source(
            lines: worded,
            fitted: true,
            fitWords: true,
            fitLyrics: _lrclib,
          ),
          "this recording's fit of the words",
        ),
        (source(lines: worded, fitLyrics: _lrclib), 'own word times'),
      ]) {
        final plan = planKaraoke(made, KaraokeTiming.automatic, seconds: 180);
        expect(plan.fitFirst, isFalse);
        expect(plan.lines, worded);
        expect(plan.shiftMs, 40);
        expect(plan.explain, contains(says));
      }
    });

    test('Automatic: lines without word times are fitted first, the time '
        'said; the lines shown stay as the fallback', () {
      final plan = planKaraoke(
        source(lines: _lrclib.lines, fitLyrics: _lrclib),
        KaraokeTiming.automatic,
        seconds: 180,
      );
      expect(plan.fitFirst, isTrue);
      expect(plan.lines, _lrclib.lines);
      expect(plan.shiftMs, 40);
      expect(
        plan.explain,
        'Fits the words to this recording first (about 35 s), then makes '
        'the video.',
      );
      final quick = planKaraoke(
        source(lines: _lrclib.lines, fitLyrics: _lrclib, quick: true),
        KaraokeTiming.automatic,
        seconds: 180,
      );
      expect(quick.explain, contains('(about 3 s)'));
      // An old fit of the lines without word times is made again.
      expect(
        planKaraoke(
          source(lines: _lrclib.lines, fitLyrics: _lrclib, fitted: true),
          KaraokeTiming.automatic,
          seconds: 180,
        ).fitFirst,
        isTrue,
      );
    });

    test('Automatic: not fitted again when a fit found no match, or when '
        'the words cannot be fitted', () {
      final noMatch = planKaraoke(
        source(lines: _lrclib.lines, fitLyrics: _lrclib, noMatch: true),
        KaraokeTiming.automatic,
        seconds: 180,
      );
      expect(noMatch.fitFirst, isFalse);
      expect(noMatch.lines, _lrclib.lines);
      expect(noMatch.explain, contains('do not match this recording'));
      final cannot = planKaraoke(
        source(lines: _lrclib.lines),
        KaraokeTiming.automatic,
        seconds: 180,
      );
      expect(cannot.fitFirst, isFalse);
      expect(cannot.explain, contains('cannot be fitted'));
    });

    test('Automatic: plain words are fitted first, with no fallback lines', () {
      const plain = Lyrics(
        source: 'genius',
        lines: [LyricLine('Первая строка'), LyricLine('Вторая строка')],
      );
      final plan = planKaraoke(
        source(fitLyrics: plain),
        KaraokeTiming.automatic,
        seconds: 180,
      );
      expect(plan.possible, isTrue);
      expect(plan.fitFirst, isTrue);
      expect(plan.lines, isEmpty);
      // Nothing to fit and no lines: not possible (the words are heard
      // first instead).
      expect(
        planKaraoke(source(), KaraokeTiming.automatic, seconds: 180).possible,
        isFalse,
      );
    });

    test('Fit again: always fits when the lyrics can be fitted', () {
      final plan = planKaraoke(
        source(lines: worded, fitted: true, fitWords: true, fitLyrics: _lrclib),
        KaraokeTiming.fitAgain,
        seconds: 180,
      );
      expect(plan.fitFirst, isTrue);
      expect(plan.explain, contains('again'));
      final heard = planKaraoke(
        source(lines: worded, heard: true),
        KaraokeTiming.fitAgain,
        seconds: 180,
      );
      expect(heard.possible, isFalse);
      expect(heard.explain, contains('heard words'));
    });

    test("Own times: the lyrics' own lines and offset, never a fit", () {
      final plan = planKaraoke(
        source(
          lines: worded,
          fitted: true,
          fitWords: true,
          fitLyrics: _lrclib,
          own: _lrclib.lines,
        ),
        KaraokeTiming.ownTimes,
        seconds: 180,
      );
      expect(plan.fitFirst, isFalse);
      expect(plan.lines, _lrclib.lines);
      expect(plan.shiftMs, -300);
      final other = planKaraoke(
        source(lines: worded, otherVersion: true, fitLyrics: _lrclib),
        KaraokeTiming.ownTimes,
        seconds: 180,
      );
      expect(other.possible, isFalse);
      expect(other.explain, contains("another version's"));
    });
  });

  group('the source and the fit step', () {
    late Directory dir;
    late Map<String, StoredLyrics> stored;
    late LyricsController lyrics;
    late List<String> steps;
    late RecordingFit Function(List<LyricLine> lines) result;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('karaoke_timing_');
      stored = {
        'lrclib:1_2': (
          lyrics: _lrclib,
          md5: null,
          fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
          meta: null,
        ),
      };
      lyrics = LyricsController(
        load: (source, ref) => stored['$source:$ref'],
        save: (source, ref, lyrics, {md5, meta}) {},
        routeOf: (track) =>
            (key: track.sourceKey!, accessKey: null, call: null),
        sources: [StoredOnlySource('lrclib')],
      );
      steps = [];
      result = _fitResult;
    });
    tearDown(() => dir.deleteSync(recursive: true));

    LyricsFitter fitter({bool modelThere = true}) {
      final model = File('${dir.path}/m.onnx');
      if (modelThere) model.writeAsBytesSync([1, 2, 3]);
      return LyricsFitter(
          lyrics: lyrics,
          modelFile: model,
          model: ModelFile(
            url: Uri.parse('http://localhost/m'),
            bytes: 3,
            sha256: '',
            fileName: 'm.onnx',
          ),
          downloadModelTo: (onProgress, stop) async {
            steps.add('download');
            onProgress(3, 3);
            model.writeAsBytesSync([1, 2, 3]);
          },
          audioOf: (track, onProgress) async {
            steps.add('audio');
            return '${dir.path}/song.mp3';
          },
          fit: (key, path, lines, onProgress) async {
            steps.add('fit $key');
            onProgress(1, 2);
            return result(lines);
          },
          hasCachedOutput: (key) => false,
        )
        ..busyElsewhere = () {
          steps.add('asked busy');
          return 'A karaoke video is being made; fit after it.';
        };
    }

    Future<void> showLrclib() async {
      lyrics.show(_track);
      await Future<void>.delayed(Duration.zero);
      expect(lyrics.state, isA<LyricsShown>());
    }

    test(
      'LRCLIB lines not fitted: fittable, own lines, the fit model size',
      () async {
        await showLrclib();
        final source = karaokeSourceOf(
          lyrics,
          fitter: fitter(modelThere: false),
        )!;
        expect(source.ready, isTrue);
        expect(source.fitLyrics, _lrclib);
        expect(source.fitted, isFalse);
        expect(source.ownLines, _lrclib.lines);
        expect(source.ownShiftMs, -lyricsLeadMs);
        expect(source.fitShiftMs, -lyricsLeadMs);
        expect(source.fitModelMegabytes, 0); // 3 bytes round down to 0 MB
        expect(
          planKaraoke(source, KaraokeTiming.automatic, seconds: 180).fitFirst,
          isTrue,
        );
        // Without a fitter nothing is fittable.
        expect(karaokeSourceOf(lyrics)!.fitLyrics, isNull);
      },
    );

    test('the fit step: run once on the saved file, kept for the Lyrics '
        'place, lines with word times and the fit offset', () async {
      File('${dir.path}/song.mp3').writeAsBytesSync([1, 2, 3, 4]);
      await showLrclib();
      final fits = fitter();
      final source = karaokeSourceOf(lyrics, fitter: fits)!;
      final stages = <KaraokeStage>[];
      final fitted = await karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        stages.add,
        DownloadStop(),
      );
      // Not asked whether another job is busy: the export is that job.
      expect(steps, ['fit 1_2']);
      expect(fitted.note, isNull);
      expect(fitted.shiftMs, -lyricsLeadMs);
      expect(fitted.lines!.map((line) => line.startMs), [11000, 21000, 31000]);
      expect(fitted.lines!.first.words, hasLength(2));
      expect(stages.whereType<KaraokeFitting>(), isNotEmpty);
      // The Lyrics place shows the fit now, with its word times.
      expect(lyrics.isFitted(_lrclib), isTrue);
      expect(lyrics.fitFor(_lrclib)!.hasWords, isTrue);
      expect(lyrics.fitFor(_lrclib)!.audioBytes, 4);
      // And Automatic uses it from now on.
      final after = karaokeSourceOf(lyrics, fitter: fits)!;
      expect(after.fitted && after.fitWords, isTrue);
      expect(
        planKaraoke(after, KaraokeTiming.automatic, seconds: 180).fitFirst,
        isFalse,
      );
    });

    test('the fit model is downloaded first when missing', () async {
      File('${dir.path}/song.mp3').writeAsBytesSync([1, 2]);
      await showLrclib();
      final fits = fitter(modelThere: false);
      final source = karaokeSourceOf(lyrics, fitter: fits)!;
      final stages = <KaraokeStage>[];
      final fitted = await karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        stages.add,
        DownloadStop(),
      );
      expect(steps, ['download', 'fit 1_2']);
      expect(fitted.lines, isNotNull);
      expect(
        stages.whereType<KaraokeDownloading>().map((stage) => stage.part),
        contains(KaraokePart.fitModel),
      );
    });

    test('a fit that finds no match: the note, no lines, the no-match '
        'kept so Automatic does not fit again', () async {
      File('${dir.path}/song.mp3').writeAsBytesSync([1, 2]);
      result = (lines) => _fitResult(lines, sure: 0.2);
      await showLrclib();
      final fits = fitter();
      final source = karaokeSourceOf(lyrics, fitter: fits)!;
      final fitted = await karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        (_) {},
        DownloadStop(),
      );
      expect(fitted.lines, isNull);
      expect(fitted.note, 'The words did not match this recording.');
      final after = karaokeSourceOf(lyrics, fitter: fits)!;
      expect(after.noMatch, isTrue);
      expect(
        planKaraoke(after, KaraokeTiming.automatic, seconds: 180).fitFirst,
        isFalse,
      );
    });

    test('a fit again that finds no match keeps the older fit of the lines '
        'and its offset (review finding)', () async {
      File('${dir.path}/song.mp3').writeAsBytesSync([1, 2]);
      await showLrclib();
      // A fit kept before word times: Automatic fits again for them.
      lyrics.keepFit(
        '1_2',
        'lrclib',
        StoredFit(
          lyricsHash: lyricsHashOf(_lrclib),
          audioBytes: 2,
          starts: const [10500, 20500, 30500],
          sureShare: 0.9,
          fittedAtMs: 1,
        ),
      );
      lyrics.setOffset('lrclib', 500);
      result = (lines) => _fitResult(lines, sure: 0.2);
      final fits = fitter();
      final source = karaokeSourceOf(lyrics, fitter: fits)!;
      expect(source.fitted, isTrue);
      expect(source.fitWords, isFalse);
      expect(source.fitShiftMs, 500 - lyricsLeadMs);
      expect(
        planKaraoke(source, KaraokeTiming.automatic, seconds: 180).fitFirst,
        isTrue,
      );
      final fitted = await karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        (_) {},
        DownloadStop(),
      );
      expect(fitted.lines, isNull);
      expect(steps, ['fit 1_2']);
      expect(lyrics.isFitted(_lrclib), isTrue);
      expect(lyrics.fitFor(_lrclib)!.starts, [10500, 20500, 30500]);
      expect(lyrics.offsetOf('lrclib'), 500);
    });

    test('a fit already running: refused with a note, nothing kept', () async {
      File('${dir.path}/song.mp3').writeAsBytesSync([1, 2]);
      await showLrclib();
      final fits = fitter();
      final source = karaokeSourceOf(lyrics, fitter: fits)!;
      final first = karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        (_) {},
        DownloadStop(),
      );
      final second = await karaokeFitFirst(fits, _track, source)(
        '${dir.path}/song.mp3',
        (_) {},
        DownloadStop(),
      );
      expect(second.lines, isNull);
      expect(second.note, contains('Another fit is running'));
      expect((await first).lines, isNotNull);
      expect(steps, ['fit 1_2']);
    });

    test(
      'the fit runs after the song moved on: kept for its own upload',
      () async {
        File('${dir.path}/song.mp3').writeAsBytesSync([1, 2]);
        await showLrclib();
        final fits = fitter();
        final source = karaokeSourceOf(lyrics, fitter: fits)!;
        lyrics.show(
          const Track(
            id: 6,
            sourceId: 1,
            source: TrackSource.vk,
            artist: 'B',
            title: 'Other',
            durationSec: 100,
            sourceKey: '1_3',
          ),
        );
        final fitted = await karaokeFitFirst(fits, _track, source)(
          '${dir.path}/song.mp3',
          (_) {},
          DownloadStop(),
        );
        expect(fitted.lines, isNotNull);
        await showLrclib();
        expect(lyrics.isFitted(_lrclib), isTrue);
      },
    );
  });

  group('dialog Timing row', () {
    String textOf(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(ValueKey(key))).data!;

    Future<KaraokeChoice?> Function() open(
      WidgetTester tester,
      KaraokeSource source,
    ) {
      final exports = KaraokeExports(
        exporter: KaraokeExporter(
          toolReady: () => true,
          downloadTool: (onProgress, stop) async {},
          ffmpegPath: () => 'ffmpeg.exe',
          audioOf: (track, onProgress) async => 'song.mp3',
          routeKeyOf: (track) => track.sourceKey,
          decode: (audioPath, outPath) async {},
          background: (cover, shape) async => Uint8List(0),
          measure: (text, size) => text.length * size / 2,
          scratchRoot: () => Directory.systemTemp,
          outputFolder: () => Directory(r'C:\Videos\Ownsemble'),
        ),
        outputFolder: () => Directory(r'C:\Videos\Ownsemble'),
      );
      KaraokeChoice? result;
      return () async {
        tester.view.physicalSize = const Size(1000, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(OwnColors.dark),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async => result = await showKaraokeDialog(
                    context,
                    track: _track,
                    source: source,
                    exports: exports,
                    canHear: true,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        return result;
      };
    }

    KaraokeSource lrclibSource({int fitMb = 0}) => KaraokeSource(
      key: '1_2',
      lyrics: _lrclib,
      shiftMs: -lyricsLeadMs,
      label: 'LRCLIB',
      timing: 'their own timing',
      lines: _linesOf(_lrclib.lines),
      fitLyrics: _lrclib,
      ownLines: _lrclib.lines,
      ownShiftMs: -lyricsLeadMs,
      fitModelMegabytes: fitMb,
    );

    testWidgets('Automatic says it fits first; the fit model download and '
        'licence are named; the choice comes back', (tester) async {
      await open(tester, lrclibSource(fitMb: 355))();
      expect(
        textOf(tester, 'karaoke-timing-says'),
        'Fits the words to this recording first (about 35 s), then makes '
        'the video.',
      );
      expect(find.textContaining('the fit model (355 MB)'), findsNothing);
      expect(find.textContaining('(355 MB)'), findsOne);
      expect(find.textContaining('MMS_FA'), findsOne);
      // The guessed-lines note is left out: the fit times the words.
      expect(find.textContaining('each line lights whole'), findsNothing);
      await tester.tap(find.text('Own times'));
      await tester.pumpAndSettle();
      expect(
        textOf(tester, 'karaoke-timing-says'),
        "Uses the lyrics' own timing, never a fit.",
      );
      expect(find.textContaining('MMS_FA'), findsNothing);
      expect(find.textContaining('each line lights whole'), findsOne);
      await tester.tap(find.text('Fit again'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'karaoke-timing-says'), contains('again'));
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
    });

    testWidgets('the chosen timing comes back with the choice', (tester) async {
      KaraokeChoice? picked;
      final exports = KaraokeExports(
        exporter: KaraokeExporter(
          toolReady: () => true,
          downloadTool: (onProgress, stop) async {},
          ffmpegPath: () => 'ffmpeg.exe',
          audioOf: (track, onProgress) async => 'song.mp3',
          routeKeyOf: (track) => track.sourceKey,
          decode: (audioPath, outPath) async {},
          background: (cover, shape) async => Uint8List(0),
          measure: (text, size) => text.length * size / 2,
          scratchRoot: () => Directory.systemTemp,
          outputFolder: () => Directory(r'C:\Videos\Ownsemble'),
        ),
        outputFolder: () => Directory(r'C:\Videos\Ownsemble'),
      );
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => picked = await showKaraokeDialog(
                  context,
                  track: _track,
                  source: lrclibSource(),
                  exports: exports,
                  canHear: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Own times'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      expect(picked?.timing, KaraokeTiming.ownTimes);
      expect(picked?.hearFirst, isFalse);
    });

    testWidgets('heard words: Fit again and its explanation are off', (
      tester,
    ) async {
      await open(
        tester,
        KaraokeSource(
          key: '1_2',
          lyrics: Lyrics(source: 'heard', lines: _lrclib.lines),
          label: 'Heard by the app',
          timing: 'times heard by the app',
          lines: _linesOf(_lrclib.lines),
          heardWords: true,
          ownLines: _lrclib.lines,
        ),
      )();
      expect(
        textOf(tester, 'karaoke-timing-says'),
        'Uses the times the app heard in this song.',
      );
      final fitAgain = tester
          .widget<SegmentedButton<KaraokeTiming>>(
            find.byKey(const ValueKey('karaoke-timing')),
          )
          .segments
          .firstWhere((segment) => segment.value == KaraokeTiming.fitAgain);
      expect(fitAgain.enabled, isFalse);
    });

    testWidgets('plain words a fit found not to match: hear first', (
      tester,
    ) async {
      const plain = Lyrics(
        source: 'genius',
        lines: [LyricLine('Первая строка'), LyricLine('Вторая строка')],
      );
      await open(
        tester,
        const KaraokeSource(
          key: '1_2',
          label: 'Genius',
          timing: 'words only, no timing',
          reason: 'These lyrics have no timing.',
          hearable: true,
          fitLyrics: plain,
          noMatch: true,
        ),
      )();
      expect(
        textOf(tester, 'karaoke-timing-says'),
        contains('do not match this recording'),
      );
      expect(find.text('Hear the words, then make it'), findsOne);
      await tester.tap(find.text('Fit again'));
      await tester.pumpAndSettle();
      expect(find.text('Make the video'), findsOne);
    });

    testWidgets('no lines and nothing to fit: no Timing row, hear first', (
      tester,
    ) async {
      await open(
        tester,
        const KaraokeSource(
          key: '1_2',
          reason: 'No timed lyrics were found for this song.',
          hearable: true,
        ),
      )();
      expect(find.byKey(const ValueKey('karaoke-timing')), findsNothing);
      expect(find.text('Hear the words, then make it'), findsOne);
    });
  });
}
