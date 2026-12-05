// Real check of plan 13 D3 inside the app: readable song files. The real
// app on a copy of the test library, real downloads from the test VK
// account (muted, nothing changed on VK), off-screen; the folders are test
// folders beside the data folder, never the user's Music.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/readable_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file>
//
// Settings: the switch turns readable files on; two real downloads appear
// as "Artist - Title.mp3"; each file's audio is the stored download's audio
// byte for byte, and two readers that are not the app's own read its tags:
// ffprobe (title, artist, MP3 audio, the cover picture) and Windows' own
// property system (System.Title, System.Music.Artist, as Explorer shows
// them). A removed download takes its file away; a new folder gets the
// files moved; switched off, a new download writes nothing and a removed
// one leaves its file. The output holds row ids, counts and times only,
// never a title.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/storage/id3_tag.dart';
import 'package:ownsemble/storage/readable_files.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

// ignore: avoid_print
void say(String line) => print(line);

/// What ffprobe reads from [file]: its tags and its streams' codecs.
Map<String, Object?> probe(File file) {
  final result = Process.runSync('ffprobe', [
    '-v',
    'error',
    '-print_format',
    'json',
    '-show_format',
    '-show_streams',
    file.path,
  ], stdoutEncoding: utf8);
  expect(result.exitCode, 0, reason: 'ffprobe reads the file');
  return jsonDecode(result.stdout as String) as Map<String, Object?>;
}

