// Real check of plan 13 Stages B and C (Settings): the real app, the real
// test VK account, muted, off-screen.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/settings_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file>
//
// The app runs on a copy of the library ("<data dir>-settings", replaced on
// every run) with nothing stored. The check opens Settings by its gear,
// changes the theme, the covers and the Hear threads there and sees the app
// follow and the header buttons agree; streams songs until three are
// cached; sets a small cache limit while one plays and sees the others'
// files go and the playing one stay and keep playing; caches more, then
// Clear cache while a song plays, the same way; at the end reads the stored
// values back from the database file, as the next start reads them.
// Screenshots go next to the data folder (local only). The output holds
// row ids, sizes and times only, never a title.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

// ignore: avoid_print
void say(String line) => print(line);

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
      await Future<void>.delayed(const Duration(milliseconds: 50));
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
    final file = File(p.join(p.dirname(dataDir), 'settings-$name.png'))
      ..writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot ${file.path}');
  }

  /// Scrolls [key] into sight and taps it, as a click would.
  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  bool picked(WidgetTester tester, String key) => tester
      .widget<SettingSegment>(find.byKey(ValueKey('setting-$key')))
      .selected;

  testWidgets('Settings in the real app', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-settings');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    // Start from the defaults this check changes.
    copied.execute(
      "DELETE FROM settings WHERE key IN ('ui.theme', 'ui.thumbnails', "
      "'stt.threads', 'cache_limit_bytes', 'ui.view')",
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
    final storage = player.storage!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await waitUntil(
      tester,
      () => library.all.isNotEmpty,
      what: 'the library listed',
    );
    say('library: ${library.all.length} rows');

    Brightness brightness() =>
        Theme.of(tester.element(find.byType(LibraryScreen))).brightness;

    // ---- B: the gear opens Settings; changes apply at once ----
    await tapKey(tester, 'nav-settings');
    expect(library.view.kind, ViewKind.settings);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(brightness(), Brightness.dark);
    await shot(tester, 'dark');

    await tapKey(tester, 'setting-theme-light');
    expect(brightness(), Brightness.light, reason: 'the app follows at once');
    final themeButton = tester.widget<IconButton>(
      find.byKey(const ValueKey('toggle-theme')),
    );
    expect(themeButton.tooltip, 'Switch to dark theme');
    await shot(tester, 'light');
    // The header's button turns it back, and Settings shows it.
    await tapKey(tester, 'toggle-theme');
    expect(brightness(), Brightness.dark);
    expect(picked(tester, 'theme-dark'), isTrue);

    await tapKey(tester, 'setting-covers');
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('toggle-thumbnails')))
          .isSelected,
      isFalse,
    );
    await tapKey(tester, 'toggle-thumbnails');
    expect(
      tester.widget<Switch>(find.byKey(const ValueKey('setting-covers'))).value,
      isTrue,
    );

    await tapKey(tester, 'setting-threads-4');
    expect(picked(tester, 'threads-4'), isTrue);
    say('B: theme, covers and threads changed in Settings and in step');

    // ---- C: the cache ----
    /// Streams songs (muted) until [count] more are cached; returns them.
    final candidates = library.all.where((t) => t.durationSec < 300).toList();
    var next = 0;
    Future<List<Track>> cacheSongs(int count) async {
      final cached = <Track>[];
      while (cached.length < count) {
        if (next >= candidates.length) fail('ran out of songs to cache');
        final track = candidates[next++];
        final timing = await player.play(track);
        if (!timing.ok) {
          say('row ${track.id}: did not play (${timing.error})');
          continue;
        }
        expect(timing.sampleRate, greaterThan(0), reason: 'audio decoded');
        await waitUntil(
          tester,
          () => storage.stateOf(track).path != null && !storage.isSaving(track),
          timeout: const Duration(seconds: 90),
          what: 'row ${track.id} cached',
        );
        cached.add(track);
        say(
          'row ${track.id} cached, sound ${timing.toSoundMs} ms, '
          '${storage.fileAt(storage.stateOf(track).path!).lengthSync()} bytes',
        );
      }
      return cached;
    }

    File fileOf(Track track, String path) => storage.fileAt(path);

    Future<void> stillPlaying(Track track, String what) async {
      final before = player.position;
      await waitUntil(
        tester,
        () => player.position - before > const Duration(seconds: 2),
        timeout: const Duration(seconds: 15),
        what: '$what: the song plays on',
      );
      expect(player.current?.id, track.id, reason: what);
      expect(player.playing.value, isTrue, reason: what);
    }

    final first = await cacheSongs(3);
    final paths = {for (final t in first) t.id: storage.stateOf(t).path!};
    final playingNow = first.last; // the last one cached still plays
    expect(player.current?.id, playingNow.id);
    await tester.pump(const Duration(milliseconds: 300));
    await tapKey(tester, 'nav-settings');
    final usedBefore = storage.cachedBytes;
    expect(
      find.textContaining('${sizeText(usedBefore)} used of 5 GB'),
      findsOneWidget,
    );
    await shot(tester, 'storage');

    // A small limit (smaller than one song) while the last one plays: the
    // other two go at once, the playing one stays and plays on.
    final removed = storage.setLimit(1024 * 1024, keep: {playingNow.id});
    await tester.pump();
    say('limit 1 MB: removed rows $removed');
    expect(removed.toSet(), {first[0].id, first[1].id});
    for (final t in first.take(2)) {
      expect(storage.stateOf(t).path, isNull);
      expect(fileOf(t, paths[t.id]!).existsSync(), isFalse);
    }
    expect(storage.stateOf(playingNow).path, paths[playingNow.id]);
    expect(fileOf(playingNow, paths[playingNow.id]!).existsSync(), isTrue);
    await stillPlaying(playingNow, 'after the small limit');
    expect(picked(tester, 'limit-other'), isTrue);
    await tapKey(tester, 'setting-limit-5');
    expect(storage.limitBytes, 5 * 1024 * 1024 * 1024);

    // Clear cache while a song plays: the others go, it stays.
    final more = await cacheSongs(2);
    final playingAgain = more.last;
    final kept = {
      for (final t in [playingNow, ...more]) t.id: storage.stateOf(t).path!,
    };
    await tapKey(tester, 'nav-settings');
    await tapKey(tester, 'settings-clear-cache');
    expect(find.textContaining('Removes 2 cached songs'), findsOneWidget);
    await shot(tester, 'clear-ask');
    await tester.tap(find.byKey(const ValueKey('clear-cache-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    for (final t in [playingNow, more.first]) {
      expect(storage.stateOf(t).path, isNull, reason: 'row ${t.id} cleared');
      expect(fileOf(t, kept[t.id]!).existsSync(), isFalse);
    }
    expect(storage.stateOf(playingAgain).path, kept[playingAgain.id]);
    expect(fileOf(playingAgain, kept[playingAgain.id]!).existsSync(), isTrue);
    expect(find.textContaining('freed'), findsOneWidget);
    await stillPlaying(playingAgain, 'after Clear cache');
    say(
      'clear: kept row ${playingAgain.id}, '
      'cache now ${storage.cachedBytes} bytes',
    );
    await shot(tester, 'cleared');
    await player.stop();

    // ---- What the next start reads ----
    final db = sqlite3.open(p.join(copy.path, 'library.db'));
    String? stored(String key) {
      final rows = db.select('SELECT value FROM settings WHERE key = ?', [key]);
      return rows.isEmpty ? null : rows.first['value'] as String;
    }

    expect(stored('ui.theme'), 'dark');
    expect(stored('ui.thumbnails'), 'on');
    expect(stored('stt.threads'), '4');
    expect(stored('cache_limit_bytes'), '${5 * 1024 * 1024 * 1024}');
    expect(stored('ui.view'), 'settings');
    db.close();
    say('stored: theme, covers, threads, limit and the view as expected');
  });
}
