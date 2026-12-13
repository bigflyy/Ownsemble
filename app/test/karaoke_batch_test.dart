// Plan 11 F2: karaoke videos of a playlist's or an album's songs at once.
// Which songs can be made and which are skipped (planKaraokeBatch), the
// lyrics looked up one song at a time (lookUpKaraokeSongs), the batch
// counted by the queue, the status bar row, and the dialog. The exporter
// is faked (karaoke_ui_test.dart). The words are made up.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/instrumental_job.dart' show VoiceRemover;
import 'package:ownsemble/karaoke/karaoke_batch.dart';
import 'package:ownsemble/karaoke/karaoke_exporter.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart';
import 'package:ownsemble/library/library_records.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/lyrics/lyrics_sources.dart';
import 'package:ownsemble/ui/karaoke_batch_dialog.dart';
import 'package:ownsemble/ui/karaoke_dialog.dart';
import 'package:ownsemble/ui/karaoke_status.dart';
import 'package:ownsemble/ui/theme.dart';

import 'karaoke_ui_test.dart' show FakeExporter;

Track _song(int id, {bool inLibrary = true}) => Track(
  id: inLibrary ? id : -id,
  sourceId: 1,
  source: TrackSource.vk,
  artist: 'Артист',
  title: 'Песня $id',
  durationSec: 180,
  sourceKey: '1_$id',
);

const _timed = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine(
      'Первая строка',
      startMs: 10000,
      endMs: 12000,
      words: [WordTime(10000, 11000), WordTime(11000, 12000)],
    ),
  ],
);

const _plain = Lyrics(
  source: 'lrclib',
  lines: [
    LyricLine('Только слова'),
    LyricLine('без времени'),
    LyricLine('и ещё строка'),
  ],
);

StoredLyrics _row(Lyrics? lyrics) => (
  lyrics: lyrics,
  md5: null,
  fetchedAtMs: DateTime.now().millisecondsSinceEpoch,
  meta: null,
);

/// LRCLIB that answers nothing new and counts asks; [fails] throws.
class CountingSource implements OutsideLyricsSource {
  final asked = <String>[];
  final fails = <Object>[];

  @override
  String get id => 'lrclib';

  @override
  Future<LyricsCandidate?> find(SongNames song) async {
    asked.add(song.title);
    if (fails.isNotEmpty) throw fails.removeAt(0);
    return null;
  }
}

