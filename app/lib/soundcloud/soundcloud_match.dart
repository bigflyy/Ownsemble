/// Which SoundCloud songs are a library song, and what the user reads when
/// SoundCloud says no (plan 24 B2).
///
/// The rule is the one session 139 measured on the test account (81 of 126
/// songs found as full copies): every word of the title and the artist's
/// first word appear somewhere in the upload's title, uploader or listed
/// artist (SoundCloud titles often read "Artist - Title" under a fan's
/// account), the whole song plays (no 30 s preview), and its length is
/// within [soundCloudLengthTolerance].
library;

import 'soundcloud_client.dart';

/// What a library song is searched for by.
class SoundCloudQuery {
  const SoundCloudQuery({
    required this.artist,
    required this.title,
    required this.seconds,
  });

  final String artist;
  final String title;

  /// The library's listed length.
  final int seconds;

  /// The text sent to SoundCloud's search.
  String get text => '$artist $title';
}

/// How far a SoundCloud length may be from the listed one: 3 s, or 2 % for
/// songs longer than 150 s (a long mix is cut a little differently).
double soundCloudLengthTolerance(int listedSec) =>
    listedSec * 0.02 > 3 ? listedSec * 0.02 : 3;

final _brackets = RegExp(r'[\[(][^\])]*[\])]');
final _notLetterOrDigit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// [text] as plain lower-case words: ё as е, bracketed parts ("(feat. X)",
/// "[Remix]") dropped, punctuation as spaces.
List<String> _plainWords(String text) => text
    .toLowerCase()
    .replaceAll('ё', 'е')
    .replaceAll(_brackets, ' ')
    .split(_notLetterOrDigit)
    .where((word) => word.isNotEmpty)
    .toList();

/// The words that must be found: one-letter words are skipped (they match
/// too much) unless nothing else is left.
List<String> _neededWords(String text) {
  final all = _plainWords(text);
  final long = [
    for (final word in all)
      if (word.length > 1 || int.tryParse(word) != null) word,
  ];
  return long.isEmpty ? all : long;
}

/// Whether [track] is a full copy of the song [query] names.
bool isSoundCloudMatch(SoundCloudQuery query, SoundCloudTrack track) =>
    (track.seconds - query.seconds).abs() <=
        soundCloudLengthTolerance(query.seconds) &&
    isSoundCloudSong(query, track);

/// Whether [track] is a full upload of the song [query] names, whatever its
/// length (a live cut, a longer edit): the words only.
bool isSoundCloudSong(SoundCloudQuery query, SoundCloudTrack track) {
  if (!track.full) return false;
  final hay = {
    ..._plainWords(track.title),
    ..._plainWords(track.uploader),
    ..._plainWords(track.artist ?? ''),
  };
  final titleWords = _neededWords(query.title);
  final artistWords = _neededWords(query.artist).take(1);
  if (titleWords.isEmpty) return false;
  return titleWords.every(hay.contains) && artistWords.every(hay.contains);
}

/// The full copies of [query] among [found], closest length first; equal
/// lengths keep SoundCloud's order. With [anyLength], every full upload of
/// the song ([isSoundCloudSong]).
List<SoundCloudTrack> soundCloudMatches(
  SoundCloudQuery query,
  Iterable<SoundCloudTrack> found, {
  bool anyLength = false,
}) {
  final matches = [
    for (final (index, track) in found.indexed)
      if (anyLength
          ? isSoundCloudSong(query, track)
          : isSoundCloudMatch(query, track))
        (index, track),
  ];
  double distance(SoundCloudTrack track) =>
      (track.seconds - query.seconds).abs();
  matches.sort((a, b) {
    final byLength = distance(a.$2).compareTo(distance(b.$2));
    return byLength != 0 ? byLength : a.$1 - b.$1;
  });
  return [for (final (_, track) in matches) track];
}

/// A plain sentence for the user about [error]; never a link or an id.
String soundCloudErrorText(SoundCloudException error) {
  final what = switch (error.step) {
    'search' => 'the search',
    'client id' => 'the app',
    _ => 'to play this song',
  };
  if (error.refused) {
    return 'SoundCloud refused $what, try again in a minute.';
  }
  if (error.status == SoundCloudException.oddReply) {
    return 'SoundCloud answered in a way this app does not read. Try again '
        'later; if it lasts, the app needs an update.';
  }
  if (error.status == 0) {
    return 'SoundCloud did not answer. Check the connection and try again.';
  }
  if (error.status == 404 && error.step != 'client id') {
    return error.step == 'search'
        ? 'SoundCloud could not search now, try again later.'
        : 'This song is no longer on SoundCloud.';
  }
  return 'SoundCloud failed (error ${error.status}), try again later.';
}
