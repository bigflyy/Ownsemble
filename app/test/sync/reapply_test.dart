// Held changes applied once after an app update (plan 15 E1c;
// docs/SYNC-PROTOCOL.md section 9): a change an older build kept unread is
// otherwise applied only when another change of its item arrives.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';

import '../sync_support.dart';

void main() {
  late Install phone;

  setUp(() {
    phone = Install(phoneId, [
      song('-1_1', 'Кино', 'Группа крови'),
      song('-1_2', 'Mira', 'Slow'),
    ], account: 1);
  });
  tearDown(() => phone.close());

  SyncChange favoriteFromPc(int seq) => SyncChange.write(
    device: pcId,
    seq: seq,
    kind: ChangeKind.favorite,
    key: 'vk:-1_2',
    atMs: 1,
    offsetSec: 0,
    hlc: const Hlc(5000, 0),
    value: {'on': true, 'addedMs': 5000},
  );

  test('a kind the last build could not read is applied once', () {
    // The first build that syncs notes what it reads.
    expect(phone.store.reapplyAfterUpdate(), 0);
    // An older build that read no favorites kept this one unread.
    final older = {
      for (final kind in ChangeKind.values) kind.name: kind.format,
      'favorite': 0,
    };
    phone.store.writeSetting(
      LibraryMerge.readFormatsSetting,
      jsonEncode(older),
    );
    phone.store.changes.storeReceived(favoriteFromPc(1));
    expect(phone.store.favorites(), isEmpty);

    // The updated build applies it, and only once.
    expect(phone.store.reapplyAfterUpdate(), 1);
    expect(
      [
        for (final f in phone.store.favorites())
          phone.store.songKeyOf(f.trackId),
      ],
      ['vk:-1_2'],
    );
    expect(phone.store.reapplyAfterUpdate(), 0);
  });
}
