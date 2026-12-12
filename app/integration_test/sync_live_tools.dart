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
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/devices_controller.dart';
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
      (
          // The shown layout's row height (the phone's new layout: 64).
          (library.rowOffset?.call(index) ??
                  (index + library.rowsAbove) * library.rowExtent) -
              position.viewportDimension / 3)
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

/// What sync must make equal on two devices (plan 15 F1): favorites,
/// Stacks with their songs in order, and plays, each by song key, so the
/// devices' own row ids do not matter. [skip]: song keys left out of the
/// favorites (a change one side holds unread).
Map<String, Object?> syncedState(
  LibraryController library,
  CollectionsController collections, {
  Set<String> skip = const {},
}) {
  String keyOf(int trackId) {
    final track = library.byId(trackId);
    return (track == null ? null : songKeyOfTrack(track)) ?? 'row?';
  }

  return {
    'favorites': [
      for (final f in collections.favorites)
        if (!skip.contains(keyOf(f.trackId))) keyOf(f.trackId),
    ]..sort(),
    'stacks': [
      for (final stack in collections.stacks)
        [
          stack.name,
          for (final e in collections.stackEntries(stack.id)) keyOf(e.trackId),
        ],
    ]..sort((a, b) => a.first.compareTo(b.first)),
    // With the device it was heard on (plan 16): both sides must agree.
    'plays': [
      for (final play in collections.history())
        '${keyOf(play.trackId)}@${play.playedAtMs}@${play.device}',
    ]..sort(),
  };
}

/// Counts of [state] for the log: no keys, no names.
String stateCounts(Map<String, Object?> state) {
  final stacks = state['stacks']! as List;
  return 'favorites ${(state['favorites']! as List).length}, '
      'stacks ${stacks.length} (${[for (final s in stacks) (s as List).length - 1].join('+')} songs), '
      'plays ${(state['plays']! as List).length}';
}

/// Where [here] and [there] differ, in counts only; empty when equal.
String stateDifference(Map<String, Object?> here, Map<String, Object?> there) {
  final out = <String>[];
  for (final part in ['favorites', 'stacks', 'plays']) {
    final a = [for (final x in here[part]! as List) jsonEncode(x)];
    final b = [for (final x in there[part]! as List) jsonEncode(x)];
    if (jsonEncode(a) == jsonEncode(b)) continue;
    final onlyHere = a.toSet().difference(b.toSet()).length;
    final onlyThere = b.toSet().difference(a.toSet()).length;
    out.add(
      '$part ${a.length} here vs ${b.length} there '
      '($onlyHere only here, $onlyThere only there)',
    );
  }
  return out.join('; ');
}

/// What the Lyrics place shows for the song [lyrics] shows (plan 18 A4):
/// the source, whether a kept fit times it, and the lines as they show
/// (fit applied), so two devices can be compared. Never printed whole.
Map<String, Object?> shownLyricsView(LyricsController lyrics) {
  final state = lyrics.state;
  if (state is! LyricsShown) {
    return {'source': state.runtimeType.toString(), 'fitted': false};
  }
  final shown = state.lyrics;
  return {
    'source': shown.source,
    'fitted': lyrics.isFitted(shown),
    'lines': lyrics.timedOf(shown).linesToJson(),
  };
}

/// Waits until [lyrics] is done asking for [track] (nothing loading, no
/// better answer still coming), then a few seconds more for a late answer;
/// what it shows then ([shownLyricsView]).
Future<Map<String, Object?>> settledLyrics(
  WidgetTester tester,
  SyncCheck check,
  LyricsController lyrics,
  Track track,
) async {
  bool settled() {
    final state = lyrics.state;
    return lyrics.track?.id == track.id &&
        state is! LyricsLoading &&
        !(state is LyricsShown && state.refreshing);
  }

  await check.waitUntil(
    tester,
    settled,
    timeout: const Duration(seconds: 90),
    what: 'the lyrics of row ${track.id} to settle',
  );
  await check.idle(tester, const Duration(seconds: 4));
  await check.waitUntil(
    tester,
    settled,
    timeout: const Duration(seconds: 90),
    what: 'the lyrics of row ${track.id} to settle again',
  );
  return shownLyricsView(lyrics);
}

/// One line about a [shownLyricsView] for the log: no text.
String lyricsViewLine(Map<String, Object?> view) {
  final lines = view['lines'] as String?;
  final count = lines == null ? 0 : (jsonDecode(lines) as List).length;
  return '${view['source']}${view['fitted'] == true ? ' fitted' : ''}, '
      '$count lines';
}

/// Where two [shownLyricsView]s differ, without text; empty when equal.
String lyricsViewDifference(
  Map<String, Object?> here,
  Map<String, Object?> there,
) {
  if (here['source'] != there['source'] || here['fitted'] != there['fitted']) {
    return 'shows ${lyricsViewLine(here)} vs ${lyricsViewLine(there)}';
  }
  if (here['lines'] == there['lines']) return '';
  final a = jsonDecode(here['lines'] as String? ?? '[]') as List;
  final b = jsonDecode(there['lines'] as String? ?? '[]') as List;
  if (a.length != b.length) return '${a.length} lines vs ${b.length}';
  for (var i = 0; i < a.length; i++) {
    final x = a[i] as Map, y = b[i] as Map;
    if (x['t'] != y['t']) return 'line $i text differs';
    if (x['s'] != y['s']) return 'line $i starts ${x['s']} vs ${y['s']}';
    if (jsonEncode(x) != jsonEncode(y)) return 'line $i word times differ';
  }
  return 'lines differ';
}
