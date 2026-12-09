import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/lyrics/fitted_lines.dart';
import 'package:ownsemble/lyrics/lyrics.dart';

import 'sync_support.dart';

void main() {
  late Install pc;
  late Install phone;

  setUp(() {
    // The PC's account has both songs; the phone's account only the star.
    pc = Install(pcId, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
      song('3_4', 'Ария', 'Беспечный ангел'),
    ], account: 1);
    phone = Install(phoneId, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
    ], account: 2);
  });
  tearDown(() {
    pc.close();
    phone.close();
  });

  test('a favorite and a play reach the other device', () {
    final star = pc.idOf('vk:-1_2');
    pc.store.addFavorite(star, atMs: 5);
    final play = pc.store.beginPlay(
      star,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 10,
    );
    pc.store.updatePlay(play, listenedMs: 150000, ended: PlayEnd.finished);
    phone.takeFrom(pc);
    expect(phone.state()['favorites'], ['vk:-1_2']);
    expect(phone.state()['plays'], pc.state()['plays']);
    expect(phone.store.history().single.trackId, phone.idOf('vk:-1_2'));
    expect(phone.store.history().single.listenedMs, 150000);
  });

  test('a song the other device never had shows by name in History', () {
    final angel = pc.idOf('vk:3_4');
    pc.store.beginPlay(angel, start: PlayStart.chosen, shuffle: true, atMs: 7);
    phone.takeFrom(pc);
    final shown = phone.store.loadRemoved().single;
    expect(shown.artist, 'Ария');
    expect(shown.title, 'Беспечный ангел');
    expect(shown.isGone, isTrue);
    expect(phone.store.loadAll().map((t) => t.title), [
      'Звезда по имени Солнце',
    ]);
    expect(phone.store.history().single.trackId, shown.id);
  });

  test('the later change wins whichever comes first', () {
    pc.store.addFavorite(pc.idOf('vk:-1_2'), atMs: 1);
    phone.now += 1000;
    phone.store.addFavorite(phone.idOf('vk:-1_2'), atMs: 2);
    phone.store.removeFavorite(phone.idOf('vk:-1_2'));
    pc.takeFrom(phone);
    phone.takeFrom(pc);
    expect(pc.state()['favorites'], isEmpty);
    expect(phone.state()['favorites'], isEmpty);
  });

  test('applying records nothing and repeats change nothing', () {
    pc.store.addFavorite(pc.idOf('vk:-1_2'), atMs: 1);
    final before = phone.store.changes.ownSeq;
    phone.takeFrom(pc);
    phone.takeFrom(pc);
    expect(phone.store.changes.ownSeq, before);
    expect(phone.store.favorites(), hasLength(1));
  });

  test('Stacks with Cyrillic names, entries in order, a removal', () {
    final stack = pc.store.createStack('Дорога домой «вечер»', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:-1_2'), atMs: 2);
    final angel = pc.store.addToStack(stack, pc.idOf('vk:3_4'), atMs: 3);
    phone.takeFrom(pc);
    expect(phone.state()['stacks'], {
      'Дорога домой «вечер»': ['vk:3_4', 'vk:-1_2'],
    });
    pc.store.removeStackEntry(angel);
    phone.takeFrom(pc);
    expect(phone.state()['stacks'], {
      'Дорога домой «вечер»': ['vk:-1_2'],
    });
  });

  test('an entry that comes before its Stack is kept and named later', () {
    final stack = pc.store.createStack('Ночь', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:-1_2'), atMs: 2);
    final changes = pc.held();
    phone.store.applyReceived(changes.where((c) => c.kind != 'stack'));
    phone.store.applyReceived(changes.where((c) => c.kind == 'stack'));
    expect(phone.state()['stacks'], {
      'Ночь': ['vk:-1_2'],
    });
  });

  test('a deleted Stack stays deleted whichever order changes come in', () {
    final stack = pc.store.createStack('Удалённый', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:-1_2'), atMs: 2);
    final id = pc.held().singleWhere((c) => c.kind == 'stack').key;
    pc.now += 1000;
    pc.store.changes.record(ChangeKind.stack, id, {
      'name': 'Удалённый',
      'createdMs': 1,
      'deleted': true,
    });
    final changes = pc.held();
    final deletion = changes.last;
    final rest = changes.take(changes.length - 1).toList();
    // Deletion first, the entry after it; and the other way round.
    phone.store.applyReceived([deletion]);
    phone.store.applyReceived(rest);
    final third = Install('0189abcd-ef01-7000-8000-0000000000d1', [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
    ], account: 3);
    addTearDown(third.close);
    third.store.applyReceived(rest);
    third.store.applyReceived([deletion]);
    expect(phone.state()['stacks'], isEmpty);
    expect(third.state()['stacks'], isEmpty);

    // A later change keeps the Stack again: its entry comes back.
    pc.now += 1000;
    pc.store.changes.record(ChangeKind.stack, id, {
      'name': 'Вернулся',
      'createdMs': 1,
      'deleted': false,
    });
    phone.takeFrom(pc);
    third.takeFrom(pc);
    for (final install in [phone, third]) {
      expect(install.state()['stacks'], {
        'Вернулся': ['vk:-1_2'],
      });
    }
  });

  test('an entry added after a deletion brings the Stack back', () {
    final stack = pc.store.createStack('Лето', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:3_4'), atMs: 2);
    phone.takeFrom(pc);
    final id = pc.held().singleWhere((c) => c.kind == 'stack').key;
    pc.now += 1000;
    pc.store.changes.record(ChangeKind.stack, id, {
      'name': 'Лето',
      'createdMs': 1,
      'deleted': true,
    });
    // The phone had not seen the deletion and added a song a bit later.
    phone.now += 2000;
    final phoneStack = phone.store.stacks().single.id;
    final added = phone.store.addToStack(
      phoneStack,
      phone.idOf('vk:-1_2'),
      atMs: 3,
    );
    final all = [...pc.held(), ...phone.held()];
    for (final seed in [1, 2, 3, 4]) {
      final third = Install('0189abcd-ef01-7000-8000-0000000000e$seed', [
        song('3_4', 'Ария', 'Беспечный ангел'),
      ], account: 3);
      addTearDown(third.close);
      for (final change in [...all]..shuffle(Random(seed))) {
        third.store.applyReceived([change]);
      }
      expect(third.state()['stacks'], {
        'Лето': ['vk:-1_2', 'vk:3_4'],
      }, reason: 'seed $seed');
    }
    // Taking that entry off again leaves the deletion in force.
    phone.now += 1000;
    phone.store.removeStackEntry(added);
    final third = Install('0189abcd-ef01-7000-8000-0000000000f1', [
      song('3_4', 'Ария', 'Беспечный ангел'),
    ], account: 3);
    addTearDown(third.close);
    third.store.applyReceived(all);
    third.store.applyReceived(phone.held());
    expect(third.state()['stacks'], isEmpty);
  });

  test('a favorite removed for a song not here makes no row', () {
    pc.store.addFavorite(pc.idOf('vk:3_4'), atMs: 1);
    pc.store.removeFavorite(pc.idOf('vk:3_4'));
    final unfavorite = pc.held().where((c) => c.kind == 'favorite').last;
    phone.store.applyReceived([unfavorite]);
    expect(phone.store.trackOfSong('vk:3_4'), isNull);
    expect(phone.store.loadRemoved(), isEmpty);
  });

  test('what came for a song moves to its row once VK sync adds it', () {
    final angel = pc.idOf('vk:3_4');
    pc.store.addFavorite(angel, atMs: 1);
    pc.store.beginPlay(angel, start: PlayStart.chosen, shuffle: false, atMs: 2);
    final stack = pc.store.createStack('Ангелы', atMs: 3);
    pc.store.addToStack(stack, angel, atMs: 4);
    pc.store.saveVersionChoice(
      VersionChoice(
        trackId: angel,
        state: VersionState.picked,
        fileKey: '7_8',
        fileSeconds: 201,
        ownSeconds: 150,
        listedSec: 200,
        decidedAtMs: 5,
      ),
    );
    phone.takeFrom(pc);
    final hidden = phone.store.trackOfSong('vk:3_4')!;
    expect(phone.store.isElsewhere(hidden), isTrue);
    expect(phone.state()['versions'], isEmpty, reason: 'not playable here');

    // The phone's account gets the song: its own VK sync adds the row.
    phone.store.upsertAll(phone.source, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
      song('3_4', 'Ария', 'Беспечный ангел'),
    ]);
    final own = phone.store.trackOfSong('vk:3_4')!;
    expect(own, isNot(hidden));
    expect(phone.store.isElsewhere(own), isFalse);
    expect(phone.store.loadRemoved(), isEmpty, reason: 'hidden row gone');
    expect(phone.store.history().single.trackId, own);
    expect(phone.store.favorites().single.trackId, own);
    expect(phone.state()['stacks'], {
      'Ангелы': ['vk:3_4'],
    });
    expect(phone.state()['versions'], {'vk:3_4': '7_8'});
    expect(phone.store.changes.ownSeq, 0, reason: 'nothing recorded');
  });

  test('a play from another device is never gone on with here', () {
    pc.store.beginPlay(
      pc.idOf('vk:-1_2'),
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 10,
    );
    phone.takeFrom(pc);
    expect(phone.store.history(), hasLength(1));
    expect(phone.store.lastPlay(), isNull);
    final mine = phone.store.beginPlay(
      phone.idOf('vk:-1_2'),
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 5,
    );
    expect(phone.store.lastPlay()!.id, mine, reason: 'older, but its own');
    phone.store.changes.stop();
    expect(phone.store.lastPlay()!.playedAtMs, 10, reason: 'sync off: all');
  });

  test('a change this build cannot write leaves the rest applied', () {
    final broken = SyncChange.parse(
      '{"device":"$pcId","seq":1,"kind":"stackEntry","key":"e1","format":1,'
      '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
      '"value":{"stack":"s1","addedMs":1}}',
    );
    final good = SyncChange.parse(
      '{"device":"$pcId","seq":2,"kind":"favorite","key":"vk:-1_2",'
      '"format":1,"at":{"ms":2,"offset":0},"hlc":{"ms":2,"n":0},"base":[],'
      '"value":{"on":true,"addedMs":2}}',
    );
    expect(phone.store.applyReceived([broken, good]), 2);
    expect(phone.state()['favorites'], ['vk:-1_2']);
    expect(phone.store.unappliedItems, {'stackEntry e1'});
    expect(phone.store.changes.summary()[pcId], 2, reason: 'both held');
    expect(phone.store.stacks(), isEmpty, reason: 'rolled back whole');
  });

  test('Stacks list in creation order on every device', () {
    pc.store.createStack('Первый', atMs: 10);
    phone.store.createStack('Второй', atMs: 50);
    pc.takeFrom(phone);
    phone.takeFrom(pc);
    for (final install in [pc, phone]) {
      expect(install.store.stacks().map((s) => s.name), ['Первый', 'Второй']);
    }
  });

  test('lyrics work reaches the other device', () {
    pc.store.saveLyricsPick('-1_2', 'lrclib');
    pc.store.saveLyricsOffset('-1_2', 'lrclib', -300);
    pc.store.saveLyricsFit(
      '-1_2',
      'lrclib',
      StoredFit(
        lyricsHash: 'h',
        audioBytes: 9,
        starts: const [0, 1200],
        sureShare: 0.5,
        fittedAtMs: 3,
      ),
    );
    pc.store.saveHearLanguage('-1_2', 'ru');
    pc.store.saveEdit('-1_2', const [
      LyricLine('Белый снег, серый лёд'),
    ], atMs: 4);
    phone.takeFrom(pc);
    final state = phone.state();
    expect(state['pick'], 'lrclib');
    expect(state['offset'], -300);
    expect(state['fit'], [0, 1200]);
    expect(state['language'], 'ru');
    expect(state['edit'], ['Белый снег, серый лёд']);
    pc.store.saveLyricsPick('-1_2', null);
    pc.store.forgetEdit('-1_2');
    phone.takeFrom(pc);
    expect(phone.state()['pick'], isNull);
    expect(phone.state()['edit'], isNull);
  });

  test('lyrics edited on two devices before they synced keep both', () {
    pc.store.saveEdit('-1_2', const [LyricLine('С ПК')], atMs: 1);
    phone.now += 5;
    phone.store.saveEdit('-1_2', const [LyricLine('С телефона')], atMs: 2);
    pc.takeFrom(phone);
    phone.takeFrom(pc);
    for (final install in [pc, phone]) {
      final versions = install.store.lyricsEditVersions('-1_2');
      expect(versions.map((v) => v.lines.single.text), ['С ПК', 'С телефона']);
      expect(install.state()['edit'], ['С телефона'], reason: 'the later');
    }
    // The pick is an edit on top of both: one version again everywhere.
    pc.store.saveEdit('-1_2', const [LyricLine('С ПК')], atMs: 9);
    phone.takeFrom(pc);
    expect(phone.store.lyricsEditVersions('-1_2'), hasLength(1));
    expect(phone.state()['edit'], ['С ПК']);
  });

  test('a picked song version travels; going back to Automatic too', () {
    final star = pc.idOf('vk:-1_2');
    pc.store.saveVersionChoice(
      VersionChoice(
        trackId: star,
        state: VersionState.picked,
        fileKey: '7_8',
        fileSeconds: 201,
        ownSeconds: 150,
        listedSec: 200,
        decidedAtMs: 1,
      ),
    );
    phone.takeFrom(pc);
    expect(phone.state()['versions'], {'vk:-1_2': '7_8'});
    pc.store.removeVersionChoice(star, byUser: true);
    phone.takeFrom(pc);
    expect(phone.state()['versions'], isEmpty);
  });

  test('saved views travel with their Cyrillic names', () {
    const view = {'id': 'v1', 'name': 'Русский рок', 'createdMs': 5};
    pc.store.saveViews(viewsKey, jsonEncode([view]), 'v1', view);
    phone.takeFrom(pc);
    expect(jsonDecode(phone.store.readSetting(viewsKey)!), [view]);
    pc.store.saveViews(viewsKey, '[]', 'v1', null);
    phone.takeFrom(pc);
    expect(jsonDecode(phone.store.readSetting(viewsKey)!), isEmpty);
  });

  test('device names are read from their changes', () {
    pc.store.changes.record(ChangeKind.device, pcId, {'name': 'ПК'});
    phone.takeFrom(pc);
    expect(phone.store.deviceNames(), {pcId: 'ПК'});
  });

  test('a change of a kind or format this build does not read is held', () {
    final future = SyncChange.parse(
      '{"device":"$pcId","seq":1,"kind":"mood","key":"k","format":1,'
      '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
      '"value":{"x":1}}',
    );
    final newer = SyncChange.parse(
      '{"device":"$pcId","seq":2,"kind":"favorite","key":"vk:-1_2",'
      '"format":2,"at":{"ms":2,"offset":0},"hlc":{"ms":2,"n":0},"base":[],'
      '"value":{"on":true,"addedMs":2,"stars":5}}',
    );
    phone.store.applyReceived([future, newer]);
    expect(phone.store.heldChanges(), 2);
    expect(phone.state()['favorites'], isEmpty);
    expect(phone.store.changes.summary()[pcId], 2, reason: 'still held');
  });

  test('Stack songs added in the same millisecond keep one order', () {
    // Found by the real check F1a: the tie went to each device's own row
    // id, so a device that got the entries in another order (a snapshot
    // lists them by key) showed the two songs swapped.
    final stack = pc.store.createStack('Смесь', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:-1_2'), atMs: 2);
    pc.store.addToStack(stack, pc.idOf('vk:3_4'), atMs: 2);
    final changes = pc.held();
    phone.store.applyReceived([
      ...changes.where((c) => c.kind != 'stackEntry'),
      ...changes.where((c) => c.kind == 'stackEntry').toList().reversed,
    ]);
    expect(phone.state()['stacks'], pc.state()['stacks']);
  });

  test('the newer-format test hook makes the other device hold it', () {
    final before = pc.store.changes.ownSeq;
    debugFormatAhead = 1;
    addTearDown(() => debugFormatAhead = 0);
    pc.store.addFavorite(pc.idOf('vk:-1_2'), atMs: 1);
    debugFormatAhead = 0;
    // The favorite, and the song change naming it when none was held.
    final ahead = pc.store.changes.ownSeq - before;
    expect(ahead, inInclusiveRange(1, 2));
    pc.store.addFavorite(pc.idOf('vk:3_4'), atMs: 2);
    phone.takeFrom(pc);
    expect(phone.store.heldChanges(), ahead);
    expect(
      phone.state()['favorites'],
      hasLength(1),
      reason: 'the change of the current format is applied',
    );
  });

  test('both devices end the same in any order, with repeats', () {
    final stack = pc.store.createStack('Смесь', atMs: 1);
    pc.store.addToStack(stack, pc.idOf('vk:3_4'), atMs: 2);
    pc.store.addFavorite(pc.idOf('vk:3_4'), atMs: 3);
    pc.store.saveLyricsOffset('-1_2', 'lrclib', 100);
    phone.now += 10;
    phone.store.addFavorite(phone.idOf('vk:-1_2'), atMs: 4);
    phone.store.saveLyricsOffset('-1_2', 'lrclib', 250);
    phone.store.beginPlay(
      phone.idOf('vk:-1_2'),
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 5,
    );
    final all = [...pc.held(), ...phone.held()];
    for (final seed in [1, 2, 3]) {
      final third = Install('0189abcd-ef01-7000-8000-0000000000c$seed', [
        song('3_4', 'Ария', 'Беспечный ангел'),
      ], account: 3);
      addTearDown(third.close);
      final shuffled = [...all, ...all.take(3)]..shuffle(Random(seed));
      for (final change in shuffled) {
        third.store.applyReceived([change]);
      }
      pc.takeFrom(phone);
      phone.takeFrom(pc);
      for (final key in ['favorites', 'plays', 'stacks', 'offset']) {
        expect(third.state()[key], pc.state()[key], reason: '$key $seed');
        expect(phone.state()[key], pc.state()[key], reason: '$key $seed');
      }
    }
    expect(pc.state()['offset'], 250);
  });

  test('a received stamp moves the clock unless it is far ahead', () {
    pc.now += 60000;
    pc.store.addFavorite(pc.idOf('vk:-1_2'), atMs: 1);
    phone.takeFrom(pc);
    final mine = phone.store.changes.record(ChangeKind.device, phoneId, {
      'name': 'Redmi',
    })!;
    expect(mine.hlc > pc.held().last.hlc, isTrue);

    final far = SyncChange.write(
      device: pcId,
      seq: pc.store.changes.ownSeq + 1,
      kind: ChangeKind.device,
      key: pcId,
      atMs: 1,
      offsetSec: 0,
      hlc: Hlc(phone.now + 365 * 24 * 3600 * 1000, 0),
      value: {'name': 'PC'},
    );
    phone.store.applyReceived([far]);
    final next = phone.store.changes.record(ChangeKind.device, phoneId, {
      'name': 'Redmi 2',
    })!;
    expect(next.hlc.ms, lessThan(phone.now + 120000));
  });
}
