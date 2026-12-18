import 'dart:io';

/// Whether the app starts when the user signs in (plan 13 D4): the Run key
/// on Windows (here), an autostart file on Linux (desktop_auto_start.dart).
abstract interface class AutoStart {
  /// Whether the system starts this program at sign-in now.
  bool get on;

  /// Writes or removes the entry; false when the system refused.
  bool setOn(bool on);
}

/// The registry key of the programs Windows starts at sign-in for this user.
/// Task Manager's Startup tab lists it, so the user can also turn it off
/// there.
const runKeyPath = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

/// Where Task Manager keeps an entry it has disabled ("Disabled" in its
/// Startup tab): the Run value stays, a binary value here says no.
const startupApprovedPath =
    r'HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run';

/// The entry's name under [runKeyPath].
const autoStartName = 'Ownsemble';

/// What Windows runs at sign-in: this program, minimized ("--autostart"
/// tells the window and the app; see main.cpp and AppTray).
String autoStartCommand(String exePath) => '"$exePath" --autostart';

/// Runs reg.exe with [arguments]: its exit code and what it printed.
typedef RegRunner = ({int code, String out}) Function(List<String> arguments);

/// The data of value [name] in reg.exe's query output, or null.
String? regValue(String output, String name) {
  for (final line in output.split('\n')) {
    final match = RegExp(
      '^\\s*${RegExp.escape(name)}\\s+REG_\\w+\\s+(.*)\$',
      caseSensitive: false,
    ).firstMatch(line.trimRight());
    if (match != null) return match.group(1)!.trim();
  }
  return null;
}

/// [AutoStart] through the user's Run key, written with reg.exe: no admin
/// rights needed, and nothing to install.
class RunKeyAutoStart implements AutoStart {
  RunKeyAutoStart({required this.exePath, RegRunner? run})
    : _run = run ?? _runReg;

  /// The program the entry starts: this one, wherever it is installed.
  final String exePath;
  final RegRunner _run;

  /// The answer as last read or written: reg.exe takes tens of
  /// milliseconds, so Settings does not ask it on every opening.
  bool? _on;

  static ({int code, String out}) _runReg(List<String> arguments) {
    try {
      final result = Process.runSync('reg', arguments);
      return (code: result.exitCode, out: '${result.stdout}');
    } on ProcessException {
      return (code: -1, out: '');
    }
  }

  /// On only when the entry starts this very program (not an old install
  /// elsewhere) and Task Manager has not disabled it.
  bool _read() {
    final run = _run(['query', runKeyPath, '/v', autoStartName]);
    if (run.code != 0) return false;
    final command = regValue(run.out, autoStartName);
    if (command == null ||
        command.toLowerCase() != autoStartCommand(exePath).toLowerCase()) {
      return false;
    }
    final approved = _run(['query', startupApprovedPath, '/v', autoStartName]);
    if (approved.code != 0) return true;
    final data = regValue(approved.out, autoStartName) ?? '';
    // The first byte: even (02, 06) is enabled, odd (03, 07) disabled.
    final first = int.tryParse(
      data.length >= 2 ? data.substring(0, 2) : '',
      radix: 16,
    );
    return first == null || first.isEven;
  }

  @override
  bool get on => _on ??= _read();

  @override
  bool setOn(bool on) {
    final code = on
        ? _run([
            'add',
            runKeyPath,
            '/v',
            autoStartName,
            '/t',
            'REG_SZ',
            '/d',
            autoStartCommand(exePath),
            '/f',
          ]).code
        : _run(['delete', runKeyPath, '/v', autoStartName, '/f']).code;
    // Task Manager's "Disabled" goes too: switched on here means on. A
    // missing value is fine, so its answer does not count.
    _run(['delete', startupApprovedPath, '/v', autoStartName, '/f']);
    _on = _read();
    return code == 0;
  }
}
