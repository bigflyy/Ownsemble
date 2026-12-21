/// SoundCloud's public web API, read the way its own web player reads it
/// (plan 24 B2): a client id taken from the site's scripts, song search,
/// and a song's HLS playlist. Read-only; nothing is ever sent but searches.
///
/// Links (the playlist's and the parts') are signed and short-lived: they
/// stay in memory for one play or download and are never logged or stored.
/// Errors name a status, never a link.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'hls_playlist.dart';

/// A browser's user agent: SoundCloud's site answers scripts-only pages to
/// unknown clients.
const soundcloudUserAgent =
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Safari/537.36';

/// What went wrong talking to SoundCloud.
class SoundCloudException implements Exception {
  const SoundCloudException(this.step, [this.status = 0]);

  /// SoundCloud answered, but not in a shape the app reads (its site
  /// changed): status [oddReply].
  const SoundCloudException.odd(this.step) : status = oddReply;

  /// The [status] of a reply the app could not read.
  static const oddReply = -1;

  /// Which step: 'client id', 'search', 'track', 'stream' or 'playlist'.
  final String step;

  /// The HTTP status, 0 for a broken connection, or [oddReply].
  final int status;

  /// SoundCloud said no to this client (its id expired, or too many asks).
  bool get refused => status == 401 || status == 403 || status == 429;

  @override
  String toString() => 'SoundCloud $step failed (HTTP $status)';
}

/// One song as SoundCloud's search lists it.
class SoundCloudTrack {
  const SoundCloudTrack({
    required this.id,
    required this.title,
    required this.uploader,
    required this.seconds,
    required this.full,
    required this.streams,
    this.artist,
    this.coverUrl,
  });

  final int id;
  final String title;

  /// The account that uploaded it.
  final String uploader;

  /// The artist SoundCloud's metadata names, when there is one.
  final String? artist;

  /// The whole song's length (a preview plays only 30 s of it).
  final double seconds;

  /// Whether the whole song plays here (policy ALLOW); previews (SNIP) and
  /// blocked songs do not.
  final bool full;

  /// The song's streams, best first.
  final List<SoundCloudStream> streams;
  final String? coverUrl;

  /// The best HLS stream with MP4 parts (AAC), the one the app plays.
  SoundCloudStream? get playable => streams
      .where((s) => s.protocol == 'hls' && s.mimeType.startsWith('audio/mp4'))
      .firstOrNull;
}

/// One stream of a song: a link that resolves to the real (signed) one.
class SoundCloudStream {
  const SoundCloudStream({
    required this.resolveUrl,
    required this.protocol,
    required this.mimeType,
    required this.preset,
  });

  /// Not signed, but asked with the client id; never logged all the same.
  final Uri resolveUrl;
  final String protocol;
  final String mimeType;

  /// "aac_160k", "aac_96k", ...
  final String preset;
}

/// Reads SoundCloud. [http] is shared and closed by the caller.
class SoundCloudClient {
  SoundCloudClient({
    required this._http,
    this.timeout = const Duration(seconds: 15),
    this._clientId,
    this.onClientId,
    this.route,
  });

  /// The setting the client id is kept under between runs (finding one
  /// costs about 3.5 s).
  static const clientIdSetting = 'soundcloud.client_id';

  final HttpClient _http;

  /// For tests: where a request for a SoundCloud address really goes.
  final Uri Function(Uri uri)? route;
  final Duration timeout;

  /// Hears each client id found anew, to keep it for the next run.
  final void Function(String id)? onClientId;
  String? _clientId;
  Future<String>? _finding;

  /// The client id in use; null until one was found.
  String? get clientId => _clientId;

  /// Finds a client id in the site's scripts (about 3.5 s; once per run,
  /// and again when SoundCloud refuses the one in use).
  Future<String> ensureClientId() {
    final known = _clientId;
    if (known != null) return Future.value(known);
    return _finding ??= _findClientId().whenComplete(() => _finding = null);
  }

  Future<String> _findClientId() async {
    final home = await _getText(
      Uri.parse('https://soundcloud.com/'),
      'client id',
    );
    final scripts = RegExp(
      r'<script crossorigin src="(https://a-v2\.sndcdn\.com/assets/[^"]+\.js)"',
    ).allMatches(home).map((m) => m.group(1)!).toList();
    // The id sits in one of the last scripts.
    for (final script in scripts.reversed) {
      final text = await _getText(Uri.parse(script), 'client id');
      final id = RegExp(r'client_id:"(\w{32})"').firstMatch(text)?.group(1);
      if (id != null) {
        _clientId = id;
        onClientId?.call(id);
        return id;
      }
    }
    throw const SoundCloudException.odd('client id');
  }

