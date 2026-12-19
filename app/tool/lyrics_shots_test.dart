// Renders the Lyrics place of plan 10 to PNG files with the real fonts, so
// its look can be checked without opening the app on screen: timed lyrics
// following a playing song, plain lyrics, a song without lyrics, a failed
// ask, the loading spinner, long lines in a narrow window, lines moved
// later by hand (F1); the chooser of every source's lyrics (E2): its list,
// a preview and a kept choice; and Fit to this recording (G2): the question
// before the model's download, the download, the fit running, fitted lines
// and lyrics that do not match; Hear the words (I2f): the button, the
// question, a run, heard words marked rough, no singing found, another song
// being heard, and the chooser's heard row; editing by hand (I2g): the
// heading with every button's words or icons only, an edit with its
// Edited menu, the editor's rows with a line without a time and one too
// early, Tap to time, Edit as text, the chooser's "Your edit" row, and a
// song heard while found lyrics show; word sync (J6): words lit as they
// are sung (the smooth fill), the same lyrics followed by line, long lines
// that wrap with their words lit, and a fit kept before word times with
// its "Fit again to time the words" item. The words are made up.
//
// Run from app/:
//   flutter test tool/lyrics_shots_test.dart \
//       --dart-define=OWNSEMBLE_SHOTS=<folder>

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_batch.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fit_model.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/gigaam.dart' show HeardWord;
import 'package:ownsemble/lyrics/hear_words.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_hearer.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_fitter.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/karaoke_batch_dialog.dart';
import 'package:ownsemble/ui/karaoke_dialog.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sources_scope.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:ownsemble/vk/vk_client.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:path/path.dart' as p;

import '../test/stt_fakes.dart';

const shotsDir = String.fromEnvironment(
  'OWNSEMBLE_SHOTS',
  defaultValue: 'build/screenshots',
);

/// A player showing a song at a set position without opening any audio.
class _ShownPlayer extends PlayerService {
  _ShownPlayer(AudioStorage storage)
    : super(muted: true, dataDir: '.', storage: storage);

  Track? _track;
  Duration at = const Duration(seconds: 52);
  final _tracks = StreamController<Track?>.broadcast();
  final _positions = StreamController<Duration>.broadcast();

  @override
  Stream<Track?> get currentStream => _tracks.stream;
  @override
  bool get isReady => true;
  @override
  Track? get current => _track;
  @override
  bool get currentLoaded => true;
  @override
  Stream<Duration> get positions => _positions.stream;
  @override
  Duration get position => at;
  @override
  Duration get duration => const Duration(minutes: 3, seconds: 24);

  void moveTo(Duration to) {
    at = to;
    _positions.add(to);
  }

  @override
  Future<PlayTiming> play(
    Track track, {
    Duration? from,
    bool retry = false,
  }) async {
    _track = track;
    _tracks.add(track);
    return const PlayTiming(ok: true, cached: true, resolveMs: 0, toSoundMs: 1);
  }
}

/// Plan 11: an exporter whose exports stay where a shot shows them.
class _ShownExporter extends KaraokeExporter {
  _ShownExporter()
    : super(
        toolReady: () => false,
        downloadTool: (onProgress, stop) async {},
        ffmpegPath: () => '',
        audioOf: (track, onProgress) async => '',
        routeKeyOf: (track) => track.sourceKey,
        decode: (audioPath, outPath) async {},
        background: (cover, shape) async => Uint8List(0),
        measure: (text, size) => 0,
        scratchRoot: () => Directory.systemTemp,
        outputFolder: () => Directory(videosRoot),
        separatorReady: () => false,
        downloadSeparator: (onProgress, stop) async {},
        separate: (audio, out, onProgress, stop, remover) async {},
      );

  KaraokeJob? shown;
  final ends = Completer<KaraokeOutcome>();

  @override
  KaraokeJob? get job => shown;

  @override
  Future<KaraokeOutcome> export(KaraokeRequest request) async {
    shown = KaraokeJob(
      request,
      const KaraokeRendering(
        1,
        2,
        0.42,
        shape: KaraokeShape.landscape,
        voice: KaraokeVoice.withVoice,
      ),
    );
    notifyListeners();
    final outcome = await ends.future;
    shown = null;
    notifyListeners();
    return outcome;
  }
}

/// An outside source with nothing more to say: the shots' outside lyrics
/// are stored before.
class _QuietSource implements OutsideLyricsSource {
  _QuietSource(this.id);

  @override
  final String id;

  @override
  Future<LyricsCandidate?> find(SongNames song) async => null;
}

