// Real check of plan 13 D4 on the release build, for what only separate
// processes show: the start by Windows (--autostart), a second start of the
// app on the same data folder, and the tray's Quit. Off-screen: run with
// OWNSEMBLE_BACKGROUND_WINDOW=1, which the app's processes inherit. The
// windows get their messages posted to them alone; nothing takes the user's
// mouse or keyboard.
//
//   dart run tool/tray_check.dart --data-dir <a copy's folder> \
//       [--exe build/windows/x64/runner/Release/ownsemble.exe] \
//       [--settings-kept]
//
// --settings-kept (plan 13 E1, between the two runs of
// integration_test/settings_restart_live_test.dart): only starts the
// release build once on the folder; with the tray chosen there, its close
// button must hide the window and keep the app running (the release build
// read that setting); then quits it and checks that it changed none of the
// stored settings and left the start-up entry as it was. Changes nothing
// itself.
//
// The data folder is the test library's copy; this check sets its close
// button choice. Prints one line per step and "tray check ok" at the end;
// exit code 1 on the first failed step.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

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
final _isVisible = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
      'IsWindowVisible',
    );
final _isIconic = _user32
    .lookupFunction<Int32 Function(IntPtr), int Function(int)>('IsIconic');
final _postMessage = _user32
    .lookupFunction<
      Int32 Function(IntPtr, Uint32, IntPtr, IntPtr),
      int Function(int, int, int, int)
    >('PostMessageW');
final _foreground = _user32.lookupFunction<IntPtr Function(), int Function()>(
  'GetForegroundWindow',
);

const _wmClose = 0x0010;
const _wmCommand = 0x0111;
const _menuQuit = 4104; // windows/runner/app_tray.cpp

/// The runner window of process [pid], visible or not, or 0.
int windowOf(int pid) {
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

void step(bool ok, String what) {
  print('${ok ? 'ok  ' : 'FAIL'} $what');
  if (!ok) exit(1);
}

Future<bool> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final clock = Stopwatch()..start();
  while (!condition()) {
    if (clock.elapsed > timeout) return false;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  return true;
}

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  if (Platform.environment['OWNSEMBLE_BACKGROUND_WINDOW'] == null) {
    print('set OWNSEMBLE_BACKGROUND_WINDOW=1: the app must stay off-screen');
    exit(2);
  }
  final dataDir = p.absolute(valueOf('--data-dir')!);
  final exe = p.absolute(
    valueOf('--exe') ?? 'build/windows/x64/runner/Release/ownsemble.exe',
  );
  // The release build's own SQLite, so this tool opens the same library.
  DynamicLibrary.open(p.join(p.dirname(exe), 'sqlite3.dll'));
  void setClose(String value) {
    final db = sqlite3.open(p.join(dataDir, 'library.db'));
    db.execute('INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)', [
      'ui.close_button',
      value,
    ]);
    db.close();
  }

  final base = ['--data-dir', dataDir, '--muted'];

  if (args.contains('--settings-kept')) {
    await settingsKept(exe, base, dataDir);
    return;
  }

  // ---- Started by Windows with the tray chosen: hidden in the tray ----
  setClose('tray');
  final first = await Process.start(exe, [...base, '--autostart']);
  var window = 0;
  step(
    await waitFor(() => (window = windowOf(first.pid)) != 0),
    'the app started by Windows has its window',
  );
  // The first frame shows the window minimized and the app hides it into
  // the tray at once; wait well past the first frame (under 1 s) to see it.
  var everShown = false;
  final settle = Stopwatch()..start();
  while (settle.elapsed < const Duration(seconds: 6)) {
    if (_isVisible(window) != 0) everShown = true;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  step(
    _isVisible(window) == 0,
    'started by Windows with the tray chosen, the window is hidden '
    '(seen for a moment on the taskbar: $everShown)',
  );

  // ---- A second start opens the running app and ends itself ----
  final clock = Stopwatch()..start();
  final second = await Process.start(exe, base);
  final secondExit = await second.exitCode.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      second.kill();
      return -1;
    },
  );
  step(
    secondExit == 0,
    'a second start ended itself in ${clock.elapsedMilliseconds} ms',
  );
  step(
    await waitFor(() => _isVisible(window) != 0),
    'and the running app showed its window',
  );
  step(_foreground() != window, 'not in front: this is an agent check');

  // ---- The close button hides it again; the tray's Quit ends it ----
  _postMessage(window, _wmClose, 0, 0);
  step(await waitFor(() => _isVisible(window) == 0), 'close hides the window');
  final alive = await first.exitCode
      .then((_) => false)
      .timeout(const Duration(seconds: 2), onTimeout: () => true);
  step(alive, 'and the app goes on');
  _postMessage(window, _wmCommand, _menuQuit, 0);
  final quitExit = await first.exitCode.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      first.kill();
      return -1;
    },
  );
  step(quitExit != -1, 'the tray menu\'s Quit ends the app');

  // ---- Started by Windows with Quits the app: minimized, close quits ----
  setClose('quit');
  final third = await Process.start(exe, [...base, '--autostart']);
  step(
    await waitFor(() => (window = windowOf(third.pid)) != 0),
    'started by Windows again',
  );
  step(
    await waitFor(() => _isVisible(window) != 0 && _isIconic(window) != 0),
    'without the tray the window starts minimized on the taskbar',
  );
  _postMessage(window, _wmClose, 0, 0);
  final closeExit = await third.exitCode.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      third.kill();
      return -1;
    },
  );
  step(closeExit != -1, 'and the close button quits it');
  print('tray check ok');
}

