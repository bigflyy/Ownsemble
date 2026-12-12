// Widget tests for plan 10 I2f: "Hear the words" on the Lyrics place and
// in the chooser, on a fake worker: the button and its note, the question
// before the first download, the progress panel and Stop, heard words with
// their credit and rough mark, "No singing found", another song being
// heard, a song outside the library, and the chooser's heard row with
// Forget. The words are made up.

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/gigaam_job.dart';
import 'package:ownsemble/lyrics/hear_words.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_hearer.dart';
import 'package:ownsemble/lyrics/vocals_job.dart';
import 'package:ownsemble/lyrics/whisper_job.dart';
import 'package:ownsemble/ui/hear_words_ui.dart';
import 'package:ownsemble/ui/lyrics_choices_page.dart';
import 'package:ownsemble/ui/lyrics_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/theme.dart';

import 'stt_fakes.dart';

const separated = VocalsResult(
  samples: 0,
  chunks: 1,
  decodeMs: 0,
  separateMs: 0,
  resampleMs: 0,
  scale: 1,
);

void main() {
  late Directory temp;
  late LibraryStore store;
  late List<Track> tracks;
  late LyricsController lyrics;
  late Set<HearBundle> ready;
  late FakeRunner runner;
  late double confidence;
  late Track? playing;
  late StreamController<Track?> songs;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hear_words_ui_test');
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (var i = 0; i < 2; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Artist $i',
          title: 'Song $i',
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    tracks = store.loadAll()
      ..sort((a, b) => a.sourceKey!.compareTo(b.sourceKey!));
    for (final key in ['1_0', '1_1', '3_3']) {
      store.saveLyrics('vk', key, null);
    }
    lyrics = LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      loadPick: store.lyricsPickOf,
      savePick: store.saveLyricsPick,
      loadHeard: store.heardLyricsOf,
      routeOf: (track) => (key: track.sourceKey!, accessKey: null, call: null),
    );
    ready = {HearBundle.hearWords, HearBundle.whisper};
    confidence = 0.95;
    runner = FakeRunner(
      (job) => switch (job) {
        VocalsJob() => separated,
        GigaamJob() => gigaamHeard([
          (1, 20),
        ], said('come home. ${words(25, 'again')}', 1, confidence)),
        WhisperJob(:final ranges) => whisperHeard(ranges!, [
          (language: 'en', words: said(words(25, 'there'), 1, 0.95)),
        ]),
        _ => throw StateError('unexpected'),
      },
    );
    playing = tracks[0];
    songs = StreamController<Track?>.broadcast();
  });
  tearDown(() async {
    await songs.close();
    store.close();
    temp.deleteSync(recursive: true);
  });

  LyricsHearer hearer() => LyricsHearer(
    lyrics: lyrics,
    bundleReady: ready.contains,
    bundleMegabytes: (bundle) => bundle == HearBundle.hearWords ? 395 : 585,
    download: (bundle, onProgress, stop) async => ready.add(bundle),
    audioOf: (track, onProgress) async {
      final path = '${temp.path}/${track.sourceKey}.mp3';
      if (!File(path).existsSync()) File(path).writeAsBytesSync([1, 2, 3]);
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
    languageOf: store.hearLanguageOf,
    saveLanguage: store.saveHearLanguage,
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> openPlace(
    WidgetTester tester,
    LyricsHearer hear, {
    double width = 900,
  }) async {
    tester.view.physicalSize = Size(width, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: LyricsPage(
            lyrics: lyrics,
            current: () => playing,
            currentStream: songs.stream,
            position: () => Duration.zero,
            positions: () => null,
            seek: (_) async {},
            onChoose: () {},
            hearer: hear,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(ValueKey(key))).data!;

  testWidgets('no lyrics: Hear the words, its note, and a run to the end', (
    tester,
  ) async {
    final hear = hearer();
    await openPlace(tester, hear);
    expect(text(tester, 'lyrics-message'), 'No lyrics found for this song.');
    // The time for this song on this PC's device (work_rates.dart).
    expect(text(tester, 'lyrics-note'), contains('for this song'));
    expect(find.byKey(const ValueKey('lyrics-choose')), findsOneWidget);
    runner.hold = (job) => job is GigaamJob;
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('hear-words')));
      for (var i = 0; i < 50 && runner.jobs.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-progress')), findsOneWidget);
    expect(text(tester, 'hear-stage'), 'Hearing the words');
    expect(find.text('Stop'), findsOneWidget);
    await tester.runAsync(() async {
      final gigaam = runner.jobs.last;
      gigaam.finish(runner.answer(gigaam.job));
      for (var i = 0; i < 50 && hear.job != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(
      text(tester, 'lyrics-credit'),
      'Heard by the app from this recording',
    );
    expect(find.text('come home.'), findsOneWidget);
  });

  testWidgets('Stop: Stopping... until the worker returns, then the button', (
    tester,
  ) async {
    final hear = hearer();
    await openPlace(tester, hear);
    // A job that ends only when the test says, even after its cancel.
    runner.hold = (job) => job is VocalsJob;
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('hear-words')));
      for (var i = 0; i < 50 && runner.jobs.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(text(tester, 'hear-stage'), 'Separating the voice from the music');
    await tester.tap(find.byKey(const ValueKey('hear-stop')));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('hear-stop')),
        matching: find.text('Stopping...'),
      ),
      findsOneWidget,
    );
    expect(text(tester, 'hear-stage'), startsWith('Stopping after'));
    await tester.runAsync(() async {
      for (var i = 0; i < 50 && hear.job != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(text(tester, 'lyrics-message'), 'No lyrics found for this song.');
    expect(find.text('Stopped. Nothing was saved.'), findsOneWidget);
    expect(store.heardLyricsOf('1_0'), isNull);
  });

  testWidgets('the first run asks, naming both downloads; Cancel stops it', (
    tester,
  ) async {
    ready.clear();
    final hear = hearer();
    await openPlace(tester, hear);
    await tester.tap(find.byKey(const ValueKey('hear-words')));
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-ask')), findsOneWidget);
    expect(find.textContaining('395 MB'), findsWidgets);
    expect(find.textContaining('585 MB more'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hear-ask-cancel')));
    await settle(tester);
    expect(hear.job, isNull);
    expect(runner.jobs, isEmpty);
  });

  testWidgets('rough words say so', (tester) async {
    confidence = 0.88;
    final hear = hearer();
    lyrics.show(tracks[0]);
    await tester.runAsync(hear.hearShown);
    await openPlace(tester, hear);
    expect(
      text(tester, 'lyrics-credit'),
      'Heard by the app from this recording; rough: some words may be '
      'wrong',
    );
  });

  testWidgets('heard again while its words show: Stop stays above them', (
    tester,
  ) async {
    final hear = hearer();
    lyrics.show(tracks[0]);
    await tester.runAsync(hear.hearShown);
    await openPlace(tester, hear);
    expect(find.byKey(const ValueKey('hear-strip')), findsNothing);
    runner.hold = (job) => job is GigaamJob;
    late Future<HearOutcome> again;
    await tester.runAsync(() async {
      again = hear.hearShown();
      for (var i = 0; i < 50 && hear.stageOf('1_0') is! HearRunning; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-strip')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-credit')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('hear-stop')));
    await tester.runAsync(() async {
      expect(await again, isA<HearStopped>());
    });
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-strip')), findsNothing);
    // The words heard before are still there.
    expect(find.text('come home.'), findsOneWidget);
  });

  testWidgets('no singing found: said, and no Hear again', (tester) async {
    store.saveHeardLyrics(
      '1_0',
      judgeHeard(
        model: null,
        words: const [],
        confidence: 0,
        russianConfidence: 0,
        language: null,
        loud: 0,
        songMs: 200000,
        heardAtMs: 1,
      ),
    );
    await openPlace(tester, hearer());
    expect(text(tester, 'lyrics-message'), startsWith('No singing found'));
    expect(find.byKey(const ValueKey('hear-words')), findsNothing);
    expect(find.byKey(const ValueKey('lyrics-choose')), findsOneWidget);
  });

  testWidgets('a voice without words: Hear again', (tester) async {
    store.saveHeardLyrics(
      '1_0',
      judgeHeard(
        model: HeardModel.gigaam,
        words: const [],
        confidence: 0,
        russianConfidence: 0.2,
        language: null,
        loud: 50,
        songMs: 200000,
        heardAtMs: 1,
      ),
    );
    await openPlace(tester, hearer());
    expect(text(tester, 'lyrics-message'), contains('could not make out'));
    expect(find.text('Hear again'), findsOneWidget);
  });

  testWidgets('another song being heard: the button is off and says which', (
    tester,
  ) async {
    final hear = hearer();
    runner.hold = (job) => job is VocalsJob;
    lyrics.show(tracks[1]);
    late Future<HearOutcome> running;
    await tester.runAsync(() async {
      running = hear.hearShown();
      for (var i = 0; i < 50 && runner.jobs.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await openPlace(tester, hear);
    final button = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text('Hear the words'),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      ),
    );
    expect(button.onPressed, isNull);
    expect(text(tester, 'lyrics-note'), contains('Song 1'));
    await tester.runAsync(() async {
      hear.stop();
      await running;
    });
  });

  testWidgets('a song outside the library cannot be heard', (tester) async {
    playing = Track(
      id: -5,
      sourceId: tracks[0].sourceId,
      source: TrackSource.vk,
      artist: 'A',
      title: 'B',
      durationSec: 100,
      sourceKey: '3_3',
    );
    await openPlace(tester, hearer());
    expect(text(tester, 'lyrics-note'), startsWith('Add the song'));
  });

  group('the language for one song (plan 10 I2j)', () {
    Future<void> runTo(WidgetTester tester, int jobs) async {
      await tester.runAsync(() async {
        for (var i = 0; i < 200 && runner.jobs.length < jobs; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await settle(tester);
    }

    testWidgets('the arrow lists Automatic, Russian, English and another '
        'language; English is kept, heard in and named', (tester) async {
      await openPlace(tester, hearer());
      await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
      await settle(tester);
      for (final id in ['auto', 'ru', 'en', 'other']) {
        expect(find.byKey(ValueKey('hear-language-$id')), findsOneWidget);
      }
      // Automatic is the song's choice now: its row has the check.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('hear-language-auto')),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('hear-language-en')));
      await runTo(tester, 3);
      expect(runner.names, ['separate', 'gigaam', 'whisper']);
      expect((runner.jobs.last.job as WhisperJob).language, 'en');
      expect(store.hearLanguageOf('1_0'), 'en');
      expect(
        text(tester, 'lyrics-credit'),
        startsWith(
          'Heard by the app from this recording, in English as you asked',
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('another language: the list searches by name, the pick is '
        'kept and checked next time', (tester) async {
      final hear = hearer();
      await openPlace(tester, hear);
      await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hear-language-other')));
      await settle(tester);
      expect(find.byKey(const ValueKey('hear-language-dialog')), findsOne);
      expect(find.byKey(const ValueKey('hear-pick-auto')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('hear-language-search')),
        'ukr',
      );
      await settle(tester);
      expect(find.byKey(const ValueKey('hear-pick-uk')), findsOneWidget);
      expect(find.byKey(const ValueKey('hear-pick-de')), findsNothing);
      expect(find.byKey(const ValueKey('hear-pick-auto')), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('hear-language-search')),
        'zzz',
      );
      await settle(tester);
      expect(find.text('No language by that name'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('hear-language-search')),
        'ukr',
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hear-pick-uk')));
      await runTo(tester, 3);
      expect(store.hearLanguageOf('1_0'), 'uk');
      expect((runner.jobs.last.job as WhisperJob).language, 'uk');
      // The heading's button (the main screen's) names the pick and checks
      // it in its arrow.
      final heading = hear;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(
            body: Center(
              child: HearHeadingButton(hearer: heading, compact: false),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.text('Hear again in Ukrainian'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
      await settle(tester);
      expect(find.text('Another language: Ukrainian...'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('hear-language-other')),
          matching: find.byIcon(Icons.check),
        ),
        findsOneWidget,
      );
    });

    testWidgets('closing the list without a pick hears nothing; Enter '
        'takes the first match', (tester) async {
      await openPlace(tester, hearer());
      await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hear-language-other')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hear-language-cancel')));
      await settle(tester);
      expect(runner.jobs, isEmpty);
      expect(store.hearLanguageOf('1_0'), isNull);
      // Enter takes the first match.
      await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('hear-language-other')));
      await settle(tester);
      await tester.enterText(
        find.byKey(const ValueKey('hear-language-search')),
        'germ',
      );
      await settle(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.runAsync(() async {
        for (var i = 0; i < 200 && runner.jobs.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await settle(tester);
      expect(store.hearLanguageOf('1_0'), 'de');
    });

    testWidgets('narrow: the button and its arrow fit', (tester) async {
      store.saveHearLanguage('1_0', 'yue');
      await openPlace(tester, hearer(), width: 360);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('hear-language-arrow')), findsOne);
    });
  });

  testWidgets('narrow: the message, buttons and note fit', (tester) async {
    await openPlace(tester, hearer(), width: 360);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('hear-words')), findsOneWidget);
  });

  for (final width in [900.0, 360.0]) {
    testWidgets('the chooser ends with Hear the words on GPU or CPU, kept '
        '(${width.toInt()} wide)', (tester) async {
      final stored = <String, String?>{};
      final settings = ShellSettings(
        read: (key) => stored[key],
        write: (key, value) => stored[key] = value,
      );
      expect(settings.hearOnGpu, isTrue);
      lyrics.show(tracks[0]);
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(OwnColors.dark),
            home: Scaffold(
              body: LyricsChoicesPage(
                lyrics: lyrics,
                current: () => playing,
                currentStream: songs.stream,
                position: () => Duration.zero,
                positions: () => null,
                seek: (_) async {},
                onUsed: () {},
                hearer: hearer(),
                settings: settings,
              ),
            ),
          ),
        );
        await settle(tester);
      }

      await show();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('hear-device-row')), findsOneWidget);
      expect(find.text('Hear the words on'), findsOneWidget);
      await tester.tap(find.text('CPU only'));
      await settle(tester);
      expect(settings.hearOnGpu, isFalse);
      expect(stored['hear.device'], 'cpu');
      // A restart reads it back.
      expect(
        ShellSettings(read: (key) => stored[key], write: (_, _) {}).hearOnGpu,
        isFalse,
      );
      await tester.tap(find.text('GPU when it works'));
      await settle(tester);
      expect(stored['hear.device'], 'gpu');
    });
  }

  testWidgets('the chooser has no device row without a hearer', (tester) async {
    lyrics.show(tracks[0]);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: LyricsChoicesPage(
            lyrics: lyrics,
            current: () => playing,
            currentStream: songs.stream,
            position: () => Duration.zero,
            positions: () => null,
            seek: (_) async {},
            onUsed: () {},
            settings: ShellSettings.inMemory(),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-device-row')), findsNothing);
  });

  testWidgets('the chooser lists the heard version; Forget removes it', (
    tester,
  ) async {
    confidence = 0.88;
    final hear = hearer();
    lyrics.show(tracks[0]);
    await tester.runAsync(hear.hearShown);
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: LyricsChoicesPage(
            lyrics: lyrics,
            current: () => playing,
            currentStream: songs.stream,
            position: () => Duration.zero,
            positions: () => null,
            seek: (_) async {},
            onUsed: () {},
            hearer: hear,
          ),
        ),
      ),
    );
    await settle(tester);
    final row = find.byKey(const ValueKey('lyrics-choice-heard'));
    expect(row, findsOneWidget);
    expect(find.text('Heard by the app'), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-tag-rough')), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics-tag-in use')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('lyrics-tag-similar names')),
      findsNothing,
    );
    await tester.tapAt(
      tester.getCenter(row),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('menu-hear-again')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-forget-heard')));
    await settle(tester);
    expect(store.heardLyricsOf('1_0'), isNull);
    expect(find.byKey(const ValueKey('lyrics-choice-heard')), findsNothing);
  });

  testWidgets('the chooser: Hear again as... picks a language from the list, '
      'hears in it, and the heard row names it (plan 10 I2j)', (tester) async {
    confidence = 0.88;
    final hear = hearer();
    lyrics.show(tracks[0]);
    await tester.runAsync(hear.hearShown);
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: LyricsChoicesPage(
            lyrics: lyrics,
            current: () => playing,
            currentStream: songs.stream,
            position: () => Duration.zero,
            positions: () => null,
            seek: (_) async {},
            onUsed: () {},
            hearer: hear,
          ),
        ),
      ),
    );
    await settle(tester);
    final row = find.byKey(const ValueKey('lyrics-choice-heard'));
    await tester.tapAt(
      tester.getCenter(row),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(find.text('Hear again'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('menu-hear-again-as')));
    await settle(tester);
    expect(find.byKey(const ValueKey('hear-language-dialog')), findsOne);
    await tester.tap(find.byKey(const ValueKey('hear-pick-ru')));
    await tester.runAsync(() async {
      for (var i = 0; i < 200 && hear.job == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      for (var i = 0; i < 400 && hear.job != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(store.hearLanguageOf('1_0'), 'ru');
    expect(store.heardLyricsOf('1_0')!.askedLanguage, 'ru');
    expect(find.textContaining('in Russian as you asked'), findsOneWidget);
    // The menu's Hear again now says the kept language.
    await tester.tapAt(
      tester.getCenter(row),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await settle(tester);
    expect(find.text('Hear again in Russian'), findsOneWidget);
  });

  testWidgets('the heading button hears a song with found lyrics; they stay '
      'on show while it hears, then the heard words show (plan 18: the '
      "model's result wins)", (tester) async {
    store.saveLyrics(
      'vk',
      '1_0',
      const Lyrics(source: 'vk', lines: [LyricLine('found words', startMs: 1)]),
    );
    final hear = hearer();
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: Column(
            children: [
              HearHeadingButton(hearer: hear, compact: false),
              Expanded(
                child: LyricsPage(
                  lyrics: lyrics,
                  current: () => playing,
                  currentStream: songs.stream,
                  position: () => Duration.zero,
                  positions: () => null,
                  seek: (_) async {},
                  hearer: hear,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('Hear the words'), findsOneWidget);
    expect(find.text('found words'), findsOneWidget);
    runner.hold = (job) => job is GigaamJob;
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('lyrics-hear')));
      for (var i = 0; i < 50 && runner.jobs.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(find.byKey(const ValueKey('lyrics-hear-progress')), findsOneWidget);
    expect(find.textContaining('Hearing the words:'), findsOneWidget);
    expect(find.text('found words'), findsOneWidget, reason: 'still shown');
    await tester.runAsync(() async {
      final gigaam = runner.jobs.last;
      gigaam.finish(runner.answer(gigaam.job));
      for (var i = 0; i < 50 && hear.job != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await settle(tester);
    expect(lyrics.shownSource, heardSource, reason: "the model's result wins");
    expect(lyrics.heard, isNotNull);
    expect(find.text('Hear again'), findsOneWidget);
  });
}
