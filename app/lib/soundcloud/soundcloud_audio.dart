/// Plays and saves the SoundCloud songs picked as versions (plan 24 B4):
/// a song is resolved by its id, read by a [PartReader] into a parts
/// folder, played through [LocalHls] and saved whole as one .m4a file.
/// Links stay in memory for one play or download; none is logged or kept.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import 'hls_playlist.dart';
import 'local_hls.dart';
import 'part_reader.dart';
import 'soundcloud_client.dart';

/// SoundCloud no longer plays the whole of a picked song: removed (404),
/// or only a preview now.
class SoundCloudGone implements Exception {
  const SoundCloudGone();

  @override
  String toString() => 'SoundCloud no longer plays this song';
}

/// One song being read.
class SoundCloudSong {
  SoundCloudSong._(this.reader, this.seconds);

  final PartReader reader;

  /// How long the song plays, from its playlist's parts.
  final double seconds;

  /// Writes the whole song to [target] once every part is in; see
  /// [PartReader.saveTo].
  Future<int> saveTo(File target) => reader.saveTo(target);

  /// Stops reading and deletes the parts.
  void close() => reader.close();
}

/// SoundCloud for the player and the downloads. [http] is shared and
/// closed by the caller.
class SoundCloudAudio {
  SoundCloudAudio({
    required this.client,
    required this._http,
    required this.partsRoot,
  });

  final SoundCloudClient client;
  final HttpClient _http;

  /// Where readers write their parts, one folder each.
  final Directory partsRoot;

  Future<LocalHls>? _local;
  final _random = Random.secure();

  /// Deletes the parts a closed app left behind. Call before the first
  /// [open].
  void cleanUp() {
    try {
      if (partsRoot.existsSync()) partsRoot.deleteSync(recursive: true);
    } on FileSystemException {
      // Held open by another copy of the app: left for the next start.
    }
  }

  /// Resolves song [id] now and starts reading it. Throws [SoundCloudGone]
  /// when SoundCloud no longer plays the whole song, else as the client
  /// does ([SoundCloudException]).
  Future<SoundCloudSong> open(int id) async {
    final HlsPlaylist list;
    try {
      final track = await client.track(id);
      final stream = track.playable;
      if (!track.full || stream == null) throw const SoundCloudGone();
      list = await client.playlist(stream);
    } on SoundCloudException catch (error) {
      if (error.status == 404) throw const SoundCloudGone();
      rethrow;
    }
    final folder = List.generate(
      12,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    final reader = PartReader(
      list,
      http: _http,
      headers: {HttpHeaders.userAgentHeader: soundcloudUserAgent},
      folder: Directory(p.join(partsRoot.path, folder)),
    )..start();
    return SoundCloudSong._(reader, list.seconds);
  }

  /// The local address the player opens for [song]. The last few songs
  /// stay served; an older one is closed.
  Future<Uri> serve(SoundCloudSong song) async =>
      (await (_local ??= LocalHls.start())).add(song.reader);

  /// Saves song [id] whole to [target]; returns its size. [onProgress]
  /// hears the parts in and their count.
  Future<int> download(
    int id,
    File target, {
    void Function(int done, int count)? onProgress,
  }) async {
    final song = await open(id);
    final timer = onProgress == null
        ? null
        : Timer.periodic(
            const Duration(milliseconds: 250),
            (_) => onProgress(song.reader.fetched, song.reader.count),
          );
    try {
      return await song.saveTo(target);
    } finally {
      timer?.cancel();
      song.close();
    }
  }

  /// Stops serving; every song is closed.
  Future<void> close() async {
    final local = _local;
    _local = null;
    if (local != null) await (await local).close();
  }
}
