// Real check of plan 13 E1: every setting changed in the real app is kept
// after a restart. Two runs of this file on the same copy of the library,
// with a start of the release build between them (tool/tray_check.dart
// --settings-kept), so each is a separate process:
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/settings_restart_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file> \
//       --dart-define=OWNSEMBLE_PHASE=change   (then check)
//
// change: makes "<data dir>-restart" afresh (no stored settings, no audio,
// the readable files folder set to a test folder beside it, never the
// user's Music), opens Settings by its gear and clicks every setting away
// from what it shows; writes what it chose to "<data dir>-restart.json".
// check: opens the same copy and sees the app come back on the Settings
// page with each choice lit and in use (theme, sidebar, player place),
// then switches Start with Windows off again, so no entry stays.
//
// Not changed: Back up (needs the GitHub token; backup_live_test does it),
// "Also merge likely copies" and "+ adds to" (need a second account),
// the folder dialog (a visible window). The output holds keys and values
// only, never a title.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/storage/readable_files.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const phase = String.fromEnvironment('OWNSEMBLE_PHASE');

// ignore: avoid_print
void say(String line) => print(line);

/// Choice rows: the first option of each group that is not lit gets
/// clicked. Threads and the limit offer more; one number is enough.
const choiceGroups = [
  ['theme-dark', 'theme-light'],
  ['sidebar-full', 'sidebar-icons'],
  ['player-side', 'player-bottom'],
  ['calendar-line', 'calendar-color', 'calendar-off'],
  ['follow-words', 'follow-lines'],
  ['hear-gpu', 'hear-cpu'],
  ['threads-auto', 'threads-2', 'threads-4'],
  ['limit-5', 'limit-2', 'limit-none'],
  ['backup-day', 'backup-week', 'backup-hand'],
  ['close-quit', 'close-tray'],
];

/// The settings rows this check may change, as stored.
const settingKeys =
    "key LIKE 'ui.%' OR key LIKE 'stt.%' OR key LIKE 'hear.%' "
    "OR key LIKE 'lyrics.%' OR key LIKE 'files.%' OR key LIKE 'backup.%' "
    "OR key = 'cache_limit_bytes'";

/// Switches that are flipped.
const switches = ['setting-covers', 'setting-readable', 'setting-startup'];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final copy = Directory('$dataDir-restart');
  final expectedFile = File('$dataDir-restart.json');
  final readableFolder = Directory('$dataDir-restart-files');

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
    final file = File(p.join(p.dirname(dataDir), 'restart-$name.png'))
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

  bool shown(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

  bool picked(WidgetTester tester, String key) => tester
      .widget<SettingSegment>(find.byKey(ValueKey('setting-$key')))
      .selected;

  bool switchOn(WidgetTester tester, String key) =>
      tester.widget<Switch>(find.byKey(ValueKey(key))).value;

  Future<LibraryScreen> start(WidgetTester tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      session,
      '--muted',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    await waitUntil(
      tester,
      () => screen.player.isReady && screen.library.all.isNotEmpty,
      what: 'player ready and the library listed',
    );
    return screen;
  }

  testWidgets('change every setting', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    if (readableFolder.existsSync()) readableFolder.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    readableFolder.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    // Only the library stays: every setting starts at its default, except
    // the readable files folder, which must never be the user's Music.
    copied.execute('DELETE FROM settings WHERE $settingKeys');
    copied.execute(
      'INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)',
      [ReadableFiles.folderSetting, readableFolder.path],
    );
    copied.close();

    final screen = await start(tester);
    await tapKey(tester, 'nav-settings');
    expect(screen.library.view.kind, ViewKind.settings);
    await shot(tester, 'before');

    final chosen = <String>[];
    for (final group in choiceGroups) {
      final offered = [
        for (final key in group)
          if (shown('setting-$key')) key,
      ];
      expect(offered.length, greaterThan(1), reason: '$group shows');
      final lit = offered.where((key) => picked(tester, key)).toList();
      final next = offered.firstWhere((key) => !picked(tester, key));
      await tapKey(tester, 'setting-$next');
      expect(picked(tester, next), isTrue, reason: '$next lights at once');
      say('choice ${lit.join('/')} -> $next');
      chosen.add(next);
    }
    final flipped = <String, bool>{};
    for (final key in switches) {
      final before = switchOn(tester, key);
      await tapKey(tester, key);
      final after = switchOn(tester, key);
      expect(after, !before, reason: '$key flips');
      say('switch $key $before -> $after');
      flipped[key] = after;
    }
    await shot(tester, 'changed');

    // What the next start reads.
    final db = sqlite3.open(
      p.join(copy.path, 'library.db'),
      mode: OpenMode.readOnly,
    );
    final stored = {
      for (final row in db.select(
        'SELECT key, value FROM settings WHERE $settingKeys ORDER BY key',
      ))
        row['key'] as String: row['value'] as String,
    };
    db.close();
    say(
      'stored: ${stored.entries.where((e) => !e.key.startsWith('ui.window')).map((e) => '${e.key}=${e.key == ReadableFiles.folderSetting ? '<test folder>' : e.value}').join(', ')}',
    );
    expectedFile.writeAsStringSync(
      jsonEncode({'chosen': chosen, 'switches': flipped}),
    );
    say('PASSED change: ${chosen.length} choices, ${flipped.length} switches');
  }, skip: phase != 'change');

  testWidgets('every setting is kept after a restart', (tester) async {
    final expected = jsonDecode(expectedFile.readAsStringSync()) as Map;
    final chosen = (expected['chosen'] as List).cast<String>();
    final flipped = (expected['switches'] as Map).cast<String, bool>();

    final screen = await start(tester);
    expect(
      screen.library.view.kind,
      ViewKind.settings,
      reason: 'the app comes back where it was left',
    );
    await waitUntil(
      tester,
      () => find.byType(SettingsPage).evaluate().isNotEmpty,
      what: 'the Settings page',
    );
    await shot(tester, 'after');
    final settings = tester
        .widget<SettingsPage>(find.byType(SettingsPage))
        .settings;

    for (final key in chosen) {
      await tester.ensureVisible(find.byKey(ValueKey('setting-$key')));
      await tester.pump();
      expect(picked(tester, key), isTrue, reason: '$key kept');
      say('kept $key');
    }
    for (final MapEntry(:key, :value) in flipped.entries) {
      await tester.ensureVisible(find.byKey(ValueKey(key)));
      await tester.pump();
      expect(switchOn(tester, key), value, reason: '$key kept');
      say('kept $key = $value');
    }

    // In use, not only lit.
    final brightness = Theme.of(tester.element(find.byType(SettingsPage)))
        .brightness;
    expect(
      brightness,
      chosen.contains('theme-light') ? Brightness.light : Brightness.dark,
    );
    expect(settings.rail, chosen.contains('sidebar-icons'));
    expect(
      settings.dock,
      chosen.contains('player-bottom') ? PlayerDock.bottom : PlayerDock.side,
    );
    expect(screen.readable!.folder, readableFolder.path);
    say(
      'in use: $brightness, rail ${settings.rail}, ${settings.dock}, '
      'readable folder the test folder',
    );

    // No start-up entry stays behind.
    if (switchOn(tester, 'setting-startup')) {
      await tapKey(tester, 'setting-startup');
      expect(switchOn(tester, 'setting-startup'), isFalse);
      say('Start with Windows switched off again');
    }
    say('PASSED check');
  }, skip: phase != 'check');
}
