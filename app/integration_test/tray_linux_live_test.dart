// Real check of plan 23 C1 on Linux: the close button and the tray icon in
// the top bar, and Start at login; the real app on a copy of the test
// library, real streaming (muted). Runs on a private session bus with
// tool/linux_tray_dbus.py standing in for GNOME's AppIndicator extension, so
// the icon never reaches the owner's top bar, and with XDG_CONFIG_HOME on a
// check folder, so the owner's ~/.config/autostart is never touched:
//
//   .local/v2-tools/tray-linux-check.sh OUT_DIR
//
// The menu is read and clicked over com.canonical.dbusmenu, as the top bar
// does. The helper runs with Process.run, never runSync: Dart and GTK share
// one thread on Linux, and a blocked thread cannot answer the bus. The tray's Quit, a start at login and a second start end or start
// processes: tray-linux-check.sh checks them on the release build. The output
// holds row ids, menu item names and times only, never a song title.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/desktop_auto_start.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const trayState = String.fromEnvironment('OWNSEMBLE_TRAY_STATE');

// ignore: avoid_print
void say(String line) => print(line);

/// The icon as the top bar sees it: status, title and menu.
Future<Map<String, Object?>> trayItem() async {
  final result = await Process.run('python3', [
    '-I',
    'tool/linux_tray_dbus.py',
    'item',
    trayState,
  ]);
  if (result.exitCode != 0) fail('tray item: ${result.stderr}');
  return jsonDecode('${result.stdout}') as Map<String, Object?>;
}

/// The visible menu items' labels, in order, as the top bar shows them:
/// dbusmenu doubles a literal underscore (a single one marks a shortcut key).
List<String> menuLabels(Map<String, Object?> item) => [
  for (final entry in (item['menu']! as List).cast<Map<String, Object?>>())
    if (entry['visible'] == true && entry['type'] != 'separator')
      '${entry['label']}'.replaceAll('__', '_'),
];

