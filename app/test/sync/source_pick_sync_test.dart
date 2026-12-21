// Plan 24 B3: a pick of a SoundCloud upload ("sc:<id>") travels as a
// songVersion change of format 2, so builds before it hold it unread (they
// cannot play it); a VK pick and a reset stay format 1, which every build
// reads. The format travels with each change, not with the kind.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_version.dart';

import '../sync_support.dart';

const group = '0189abcd-ef01-7000-8000-0000000000aa';

void main() {
  late Install pc;
  late Install phone;

  setUp(() {
    pc = Install(pcId, [
      song('-1_1', 'Кино', 'Группа крови'),
      song('-1_2', 'Сплин', 'Романс'),
    ], account: 1);
    phone = Install(phoneId, [
      song('-1_1', 'Кино', 'Группа крови'),
      song('-1_2', 'Сплин', 'Романс'),
    ], account: 1);
  });
  tearDown(() {
    pc.close();
    phone.close();
  });

  void pick(Install install, String file) {
    install.now += 1000;
    install.store.saveVersionChoice(
      VersionChoice(
        trackId: install.idOf('vk:-1_2'),
        state: VersionState.picked,
        fileKey: file,
        fileSeconds: 200.4,
        ownSeconds: 180,
        listedSec: 200,
        decidedAtMs: install.now,
      ),
    );
  }

  List<SyncChange> versionChanges(Install install) => [
    for (final change in install.held())
      if (change.kind == 'songVersion') change,
  ];

  test('a SoundCloud pick is format 2; a VK pick and a reset stay 1', () {
    pick(pc, '5_6');
    pick(pc, 'sc:98765');
    pc.now += 1000;
    pc.store.removeVersionChoice(pc.idOf('vk:-1_2'), byUser: true);
    expect([for (final c in versionChanges(pc)) c.format], [1, 2, 1]);
    for (final change in versionChanges(pc)) {
      expect(
        (jsonDecode(change.wire) as Map)['format'],
        change.format,
        reason: 'the wire says the same',
      );
    }
    expect(ChangeKind.songVersion.format, 2, reason: 'this build reads both');
  });

  test('this build applies a SoundCloud pick another device made', () {
    pick(pc, 'sc:98765');
    phone.takeFrom(pc);
    expect(phone.state()['versions'], {'vk:-1_2': 'sc:98765'});
    expect(phone.store.heldChanges(), 0);
  });

  test('an older build kept the SoundCloud pick unread; the update applies '
      'it once', () {
    pick(pc, '5_6');
    pick(pc, 'sc:98765');
    expect(phone.store.reapplyAfterUpdate(), 0);
    // The older build read songVersion format 1 only: it applied the VK
    // pick and held the SoundCloud one.
    final older = {
      for (final kind in ChangeKind.values) kind.name: kind.format,
      'songVersion': 1,
    };
    phone.store.writeSetting(
      LibraryMerge.readFormatsSetting,
      jsonEncode(older),
    );
    final [vkPick, scPick] = versionChanges(pc);
    phone.store.applyReceived([vkPick]);
    phone.store.changes.storeReceived(scPick);
    expect(phone.state()['versions'], {'vk:-1_2': '5_6'});

    expect(phone.store.reapplyAfterUpdate(), greaterThan(0));
    expect(phone.state()['versions'], {'vk:-1_2': 'sc:98765'});
    expect(phone.store.reapplyAfterUpdate(), 0);
  });

  test('the update does not bring back a pick the app dropped', () {
    pick(pc, '5_6');
    phone.takeFrom(pc);
    expect(phone.store.reapplyAfterUpdate(), 0);
    // The chosen file was gone: the app dropped the pick by itself, which
    // records no change.
    phone.store.removeVersionChoice(phone.idOf('vk:-1_2'));
    final older = {
      for (final kind in ChangeKind.values) kind.name: kind.format,
      'songVersion': 1,
    };
    phone.store.writeSetting(
      LibraryMerge.readFormatsSetting,
      jsonEncode(older),
    );
    expect(phone.store.reapplyAfterUpdate(), 0, reason: 'nothing was held');
    expect(phone.state()['versions'], isEmpty);
  });

  test('a later VK pick still beats an earlier SoundCloud one', () {
    pick(pc, 'sc:98765');
    pick(pc, '7_8');
    phone.takeFrom(pc);
    expect(phone.state()['versions'], {'vk:-1_2': '7_8'});
  });

  test('a snapshot carries the SoundCloud pick, and the VK pick older '
      'builds read', () {
    pick(pc, '5_6');
    pick(pc, '7_8');
    pick(pc, 'sc:98765');
    final snapshot = pc.store.writeSnapshot(group: group, number: 1);
    final picks = [
      for (final wire in snapshot.changes)
        if (SyncChange.parse(wire) case final c when c.kind == 'songVersion') c,
    ];
    expect(
      [for (final c in picks) (c.format, (c.value as Map)['file'])],
      [(1, '7_8'), (2, 'sc:98765')],
      reason: "each format's winner",
    );
    phone.store.applySnapshot(snapshot);
    expect(phone.state()['versions'], {'vk:-1_2': 'sc:98765'});
  });
}
