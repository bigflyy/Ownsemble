// Plan 11 D2/D3: the karaoke export in the app. The queue of exports (one
// at a time, waits for another heavy job, Stop drops what waits), the
// lines a video is made of (karaokeSourceOf), the dialog's choices and
// notes, and the status bar row. The exporter itself is faked here; its
// own tests are karaoke_export_test.dart.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/instrumental_job.dart' show VoiceRemover;
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/ui/karaoke_dialog.dart';
import 'package:ownsemble/ui/karaoke_status.dart';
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

KaraokeRequest _request(String title, {int videos = 1}) => KaraokeRequest(
  track: Track(
    id: title.hashCode,
    sourceId: 1,
    source: TrackSource.vk,
    artist: 'A',
    title: title,
    durationSec: 180,
    sourceKey: '1_$title',
  ),
  key: '1_$title',
  lines: const [LyricLine('one', startMs: 1000, endMs: 2000)],
  shiftMs: 0,
  shapes: videos == 2
      ? const [KaraokeShape.landscape, KaraokeShape.vertical]
      : const [KaraokeShape.landscape],
  voices: const [KaraokeVoice.withVoice],
);

/// An exporter whose exports end when the test says so.
class FakeExporter extends KaraokeExporter {
  FakeExporter({
    bool removeVoice = true,
    bool tool = false,
    bool gpuAddOnMissing = false,
  }) : super(
         toolReady: () => tool,
         downloadTool: (onProgress, stop) async {},
         ffmpegPath: () => 'ffmpeg.exe',
         audioOf: (track, onProgress) async => 'song.mp3',
         routeKeyOf: (track) => track.sourceKey,
         decode: (audioPath, outPath) async {},
         background: (cover, shape) async => Uint8List(0),
         measure: (text, size) => text.length * size / 2,
         scratchRoot: () => Directory.systemTemp,
         outputFolder: () => Directory(r'C:\Videos\Ownsemble'),
         separatorReady: removeVoice ? () => false : null,
         downloadSeparator: removeVoice ? (onProgress, stop) async {} : null,
         separate: removeVoice
             ? (audio, out, onProgress, stop, remover) async {}
             : null,
         gpuAddOnMissing: () => gpuAddOnMissing,
         downloadGpuAddOn: (onProgress, stop) async {},
       );

  final started = <KaraokeRequest>[];
  final _ends = <Completer<KaraokeOutcome>>[];
  KaraokeJob? _fakeJob;
  var stops = 0;

  @override
  KaraokeJob? get job => _fakeJob;

  @override
  Future<KaraokeOutcome> export(KaraokeRequest request) async {
    started.add(request);
    _fakeJob = KaraokeJob(request, const KaraokeSaving(0));
    notifyListeners();
    final end = Completer<KaraokeOutcome>();
    _ends.add(end);
    final outcome = await end.future;
    _fakeJob = null;
    notifyListeners();
    return outcome;
  }

  /// Moves the export going on to [stage].
  void move(KaraokeStage stage) {
    _fakeJob!.stage = stage;
    notifyListeners();
  }

  void end(KaraokeOutcome outcome) => _ends.removeAt(0).complete(outcome);

  @override
  void stop() {
    stops++;
    if (_fakeJob != null) {
      _fakeJob!.stage = const KaraokeStopping();
      notifyListeners();
    }
  }
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  test('downloads are listed with commas and one "and"', () {
    expect(karaokeDownloadList([('a', 1)]), 'a (1 MB)');
    expect(karaokeDownloadList([('a', 1), ('b', 2)]), 'a (1 MB) and b (2 MB)');
    expect(
      karaokeDownloadList([('a', 1), ('b', 2), ('c', 3)]),
      'a (1 MB), b (2 MB) and c (3 MB)',
    );
  });

