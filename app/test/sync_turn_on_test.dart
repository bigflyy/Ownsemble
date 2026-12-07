import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/devices/sync_ids.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/heard_lyrics.dart';
import 'package:ownsemble/lyrics/lyrics.dart';

const deviceA = '0189abcd-ef01-7000-8000-00000000000a';
const deviceB = '0189abcd-ef01-7000-8000-00000000000b';
const viewsKey = 'library.views';

/// A library as the user has it before Turn on: plays, a favorite, a
/// Stack, lyrics work, a picked and a suggested version, two saved views.
LibraryStore libraryBeforeSync() {
  final store = LibraryStore.open(':memory:');
  final vk = store.ensureSource(TrackSource.vk, account: '42', name: 'VK');
  final [star, angel] = store.upsertAll(vk, [
    const NewTrack(
      sourceKey: '-1_2',
      artist: 'Кино',
      title: 'Звезда по имени Солнце',
      album: 'Звезда',
      durationSec: 225,
      addedAt: 0,
    ),
    const NewTrack(
      sourceKey: '3_4',
      artist: 'Ария',
      title: 'Беспечный ангел',
      durationSec: 260,
      addedAt: 0,
    ),
  ]);
  final play = store.beginPlay(
    star,
    start: PlayStart.chosen,
    shuffle: false,
    atMs: 1000,
  );
  store.updatePlay(play, listenedMs: 225000, ended: PlayEnd.finished);
  store.beginPlay(angel, start: PlayStart.auto, shuffle: true, atMs: 2000);
  store.addFavorite(star, atMs: 1500);
  final stack = store.createStack('Дорога домой', atMs: 3000);
  store.addToStack(stack, angel, atMs: 3100);
  store.addToStack(stack, angel, atMs: 3200);
  store.saveLyricsPick('-1_2', 'lrclib');
  store.saveLyricsOffset('-1_2', 'lrclib', -250);
  store.saveLyricsFit(
    '-1_2',
    'lrclib',
    StoredFit(
      lyricsHash: 'h',
      audioBytes: 9,
      starts: const [0, 900],
      sureShare: 0.5,
      fittedAtMs: 4000,
    ),
  );
  store.saveHearLanguage('3_4', 'ru');
  store.saveHeardLyrics(
    '3_4',
    HeardLyrics(
      outcome: HeardOutcome.noSinging,
      lines: const [],
      words: const [],
      model: null,
      language: null,
      confidence: 0,
      russianConfidence: 0.9,
      rough: false,
      wordCount: 0,
      loudSeconds: 0.4,
      heardAtMs: 5000,
    ),
  );
  store.saveEdit('-1_2', const [LyricLine('Старая правка')], atMs: 6000);
  store.saveEdit('-1_2', const [LyricLine('Новая правка')], atMs: 6100);
  store.saveVersionChoice(
    VersionChoice(
      trackId: star,
      state: VersionState.picked,
      fileKey: '7_8',
      fileAccessKey: 'ak',
      fileSeconds: 226,
      ownSeconds: 180,
      listedSec: 225,
      decidedAtMs: 7000,
    ),
  );
  store.saveVersionChoice(
    VersionChoice(
      trackId: angel,
      state: VersionState.suggested,
      fileKey: '9_9',
      fileSeconds: 261,
      ownSeconds: 200,
      listedSec: 260,
      decidedAtMs: 7100,
    ),
  );
  // As a build before text view ids kept them.
  store.writeSetting(
    viewsKey,
    jsonEncode([
      {'id': 1, 'name': 'Русский рок', 'sort': 'plays', 'desc': true},
      {'id': 2, 'name': 'Ночь', 'sort': 'title', 'desc': false},
    ]),
  );
  return store;
}

