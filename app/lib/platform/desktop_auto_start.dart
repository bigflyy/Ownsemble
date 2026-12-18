import 'dart:io';

import 'package:path/path.dart' as p;

import 'auto_start.dart';

/// The autostart entry's file name: the app's ID, as its launcher's.
const autoStartFileName = 'dev.ownsemble.ownsemble.desktop';

/// The folder of the programs a Linux desktop starts at login (XDG Autostart):
/// `$XDG_CONFIG_HOME/autostart`, by default `~/.config/autostart`. GNOME's
/// Startup Applications and Tweaks list what is there.
/// Always a POSIX path, also when the tests run on Windows.
String autoStartFolder(Map<String, String> environment) {
  final config = environment['XDG_CONFIG_HOME'];
  if (config != null && p.posix.isAbsolute(config)) {
    return p.posix.join(config, 'autostart');
  }
  return p.posix.join(environment['HOME'] ?? '/', '.config', 'autostart');
}

/// [path] as one argument of a desktop entry's Exec key: in double quotes,
/// with ", `, $ and \ escaped inside them, then every \ doubled again because
/// Exec is a string value, and % doubled because a single one starts a field
/// code (Desktop Entry Specification, "The Exec key").
String desktopExecArgument(String path) {
  final quoted = path.replaceAllMapped(
    RegExp(r'["`$\\]'),
    (match) => '\\${match[0]}',
  );
  return '"$quoted"'.replaceAll(r'\', r'\\').replaceAll('%', '%%');
}

/// What the entry runs: this program, minimized or into the tray
/// (--autostart; see my_application.cc and AppTray).
String desktopAutoStartExec(String exePath) =>
    '${desktopExecArgument(exePath)} --autostart';

/// The whole entry for [exePath].
String desktopAutoStartEntry(String exePath) =>
    '[Desktop Entry]\n'
    'Type=Application\n'
    'Name=Ownsemble\n'
    'Comment=Starts Ownsemble at login\n'
    'Exec=${desktopAutoStartExec(exePath)}\n'
    'Icon=dev.ownsemble.ownsemble\n'
    'Terminal=false\n'
    'X-GNOME-Autostart-enabled=true\n';

/// The keys of the entry's [Desktop Entry] group.
Map<String, String> desktopEntryKeys(String text) {
  final keys = <String, String>{};
  var inGroup = false;
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[')) {
      inGroup = line == '[Desktop Entry]';
      continue;
    }
    if (!inGroup) continue;
    final equals = line.indexOf('=');
    if (equals <= 0) continue;
    keys.putIfAbsent(
      line.substring(0, equals).trim(),
      () => line.substring(equals + 1).trim(),
    );
  }
  return keys;
}

/// [AutoStart] through an XDG Autostart entry: a file the user owns, no
/// admin rights, and GNOME's Startup Applications can turn it off.
class DesktopFileAutoStart implements AutoStart {
  DesktopFileAutoStart({required this.exePath, required String folder})
    : file = File(p.join(folder, autoStartFileName));

  /// For this user, from the environment.
  factory DesktopFileAutoStart.forUser({required String exePath}) =>
      DesktopFileAutoStart(
        exePath: exePath,
        folder: autoStartFolder(Platform.environment),
      );

  /// The program the entry starts: this one, wherever it is installed.
  final String exePath;

  /// The entry's file.
  final File file;

  bool? _on;

  /// On only when the entry starts this very program (not an old install
  /// elsewhere) and has not been switched off (Hidden, or GNOME's
  /// X-GNOME-Autostart-enabled=false).
  bool _read() {
    final String text;
    try {
      text = file.readAsStringSync();
    } on FileSystemException {
      return false;
    }
    final keys = desktopEntryKeys(text);
    if (keys['Exec'] != desktopAutoStartExec(exePath)) return false;
    if (keys['Hidden']?.toLowerCase() == 'true') return false;
    if (keys['X-GNOME-Autostart-enabled']?.toLowerCase() == 'false') {
      return false;
    }
    return true;
  }

  @override
  bool get on => _on ??= _read();

  @override
  bool setOn(bool on) {
    var done = true;
    try {
      if (on) {
        file.parent.createSync(recursive: true);
        // Written whole each time: an entry switched off elsewhere, or one
        // for an old install, becomes this program's, switched on.
        final temporary = File('${file.path}.tmp')
          ..writeAsStringSync(desktopAutoStartEntry(exePath), flush: true);
        temporary.renameSync(file.path);
      } else if (file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException {
      done = false;
    }
    _on = _read();
    return done && _on == on;
  }
}
