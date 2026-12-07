import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/vk/vk_client.dart';

/// [VkClient] answering `audio.getById` from a map of song ids to audio.
class FakeVkAudio extends VkClient {
  FakeVkAudio(this.songs) : super(const []);

  final Map<String, Map<String, dynamic>> songs;

  /// Called on each request, to count them.
  void Function()? onCall;

  @override
  Future<Object?> call(String method, Map<String, String> params) async {
    expect(method, 'audio.getById');
    onCall?.call();
    return [?songs[params['audios']]];
  }
}

/// [VkClient] answering `audio.getById` with [links], one per request; the
/// last one repeats.
class ScriptedVkLinks extends VkClient {
  ScriptedVkLinks(this.links) : super(const []);

  final List<String> links;
  int asked = 0;

  @override
  Future<Object?> call(String method, Map<String, String> params) async {
    final link = links[asked < links.length ? asked : links.length - 1];
    asked++;
    return [
      {'url': link},
    ];
  }
}

void main() {
  group('resolveStream', () {
    const copy = '660306161_456239124';
    Map<String, dynamic> audio(String url, {int? restricted}) => {
      'url': url,
      'content_restricted': ?restricted,
    };

    test('gives the link', () async {
      final vk = FakeVkAudio({'${copy}_key': audio('https://a.invalid/1.mp3')});
      final stream = await vk.resolveStream(copy, 'key');
      expect(stream.link, Uri.parse('https://a.invalid/1.mp3'));
      expect(stream.restricted, isFalse);
    });

    group('an HLS playlist link instead of the MP3', () {
      const playlist = 'https://a.invalid/x/index.m3u8?extra=secret';
      const song = 'https://a.invalid/x/song.mp3?extra=secret';

      test('a new link is asked for and it brings the MP3', () async {
        final vk = ScriptedVkLinks([playlist, song]);
        final stream = await vk.resolveStream(copy, 'key');
        expect(stream.link, Uri.parse(song));
        expect(stream.playlistLinks, 1);
        expect(vk.asked, 2);
      });

      test('a link to the MP3 is taken at once', () async {
        final vk = ScriptedVkLinks([song]);
        final stream = await vk.resolveStream(copy, 'key');
        expect(stream.playlistLinks, 0);
        expect(vk.asked, 1);
      });

      test('only the path decides, not the query', () async {
        final vk = ScriptedVkLinks(['https://a.invalid/song.mp3?x=index.m3u8']);
        expect((await vk.resolveStream(copy, 'key')).playlistLinks, 0);
      });

      test('it gives up after a few and hands over what VK gave', () async {
        final vk = ScriptedVkLinks([playlist]);
        final stream = await vk.resolveStream(copy, 'key');
        expect(stream.link, Uri.parse(playlist));
        expect(stream.playlistLinks, 4);
        expect(vk.asked, 4);
      });
    });

    group('no link and no reason', () {
      // Session 97 (2026-12-08): VK left the link out for 5-10 of 126 songs
      // per pass, a different few each time, with no restriction code; the
      // next request gave one for every song (tool/probe_missing_links.dart).
      const song = 'https://a.invalid/x/song.mp3?extra=secret';

      test('is asked again and the next link is taken', () async {
        final vk = ScriptedVkLinks(['', song]);
        final stream = await vk.resolveStream(copy, 'key');
        expect(stream.link, Uri.parse(song));
        expect(vk.asked, 2);
      });

      test('after three answers without one, there is none', () async {
        final vk = ScriptedVkLinks(['']);
        final stream = await vk.resolveStream(copy, 'key');
        expect(stream.link, isNull);
        expect(stream.restrictedCode, isNull);
        expect(vk.asked, 3);
      });

      test('a restriction code is VK\'s answer: not asked again', () async {
        var asked = 0;
        final vk = FakeVkAudio({copy: audio('', restricted: 2)})
          ..onCall = () => asked++;
        await vk.resolveStream(copy, null);
        expect(asked, 1);
      });
    });

    test('a song VK withdrew has no link and is marked restricted', () async {
      final vk = FakeVkAudio({copy: audio('', restricted: 1)});
      final stream = await vk.resolveStream(copy, null);
      expect(stream.link, isNull);
      expect(stream.restricted, isTrue);
    });

    test('a song VK holds back until its release is marked so', () async {
      // Code 5, first seen 2026-11-06 (Shovel - Track 32): VK's popup says
      // access opens after the official release.
      final vk = FakeVkAudio({copy: audio('', restricted: 5)});
      final stream = await vk.resolveStream(copy, null);
      expect(stream.link, isNull);
      expect(stream.untilRelease, isTrue);
      expect(stream.restricted, isFalse);
    });

    test('other restriction codes are not read as withdrawn', () async {
      final vk = FakeVkAudio({copy: audio('', restricted: 2)});
      final stream = await vk.resolveStream(copy, null);
      expect(stream.restricted, isFalse);
      expect(stream.untilRelease, isFalse);
      // The code itself is kept, so the player can name it (plan 07).
      expect(stream.restrictedCode, 2);
    });

    test('a song VK does not know has no link', () async {
      final stream = await FakeVkAudio({}).resolveStream(copy, null);
      expect(stream.link, isNull);
      expect(stream.restricted, isFalse);
    });
  });

  group('postVkForm', () {
    late HttpServer server;
    final http = HttpClient();
    final reply = utf8.encode(jsonEncode({'response': 'Привет, ёлка'}));

    setUp(() async {
      // Stand-in for VK: /trickle sends the reply in 8 parts 100 ms apart,
      // /stall sends half and then nothing, /error answers 504 with HTML.
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        // Unbuffered, so each flush really reaches the client at once.
        final response = request.response..bufferOutput = false;
        switch (request.uri.path) {
          case '/trickle':
            final part = (reply.length / 8).ceil();
            for (var start = 0; start < reply.length; start += part) {
              final end = start + part < reply.length
                  ? start + part
                  : reply.length;
              response.add(reply.sublist(start, end));
              await response.flush();
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            await response.close();
          case '/stall':
            response.add(reply.sublist(0, reply.length ~/ 2));
            await response.flush();
            await Future<void>.delayed(const Duration(seconds: 2));
            await response.close().catchError((_) {});
          case '/error':
            response
              ..statusCode = 504
              ..write('<html>504 Gateway Time-out</html>');
            await response.close();
        }
      });
    });

    tearDown(() => server.close(force: true));

    Uri at(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

    test(
      'a slow but steady reply may take longer than the silence limit',
      () async {
        final clock = Stopwatch()..start();
        final decoded = await postVkForm(
          http,
          at('/trickle'),
          form: {'q': 'кино'},
          cookieHeader: '',
          silence: const Duration(milliseconds: 400),
          total: const Duration(seconds: 5),
        );
        expect(clock.elapsedMilliseconds, greaterThan(400));
        expect(decoded['response'], 'Привет, ёлка');
      },
    );

    test('a reply that goes silent fails as a transient error', () async {
      final failure = await postVkForm(
        http,
        at('/stall'),
        form: const {},
        cookieHeader: '',
        silence: const Duration(milliseconds: 300),
        total: const Duration(seconds: 5),
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<VkException>());
      expect(isTransientVkError(failure!), isTrue);
    });

    test('the total limit still ends a reply that never finishes', () async {
      final failure = await postVkForm(
        http,
        at('/trickle'),
        form: const {},
        cookieHeader: '',
        silence: const Duration(seconds: 1),
        total: const Duration(milliseconds: 250),
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<VkException>());
      expect(isTransientVkError(failure!), isTrue);
    });

    test('a VK server error page is transient, not a JSON error', () async {
      final failure = await postVkForm(
        http,
        at('/error'),
        form: const {},
        cookieHeader: '',
        silence: const Duration(seconds: 1),
        total: const Duration(seconds: 5),
      ).then<Object?>((_) => null, onError: (Object e) => e);
      expect(failure, isA<VkException>());
      expect((failure! as VkException).message, contains('504'));
      expect(isTransientVkError(failure), isTrue);
    });
  });

  group('retryTransient', () {
    test(
      'sends again after transient failures and returns the answer',
      () async {
        var tries = 0;
        final answer = await retryTransient(() async {
          tries++;
          if (tries == 1) throw const SocketException('connection timed out');
          if (tries == 2) throw VkException('VK went silent', transient: true);
          return 'ok';
        }, firstDelay: Duration.zero);
        expect(answer, 'ok');
        expect(tries, 3);
      },
    );

    test('gives up after the last attempt with the last error', () async {
      var tries = 0;
      await expectLater(
        retryTransient(
          () async {
            tries++;
            throw const SocketException('down');
          },
          attempts: 3,
          firstDelay: Duration.zero,
        ),
        throwsA(isA<SocketException>()),
      );
      expect(tries, 3);
    });

    test('does not repeat a refusal such as an expired login', () async {
      var tries = 0;
      await expectLater(
        retryTransient(() async {
          tries++;
          throw VkException('web_token refused: type=error');
        }, firstDelay: Duration.zero),
        throwsA(isA<VkException>()),
      );
      expect(tries, 1);
    });
  });

  group('hedgedVkRequest', () {
    test('does not wait for a request that answers', () async {
      var tries = 0;
      final answer = await hedgedVkRequest(() async {
        tries++;
        return 'ok';
      });
      expect(answer, 'ok');
      expect(tries, 1);
    });

    test('ends at once on a refusal such as an expired login', () async {
      var tries = 0;
      await expectLater(
        hedgedVkRequest(() async {
          tries++;
          throw VkException('web_token refused: type=error');
        }),
        throwsA(isA<VkException>()),
      );
      expect(tries, 1);
    });

    test('sends the next copy soon after a transient failure', () async {
      var tries = 0;
      final clock = Stopwatch()..start();
      final answer = await hedgedVkRequest(() async {
        tries++;
        if (tries == 1) throw const SocketException('connection reset');
        return 'ok';
      }, pause: const Duration(milliseconds: 10));
      expect(answer, 'ok');
      expect(tries, 2);
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });
}