  group('KaraokeExports', () {
    test(
      'one at a time: the second waits and starts after the first',
      () async {
        final fake = FakeExporter();
        final exports = KaraokeExports(
          exporter: fake,
          outputFolder: fake.outputFolder,
        );
        exports
          ..add(_request('a'))
          ..add(_request('b'));
        await _flush();
        expect(fake.started.map((r) => r.track.title), ['a']);
        expect(exports.waiting.single.track.title, 'b');
        fake.end(const KaraokeDone([]));
        await _flush();
        await _flush();
        expect(fake.started.map((r) => r.track.title), ['a', 'b']);
        expect(exports.waiting, isEmpty);
        expect(exports.last!.request.track.title, 'a');
      },
    );

    test('waits while another heavy job runs, starts on recheck', () async {
      final fake = FakeExporter();
      String? busy = 'the words of a song are being heard';
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        busyElsewhere: () => busy,
      )..add(_request('a'));
      await _flush();
      expect(fake.started, isEmpty);
      expect(exports.busy, isTrue);
      expect(exports.waitingFor, busy);
      exports.recheck();
      await _flush();
      expect(fake.started, isEmpty);
      busy = null;
      exports.recheck();
      await _flush();
      expect(fake.started.single.track.title, 'a');
    });

    test('a waiting request is made again when it starts (plan 11 F1); '
        'null keeps it as asked', () async {
      final fake = FakeExporter();
      final again = _request('a again');
      var rereads = 0;
      final asked = _request('a');
      final exports =
          KaraokeExports(exporter: fake, outputFolder: fake.outputFolder)
            ..add(_request('first'))
            ..add(
              KaraokeRequest(
                track: asked.track,
                key: asked.key,
                lines: asked.lines,
                shiftMs: 0,
                shapes: asked.shapes,
                voices: asked.voices,
                reread: () {
                  rereads++;
                  return again;
                },
              ),
            )
            ..add(
              KaraokeRequest(
                track: asked.track,
                key: asked.key,
                lines: asked.lines,
                shiftMs: 0,
                shapes: asked.shapes,
                voices: asked.voices,
                reread: () => null,
              ),
            );
      await _flush();
      // Not read again while it waits.
      expect(rereads, 0);
      fake.end(const KaraokeStoppedOutcome([]));
      await _flush();
      await _flush();
      expect(rereads, 1);
      expect(identical(fake.started[1], again), isTrue);
      fake.end(const KaraokeStoppedOutcome([]));
      await _flush();
      await _flush();
      expect(fake.started[2].track.title, 'a');
      expect(fake.started[2].reread, isNotNull);
      exports.stop();
    });

    test('Stop stops the export going on and drops the waiting ones', () async {
      final fake = FakeExporter();
      final exports =
          KaraokeExports(exporter: fake, outputFolder: fake.outputFolder)
            ..add(_request('a'))
            ..add(_request('b'));
      await _flush();
      exports.stop();
      expect(fake.stops, 1);
      expect(exports.waiting, isEmpty);
      fake.end(const KaraokeStoppedOutcome([]));
      await _flush();
      await _flush();
      expect(fake.started.length, 1);
      expect(exports.last!.outcome, isA<KaraokeStoppedOutcome>());
      exports.dismiss();
      expect(exports.last, isNull);
    });

    test('Stop while only waiting drops them without stopping anything', () {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        busyElsewhere: () => 'busy',
      )..add(_request('a'));
      exports.stop();
      expect(fake.stops, 0);
      expect(exports.busy, isFalse);
    });

