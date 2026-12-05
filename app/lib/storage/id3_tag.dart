/// The ID3v2.3 tag of readable song files (plan 13 D3): the song's title,
/// artist, album and front cover for other players and phones, and the
/// app's own id so a file the app wrote is known again.
///
/// Version 2.3 with UTF-16 text, because Windows Explorer, Windows Media
/// Player and Android's media scanner all read it; 2.4's UTF-8 is not read
/// everywhere.
library;

import 'dart:convert';
import 'dart:typed_data';

/// What a readable song file's tag says.
class SongTags {
  const SongTags({
    required this.title,
    required this.artist,
    this.album,
    this.cover,
    this.coverMime,
    this.ownId,
  });

  final String title;
  final String artist;
  final String? album;

  /// The front cover's image bytes (JPEG or PNG).
  final Uint8List? cover;

  /// The cover's type as read back ("image/jpeg"); unused when writing.
  final String? coverMime;

  /// The app's id of the song ("vk_OWNER_AUDIO"), in a TXXX frame.
  final String? ownId;
}

/// The TXXX frame's description that marks the app's id.
const _ownIdName = 'Ownsemble';

/// The image type of [bytes] as an ID3 picture's MIME type: JPEG and PNG,
/// which every player shows; null for anything else (WebP is not read by
/// most players).
String? imageMimeOf(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  return null;
}

/// [text] as UTF-16 little-endian with its byte order mark.
List<int> _utf16(String text) => [
  0xFF,
  0xFE,
  for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
];

/// One ID3v2.3 frame: 4-letter [id], plain 32-bit size, no flags.
List<int> _frame(String id, List<int> body) => [
  ...ascii.encode(id),
  (body.length >> 24) & 0xFF,
  (body.length >> 16) & 0xFF,
  (body.length >> 8) & 0xFF,
  body.length & 0xFF,
  0,
  0,
  ...body,
];

/// A text frame in UTF-16 (encoding byte 1).
List<int> _text(String id, String text) => _frame(id, [1, ..._utf16(text)]);

/// The whole tag for [tags], to put in front of the audio. The id comes
/// first, so the first few kilobytes of a file tell whose it is.
Uint8List id3v23Tag(SongTags tags) {
  // The id goes first: a long title, artist or album must not push it past
  // the first 4 KB a pass reads (review of D3).
  final frames = BytesBuilder(copy: false);
  final id = tags.ownId;
  if (id != null) {
    frames.add(_frame('TXXX', [1, ..._utf16(_ownIdName), 0, 0, ..._utf16(id)]));
  }
  frames
    ..add(_text('TIT2', tags.title))
    ..add(_text('TPE1', tags.artist));
  final album = tags.album?.trim();
  if (album != null && album.isNotEmpty) frames.add(_text('TALB', album));
  final cover = tags.cover;
  final mime = cover == null ? null : imageMimeOf(cover);
  if (cover != null && mime != null) {
    // Latin-1 description (encoding 0), MIME type, 3 = front cover, an
    // empty description, then the picture.
    frames.add(_frame('APIC', [0, ...ascii.encode(mime), 0, 3, 0, ...cover]));
  }
  final size = frames.length;
  return (BytesBuilder(copy: false)
        ..add([...ascii.encode('ID3'), 3, 0, 0])
        // The tag's size, 7 bits in each of 4 bytes, without its header.
        ..add([
          (size >> 21) & 0x7F,
          (size >> 14) & 0x7F,
          (size >> 7) & 0x7F,
          size & 0x7F,
        ])
        ..add(frames.takeBytes()))
      .takeBytes();
}

