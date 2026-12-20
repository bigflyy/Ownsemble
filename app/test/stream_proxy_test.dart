import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/playback/mp3_length.dart' show FileFacts;
import 'package:ownsemble/playback/stream_proxy.dart';
import 'package:ownsemble/storage/audio_storage.dart'
    show audioServerBrokeTls, audioServerRefused;

import 'mp3_samples.dart';

void main() {
  late HttpServer upstream;
  late StreamProxy proxy;
  // Bytes that never repeat in a pattern, so an answer that starts at the
  // wrong byte cannot pass (review finding, session 93: i % 251 could).
  final audio = () {
    final random = Random(93);
    return List<int>.generate(100000, (_) => random.nextInt(256));
  }();
  final client = HttpClient();
  // How many more requests to /flaky drop their connection.
  var flakyDrops = 0;
  // How many more whole-file requests to /blip get an error page, and to
  // /stub a reply of a kilobyte or two.
  var blips = 0;
  var stubs = 0;
  // Every request the audio server got: its path and range ("whole" when
  // none), so a test can tell which requests needed a new connection.
  final asked = <String>[];

  setUp(() async {
    asked.clear();
    // Stand-in for the CDN: serves [audio] with Range support.
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstream.listen((request) async {
      final asks = request.headers.value(HttpHeaders.rangeHeader);
      asked.add('${request.uri.path} ${asks ?? 'whole'}');
      // The file's last bytes ("bytes=-N"), as VK's audio server answers
      // them (probe_tail_range.dart, session 93: 206 with the whole size).
      final suffix = RegExp(r'^bytes=-(\d+)$').firstMatch(asks ?? '');
      if (suffix != null &&
          request.uri.path != '/broken' &&
          request.uri.path != '/long-playlist') {
        final count = int.parse(suffix.group(1)!).clamp(1, audio.length);
        final start = audio.length - count;
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${audio.length - 1}/${audio.length}',
          )
          ..contentLength = count
          ..add(audio.sublist(start));
        await request.response.close();
        return;
      }
      if (request.uri.path == '/slow' &&
          request.headers.value(HttpHeaders.rangeHeader) == null) {
        // Sends the audio in ten parts, 30 ms apart (ranges: answered at
        // once, below).
        request.response
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..contentLength = audio.length;
        for (var i = 0; i < 10; i++) {
          request.response.add(audio.sublist(i * 10000, (i + 1) * 10000));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        await request.response.close();
        return;
      }
      if (request.uri.path == '/crawl' &&
          request.headers.value(HttpHeaders.rangeHeader) == null) {
        // Sends the audio in ten parts, 150 ms apart: still saving while a
        // test skips several songs.
        request.response
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..contentLength = audio.length;
        for (var i = 0; i < 10; i++) {
          request.response.add(audio.sublist(i * 10000, (i + 1) * 10000));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        await request.response.close();
        return;
      }
      if (request.uri.path == '/short') {
        // Announces the whole song, sends half and drops the connection.
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.write(
          'HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\n'
          'Content-Length: ${audio.length}\r\n\r\n',
        );
        socket.add(audio.sublist(0, 50000));
        await socket.flush();
        socket.destroy();
        return;
      }
      if (request.uri.path == '/flaky' && flakyDrops > 0) {
        // A lossy line: the connection drops before any answer arrives.
        flakyDrops--;
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      if (request.uri.path == '/blip' && blips > 0) {
        // Seen on VK: one 504 on a song whose next request is fine.
        blips--;
        request.response
          ..statusCode = HttpStatus.gatewayTimeout
          ..headers.contentType = ContentType.html
          ..write('<html>504</html>');
        await request.response.close();
        return;
      }
      if (request.uri.path == '/stub' && stubs > 0) {
        // Seen on VK: a 206 of 1.7 KB for the whole file, then the end.
        stubs--;
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-1725/1726')
          ..contentLength = 1726
          ..add(List.filled(1726, 7));
        await request.response.close();
        return;
      }
      if (request.uri.path == '/long-playlist') {
        // An HLS playlist of a very long song: too big to look like a stub.
        request.response
          ..statusCode = HttpStatus.partialContent
          ..headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          )
          ..contentLength = 40000
          ..add(List.filled(40000, 35));
        await request.response.close();
        return;
      }
      if (request.uri.path == '/broken') {
        // What VK's audio server sometimes answers: an HTML error page.
        request.response
          ..statusCode = HttpStatus.gatewayTimeout
          ..headers.contentType = ContentType.html
          ..write('<!DOCTYPE HTML PUBLIC><html>504</html>');
        await request.response.close();
        return;
      }
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final response = request.response
        ..headers.contentType = ContentType('audio', 'mpeg');
      var start = 0;
      if (range != null) {
        start = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${audio.length - 1}/${audio.length}',
          );
      }
      response.contentLength = audio.length - start;
      response.add(audio.sublist(start));
      await response.close();
    });
    proxy = await StreamProxy.start();
  });

  tearDown(() async {
    await proxy.close();
    await upstream.close(force: true);
  });

  Future<(HttpClientResponse, List<int>)> get(Uri uri, {String? range}) async {
    final request = await client.getUrl(uri);
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close();
    final body = await response.fold<List<int>>([], (all, c) => all..addAll(c));
    return (response, body);
  }

  test('passes the whole body and times the first chunk', () async {
    final stream = proxy.add(
      Uri.parse('http://127.0.0.1:${upstream.port}/песня.mp3'),
    );
    expect(stream.localUri.host, '127.0.0.1');
    final (response, body) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers.contentType?.mimeType, 'audio/mpeg');
    expect(body, audio);
    expect(await stream.networkFirstChunkMs, greaterThanOrEqualTo(0));
  });

  test('passes range requests through for seeking', () async {
    final stream = proxy.add(Uri.parse('http://127.0.0.1:${upstream.port}/a'));
    final (response, body) = await get(stream.localUri, range: 'bytes=99000-');
    expect(response.statusCode, HttpStatus.partialContent);
    expect(
      response.headers.value(HttpHeaders.contentRangeHeader),
      'bytes 99000-99999/100000',
    );
    expect(body, audio.sublist(99000));
  });

  test('unknown streams are not found', () async {
    final stream = proxy.add(Uri.parse('http://127.0.0.1:${upstream.port}/a'));
    final unknown = stream.localUri.replace(path: '/s/0000.mp3');
    final (response, _) = await get(unknown);
    expect(response.statusCode, HttpStatus.notFound);
  });

  test('an error page from upstream is reported, not passed on', () async {
    final stream = proxy.add(
      Uri.parse('http://127.0.0.1:${upstream.port}/broken'),
    );
    final (response, body) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.badGateway);
    expect(body, isEmpty);
    expect(await stream.upstreamFailure, HttpStatus.gatewayTimeout);
  });

  group('a file the audio server cannot deliver', () {
    Uri broken() => Uri.parse('http://127.0.0.1:${upstream.port}/broken');

    // Seen 2026-11-04: VK's "official release" of a song had the same
    // track_id as the user's studio copy but was a live recording. No other
    // file may ever stand in for the copy's own.
    test('is reported, and nothing else plays or is saved', () async {
      final dir = Directory.systemTemp.createTempSync('ownsemble_broken');
      addTearDown(() => dir.deleteSync(recursive: true));
      final target = File('${dir.path}/vk_1_2.mp3');
      final logged = proxy.requests.first;
      final stream = proxy.add(broken(), cacheTo: target);
      final (response, body) = await get(stream.localUri);
      expect(response.statusCode, HttpStatus.badGateway);
      expect(body, isEmpty);
      expect(await stream.upstreamFailure, HttpStatus.gatewayTimeout);
      expect(target.existsSync(), isFalse);
      expect(File('${target.path}.part').existsSync(), isFalse);
      expect((await logged).tries.join(' '), isNot(contains('other link')));
    });
  });

  test('a dropped connection is tried again before any audio', () async {
    flakyDrops = 2;
    final stream = proxy.add(
      Uri.parse('http://127.0.0.1:${upstream.port}/flaky'),
    );
    final (response, body) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.ok);
    expect(body, audio);
    expect(flakyDrops, 0);
  });

  group('a reply that is not the song', () {
    setUp(() {
      blips = 0;
      stubs = 0;
    });

    Uri upstreamUri(String path) =>
        Uri.parse('http://127.0.0.1:${upstream.port}$path');

    Future<List<int>> wholeFile(Uri uri, {String? range}) async {
      final (response, body) = await get(uri, range: range);
      expect(response.statusCode, lessThan(300));
      return body;
    }

    test('a passing server error is asked again on the same link', () async {
      blips = 1;
      final stream = proxy.add(upstreamUri('/blip'));
      expect(await wholeFile(stream.localUri), audio);
    });

    test('a tiny whole-file reply is asked again on the same link', () async {
      stubs = 2;
      final stream = proxy.add(upstreamUri('/stub'));
      expect(await wholeFile(stream.localUri, range: 'bytes=0-'), audio);
    });

    test('the log says what the tiny reply looked like', () async {
      stubs = 1;
      final logged = proxy.requests.first;
      await wholeFile(proxy.add(upstreamUri('/stub')).localUri);
      final tries = (await logged).tries.join(' ');
      expect(tries, contains('1726 bytes'));
      expect(tries, contains('bytes 0-1725/1726'));
      expect(tries, contains('0707070707070707'));
    });

    test('one that never goes away fails instead of reaching mpv', () async {
      stubs = 99;
      final stream = proxy.add(upstreamUri('/stub'));
      final (response, _) = await get(stream.localUri);
      expect(response.statusCode, HttpStatus.badGateway);
      expect(await stream.upstreamFailure, HttpStatus.badGateway);
    });

    test('an HLS playlist never reaches mpv, however long', () async {
      final stream = proxy.add(upstreamUri('/long-playlist'));
      final (response, _) = await get(stream.localUri, range: 'bytes=0-');
      expect(response.statusCode, HttpStatus.badGateway);
      expect(await stream.upstreamFailure, HttpStatus.badGateway);
    });

    test('a short range near the end of a song is not a stub', () async {
      final stream = proxy.add(upstreamUri('/song'));
      final tail = await wholeFile(stream.localUri, range: 'bytes=99000-');
      expect(tail, audio.sublist(99000));
    });
  });

  test('upstream failure becomes a bad gateway', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    final stream = proxy.add(Uri.parse('http://127.0.0.1:$port/a'));
    final (response, _) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.badGateway);
  });

  test('a server that refuses the connection fails as refused after two '
      'tries', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    final stream = proxy.add(Uri.parse('http://127.0.0.1:$port/a'));
    final (response, _) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.badGateway);
    expect(await stream.upstreamFailure, audioServerRefused);
  });

  test('a server that breaks off the secure connection fails as such after '
      'two tries (session 84: one VK song for days, while the line and the '
      'other songs worked)', () async {
    // Takes the connection, then ends it before any TLS answer.
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    var connections = 0;
    server.listen((socket) {
      connections++;
      socket.destroy();
    });
    addTearDown(server.close);
    final logs = <ProxyRequestLog>[];
    final subscription = proxy.requests.listen(logs.add);
    addTearDown(subscription.cancel);
    final stream = proxy.add(Uri.parse('https://127.0.0.1:${server.port}/a'));
    final (response, _) = await get(stream.localUri);
    expect(response.statusCode, HttpStatus.badGateway);
    expect(await stream.upstreamFailure, audioServerBrokeTls);
    await pumpEventQueue();
    expect(logs.single.tries, hasLength(2));
    expect(logs.single.tries.join(' '), contains('TLS broken off'));
    // Two tries, and the ask for the file's last bytes beside them
    // (plan 14 D2b), which adds no time.
    expect(connections, 3, reason: 'a third try would only add 5 s');
  });

  test('only a handshake the server broke off counts as such, not a '
      'certificate the PC refused (a wrong clock, an HTTPS-inspecting proxy, '
      'a login page: the line, not VK; review finding)', () {
    expect(
      StreamProxy.tryKind(
        const HandshakeException('Connection terminated during handshake'),
      ),
      'TLS broken off',
    );
    expect(
      StreamProxy.tryKind(
        const HandshakeException(
          'Handshake error in client',
          OSError('CERTIFICATE_VERIFY_FAILED: certificate has expired'),
        ),
      ),
      'HandshakeException',
    );
    expect(StreamProxy.tryKind(TimeoutException('t')), 'timeout');
  });

  test('each request is logged with its range, tries and timing', () async {
    flakyDrops = 1;
    final logs = <ProxyRequestLog>[];
    final subscription = proxy.requests.listen(logs.add);
    final stream = proxy.add(
      Uri.parse('http://127.0.0.1:${upstream.port}/flaky'),
    );
    await get(stream.localUri);
    await get(stream.localUri, range: 'bytes=99000-');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await subscription.cancel();

    expect(logs, hasLength(2));
    final (whole, seek) = (logs[0], logs[1]);
    expect(whole.fromByte, isNull);
    expect(whole.tries, hasLength(2));
    expect(whole.tries.last, endsWith('ms ok'));
    expect(whole.status, HttpStatus.ok);
    expect(whole.bytes, audio.length);
    expect(whole.end, 'done');
    expect(whole.asked, isNull);
    expect(seek.asked, 'bytes=99000-');
    expect(seek.ranges, 'content-range');
    expect(seek.fromByte, 99000);
    expect(seek.tries, hasLength(1));
    expect(seek.status, HttpStatus.partialContent);
    expect(seek.bytes, 1000);
    expect(seek.headersMs, lessThanOrEqualTo(seek.firstByteMs!));
    expect(
      seek.toString(),
      startsWith('proxy range from 99000: asked bytes=99000-, tries ['),
    );
    expect(seek.toString(), endsWith('1000 bytes in ${seek.totalMs} ms, done'));
  });

  test('a request with no answer is logged as such', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    final logged = proxy.requests.first;
    final stream = proxy.add(Uri.parse('http://127.0.0.1:$port/a'));
    await get(stream.localUri, range: 'bytes=10-');
    final log = await logged;
    expect(log.end, 'no answer');
    expect(log.status, 0);
    expect(log.headersMs, isNull);
    // A closed port refuses: tried twice, not four times (session 69).
    expect(log.tries, hasLength(2));
    expect(log.tries, everyElement(endsWith('ms refused')));
    expect(log.toString(), isNot(contains('127.0.0.1')));
  });

  group('saving while streaming', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ownsemble_tee'));
    tearDown(() => dir.deleteSync(recursive: true));

    File target() => File('${dir.path}/vk_1_2.mp3');
    File part() => File('${target().path}.part');

    /// Opens [uri] with a raw socket, reads at least [bytes] bytes of the
    /// reply and hangs up, as mpv does when it seeks or stops.
    Future<void> readAndHangUp(Uri uri, int bytes) async {
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      var received = 0;
      final enough = Completer<void>();
      socket.listen((data) {
        received += data.length;
        if (received >= bytes && !enough.isCompleted) enough.complete();
      }, onError: (_) {});
      await enough.future;
      socket.destroy();
    }

    test('the whole file is saved while it plays', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/a'),
        cacheTo: target(),
      );
      final (_, body) = await get(stream.localUri);
      expect(body, audio);
      expect(await stream.stored, audio.length);
      expect(target().readAsBytesSync(), audio);
      expect(part().existsSync(), isFalse);
    });

    test('reports how much is saved, out of the whole size', () async {
      final seen = <(int, int)>[];
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
        onSaved: (written, total) => seen.add((written, total)),
      );
      await get(stream.localUri);
      await stream.stored;
      expect(seen.length, greaterThan(1), reason: 'reported along the way');
      expect(seen.last, (audio.length, audio.length));
      expect(seen.first.$1, lessThan(audio.length));
    });

    test(
      'a speed limit for checks slows the save, and it stays whole',
      () async {
        // 100,000 bytes at 200,000 bytes a second: at least half a second.
        proxy.saveRateLimit = 200000;
        final clock = Stopwatch()..start();
        final stream = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/a'),
          cacheTo: target(),
        );
        final (_, body) = await get(stream.localUri);
        expect(await stream.stored, audio.length);
        expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(450));
        expect(body, audio);
        expect(target().readAsBytesSync(), audio);
      },
    );

    test('a "bytes=0-" request is saved too', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/a'),
        cacheTo: target(),
      );
      final (response, body) = await get(stream.localUri, range: 'bytes=0-');
      expect(response.statusCode, HttpStatus.partialContent);
      expect(body, audio);
      expect(await stream.stored, audio.length);
      expect(target().readAsBytesSync(), audio);
    });

    test('saving goes on after the player hangs up (a seek)', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
      );
      await readAndHangUp(stream.localUri, 100);
      expect(await stream.stored, audio.length);
      expect(target().readAsBytesSync(), audio);
    });

    test('a canceled save leaves no file', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
      );
      await readAndHangUp(stream.localUri, 100);
      proxy.cancelCachingExcept(null);
      expect(await stream.stored, isNull);
      expect(target().existsSync(), isFalse);
      expect(part().existsSync(), isFalse);
    });

    test('the stream kept by cancelCachingExcept is still saved', () async {
      final keep = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
      );
      final other = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/a'),
        cacheTo: File('${dir.path}/other.mp3'),
      );
      await readAndHangUp(keep.localUri, 100);
      proxy.cancelCachingExcept(keep);
      expect(await other.stored, isNull, reason: 'never started, canceled');
      expect(await keep.stored, audio.length);
    });

    test('stopSavingTo stops the saves into that file only (B46)', () async {
      final old = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
      );
      final other = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/a'),
        cacheTo: File('${dir.path}/other.mp3'),
      );
      await readAndHangUp(old.localUri, 100);
      await readAndHangUp(other.localUri, 100);
      proxy.stopSavingTo(target(), 'another version was chosen');
      expect(await old.stored, isNull);
      expect(target().existsSync(), isFalse);
      expect(await other.stored, audio.length);
    });

    test('a seek does not stop a running save', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/slow'),
        cacheTo: target(),
      );
      await readAndHangUp(stream.localUri, 100);
      final (_, body) = await get(stream.localUri, range: 'bytes=99000-');
      expect(body, audio.sublist(99000));
      expect(await stream.stored, audio.length);
      expect(target().readAsBytesSync(), audio);
      expect(part().existsSync(), isFalse);
    });

    test('a seek request alone saves nothing', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/a'),
        cacheTo: target(),
      );
      final (_, body) = await get(stream.localUri, range: 'bytes=99000-');
      expect(body, audio.sublist(99000));
      stream.cancelCaching();
      expect(await stream.stored, isNull);
      expect(target().existsSync(), isFalse);
    });

    test('a body shorter than announced is not saved', () async {
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/short'),
        cacheTo: target(),
      );
      try {
        await get(stream.localUri);
      } on HttpException {
        // The player sees the cut too.
      }
      expect(await stream.stored, isNull);
      expect(target().existsSync(), isFalse);
      expect(part().existsSync(), isFalse);
    });

    // Plan 20 D1: a song cut off by a lost connection must not count as
    // played to its end, or the player starts the next song. Only a file
    // that reached mpv through to its last byte has an end.
    group('whether the file reached mpv through to its end', () {
      test('not when the audio server broke off, while saving', () async {
        final stream = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/short'),
          cacheTo: target(),
        );
        try {
          await get(stream.localUri);
        } on HttpException {
          // The player sees the cut too.
        }
        await stream.stored;
        expect(stream.deliveredToEnd, isFalse);
      });

      test('not when the audio server broke off, without saving', () async {
        final stream = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/short'),
        );
        try {
          await get(stream.localUri);
        } on HttpException {
          // The player sees the cut too.
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(stream.deliveredToEnd, isFalse);
      });

      test('yes for the whole file, with or without saving', () async {
        final saved = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/a'),
          cacheTo: target(),
        );
        expect(saved.deliveredToEnd, isFalse);
        await get(saved.localUri);
        await saved.stored;
        expect(saved.deliveredToEnd, isTrue);

        final plain = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/b'),
        );
        await get(plain.localUri);
        expect(plain.deliveredToEnd, isTrue);
      });

      test('yes for a range that runs to the end (a seek)', () async {
        final stream = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/c'),
        );
        await get(stream.localUri, range: 'bytes=50000-');
        expect(stream.deliveredToEnd, isTrue);
      });

      test('not when the player hung up, nor for its look at the last '
          'bytes', () async {
        final stream = proxy.add(
          Uri.parse('http://127.0.0.1:${upstream.port}/crawl'),
          cacheTo: target(),
        );
        await readAndHangUp(stream.localUri, 100);
        await get(stream.localUri, range: 'bytes=${audio.length - 128}-');
        expect(stream.deliveredToEnd, isFalse);
        await stream.stored;
        expect(stream.deliveredToEnd, isFalse);
      });
    });

    test('a body cut short is named as a lost save', () async {
      final lost = proxy.lostSaves.first;
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${upstream.port}/short'),
        cacheTo: target(),
        label: 'song 7',
      );
      try {
        await get(stream.localUri);
      } on HttpException {
        // The player sees the cut too.
      }
      expect(await stream.stored, isNull);
      final line = (await lost).toString();
      expect(line, contains('song 7'));
      expect(line, contains('upstream error'));
    });
  });

  // Plan 14 D2b. mpv often asks for a song three times: the whole file, its
  // last 128 bytes (an ID3v1 tag), then the start again. Each new connection
  // costs 200-430 ms on the emulator and more on mobile data, so the second
  // and third are answered from bytes the proxy already has.
  group('answering from bytes already here (plan 14 D2b)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ownsemble_here'));
    tearDown(() => dir.deleteSync(recursive: true));

    File target() => File('${dir.path}/vk_1_2.mp3');
    Uri at(String path) => Uri.parse('http://127.0.0.1:${upstream.port}$path');

    /// Opens a whole-file request, reads at least [bytes] bytes of the
    /// reply and hangs up, as mpv does before it jumps.
    Future<void> readAndHangUp(Uri uri, int bytes) async {
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      var received = 0;
      final enough = Completer<void>();
      socket.listen((data) {
        received += data.length;
        if (received >= bytes && !enough.isCompleted) enough.complete();
      }, onError: (_) {});
      await enough.future;
      socket.destroy();
    }

    /// Requests that reached the audio server for [path] other than the
    /// first whole one and the fetch of the file's last bytes.
    List<String> extra(String path) => [
      for (final line in asked)
        if (line.startsWith('$path ') &&
            line != '$path whole' &&
            line != '$path bytes=-4096')
          line,
    ];

    test(
      "the file's last bytes are fetched beside the first request",
      () async {
        final stream = proxy.add(at('/a'));
        final (_, body) = await get(stream.localUri);
        expect(body, audio);
        final (response, end) = await get(
          stream.localUri,
          range: 'bytes=99872-',
        );
        expect(response.statusCode, HttpStatus.partialContent);
        expect(
          response.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 99872-99999/100000',
        );
        expect(response.contentLength, 128);
        expect(end, audio.sublist(99872));
        expect(asked, contains('/a bytes=-4096'));
        expect(extra('/a'), isEmpty, reason: 'the jump needed no connection');
      },
    );

    test(
      'a range inside the bytes the running save has comes from them',
      () async {
        final stream = proxy.add(at('/crawl'), cacheTo: target());
        await readAndHangUp(stream.localUri, 12000);
        final (response, body) = await get(
          stream.localUri,
          range: 'bytes=7277-',
        );
        expect(response.statusCode, HttpStatus.partialContent);
        expect(
          response.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 7277-99999/100000',
        );
        expect(response.contentLength, 100000 - 7277);
        expect(response.headers.contentType?.mimeType, 'audio/mpeg');
        expect(body, audio.sublist(7277));
        expect(extra('/crawl'), isEmpty);
        expect(await stream.stored, audio.length);
        expect(target().readAsBytesSync(), audio);
      },
    );

    test('asking for the whole file again follows the running save', () async {
      final answered = proxy.requests
          .where((log) => log.tries.first.startsWith('from the save'))
          .take(2)
          .toList();
      final stream = proxy.add(at('/crawl'), cacheTo: target());
      await readAndHangUp(stream.localUri, 100);
      final (ranged, again) = await get(stream.localUri, range: 'bytes=0-');
      expect(ranged.statusCode, HttpStatus.partialContent);
      expect(
        ranged.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 0-99999/100000',
      );
      expect(again, audio);
      expect(await stream.stored, audio.length);
      final (plain, third) = await get(stream.localUri);
      expect(plain.statusCode, HttpStatus.ok);
      expect(plain.contentLength, audio.length);
      expect(third, audio);
      expect(extra('/crawl'), isEmpty);
      expect(asked.where((line) => line == '/crawl whole'), hasLength(1));
      // The third came from the saved file, closed when done.
      final logs = await answered;
      expect(logs.map((log) => log.tries.single), [
        'from the save',
        'from the saved file',
      ]);
      expect(logs.map((log) => log.end), ['done', 'done']);
    });

    test(
      'a range past the saved bytes still goes to the audio server',
      () async {
        final stream = proxy.add(at('/crawl'), cacheTo: target());
        await readAndHangUp(stream.localUri, 100);
        final (_, body) = await get(stream.localUri, range: 'bytes=60000-');
        expect(body, audio.sublist(60000));
        expect(extra('/crawl'), ['/crawl bytes=60000-']);
        expect(await stream.stored, audio.length);
      },
    );

    test('a request that follows the save carries on from the audio server '
        'when the save stops', () async {
      final stream = proxy.add(at('/crawl'), cacheTo: target());
      await readAndHangUp(stream.localUri, 100);
      final following = get(stream.localUri, range: 'bytes=0-');
      await Future<void>.delayed(const Duration(milliseconds: 400));
      proxy.cancelCachingExcept(null);
      final (_, body) = await following;
      expect(body, audio);
      expect(await stream.stored, isNull);
      final resumed = extra('/crawl');
      expect(resumed, hasLength(1));
      expect(resumed.single, matches(RegExp(r'^/crawl bytes=[1-9]\d*-$')));
    });

    test('after the save, a range comes from the saved file', () async {
      final stream = proxy.add(at('/a'), cacheTo: target());
      await get(stream.localUri);
      expect(await stream.stored, audio.length);
      final answered = proxy.requests.firstWhere((log) => log.fromByte == 500);
      final (response, body) = await get(stream.localUri, range: 'bytes=500-');
      expect(response.statusCode, HttpStatus.partialContent);
      expect(body, audio.sublist(500));
      expect(extra('/a'), isEmpty);
      expect((await answered).tries, ['from the saved file']);
    });

    test('without a save, asking again goes to the audio server', () async {
      final stream = proxy.add(at('/a'));
      await get(stream.localUri);
      final (_, body) = await get(stream.localUri, range: 'bytes=0-');
      expect(body, audio);
      expect(extra('/a'), ['/a bytes=0-']);
    });

    test('an answer from here is logged as such', () async {
      final logs = <ProxyRequestLog>[];
      final subscription = proxy.requests.listen(logs.add);
      final stream = proxy.add(at('/crawl'), cacheTo: target());
      await readAndHangUp(stream.localUri, 12000);
      await get(stream.localUri, range: 'bytes=99872-');
      await get(stream.localUri, range: 'bytes=7277-');
      await stream.stored;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await subscription.cancel();
      final fromSave = logs.firstWhere((log) => log.fromByte == 7277);
      expect(fromSave.tries, ['from the save']);
      expect(fromSave.bytes, 100000 - 7277);
      expect(fromSave.end, 'done');
      final fromEnd = logs.firstWhere((log) => log.fromByte == 99872);
      expect(fromEnd.tries, ["from the file's end"]);
      expect(fromEnd.bytes, 128);
    });

    test('a request that lags behind goes on from the saved file', () async {
      // 8 MB, so mpv's paused request fills the socket and waits in the
      // proxy while the save ends.
      final big = () {
        final random = Random(7);
        return List<int>.generate(8 << 20, (_) => random.nextInt(256));
      }();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          // Only the end-bytes fetch asks with a range here.
          request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await request.response.close();
          return;
        }
        request.response
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..contentLength = big.length;
        for (var at = 0; at < big.length; at += 1 << 16) {
          request.response.add(big.sublist(at, at + (1 << 16)));
          await request.response.flush();
        }
        await request.response.close();
      });
      final answered = proxy.requests.firstWhere((log) => log.fromByte == 3000);
      final stream = proxy.add(
        Uri.parse('http://127.0.0.1:${server.port}/big'),
        cacheTo: target(),
      );
      await readAndHangUp(stream.localUri, 70000);
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write(
        'GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n'
        'Range: bytes=3000-\r\n\r\n',
      );
      final received = <int>[];
      final first = Completer<void>();
      final ended = Completer<void>();
      late final StreamSubscription<List<int>> reading;
      reading = socket.listen(
        (data) {
          received.addAll(data);
          if (!first.isCompleted) {
            first.complete();
            reading.pause();
          }
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
        onError: (_) {
          if (!ended.isCompleted) ended.complete();
        },
      );
      await first.future;
      expect(await stream.stored, big.length);
      reading.resume();
      final log = await answered.timeout(const Duration(seconds: 20));
      // The proxy is done writing; the last bytes may still be on the way.
      for (var wait = 0; wait < 100; wait++) {
        if (received.length >= big.length - 3000) {
          final tail = received.length - (big.length - 3000);
          if (tail > 0 &&
              String.fromCharCodes(received.take(tail)).contains('\r\n\r\n')) {
            break;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      socket.destroy();
      expect(log.tries, ['from the save', 'then the saved file']);
      expect(log.end, 'done');
      final text = received;
      var bodyAt = 0;
      for (var i = 0; i + 3 < text.length; i++) {
        if (text[i] == 13 &&
            text[i + 1] == 10 &&
            text[i + 2] == 13 &&
            text[i + 3] == 10) {
          bodyAt = i + 4;
          break;
        }
      }
      final body = text.sublist(bodyAt);
      expect(body.length, big.length - 3000);
      expect(body, big.sublist(3000));
    });

    test('a save nothing follows drops its bytes from memory; a later '
        'request goes to the audio server', () async {
      proxy.followGrace = const Duration(milliseconds: 100);
      final stream = proxy.add(at('/crawl'), cacheTo: target());
      await readAndHangUp(stream.localUri, 100);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final (_, body) = await get(stream.localUri, range: 'bytes=0-');
      expect(body, audio);
      expect(extra('/crawl'), ['/crawl bytes=0-']);
      expect(await stream.stored, audio.length);
      expect(target().readAsBytesSync(), audio);
    });

    test('an audio server that ignores the range for the last bytes is let '
        'go, and a jump there is asked as before', () async {
      final whole = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final seen = <String>[];
      whole.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        seen.add(range ?? 'whole');
        final start = range == null || range.startsWith('bytes=-')
            ? 0
            : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        request.response
          ..statusCode = start == 0 ? HttpStatus.ok : HttpStatus.partialContent
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..contentLength = audio.length - start;
        if (start > 0) {
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-99999/100000',
          );
        }
        request.response.add(audio.sublist(start));
        await request.response.close();
      });
      final stream = proxy.add(Uri.parse('http://127.0.0.1:${whole.port}/a'));
      await get(stream.localUri);
      final (_, end) = await get(stream.localUri, range: 'bytes=99872-');
      expect(end, audio.sublist(99872));
      expect(seen, containsAll(['whole', 'bytes=-4096', 'bytes=99872-']));
      await whole.close(force: true);
    });
  });

  group('when the song changes', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('ownsemble_skip'));
    tearDown(() => dir.deleteSync(recursive: true));

    File target(String name) => File('${dir.path}/$name.mp3');

    /// Starts a whole-file request for [stream] and hangs up after the
    /// first bytes, as mpv does when the next song replaces it.
    Future<void> startAndHangUp(ProxiedStream stream) async {
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      final first = Completer<void>();
      socket.listen((_) {
        if (!first.isCompleted) first.complete();
      }, onError: (_) {});
      await first.future;
      socket.destroy();
    }

    ProxiedStream add(String name) => proxy.add(
      Uri.parse('http://127.0.0.1:${upstream.port}/crawl'),
      cacheTo: target(name),
      label: name,
    );

    test('a song skipped after 5 s of play goes on saving', () async {
      final skipped = add('a');
      await startAndHangUp(skipped);
      proxy.songChanged(skipped, heard: const Duration(seconds: 6));
      expect(await skipped.stored, audio.length);
      expect(target('a').readAsBytesSync(), audio);
    });

    test('a song skipped sooner stops saving, and the log says why', () async {
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final skipped = add('a');
      await startAndHangUp(skipped);
      proxy.songChanged(skipped, heard: const Duration(milliseconds: 1200));
      expect(await skipped.stored, isNull);
      expect(target('a').existsSync(), isFalse);
      await pumpEventQueue();
      expect(lost, hasLength(1));
      expect(lost.single.label, 'a');
      expect(lost.single.reason, 'skipped after 1.2 s of play');
      expect(lost.single.toString(), contains('of 100000 bytes'));
    });

    test('only the last two skipped songs go on saving', () async {
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final songs = <ProxiedStream>[];
      // As the player does: each song is added once the last one changed.
      for (final name in ['a', 'b', 'c']) {
        final song = add(name);
        songs.add(song);
        await startAndHangUp(song);
        proxy.songChanged(song, heard: const Duration(seconds: 30));
      }
      expect(await songs[0].stored, isNull);
      expect(await songs[1].stored, audio.length);
      expect(await songs[2].stored, audio.length);
      await pumpEventQueue();
      expect(lost.map((save) => (save.label, save.reason)), [
        ('a', 'pushed out by 2 later skipped songs'),
      ]);
    });

    test('a song played again goes on saving, however short', () async {
      final skipped = add('a');
      await startAndHangUp(skipped);
      proxy.songChanged(skipped, heard: Duration.zero, playedAgain: true);
      expect(await skipped.stored, audio.length);
    });

    test('other streams stop saving', () async {
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final older = add('a');
      final skipped = add('b');
      await startAndHangUp(older);
      await startAndHangUp(skipped);
      proxy.songChanged(skipped, heard: const Duration(seconds: 6));
      expect(await older.stored, isNull);
      expect(await skipped.stored, audio.length);
      await pumpEventQueue();
      expect(lost.single.reason, 'another song started');
    });

    test('a stream that never asked for the whole file is named too', () async {
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final skipped = add('a');
      proxy.songChanged(skipped, heard: const Duration(seconds: 6));
      await pumpEventQueue();
      expect(lost.single.reason, 'the player never asked for the whole file');
    });

    test('closing the app names the saves it stops', () async {
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final skipped = add('a');
      await startAndHangUp(skipped);
      proxy.songChanged(skipped, heard: const Duration(seconds: 6));
      await proxy.close();
      expect(lost.single.reason, 'app closed');
    });
  });

  group("checking the file's length (Stage K)", () {
    // The song as listed (219 s) and the file VK swapped in (226.5 s, with
    // a long tag, so the first frame comes only after many chunks).
    final listed = songOf(219.2, tag: id3Tag('Ты и я'));
    final swapped = songOf(
      226.5,
      tag: id3Tag('Операция Пластилин', padding: 200000),
    );
    // The listed length, behind a long tag and sent slowly: the length
    // check takes about half a second.
    final slowListed = songOf(219.2, tag: id3Tag('Ты и я', padding: 200000));
    late HttpServer songs;
    late Directory dir;
    // Whole-file requests seen for '/swapped-late'.
    var lateAsks = 0;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('ownsemble_check');
      songs = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      lateAsks = 0;
      songs.listen((request) async {
        final slow = request.uri.path == '/slow-listed';
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (request.uri.path == '/swapped-late' &&
            (range == null || range == 'bytes=0-')) {
          // The first whole-file answer comes after 100 ms, later ones after
          // 500 ms: after the first answer's length check has ended. (The
          // proxy's ask for the file's end is not counted.)
          await Future<void>.delayed(
            Duration(milliseconds: lateAsks++ == 0 ? 100 : 500),
          );
        }
        final song = request.uri.path.startsWith('/swapped')
            ? swapped
            : slow
            ? slowListed
            : listed;
        request.response
          ..headers.contentType = ContentType('audio', 'mpeg')
          ..contentLength = song.length;
        // In parts of 20 KB, as a line delivers them.
        for (var at = 0; at < song.length; at += 20000) {
          request.response.add(
            song.sublist(at, (at + 20000).clamp(0, song.length)),
          );
          await request.response.flush();
          if (slow) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await songs.close(force: true);
      dir.deleteSync(recursive: true);
    });

    Uri at(String path) => Uri.parse('http://127.0.0.1:${songs.port}$path');

    test('a file of the listed length plays and is saved unchanged', () async {
      final target = File('${dir.path}/vk_1_2.mp3');
      final stream = proxy.add(
        at('/listed'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final (_, body) = await get(stream.localUri);
      expect(body, listed);
      final FileFacts? facts = await stream.measured;
      expect(facts!.seconds, closeTo(219.2, 0.3));
      expect(facts.bytes, listed.length);
      expect(await stream.stored, listed.length);
      expect(stream.otherRecordingFacts, isNull);
    });

    test('another recording never reaches mpv and is not saved', () async {
      final target = File('${dir.path}/vk_1_3.mp3');
      final lost = <LostSave>[];
      proxy.lostSaves.listen(lost.add);
      final stream = proxy.add(
        at('/swapped'),
        cacheTo: target,
        expectSeconds: 219,
        label: 'song 7',
      );
      // A raw socket, as mpv's request: it sees every byte that arrives.
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      final received = <int>[];
      final ended = Completer<void>();
      socket.listen(
        received.addAll,
        onError: (_) {
          if (!ended.isCompleted) ended.complete();
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
      );
      final facts = await stream.otherRecording;
      expect(facts.seconds, closeTo(226.5, 0.3));
      expect(stream.otherRecordingFacts, same(facts));
      // The request waits, with not even the headers: an early end would
      // look like the song's end and start the next song.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(ended.isCompleted, isFalse);
      expect(received, isEmpty);
      // The next song lets it go, with no audio.
      proxy.songChanged(stream, heard: Duration.zero);
      expect(await stream.stored, isNull);
      await ended.future.timeout(const Duration(seconds: 5));
      socket.destroy();
      final text = String.fromCharCodes(received);
      final bodyAt = text.indexOf('\r\n\r\n');
      expect(bodyAt < 0 ? '' : text.substring(bodyAt + 4), isEmpty);
      expect(target.existsSync(), isFalse);
      expect(File('${target.path}.part').existsSync(), isFalse);
      expect(lost.single.reason, startsWith('another recording'));
    });

    test('a second request for another recording gets none of it', () async {
      // Plan 14 D2b answers mpv's second request from the running save; a
      // file held back as another recording must not leak that way, nor
      // from the audio server.
      final target = File('${dir.path}/vk_1_8.mp3');
      final stream = proxy.add(
        at('/swapped'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final uri = stream.localUri;
      Future<(List<int>, Future<void>, Socket)> open(String? range) async {
        final socket = await Socket.connect(uri.host, uri.port);
        socket.write(
          'GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n'
          '${range == null ? '' : 'Range: $range\r\n'}\r\n',
        );
        final received = <int>[];
        final ended = Completer<void>();
        socket.listen(
          received.addAll,
          onError: (_) {
            if (!ended.isCompleted) ended.complete();
          },
          onDone: () {
            if (!ended.isCompleted) ended.complete();
          },
        );
        return (received, ended.future, socket);
      }

      String body(List<int> received) {
        final text = String.fromCharCodes(received);
        final at = text.indexOf('\r\n\r\n');
        return at < 0 ? '' : text.substring(at + 4);
      }

      final (first, firstEnded, firstSocket) = await open(null);
      final (early, earlyEnded, earlySocket) = await open('bytes=0-');
      await stream.otherRecording;
      final (late, lateEnded, lateSocket) = await open('bytes=0-');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(body(first), isEmpty);
      expect(body(early), isEmpty);
      expect(body(late), isEmpty);
      proxy.songChanged(stream, heard: Duration.zero);
      await Future.wait([firstEnded, earlyEnded, lateEnded])
          .timeout(const Duration(seconds: 5));
      for (final socket in [firstSocket, earlySocket, lateSocket]) {
        socket.destroy();
      }
      expect(body(first), isEmpty);
      expect(body(early), isEmpty);
      expect(body(late), isEmpty);
    });

    test(
      'a request whose audio server answers after the check found '
      'another recording gets none of it (CI on Linux, 2026-12-13)',
      () async {
        // Both requests reach the audio server before the save starts; the
        // second answer comes after the first one's check has ended.
        final target = File('${dir.path}/vk_1_10.mp3');
        final stream = proxy.add(
          at('/swapped-late'),
          cacheTo: target,
          expectSeconds: 219,
        );
        final uri = stream.localUri;
        Future<(List<int>, Future<void>, Socket)> open(String? range) async {
          final socket = await Socket.connect(uri.host, uri.port);
          socket.write(
            'GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n'
            '${range == null ? '' : 'Range: $range\r\n'}\r\n',
          );
          final received = <int>[];
          final ended = Completer<void>();
          socket.listen(
            received.addAll,
            onError: (_) {
              if (!ended.isCompleted) ended.complete();
            },
            onDone: () {
              if (!ended.isCompleted) ended.complete();
            },
          );
          return (received, ended.future, socket);
        }

        String body(List<int> received) {
          final text = String.fromCharCodes(received);
          final at = text.indexOf('\r\n\r\n');
          return at < 0 ? '' : text.substring(at + 4);
        }

        final (first, firstEnded, firstSocket) = await open('bytes=0-');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final (second, secondEnded, secondSocket) = await open(null);
        await stream.otherRecording;
        await Future<void>.delayed(const Duration(milliseconds: 800));
        expect(lateAsks, 2, reason: 'both went to the audio server');
        expect(body(first), isEmpty);
        expect(body(second), isEmpty);
        proxy.songChanged(stream, heard: Duration.zero);
        await Future.wait([firstEnded, secondEnded])
            .timeout(const Duration(seconds: 5));
        for (final socket in [firstSocket, secondSocket]) {
          socket.destroy();
        }
        expect(body(first), isEmpty);
        expect(body(second), isEmpty);
        expect(target.existsSync(), isFalse);
      },
    );

    test('while the length is checked, nothing reaches mpv from the save '
        '(review finding, session 93)', () async {
      final logs = <ProxyRequestLog>[];
      final subscription = proxy.requests.listen(logs.add);
      addTearDown(subscription.cancel);
      final target = File('${dir.path}/vk_1_9.mp3');
      final stream = proxy.add(
        at('/slow-listed'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      socket.listen((_) {}, onError: (_) {});
      // Inside the check: the save has started, mpv has nothing yet.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final (_, body) = await get(stream.localUri, range: 'bytes=0-');
      expect(body, slowListed);
      expect(await stream.stored, slowListed.length);
      socket.destroy();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final second = logs.firstWhere((log) => log.asked == 'bytes=0-');
      expect(second.tries.first, endsWith('ms ok'));
    });

    test('a checked file is saved whole after mpv hangs up', () async {
      final target = File('${dir.path}/vk_1_5.mp3');
      final stream = proxy.add(
        at('/listed'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      var received = 0;
      final some = Completer<void>();
      socket.listen((data) {
        received += data.length;
        if (received > 50000 && !some.isCompleted) some.complete();
      }, onError: (_) {});
      await some.future;
      socket.destroy();
      expect(
        await stream.stored.timeout(const Duration(seconds: 10)),
        listed.length,
      );
      expect(target.lengthSync(), listed.length);
    });

    test('a save ends when the file is in, while mpv still reads', () async {
      // mpv's buffer (8 MB) is smaller than a long song at 320 kbit/s: it
      // stops reading and reads on as it plays, minutes later. The save must
      // not wait for that.
      final target = File('${dir.path}/vk_1_6.mp3');
      final stream = proxy.add(
        at('/listed'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      final some = Completer<void>();
      late final StreamSubscription<List<int>> reading;
      reading = socket.listen((data) {
        if (!some.isCompleted) {
          some.complete();
          reading.pause();
        }
      }, onError: (_) {});
      await some.future;
      expect(
        await stream.stored.timeout(const Duration(seconds: 10)),
        listed.length,
      );
      expect(target.lengthSync(), listed.length);
      socket.destroy();
    });

    test('letting a held stream go ends its save at once', () async {
      final target = File('${dir.path}/vk_1_4.mp3');
      final stream = proxy.add(
        at('/swapped'),
        cacheTo: target,
        expectSeconds: 219,
      );
      final uri = stream.localUri;
      final socket = await Socket.connect(uri.host, uri.port);
      socket.write('GET ${uri.path} HTTP/1.1\r\nHost: ${uri.host}\r\n\r\n');
      socket.listen((_) {}, onError: (_) {});
      await stream.otherRecording;
      proxy.letGo(stream, 'another recording');
      // Before the next round of the same song starts its own save.
      expect(
        await stream.stored.timeout(const Duration(milliseconds: 500)),
        isNull,
      );
      socket.destroy();
    });

    test(
      'a song played without a check is still measured as unknown',
      () async {
        final stream = proxy.add(at('/swapped'));
        final (_, body) = await get(stream.localUri);
        expect(body, swapped);
        expect(await stream.measured, isNull);
      },
    );

    test('a range request alone is never held', () async {
      final stream = proxy.add(at('/swapped'), expectSeconds: 219);
      final (response, _) = await get(stream.localUri, range: 'bytes=100-');
      expect(response.statusCode, HttpStatus.ok);
      expect(stream.otherRecordingFacts, isNull);
    });
  });
}
