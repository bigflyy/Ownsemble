import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/storage/audio_storage.dart' show AudioServerException;
import 'package:ownsemble/vk/vk_client.dart';

// Plan 20 D1: a streamed song whose connection broke off mid-song must not
// count as played to its end.
void main() {
  const length = Duration(seconds: 200);

  group('the end of a streamed file', () {
    test('cut off mid-song is a cut, not the end', () {
      expect(
        cutBeforeEnd(
          reachedEnd: false,
          position: const Duration(seconds: 80),
          length: length,
        ),
        isTrue,
      );
    });

    test('that reached mpv whole is the end, even early (a file shorter '
        'than mpv thought)', () {
      expect(
        cutBeforeEnd(
          reachedEnd: true,
          position: const Duration(seconds: 80),
          length: length,
        ),
        isFalse,
      );
    });

    test('cut in the last seconds counts as the end', () {
      expect(
        cutBeforeEnd(
          reachedEnd: false,
          position: length - const Duration(seconds: 2),
          length: length,
        ),
        isFalse,
      );
    });

    test('cut again with no progress since it went on after a cut is the '
        'end', () {
      const before = Duration(seconds: 80);
      expect(
        cutBeforeEnd(
          reachedEnd: false,
          position: before + const Duration(milliseconds: 500),
          length: length,
          resumedFrom: before,
        ),
        isFalse,
      );
      expect(
        cutBeforeEnd(
          reachedEnd: false,
          position: before + const Duration(seconds: 2),
          length: length,
          resumedFrom: before,
        ),
        isTrue,
      );
    });

    test('with no known length is the end', () {
      expect(
        cutBeforeEnd(
          reachedEnd: false,
          position: const Duration(seconds: 80),
          length: Duration.zero,
        ),
        isFalse,
      );
    });
  });

  group('a start that failed', () {
    test('for no route, no answer or a timeout failed for the connection', () {
      for (final error in <Object>[
        const SocketException('Network is unreachable'),
        AudioServerException(0),
        TimeoutException('no sound'),
        const HandshakeException('reset'),
      ]) {
        expect(
          failedForConnection(error, cached: false),
          isTrue,
          reason: '$error',
        );
      }
    });

    test('for the song, or from disk, did not', () {
      expect(
        failedForConnection(AudioServerException(504), cached: false),
        isFalse,
      );
      expect(
        failedForConnection(StateError('no link'), cached: false),
        isFalse,
      );
      expect(
        failedForConnection(VkException('refused', code: 15), cached: false),
        isFalse,
      );
      expect(
        failedForConnection(TimeoutException('no sound'), cached: true),
        isFalse,
      );
    });
  });
}
