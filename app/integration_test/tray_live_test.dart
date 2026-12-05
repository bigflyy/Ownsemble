// Real check of plan 13 D4 inside the app: the close button and the tray,
// and Start with Windows; the real app on a copy of the test library, real
// streaming (muted), off-screen. The window gets its messages posted to it
// alone, as Windows sends them; nothing takes the user's mouse or keyboard.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/tray_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file>
//
// Settings: "Keeps playing in the tray" shows the icon; a song plays; the
// close button hides the window and the song plays on; the icon's menu
// skips, pauses and opens the window again (not in front: an agent check);
// "Quits the app" removes the icon. Start with Windows writes the Run key
// entry for this program and removes it again, only when the user has no
// entry of their own (else that part is skipped and said). The tray's Quit,
// a second start and the start by Windows end or start processes: they are
// checked on the release build by tool/tray_check.dart. The output holds
// row ids and times only, never a title.

import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/auto_start.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

// ignore: avoid_print
void say(String line) => print(line);

final _user32 = DynamicLibrary.open('user32.dll');
final _findWindowEx = _user32
    .lookupFunction<
      IntPtr Function(IntPtr, IntPtr, Pointer<Utf16>, Pointer<Utf16>),
      int Function(int, int, Pointer<Utf16>, Pointer<Utf16>)
    >('FindWindowExW');
final _windowProcess = _user32
    .lookupFunction<
      Uint32 Function(IntPtr, Pointer<Uint32>),
      int Function(int, Pointer<Uint32>)
    >('GetWindowThreadProcessId');
final _postMessage = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('PostMessageW');
final _foreground = _user32.lookupFunction<IntPtr Function(), int Function()>(
  'GetForegroundWindow',
);

/// This process's main window, found by the runner's class name.
int ownWindow() {
  final className = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final owner = calloc<Uint32>();
  try {
    var window = 0;
    while (true) {
      window = _findWindowEx(0, window, className, nullptr);
      if (window == 0) return 0;
      _windowProcess(window, owner);
      if (owner.value == pid) return window;
    }
  } finally {
    calloc.free(className);
    calloc.free(owner);
  }
}

const _wmClose = 0x0010;
const _wmCommand = 0x0111;
// The tray menu's items (windows/runner/app_tray.cpp).
const _menuOpen = 4101;
const _menuPlayPause = 4102;
const _menuNext = 4103;

