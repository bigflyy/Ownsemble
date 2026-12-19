// Plan 23 C4f: the system's ffmpeg found on PATH (Linux).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/system_ffmpeg.dart';
import 'package:path/path.dart' as p;

void main() {
  test('finds the first executable on PATH, skips plain files', () {
    final temp = Directory.systemTemp.createTempSync('ffmpeg-path');
    addTearDown(() => temp.deleteSync(recursive: true));
    final plain = Directory(p.join(temp.path, 'plain'))..createSync();
    final tools = Directory(p.join(temp.path, 'tools'))..createSync();
    File(p.join(plain.path, 'ffmpeg')).writeAsStringSync('not a program');
    final program = File(p.join(tools.path, 'ffmpeg'))
      ..writeAsStringSync('#!/bin/sh\n');
    Process.runSync('chmod', ['755', program.path]);
    final path = '${plain.path}::${tools.path}';
    expect(findOnPath('ffmpeg', environment: {'PATH': path}), program.path);
    expect(findOnPath('ffprobe2', environment: {'PATH': path}), isNull);
    expect(findOnPath('ffmpeg', environment: {}), isNull);
  }, skip: Platform.isWindows ? 'POSIX execute bits' : false);
}
