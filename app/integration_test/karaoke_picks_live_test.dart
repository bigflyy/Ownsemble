// Real check of plan 11 F3: picking songs in the Songs list with real
// clicks (Ctrl-click, Shift-click, a plain click while picking) and making
// karaoke videos of the picked songs from the bar, in the real app, muted,
// off-screen. TEST ACCOUNT ONLY, nothing changed on VK.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 OWNSEMBLE_KARAOKE_OUT=<copy>/videos \
//   OWNSEMBLE_KARAOKE_MODELS=<a copy's models folder> \
//   flutter test integration_test/karaoke_picks_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/gate-words \
//       --dart-define=OWNSEMBLE_SESSION=<absolute path>/.local/v2-test/session.json
//
// The app runs on a copy of the data folder ("<data dir>-picks", replaced on
// every run); the models are hard-linked from OWNSEMBLE_KARAOKE_MODELS.
// Videos go to OWNSEMBLE_KARAOKE_OUT, never Videos.
//
// Steps: Songs, the first four rows: Ctrl-click row 1, Shift-click row 4
// (four picked), a plain click on row 4 (unpicked, nothing plays), Esc
// (none picked), Ctrl-click three songs with timed lyrics; the bar's Karaoke videos...
// opens the dialog for the 3 picked songs; Landscape, With voice,
// Automatic; every song that can be made is made, straight into the videos
// folder (no subfolder). After: picks cleared, no helper left, karaoke-tmp
// empty. Prints counts, reasons and times only (no song names: the chat
// stays English).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

import 'own_window.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

// ignore: avoid_print
void say(String line) => print(line);

int rssMb() => ProcessInfo.currentRss ~/ (1 << 20);

/// How many ownsemble_hear.exe processes this app started run now: the
/// user's own installed app may run one too, so only children of this
/// process count (session 73).
Future<int> helpers() async {
  final list = await Process.run('powershell', [
    '-NoProfile',
    '-Command',
    '(Get-CimInstance Win32_Process -Filter "Name=\'ownsemble_hear.exe\' '
        'AND ParentProcessId=$pid" | Measure-Object).Count',
  ]);
  return int.tryParse('${list.stdout}'.trim()) ?? 0;
}

