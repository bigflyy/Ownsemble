import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/platform/desktop_auto_start.dart';
import 'package:path/path.dart' as p;

void main() {
  group('the autostart folder (plan 23 C1)', () {
    test('XDG_CONFIG_HOME when it is an absolute path', () {
      expect(
        autoStartFolder({'XDG_CONFIG_HOME': '/x/conf', 'HOME': '/home/u'}),
        '/x/conf/autostart',
      );
    });

    test('~/.config otherwise, also for a relative XDG_CONFIG_HOME', () {
      expect(autoStartFolder({'HOME': '/home/u'}), '/home/u/.config/autostart');
      expect(
        autoStartFolder({'XDG_CONFIG_HOME': 'conf', 'HOME': '/home/u'}),
        '/home/u/.config/autostart',
      );
    });
  });

  group('Exec quoting', () {
    test('a plain path is quoted', () {
      expect(
        desktopAutoStartExec('/home/u/.local/opt/ownsemble/ownsemble'),
        '"/home/u/.local/opt/ownsemble/ownsemble" --autostart',
      );
    });

    test('spaces, Cyrillic, quotes, dollars, backslashes and percents', () {
      // Inside the quotes: \" \` \$ \\ ; then each \ doubled; % doubled.
      expect(desktopExecArgument('/a b/Музыка'), '"/a b/Музыка"');
      expect(desktopExecArgument(r'/a"b'), r'"/a\\"b"');
      expect(desktopExecArgument(r'/a$b'), r'"/a\\$b"');
      expect(desktopExecArgument('/a`b'), r'"/a\\`b"');
      expect(desktopExecArgument(r'/a\b'), r'"/a\\\\b"');
      expect(desktopExecArgument('/a%b'), '"/a%%b"');
    });
  });

  group('the entry', () {
    late Directory folder;
    late DesktopFileAutoStart start;
    const exe = '/opt/own semble/ownsemble';

    setUp(() {
      folder = Directory.systemTemp.createTempSync('autostart_test');
      start = DesktopFileAutoStart(
        exePath: exe,
        folder: p.join(folder.path, 'autostart'),
      );
    });

    tearDown(() => folder.deleteSync(recursive: true));

    DesktopFileAutoStart fresh() => DesktopFileAutoStart(
      exePath: exe,
      folder: p.join(folder.path, 'autostart'),
    );

    test('off with no file; on writes it, off deletes it', () {
      expect(start.on, isFalse);
      expect(start.setOn(true), isTrue);
      expect(start.on, isTrue);
      expect(start.file.existsSync(), isTrue);
      final keys = desktopEntryKeys(start.file.readAsStringSync());
      expect(keys['Type'], 'Application');
      expect(keys['Exec'], '"/opt/own semble/ownsemble" --autostart');
      expect(keys['X-GNOME-Autostart-enabled'], 'true');
      expect(fresh().on, isTrue);
      expect(start.setOn(false), isTrue);
      expect(start.file.existsSync(), isFalse);
      expect(fresh().on, isFalse);
      expect(
        Directory(p.join(folder.path, 'autostart')).listSync(),
        isEmpty,
        reason: 'no temporary file left behind',
      );
    });

    test('an entry for another install is off; on makes it this one', () {
      start.file.parent.createSync(recursive: true);
      start.file.writeAsStringSync(desktopAutoStartEntry('/old/ownsemble'));
      expect(start.on, isFalse);
      expect(start.setOn(true), isTrue);
      expect(fresh().on, isTrue);
    });

    test('switched off by GNOME Startup Applications or Hidden is off', () {
      start.file.parent.createSync(recursive: true);
      start.file.writeAsStringSync(
        desktopAutoStartEntry(exe).replaceAll(
          'X-GNOME-Autostart-enabled=true',
          'X-GNOME-Autostart-enabled=false',
        ),
      );
      expect(fresh().on, isFalse);
      start.file.writeAsStringSync(
        '${desktopAutoStartEntry(exe)}Hidden=true\n',
      );
      expect(fresh().on, isFalse);
      expect(fresh().setOn(true), isTrue);
      expect(fresh().on, isTrue);
    });

    test('keys of another group do not count', () {
      start.file.parent.createSync(recursive: true);
      start.file.writeAsStringSync(
        '${desktopAutoStartEntry(exe)}\n[Desktop Action x]\nHidden=true\n',
      );
      expect(fresh().on, isTrue);
    });

    test('a folder that cannot be written says so', () {
      final blocked = File(p.join(folder.path, 'blocked'))
        ..writeAsStringSync('a file where the folder should be');
      final refused = DesktopFileAutoStart(exePath: exe, folder: blocked.path);
      expect(refused.setOn(true), isFalse);
      expect(refused.on, isFalse);
    });
  });
}
