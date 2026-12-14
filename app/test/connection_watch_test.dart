import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/storage/offline_mode.dart';
import 'package:ownsemble/vk/connection_watch.dart';
import 'package:ownsemble/vk/vk_client.dart';

/// Offline mode turns on by itself when VK cannot be reached (plan 20 B1,
/// B2). The errors are the ones a request fails with on a PC or phone with
/// no connection: a failed name lookup or connect (SocketException), and a
/// stalled request (VkException 'did not answer in time').
void main() {
  late OfflineMode mode;
  late bool reachable;
  late int probes;
  late ConnectionWatch watch;

  setUp(() {
    mode = OfflineMode(isStored: (_) => true);
    reachable = false;
    probes = 0;
    watch = ConnectionWatch(
      mode: mode,
      probe: () async {
        probes++;
        return reachable;
      },
    );
  });
  tearDown(() => watch.dispose());

  const noLookup = SocketException(
    "Failed host lookup: 'web.api.vk.ru'",
    osError: OSError('No such host is known.', 11001),
  );

  test('a failed request and a failed check turn it on', () {
    fakeAsync((async) {
      watch.report(noLookup);
      async.flushMicrotasks();
      expect(probes, 1);
      expect(mode.on, isTrue);
      expect(mode.reason, OfflineReason.noInternet);
      expect(watch.lost, isTrue);
      // More failures while lost check nothing more.
      watch.report(noLookup);
      async.flushMicrotasks();
      expect(probes, 1);
    });
  });

  test('VK reachable: a failed request alone changes nothing', () {
    fakeAsync((async) {
      reachable = true;
      watch.report(noLookup);
      async.flushMicrotasks();
      expect(probes, 1);
      expect(mode.on, isFalse);
    });
  });

  test("VK's own answers and refusals are not a lost connection", () {
    fakeAsync((async) {
      watch.report(VkException('audio.get error 15: Access denied', code: 15));
      watch.report(const FormatException('Unexpected character'));
      async.flushMicrotasks();
      expect(probes, 0);
      watch.report(
        VkException(
          'VK did not answer in time (no reply within 15 s or silent for '
          '15 s)',
          transient: true,
        ),
      );
      async.flushMicrotasks();
      expect(probes, 1);
      expect(mode.on, isTrue);
    });
  });

  test('checked every 30 s; back on, offline mode goes off', () {
    fakeAsync((async) {
      watch.report(noLookup);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 61));
      expect(probes, 3);
      expect(mode.on, isTrue);
      reachable = true;
      async.elapse(const Duration(seconds: 30));
      expect(mode.on, isFalse);
      expect(watch.lost, isFalse);
      async.elapse(const Duration(minutes: 5));
      expect(probes, 4, reason: 'no checks once back');
    });
  });

  test('a request that gets through ends it at once', () {
    fakeAsync((async) {
      watch.report(noLookup);
      async.flushMicrotasks();
      expect(mode.on, isTrue);
      watch.report(null);
      expect(mode.on, isFalse);
    });
  });

  test('turned on by hand, it stays on when the connection is back', () {
    fakeAsync((async) {
      mode.setByHand(true);
      watch.report(noLookup);
      async.flushMicrotasks();
      reachable = true;
      async.elapse(const Duration(seconds: 30));
      expect(mode.noInternet, isFalse);
      expect(mode.on, isTrue);
      expect(mode.reason, OfflineReason.byHand);
    });
  });

  test('Turn off while lost: the next failure checks again', () {
    fakeAsync((async) {
      watch.report(noLookup);
      async.flushMicrotasks();
      mode.setByHand(false);
      expect(mode.on, isFalse);
      expect(watch.lost, isFalse);
      async.elapse(const Duration(minutes: 2));
      expect(probes, 1, reason: 'no checks after Turn off');
      watch.report(noLookup);
      async.flushMicrotasks();
      expect(probes, 2);
      expect(mode.on, isTrue);
    });
  });
}