void main() {
  late LibraryStore store;

  setUp(() {
    store = libraryBeforeSync();
    store.changes.wallMs = () => 1700000000000;
  });
  tearDown(() => store.close());

  List<SyncChange> recordedBy(String device) => store.changes.changesOf(device);

  test('every item becomes one change, stamped with its own time', () {
    store.changes.start(const DeviceIdentity(deviceA));
    final count = store.recordExistingRows(viewsKey: viewsKey);
    final changes = recordedBy(deviceA);
    expect(count, changes.length);
    final byKind = <String, List<SyncChange>>{};
    for (final change in changes) {
      (byKind[change.kind] ??= []).add(change);
    }
    expect(
      {for (final e in byKind.entries) e.key: e.value.length},
      {
        'song': 2,
        'play': 2,
        'favorite': 1,
        'stack': 1,
        'stackEntry': 2,
        'lyricsPick': 1,
        'lyricsOffset': 1,
        'lyricsFit': 1,
        'hearLanguage': 1,
        'heard': 1,
        'lyricsEdit': 1,
        'songVersion': 1,
        'savedView': 2,
      },
    );

    final star = byKind['play']!.firstWhere(
      (c) => (c.value as Map)['atMs'] == 1000,
    );
    expect(star.key, contentId(['play', 'vk:-1_2', 1000]));
    expect(star.hlc, const Hlc(1000, 0));
    expect(star.value, {
      'song': 'vk:-1_2',
      'atMs': 1000,
      'started': 'chosen',
      'shuffle': false,
      'heardMs': 225000,
      'ended': 'finished',
    });
    final stack = byKind['stack']!.single;
    expect(stack.key, contentId(['stack', 'Дорога домой', 3000]));
    expect(stack.hlc, const Hlc(3000, 0));
    expect(stack.wire, contains('Дорога домой'));
    expect(
      byKind['stackEntry']!.map((c) => c.key),
      unorderedEquals([
        contentId(['entry', stack.key, 'vk:3_4', 3100]),
        contentId(['entry', stack.key, 'vk:3_4', 3200]),
      ]),
    );
    expect(byKind['favorite']!.single.hlc, const Hlc(1500, 0));
    expect(byKind['lyricsFit']!.single.hlc, const Hlc(4000, 0));
    expect(byKind['heard']!.single.hlc, const Hlc(5000, 0));
    final edit = byKind['lyricsEdit']!.single;
    expect(edit.hlc, const Hlc(6100, 0));
    expect(edit.wire, contains('Новая правка'));
    expect(edit.wire, isNot(contains('Старая правка')));
    expect(byKind['songVersion']!.single.key, 'vk:-1_2');
    expect(byKind['songVersion']!.single.hlc, const Hlc(7000, 0));
    for (final song in byKind['song']!) {
      expect(song.hlc, const Hlc(0, 0), reason: 'any real rename wins');
    }
    final views = byKind['savedView']!;
    expect(views.map((c) => (c.value as Map)['name']), ['Русский рок', 'Ночь']);
    expect(views.first.value, {
      'id': views.first.key,
      'name': 'Русский рок',
      'sort': 'plays',
      'desc': true,
      'createdMs': 0,
    });
    expect(
      views.first.key,
      savedViewSyncId({
        'id': 1,
        'name': 'Русский рок',
        'sort': 'plays',
        'desc': true,
      }),
    );
  });

  test('a library restored on a new install gives the same ids', () {
    store.changes.start(const DeviceIdentity(deviceA));
    store.recordExistingRows(viewsKey: viewsKey);
    final restored = libraryBeforeSync();
    addTearDown(restored.close);
    restored.changes.start(const DeviceIdentity(deviceB));
    restored.recordExistingRows(viewsKey: viewsKey);
    Set<String> keys(LibraryStore s, String device) => {
      for (final c in s.changes.changesOf(device)) '${c.kind} ${c.key}',
    };
    expect(keys(restored, deviceB), keys(store, deviceA));
  });

  test('items already held are not recorded again', () {
    store.changes.start(const DeviceIdentity(deviceA));
    store.recordExistingRows(viewsKey: viewsKey);
    final before = recordedBy(deviceA).length;
    expect(store.recordExistingRows(viewsKey: viewsKey), 0);
    expect(recordedBy(deviceA), hasLength(before));
  });

  test('later edits of those items replace them by the usual path', () {
    store.changes.start(const DeviceIdentity(deviceA));
    store.recordExistingRows(viewsKey: viewsKey);
    final play = store.history().firstWhere((h) => h.playedAtMs == 2000);
    store.updatePlay(play.id, listenedMs: 9000, ended: PlayEnd.skipped);
    final last = recordedBy(deviceA).last;
    expect(last.kind, 'play');
    expect(last.key, store.playSyncId(play.id));
    expect(last.hlc > const Hlc(2000, 0), isTrue);
  });

  test('two plays of a song in the same millisecond keep apart', () {
    // Review 96 #6: a unique clash would fail every Turn-on for good.
    final star = store.history().firstWhere((h) => h.playedAtMs == 1000);
    store.addPlays([(star.trackId, 1000, 5000, 'skipped')]);
    final entries = store.stacks().single.id;
    final angel = store.history().firstWhere((h) => h.playedAtMs == 2000);
    store.addToStack(entries, angel.trackId, atMs: 3100);
    store.changes.start(const DeviceIdentity(deviceA));
    store.recordExistingRows(viewsKey: viewsKey);
    final changes = recordedBy(deviceA);
    expect(changes.where((c) => c.kind == 'play'), hasLength(3));
    expect(changes.where((c) => c.kind == 'stackEntry'), hasLength(3));
    expect({
      for (final c in changes) '${c.kind} ${c.key}',
    }, hasLength(changes.length));
  });

  test('does nothing while sync is off', () {
    expect(store.recordExistingRows(viewsKey: viewsKey), 0);
    expect(store.playSyncId(store.history().first.id), isNull);
  });
}
