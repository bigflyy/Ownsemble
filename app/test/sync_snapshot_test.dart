import 'dart:io' show gzip;
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/devices/sync_snapshot.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/lyrics/lyrics.dart';

import 'sync_support.dart';

const group = '0189abcd-ef01-7000-8000-0000000000aa';

void main() {
  late Install pc;
  late Install phone;

  setUp(() {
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

  /// A fresh install, as a new device that joins the group.
  Install joining(String suffix) {
    final install = Install('0189abcd-ef01-7000-8000-0000000000$suffix', [
      song('3_4', 'Ария', 'Беспечный ангел'),
    ], account: 3);
    addTearDown(install.close);
    return install;
  }

  test('the plain form reads back exactly, Cyrillic and all', () {
    final snapshot = SyncSnapshot(
      group: group,
      by: pcId,
      number: 3,
      covers: {phoneId: 2, pcId: 5},
      changes: ['{"value":"Звезда\\nпо имени Солнце «♪»"}', '{"x":1}'],
    );
    final back = SyncSnapshot.decode(snapshot.encode());
    expect(back.group, group);
    expect(back.by, pcId);
    expect(back.number, 3);
    expect(back.covers.keys, [pcId, phoneId], reason: 'ascending');
    expect(back.covers, {pcId: 5, phoneId: 2});
    expect(back.changes, snapshot.changes);
    final lines = utf8.decode(gzip.decode(snapshot.encode())).split('\n');
    expect(jsonDecode(lines.first), {
      'protocol': 1,
      'group': group,
      'by': pcId,
      'number': 3,
      'covers': {pcId: 5, phoneId: 2},
    });
  });

  test('a snapshot of a newer protocol or no snapshot is refused', () {
    List<int> plain(Map<String, Object?> header) =>
        gzip.encode(utf8.encode(jsonEncode(header)));
    expect(
      () => SyncSnapshot.decode(
        plain({
          'protocol': 2,
          'group': group,
          'by': pcId,
          'number': 1,
          'covers': {},
        }),
      ),
      throwsFormatException,
    );
    expect(
      () => SyncSnapshot.decode(plain({'protocol': 1, 'group': group})),
      throwsFormatException,
    );
    expect(() => SyncSnapshot.decode([1, 2, 3]), throwsFormatException);
  });

  test('a new device from a snapshot and later changes shows the same', () {
    final star = pc.idOf('vk:-1_2');
    final angel = pc.idOf('vk:3_4');
    // Favorite toggled three times: only the last change is needed.
    pc.store.addFavorite(star, atMs: 1);
    pc.store.removeFavorite(star);
    pc.store.addFavorite(star, atMs: 2);
    final play = pc.store.beginPlay(
      angel,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 3,
    );
    pc.store.updatePlay(play, listenedMs: 90000, ended: PlayEnd.finished);
    final stack = pc.store.createStack('Дорога «домой»', atMs: 4);
    final entry = pc.store.addToStack(stack, star, atMs: 5);
    pc.store.addToStack(stack, angel, atMs: 6);
    pc.store.removeStackEntry(entry);
    pc.store.saveLyricsOffset('-1_2', 'lrclib', 100);
    pc.store.saveLyricsOffset('-1_2', 'lrclib', -250);
    phone.store.saveEdit('-1_2', const [LyricLine('Белый снег')], atMs: 7);
    pc.takeFrom(phone);

    final snapshot = pc.store.writeSnapshot(group: group, number: 1);
    expect(snapshot.by, pcId);
    expect(snapshot.covers, pc.store.changes.summary());
    expect(snapshot.changes.length, lessThan(pc.held().length));
    final kept = snapshot.changes.map(SyncChange.parse).toList();
    expect(
      kept.where((c) => c.kind == 'favorite').single.value,
      containsPair('on', true),
    );
    expect(kept.where((c) => c.kind == 'play'), hasLength(1));
    expect(
      kept.where((c) => c.kind == 'stackEntry' && c.value == null),
      hasLength(1),
      reason: 'a removal is kept, so the entry cannot come back',
    );
    final order = [for (final c in kept) (c.device, c.seq)];
    expect(
      order,
      [...order]..sort(
        (a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2),
      ),
    );

    // Changes made after the snapshot come as batches.
    pc.now += 1000;
    pc.store.saveLyricsOffset('-1_2', 'lrclib', 40);

    final fresh = joining('c1');
    fresh.store.applySnapshot(SyncSnapshot.decode(snapshot.encode()));
    expect(fresh.store.changes.summary()[pcId], snapshot.covers[pcId]);
    expect(fresh.store.changes.summary()[phoneId], snapshot.covers[phoneId]);
    for (final device in [pcId, phoneId]) {
      fresh.store.applyReceived(
        pc.store.changes.changesOf(
          device,
          after: fresh.store.changes.summary()[device] ?? 0,
        ),
      );
    }
    for (final key in ['favorites', 'plays', 'stacks', 'offset', 'edit']) {
      expect(fresh.state()[key], pc.state()[key], reason: key);
    }
    expect(fresh.state()['offset'], 40);
    expect(fresh.state()['stacks'], {
      'Дорога «домой»': ['vk:3_4'],
    });
  });

  test('both lyrics versions made before a sync survive a snapshot', () {
    pc.store.saveEdit('-1_2', const [LyricLine('С ПК')], atMs: 1);
    phone.now += 5;
    phone.store.saveEdit('-1_2', const [LyricLine('С телефона')], atMs: 2);
    pc.takeFrom(phone);
    final fresh = joining('c2');
    fresh.store.applySnapshot(pc.store.writeSnapshot(group: group, number: 1));
    expect(
      fresh.store.lyricsEditVersions('-1_2').map((v) => v.lines.single.text),
      ['С ПК', 'С телефона'],
    );
    // After the pick only the picked edit is needed.
    pc.now += 10;
    pc.store.saveEdit('-1_2', const [LyricLine('С ПК')], atMs: 9);
    final after = pc.store.writeSnapshot(group: group, number: 2);
    expect(
      after.changes.map(SyncChange.parse).where((c) => c.kind == 'lyricsEdit'),
      hasLength(1),
    );
  });

  test('changes this build cannot read are carried as they came', () {
    const future =
        '{"device":"$phoneId","seq":1,"kind":"mood","key":"k","format":1,'
        '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
        '"value":{"x":"Ура"}}';
    pc.store.applyReceived([SyncChange.parse(future)]);
    final snapshot = pc.store.writeSnapshot(group: group, number: 1);
    expect(snapshot.changes, contains(future));
    final fresh = joining('c3');
    fresh.store.applySnapshot(snapshot);
    expect(fresh.store.heldChanges(), 1);
  });

  test('a snapshot never lowers what a device already has', () {
    pc.store.addFavorite(pc.idOf('vk:-1_2'), atMs: 1);
    final early = pc.store.writeSnapshot(group: group, number: 1);
    pc.now += 1000;
    pc.store.removeFavorite(pc.idOf('vk:-1_2'));
    phone.takeFrom(pc);
    final before = phone.store.changes.summary();
    final ownSeq = phone.store.changes.ownSeq;
    phone.store.applySnapshot(early);
    expect(phone.store.changes.summary(), before);
    expect(phone.state()['favorites'], isEmpty, reason: 'the later stays');
    expect(phone.store.changes.ownSeq, ownSeq, reason: 'nothing recorded');
  });

  test('writing a snapshot while sync is off is refused', () {
    pc.store.changes.stop();
    expect(
      () => pc.store.writeSnapshot(group: group, number: 1),
      throwsStateError,
    );
  });
}