/// Reads the Run key entry with reg.exe; null when there is none.
String? runEntry() {
  final result = Process.runSync('reg', [
    'query',
    runKeyPath,
    '/v',
    autoStartName,
  ]);
  if (result.exitCode != 0) return null;
  final line = '${result.stdout}'
      .split('\n')
      .firstWhere((l) => l.contains('REG_SZ'), orElse: () => '');
  return line.substring(line.indexOf('REG_SZ') + 6).trim();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const tray = MethodChannel('ownsemble/tray');

  Future<Map<String, Object?>> trayState() async =>
      (await tray.invokeMapMethod<String, Object?>('state'))!;

  Future<void> waitUntil(
    WidgetTester tester,
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 30),
    String what = 'condition',
  }) async {
    final clock = Stopwatch()..start();
    while (!await condition()) {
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
    final file = File(p.join(p.dirname(dataDir), 'tray-$name.png'))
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

  testWidgets('the close button, the tray and Start with Windows', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-tray');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    copied.execute(
      "DELETE FROM settings WHERE key IN ('ui.view', 'ui.close_button')",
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
    await waitUntil(
      tester,
      () async => player.isReady && library.all.isNotEmpty,
      what: 'player ready and the library listed',
    );
    final window = ownWindow();
    expect(window, isNot(0), reason: 'the main window is found');

    // ---- The close button: quits by default, no icon ----
    await tapKey(tester, 'nav-settings');
    expect(library.view.kind, ViewKind.settings);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(
      tester
          .widget<SettingSegment>(
            find.byKey(const ValueKey('setting-close-quit')),
          )
          .selected,
      isTrue,
    );
    expect((await trayState())['iconShown'], isFalse);

    await tapKey(tester, 'setting-close-tray');
    await waitUntil(
      tester,
      () async => (await trayState())['iconShown'] == true,
      what: 'the tray icon shown',
    );
    await shot(tester, 'settings');
    say('tray: the icon is shown once "Keeps playing in the tray" is picked');

    // ---- A song plays (muted), from a list, so Next has somewhere to go ----
    final list = library.all.where((t) => !t.isGone).take(30).toList();
    var index = 0;
    while (true) {
      if (index >= list.length) fail('no song of 30 played');
      final timing = await playback.playFrom(list, index);
      if (timing != null && timing.ok) {
        expect(timing.sampleRate, greaterThan(0), reason: 'audio decoded');
        say('row ${list[index].id} plays, sound ${timing.toSoundMs} ms');
        break;
      }
      index++;
    }
    await waitUntil(
      tester,
      () async => player.playing.value,
      what: 'the song playing',
    );
    await waitUntil(
      tester,
      () async => (await trayState())['playing'] == true,
      what: 'the tray menu knows it plays',
    );

    // ---- Close: the window hides, the song plays on ----
    _postMessage(window, _wmClose, 0, 0);
    await waitUntil(
      tester,
      () async => (await trayState())['windowVisible'] == false,
      what: 'the window hidden',
    );
    final before = player.position;
    await Future<void>.delayed(const Duration(seconds: 2));
    await tester.pump();
    expect(player.playing.value, isTrue, reason: 'it plays on in the tray');
    expect(
      player.position - before,
      greaterThan(const Duration(milliseconds: 1500)),
      reason: 'the song goes on',
    );
    say(
      'close: window hidden, song went on '
      '${(player.position - before).inMilliseconds} ms in 2 s',
    );

    // ---- A song that ends while hidden moves on by itself ----
    // A hidden window draws no frames: nothing the next song waits for may
    // hang on one (the review of D4 asked).
    final ending = player.current!;
    await playback.seek(Duration(seconds: ending.durationSec - 4));
    await waitUntil(
      tester,
      () async => player.current?.id != ending.id && player.playing.value,
      timeout: const Duration(seconds: 60),
      what: 'the next song after the end, while hidden',
    );
    expect((await trayState())['windowVisible'], isFalse);
    say(
      'end while hidden: row ${ending.id} ended, row ${player.current!.id} '
      'plays on by itself',
    );

    // ---- The tray menu: Next, Pause, Open ----
    final first = player.current!.id;
    _postMessage(window, _wmCommand, _menuNext, 0);
    await waitUntil(
      tester,
      () async => player.current?.id != first && player.playing.value,
      timeout: const Duration(seconds: 60),
      what: 'the next song playing',
    );
    say('menu Next: row $first -> row ${player.current!.id}, playing');

    _postMessage(window, _wmCommand, _menuPlayPause, 0);
    await waitUntil(
      tester,
      () async =>
          !player.playing.value && (await trayState())['playing'] == false,
      what: 'paused from the menu',
    );
    say('menu Pause: paused, and the menu says Play');

    _postMessage(window, _wmCommand, _menuOpen, 0);
    await waitUntil(
      tester,
      () async => (await trayState())['windowVisible'] == true,
      what: 'the window shown again',
    );
    expect(
      _foreground(),
      isNot(window),
      reason: 'an agent check never comes in front of the user',
    );
    say('menu Open: the window is back, behind the user\'s work');

    // ---- Quits the app: the icon goes ----
    await tapKey(tester, 'setting-close-quit');
    await waitUntil(
      tester,
      () async => (await trayState())['iconShown'] == false,
      what: 'the tray icon removed',
    );
    say('tray: "Quits the app" removed the icon');

    // ---- Start with Windows ----
    final users = runEntry();
    if (users != null) {
      say('startup: SKIPPED, the user has a start-up entry of their own');
    } else {
      var made = false;
      addTearDown(() {
        if (made && runEntry() != null) {
          Process.runSync('reg', [
            'delete',
            runKeyPath,
            '/v',
            autoStartName,
            '/f',
          ]);
        }
      });
      await tapKey(tester, 'setting-startup');
      made = true;
      expect(runEntry(), autoStartCommand(Platform.resolvedExecutable));
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('setting-startup')))
            .value,
        isTrue,
      );
      await shot(tester, 'startup-on');
      await tapKey(tester, 'setting-startup');
      expect(runEntry(), isNull);
      made = false;
      say('startup: the entry was written for this program and removed');
    }
    await player.stop();
  });
}