/// Title and artist as Windows' property system reads them (what Explorer
/// shows in its columns and Details pane).
({String title, String artist}) windowsTags(File file) {
  final script =
      '[Console]::OutputEncoding = [Text.Encoding]::UTF8; '
      r'$s = New-Object -ComObject Shell.Application; '
      r"$f = $s.Namespace($env:RF_DIR).ParseName($env:RF_NAME); "
      r"$f.ExtendedProperty('System.Title'); "
      r"$f.ExtendedProperty('System.Music.Artist') -join '; '";
  final result = Process.runSync(
    'powershell',
    ['-NoProfile', '-NonInteractive', '-Command', script],
    environment: {'RF_DIR': file.parent.path, 'RF_NAME': p.basename(file.path)},
    stdoutEncoding: utf8,
  );
  expect(result.exitCode, 0, reason: 'Windows reads the file');
  final lines = (result.stdout as String)
      .split(RegExp(r'\r?\n'))
      .where((line) => line.isNotEmpty)
      .toList();
  return (
    title: lines.isNotEmpty ? lines[0] : '',
    artist: lines.length > 1 ? lines[1] : '',
  );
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

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 500));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(Offset.zero & view.size);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(p.join(p.dirname(dataDir), 'readable-$name.png'))
      ..writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot ${file.path}');
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('readable song files from real downloads', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-readable');
    final music = Directory('$dataDir-readable-music');
    final moved = Directory('$dataDir-readable-moved');
    for (final folder in [copy, music, moved]) {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    }
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    copied.execute(
      "DELETE FROM settings WHERE key IN ('ui.view', 'files.readable')",
    );
    copied.execute(
      'INSERT INTO settings (key, value) VALUES (?, ?) '
      'ON CONFLICT (key) DO UPDATE SET value = excluded.value',
      [ReadableFiles.folderSetting, music.path],
    );
    copied.close();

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
    final playback = screen.playback;
    final readable = screen.readable!;
    await waitUntil(
      tester,
      () => player.isReady && library.all.isNotEmpty,
      what: 'player ready and the library listed',
    );
    expect(readable.on, isFalse);
    expect(readable.folder, music.path);

    // ---- Settings: switch on ----
    await tapKey(tester, 'nav-settings');
    expect(library.view.kind, ViewKind.settings);
    await tapKey(tester, 'setting-readable');
    expect(readable.on, isTrue);
    expect(find.byKey(const ValueKey('settings-readable-folder')), findsOne);
    say('settings: switched on, the folder row shows');

    // ---- Two real downloads (VK refuses some songs: the next is tried) ----
    final candidates = library.all
        .where((t) => !t.isGone && t.inLibrary)
        .take(40)
        .toList();
    final downloaded = <Track>[];
    for (final track in candidates) {
      if (downloaded.length == 3) break;
      final clock = Stopwatch()..start();
      final error = await playback.download(track);
      await tester.pump();
      if (error == null) {
        downloaded.add(track);
        say('row ${track.id} downloaded in ${clock.elapsedMilliseconds} ms');
      } else {
        say('row ${track.id} not downloaded (VK), next');
      }
    }
    expect(downloaded, hasLength(3), reason: 'three real downloads');
    final ids = {for (final t in downloaded) readableOwnId(t)};

    /// The id in a file's first 4 KB; the file is closed again at once, so
    /// the app can still delete or move it.
    String? idOf(File file) {
      final open = file.openSync();
      try {
        return ownIdOf(open.readSync(4096));
      } finally {
        open.closeSync();
      }
    }

    Map<String, File> ours(Directory folder) => {
      if (folder.existsSync())
        for (final entry in folder.listSync().whereType<File>())
          if (!entry.path.endsWith('.part'))
            if (idOf(entry) case final id?) id: entry,
    };

    final clock = Stopwatch()..start();
    await waitUntil(
      tester,
      () => ours(music).length == 3 && !readable.running,
      what: 'three readable files written',
    );
    say(
      'written: 3 files ${clock.elapsedMilliseconds} ms after the last '
      'download; error ${readable.error}',
    );
    expect(readable.error, isNull);
    expect(ours(music).keys.toSet(), ids);
    await shot(tester, 'settings-on');

    // ---- Each file: name, tags (three readers), audio byte for byte ----
    for (final track in downloaded) {
      final file = ours(music)[readableOwnId(track)]!;
      final name = p.basename(file.path);
      expect(
        name == readableFileName(track) ||
            RegExp(r' \(\d+\)\.mp3$').hasMatch(name),
        isTrue,
        reason: 'row ${track.id}: "Artist - Title.mp3"',
      );
      final bytes = file.readAsBytesSync();
      final tags = readId3v23(bytes)!;
      expect(tags.title, track.title, reason: 'row ${track.id} title');
      expect(tags.artist, track.artist, reason: 'row ${track.id} artist');
      final stored = playback.player.storage!.fileAt(
        playback.player.storage!.stateOf(track).path!,
      );
      final source = stored.readAsBytesSync();
      expect(
        bytes.sublist(audioStartOf(bytes)!),
        source.sublist(audioStartOf(source)!),
        reason: 'row ${track.id}: the audio is the download\'s',
      );

      final probed = probe(file);
      final format = probed['format']! as Map<String, Object?>;
      final probeTags = (format['tags'] as Map<String, Object?>?) ?? {};
      expect(probeTags['title'], track.title, reason: 'ffprobe title');
      expect(probeTags['artist'], track.artist, reason: 'ffprobe artist');
      final streams = [
        for (final s in probed['streams']! as List<Object?>)
          (s! as Map<String, Object?>)['codec_name'],
      ];
      expect(streams.first, 'mp3', reason: 'ffprobe: MP3 audio');
      final duration = double.parse(format['duration']! as String);
      expect(
        (duration - track.durationSec).abs(),
        lessThan(3),
        reason: 'row ${track.id}: ffprobe duration ${duration.round()} s',
      );
      final hasPicture = streams.length > 1;
      if (track.hasCover) {
        expect(tags.cover, isNotNull, reason: 'row ${track.id} cover');
        expect(hasPicture, isTrue, reason: 'ffprobe sees the cover');
      }

      final windows = windowsTags(file);
      expect(windows.title, track.title, reason: 'Windows title');
      expect(windows.artist, track.artist, reason: 'Windows artist');
      say(
        'row ${track.id}: file ${bytes.length} bytes, tags read by the app, '
        'ffprobe and Windows; audio equal; cover '
        '${tags.cover == null ? 'none' : '${tags.cover!.length} bytes'} '
        '(${track.hasCover ? 'VK has one' : 'VK has none'}); '
        'duration ${duration.round()} of ${track.durationSec} s',
      );
    }

    // ---- A removed download removes its file ----
    final removed = downloaded.removeAt(0);
    playback.removeDownload(removed);
    await waitUntil(
      tester,
      () => !ours(music).containsKey(readableOwnId(removed)),
      what: 'the removed download\'s file gone',
    );
    expect(ours(music), hasLength(2));
    say('row ${removed.id}: download removed, its file went with it');

    // ---- A new folder: the files move ----
    readable.setFolder(moved.path);
    await tester.pump();
    await waitUntil(
      tester,
      () => ours(moved).length == 2 && !readable.running,
      what: 'the files moved',
    );
    expect(ours(music), isEmpty);
    expect(find.text(moved.path), findsOne);
    say('folder changed: 2 files moved, none left in the old folder');

    // ---- Off: nothing new, nothing removed ----
    await tapKey(tester, 'setting-readable');
    expect(readable.on, isFalse);
    final kept = downloaded.first;
    playback.removeDownload(kept);
    Track? another;
    for (final track in candidates) {
      if (downloaded.contains(track) || track.id == removed.id) continue;
      if (await playback.download(track) == null) {
        another = track;
        break;
      }
    }
    expect(another, isNotNull, reason: 'one more real download');
    await Future<void>.delayed(const Duration(seconds: 4));
    await tester.pump();
    expect(ours(moved).keys.toSet(), {
      for (final t in downloaded) readableOwnId(t),
    });
    say(
      'off: row ${another!.id} downloaded, no file; row ${kept.id} '
      'removed, its file stays',
    );
    await shot(tester, 'settings-off');
    await player.stop();
  });
}
