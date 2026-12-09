// Shared parts of the real sync check (plan 15 E1g): the PC test
// (sync_pc_live_test.dart) and the phone test (sync_phone_live_test.dart)
// take turns through the host's message board (tool/sync_check_host.dart),
// which both reach at 127.0.0.1:18932 (the phone through adb reverse).
//
// Prints names, counts, states and row ids only: never QR texts, recovery
// codes, titles or links.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:path/path.dart' as p;

/// The server both apps name; the host's proxies stand behind it when it
/// is the local one.
const localSyncServer = 'http://127.0.0.1:18936';

/// The pass test/sync/local_server.dart creates groups with.
const localServerPass = 'local-test-pass';

/// The creation pass: the local server's, or the one in [passFile] (an env
/// file holding OWNSEMBLE_SYNC_CREATE_PASS). Never printed.
String createPass(String passFile) {
  if (passFile.isEmpty) return localServerPass;
  for (final line in File(passFile).readAsLinesSync()) {
    const name = 'OWNSEMBLE_SYNC_CREATE_PASS=';
    final at = line.indexOf(name);
    if (at < 0 || line.trimLeft().startsWith('#')) continue;
    var value = line.substring(at + name.length).trim();
    if (value.length >= 2 &&
        (value.startsWith("'") && value.endsWith("'") ||
            value.startsWith('"') && value.endsWith('"'))) {
      value = value.substring(1, value.length - 1);
    }
    return value;
  }
  throw StateError('no OWNSEMBLE_SYNC_CREATE_PASS line in the pass file');
}

class SyncCheck {
  SyncCheck(this.side, this.shotsDir, {this.prefix = 'e1g'});

  /// "pc" or "phone": the prefix of every printed line.
  final String side;
  final String shotsDir;

  /// The start of each screenshot's file name (the check it belongs to).
  final String prefix;

  late LibraryController library;
  late PlayerService player;

  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 5)
    ..idleTimeout = const Duration(seconds: 1);
  static final _board = Uri.parse('http://127.0.0.1:18932');

  void say(String line) {
    final now = DateTime.now().toIso8601String().substring(11, 19);
    // ignore: avoid_print
    print('$side $now: $line');
  }

  Future<void> put(String name, String value) async {
    final request = await _http.putUrl(_board.resolve('/k/$name'));
    request.add(utf8.encode(value));
    final response = await request.close();
    await response.drain<void>();
    expect(response.statusCode, 200, reason: 'board took $name');
  }

  Future<String?> _get(String name) async {
    try {
      final request = await _http.getUrl(_board.resolve('/k/$name'));
      final response = await request.close();
      final text = await utf8.decodeStream(response);
      return response.statusCode == 200 ? text : null;
    } on IOException {
      return null;
    }
  }

  /// Asks the host to cut a device off or let it back in.
  Future<String> act(String action) async {
    final request = await _http.postUrl(_board.resolve('/do/$action'));
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    say('host $action: $text');
    return response.statusCode == 200 ? text : '';
  }

  /// Pumps frames until the other side puts [name]; its value.
  Future<String> waitFor(
    WidgetTester tester,
    String name, {
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final clock = Stopwatch()..start();
    var asked = Stopwatch();
    while (true) {
      if (!asked.isRunning || asked.elapsedMilliseconds > 700) {
        final value = await _get(name);
        if (value != null) {
          say('got $name after ${clock.elapsed.inSeconds} s');
          return value;
        }
        asked = Stopwatch()..start();
      }
      if (clock.elapsed > timeout) fail('timed out waiting for $name');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
  }

  /// Pumps frames until [condition] holds; fails after [timeout].
  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 30),
    String what = 'condition',
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > timeout) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  /// Pumps frames for [time].
  Future<void> idle(WidgetTester tester, Duration time) async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < time) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await waitUntil(
      tester,
      () => target.evaluate().isNotEmpty,
      what: '$key on screen',
    );
    expect(target, findsOneWidget, reason: 'one $key on screen');
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// The app's own picture of the screen, as a PNG in [shotsDir].
  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 300));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(
      Offset.zero & view.flutterView.physicalSize,
      pixelRatio: side == 'phone' ? 0.5 : 1,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(shotsDir, '$prefix-$side-$name.png'))
        .writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot $name');
  }

  /// Scrolls [track] into view in the shown list and taps its title.
  Future<void> tapSong(WidgetTester tester, Track track) async {
    final index = library.visible.indexWhere((t) => t.id == track.id);
    expect(index, isNonNegative, reason: 'row ${track.id} is in the list');
    final position = library.scroll.position;
    library.scroll.jumpTo(
      ((index + library.rowsAbove) * rowHeight - position.viewportDimension / 3)
          .clamp(0, position.maxScrollExtent),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final title = find.descendant(
      of: find.byKey(ValueKey('song-${track.id}')),
      matching: find.text(track.title),
    );
    expect(title, findsWidgets, reason: 'row ${track.id} is built');
    await tester.tap(title.first);
    await tester.pump();
  }

  /// Taps [track]'s row and waits for that play request's result.
  Future<PlayTiming> playByTap(WidgetTester tester, Track track) async {
    final result = player.timings.first;
    await tapSong(tester, track);
    PlayTiming? timing;
    unawaited(result.then((t) => timing = t));
    await waitUntil(
      tester,
      () => timing != null,
      timeout: const Duration(seconds: 40),
      what: 'the play result of row ${track.id}',
    );
    return timing!;
  }

  /// Whether the position still moves a second after the sound started:
  /// mpv advances it only while decoded audio is being played.
  Future<bool> keepsPlaying(WidgetTester tester) async {
    final before = player.position;
    await idle(tester, const Duration(milliseconds: 1200));
    return player.position - before >= const Duration(milliseconds: 500);
  }

  /// Library songs the other device can most likely play too: VK songs in
  /// the library, not gone.
  List<Track> playable() => [
    for (final t in library.all)
      if (t.source == TrackSource.vk && t.inLibrary && !t.isGone) t,
  ];
}