Future<void> clickMenu(String label) async {
  final result = await Process.run('python3', [
    '-I',
    'tool/linux_tray_dbus.py',
    'click',
    trayState,
    label,
  ]);
  if (result.exitCode != 0) fail('click $label: ${result.stderr}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const tray = MethodChannel('ownsemble/tray');

  Future<Map<String, Object?>> nativeState() async =>
      (await tray.invokeMapMethod<String, Object?>('state'))!;

  Future<void> waitUntil(
    WidgetTester tester,
    Future<bool> Function() condition, {
    Duration timeout = const Duration(seconds: 30),
    String what = 'condition',
    bool frames = true,
  }) async {
    final clock = Stopwatch()..start();
    while (!await condition()) {
      if (clock.elapsed > timeout) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // A hidden GTK window draws no frames: a pump would wait forever.
      // The app's own work goes on without them, which is what is checked.
      if (!frames) continue;
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('the close button, the top bar icon and Start at login', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(trayState, isNotEmpty, reason: 'run it by tray-linux-check.sh');
    final config = Platform.environment['XDG_CONFIG_HOME'] ?? '';
    final home = Platform.environment['HOME'] ?? '';
    expect(
      config.isNotEmpty && !p.equals(config, p.join(home, '.config')),
      isTrue,
      reason: "never the owner's own ~/.config",
    );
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

    // ---- The close button quits by default: no icon on the bus ----
    await tapKey(tester, 'nav-settings');
    expect(library.view.kind, ViewKind.settings);
    expect(find.text('DESKTOP'), findsOneWidget);
    expect(find.text('Start at login'), findsOneWidget);
    expect((await nativeState())['iconShown'], isFalse);
    expect(
      File(trayState).readAsStringSync().trim(),
      isEmpty,
      reason: 'no icon registered before the tray is chosen',
    );

    await tapKey(tester, 'setting-close-tray');
    await waitUntil(
      tester,
      () async => File(trayState).readAsStringSync().trim().isNotEmpty,
      what: 'the icon registered with the top bar',
    );
    var item = await trayItem();
    expect(item['status'], 'Active');
    expect(item['title'], 'Ownsemble');
    expect(
      File('${item['icon']}').existsSync(),
      isTrue,
      reason: 'the icon file is in the bundle',
    );
    expect(menuLabels(item), [
      'Open Ownsemble',
      'Play',
      'Next',
      'Quit',
    ], reason: 'no song line before a song');
    say('tray: icon registered, Active, menu ${menuLabels(item)}');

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
      () async => menuLabels(await trayItem()).contains('Pause'),
      what: 'the menu says Pause',
    );
    final playing = player.current!;
    item = await trayItem();
    expect(
      menuLabels(item).first,
      '${playing.artist} - ${playing.title}',
      reason: 'the song line names the song playing',
    );
    expect(
      (item['menu']! as List).cast<Map<String, Object?>>().first['enabled'],
      isFalse,
      reason: 'the song line is not clickable',
    );
    say('tray: song line for row ${playing.id}, then Open, Pause, Next, Quit');

    // ---- Close: the window hides, the song plays on ----
    expect((await nativeState())['windowVisible'], isTrue);
    await tray.invokeMethod('closeWindow');
    await waitUntil(
      tester,
      () async => (await nativeState())['windowVisible'] == false,
      what: 'the window hidden',
      frames: false,
    );
    final before = player.position;
    await Future<void>.delayed(const Duration(seconds: 2));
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
    final ending = player.current!;
    await playback.seek(Duration(seconds: ending.durationSec - 4));
    await waitUntil(
      tester,
      () async => player.current?.id != ending.id && player.playing.value,
      timeout: const Duration(seconds: 60),
      what: 'the next song after the end, while hidden',
      frames: false,
    );
    expect((await nativeState())['windowVisible'], isFalse);
    say(
      'end while hidden: row ${ending.id} ended, row ${player.current!.id} '
      'plays on by itself',
    );

    // ---- The menu, clicked over D-Bus: Next, Pause, Open ----
    final first = player.current!.id;
    await clickMenu('Next');
    await waitUntil(
      tester,
      () async => player.current?.id != first && player.playing.value,
      timeout: const Duration(seconds: 60),
      what: 'the next song playing',
      frames: false,
    );
    await waitUntil(
      tester,
      () async =>
          menuLabels(await trayItem()).first ==
          '${player.current!.artist} - ${player.current!.title}',
      what: 'the song line follows the song',
      frames: false,
    );
    say(
      'menu Next: row $first -> row ${player.current!.id}, song line follows',
    );

    await clickMenu('Pause');
    await waitUntil(
      tester,
      () async =>
          !player.playing.value &&
          menuLabels(await trayItem()).contains('Play'),
      what: 'paused from the menu',
      frames: false,
    );
    say('menu Pause: paused, and the menu says Play');

    await clickMenu('Open Ownsemble');
    await waitUntil(
      tester,
      () async => (await nativeState())['windowVisible'] == true,
      what: 'the window shown again',
      frames: false,
    );
    say('menu Open: the window is back');

    // ---- Quits the app: the icon goes ----
    await tapKey(tester, 'setting-close-quit');
    await waitUntil(
      tester,
      () async => (await trayItem())['status'] == 'Passive',
      what: 'the icon taken out of the top bar',
    );
    expect((await nativeState())['iconShown'], isFalse);
    say('tray: "Quits the app" made the icon Passive (hidden)');

    // ---- Start at login: the entry in the check's autostart folder ----
    final entry = File(p.join(config, 'autostart', autoStartFileName));
    if (entry.existsSync()) entry.deleteSync();
    await tapKey(tester, 'setting-startup');
    expect(entry.existsSync(), isTrue);
    final keys = desktopEntryKeys(entry.readAsStringSync());
    expect(keys['Exec'], desktopAutoStartExec(Platform.resolvedExecutable));
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('setting-startup')))
          .value,
      isTrue,
    );
    await tapKey(tester, 'setting-startup');
    expect(entry.existsSync(), isFalse);
    say(
      'startup: the autostart entry was written for this program and removed',
    );
    await player.stop();
  });
}