Lyrics _outsideTimed(String source, int shift) => Lyrics(
  source: source,
  lines: [
    for (final (i, line) in _timedWords.indexed)
      LyricLine(line, startMs: 10000 + shift + i * 6000),
  ],
);

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    final bytes = File(file).readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

const _timedWords = [
  'Огни на пристани зажглись',
  'Одна за другой вдоль берега',
  'Я считаю лодки, что не пришли',
  'И оставляю окно открытым',
  '',
  'Somebody sings across the water',
  'A tune I almost used to know',
  'The tide keeps every word I gave it',
  'And gives it back to me so slow',
  '',
  'Останься, побудь ещё немного',
  'Ночь прошла едва наполовину',
  'Дорога подождёт до утра',
  'А я подожду тебя здесь',
];

const _longWords = [
  'Это очень длинная строка, которая никак не помещается в узкое окно и '
      'переносится на следующую строку',
  'A second line that is also far too long to fit on one row of a narrow '
      'window, so it wraps as well',
  'Короткая',
];

Map<String, Object?> _timedReply(List<String> words) => {
  'md5': 'm',
  'lyrics': {
    'timestamps': [
      for (final (i, line) in words.indexed)
        {'begin': 10000 + i * 6000, 'end': 15500 + i * 6000, 'line': line},
    ],
  },
};

Map<String, Object?> _plainReply() => {
  'md5': 'm',
  'lyrics': {
    'text': [
      'Огни на пристани зажглись,',
      'Одна за другой вдоль берега.',
      'Я считаю лодки, что не пришли,',
      'И оставляю окно открытым.',
      '',
      'Somebody sings across the water,',
      'A tune I almost used to know.',
      'The tide keeps every word I gave it',
      'And gives it back to me so slow.',
      '',
      'Останься, побудь ещё немного,',
      'Ночь прошла едва наполовину.',
      'Дорога подождёт до утра,',
      'А я подожду тебя здесь.',
      '',
      'Огни на пристани гаснут,',
      'Одна за другой, как пришли.',
    ],
  },
};

/// Where the shots say the videos go: the user's Videos folder as each
/// system names it.
final videosRoot = Platform.isWindows
    ? r'C:\Users\User\Videos\Ownsemble'
    : '/home/user/Videos/Ownsemble';

