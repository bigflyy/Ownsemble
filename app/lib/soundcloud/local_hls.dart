/// Hands HLS songs to the player from this device (plan 24 B1): a local
/// playlist whose parts come from a [PartReader], so mpv's own HLS
/// demuxer plays and seeks by part while the reader fetches several at
/// once. Listens on the loopback address only.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'part_reader.dart';

class LocalHls {
  LocalHls._(this._server) {
    _server.listen(_handle);
  }

  static Future<LocalHls> start() async =>
      LocalHls._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final _songs = <String, PartReader>{};
  final _random = Random.secure();

  /// Serves [reader]'s song; returns the local playlist's address. Only the
  /// last few songs stay served: an older one's reader is closed (and its
  /// parts' files deleted). [remove] stops serving one sooner.
  Uri add(PartReader reader) {
    final id = List.generate(
      16,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    _songs[id] = reader;
    while (_songs.length > 4) {
      _songs.remove(_songs.keys.first)?.close();
    }
    return Uri.parse('http://127.0.0.1:${_server.port}/h/$id/list.m3u8');
  }

  /// Stops serving the song at [address] and closes its reader.
  void remove(Uri address) {
    final path = address.pathSegments;
    if (path.length == 3) _songs.remove(path[1])?.close();
  }

  /// Stops serving; every reader is closed.
  Future<void> close() async {
    for (final reader in _songs.values) {
      reader.close();
    }
    _songs.clear();
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.pathSegments;
    final reader = path.length == 3 && path[0] == 'h' ? _songs[path[1]] : null;
    try {
      if (reader == null) {
        response.statusCode = HttpStatus.notFound;
      } else if (path[2] == 'list.m3u8') {
        response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        response.write(reader.playlist.localCopy((index) => '$index.mp4'));
      } else {
        final index = int.tryParse(path[2].split('.').first);
        if (index == null || index < 0 || index >= reader.count) {
          response.statusCode = HttpStatus.notFound;
        } else {
          final file = await reader.part(index);
          response.headers.contentType = ContentType('video', 'mp4');
          response.contentLength = file.lengthSync();
          if (request.method != 'HEAD') {
            await response.addStream(file.openRead());
          }
        }
      }
    } on PartFailed {
      _fail(response, HttpStatus.badGateway);
    } on FileSystemException {
      // The reader was closed while the part was read.
      _fail(response, HttpStatus.notFound);
    }
    try {
      await response.close();
    } on Object {
      // The player hung up.
    }
  }

  /// Answers [status], unless part of the answer went out already (then
  /// the player sees it cut short).
  static void _fail(HttpResponse response, int status) {
    try {
      response.statusCode = status;
    } on StateError {
      // Headers sent.
    }
  }
}
