import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/hybrid_clock.dart';
import 'package:ownsemble/devices/sync_change.dart';

void main() {
  const device = '0189abcd-ef01-7000-8000-000000000001';

  test('a change is written in the wire order with no spaces', () {
    final change = SyncChange.write(
      device: device,
      seq: 3,
      kind: ChangeKind.stack,
      key: 'd2b035ea82358d0f28128b174be861e2',
      atMs: 1700000000123,
      offsetSec: 10800,
      hlc: const Hlc(1700000000123, 0),
      value: {
        'name': 'Дорога домой',
        'createdMs': 1700000000123,
        'deleted': false,
      },
    );
    expect(
      change.wire,
      '{"device":"$device","seq":3,"kind":"stack",'
      '"key":"d2b035ea82358d0f28128b174be861e2","format":1,'
      '"at":{"ms":1700000000123,"offset":10800},'
      '"hlc":{"ms":1700000000123,"n":0},"base":[],'
      '"value":{"name":"Дорога домой","createdMs":1700000000123,'
      '"deleted":false}}',
    );
  });

  test('Cyrillic survives the round trip byte for byte', () {
    final change = SyncChange.write(
      device: device,
      seq: 1,
      kind: ChangeKind.savedView,
      key: 'v1',
      atMs: 1,
      offsetSec: 0,
      hlc: const Hlc(1, 0),
      value: {'name': 'Ёлка «зима» — 2024', 'createdMs': 1},
    );
    final bytes = utf8.encode(change.wire);
    final back = SyncChange.parse(utf8.decode(bytes));
    expect(back.wire, change.wire);
    expect(utf8.encode(back.wire), bytes);
    expect((back.value as Map)['name'], 'Ёлка «зима» — 2024');
    expect(change.wire, isNot(contains(r'\u')));
  });

  test('a removal writes value null and a lyrics edit its base', () {
    final change = SyncChange.write(
      device: device,
      seq: 9,
      kind: ChangeKind.lyricsEdit,
      key: 'vk:1_2',
      atMs: 5,
      offsetSec: -3600,
      hlc: const Hlc(6, 2),
      base: const ['a:1', 'b:4'],
      value: null,
    );
    expect(change.wire, endsWith('"base":["a:1","b:4"],"value":null}'));
    final back = SyncChange.parse(change.wire);
    expect(back.device, device);
    expect(back.seq, 9);
    expect(back.kind, 'lyricsEdit');
    expect(back.key, 'vk:1_2');
    expect(back.format, 1);
    expect(back.atMs, 5);
    expect(back.offsetSec, -3600);
    expect(back.hlc, const Hlc(6, 2));
    expect(back.base, ['a:1', 'b:4']);
    expect(back.value, isNull);
    expect(back.id, '$device:9');
  });

  test('parse keeps the exact text it was given', () {
    // Another build may write fields this one does not know.
    const text =
        '{"device":"d","seq":1,"kind":"future","key":"k","format":4,'
        '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
        '"value":{"x":1},"extra":true}';
    final change = SyncChange.parse(text);
    expect(change.wire, text);
    expect(change.kind, 'future');
    expect(change.format, 4);
  });

  test('parse refuses text that is not a change', () {
    expect(() => SyncChange.parse('[]'), throwsFormatException);
    expect(() => SyncChange.parse('{"device":"d"}'), throwsFormatException);
    expect(
      () => SyncChange.parse(
        '{"device":"d","seq":"1","kind":"play","key":"k","format":1,'
        '"at":{"ms":1,"offset":0},"hlc":{"ms":1,"n":0},"base":[],'
        '"value":null}',
      ),
      throwsFormatException,
    );
  });
}