void main() {
  setUpAll(() async {
    await loadFont('Golos Text', [
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold'])
        'assets/fonts/GolosText-$w.ttf',
    ]);
    final icons = p.normalize(
      p.join(
        p.dirname(Platform.resolvedExecutable),
        '..',
        '..',
        'material_fonts',
        'MaterialIcons-Regular.otf',
      ),
    );
    if (File(icons).existsSync()) await loadFont('MaterialIcons', [icons]);
  });

  /// [step]: 'timed', 'moved' (timed, lines moved 1.5 s later), 'plain', 'none', 'failed', 'loading', 'long', 'closed'
  /// (the Songs list with the mic button, before Lyrics is opened).
  Future<void> shoot(
    WidgetTester tester,
    String name, {
    required String step,
    required bool dark,
    required Size size,
  }) async {
    final store = LibraryStore.open(':memory:');
    addTearDown(store.close);
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (final (i, (artist, title)) in [
        ('Северные комнаты', 'Огни пристани'),
        ('Мира Холм', 'Поезд на юг'),
        ('Okto', 'Glass Garden'),
        ('Пале Кост', 'Утренний паром'),
        ('The Lanterns', 'Copper Rain'),
        // A long name for the note about another song being heard (I2f).
        (
          'Оркестр северного побережья и друзья',
          'Песня о долгой дороге домой через всё побережье, длинная версия',
        ),
      ].indexed)
        NewTrack(
          sourceKey: '1_${i + 1}',
          artist: artist,
          title: title,
          album: title,
          durationSec: 204 + i * 9,
          addedAt: 100 - i,
          tint: 0xFF000000 | (0x2D3B55 + i * 0x0a0806),
        ),
    ]);
    final collections = CollectionsController(store);
    final library = LibraryController(
      store.loadAll(),
      collections: collections,
    );
    final sources = ValueNotifier(store.sources());
    final storage = AudioStorage(dataDir: '.', store: store);
    final player = _ShownPlayer(storage);
    final playback = PlaybackController(player: player);

    final never = Completer<Object?>();
    const hearSteps = {
      'hear',
      'hearask',
      'hearing',
      'heard',
      'nosinging',
      'hearother',
      'heardrow',
      'hearlang',
      'hearlist',
      'hearsearch',
      'heardrowlang',
    };
    Future<Object?> fakeVk(String method, Map<String, String> params) async {
      if ((hearSteps.contains(step) &&
              step != 'heardrow' &&
              step != 'heardrowlang') ||
          step.startsWith('words')) {
        throw VkException('audio.getLyrics error 104', code: 104);
      }
      switch (step) {
        case 'loading':
          return never.future;
        case 'failed':
          throw VkException('audio.getLyrics error 9', code: 9);
        case 'none':
          throw VkException('audio.getLyrics error 104', code: 104);
        case 'plain' ||
            'choices' ||
            'preview' ||
            'chosen' ||
            'ranked' ||
            'checkrow' ||
            'heardrow' ||
            'heardrowlang':
          return _plainReply();
        case 'long':
          return _timedReply(_longWords);
      }
      return _timedReply(_timedWords);
    }

    final choosing = const [
      'choices',
      'preview',
      'chosen',
      'ranked',
      'checkrow',
    ].contains(step);
    if (choosing) {
      store
        ..saveLyrics(
          'lrclib',
          '1_1',
          _outsideTimed('lrclib', 0),
          meta:
              '{"id":"1","artist":"Северные комнаты","title":"Огни пристани",'
              '"seconds":204,"exact":true,"diff":0}',
        )
        ..saveLyrics(
          'netease',
          '1_1',
          _outsideTimed('netease', 300),
          meta:
              '{"id":"2","artist":"Severnye komnaty","title":"Ogni pristani '
              '(Live at the Old Harbour Hall, remastered edition)",'
              '"seconds":206,"exact":false,"diff":2}',
        );
      if (step == 'chosen') store.saveLyricsPick('1_1', 'netease');
      // F1: the preview shows NetEase's moved timing.
      if (step == 'preview') store.saveLyricsOffset('1_1', 'netease', -1000);
    }
    // I2f: heard words, timed from the made-up lines, sure enough to show
    // but marked rough (GigaAM under 0.93).
    // I2j: heard in English because the user asked (the language steps).
    final asked = const [
      'hearlang',
      'hearlist',
      'hearsearch',
      'heardrowlang',
    ].contains(step);
    if (asked) store.saveHearLanguage('1_1', 'en');
    const wordSteps = {
      'words',
      'wordsedit',
      'wordslines',
      'wordslong',
      'karaoke',
      'karaokerun',
      'karaokedone',
      'batch',
      'karaokebest',
      'karaokenobest',
      'batchbest',
    };
    if (step == 'heard' ||
        step == 'heardrow' ||
        asked ||
        wordSteps.contains(step)) {
      final heardWords = <HeardWord>[];
      final heardLines = step == 'wordslong' ? _longWords : _timedWords;
      for (final (i, line) in heardLines.indexed) {
        for (final (k, word) in line.split(' ').indexed) {
          if (word.isEmpty) continue;
          final at = 10 + i * 6 + k * 0.45;
          heardWords.add(HeardWord(at, at + 0.35, word.toLowerCase(), 0.9));
        }
      }
      store.saveHeardLyrics(
        '1_1',
        judgeHeard(
          model: HeardModel.gigaam,
          words: heardWords,
          confidence: 0.9,
          russianConfidence: 0.9,
          language: 'ru',
          loud: 120,
          songMs: 204000,
          heardAtMs: 1,
          askedLanguage: asked ? 'en' : null,
        ),
      );
    }
    if (step == 'nosinging') {
      store.saveHeardLyrics(
        '1_1',
        judgeHeard(
          model: null,
          words: const [],
          confidence: 0,
          russianConfidence: 0,
          language: null,
          loud: 0.4,
          songMs: 204000,
          heardAtMs: 1,
        ),
      );
    }
    final lyrics = LyricsController(
      load: store.lyricsOf,
      save: store.saveLyrics,
      loadPick: store.lyricsPickOf,
      savePick: store.saveLyricsPick,
      loadOffset: store.lyricsOffsetOf,
      saveOffset: store.saveLyricsOffset,
      loadHeard: store.heardLyricsOf,
      edits: store,
      routeOf: lyricsRouteBySource((_) => fakeVk),
      sources: choosing
          ? [
              _QuietSource('lrclib'),
              _QuietSource('netease'),
              _QuietSource('qq'),
            ]
          : const [],
    );
    // G2: a fit that never ends, held at the step to show.
    final hang = Completer<void>();
    final modelDir = Directory.systemTemp.createTempSync('shots-model');
    addTearDown(() => modelDir.deleteSync(recursive: true));
    final modelThere = const ['fitting', 'ranked', 'checkrow'].contains(step);
    final model = File(p.join(modelDir.path, 'm.onnx'));
    if (modelThere) model.writeAsBytesSync([1, 2, 3]);
    final fitter = LyricsFitter(
      lyrics: lyrics,
      modelFile: model,
      model: modelThere
          ? ModelFile(
              url: Uri.parse('http://localhost/m'),
              bytes: 3,
              sha256: '',
              fileName: 'm.onnx',
            )
          : alignerModel,
      downloadModelTo: (onProgress, stop) async {
        onProgress(142000000, alignerModel.bytes);
        await hang.future;
      },
      audioOf: (track, onProgress) async => model.path,
      fit: (key, path, lines, onProgress) async {
        if (step == 'ranked') {
          // G3: NetEase's copy (300 ms later) fits this recording worse.
          return RecordingFit(
            lines: const {},
            sureShare: lines.first.startMs == 10300 ? 0.31 : 0.92,
            audioSeconds: 204,
            elapsedMs: 1,
          );
        }
        onProgress(7, 12);
        await hang.future;
        throw StateError('never');
      },
      storedAudioOf: (track) => modelThere ? model.path : null,
      hasCachedOutput: (key) => step == 'ranked',
    );
    // I2f: a worker that holds every job, so a run stays where it is shown.
    final runner = FakeRunner((job) => throw StateError('held'))
      ..hold = (_) => true;
    final hearer = LyricsHearer(
      lyrics: lyrics,
      bundleReady: (_) => step != 'hearask',
      bundleMegabytes: (bundle) => bundle == HearBundle.hearWords ? 395 : 585,
      download: (bundle, onProgress, stop) => hang.future,
      audioOf: (track, onProgress) async =>
          (File(p.join(modelDir.path, 'song.mp3'))..writeAsBytesSync([1])).path,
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
                  separatorModel: '',
                  silero: '',
                  gigaamFolder: '',
                  mpv: '',
                  tempDir: '',
                  whisperBridge: '',
                  whisperLibraries: '',
                  whisperModel: '',
                ),
                save: (ref, heard) {},
              ).start(
                ref: ref,
                audioPath: audioPath,
                vocalsPath: p.join(modelDir.path, 'vocals.f32'),
                audioBytes: audioBytes,
                language: language,
              ),
      vocalsPathOf: (key) => p.join(modelDir.path, 'vocals.f32'),
      forgetHeard: (_) {},
      languageOf: store.hearLanguageOf,
      saveLanguage: store.saveHearLanguage,
    );
    // Plan 11: karaoke video exports.
    final exporter = _ShownExporter();
    // D1e: the Voice remover row (Best on the GPU, or why not).
    const bestSteps = {'karaokebest', 'karaokenobest', 'batchbest'};
    final karaoke = KaraokeExports(
      exporter: exporter,
      outputFolder: exporter.outputFolder,
      // Linux uses the system's ffmpeg: nothing to download (plan 23 C4f).
      toolMegabytes: PlatformFeatures.current.systemVideoMaker ? 0 : 10,
      separatorMegabytes: 59,
      bestMegabytes: 948,
      separatesOnGpu: bestSteps.contains(step) && step != 'karaokenobest'
          ? () => true
          : null,
      bestUnavailable: bestSteps.contains(step)
          ? () => step == 'karaokenobest'
                ? 'Hear the words is set to the CPU only'
                : null
          : null,
      openFolder: (_) {},
    );
    final settings = ShellSettings.inMemory();
    if (!dark) settings.toggleTheme();
    if (step == 'wordslines') settings.setLyricsByWord(false);
    settings.dockTo(PlayerDock.side);

    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(dark ? OwnColors.dark : OwnColors.light),
          home: SourcesScope(
            sources: sources,
            child: LibraryScreen(
              library: library,
              playback: playback,
              collections: collections,
              settings: settings,
              lyrics: lyrics,
              lyricsFitter: fitter,
              lyricsHearer: hearer,
              karaoke: karaoke,
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    await settle();
    await playback.playFrom(library.all, 0);
    player.playing.value = true;
    await settle();
    if (step != 'closed') {
      // The smallest window keeps the mic in the bar's More menu (B26).
      if (find.byKey(const ValueKey('lyrics')).evaluate().isEmpty) {
        library.toggleLyrics();
      } else {
        await tester.tap(find.byKey(const ValueKey('lyrics')));
      }
      await settle();
      // The song moves on to the 7th line (or the 2nd of the long ones);
      // J6: into "almost" on the 7th, or the 8th word of the 2nd long one.
      player.moveTo(
        Duration(
          milliseconds: switch (step) {
            'long' => 16500,
            'words' || 'wordslines' || 'wordsedit' => 47500,
            'wordslong' => 19400,
            _ => 46500,
          },
        ),
      );
      await settle();
      await tester.pump(const Duration(milliseconds: 600));
      await settle();
      if (step == 'moved') {
        // F1: three presses of "later", lines 1.5 s later.
        for (var i = 0; i < 3; i++) {
          await tester.tap(find.byKey(const ValueKey('lyrics-later')));
          await settle();
        }
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
      }
      if (step == 'karaoke' ||
          step == 'karaokefit' ||
          step == 'karaokebest' ||
          step == 'karaokenobest') {
        // The smallest window has no heading button (the song menu has
        // it): the same dialog is opened directly. karaokefit: lines
        // without word times, so Automatic fits them first (D1b).
        if (find.byKey(const ValueKey('lyrics-karaoke')).evaluate().isEmpty) {
          unawaited(
            exportShownKaraoke(
              tester.element(find.byType(LibraryScreen)),
              lyrics: lyrics,
              exports: karaoke,
              hearer: hearer,
              fitter: fitter,
            ),
          );
        } else {
          await tester.tap(find.byKey(const ValueKey('lyrics-karaoke')));
        }
        await settle();
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
        if (bestSteps.contains(step)) {
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('karaoke-voice')),
              matching: find.text('No voice'),
            ),
          );
          await settle();
        }
      }
      if (step == 'batch' || step == 'batchbest') {
        // Plan 11 F2: the dialog for a playlist's songs, its skipped songs
        // shown.
        unawaited(
          exportKaraokeBatch(
            tester.element(find.byType(LibraryScreen)),
            name: 'Летний плейлист для долгой дороги на машине к морю',
            tracks: library.all,
            lyrics: lyrics,
            exports: karaoke,
            fitter: fitter,
          ),
        );
        await settle();
        await tester.pump(const Duration(seconds: 2));
        await settle();
        final skipped = find.byKey(const ValueKey('karaoke-batch-skipped'));
        if (step == 'batchbest') {
          await tester.tap(
            find.descendant(
              of: find.byKey(const ValueKey('karaoke-voice')),
              matching: find.text('Both'),
            ),
          );
          await settle();
        } else if (skipped.evaluate().isNotEmpty) {
          await tester.tap(skipped);
          await settle();
        }
      }
      if (step == 'batchrun' || step == 'batchdone') {
        final track = library.all.first;
        final batch = KaraokeBatch(
          name: 'Летний плейлист для долгой дороги',
          skipped: const [
            (title: 'Песня один', why: 'it has no timed lyrics'),
            (title: 'Песня два', why: 'it is not in your library'),
          ],
        )..songs = step == 'batchrun' ? 18 : 1;
        if (step == 'batchrun') batch.ended = 4;
        if (step == 'batchdone') {
          batch.made.addAll([
            for (var i = 0; i < 17; i++) File('Лето/song $i.mp4'),
          ]);
          batch.failed.add((title: 'Песня три', why: 'VK refused the song.'));
        }
        final request = KaraokeRequest(
          track: track,
          key: track.sourceKey!,
          lines: const [],
          shiftMs: 0,
          shapes: KaraokeShape.values,
          voices: const [KaraokeVoice.withVoice],
          batch: batch,
        );
        karaoke.add(request);
        await settle();
        if (step == 'batchdone') {
          exporter.ends.complete(
            KaraokeDone([File(p.join(videosRoot, 'Лето', 'last.mp4'))]),
          );
          await settle();
        }
      }
      if (step == 'karaokerun' ||
          step == 'karaokedone' ||
          step == 'karaokenote') {
        final track = library.all.first;
        final request = KaraokeRequest(
          track: track,
          key: track.sourceKey!,
          lines: const [],
          shiftMs: 0,
          shapes: KaraokeShape.values,
          voices: const [KaraokeVoice.withVoice],
        );
        karaoke
          ..add(request)
          ..add(request);
        await settle();
        if (step == 'karaokedone' || step == 'karaokenote') {
          karaoke.stop();
          exporter.ends.complete(
            KaraokeDone(
              note: step == 'karaokenote'
                  ? 'The words did not match this recording.'
                  : null,
              [
                File(
                  p.join(
                    videosRoot,
                    'Северные комнаты - Огни пристани (karaoke).mp4',
                  ),
                ),
                File(
                  p.join(
                    videosRoot,
                    'Северные комнаты - Огни пристани (karaoke, vertical).mp4',
                  ),
                ),
              ],
            ),
          );
          await settle();
        }
      }
      if (step == 'fitwords') {
        // J4: a fit kept before word times; its menu offers to fit again.
        final shown = (lyrics.state as LyricsShown).lyrics;
        lyrics.keepFit(
          lyrics.shownKey!,
          shown.source,
          StoredFit(
            lyricsHash: lyricsHashOf(shown),
            audioBytes: 1,
            starts: [for (final line in shown.lines) line.startMs! + 2500],
            sureShare: 0.86,
            fittedAtMs: 1,
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
        await tester.tap(find.byKey(const ValueKey('lyrics-fitted')));
        await settle();
      }
      if (step == 'fitted' || step == 'nomatch') {
        final shown = (lyrics.state as LyricsShown).lyrics;
        lyrics.keepFit(
          lyrics.shownKey!,
          shown.source,
          StoredFit(
            lyricsHash: lyricsHashOf(shown),
            audioBytes: 1,
            starts: step == 'fitted'
                ? [for (final line in shown.lines) line.startMs! + 2500]
                : null,
            sureShare: step == 'fitted' ? 0.86 : 0.31,
            fittedAtMs: 1,
          ),
        );
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
      }
      if (step == 'downloading' || step == 'fitting') {
        unawaited(fitter.fitShown());
        await settle();
      }
      if (step == 'ask') {
        await tester.tap(find.byKey(const ValueKey('lyrics-fit')));
        await settle();
      }
      if (step == 'hearask') {
        await tester.tap(find.byKey(const ValueKey('hear-words')));
        await settle();
      }
      if (step == 'hearing') {
        unawaited(hearer.hearShown());
        await settle();
        runner.jobs.single.progressController.add((
          stage: 'separate',
          done: 14,
          total: 40,
        ));
        await settle();
      }
      if (step == 'hearother') {
        // The long-named song is heard; the playing one shows the note.
        lyrics.show(library.all.last);
        unawaited(hearer.hearShown());
        await settle();
        expect(hearer.job, isNotNull, reason: 'the other song is heard');
        lyrics.show(player.current);
        await settle();
      }
      if (step == 'heardrow') {
        await tester.tap(find.byKey(const ValueKey('lyrics-choose')));
        await settle();
      }
      // I2j: the arrow's menu, the list of every language, a search, and
      // the chooser's heard row with its menu.
      if (step == 'hearlang' || step == 'hearlist' || step == 'hearsearch') {
        await tester.tap(find.byKey(const ValueKey('hear-language-arrow')));
        await settle();
      }
      if (step == 'hearlist' || step == 'hearsearch') {
        await tester.tap(find.byKey(const ValueKey('hear-language-other')));
        await settle();
      }
      if (step == 'hearsearch') {
        await tester.enterText(
          find.byKey(const ValueKey('hear-language-search')),
          'ukr',
        );
        await settle();
      }
      if (step == 'heardrowlang') {
        await tester.tap(find.byKey(const ValueKey('lyrics-choose')));
        await settle();
        final row = find.byKey(const ValueKey('lyrics-choice-heard'));
        await tester.tapAt(
          tester.getCenter(row),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await settle();
      }
      if (step == 'hearfound') {
        unawaited(hearer.hearShown());
        await settle();
        runner.jobs.single.progressController.add((
          stage: 'separate',
          done: 14,
          total: 40,
        ));
        await settle();
      }
      const editSteps = {
        'edited',
        'editedmenu',
        'editor',
        'tapping',
        'edittext',
        'editrow',
        'editbreaks',
        'editmenu',
        'editkeys',
      };
      if (editSteps.contains(step)) {
        // I2g: an edit of the shown lines: one fixed, one added without a
        // time, one moved earlier than the line above.
        final start = lyrics.editStartLines();
        lyrics.saveEdit([
          for (final (i, line) in start.indexed) ...[
            if (i == 3)
              LyricLine('${line.text}, и ещё раз', startMs: line.startMs)
            else if (i == 8)
              LyricLine(line.text, startMs: line.startMs! - 9000)
            else
              line,
            if (i == 4) const LyricLine('Строка, которую я добавил сам'),
            // I2g5: a gap between verses (no time) and a music break.
            if (i == 1 && step == 'editbreaks') const LyricLine(''),
            if (i == 5 && step == 'editbreaks')
              LyricLine('', startMs: line.startMs! + 2500),
          ],
        ]);
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
      }
      if (const {
        'editedmenu',
        'editor',
        'tapping',
        'edittext',
        'editbreaks',
        'editmenu',
        'editkeys',
      }.contains(step)) {
        await tester.tap(find.byKey(const ValueKey('lyrics-edited')));
        await settle();
        if (step != 'editedmenu') {
          await tester.tap(find.byKey(const ValueKey('lyrics-edit-again')));
          await settle();
          await tester.pump(const Duration(milliseconds: 600));
          await settle();
        }
      }
      if (step == 'tapping') {
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-tap')));
        await settle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await settle();
      }
      if (step == 'edittext') {
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-text')));
        await settle();
      }
      if (step == 'editmenu') {
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-menu-2')));
        await settle();
      }
      if (step == 'editkeys') {
        await tester.sendKeyEvent(LogicalKeyboardKey.f1);
        await settle();
      }
      if (step == 'wordsedit') {
        // J7: the sung line's words open in the editor, one picked.
        await tester.tap(find.byKey(const ValueKey('lyrics-edit')));
        await settle();
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-menu-6')));
        await settle();
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-words')));
        await settle();
        await tester.tap(find.byKey(const ValueKey('lyrics-edit-word-2')));
        await settle();
      }
      if (step == 'editrow') {
        await tester.tap(find.byKey(const ValueKey('lyrics-choose')));
        await settle();
      }
      if (const ['choices', 'preview', 'ranked', 'checkrow'].contains(step)) {
        await tester.tap(find.byKey(const ValueKey('lyrics-choose')));
        await settle();
      }
      if (step == 'ranked') {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await settle();
      }
      if (step == 'preview') {
        await tester.tap(find.byKey(const ValueKey('lyrics-choice-netease')));
        await settle();
        await tester.pump(const Duration(milliseconds: 600));
        await settle();
      }
    }
    for (final paragraph
        in tester.allRenderObjects.whereType<RenderParagraph>()) {
      final family = paragraph.text.style?.fontFamily;
      expect(
        family == appFontFamily || family == 'MaterialIcons',
        isTrue,
        reason: '"${paragraph.text.toPlainText()}" is drawn in $family',
      );
    }
    expect(tester.takeException(), isNull);
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      Directory(shotsDir).createSync(recursive: true);
      File(p.join(shotsDir, '$name.png'))
          .writeAsBytesSync(png!.buffer.asUint8List());
    });
    player.playing.value = false;
    await tester.pump(const Duration(seconds: 5));
  }

  for (final (step, dark, size) in [
    ('closed', true, const Size(1440, 900)),
    ('timed', true, const Size(1440, 900)),
    ('timed', false, const Size(1440, 900)),
    ('timed', true, const Size(760, 900)),
    ('timed', false, const Size(480, 800)),
    ('moved', true, const Size(1440, 900)),
    ('moved', false, const Size(760, 900)),
    ('moved', true, const Size(480, 800)),
    ('plain', false, const Size(1440, 900)),
    ('plain', true, const Size(760, 900)),
    ('none', true, const Size(1440, 900)),
    ('failed', false, const Size(1440, 900)),
    ('loading', true, const Size(1440, 900)),
    ('long', false, const Size(760, 900)),
    ('choices', true, const Size(1440, 900)),
    ('choices', false, const Size(1440, 900)),
    ('choices', true, const Size(760, 900)),
    ('choices', false, const Size(480, 800)),
    ('preview', true, const Size(1440, 900)),
    ('preview', false, const Size(760, 900)),
    ('chosen', true, const Size(1440, 900)),
    ('ask', true, const Size(1440, 900)),
    ('ask', false, const Size(480, 800)),
    ('downloading', true, const Size(1440, 900)),
    ('downloading', false, const Size(760, 900)),
    ('fitting', true, const Size(1440, 900)),
    ('fitting', false, const Size(480, 800)),
    ('fitted', true, const Size(1440, 900)),
    ('fitted', false, const Size(760, 900)),
    ('fitted', true, const Size(480, 800)),
    ('nomatch', false, const Size(1440, 900)),
    ('nomatch', true, const Size(760, 900)),
    ('ranked', true, const Size(1440, 900)),
    ('ranked', false, const Size(480, 800)),
    ('checkrow', false, const Size(1440, 900)),
    ('hear', true, const Size(1440, 900)),
    ('hear', false, const Size(480, 800)),
    ('hearask', true, const Size(1440, 900)),
    ('hearask', false, const Size(480, 800)),
    ('hearing', true, const Size(1440, 900)),
    ('hearing', false, const Size(760, 900)),
    ('hearing', true, const Size(480, 800)),
    ('heard', true, const Size(1440, 900)),
    ('heard', false, const Size(760, 900)),
    ('heard', true, const Size(480, 800)),
    ('nosinging', false, const Size(1440, 900)),
    ('nosinging', true, const Size(480, 800)),
    ('hearother', true, const Size(1440, 900)),
    ('hearother', false, const Size(480, 800)),
    ('heardrow', true, const Size(1440, 900)),
    ('heardrow', false, const Size(480, 800)),
    // I2j: the language of one song.
    ('hearlang', true, const Size(1440, 900)),
    ('hearlang', false, const Size(760, 900)),
    ('hearlang', true, const Size(480, 800)),
    ('hearlist', true, const Size(1440, 900)),
    ('hearlist', false, const Size(480, 800)),
    ('hearsearch', true, const Size(1440, 900)),
    ('heardrowlang', true, const Size(1440, 900)),
    ('heardrowlang', false, const Size(480, 800)),
    // I2g: the heading's rule around its width, then editing.
    ('timed', true, const Size(1280, 900)),
    ('timed', false, const Size(1180, 900)),
    ('timed', true, const Size(1100, 900)),
    ('hearfound', true, const Size(1440, 900)),
    ('hearfound', false, const Size(760, 900)),
    ('edited', true, const Size(1440, 900)),
    ('edited', false, const Size(480, 800)),
    ('editedmenu', true, const Size(1440, 900)),
    ('editor', true, const Size(1440, 900)),
    ('editor', false, const Size(1440, 900)),
    ('editor', true, const Size(760, 900)),
    ('editor', false, const Size(480, 800)),
    ('tapping', true, const Size(1440, 900)),
    ('tapping', false, const Size(480, 800)),
    ('edittext', true, const Size(1440, 900)),
    ('edittext', false, const Size(760, 900)),
    ('editrow', true, const Size(1440, 900)),
    // I2g5: empty rows say what they are, the line menu, the keys.
    ('editbreaks', true, const Size(1440, 900)),
    ('editbreaks', false, const Size(480, 800)),
    ('editmenu', true, const Size(1440, 900)),
    ('editmenu', false, const Size(480, 800)),
    ('editkeys', true, const Size(1440, 900)),
    ('editkeys', false, const Size(480, 800)),
    ('none', false, const Size(760, 900)),
    ('wordsedit', true, const Size(1440, 900)),
    ('wordsedit', false, const Size(760, 900)),
    ('wordsedit', false, const Size(480, 800)),
    ('words', true, const Size(1440, 900)),
    ('words', false, const Size(1440, 900)),
    ('words', true, const Size(760, 900)),
    ('words', false, const Size(480, 800)),
    ('words', true, const Size(1100, 800)),
    ('words', true, const Size(1920, 1000)),
    ('words', false, const Size(1560, 900)),
    ('wordslines', true, const Size(1440, 900)),
    ('wordslines', false, const Size(480, 800)),
    ('wordslong', true, const Size(480, 800)),
    ('wordslong', false, const Size(760, 900)),
    ('fitwords', true, const Size(1440, 900)),
    ('fitwords', false, const Size(480, 800)),
    // Plan 11 D2/D3: the karaoke dialog, the status bar row, and the
    // heading with Karaoke video around the words-or-icons width.
    ('karaoke', true, const Size(1440, 900)),
    ('karaoke', false, const Size(760, 900)),
    ('karaoke', true, const Size(480, 800)),
    ('karaokerun', true, const Size(1440, 900)),
    ('karaokerun', false, const Size(480, 800)),
    ('karaokedone', false, const Size(1440, 900)),
    ('karaokedone', true, const Size(760, 900)),
    // D1b: Automatic fits the words first; a fit that did not match.
    ('karaokefit', true, const Size(1440, 900)),
    ('karaokefit', false, const Size(760, 900)),
    ('karaokefit', true, const Size(480, 800)),
    ('karaokenote', false, const Size(760, 900)),
    ('karaokenote', true, const Size(480, 800)),
    // F2: karaoke videos of a playlist's songs.
    ('batch', true, const Size(1440, 900)),
    ('batch', false, const Size(760, 900)),
    ('batch', true, const Size(480, 800)),
    ('batchrun', true, const Size(1440, 900)),
    ('batchrun', false, const Size(480, 800)),
    ('batchdone', false, const Size(1440, 900)),
    ('batchdone', true, const Size(760, 900)),
    ('words', true, const Size(1180, 900)),
    ('words', false, const Size(1140, 900)),
    // D1e: the Voice remover row in both dialogs.
    ('karaokebest', true, const Size(1440, 900)),
    ('karaokebest', false, const Size(480, 800)),
    ('karaokenobest', true, const Size(760, 900)),
    ('batchbest', true, const Size(1440, 900)),
    ('batchbest', false, const Size(480, 800)),
  ]) {
    final width = size.width < 600
        ? 'smallest'
        : size.width < 1000
        ? 'narrow'
        : size.width == 1440
        ? 'wide'
        : 'w${size.width.round()}';
    testWidgets(
      'Lyrics: $step, ${dark ? 'dark' : 'light'}, $width',
      (t) => shoot(
        t,
        '${dark ? 'dark' : 'light'}-lyrics-$step-$width',
        step: step,
        dark: dark,
        size: size,
      ),
    );
  }
}