void copyFolder(Directory from, String to) {
  for (final file in from.listSync(recursive: true).whereType<File>()) {
    final target = p.join(to, p.relative(file.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    file.copySync(target);
  }
}

/// Hard links to every file of [from] under [to] (a copy when a link
/// cannot be made). Returns how many were copied.
int linkFolder(Directory from, String to) {
  var copied = 0;
  for (final file in from.listSync(recursive: true).whereType<File>()) {
    final target = p.join(to, p.relative(file.path, from: from.path));
    Directory(p.dirname(target)).createSync(recursive: true);
    final made = Process.runSync('cmd', [
      '/c',
      'mklink',
      '/H',
      target,
      file.path,
    ]);
    if (made.exitCode != 0 || !File(target).existsSync()) {
      file.copySync(target);
      copied++;
    }
  }
  return copied;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 60),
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

  testWidgets('pick songs with clicks, karaoke videos of the picked songs', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(session, isNotEmpty, reason: 'pass OWNSEMBLE_SESSION');
    expect(
      session.toLowerCase().contains('session-2'),
      isFalse,
      reason: 'test account',
    );
    expect(
      p.basename(p.dirname(p.normalize(dataDir))),
      'v2-test',
      reason: 'a data folder directly inside .local/v2-test',
    );
    final copy = Directory('$dataDir-picks');
    final out = Platform.environment['OWNSEMBLE_KARAOKE_OUT'] ?? '';
    expect(
      p.isWithin(copy.path, out),
      isTrue,
      reason: 'OWNSEMBLE_KARAOKE_OUT inside the copy, never Videos',
    );

    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in [
      'library.db',
      'library.db-wal',
      'library.db-shm',
      'playlists.json',
    ]) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    for (final folder in ['covers', 'fit-cache']) {
      final from = Directory(p.join(dataDir, folder));
      if (from.existsSync()) copyFolder(from, p.join(copy.path, folder));
    }
    // The cached audio is only read: links, like the models.
    var copied = 0;
    final cache = Directory(p.join(dataDir, 'cache'));
    if (cache.existsSync()) {
      copied += linkFolder(cache, p.join(copy.path, 'cache'));
    }
    final models = Platform.environment['OWNSEMBLE_KARAOKE_MODELS'];
    expect(models, isNotNull, reason: 'pass OWNSEMBLE_KARAOKE_MODELS');
    copied += linkFolder(Directory(models!), p.join(copy.path, 'models'));
    say('cache and models linked (copied: $copied)');
    final videos = Directory(out)..createSync(recursive: true);

    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      session,
      '--muted',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final exports = screen.karaoke!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await screen.sync!.idle.timeout(const Duration(minutes: 5));
    final window = OwnWindow.find();
    window.resize((1600 * window.scale).round(), (1000 * window.scale).round());
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    // 1. Songs, the first rows.
    library.showView(LibraryView.songs);
    await waitUntil(
      tester,
      () => library.view.kind == ViewKind.songs && library.visible.length >= 4,
      what: 'the songs',
    );
    await tester.pump(const Duration(milliseconds: 300));
    final ids = [for (final track in library.visible.take(4)) track.id];
    Finder row(int i) => find.byKey(ValueKey('song-${ids[i]}'));
    final playingBefore = player.current?.id;
    List<int> picked() => [for (final t in library.picks.tracks) t.id];
    Future<void> click(int i, {LogicalKeyboardKey? holding}) async {
      if (holding != null) {
        await tester.sendKeyDownEvent(holding);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.tap(row(i));
      if (holding != null) await tester.sendKeyUpEvent(holding);
      await tester.pump(const Duration(milliseconds: 150));
      final keys = HardwareKeyboard.instance.logicalKeysPressed
          .map((key) => key.keyLabel)
          .join('+');
      say(
        '  click row ${i + 1}${holding == null ? '' : ' with ${holding.keyLabel}'}: '
        '${library.picks.count} picked, keys held [$keys], view '
        '${library.view.kind.name}, playing changed '
        '${player.current?.id != playingBefore}',
      );
    }

    await click(0, holding: LogicalKeyboardKey.controlLeft);
    expect(picked(), [ids[0]], reason: 'Ctrl-click picks');
    expect(find.byKey(const ValueKey('picks-bar')), findsOneWidget);
    await click(3, holding: LogicalKeyboardKey.shiftLeft);
    expect(picked().toSet(), ids.toSet(), reason: 'Shift-click: the range');
    await click(3);
    expect(picked().toSet(), ids.take(3).toSet(), reason: 'plain click');
    expect(player.current?.id, playingBefore, reason: 'nothing played');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 150));
    expect(library.picks.active, isFalse, reason: 'Esc');
    expect(find.byKey(const ValueKey('picks-bar')), findsNothing);
    say(
      '  after Esc: keys held [${HardwareKeyboard.instance.logicalKeysPressed.map((key) => key.keyLabel).join('+')}]',
    );
    // Then three songs whose timed lyrics are stored (live check 75c: the
    // first rows have none, so nothing could be made), each scrolled to
    // and Ctrl-clicked.
    final lyrics = screen.lyrics!;
    bool timedSong(Track track) {
      final song = lyrics.songLyricsOf(track);
      final state = song?.state;
      return state is LyricsShown && song!.timedOf(state.lyrics).timed;
    }

    final timedRows = [
      for (var i = 0; i < library.visible.length; i++)
        if (library.visible[i].inLibrary && timedSong(library.visible[i])) i,
    ].take(3).toList();
    say('songs with timed lyrics at rows ${timedRows.map((r) => r + 1)}');
    expect(timedRows, hasLength(3));
    final pickedIds = [for (final r in timedRows) library.visible[r].id];
    for (final r in timedRows) {
      final position = library.scroll.position;
      library.scroll.jumpTo(
        ((r - 2) * rowHeight).clamp(0.0, position.maxScrollExtent),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(ValueKey('song-${library.visible[r].id}')));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(picked(), pickedIds);
    expect(player.current?.id, playingBefore, reason: 'nothing played');
    final count = tester
        .widget<Text>(find.byKey(const ValueKey('picks-count')))
        .data;
    say('bar: $count');
    expect(count, '3 songs picked');

    // 2. The bar's Karaoke videos...: the dialog looks up the 3 songs.
    await tester.tap(find.byKey(const ValueKey('picks-karaoke')));
    final lookUp = Stopwatch()..start();
    await waitUntil(
      tester,
      () => find
          .byKey(const ValueKey('karaoke-batch-dialog'))
          .evaluate()
          .isNotEmpty,
      what: 'the dialog',
    );
    expect(library.picks.count, 3, reason: 'kept until the videos are made');
    final name = tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-batch-name')))
        .data!;
    say('dialog name: $name');
    expect(name, contains('3 picked songs'));
    String summary() => tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-batch-summary')))
        .data!;
    await waitUntil(
      tester,
      () => !summary().startsWith('Looking up') && !summary().startsWith('VK'),
      timeout: const Duration(minutes: 4),
      what: 'the lyrics of every song',
    );
    final lookUpMs = lookUp.elapsedMilliseconds;
    final summaryText = summary();
    say('dialog: $summaryText (looked up in $lookUpMs ms)');
    final savedIn = find.textContaining('Saved in ');
    final savedText = tester.widget<Text>(savedIn.first).data ?? '';
    expect(
      savedText,
      contains('Saved in ${videos.path}.'),
      reason: 'no subfolder for songs picked in Songs',
    );

    for (final (rowKey, word) in [
      ('karaoke-shape', 'Landscape'),
      ('karaoke-voice', 'With voice'),
      ('karaoke-timing', 'Automatic'),
      ('karaoke-fill', 'Word by word'),
    ]) {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(rowKey)),
          matching: find.text(word),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('karaoke-export')),
    );
    expect(button.onPressed, isNotNull, reason: 'some song can be made');
    await tester.tap(find.byKey(const ValueKey('karaoke-export')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(library.picks.active, isFalse, reason: 'making them ends picking');
    await tester.pump(const Duration(milliseconds: 400));

    // 3. The batch runs to the end.
    final batch = exports.job?.request.batch ?? exports.waiting.first.batch!;
    say('batch: ${batch.songs} songs queued, ${batch.skipped.length} skipped');
    for (final skip in batch.skipped) {
      say('  skipped: ${skip.why}');
    }
    final clock = Stopwatch()..start();
    var peak = rssMb();
    final sampler = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = rssMb();
      if (now > peak) peak = now;
    });
    await waitUntil(
      tester,
      () => batch.finished && !exports.busy,
      timeout: const Duration(minutes: 30),
      what: 'the batch',
    );
    sampler.cancel();
    await tester.pump(const Duration(milliseconds: 400));
    final rowText = tester
        .widget<Text>(find.byKey(const ValueKey('karaoke-status-text')))
        .data!;
    say('row after: $rowText');
    say(
      'batch: ${batch.made.length} videos, ${batch.failed.length} failed, '
      '${clock.elapsedMilliseconds} ms, memory peak $peak MB (debug)',
    );
    for (final failed in batch.failed) {
      say('  failed: ${failed.why}');
    }

    final files = videos.listSync().whereType<File>().toList();
    final folders = videos.listSync().whereType<Directory>().toList();
    expect(batch.failed, isEmpty);
    expect(batch.songs + batch.skipped.length, 3);
    expect(batch.made.length, batch.songs, reason: 'one video a song');
    expect(files.length, batch.songs, reason: 'straight in the folder');
    expect(folders, isEmpty, reason: 'no subfolder');
    expect(rowText, contains('3 picked songs'));
    expect(await helpers(), 0, reason: 'the helper ends after the export');
    final scratch = Directory(p.join(copy.path, 'karaoke-tmp'));
    final left = scratch.existsSync() ? scratch.listSync().length : 0;
    expect(left, 0, reason: 'every job folder removed');

    File(p.join(copy.path, 'karaoke-picks-live.json')).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'bar': count,
        'dialogName': name,
        'lookUpMs': lookUpMs,
        'summary': summaryText,
        'skipped': [for (final skip in batch.skipped) skip.why],
        'queued': batch.songs,
        'ms': clock.elapsedMilliseconds,
        'videos': [
          for (final file in files)
            {'bytes': file.lengthSync(), 'path': file.path},
        ],
        'row': rowText,
        'memoryPeakMB': peak,
      }),
    );
    say('videos: ${files.length}, scratch left $left');
    expect(tester.takeException(), isNull);
  });
}
