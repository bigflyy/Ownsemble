import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/storage/id3_tag.dart';

/// Plan 13 D3: the ID3v2.3 tag readable song files carry, so other players
/// and phones show the song's name, artist, album and cover.

/// A small JPEG-looking picture (only its first bytes matter here).
final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4, 5]);

void main() {
  test(
    'a tag holds title, artist, album, cover and our id, Cyrillic intact',
    () {
      final tag = id3v23Tag(
        SongTags(
          title: 'Искала',
          artist: 'Земфира',
          album: 'Прости меня моя любовь',
          cover: _jpeg,
          ownId: 'vk_1_2',
        ),
      );
      expect(ascii.decode(tag.sublist(0, 3)), 'ID3');
      expect(tag[3], 3, reason: 'version 2.3, which Windows and phones read');
      expect(audioStartOf(tag), tag.length, reason: 'the size covers the tag');

      final back = readId3v23(tag)!;
      expect(back.title, 'Искала');
      expect(back.artist, 'Земфира');
      expect(back.album, 'Прости меня моя любовь');
      expect(back.cover, _jpeg);
      expect(back.coverMime, 'image/jpeg');
      expect(back.ownId, 'vk_1_2');
    },
  );

  test('emoji and other characters beyond 16 bits survive', () {
    final tag = id3v23Tag(const SongTags(title: 'Love 💔 song', artist: 'A'));
    expect(readId3v23(tag)!.title, 'Love 💔 song');
  });

  test('no album and no cover: those frames are left out', () {
    final back = readId3v23(
      id3v23Tag(const SongTags(title: 'T', artist: 'A')),
    )!;
    expect(back.album, isNull);
    expect(back.cover, isNull);
    expect(back.ownId, isNull);
  });

  test('a PNG cover is marked as PNG, a WebP one is left out', () {
    final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 1]);
    expect(
      readId3v23(id3v23Tag(SongTags(title: 'T', artist: 'A', cover: png)))!
          .coverMime,
      'image/png',
    );
    final webp = Uint8List.fromList([
      ...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBP'), //
    ]);
    expect(imageMimeOf(webp), isNull);
    expect(
      readId3v23(id3v23Tag(SongTags(title: 'T', artist: 'A', cover: webp)))!
          .cover,
      isNull,
    );
  });

  test('our id is found in the first bytes of a file, before the cover', () {
    final tag = id3v23Tag(
      SongTags(
        title: 'T',
        artist: 'A',
        cover: Uint8List(200000)..setAll(0, _jpeg),
        ownId: 'vk_5_6',
      ),
    );
    expect(ownIdOf(tag.sublist(0, 4096)), 'vk_5_6');
  });

  test('a file without a tag, or with another tag, has no id of ours', () {
    expect(ownIdOf([0xFF, 0xFB, 0x90, 0x00, 1, 2, 3, 4, 5, 6, 7, 8]), isNull);
    // VK's own tag: ID3v2.4 with only the encoder's name.
    final vk = [
      ...ascii.encode('ID3'), 4, 0, 0, 0, 0, 0, 24, //
      ...ascii.encode('TSSE'), 0, 0, 0, 14, 0, 0, //
      3, ...ascii.encode('Lavf58.76.10'), 0,
    ];
    expect(ownIdOf(vk), isNull);
    expect(readId3v23(vk), isNull, reason: 'not version 2.3');
  });

  test('our id comes first, so even a very long title leaves it in 4 KB', () {
    final long = 'Очень длинное название ' * 120;
    final tag = id3v23Tag(
      SongTags(title: long, artist: long, album: long, ownId: 'vk_9_9'),
    );
    expect(tag.length, greaterThan(8192));
    expect(ownIdOf(tag.sublist(0, 4096)), 'vk_9_9');
  });
}
