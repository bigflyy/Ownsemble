/// SoundCloud's uploads of a library song, as versions next to VK's
/// (plan 24 B3).
library;

import '../library/song_version.dart';
import '../library/track.dart';
import '../library/upload_ref.dart';
import '../playback/mp3_length.dart';
import 'soundcloud_client.dart';
import 'soundcloud_match.dart';

/// Asks SoundCloud's search for [query]; see [SoundCloudClient.search].
typedef SoundCloudSearch = Future<List<SoundCloudTrack>> Function(String query);

/// The full uploads of [track]'s song that [search] finds, closest length
/// first ([soundCloudMatches] with any length: a live cut still shows,
/// below). Only uploads with AAC parts ([SoundCloudTrack.playable]): some
/// offer MP3 alone (session 141: 2 of 7 uploads of one song), which the
/// player does not read yet. Each is a [SongVersion] with key `sc:<id>`, the upload's own
/// title, its listed artist or else the account that uploaded it, and its
/// whole length as the file's (bytes 0: SoundCloud gives no size). Throws
/// as the search does.
Future<List<SongVersion>> findSoundCloudVersions(
  SoundCloudSearch search,
  Track track,
) async {
  final query = SoundCloudQuery(
    artist: track.artist,
    title: track.title,
    seconds: track.durationSec,
  );
  final found = await search(query.text);
  return [
    for (final upload in soundCloudMatches(query, found, anyLength: true))
      if (upload.playable != null)
        SongVersion(
          key: UploadRef.soundCloud(upload.id).key,
          artist: upload.artist ?? upload.uploader,
          title: upload.title,
          listedSec: upload.seconds.round(),
          coverUrl: upload.coverUrl,
          coverLargeUrl: upload.coverUrl?.replaceFirst('-large.', '-t500x500.'),
          file: FileFacts(bytes: 0, seconds: upload.seconds),
        ),
  ];
}