/// Text in an ID3 text encoding: 0 Latin-1, 1 UTF-16 with a byte order
/// mark, 2 UTF-16 big-endian, 3 UTF-8. Trailing zeros are dropped.
String _decode(int encoding, List<int> bytes) {
  if (encoding == 0) {
    return latin1.decode(bytes).replaceFirst(RegExp(r'\x00+$'), '');
  }
  if (encoding == 3) {
    return utf8
        .decode(bytes, allowMalformed: true)
        .replaceFirst(RegExp(r'\x00+$'), '');
  }
  var littleEndian = encoding == 1;
  var at = 0;
  if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    littleEndian = true;
    at = 2;
  } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    littleEndian = false;
    at = 2;
  }
  final units = <int>[];
  for (; at + 1 < bytes.length; at += 2) {
    units.add(
      littleEndian
          ? bytes[at] | bytes[at + 1] << 8
          : bytes[at] << 8 | bytes[at + 1],
    );
  }
  while (units.isNotEmpty && units.last == 0) {
    units.removeLast();
  }
  return String.fromCharCodes(units);
}

/// Where the zero that ends a string of [encoding] starts in [bytes] from
/// [from] (two zero bytes on an even step for UTF-16), or -1.
int _end(List<int> bytes, int from, int encoding) {
  final wide = encoding == 1 || encoding == 2;
  for (var at = from; at < bytes.length; at += wide ? 2 : 1) {
    if (bytes[at] != 0) continue;
    if (!wide) return at;
    if (at + 1 < bytes.length && bytes[at + 1] == 0) return at;
  }
  return -1;
}

/// The tag at the start of [bytes] when it is ID3v2.3, else null. Frames
/// past the end of [bytes] (the first part of a file) are skipped, so the
/// frames before them still count.
SongTags? readId3v23(List<int> bytes) {
  if (bytes.length < 10 ||
      bytes[0] != 0x49 ||
      bytes[1] != 0x44 ||
      bytes[2] != 0x33 ||
      bytes[3] != 3) {
    return null;
  }
  final size =
      (bytes[6] & 0x7F) << 21 |
      (bytes[7] & 0x7F) << 14 |
      (bytes[8] & 0x7F) << 7 |
      (bytes[9] & 0x7F);
  final end = 10 + size < bytes.length ? 10 + size : bytes.length;
  String? title, artist, album, ownId, mime;
  Uint8List? cover;
  var at = 10;
  while (at + 10 <= end && bytes[at] != 0) {
    final id = ascii.decode(bytes.sublist(at, at + 4), allowInvalid: true);
    final length =
        bytes[at + 4] << 24 |
        bytes[at + 5] << 16 |
        bytes[at + 6] << 8 |
        bytes[at + 7];
    final start = at + 10;
    if (length <= 0 || start + length > end) break;
    final body = bytes.sublist(start, start + length);
    at = start + length;
    final encoding = body[0];
    switch (id) {
      case 'TIT2':
        title = _decode(encoding, body.sublist(1));
      case 'TPE1':
        artist = _decode(encoding, body.sublist(1));
      case 'TALB':
        album = _decode(encoding, body.sublist(1));
      case 'TXXX':
        final split = _end(body, 1, encoding);
        if (split < 0) break;
        final wide = encoding == 1 || encoding == 2;
        final name = _decode(encoding, body.sublist(1, split));
        if (name == _ownIdName) {
          ownId = _decode(encoding, body.sublist(split + (wide ? 2 : 1)));
        }
      case 'APIC':
        final mimeEnd = _end(body, 1, 0);
        if (mimeEnd < 0) break;
        mime = latin1.decode(body.sublist(1, mimeEnd));
        // The picture type, then the description in the frame's encoding.
        final descEnd = _end(body, mimeEnd + 2, encoding);
        if (descEnd < 0) break;
        final wide = encoding == 1 || encoding == 2;
        cover = Uint8List.fromList(body.sublist(descEnd + (wide ? 2 : 1)));
    }
  }
  return SongTags(
    title: title ?? '',
    artist: artist ?? '',
    album: album,
    cover: cover,
    coverMime: cover == null ? null : mime,
    ownId: ownId,
  );
}

/// The app's id in a file starting with [head] (its first few kilobytes),
/// or null when the file is not one the app wrote.
String? ownIdOf(List<int> head) => readId3v23(head)?.ownId;
