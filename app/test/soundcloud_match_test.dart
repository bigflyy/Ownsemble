import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/soundcloud/soundcloud_client.dart';
import 'package:ownsemble/soundcloud/soundcloud_match.dart';

/// Plan 24 B2: which SoundCloud songs are a library song (the rule session
/// 139 measured on the test account: 81 of 126 found), and the texts the
/// user reads when SoundCloud says no.
void main() {
  SoundCloudTrack song(
    String title, {
    String uploader = 'someone',
    String? artist,
    double seconds = 219,
    bool full = true,
    int id = 1,
  }) => SoundCloudTrack(
    id: id,
    title: title,
    uploader: uploader,
    artist: artist,
    seconds: seconds,
    full: full,
    streams: const [],
  );

  const query = SoundCloudQuery(artist: 'Сплин', title: 'Романс', seconds: 219);

  group('the match rule', () {
    test('title words and the first artist word, anywhere', () {
      expect(isSoundCloudMatch(query, song('Сплин - Романс')), isTrue);
      expect(
        isSoundCloudMatch(query, song('Романс', uploader: 'Сплин')),
        isTrue,
        reason: 'the uploader is often the artist',
      );
      expect(
        isSoundCloudMatch(query, song('Романс', artist: 'СПЛИН')),
        isTrue,
        reason: 'the metadata artist counts, any case',
      );
      expect(
        isSoundCloudMatch(query, song('Романс')),
        isFalse,
        reason: 'no artist word anywhere',
      );
      expect(
        isSoundCloudMatch(query, song('Сплин - Орбит без сахара')),
        isFalse,
      );
    });

    test('brackets and punctuation are ignored, ё reads as е', () {
      const feat = SoundCloudQuery(
        artist: 'Ёлка',
        title: 'Прованс (feat. Кто-то)',
        seconds: 200,
      );
      expect(
        isSoundCloudMatch(feat, song('ЕЛКА — «Прованс»!', seconds: 200)),
        isTrue,
      );
    });

    test('a one-letter title still has to be there', () {
      const short = SoundCloudQuery(
        artist: 'Земфира',
        title: 'Я',
        seconds: 180,
      );
      expect(
        isSoundCloudMatch(short, song('Земфира - Я', seconds: 180)),
        isTrue,
      );
      expect(
        isSoundCloudMatch(short, song('Земфира - Ромашки', seconds: 180)),
        isFalse,
      );
    });

    test('length within 3 s, or 2 % for long songs', () {
      const short = SoundCloudQuery(artist: 'A', title: 'B', seconds: 120);
      expect(isSoundCloudMatch(short, song('A - B', seconds: 123)), isTrue);
      expect(isSoundCloudMatch(short, song('A - B', seconds: 116.5)), isFalse);
      const long = SoundCloudQuery(artist: 'A', title: 'Mix', seconds: 600);
      expect(isSoundCloudMatch(long, song('A - Mix', seconds: 611)), isTrue);
      expect(isSoundCloudMatch(long, song('A - Mix', seconds: 613)), isFalse);
    });

    test('previews (30 s of the song) never match', () {
      expect(
        isSoundCloudMatch(query, song('Сплин - Романс', full: false)),
        isFalse,
      );
    });

    test('matches come closest length first, in search order on ties', () {
      final found = soundCloudMatches(query, [
        song('Сплин - Романс', seconds: 221, id: 1),
        song('Сплин - Танцуй', id: 2),
        song('Сплин - Романс', seconds: 219.4, id: 3),
        song('Сплин - Романс (live)', seconds: 219.6, id: 4),
        song('Сплин - Романс', seconds: 219.4, id: 5, full: false),
      ]);
      expect([for (final track in found) track.id], [3, 4, 1]);
    });
  });

  group('texts for the user', () {
    test('a refusal says to wait', () {
      expect(
        soundCloudErrorText(const SoundCloudException('search', 429)),
        'SoundCloud refused the search, try again in a minute.',
      );
      expect(
        soundCloudErrorText(const SoundCloudException('stream', 403)),
        'SoundCloud refused to play this song, try again in a minute.',
      );
      expect(
        soundCloudErrorText(const SoundCloudException('client id', 403)),
        'SoundCloud refused the app, try again in a minute.',
      );
    });

    test('no answer, a gone song and other errors', () {
      expect(
        soundCloudErrorText(const SoundCloudException('search')),
        'SoundCloud did not answer. Check the connection and try again.',
      );
      expect(
        soundCloudErrorText(const SoundCloudException.odd('search')),
        startsWith('SoundCloud answered in a way this app does not read.'),
      );
      expect(
        soundCloudErrorText(const SoundCloudException('stream', 404)),
        'This song is no longer on SoundCloud.',
      );
      expect(
        soundCloudErrorText(const SoundCloudException('playlist', 500)),
        'SoundCloud failed (error 500), try again later.',
      );
    });
  });
}
