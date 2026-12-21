import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/soundcloud/soundcloud_client.dart';

/// Plan 24 B2: SoundCloud read from Dart, against a fake shaped from real
/// replies (session 139/140; fields allowlisted, no real links).
void main() {
  late HttpServer server;
  late HttpClient http;
  late List<String> asked;
  late Set<String> goodIds;
  var homeAsks = 0;

  Map<String, Object?> track(
    int id, {
    String policy = 'ALLOW',
    int ms = 219000,
  }) => {
    'id': id,
    'title': 'Романс',
    'duration': policy == 'SNIP' ? 30000 : ms,
    'full_duration': ms,
    'policy': policy,
    'user': {'username': 'splean_official'},
    'publisher_metadata': {'artist': 'Сплин'},
    'artwork_url': 'https://i1.sndcdn.example/a-large.jpg',
    'media': {
      'transcodings': [
        {
          'url':
              'https://api-v2.soundcloud.com/media/soundcloud:tracks:$id/x/stream/hls',
          'preset': 'aac_160k',
          'format': {
            'protocol': 'hls',
            'mime_type': 'audio/mp4; codecs="mp4a.40.2"',
          },
        },
        {
          'url':
              'https://api-v2.soundcloud.com/media/soundcloud:tracks:$id/y/stream/hls',
          'preset': 'abr_sq',
          'format': {'protocol': 'hls', 'mime_type': 'audio/mpegurl'},
        },
      ],
    },
  };

  setUp(() async {
    asked = [];
    goodIds = {'a' * 32};
    homeAsks = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final host = request.uri.queryParameters['host'];
      final path = request.uri.path;
      asked.add('$host$path');
      final response = request.response;
      final id = request.uri.queryParameters['client_id'];
      if (host == 'soundcloud.com') {
        homeAsks++;
        response.write(
          '<script crossorigin src="https://a-v2.sndcdn.com/assets/0-1.js"></script>'
          '<script crossorigin src="https://a-v2.sndcdn.com/assets/50-2.js"></script>',
        );
      } else if (host == 'a-v2.sndcdn.com') {
        response.write(
          path.endsWith('50-2.js')
              ? 'x={client_id:"${'a' * 32}",env:"production"}'
              : 'nothing here',
        );
      } else if (id != null && !goodIds.contains(id)) {
        response.statusCode = 401;
      } else if (path == '/search/tracks') {
        response.write(
          jsonEncode({
            'collection': [
              track(1),
              track(2, policy: 'SNIP'),
              {'kind': 'user'},
            ],
          }),
        );
      } else if (path.endsWith('/stream/hls')) {
        response.write(
          jsonEncode({
            'url': 'https://cf-hls-media.example/playlist/1.m3u8?Policy=secret',
          }),
        );
      } else if (path == '/playlist/1.m3u8') {
        response.write(
          '#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-MAP:URI="init.mp4"\n'
          '#EXTINF:10.0,\np1.m4s\n#EXTINF:5.5,\np2.m4s\n#EXT-X-ENDLIST\n',
        );
      } else {
        response.statusCode = 404;
      }
      await response.close();
    });
    http = HttpClient();
  });
  tearDown(() async {
    http.close(force: true);
    await server.close(force: true);
  });

  SoundCloudClient client({String? id}) => SoundCloudClient(
    http: http,
    clientId: id,
    route: (uri) => Uri.parse('http://127.0.0.1:${server.port}${uri.path}')
        .replace(queryParameters: {...uri.queryParameters, 'host': uri.host}),
  );

  test('the client id comes from the site\'s scripts, once', () async {
    final sc = client();
    expect(await sc.ensureClientId(), 'a' * 32);
    await sc.ensureClientId();
    expect(homeAsks, 1);
  });

  test(
    'search lists full songs and previews, read from named fields',
    () async {
      final found = await client().search('Сплин Романс');
      expect(found, hasLength(2), reason: 'the user entry is no song');
      final song = found.first;
      expect(song.id, 1);
      expect(song.title, 'Романс');
      expect(song.artist, 'Сплин');
      expect(song.uploader, 'splean_official');
      expect(song.seconds, 219);
      expect(song.full, isTrue);
      expect(song.playable!.preset, 'aac_160k');
      expect(found[1].full, isFalse, reason: 'a 30 s preview');
      expect(
        found[1].seconds,
        219,
        reason: 'the whole length, not the preview',
      );
    },
  );

  test('a found client id is handed out to be kept between runs', () async {
    final heard = <String>[];
    final kept = SoundCloudClient(
      http: http,
      clientId: 'a' * 32,
      onClientId: heard.add,
      route: (uri) => Uri.parse('http://127.0.0.1:${server.port}${uri.path}')
          .replace(queryParameters: {...uri.queryParameters, 'host': uri.host}),
    );
    await kept.search('x');
    expect(homeAsks, 0, reason: 'the kept id is used as it is');
    expect(heard, isEmpty);
    goodIds = {'a' * 32};
    final stale = SoundCloudClient(
      http: http,
      clientId: 'b' * 32,
      onClientId: heard.add,
      route: (uri) => Uri.parse('http://127.0.0.1:${server.port}${uri.path}')
          .replace(queryParameters: {...uri.queryParameters, 'host': uri.host}),
    );
    await stale.search('x');
    expect(heard, ['a' * 32], reason: 'a refused id is replaced and kept');
  });

  test('a refused client id is found anew once', () async {
    final sc = client(id: 'b' * 32);
    final found = await sc.search('x');
    expect(found, isNotEmpty);
    expect(homeAsks, 1);
    expect(sc.clientId, 'a' * 32);
    // Refused again with the new one: the error names the step and status.
    goodIds = {'c' * 32};
    final stale = client(id: 'a' * 32);
    await expectLater(
      stale.search('x'),
      throwsA(
        isA<SoundCloudException>()
            .having((e) => e.status, 'status', 401)
            .having((e) => e.toString(), 'text', isNot(contains('client_id'))),
      ),
    );
  });

  test(
    'a playlist is resolved and read; its links stay out of errors',
    () async {
      final sc = client();
      final song = (await sc.search('x')).first;
      final list = await sc.playlist(song.playable!);
      expect(list.parts, hasLength(2));
      expect(list.seconds, 15.5);
      expect(list.init!.path, '/playlist/init.mp4');
      server.close(force: true);
      try {
        await sc.playlist(song.playable!);
        fail('no server');
      } on SoundCloudException catch (error) {
        expect(error.step, 'stream');
        expect('$error', isNot(contains('http')));
      }
    },
  );
}