/// The stored user settings (the rows Settings changes; window place aside:
/// every start may move it, and one-time markers such as
/// stored_check_done are not settings).
Map<String, String> storedSettings(String dataDir) {
  final db = sqlite3.open(
    p.join(dataDir, 'library.db'),
    mode: OpenMode.readOnly,
  );
  try {
    return {
      for (final row in db.select(
        "SELECT key, value FROM settings WHERE (key LIKE 'ui.%' "
        "OR key LIKE 'stt.%' OR key LIKE 'hear.%' OR key LIKE 'lyrics.%' "
        "OR key LIKE 'files.%' OR key LIKE 'backup.%' "
        "OR key = 'cache_limit_bytes') AND key NOT LIKE 'ui.window%' "
        'ORDER BY key',
      ))
        row['key'] as String: row['value'] as String,
    };
  } finally {
    db.close();
  }
}

/// The start-up entry's text, or null when there is none.
Future<String?> runEntry() async {
  final result = await Process.run('reg', [
    'query',
    r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run',
    '/v',
    'Ownsemble',
  ]);
  return result.exitCode == 0 ? (result.stdout as String).trim() : null;
}

Future<void> settingsKept(String exe, List<String> base, String dataDir) async {
  final before = storedSettings(dataDir);
  final entryBefore = await runEntry();
  final tray = before['ui.close_button'] == 'tray';
  final app = await Process.start(exe, base);
  var window = 0;
  step(
    await waitFor(() => (window = windowOf(app.pid)) != 0),
    'the release build started on the changed settings',
  );
  step(
    await waitFor(() => _isVisible(window) != 0),
    'its window shows (off-screen)',
  );
  // Past the first frames, the library and the restored page.
  await Future<void>.delayed(const Duration(seconds: 5));
  step(_foreground() != window, 'not in front: this is an agent check');
  if (tray) {
    _postMessage(window, _wmClose, 0, 0);
    step(
      await waitFor(() => _isVisible(window) == 0),
      'the tray is chosen: close hides the window',
    );
    final alive = await app.exitCode
        .then((_) => false)
        .timeout(const Duration(seconds: 2), onTimeout: () => true);
    step(alive, 'and the app goes on');
  }
  _postMessage(window, tray ? _wmCommand : _wmClose, tray ? _menuQuit : 0, 0);
  final exitCode = await app.exitCode.timeout(
    const Duration(seconds: 15),
    onTimeout: () {
      app.kill();
      return -1;
    },
  );
  step(exitCode != -1, 'it quit by ${tray ? "the tray's Quit" : 'close'}');
  final after = storedSettings(dataDir);
  final changed = [
    for (final key in {...before.keys, ...after.keys})
      if (before[key] != after[key]) key,
  ];
  step(
    changed.isEmpty,
    'the release build kept all ${before.length} stored settings'
    '${changed.isEmpty ? '' : '; changed: ${changed.join(', ')}'}',
  );
  step(
    await runEntry() == entryBefore,
    'and left the start-up entry as it was '
    '(${entryBefore == null ? 'none' : 'one'})',
  );
  print('settings kept ok');
}
