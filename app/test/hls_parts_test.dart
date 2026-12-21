import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/soundcloud/hls_playlist.dart';
import 'package:ownsemble/soundcloud/local_hls.dart';
import 'package:ownsemble/soundcloud/part_reader.dart';
import 'package:path/path.dart' as p;

/// Plan 24 B1: SoundCloud's HLS parts read several at a time and handed to
/// the player from a local playlist. The playlist is shaped like a real one
/// (session 140: version 7, an fMP4 init part, parts of about 10 s).
void main() {
  const realShape = '''
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:10
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-PLAYLIST-TYPE:VOD
#EXT-X-MAP:URI="https://cf.example/media/0/init.mp4?sig=a"
#EXTINF:10.007800,
https://cf.example/media/0/1.m4s?sig=b
#EXTINF:9.984,
media/2.m4s?sig=c
#EXTINF:4.5,
https://cf.example/media/0/3.m4s?sig=d
#EXT-X-ENDLIST
''';
  final base = Uri.parse('https://cf.example/playlist/x.m3u8?sig=z');

  group('playlist', () {
    test('a whole song: init part, parts with lengths, links resolved', () {
      final list = parseHlsPlaylist(realShape, base);
      expect(list.init, Uri.parse('https://cf.example/media/0/init.mp4?sig=a'));
      expect(list.parts, hasLength(3));
      expect(
        list.parts[1].uri.toString(),
        'https://cf.example/playlist/media/2.m4s?sig=c',
      );
      expect(list.seconds, closeTo(24.4918, 1e-6));
      expect(list.files, hasLength(4));
    });

    test('the local copy names the files by index and keeps the lengths', () {
      final copy = parseHlsPlaylist(realShape, base).localCopy((i) => '$i.mp4');
      expect(copy, contains('#EXT-X-VERSION:7'));
      expect(copy, contains('#EXT-X-MAP:URI="0.mp4"'));
      expect(copy, contains('#EXTINF:9.984,\n2.mp4'));
      expect(copy.trim().endsWith('#EXT-X-ENDLIST'), isTrue);
      expect(copy, isNot(contains('sig=')), reason: 'no signed link');
    });

    test('a live list, byte ranges or junk are refused without links', () {
      for (final text in [
        realShape.replaceAll('#EXT-X-ENDLIST', ''),
        realShape.replaceFirst('#EXTINF:9.984,', '#EXT-X-BYTERANGE:100@0'),
        '<html>',
      ]) {
        expect(
          () => parseHlsPlaylist(text, base),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              isNot(contains('sig=')),
            ),
          ),
        );
      }
    });
  });

  group('reader', () {
    late HttpServer server;
    late HttpClient http;
    late List<String> asked;
    late Map<String, int> refuse;

    /// How many more times each part is refused (500): a passing blip.
    late Map<String, int> blips;
    late Duration delay;
    late int atOnce;
    late int mostAtOnce;
    late Directory temp;
    var folders = 0;

    /// A new parts folder for one reader (made by the reader itself).
    Directory parts() => Directory(p.join(temp.path, 'parts${folders++}'));

    Uint8List bytesOf(int index) =>
        Uint8List.fromList(List.filled(100 + index, index));

    HlsPlaylist list(int parts) {
      final root = 'http://127.0.0.1:${server.port}';
      return HlsPlaylist(
        init: Uri.parse('$root/0'),
        parts: [
          for (var i = 1; i <= parts; i++) HlsPart(Uri.parse('$root/$i'), 10),
        ],
      );
    }

    setUp(() async {
      asked = [];
      refuse = {};
      blips = {};
      delay = const Duration(milliseconds: 20);
      atOnce = 0;
      mostAtOnce = 0;
      temp = Directory.systemTemp.createTempSync('ownsemble_reader');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final name = request.uri.pathSegments.single;
        asked.add(name);
        atOnce++;
        if (atOnce > mostAtOnce) mostAtOnce = atOnce;
        await Future<void>.delayed(delay);
        atOnce--;
        final blip = blips[name] ?? 0;
        if (blip > 0) blips[name] = blip - 1;
        final status = blip > 0 ? 503 : refuse[name];
        if (status != null) {
          request.response.statusCode = status;
        } else {
          request.response.add(bytesOf(int.parse(name)));
        }
        await request.response.close();
      });
      http = HttpClient();
    });
    tearDown(() async {
      http.close(force: true);
      await server.close(force: true);
      temp.deleteSync(recursive: true);
    });

    test(
      'parts go to files in the reader\'s folder; close deletes them',
      () async {
        final folder = parts();
        final reader = PartReader(list(3), http: http, folder: folder)..start();
        await reader.whole;
        expect(folder.listSync(), hasLength(4));
        expect((await reader.part(0)).readAsBytesSync(), bytesOf(0));
        final target = File(p.join(temp.path, 'song.m4a'));
        await reader.saveTo(target);
        expect(
          folder.existsSync(),
          isTrue,
          reason: 'still served after a save',
        );
        reader.close();
        expect(folder.existsSync(), isFalse);
        expect(target.lengthSync(), 100 + 101 + 102 + 103);
      },
    );

    test('a reader closed while parts arrive writes nothing after', () async {
      delay = const Duration(milliseconds: 60);
      final folder = parts();
      final reader = PartReader(list(6), http: http, folder: folder)..start();
      await reader.part(0);
      reader.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(folder.existsSync(), isFalse);
    });

    test(
      'reads every part, a few at a time, and joins them in order',
      () async {
        final reader = PartReader(
          list(9),
          http: http,
          parallel: 3,
          folder: parts(),
        )..start();
        await reader.whole;
        expect(mostAtOnce, inInclusiveRange(2, 3));
        expect(asked.toSet(), {for (var i = 0; i < 10; i++) '$i'});
        expect(asked.length, 10, reason: 'each once');
        final dir = Directory.systemTemp.createTempSync('ownsemble_parts');
        addTearDown(() => dir.deleteSync(recursive: true));
        final target = File(p.join(dir.path, 'song.m4a'));
        final bytes = await reader.saveTo(target);
        expect(
          bytes,
          [for (var i = 0; i < 10; i++) 100 + i].reduce((a, b) => a + b),
        );
        expect(target.readAsBytesSync(), [
          for (var i = 0; i < 10; i++) ...bytesOf(i),
        ]);
        expect(File('${target.path}.part').existsSync(), isFalse);
      },
    );

    test(
      'a part asked for goes first, and the parts after it follow',
      () async {
        delay = const Duration(milliseconds: 40);
        final reader = PartReader(
          list(30),
          http: http,
          parallel: 2,
          folder: parts(),
        )..start();
        final far = await reader.part(25);
        expect(far.readAsBytesSync(), bytesOf(25));
        await reader.whole;
        // The two running when it was asked, then it and the part after it
        // (both start as those two end, so they may reach the server in
        // either order: CI on Windows, 2026-12-20), then the rest on from
        // there before the start of the song.
        expect(asked.take(2).toSet(), {'0', '1'});
        expect(asked.skip(2).take(2).toSet(), {'25', '26'});
        expect(asked.indexOf('27'), lessThan(asked.indexOf('2')));
        expect(asked.length, 31);
      },
    );

    test(
      'a refused part fails at once, with its status; others go on',
      () async {
        refuse['3'] = 403;
        final reader = PartReader(
          list(5),
          http: http,
          parallel: 2,
          folder: parts(),
        )..start();
        await expectLater(
          reader.part(3),
          throwsA(isA<PartFailed>().having((f) => f.status, 'status', 403)),
        );
        await expectLater(reader.whole, throwsA(isA<PartFailed>()));
        expect(
          asked.where((n) => n == '3'),
          hasLength(1),
          reason: 'not retried',
        );
        expect((await reader.part(4)).readAsBytesSync(), bytesOf(4));
      },
    );

    test('a server error is tried again', () async {
      blips['2'] = 1;
      final reader = PartReader(
        list(3),
        http: http,
        retryPause: Duration.zero,
        folder: parts(),
      )..start();
      await reader.whole;
      expect(asked.where((n) => n == '2'), hasLength(2));
    });

    test('a part that failed for the line is fetched again when asked; '
        'the song is not saved this time', () async {
      blips['2'] = 2;
      final reader = PartReader(
        list(3),
        http: http,
        retryPause: Duration.zero,
        folder: parts(),
      )..start();
      await expectLater(reader.part(2), throwsA(isA<PartFailed>()));
      expect((await reader.part(2)).readAsBytesSync(), bytesOf(2));
      await expectLater(reader.whole, throwsA(isA<PartFailed>()));
    });

    test('a song closed early leaves no unhandled error', () async {
      delay = const Duration(milliseconds: 200);
      final reader = PartReader(list(5), http: http, folder: parts())..start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      reader.close();
      await expectLater(reader.part(4), throwsA(isA<PartFailed>()));
    });

    test(
      'a stalled part is given up after its time, and tried again',
      () async {
        delay = const Duration(milliseconds: 400);
        final reader = PartReader(
          list(1),
          http: http,
          folder: parts(),
          partTimeout: const Duration(milliseconds: 100),
          retryPause: Duration.zero,
        )..start();
        await expectLater(reader.part(1), throwsA(isA<PartFailed>()));
        expect(asked.where((n) => n == '1'), hasLength(2));
      },
    );

    test('the local playlist hands the parts to the player', () async {
      final local = await LocalHls.start();
      addTearDown(local.close);
      final reader = PartReader(list(3), http: http, folder: parts())..start();
      final address = local.add(reader);
      Future<(int, List<int>)> get(Uri uri) async {
        final request = await http.getUrl(uri);
        final response = await request.close();
        final bytes = <int>[];
        await response.forEach(bytes.addAll);
        return (response.statusCode, bytes);
      }

      final (status, text) = await get(address);
      expect(status, 200);
      final copy = String.fromCharCodes(text);
      expect(copy, contains('#EXT-X-MAP:URI="0.mp4"'));
      expect(copy, isNot(contains('127.0.0.1:${server.port}')));
      final (partStatus, part) = await get(address.resolve('2.mp4'));
      expect(partStatus, 200);
      expect(part, bytesOf(2));
      expect((await get(address.resolve('9.mp4'))).$1, 404);
      refuse['3'] = 403;
      final failing = PartReader(list(3), http: http, folder: parts())..start();
      final other = local.add(failing);
      expect((await get(other.resolve('3.mp4'))).$1, 502);
    });
  });
}
