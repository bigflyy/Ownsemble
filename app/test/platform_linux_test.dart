import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_files.dart';
import 'package:ownsemble/karaoke/karaoke_script.dart' show KaraokeShape;
import 'package:ownsemble/platform/device_names.dart';
import 'package:ownsemble/platform/file_names.dart';
import 'package:ownsemble/platform/free_space.dart';
import 'package:ownsemble/platform/process_memory.dart';
import 'package:path/path.dart' as p;

/// Plan 23 C2: the platform helpers' Linux paths. The parsing tests run
/// everywhere; the ones that ask the real system run on Linux only (the CI
/// Ubuntu job runs them).
void main() {
  final onLinux = Platform.isLinux ? false : 'Linux only';

  group('free space (statvfs)', () {
    test('matches df\'s Avail for the same folder', () async {
      final folder = Directory.systemTemp.path;
      final ours = freeBytesAt(folder);
      final df = await Process.run('df', ['--output=avail', '-B1', folder]);
      final theirs = int.parse(
        (df.stdout as String).trim().split(RegExp(r'\s+')).last,
      );
      expect(ours, isNotNull);
      // Other programs write meanwhile: within 64 MB.
      expect((ours! - theirs).abs(), lessThan(64 << 20));
    }, skip: onLinux);

    test('null for a folder that does not exist', () {
      expect(freeBytesAt('/no/such/folder/here'), isNull);
    }, skip: onLinux);
  });

  group('process memory (/proc/self/status)', () {
    test('reads VmRSS, RssAnon and VmSwap', () {
      const status =
          'Name:\tdart\n'
          'VmRSS:\t  204800 kB\n'
          'RssAnon:\t  150000 kB\n'
          'RssFile:\t   54800 kB\n'
          'VmSwap:\t     100 kB\n';
      final memory = linuxMemoryOf(status)!;
      expect(memory.workingSet, 204800 * 1024);
      expect(memory.private, (150000 + 100) * 1024);
      expect(linuxMemoryOf('Name:\tdart\n'), isNull);
    });

    test('close to Dart\'s own count, and grows with what we hold', () {
      final before = processMemory()!;
      expect(
        (before.workingSet - ProcessInfo.currentRss).abs(),
        lessThan(32 << 20),
      );
      expect(before.private, lessThanOrEqualTo(before.workingSet + (1 << 30)));
      // 200 MB written, so the pages are really taken.
      final held = Uint8List(200 << 20)..fillRange(0, 200 << 20, 7);
      final after = processMemory()!;
      expect(after.private - before.private, greaterThan(150 << 20));
      expect(held.last, 7);
    }, skip: onLinux);
  });

  group('file names on Linux (255 bytes a name)', () {
    test('Cyrillic and emoji parts stay within the byte cap', () {
      final cyrillic = '\u0416' * 400;
      final cut = safeFileNamePart(cyrillic, maxBytes: 200);
      expect(utf8.encode(cut).length, 200);
      expect(cut, '\u0416' * 100);
      final emoji = safeFileNamePart('\u{1F3B5}' * 400, maxBytes: 201);
      expect(utf8.encode(emoji).length, 200);
      // Short names are untouched.
      expect(
        safeFileNamePart('\u0416\u0451\u043b\u043a\u0430', maxBytes: 200),
        '\u0416\u0451\u043b\u043a\u0430',
      );
    });

    test('the longest karaoke name is written on this disk', () {
      final name = karaokeFileName(
        artist: '\u0410' * 300,
        title: '\u0411' * 300,
        withVoice: false,
        shape: KaraokeShape.vertical,
      );
      expect(utf8.encode(name).length, lessThan(250));
      final folder = Directory.systemTemp.createTempSync('own-names');
      addTearDown(() => folder.deleteSync(recursive: true));
      File(p.join(folder.path, name)).writeAsStringSync('x');
      // Its free neighbour with " (2)" fits too.
      final next = freeTarget(folder, name)..writeAsStringSync('y');
      expect(next.path, endsWith(' (2).mp4'));
    }, skip: onLinux);
  });

  group('XDG user folders', () {
    const dirs =
        '# written by xdg-user-dirs-update\n'
        'XDG_DESKTOP_DIR="\$HOME/Desktop"\n'
        'XDG_MUSIC_DIR="\$HOME/My \\"Songs\\""\n'
        'XDG_VIDEOS_DIR="/mnt/media/Video"\n'
        'XDG_PICTURES_DIR="\$HOME/"\n'
        'XDG_TEMPLATES_DIR="relative/path"\n';

    test('\$HOME paths, absolute paths and escapes', () {
      expect(xdgUserDirOf(dirs, 'MUSIC', '/home/u'), '/home/u/My "Songs"');
      expect(xdgUserDirOf(dirs, 'VIDEOS', '/home/u'), '/mnt/media/Video');
      expect(xdgUserDirOf(dirs, 'DESKTOP', '/home/u'), '/home/u/Desktop');
    });

    test('HOME itself, relative or missing: none', () {
      expect(xdgUserDirOf(dirs, 'PICTURES', '/home/u'), isNull);
      expect(xdgUserDirOf(dirs, 'TEMPLATES', '/home/u'), isNull);
      expect(xdgUserDirOf(dirs, 'DOWNLOAD', '/home/u'), isNull);
    });

    test('read from XDG_CONFIG_HOME, HOME/Name without the file', () {
      final config = Directory.systemTemp.createTempSync('own-xdg');
      addTearDown(() => config.deleteSync(recursive: true));
      File(p.join(config.path, 'user-dirs.dirs')).writeAsStringSync(dirs);
      final env = {'HOME': '/home/u', 'XDG_CONFIG_HOME': config.path};
      expect(xdgUserFolder('VIDEOS', 'Videos', env: env), '/mnt/media/Video');
      expect(
        xdgUserFolder('DOWNLOAD', 'Downloads', env: env),
        '/home/u/Downloads',
      );
      expect(
        xdgUserFolder('MUSIC', 'Music', env: {'HOME': '/no/such/home'}),
        '/no/such/home/Music',
      );
    }, skip: Platform.isWindows ? 'POSIX paths' : false);
  });

  group('device names', () {
    test('the CPU from /proc/cpuinfo', () {
      expect(
        cpuNameOf(
          'processor\t: 0\nvendor_id\t: X\n'
          'model name\t: Some  CPU 8-Core   Processor\nflags\t: a b\n',
        ),
        'Some CPU 8-Core Processor',
      );
      expect(cpuNameOf('processor\t: 0\nBogoMIPS\t: 50\n'), isNull);
    });

    test('display adapters from lspci -mm', () {
      const lspci =
          '00:00.0 "Host bridge" "Vendor A" "Root Complex" -r00 "" ""\n'
          '01:00.0 "VGA compatible controller" "Vendor B" "Card [Big]" -ra1 '
          '-p00 "Maker" "Device 1"\n'
          '02:00.0 "3D controller" "Vendor C" "Compute Card" "" ""\n'
          '03:00.0 "Audio device" "Vendor B" "Sound" "" ""\n';
      expect(lspciDisplayNames(lspci), [
        'Vendor B Card [Big]',
        'Vendor C Compute Card',
      ]);
    });

    test('read on this PC', () async {
      final names = await readDeviceNames();
      expect(names.cpu, isNotNull);
    }, skip: onLinux);
  });
}
