// Plan 11 F2b: the songs of a playlist or an album without timed lyrics
// get their words heard first, as the first step of their export: which
// songs (planKaraokeBatch with hear), the step itself (karaokeHearFirst on
// a real LyricsHearer with a fake worker), the dialog's box, and the
// requests queued in the list's order. The words are made up.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fit_model.dart';
import 'package:ownsemble/lyrics/gigaam_job.dart';
import 'package:ownsemble/lyrics/hear_words.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_fitter.dart' show FitAudioError;
import 'package:ownsemble/lyrics/lyrics_hearer.dart';
import 'package:ownsemble/lyrics/vocals_job.dart';
import 'package:ownsemble/ui/karaoke_batch_dialog.dart';
import 'package:ownsemble/ui/karaoke_dialog.dart';
import 'package:ownsemble/ui/theme.dart';

import 'karaoke_ui_test.dart' show FakeExporter;
import 'stt_fakes.dart';

const _separated = VocalsResult(
  samples: 0,
  chunks: 1,
  decodeMs: 0,
  separateMs: 0,
  resampleMs: 0,
  scale: 1,
);

const _timed = Lyrics(
  source: 'vk',
  lines: [
    LyricLine(
      'Первая строка',
      startMs: 10000,
      endMs: 12000,
      words: [WordTime(10000, 11000), WordTime(11000, 12000)],
    ),
  ],
);

