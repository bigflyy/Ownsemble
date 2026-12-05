import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/auto_start.dart';
import 'package:ownsemble/platform/app_tray.dart';
import 'package:ownsemble/ui/shell_settings.dart';

/// Plan 13 D4: the close button can keep the app playing in the tray, and
/// the app can start with Windows, minimized.

/// The tray icon and the window as the native side would see them.
class _FakeWindow implements TrayWindow {
  bool iconOn = false;
  String tooltip = '';
  bool playing = false;
  int hides = 0;
  int iconCalls = 0;

  @override
  void Function(TrayCommand command)? onCommand;

  @override
  Future<void> setIcon({
    required bool on,
    required String tooltip,
    required bool playing,
  }) async {
    iconCalls++;
    iconOn = on;
    this.tooltip = tooltip;
    this.playing = playing;
  }

  @override
  Future<void> hideWindow() async => hides++;
}

Track _track(String artist, String title) => Track(
  id: 1,
  sourceId: 1,
  source: TrackSource.vk,
  artist: artist,
  title: title,
  durationSec: 200,
);

void main() {
  group('the close button setting', () {
    test('quits by default, and the choice is kept', () {
      final saved = <String, String?>{};
      ShellSettings start() => ShellSettings(
        read: (key) => saved[key],
        write: (key, value) => saved[key] = value,
        cores: 8,
      );
      final settings = start();
      expect(settings.closeToTray, isFalse);
      var told = 0;
      settings.addListener(() => told++);
      settings.setCloseToTray(true);
      expect(settings.closeToTray, isTrue);
      expect(told, 1);
      settings.setCloseToTray(true);
      expect(told, 1, reason: 'the same value tells nobody');
      expect(start().closeToTray, isTrue);
      settings.setCloseToTray(false);
      expect(start().closeToTray, isFalse);
    });
  });

  group('AppTray', () {
    late ShellSettings settings;
    late _FakeWindow window;
    late ValueNotifier<bool> playing;
    late StreamController<Track?> current;
    late List<String> did;
    late AppTray tray;

    AppTray makeTray({bool startedByWindows = false, Track? now}) => AppTray(
      settings: settings,
      window: window,
      playing: playing,
      current: current.stream,
      initial: now,
      playOrPause: () async => did.add('play-pause'),
      next: () async => did.add('next'),
      quit: () => did.add('quit'),
      startedByWindows: startedByWindows,
    );

    setUp(() {
      settings = ShellSettings.inMemory();
      window = _FakeWindow();
      playing = ValueNotifier(false);
      current = StreamController<Track?>.broadcast();
      did = [];
    });

    tearDown(() async {
      tray.dispose();
      await current.close();
    });

    test('no icon while the close button quits; the icon comes and goes '
        'with the setting', () async {
      tray = makeTray();
      await pumpEventQueue();
      expect(window.iconOn, isFalse);

      settings.setCloseToTray(true);
      await pumpEventQueue();
      expect(window.iconOn, isTrue);
      expect(window.tooltip, 'Ownsemble');

      settings.setCloseToTray(false);
      await pumpEventQueue();
      expect(window.iconOn, isFalse);
    });

    test('the close button quits, or hides the window when the tray is '
        'chosen', () async {
      tray = makeTray();
      expect(tray.closeRequested(), isFalse, reason: 'the app quits');
      expect(window.hides, 0);

      settings.setCloseToTray(true);
      expect(tray.closeRequested(), isTrue, reason: 'the app stays');
      expect(window.hides, 1);
      expect(did, isEmpty, reason: 'the song keeps playing');
    });

    test('the tray menu plays, pauses, skips and quits', () async {
      settings.setCloseToTray(true);
      tray = makeTray();
      window.onCommand!(TrayCommand.playPause);
      window.onCommand!(TrayCommand.next);
      window.onCommand!(TrayCommand.quit);
      await pumpEventQueue();
      expect(did, ['play-pause', 'next', 'quit']);
      expect(window.iconOn, isFalse, reason: 'the icon goes before the app');
    });

    test('the icon names the song playing, Cyrillic included, and knows '
        'whether it plays', () async {
      settings.setCloseToTray(true);
      tray = makeTray(now: _track('Земфира', 'Искала'));
      await pumpEventQueue();
      expect(window.tooltip, 'Ownsemble\nЗемфира - Искала');
      expect(window.playing, isFalse);

      playing.value = true;
      await pumpEventQueue();
      expect(window.playing, isTrue);

      current.add(_track('Кино', 'Звезда по имени Солнце'));
      await pumpEventQueue();
      expect(window.tooltip, 'Ownsemble\nКино - Звезда по имени Солнце');

      current.add(null);
      await pumpEventQueue();
      expect(window.tooltip, 'Ownsemble');
    });

    test('nothing reaches the native side while the icon is off', () async {
      tray = makeTray(now: _track('A', 'B'));
      await pumpEventQueue();
      final calls = window.iconCalls;
      playing.value = true;
      current.add(_track('C', 'D'));
      await pumpEventQueue();
      expect(window.iconCalls, calls);
    });

    test('started by Windows with the tray chosen, the window hides; '
        'without it the window stays minimized as the launcher left it', () {
      settings.setCloseToTray(true);
      tray = makeTray(startedByWindows: true);
      expect(window.hides, 1);
      tray.dispose();

      settings.setCloseToTray(false);
      window = _FakeWindow();
      tray = makeTray(startedByWindows: true);
      expect(window.hides, 0);
      tray.dispose();

      settings.setCloseToTray(true);
      window = _FakeWindow();
      tray = makeTray();
      expect(window.hides, 0, reason: 'a start by hand shows the window');
    });
  });

  group('trayTooltip', () {
    test('a long song is cut to what Windows shows, at most 127 letters', () {
      final text = trayTooltip(_track('A' * 100, 'B' * 100));
      expect(text.length, lessThanOrEqualTo(127));
      expect(text, startsWith('Ownsemble\n${'A' * 20}'));
      expect(text, endsWith('...'));
    });
  });

  group('start with Windows', () {
    test('the entry starts this program minimized, the path in quotes', () {
      expect(
        autoStartCommand(r'C:\Program Files\Ownsemble\ownsemble.exe'),
        r'"C:\Program Files\Ownsemble\ownsemble.exe" --autostart',
      );
    });

    /// A registry in memory, answering as reg.exe does.
    late Map<String, String> values;
    late List<List<String>> runs;
    ({int code, String out}) reg(List<String> arguments) {
      runs.add(arguments);
      final key = '${arguments[1]}|${arguments[3]}';
      switch (arguments.first) {
        case 'query':
          final value = values[key];
          if (value == null) return (code: 1, out: '');
          final type = arguments[1] == runKeyPath ? 'REG_SZ' : 'REG_BINARY';
          return (
            code: 0,
            out:
                '\r\n${arguments[1]}\r\n    ${arguments[3]}    $type    '
                '$value\r\n\r\n',
          );
        case 'add':
          values[key] = arguments[7];
          return (code: 0, out: '');
        case 'delete':
          return (code: values.remove(key) == null ? 1 : 0, out: '');
      }
      return (code: 1, out: '');
    }

    const exe = r'C:\Apps\Ownsemble\ownsemble.exe';
    const runKey = '$runKeyPath|Ownsemble';
    const approvedKey = '$startupApprovedPath|Ownsemble';

    setUp(() {
      values = {};
      runs = [];
    });

    test('the Run key entry: on writes it, off removes it, and it is read '
        'back from the registry', () {
      expect(RunKeyAutoStart(exePath: exe, run: reg).on, isFalse);

      final start = RunKeyAutoStart(exePath: exe, run: reg);
      expect(start.setOn(true), isTrue);
      expect(runs.firstWhere((r) => r.first == 'add'), [
        'add',
        runKeyPath,
        '/v',
        'Ownsemble',
        '/t',
        'REG_SZ',
        '/d',
        r'"C:\Apps\Ownsemble\ownsemble.exe" --autostart',
        '/f',
      ]);
      expect(start.on, isTrue);
      expect(RunKeyAutoStart(exePath: exe, run: reg).on, isTrue);

      expect(start.setOn(false), isTrue);
      expect(
        runs.map((run) => run.join(' ')),
        contains('delete $runKeyPath /v Ownsemble /f'),
      );
      expect(start.on, isFalse);
      expect(values, isEmpty);
    });

    test('an entry for another copy of the program is off; switching on '
        'points it here', () {
      values[runKey] = r'"D:\Old\ownsemble.exe" --autostart';
      final start = RunKeyAutoStart(exePath: exe, run: reg);
      expect(start.on, isFalse);
      start.setOn(true);
      expect(values[runKey], autoStartCommand(exe));
      expect(start.on, isTrue);
    });

    test('disabled in Task Manager is off; switching on enables it', () {
      values[runKey] = autoStartCommand(exe);
      values[approvedKey] = '030000000000000000000000';
      expect(RunKeyAutoStart(exePath: exe, run: reg).on, isFalse);
      values[approvedKey] = '020000000000000000000000';
      expect(RunKeyAutoStart(exePath: exe, run: reg).on, isTrue);

      values[approvedKey] = '030000000000000000000000';
      final start = RunKeyAutoStart(exePath: exe, run: reg);
      start.setOn(true);
      expect(values.containsKey(approvedKey), isFalse);
      expect(start.on, isTrue);
    });

    test('the registry is asked once, not at every look', () {
      final start = RunKeyAutoStart(exePath: exe, run: reg);
      start.on;
      start.on;
      start.on;
      expect(runs.where((r) => r.first == 'query'), hasLength(1));
    });

    test('a failed write says so and the switch shows the registry', () {
      final start = RunKeyAutoStart(
        exePath: r'C:\a.exe',
        run: (arguments) => (code: arguments.first == 'query' ? 1 : 5, out: ''),
      );
      expect(start.setOn(true), isFalse);
      expect(start.on, isFalse);
    });
  });
}
