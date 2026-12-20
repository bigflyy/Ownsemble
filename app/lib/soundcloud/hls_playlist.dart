/// A SoundCloud song's HLS playlist (plan 24 B1): an init part and the
/// audio parts of a fragmented MP4 (AAC), each a few seconds long.
///
/// The playlist and its part links are signed and short-lived: they are
/// held in memory for one play or download, never stored or logged.
library;

/// One audio part: where it is and how long it plays.
class HlsPart {
  const HlsPart(this.uri, this.seconds);

  final Uri uri;
  final double seconds;
}

/// A whole song's playlist: the init part (the MP4 header every part needs)
/// and the parts in order.
class HlsPlaylist {
  const HlsPlaylist({required this.init, required this.parts, this.tags = ''});

  /// The MP4 header (`#EXT-X-MAP`); null for plain MPEG-TS or MP3 parts.
  final Uri? init;
  final List<HlsPart> parts;

  /// The playlist's own header lines (version, target duration, type), so a
  /// local copy reads like the original.
  final String tags;

  /// How long the song plays, from the parts' lengths.
  double get seconds => parts.fold(0, (sum, part) => sum + part.seconds);

  /// Every file to fetch, in the order they join: the init part first.
  List<Uri> get files => [?init, for (final part in parts) part.uri];

  /// The playlist with every file renamed by [name] (its index in [files]),
  /// for a local server that hands the parts to the player.
  String localCopy(String Function(int index) name) {
    final out = StringBuffer(tags);
    var index = 0;
    if (init != null) out.writeln('#EXT-X-MAP:URI="${name(index++)}"');
    for (final part in parts) {
      out
        ..writeln('#EXTINF:${part.seconds},')
        ..writeln(name(index++));
    }
    out.writeln('#EXT-X-ENDLIST');
    return out.toString();
  }
}

/// Reads [text], the playlist fetched from [base]. Only a whole song's
/// playlist is accepted (`#EXT-X-ENDLIST`, every part with its length);
/// anything else throws a [FormatException] that names no link.
HlsPlaylist parseHlsPlaylist(String text, Uri base) {
  final lines = text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.isEmpty || lines.first != '#EXTM3U') {
    throw const FormatException('not an HLS playlist');
  }
  if (!lines.contains('#EXT-X-ENDLIST')) {
    throw const FormatException('HLS playlist without an end (a live one)');
  }
  final tags = StringBuffer();
  Uri? init;
  double? pending;
  final parts = <HlsPart>[];
  for (final line in lines) {
    if (line.startsWith('#EXT-X-MAP:') && !line.contains('BYTERANGE')) {
      final uri = RegExp(r'URI="([^"]+)"').firstMatch(line)?.group(1);
      if (uri == null) throw const FormatException('init part without a link');
      init = base.resolve(uri);
    } else if (line.startsWith('#EXTINF:')) {
      final length = line.substring(8).split(',').first;
      pending = double.tryParse(length);
      if (pending == null) throw const FormatException('part without a length');
    } else if (line.startsWith('#EXT-X-BYTERANGE') ||
        (line.startsWith('#EXT-X-MAP:') && line.contains('BYTERANGE'))) {
      throw const FormatException('parts as byte ranges are not supported');
    } else if (line.startsWith('#EXT-X-KEY') && !line.contains('METHOD=NONE')) {
      throw const FormatException('encrypted parts are not supported');
    } else if (line.startsWith('#')) {
      if (line != '#EXT-X-ENDLIST' && parts.isEmpty) tags.writeln(line);
    } else {
      if (pending == null) throw const FormatException('part without a length');
      parts.add(HlsPart(base.resolve(line), pending));
      pending = null;
    }
  }
  if (parts.isEmpty) throw const FormatException('HLS playlist without parts');
  return HlsPlaylist(init: init, parts: parts, tags: tags.toString());
}