    test('estimate: render per video, the voice taken out once', () {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      expect(
        exports.estimateSeconds(seconds: 200, videos: 1, withoutVoice: false),
        75,
      );
      expect(
        exports.estimateSeconds(seconds: 200, videos: 4, withoutVoice: true),
        485,
      );
      expect(karaokeTimeText(59), 'under a minute');
      expect(karaokeTimeText(485), 'about 8 min');
    });
  });

  group('karaokeSourceOf', () {
    late Map<String, StoredLyrics> stored;
    late Map<String, HeardLyrics> heard;
    late LyricsController lyrics;

    setUp(() {
      stored = {};
      heard = {};
      lyrics = LyricsController(
        load: (source, ref) => stored['$source:$ref'],
        save: (source, ref, lyrics, {md5, meta}) {},
        loadHeard: (ref) => heard[ref],
        routeOf: (track) =>
            (key: track.sourceKey!, accessKey: null, call: null),
      );
    });

    StoredLyrics keep(Lyrics value) => (
      lyrics: value,
      md5: null,
      fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
      meta: null,
    );

    test('timed lyrics on show: their lines, offset minus the lead', () {
      stored['vk:1_2'] = keep(
        const Lyrics(
          source: 'vk',
          lines: [
            LyricLine('first', startMs: 1000, endMs: 2000),
            LyricLine('second', startMs: 3000, endMs: 4000),
          ],
        ),
      );
      lyrics.show(_track);
      final source = karaokeSourceOf(lyrics)!;
      expect(source.ready, isTrue);
      expect(source.key, '1_2');
      expect(source.label, 'VK');
      expect(source.timing, 'their own timing');
      expect(source.shiftMs, -lyricsLeadMs);
      expect(source.lines!.lines.length, 2);
      expect(source.lines!.guessedLines, 2);
    });

    test('nothing found: not ready, with the reason', () {
      // VK answered: no lyrics; no other sources.
      stored['vk:1_2'] = (
        lyrics: null,
        md5: null,
        fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
        meta: null,
      );
      lyrics.show(_track);
      final source = karaokeSourceOf(lyrics)!;
      expect(source.ready, isFalse);
      expect(source.reason, 'No timed lyrics were found for this song.');
      expect(source.hearable, isTrue);
    });

    test('lyrics still asked: not ready, nothing heard instead', () {
      lyrics = LyricsController(
        load: (source, ref) => null,
        save: (source, ref, lyrics, {md5, meta}) {},
        // A source that never answers: the place stays loading.
        routeOf: (track) => (
          key: track.sourceKey!,
          accessKey: null,
          call: (method, params) => Completer<Object?>().future,
        ),
      );
      lyrics.show(_track);
      final source = karaokeSourceOf(lyrics)!;
      expect(lyrics.state, isA<LyricsLoading>());
      expect(source.ready, isFalse);
      expect(source.hearable, isFalse);
      expect(source.reason, contains('still being looked for'));
    });

    test('no song shown: null', () {
      expect(karaokeSourceOf(lyrics), isNull);
    });
  });

  group('dialog', () {
    KaraokeSource readySource({int guessed = 0}) {
      final lyricLines = [
        for (var i = 0; i < 4; i++)
          LyricLine(
            'line $i',
            startMs: i * 2000,
            endMs: i * 2000 + 1500,
            words: i < guessed
                ? null
                : [
                    WordTime(i * 2000, i * 2000 + 700),
                    WordTime(i * 2000 + 800, i * 2000 + 1500),
                  ],
          ),
      ];
      final lines = KaraokeLines.of(lyricLines);
      return KaraokeSource(
        key: '1_2',
        lyrics: Lyrics(source: 'lrclib', lines: lyricLines),
        label: 'LRCLIB',
        timing: 'fitted to this recording',
        lines: lines,
      );
    }

    Future<KaraokeChoice?> Function() open(
      WidgetTester tester, {
      required KaraokeSource source,
      required KaraokeExports exports,
      bool canHear = true,
      String? Function()? hearBlocked,
    }) {
      KaraokeChoice? result;
      var closed = false;
      return () async {
        tester.view.physicalSize = const Size(1000, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(OwnColors.dark),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await showKaraokeDialog(
                      context,
                      track: _track,
                      source: source,
                      exports: exports,
                      canHear: canHear,
                      hearBlocked: hearBlocked,
                      songStored: false,
                    );
                    closed = true;
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        return closed ? result : null;
      };
    }

    String textOf(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(ValueKey(key))).data!;

    testWidgets('both shapes and both voices make 4 videos', (tester) async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        toolMegabytes: 10,
        separatorMegabytes: 59,
      );
      KaraokeChoice? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => picked = await showKaraokeDialog(
                  context,
                  track: _track,
                  source: readySource(guessed: 1),
                  exports: exports,
                  canHear: true,
                  songStored: false,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'karaoke-song'), 'Артист - Песня');
      expect(
        textOf(tester, 'karaoke-lyrics'),
        'Lyrics: LRCLIB, fitted to this recording',
      );
      expect(find.textContaining('1 of 4 lines have no word times'), findsOne);
      expect(find.textContaining('The song is saved first'), findsOne);
      expect(
        find.textContaining('downloads the video maker once (10 MB)'),
        findsOne,
      );
      expect(find.text('Make the video'), findsOne);
      await tester.tap(find.text('Both').first);
      await tester.pump();
      await tester.tap(find.text('Both').last);
      await tester.pump();
      expect(find.text('Make 4 videos'), findsOne);
      // The voice remover's download shows once a no-voice video is asked.
      expect(find.textContaining('downloads 69 MB once'), findsOne);
      // Four renders (0.35 s a second of song each) outweigh the voice
      // on the CPU (1 s a second); one landscape no-voice video does not.
      expect(
        find.textContaining('most of it taking the voice out'),
        findsNothing,
      );
      await tester.tap(find.text('Landscape'));
      await tester.pump();
      await tester.tap(find.text('No voice'));
      await tester.pump();
      expect(find.textContaining('most of it taking the voice out'), findsOne);
      await tester.tap(find.text('Both').first);
      await tester.pump();
      await tester.tap(find.text('Both').last);
      await tester.pump();
      await tester.tap(find.text('Whole line'));
      await tester.pump();
      // Whole line: guessed word times do not matter.
      expect(find.textContaining('have no word times'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      expect(picked!.shapes, KaraokeShape.values);
      expect(picked!.voices, KaraokeVoice.values);
      expect(picked!.wholeLine, isTrue);
      expect(picked!.hearFirst, isFalse);
    });

    testWidgets('on the GPU: its add-on downloads, the voice is quick', (
      tester,
    ) async {
      final fake = FakeExporter(tool: true, gpuAddOnMissing: true);
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        separatorMegabytes: 59,
        gpuAddOnMegabytes: 81,
        separatesOnGpu: () => true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showKaraokeDialog(
                  context,
                  track: _track,
                  source: readySource(),
                  exports: exports,
                  canHear: true,
                  songStored: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      // The dialog opens with the last choice; with the voice: no add-on.
      await tester.tap(find.text('With voice'));
      await tester.pump();
      expect(find.textContaining('GPU add-on'), findsNothing);
      await tester.tap(find.text('No voice'));
      await tester.pump();
      expect(find.textContaining('downloads 140 MB once'), findsOne);
      expect(find.textContaining('The GPU add-on is ONNX Runtime'), findsOne);
      expect(
        find.textContaining('most of it taking the voice out'),
        findsNothing,
      );
    });

    // Plan 11 D1e: the Voice remover row (user 2026-11-29: "a choice in
    // the export dialog and, if possible, a time estimate").
    testWidgets('Voice remover: Best and Fast with their times, Best first; '
        "Best's model in the downloads and its licence line", (tester) async {
      lastKaraokeRemover = VoiceRemover.best;
      final fake = FakeExporter(tool: true);
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        separatorMegabytes: 59,
        bestMegabytes: 948,
        separatesOnGpu: () => true,
        bestUnavailable: () => null,
      );
      KaraokeChoice? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => picked = await showKaraokeDialog(
                  context,
                  track: _track,
                  source: readySource(),
                  exports: exports,
                  canHear: true,
                  songStored: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('With voice'));
      await tester.pump();
      // With the voice only: nothing to take out, no row.
      expect(find.byKey(const ValueKey('karaoke-remover')), findsNothing);
      await tester.tap(find.text('No voice'));
      await tester.pump();
      // One shape (an earlier test may have left Both).
      await tester.tap(find.text('Landscape'));
      await tester.pump();
      expect(find.byKey(const ValueKey('karaoke-remover')), findsOne);
      // 180 s of song: Best 0.4 s a second, Fast on the GPU 0.1.
      expect(
        textOf(tester, 'karaoke-remover-says'),
        'Best takes the voice out more cleanly: about 1 min 10 s for this '
        'song. Fast: about 20 s, with a little more voice left.',
      );
      expect(
        find.textContaining(
          'downloads 1007 MB once: the Best voice remover (948 MB) and the '
          'Fast voice remover (59 MB)',
        ),
        findsOne,
      );
      expect(find.textContaining("Unwa's Mel-Band RoFormer"), findsOne);
      expect(
        find.textContaining('The Fast voice remover is the Inst HQ 4'),
        findsOne,
      );
      // Best's time is in the whole estimate: 72 + 63 + 5 s.
      expect(find.textContaining('One video: about 2 min'), findsOne);
      await tester.tap(find.text('Fast'));
      await tester.pump();
      expect(
        find.textContaining('downloads the Fast voice remover once (59 MB)'),
        findsOne,
      );
      expect(find.textContaining('Unwa'), findsNothing);
      expect(find.textContaining('One video: about 1 min'), findsOne);
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      expect(picked!.remover, VoiceRemover.fast);
      // Remembered for the next dialog in this run.
      expect(lastKaraokeRemover, VoiceRemover.fast);
      lastKaraokeRemover = VoiceRemover.best;
    });

    testWidgets('Best cannot run without the GPU: off, says why, Fast shown '
        'and no Best download', (tester) async {
      lastKaraokeRemover = VoiceRemover.best;
      final fake = FakeExporter(tool: true);
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        separatorMegabytes: 59,
        bestMegabytes: 948,
        bestUnavailable: () => 'Hear the words is set to the CPU only',
      );
      KaraokeChoice? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async => picked = await showKaraokeDialog(
                  context,
                  track: _track,
                  source: readySource(),
                  exports: exports,
                  canHear: true,
                  songStored: true,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump();
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No voice'));
      await tester.pump();
      expect(
        textOf(tester, 'karaoke-remover-says'),
        'Best needs the GPU: Hear the words is set to the CPU only. Fast '
        'takes the voice out of this song in about 3 min.',
      );
      final button = tester.widget<SegmentedButton<VoiceRemover>>(
        find.byKey(const ValueKey('karaoke-remover')),
      );
      expect(button.selected, {VoiceRemover.fast});
      expect(
        button.segments.firstWhere((s) => s.value == VoiceRemover.best).enabled,
        isFalse,
      );
      expect(find.textContaining('Best voice remover'), findsNothing);
      expect(
        find.textContaining('downloads the Fast voice remover once (59 MB)'),
        findsOne,
      );
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      // The wish stays Best; the export takes Fast while the GPU is off.
      expect(picked!.remover, VoiceRemover.best);
      expect(exports.removerNow(VoiceRemover.best), VoiceRemover.fast);
    });

    test('voice remover times read as short phrases', () {
      expect(karaokeShortTime(2), 'about 5 s');
      expect(karaokeShortTime(18), 'about 20 s');
      expect(karaokeShortTime(59), 'about 60 s');
      expect(karaokeShortTime(72), 'about 1 min 10 s');
      expect(karaokeShortTime(118), 'about 2 min');
      expect(karaokeShortTime(400), 'about 7 min');
    });

    testWidgets('no voice remover in the build: only With the voice', (
      tester,
    ) async {
      final fake = FakeExporter(removeVoice: false, tool: true);
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      await open(tester, source: readySource(), exports: exports)();
      final voice = tester.widget<SegmentedButton<Object?>>(
        find.byKey(const ValueKey('karaoke-voice')),
      );
      expect(
        [for (final segment in voice.segments) segment.enabled],
        [true, false, false],
      );
      expect(find.textContaining('downloads'), findsNothing);
    });

    testWidgets('no timed lines: hear the words first, or nothing to make', (
      tester,
    ) async {
      final fake = FakeExporter(tool: true);
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      const none = KaraokeSource(
        key: '1_2',
        reason: 'No timed lyrics were found for this song.',
        hearable: true,
      );
      await open(tester, source: none, exports: exports)();
      expect(find.text('Hear the words, then make it'), findsOne);
      expect(find.textContaining('heard first'), findsOne);
      await tester.tap(find.byKey(const ValueKey('karaoke-cancel')));
      await tester.pumpAndSettle();

      await open(
        tester,
        source: none,
        exports: exports,
        hearBlocked: () => 'another song is being heard.',
      )();
      expect(find.textContaining('cannot be heard right now'), findsOne);
      var blocked = tester.widget<FilledButton>(
        find.byKey(const ValueKey('karaoke-export')),
      );
      expect(blocked.onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('karaoke-cancel')));
      await tester.pumpAndSettle();

      await open(tester, source: none, exports: exports, canHear: false)();
      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('karaoke-export')),
      );
      expect(button.onPressed, isNull);
    });
  });

  group('heading button', () {
    testWidgets('words or an icon; outside the library it is off', (
      tester,
    ) async {
      final lyrics = LyricsController(
        load: (source, ref) => null,
        save: (source, ref, lyrics, {md5, meta}) {},
        routeOf: (track) =>
            (key: track.sourceKey!, accessKey: null, call: null),
      );
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      Future<void> pump({required bool compact}) => tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(
            body: KaraokeHeadingButton(
              lyrics: lyrics,
              exports: exports,
              compact: compact,
            ),
          ),
        ),
      );
      await pump(compact: false);
      expect(find.byKey(const ValueKey('lyrics-karaoke')), findsNothing);
      lyrics.show(_track);
      await tester.pump();
      expect(find.text('Karaoke video'), findsOne);
      await pump(compact: true);
      expect(find.text('Karaoke video'), findsNothing);
      expect(find.byIcon(Icons.movie_outlined), findsOne);
      await tester.tap(find.byKey(const ValueKey('lyrics-karaoke')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('karaoke-dialog')), findsOne);
      await tester.tap(find.byKey(const ValueKey('karaoke-cancel')));
      await tester.pumpAndSettle();
      lyrics.show(
        const Track(
          id: -3,
          sourceId: 1,
          source: TrackSource.vk,
          artist: 'A',
          title: 'Not added',
          durationSec: 100,
          sourceKey: '3_3',
        ),
      );
      await tester.pump();
      final button = tester.widget<IconButton>(
        find.byKey(const ValueKey('lyrics-karaoke')),
      );
      expect(button.onPressed, isNull);
    });
  });

  group('status row', () {
    Future<void> pumpRow(WidgetTester tester, KaraokeExports exports) async {
      tester.view.physicalSize = const Size(1000, 200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: KaraokeStatusRow(exports: exports),
            ),
          ),
        ),
      );
    }

    String rowText(WidgetTester tester) => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;

    testWidgets('running: the step, waiting ones, Stop; then Show in folder', (
      tester,
    ) async {
      final fake = FakeExporter();
      final shown = <File>[];
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        openFolder: shown.add,
      );
      await pumpRow(tester, exports);
      expect(find.byKey(const ValueKey('karaoke-status')), findsNothing);
      exports
        ..add(_request('a', videos: 2))
        ..add(_request('b'));
      await tester.pump();
      fake.move(
        const KaraokeRendering(
          1,
          2,
          0.4,
          shape: KaraokeShape.landscape,
          voice: KaraokeVoice.withVoice,
        ),
      );
      await tester.pump();
      expect(
        rowText(tester),
        'Karaoke: a, making the video 1 of 2, 40% · 1 more waiting',
      );
      await tester.tap(find.byKey(const ValueKey('karaoke-stop')));
      await tester.pump();
      expect(fake.stops, 1);
      expect(rowText(tester), 'Karaoke: a, stopping');
      expect(find.text('Stopping...'), findsOne);
      fake.end(KaraokeStoppedOutcome([File(r'C:\v\a (karaoke).mp4')]));
      await tester.pump();
      await tester.pump();
      expect(
        rowText(tester),
        'Karaoke of a stopped; 1 video made before the stop stays.',
      );
      await tester.tap(find.byKey(const ValueKey('karaoke-show')));
      expect(shown.single.path, r'C:\v\a (karaoke).mp4');
      await tester.tap(find.byKey(const ValueKey('karaoke-close')));
      await tester.pump();
      expect(find.byKey(const ValueKey('karaoke-status')), findsNothing);
    });

    testWidgets('failed: the reason and Try again adds the same export', (
      tester,
    ) async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      await pumpRow(tester, exports);
      final request = _request('a');
      exports.add(request);
      await tester.pump();
      fake.end(const KaraokeFailed('The video maker stopped.'));
      await tester.pump();
      await tester.pump();
      expect(
        rowText(tester),
        'Karaoke of a did not finish: The video maker stopped.',
      );
      expect(find.byKey(const ValueKey('karaoke-show')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('karaoke-retry')));
      await tester.pump();
      expect(fake.started, [request, request]);
    });

    testWidgets('waiting for another job says so', (tester) async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        busyElsewhere: () => 'a fit to the recording is running',
      );
      await pumpRow(tester, exports);
      exports.add(_request('a'));
      await tester.pump();
      expect(
        rowText(tester),
        'Karaoke: a waits until this ends: a fit to the recording is running',
      );
    });
  });
}
