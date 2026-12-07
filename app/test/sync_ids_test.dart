import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/blake2b.dart';
import 'package:ownsemble/devices/sync_ids.dart';

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  // Expected values from Python's hashlib.blake2b (session 96, b2.py), a
  // different implementation from this one.
  group('BLAKE2b', () {
    test('matches hashlib for short, block-sized and multi-block input', () {
      expect(
        hex(blake2b(const [])),
        '786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419'
        'd25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce',
      );
      expect(
        hex(blake2b(ascii.encode('abc'))),
        'ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1'
        '7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923',
      );
      expect(
        hex(blake2b(ascii.encode('abc'), outLength: 16)),
        'cf4ab791c62b8d2b2109c90275287816',
      );
      expect(
        hex(blake2b([for (var i = 0; i < 128; i++) i])),
        '2319e3789c47e2daa5fe807f61bec2a1a6537fa03f19ff32e87eecbfd64b7e0e'
        '8ccff439ac333b040f19b0c4ddd11a61e24ac1fe0f10a039806c5dcc0da3d115',
      );
      expect(
        hex(blake2b([for (var i = 0; i < 200; i++) i % 256], outLength: 32)),
        '63c3d97a9f8894d5e043a707b0fee7f7ec4c049a23bbf1079df20b4165f9e22d',
      );
    });

    test('matches hashlib with a key', () {
      expect(
        hex(
          blake2b(
            [for (var i = 0; i < 255; i++) i],
            key: [for (var i = 0; i < 64; i++) i],
          ),
        ),
        '142709d62e28fcccd0af97fad0f8465b971e82201dc51070faa0372aa43e9248'
        '4be1c1e73ba10906d5d1853db6a4106e0a7bf9800d373d6dee2d46d62ef2a461',
      );
      expect(
        hex(
          blake2b(
            ascii.encode('token'),
            outLength: 32,
            key: ascii.encode('secret-key-0123456789'),
          ),
        ),
        '67a1f97d0f06c0a54398ee91485e4410ef14fb2d2b467bb95bd1c6b81c093cf9',
      );
    });

    test('refuses lengths outside 1..64', () {
      expect(() => blake2b(const [], outLength: 0), throwsArgumentError);
      expect(() => blake2b(const [], outLength: 65), throwsArgumentError);
      expect(
        () => blake2b(const [], key: List.filled(65, 1)),
        throwsArgumentError,
      );
    });
  });

  group('content ids', () {
    test('are BLAKE2b-128 of the wire JSON of the parts', () {
      expect(
        contentId(const ['play', 'vk:-1_2', 1700000000000]),
        '6f831229a5411e43fa579795c55f09f0',
      );
    });

    test('keep Cyrillic as UTF-8, not escaped', () {
      // Python: json.dumps(..., ensure_ascii=False).encode('utf-8').
      expect(
        contentId(const ['stack', 'Дорога домой', 1700000000123]),
        'd2b035ea82358d0f28128b174be861e2',
      );
    });

    test('differ when any part differs', () {
      final a = contentId(const ['play', 'vk:1_2', 1]);
      expect(contentId(const ['play', 'vk:1_2', 2]), isNot(a));
      expect(contentId(const ['play', 'vk:1_3', 1]), isNot(a));
      expect(contentId(const ['entry', 'vk:1_2', 1]), isNot(a));
    });
  });

  group('UUIDv7', () {
    test('carries the time, version 7 and the RFC variant', () {
      final id = uuidV7(ms: 0x0189abcdef01, random: Random(1));
      expect(
        id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(id.substring(0, 13), '0189abcd-ef01');
    });

    test('sort by time as text', () {
      final early = uuidV7(ms: 1700000000000);
      final late = uuidV7(ms: 1700000000001);
      expect(early.compareTo(late), lessThan(0));
    });

    test('are unique', () {
      final ids = {for (var i = 0; i < 1000; i++) uuidV7(ms: 5)};
      expect(ids, hasLength(1000));
    });
  });
}
