import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/gigaam.dart' show HeardWord;
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';

const deviceA = '0189abcd-ef01-7000-8000-00000000000a';

NewTrack song(String key, String artist, String title, {String? album}) =>
    NewTrack(
      sourceKey: key,
      artist: artist,
      title: title,
      album: album,
      durationSec: 200,
      addedAt: 0,
    );

void main() {
  late LibraryStore store;
  late int vk;
  late int star;
  late int wall;

  /// The changes recorded since the last call, as (kind, key, value).
  late int seen;
  List<List<Object?>> recorded() {
    final changes = store.changes.changesOf(deviceA, after: seen);
    if (changes.isNotEmpty) seen = changes.last.seq;
    return [
      for (final c in changes) [c.kind, c.key, c.value],
    ];
  }

  /// [expected] as [recorded] gives it, so maps compare by content.
  List<List<Object?>> rows(List<(String, String, Object?)> expected) => [
    for (final (kind, key, value) in expected) [kind, key, value],
  ];

  List<SyncChange> recordedChanges() {
    final changes = store.changes.changesOf(deviceA, after: seen);
    if (changes.isNotEmpty) seen = changes.last.seq;
    return changes;
  }

  setUp(() {
    wall = 1700000000000;
    seen = 0;
    store = LibraryStore.open(':memory:');
    store.changes.wallMs = () => wall++;
    vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK');
    star = store.upsertAll(vk, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце', album: 'Звезда'),
    ]).single;
    store.changes.start(const DeviceIdentity(deviceA));
  });
  tearDown(() => store.close());

  const starKey = 'vk:-1_2';
  const starSong = {
    'artist': 'Кино',
    'title': 'Звезда по имени Солнце',
    'album': 'Звезда',
    'durationSec': 200,
  };

  test('nothing is recorded and no ids given before Turn on', () {
    store.changes.stop();
    final play = store.beginPlay(
      star,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 5,
    );
    store.addFavorite(star);
    store.createStack('Дорога');
    expect(recorded(), isEmpty);
    expect(store.playSyncId(play), isNull);
  });

  group('plays', () {
    test('a play names its song once, then is rewritten as it goes', () {
      final play = store.beginPlay(
        star,
        start: PlayStart.chosen,
        shuffle: true,
        atMs: 1700000000500,
      );
      final id = store.playSyncId(play)!;
      expect(id, matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(
        recorded(),
        rows([
          ('song', starKey, starSong),
          (
            'play',
            id,
            {
              'song': starKey,
              'atMs': 1700000000500,
              'started': 'chosen',
              'shuffle': true,
              'heardMs': 0,
              'ended': null,
            },
          ),
        ]),
      );
      store.updatePlay(play, listenedMs: 61000, ended: PlayEnd.finished);
      expect(
        recorded(),
        rows([
          (
            'play',
            id,
            {
              'song': starKey,
              'atMs': 1700000000500,
              'started': 'chosen',
              'shuffle': true,
              'heardMs': 61000,
              'ended': 'finished',
            },
          ),
        ]),
      );
      // The player's checkpoint every few seconds is for a crash; only
      // pause, seek and end travel.
      store.updatePlay(play, listenedMs: 66000, checkpoint: true);
      expect(recorded(), isEmpty);
      expect(store.history().first.listenedMs, 66000);
      store.beginPlay(star, start: PlayStart.next, shuffle: false);
      expect([for (final c in recorded()) c.first], ['play']);
    });

    test('a checkpoint that makes the play count travels', () {
      // Review 96 #4: the app killed mid-song never pauses or ends it.
      final play = store.beginPlay(
        star,
        start: PlayStart.chosen,
        shuffle: false,
        atMs: 5,
      );
      recorded();
      store.updatePlay(play, listenedMs: 60000, checkpoint: true);
      expect(recorded(), isEmpty, reason: 'still under half of 200 s');
      store.updatePlay(play, listenedMs: 100000, checkpoint: true);
      expect([for (final c in recorded()) (c[2] as Map)['heardMs']], [100000]);
      store.updatePlay(play, listenedMs: 150000, checkpoint: true);
      expect(recorded(), isEmpty);
    });
  });

  group('favorites', () {
    test('add and remove record on and off, repeats record nothing', () {
      store.addFavorite(star, atMs: 77);
      expect(
        recorded(),
        rows([
          ('song', starKey, starSong),
          ('favorite', starKey, {'on': true, 'addedMs': 77}),
        ]),
      );
      store.addFavorite(star, atMs: 78);
      expect(recorded(), isEmpty);
      store.removeFavorite(star);
      expect(
        recorded(),
        rows([
          ('favorite', starKey, {'on': false}),
        ]),
      );
      store.removeFavorite(star);
      expect(recorded(), isEmpty);
    });
  });

  group('Stacks', () {
    test('a Stack and its entries record by their own ids', () {
      final stack = store.createStack('Вечер у моря', atMs: 10);
      final stackChange = recordedChanges().single;
      expect(stackChange.kind, 'stack');
      expect(stackChange.value, {
        'name': 'Вечер у моря',
        'createdMs': 10,
        'deleted': false,
      });
      expect(stackChange.wire, contains('Вечер у моря'));
      final stackId = stackChange.key;

      final entry = store.addToStack(stack, star, atMs: 11);
      final changes = recorded();
      expect(changes.first, ['song', starKey, starSong]);
      final [kind, entryKey as String, value] = changes.last;
      expect(kind, 'stackEntry');
      expect(value, {'stack': stackId, 'song': starKey, 'addedMs': 11});

      store.removeStackEntry(entry);
      expect(recorded(), rows([('stackEntry', entryKey, null)]));
    });
  });

  group('lyrics', () {
    test('a pick, an offset and a Hear language record by upload key', () {
      store.saveLyricsPick('-1_2', 'lrclib');
      store.saveLyricsPick('-1_2', 'lrclib');
      store.saveLyricsOffset('-1_2', 'lrclib', 350);
      store.saveLyricsOffset('-1_2', 'lrclib', 350);
      store.saveHearLanguage('-1_2', 'ru');
      store.saveHearLanguage('-1_2', 'ru');
      expect(
        recorded(),
        rows([
          ('lyricsPick', starKey, {'source': 'lrclib'}),
          ('lyricsOffset', '$starKey/lrclib', {'offsetMs': 350}),
          ('hearLanguage', starKey, {'language': 'ru'}),
        ]),
      );
      store.saveLyricsPick('-1_2', null);
      store.saveLyricsOffset('-1_2', 'lrclib', 0);
      store.saveHearLanguage('-1_2', null);
      expect(
        recorded(),
        rows([
          ('lyricsPick', starKey, null),
          ('lyricsOffset', '$starKey/lrclib', null),
          ('hearLanguage', starKey, null),
        ]),
      );
      // Back to Automatic when already there records nothing.
      store.saveLyricsPick('-1_2', null);
      expect(recorded(), isEmpty);
    });

    test('a fit records its starts, words and placed rows', () {
      store.saveLyricsFit(
        '-1_2',
        'lrclib',
        StoredFit(
          lyricsHash: 'h1',
          audioBytes: 4000,
          starts: const [0, 1500],
          sureShare: 0.75,
          fittedAtMs: 9,
          placed: const [1],
        ),
      );
      expect(
        recorded(),
        rows([
          (
            'lyricsFit',
            '$starKey/lrclib',
            {
              'lyricsHash': 'h1',
              'audioBytes': 4000,
              'starts': [0, 1500],
              'words': null,
              'placed': [1],
              'sureShare': 0.75,
              'fittedMs': 9,
            },
          ),
        ]),
      );
      store.saveLyricsFit('-1_2', 'lrclib', null);
      expect(recorded(), rows([('lyricsFit', '$starKey/lrclib', null)]));
    });

    test('a Hear result records the whole row, Cyrillic intact', () {
      store.saveHeardLyrics(
        '-1_2',
        HeardLyrics(
          outcome: HeardOutcome.words,
          lines: const [LyricLine('Белый снег, серый лёд', startMs: 1000)],
          words: [
            HeardWord(1.0, 1.4, 'Белый', 0.9),
            HeardWord(1.5, 1.9, 'снег', 0.8),
          ],
          model: HeardModel.gigaam,
          language: 'ru',
          confidence: 0.85,
          russianConfidence: 0.97,
          rough: false,
          wordCount: 2,
          loudSeconds: 120.5,
          heardAtMs: 33,
          audioBytes: 4000,
          bundles: 'gigaam-v3@1',
          askedLanguage: 'ru',
        ),
      );
      final change = recordedChanges().single;
      expect(change.kind, 'heard');
      expect(change.key, starKey);
      final value = change.value as Map;
      expect(value.keys, [
        'outcome',
        'body',
        'words',
        'model',
        'language',
        'confidence',
        'ruConfidence',
        'rough',
        'wordCount',
        'loudS',
        'audioBytes',
        'bundles',
        'heardMs',
        'askedLanguage',
      ]);
      expect(value['outcome'], 'words');
      expect(change.wire, contains('Белый снег, серый лёд'));
      // The body travels as the lines' JSON and reads back as lines.
      final back = SyncChange.parse(change.wire).value as Map;
      expect(
        Lyrics.linesFromJson(jsonEncode(back['body'])).single.text,
        'Белый снег, серый лёд',
      );
      store.saveHeardLyrics('-1_2', null);
      expect(recorded(), rows([('heard', starKey, null)]));
    });

    test('edits name the heads they replace; undo and forget are edits', () {
      store.saveEdit('-1_2', const [LyricLine('Первая')], atMs: 1);
      final first = recordedChanges().single;
      expect(first.kind, 'lyricsEdit');
      expect(first.base, isEmpty);
      expect((first.value as Map)['basedOn'], isNull);

      store.saveEdit(
        '-1_2',
        const [LyricLine('Вторая')],
        basedOn: 'lrclib',
        atMs: 2,
      );
      final second = recordedChanges().single;
      expect(second.base, [first.id]);
      expect((second.value as Map)['basedOn'], 'lrclib');

      store.undoEdit('-1_2');
      final undone = recordedChanges().single;
      expect(undone.base, [second.id]);
      expect(undone.wire, contains('Первая'));

      store.forgetEdit('-1_2');
      final forgotten = recordedChanges().single;
      expect(forgotten.base, [undone.id]);
      expect(forgotten.value, isNull);
    });
  });

  group('song versions', () {
    VersionChoice choice(VersionState state) => VersionChoice(
      trackId: star,
      state: state,
      fileKey: state == VersionState.none ? null : '5_6',
      fileAccessKey: state == VersionState.none ? null : 'ak',
      fileSeconds: state == VersionState.none ? null : 201.5,
      ownSeconds: 150,
      listedSec: 200,
      decidedAtMs: 1,
    );

    test('only a pick travels; an automatic choice or forget does not', () {
      store.saveVersionChoice(choice(VersionState.suggested));
      store.saveVersionChoice(choice(VersionState.none));
      store.removeVersionChoice(star);
      expect(recorded(), isEmpty);

      store.saveVersionChoice(choice(VersionState.picked));
      expect(
        recorded(),
        rows([
          ('song', starKey, starSong),
          (
            'songVersion',
            starKey,
            {
              'file': '5_6',
              'access': 'ak',
              'fileSeconds': 201.5,
              'listedSec': 200,
            },
          ),
        ]),
      );
      // VK changed the file: the app forgets the pick by itself.
      store.removeVersionChoice(star);
      expect(recorded(), isEmpty);

      store.saveVersionChoice(choice(VersionState.picked));
      recorded();
      store.removeVersionChoice(star, byUser: true);
      expect(recorded(), rows([('songVersion', starKey, null)]));
    });
  });

  group('songs', () {
    test('a VK rename of a song another change named is recorded', () {
      store.addFavorite(star, atMs: 1);
      recorded();
      store.upsertAll(vk, [
        song(
          '-1_2',
          'Кино',
          'Звезда по имени Солнце (ремастер)',
          album: 'Звезда',
        ),
      ]);
      expect(
        recorded(),
        rows([
          (
            'song',
            starKey,
            {
              'artist': 'Кино',
              'title': 'Звезда по имени Солнце (ремастер)',
              'album': 'Звезда',
              'durationSec': 200,
            },
          ),
        ]),
      );
      // The same details again, or a song no change named: nothing.
      store.upsertAll(vk, [
        song(
          '-1_2',
          'Кино',
          'Звезда по имени Солнце (ремастер)',
          album: 'Звезда',
        ),
        song('3_4', 'Ария', 'Беспечный ангел'),
      ]);
      store.upsertAll(vk, [song('3_4', 'Ария', 'Беспечный ангел (live)')]);
      expect(recorded(), isEmpty);
    });

    test('removing an account moves and drops rows without changes', () {
      store.addFavorite(star, atMs: 1);
      store.beginPlay(star, start: PlayStart.chosen, shuffle: false, atMs: 2);
      recorded();
      store.removeSource(vk);
      store.forgetFixedChoices();
      expect(recorded(), isEmpty);
    });
  });
}
