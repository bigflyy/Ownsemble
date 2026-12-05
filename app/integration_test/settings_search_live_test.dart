// Real check of the settings search (2026-12-05, the user: "it should be a
// settings search"): the real app on a copy of the test library, off-screen.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/settings_search_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file>
//
// The app runs on a copy of the library ("<data dir>-settings-search",
// replaced on every run). The check types a song search on Songs, opens
// Settings by its gear and sees an empty box that says "Search settings";
// types "cache" and sees only the cache rows; types a word no setting has
// and sees the no-match line; Esc empties the box; leaves Settings and sees
// the song search again, untouched. Screenshots go next to the data folder
// (local only). The output holds counts only, never a title.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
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
    final file = File(p.join(p.dirname(dataDir), 'settings-search-$name.png'))
      ..writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot ${file.path}');
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('the search box searches settings on Settings', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-settings-search');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    copied.execute("DELETE FROM settings WHERE key = 'ui.view'");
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
    await waitUntil(
      tester,
      () => library.all.isNotEmpty,
      what: 'the library listed',
    );
    say('library: ${library.all.length} rows');

    final box = find.byKey(const ValueKey('search-box'));
    TextField field() => tester.widget<TextField>(box);

    // A song search on Songs: a common letter pair finds some songs.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    await tester.enterText(box, 'an');
    await settle(tester);
    final found = library.visible.length;
    expect(found, greaterThan(0));
    say('song search: $found of ${library.all.length} rows');

    // ---- Settings: its own empty box ----
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(tester);
    expect(library.view.kind, ViewKind.settings);
    expect(field().decoration!.hintText, 'Search settings');
    expect(field().controller!.text, isEmpty);
    expect(find.text('Theme'), findsOneWidget);
    await shot(tester, 'empty');

    bool boxFocused() => tester
        .widget<EditableText>(
          find.descendant(of: box, matching: find.byType(EditableText)),
        )
        .focusNode
        .hasFocus;
    // Ctrl+F goes to the settings box, as on the songs.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(boxFocused(), isTrue, reason: 'Ctrl+F focuses the settings box');
    await tester.enterText(box, 'cache');
    await settle(tester);
    say(
      'after typing: box ${field().controller!.text.length} letters, '
      'song search ${library.searchText.text.length} letters, '
      'view ${library.view.kind.name}',
    );
    expect(find.text('Song cache'), findsOneWidget);
    expect(find.text('Cache limit'), findsOneWidget);
    expect(find.text('Theme'), findsNothing);
    expect(find.text('Follow the singing'), findsNothing);
    expect(library.view.kind, ViewKind.settings, reason: 'Settings stays');
    expect(library.searchText.text, 'an', reason: 'the song search waits');
    await shot(tester, 'cache');

    await tester.enterText(box, 'gpu');
    await settle(tester);
    expect(find.text('Hear the words on'), findsOneWidget);
    expect(find.text('Song cache'), findsNothing);

    await tester.enterText(box, 'qqqzz');
    await settle(tester);
    expect(find.text('No settings match "qqqzz"'), findsOneWidget);
    await shot(tester, 'none');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(field().controller!.text, isEmpty);
    expect(find.text('Theme'), findsOneWidget);
    say('settings search: cache, gpu, no match and Esc as expected');

    // ---- Back on Songs: the song search is there again ----
    await tester.enterText(box, 'theme');
    await settle(tester);
    library.goBack();
    await settle(tester);
    expect(library.view.kind, isNot(ViewKind.settings));
    expect(field().controller!.text, 'an');
    expect(field().decoration!.hintText, 'Search artist, title or album');
    expect(library.visible.length, found);
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await settle(tester);
    expect(field().controller!.text, isEmpty, reason: 'starts empty again');
    say('songs: the song search came back with $found rows');
  });
}