void main() {
  late Directory temp;
  late LibraryStore store;
  late List<Track> tracks;
  late LyricsController lyrics;
  late FakeRunner runner;
  late Set<HearBundle> ready;
  late bool saveFails;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('karaoke_hear_first_test');
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (var i = 0; i < 3; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Артист $i',
          title: 'Песня $i',
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    tracks = store.loadAll()
      ..sort((a, b) => a.sourceKey!.compareTo(b.sourceKey!));
    // Songs 0 and 1: VK has no lyrics for them; song 2: timed lyrics.
    store
      ..saveLyrics('vk', '1_0', null)
      ..saveLyrics('vk', '1_1', null)
      ..saveLyrics('vk', '1_2', _timed);
    lyrics = LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      loadPick: store.lyricsPickOf,
      savePick: store.saveLyricsPick,
      loadHeard: store.heardLyricsOf,
      routeOf: (track) => (key: track.sourceKey!, accessKey: null, call: null),
    );
    ready = {HearBundle.hearWords, HearBundle.whisper};
    saveFails = false;
    runner = FakeRunner(
      (job) => switch (job) {
        VocalsJob() => _separated,
        GigaamJob() => gigaamHeard([(1, 20)], said(words(25, 'да'), 1, 0.95)),
        _ => throw StateError('unexpected'),
      },
    );
  });
  tearDown(() {
    store.close();
    temp.deleteSync(recursive: true);
  });

  LyricsHearer hearer() => LyricsHearer(
    lyrics: lyrics,
    bundleReady: ready.contains,
    bundleMegabytes: (bundle) => switch (bundle) {
      HearBundle.hearWords => 395,
      HearBundle.whisper => 585,
      HearBundle.gpu => 81,
    },
    download: (bundle, onProgress, stop) async => ready.add(bundle),
    audioOf: (track, onProgress) async {
      if (saveFails) throw const FitAudioError('VK refused the file.');
      final path = '${temp.path}/${track.sourceKey}.mp3';
      File(path).writeAsBytesSync([1, 2, 3]);
      return path;
    },
    start:
        ({
          required ref,
          required audioPath,
          required vocalsPath,
          required audioBytes,
          required beforeWhisper,
          required language,
        }) =>
            HearWords(
              runner: runner,
              paths: const HearWordsPaths(
                separatorModel: 'kim.onnx',
                silero: '',
                gigaamFolder: '',
                mpv: '',
                tempDir: '',
                whisperBridge: '',
                whisperLibraries: '',
                whisperModel: '',
              ),
              save: (ref, heard) {
                store.saveHeardLyrics(ref, heard);
                lyrics.heardChanged(ref);
              },
              beforeWhisper: beforeWhisper,
            ).start(
              ref: ref,
              audioPath: audioPath,
              vocalsPath: vocalsPath,
              audioBytes: audioBytes,
              language: language,
            ),
    vocalsPathOf: (key) => '${temp.path}/vocals/$key.vocals16.f32',
    forgetHeard: (ref) => store.saveHeardLyrics(ref, null),
  );

  Future<List<KaraokeBatchSong>> lookedUp() async {
    final songs = [for (final track in tracks) KaraokeBatchSong(track)];
    await lookUpKaraokeSongs(
      lyrics,
      songs,
      onEach: () {},
      cancelled: () => false,
      gap: Duration.zero,
    );
    return songs;
  }

  test('without hearing the songs without lyrics are skipped; with it they '
      'are heard first, the rest made as before', () async {
    final songs = await lookedUp();
    final without = planKaraokeBatch(songs, KaraokeTiming.automatic);
    expect(without.heard, isEmpty);
    expect(without.skipped.map((song) => song.title), ['Песня 0', 'Песня 1']);
    final withHearing = planKaraokeBatch(
      songs,
      KaraokeTiming.automatic,
      hear: true,
    );
    expect(
      [for (final song in withHearing.heard) song.track.title],
      ['Песня 0', 'Песня 1'],
    );
    expect(withHearing.ready.single.$1.track.title, 'Песня 2');
    expect(withHearing.skipped, isEmpty);
  });

  group('karaokeHearFirst', () {
    test('hears a song not shown, says how far in the karaoke row, and '
        'gives the words heard as lines', () async {
      lyrics.show(tracks[2]);
      final hear = hearer();
      final stages = <String>[];
      final fitted = await karaokeHearFirst(
        hearer: hear,
        lyrics: lyrics,
        track: tracks[0],
        key: '1_0',
      )((stage) => stages.add(karaokeStageText(stage)), DownloadStop());
      expect(fitted.note, isNull);
      expect(fitted.lines, isNotEmpty);
      expect(fitted.lines!.first.text, startsWith('да'));
      expect(store.heardLyricsOf('1_0'), isNotNull);
      expect(
        stages,
        contains('hearing its words: separating the voice from the music'),
      );
      expect(stages, contains('hearing its words: saving the song, 0%'));
      expect(lyrics.shownKey, '1_2');
      expect(hear.job, isNull);
    });

    test('the export stop stops the run; nothing is kept', () async {
      runner.hold = (job) => job is GigaamJob;
      final hear = hearer();
      final stop = DownloadStop();
      final running = karaokeHearFirst(
        hearer: hear,
        lyrics: lyrics,
        track: tracks[0],
        key: '1_0',
      )((_) {}, stop);
      for (var i = 0; i < 200 && runner.names.length < 2; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(runner.names, ['separate', 'gigaam']);
      stop.stop();
      final fitted = await running;
      expect(fitted.lines, isNull);
      expect(fitted.note, contains('stopped'));
      expect(store.heardLyricsOf('1_0'), isNull);
      expect(hear.job, isNull);
    });

    test('no singing found: no lines, the reason, counted as nothing to '
        'make (review finding)', () async {
      runner = FakeRunner(
        (job) => switch (job) {
          VocalsJob() => _separated,
          GigaamJob() => gigaamHeard(const [], const [], loud: 0.4),
          _ => throw StateError('unexpected'),
        },
      );
      final fitted = await karaokeHearFirst(
        hearer: hearer(),
        lyrics: lyrics,
        track: tracks[0],
        key: '1_0',
      )((_) {}, DownloadStop());
      expect(fitted.lines, isNull);
      expect(fitted.noWords, isTrue);
      expect(fitted.note, contains('No singing was found'));
    });

    test('a Stop on the Lyrics place drops this song only: no lines, not '
        'counted as nothing to make', () async {
      runner.hold = (job) => job is GigaamJob;
      final hear = hearer();
      final running = karaokeHearFirst(
        hearer: hear,
        lyrics: lyrics,
        track: tracks[0],
        key: '1_0',
      )((_) {}, DownloadStop());
      for (var i = 0; i < 200 && runner.names.length < 2; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      hear.stop();
      final fitted = await running;
      expect(fitted.lines, isNull);
      expect(fitted.noWords, isFalse);
      expect(fitted.note, contains('stopped'));
    });

    test('another version chosen while it was saved: the note asks to make '
        'the video again (review finding)', () async {
      final gate = Completer<void>();
      var key = '1_1';
      lyrics = LyricsController(
        load: store.lyricsOf,
        save: store.saveLyrics,
        loadHeard: store.heardLyricsOf,
        routeOf: (track) => (
          key: track.sourceKey == '1_1' ? key : track.sourceKey!,
          accessKey: null,
          call: null,
        ),
      );
      final hear = LyricsHearer(
        lyrics: lyrics,
        bundleReady: (_) => true,
        bundleMegabytes: (_) => 1,
        download: (_, _, _) async {},
        audioOf: (track, onProgress) async {
          await gate.future;
          return '${temp.path}/x.mp3';
        },
        start: ({
          required ref,
          required audioPath,
          required vocalsPath,
          required audioBytes,
          required beforeWhisper,
          required language,
        }) => throw StateError('no run'),
        vocalsPathOf: (key) => key,
        forgetHeard: (_) {},
      );
      final running = karaokeHearFirst(
        hearer: hear,
        lyrics: lyrics,
        track: tracks[1],
        key: '1_1',
      )((_) {}, DownloadStop());
      await Future<void>.delayed(Duration.zero);
      key = '2_1';
      gate.complete();
      final fitted = await running;
      expect(fitted.note, "The song's version changed; make its video again.");
    });

    test('a song that cannot be saved: no lines, the reason', () async {
      saveFails = true;
      final fitted = await karaokeHearFirst(
        hearer: hearer(),
        lyrics: lyrics,
        track: tracks[1],
        key: '1_1',
      )((_) {}, DownloadStop());
      expect(fitted.lines, isNull);
      expect(
        fitted.note,
        'Its words could not be heard, so no video was made: Could not save '
        'the song: VK refused the file.',
      );
    });
  });

  testWidgets('the dialog offers hearing for the songs without lyrics; the '
      'songs go into the queue in the list order', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ready.remove(HearBundle.hearWords);
    final hear = hearer();
    final fake = FakeExporter(tool: true);
    final exports = KaraokeExports(
      exporter: fake,
      outputFolder: fake.outputFolder,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => exportKaraokeBatch(
                context,
                name: 'Лето',
                tracks: tracks,
                lyrics: lyrics,
                exports: exports,
                hearer: hear,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    String summary() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-batch-summary')))
        .data!;
    expect(summary(), '1 of 3 songs can be made; 2 skipped.');
    expect(
      find.text('Hear the words of the 2 songs without timed lyrics first'),
      findsOne,
    );
    expect(find.text('Make 1 video'), findsOne);
    await tester.tap(find.byKey(const ValueKey('karaoke-batch-hear')));
    await tester.pump();
    expect(summary(), 'All 3 songs can be made (2 after hearing their words).');
    expect(find.text('Make 3 videos'), findsOne);
    expect(
      // The time a song on this PC's device (work_rates.dart).
      find.textContaining('2 songs get their words heard first, about '),
      findsOne,
    );
    expect(
      find.textContaining('the models that hear the words once (395 MB)'),
      findsOne,
    );
    expect(find.textContaining('also downloads Whisper'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('karaoke-export')));
    await tester.pumpAndSettle();
    // One runs, two wait; all three in the list's order.
    final queued = [...fake.started, ...exports.waiting];
    expect(
      [for (final request in queued) request.track.title],
      ['Песня 0', 'Песня 1', 'Песня 2'],
    );
    expect(queued[0].hearFirst, isNotNull);
    expect(queued[0].lines, isEmpty);
    expect(queued[2].hearFirst, isNull);
    expect(queued[2].lines, isNotEmpty);
    expect(queued[0].batch!.songs, 3);
    expect(queued[0].batch!.skipped, isEmpty);

    // Song 1 got timed lyrics while it waited: made of them, not heard.
    store.saveLyrics('vk', '1_1', _timed);
    final again = queued[1].reread!()!;
    expect(again.hearFirst, isNull);
    expect(again.lines, isNotEmpty);
    // Song 0 was made again at its start (it still has no lyrics), so it
    // is still heard first.
    expect(queued[0].reread, isNull);
    expect(queued[0].hearFirst, isNotNull);

    exports.stop();
    fake.end(const KaraokeStoppedOutcome([]));
    await tester.pumpAndSettle();
  });
}