KaraokeRequest _batchRequest(String title, KaraokeBatch batch) =>
    KaraokeRequest(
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
      shapes: const [KaraokeShape.landscape],
      voices: const [KaraokeVoice.withVoice],
      batch: batch,
    );

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  late Map<String, StoredLyrics> stored;
  late CountingSource lrclib;
  late LyricsController lyrics;

  setUp(() {
    stored = {
      for (final id in [1, 2, 3, 4]) 'vk:1_$id': _row(null),
      'lrclib:1_1': _row(_timed),
      'lrclib:1_2': _row(_plain),
      'lrclib:1_3': _row(null),
    };
    lrclib = CountingSource();
    lyrics = LyricsController(
      load: (source, ref) => stored['$source:$ref'],
      save: (source, ref, lyrics, {md5, meta}) =>
          stored['$source:$ref'] = _row(lyrics),
      routeOf: (track) => (key: track.sourceKey!, accessKey: null, call: null),
      sources: [lrclib],
    );
  });

  Future<List<KaraokeBatchSong>> lookedUp(List<Track> tracks) async {
    final songs = [
      for (final track in tracks)
        KaraokeBatchSong(
          track,
          early: track.inLibrary ? null : 'it is not in your library',
        ),
    ];
    await lookUpKaraokeSongs(
      lyrics,
      songs,
      onEach: () {},
      cancelled: () => false,
      gap: Duration.zero,
    );
    return songs;
  }

  group('planKaraokeBatch', () {
    test('timed lyrics are made; plain words without a fitter, no lyrics '
        'and songs outside the library are skipped with the reason', () async {
      final songs = await lookedUp([
        _song(1),
        _song(2),
        _song(3),
        _song(5, inLibrary: false),
      ]);
      final plan = planKaraokeBatch(songs, KaraokeTiming.automatic);
      expect(
        [for (final (song, _) in plan.ready) song.track.title],
        ['Песня 1'],
      );
      expect(plan.skipped.map((song) => song.title), [
        'Песня 2',
        'Песня 3',
        'Песня 5',
      ]);
      expect(plan.skipped[1].why, contains('No timed lyrics'));
      expect(plan.skipped[1].why, contains('Hear the words on its Lyrics'));
      expect(plan.skipped[2].why, 'it is not in your library');
    });

    test('Own times skips a song whose words have no timing of their own, '
        'Automatic and Fit again need a fitter for them', () async {
      final songs = await lookedUp([_song(1), _song(2)]);
      final own = planKaraokeBatch(songs, KaraokeTiming.ownTimes);
      expect(own.ready, hasLength(1));
      final again = planKaraokeBatch(songs, KaraokeTiming.fitAgain);
      // No fitter here: nothing can be fitted.
      expect(again.ready, isEmpty);
      expect(again.skipped.first.why, contains('cannot be fitted'));
    });
  });

  group('lookUpKaraokeSongs', () {
    test('one song at a time; songs asked before are not asked again; '
        'cancel stops', () async {
      stored.remove('lrclib:1_4');
      stored.remove('vk:1_4');
      // VK has no account here: its ask fails, LRCLIB answers none.
      var songs = await lookedUp([_song(1), _song(4)]);
      expect(lrclib.asked, ['Песня 4']);
      expect(songs.every((song) => song.lookedUp), isTrue);
      songs = [KaraokeBatchSong(_song(1)), KaraokeBatchSong(_song(2))];
      var calls = 0;
      await lookUpKaraokeSongs(
        lyrics,
        songs,
        onEach: () => calls++,
        cancelled: () => calls >= 1,
        gap: Duration.zero,
      );
      expect(calls, 1);
      expect(songs[1].lookedUp, isFalse);
    });

    test(
      'VK asks to wait a minute: one pause, then that song once more',
      () async {
        stored.remove('lrclib:1_4');
        lrclib.fails.add(const LyricsSourceException('slow', slowDown: true));
        final waits = <bool>[];
        final songs = [KaraokeBatchSong(_song(4))];
        await lookUpKaraokeSongs(
          lyrics,
          songs,
          onEach: () {},
          cancelled: () => false,
          onSlowDown: waits.add,
          gap: Duration.zero,
          slowDown: Duration.zero,
        );
        expect(waits, [true, false]);
        expect(lrclib.asked, ['Песня 4', 'Песня 4']);
        expect(songs.single.source!.reason, contains('No timed lyrics'));
      },
    );
  });

  test('a song with plain lyrics stored and a source due is asked with '
      'the pace kept, and a "wait a minute" hidden by them is seen (review '
      'finding)', () async {
    // Found lyrics asked again for their word times (fetch time 0).
    stored['lrclib:1_2'] = (
      lyrics: _plain,
      md5: null,
      fetchedAtMs: lyricsWordsDueAtMs,
      meta: null,
    );
    expect(lyrics.mustAskFor(_song(2)), isTrue);
    expect(lyrics.mustAskFor(_song(1)), isFalse, reason: 'timed, settled');
    lrclib.fails.add(const LyricsSourceException('slow', slowDown: true));
    final waits = <bool>[];
    final songs = [KaraokeBatchSong(_song(2))];
    await lookUpKaraokeSongs(
      lyrics,
      songs,
      onEach: () {},
      cancelled: () => false,
      onSlowDown: waits.add,
      gap: Duration.zero,
      slowDown: Duration.zero,
    );
    expect(waits, [true, false]);
    expect(lrclib.asked, ['Песня 2', 'Песня 2']);
  });

  group('the batch in the queue', () {
    test('counts made, failed and stopped songs; the folder is named after '
        'the list', () async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      final batch = KaraokeBatch(
        name: 'В дорогу: лето?',
        skipped: const [(title: 'Песня 9', why: 'it has no timed lyrics')],
      )..songs = 3;
      exports
        ..add(_batchRequest('a', batch))
        ..add(_batchRequest('b', batch))
        ..add(_batchRequest('c', batch));
      await _flush();
      fake.end(KaraokeDone([File(r'C:\Videos\Ownsemble\a.mp4')]));
      await _flush();
      fake.end(const KaraokeFailed('VK refused the song.'));
      await _flush();
      expect(batch.finished, isFalse);
      fake.end(KaraokeDone([File(r'C:\Videos\Ownsemble\c.mp4')]));
      await _flush();
      expect(batch.finished, isTrue);
      expect(batch.made, hasLength(2));
      expect(
        batch.summary(),
        'Karaoke videos of В дорогу: лето?: 2 videos made, 1 song failed, '
        '1 song skipped.',
      );
      expect(batch.details(), contains('b: VK refused the song.'));
      expect(
        batch.folderIn(Directory(r'C:\Videos\Ownsemble')).path,
        endsWith('Ownsemble${Platform.pathSeparator}В дорогу_ лето_'),
      );
    });

    test('songs picked outside a list go into no subfolder; picked in a '
        'playlist, into its folder (plan 11 F3)', () {
      final root = Directory(r'C:\Videos\Ownsemble');
      expect(
        KaraokeBatch(name: '3 picked songs', folder: '').folderIn(root).path,
        root.path,
      );
      expect(
        KaraokeBatch(name: 'Лето').folderIn(root).path,
        endsWith('Ownsemble${Platform.pathSeparator}Лето'),
      );
    });

    test('a song whose words were heard with none found is counted as '
        'skipped, not failed (plan 11 F2b, review finding)', () async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      final batch = KaraokeBatch(
        name: 'L',
        skipped: const [(title: 'x', why: 'it is not in your library')],
      )..songs = 2;
      exports
        ..add(_batchRequest('a', batch))
        ..add(_batchRequest('b', batch));
      await _flush();
      fake.end(
        const KaraokeFailed(
          'No singing was found in this song, so there are no lines.',
          retry: false,
          skipped: true,
        ),
      );
      await _flush();
      fake.end(KaraokeDone([File(r'C:\v\b.mp4')]));
      await _flush();
      expect(batch.failed, isEmpty);
      expect(batch.skipped.map((song) => song.title), ['x', 'a']);
      expect(
        batch.summary(),
        'Karaoke videos of L: 1 video made, 2 songs skipped.',
      );
      expect(batch.details(), contains('a: No singing was found'));
    });

    test('Stop marks the batch stopped and drops the rest', () async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      final batch = KaraokeBatch(name: 'L')..songs = 2;
      exports
        ..add(_batchRequest('a', batch))
        ..add(_batchRequest('b', batch));
      await _flush();
      exports.stop();
      fake.end(const KaraokeStoppedOutcome([]));
      await _flush();
      expect(batch.stopped, isTrue);
      expect(batch.finished, isTrue);
      expect(fake.started, hasLength(1));
      expect(batch.summary(), 'Karaoke videos of L stopped: 0 videos made.');
    });
  });

  group('status row and dialog', () {
    Future<void> pump(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(OwnColors.dark),
          home: Scaffold(body: child),
        ),
      );
    }

    String textOf(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(ValueKey(key))).data!;

    testWidgets('the row says which song of how many, then the summary', (
      tester,
    ) async {
      final fake = FakeExporter();
      final shown = <File>[];
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
        openFolder: shown.add,
      );
      await pump(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: KaraokeStatusRow(exports: exports),
        ),
      );
      final batch = KaraokeBatch(name: 'Лето')..songs = 2;
      exports
        ..add(_batchRequest('a', batch))
        ..add(_batchRequest('b', batch));
      await tester.pump();
      expect(
        textOf(tester, 'karaoke-status-text'),
        contains('a (1 of 2, Лето)'),
      );
      fake.end(KaraokeDone([File(r'C:\v\a.mp4')]));
      await tester.pump();
      await tester.pump();
      expect(
        textOf(tester, 'karaoke-status-text'),
        contains('b (2 of 2, Лето)'),
      );
      fake.end(KaraokeDone([File(r'C:\v\b.mp4')]));
      await tester.pump();
      await tester.pump();
      expect(
        textOf(tester, 'karaoke-status-text'),
        'Karaoke videos of Лето: 2 videos made.',
      );
      await tester.tap(find.byKey(const ValueKey('karaoke-show')));
      expect(shown.single.path, r'C:\v\b.mp4');
    });

    testWidgets('the dialog looks up, sums up, lists the skipped songs and '
        'puts the songs into the queue as one batch', (tester) async {
      final fake = FakeExporter();
      final exports = KaraokeExports(
        exporter: fake,
        outputFolder: fake.outputFolder,
      );
      await pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => exportKaraokeBatch(
              context,
              name: 'Лето',
              tracks: [_song(1), _song(3), _song(5, inLibrary: false)],
              lyrics: lyrics,
              exports: exports,
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'karaoke-batch-name'), 'Лето');
      expect(
        textOf(tester, 'karaoke-batch-summary'),
        '1 of 3 songs can be made; 2 skipped.',
      );
      await tester.tap(find.byKey(const ValueKey('karaoke-batch-skipped')));
      await tester.pump();
      expect(find.textContaining('Песня 3: No timed lyrics'), findsOne);
      expect(find.textContaining('Песня 5: it is not in your'), findsOne);
      expect(
        find.textContaining('Ownsemble${Platform.pathSeparator}Лето'),
        findsOne,
      );
      await tester.tap(find.text('Both').first);
      await tester.pump();
      expect(find.text('Make 2 videos'), findsOne);
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      expect(fake.started, hasLength(1));
      final request = fake.started.single;
      expect(request.track.title, 'Песня 1');
      expect(request.shapes, KaraokeShape.values);
      expect(request.batch!.name, 'Лето');
      expect(request.batch!.songs, 1);
      expect(request.batch!.skipped, hasLength(2));
      exports.stop();
      fake.end(const KaraokeStoppedOutcome([]));
      await tester.pumpAndSettle();
    });

    // Plan 11 D1e: the Voice remover row for a whole list.
    testWidgets('the Voice remover row gives the times for the songs made; '
        'the pick goes into every request', (tester) async {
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
      await pump(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => exportKaraokeBatch(
              context,
              name: 'Лето',
              tracks: [_song(1), _song(3)],
              lyrics: lyrics,
              exports: exports,
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('karaoke-remover')), findsNothing);
      await tester.tap(find.text('No voice'));
      await tester.pump();
      // Only the one song that can be made counts.
      expect(
        textOf(tester, 'karaoke-remover-says'),
        'Best takes the voice out more cleanly: about 1 min 10 s for the '
        'song. Fast: about 20 s, with a little more voice left.',
      );
      expect(find.textContaining('the Best voice remover (948 MB)'), findsOne);
      await tester.tap(find.text('Fast'));
      await tester.pump();
      expect(find.textContaining('Best voice remover'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('karaoke-export')));
      await tester.pumpAndSettle();
      expect(fake.started.single.remover, VoiceRemover.fast);
      expect(lastKaraokeRemover, VoiceRemover.fast);
      lastKaraokeRemover = VoiceRemover.best;
      exports.stop();
      fake.end(const KaraokeStoppedOutcome([]));
      await tester.pumpAndSettle();
    });
  });
}