  /// Songs matching [query], as SoundCloud orders them.
  Future<List<SoundCloudTrack>> search(String query, {int limit = 10}) async {
    final reply = await _api(
      'search',
      (id) => Uri.https('api-v2.soundcloud.com', '/search/tracks', {
        'q': query,
        'client_id': id,
        'limit': '$limit',
      }),
    );
    final collection = (reply as Map<String, Object?>)['collection'];
    if (collection is! List) throw const SoundCloudException.odd('search');
    return [
      for (final item in collection)
        if (item is Map<String, Object?>) ?trackFromJson(item),
    ];
  }

  /// The song [id], read as search lists it: how a picked version plays.
  /// A song SoundCloud removed fails with status 404.
  Future<SoundCloudTrack> track(int id) async {
    final reply = await _api(
      'track',
      (clientId) => Uri.https('api-v2.soundcloud.com', '/tracks/$id', {
        'client_id': clientId,
      }),
    );
    final track = reply is Map<String, Object?> ? trackFromJson(reply) : null;
    if (track == null) throw const SoundCloudException.odd('track');
    return track;
  }

  /// The signed link of [stream]'s HLS playlist, resolved now (it lasts
  /// minutes). Held in memory only.
  Future<Uri> playlistLink(SoundCloudStream stream) async {
    final reply = await _api('stream', (id) {
      final query = Map<String, String>.of(stream.resolveUrl.queryParameters)
        ..['client_id'] = id;
      return stream.resolveUrl.replace(queryParameters: query);
    });
    final url = reply is Map<String, Object?> ? reply['url'] : null;
    final link = url is String ? Uri.tryParse(url) : null;
    if (link == null) throw const SoundCloudException.odd('stream');
    return link;
  }

  /// The HLS playlist of [stream], fetched now (its links last minutes).
  Future<HlsPlaylist> playlist(SoundCloudStream stream) async {
    final link = await playlistLink(stream);
    final text = await _getText(link, 'playlist');
    try {
      return parseHlsPlaylist(text, link);
    } on FormatException {
      throw const SoundCloudException.odd('playlist');
    }
  }

  /// An API call with the client id; a refused id is found anew once.
  Future<Object?> _api(String step, Uri Function(String id) uri) async {
    for (var attempt = 0; ; attempt++) {
      final id = await ensureClientId();
      try {
        return jsonDecode(await _getText(uri(id), step));
      } on SoundCloudException catch (error) {
        if (attempt > 0 || !(error.status == 401 || error.status == 403)) {
          rethrow;
        }
        if (_clientId == id) _clientId = null;
      } on FormatException {
        throw SoundCloudException.odd(step);
      }
    }
  }

  Future<String> _getText(Uri uri, String step) async {
    try {
      final request = await _http
          .getUrl(route?.call(uri) ?? uri)
          .timeout(timeout);
      request.headers.set(HttpHeaders.userAgentHeader, soundcloudUserAgent);
      final response = await request.close().timeout(timeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw SoundCloudException(step, response.statusCode);
      }
      return text;
    } on SoundCloudException {
      rethrow;
    } on Object {
      throw SoundCloudException(step);
    }
  }
}

/// One search result read from SoundCloud's reply; null when it lacks what
/// a song needs. Only named fields are read (no link is kept but the
/// streams' resolve links).
SoundCloudTrack? trackFromJson(Map<String, Object?> json) {
  final id = json['id'];
  final title = json['title'];
  final user = json['user'];
  final length = json['full_duration'] ?? json['duration'];
  if (id is! int || title is! String || length is! num) return null;
  final uploader = user is Map<String, Object?> ? user['username'] : null;
  final meta = json['publisher_metadata'];
  final artist = meta is Map<String, Object?> ? meta['artist'] : null;
  final media = json['media'];
  final codings = media is Map<String, Object?> ? media['transcodings'] : null;
  final streams = <SoundCloudStream>[
    if (codings is List)
      for (final coding in codings)
        if (coding is Map<String, Object?>) ?_stream(coding),
  ];
  final cover = json['artwork_url'];
  return SoundCloudTrack(
    id: id,
    title: title,
    uploader: uploader is String ? uploader : '',
    artist: artist is String && artist.trim().isNotEmpty ? artist : null,
    seconds: length / 1000,
    full: json['policy'] == 'ALLOW',
    streams: streams,
    coverUrl: cover is String ? cover : null,
  );
}

SoundCloudStream? _stream(Map<String, Object?> coding) {
  final url = coding['url'];
  final format = coding['format'];
  if (url is! String || format is! Map<String, Object?>) return null;
  final protocol = format['protocol'];
  final mime = format['mime_type'];
  if (protocol is! String || mime is! String) return null;
  final preset = coding['preset'];
  return SoundCloudStream(
    resolveUrl: Uri.parse(url),
    protocol: protocol,
    mimeType: mime,
    preset: preset is String ? preset : '',
  );
}
