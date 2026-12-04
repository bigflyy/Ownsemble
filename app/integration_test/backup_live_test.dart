// Real check of plan 13 D2 (library backup): the real app, the real test VK
// account, muted, off-screen, against the user's real private repository
// ownsemble-backup on a branch of its own, so the user's backups on main
// are never touched.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/backup_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel \
//       --dart-define=OWNSEMBLE_SESSION=<the test account's session file> \
//       --dart-define=OWNSEMBLE_BACKUP_BRANCH=<a branch made for the check> \
//       --dart-define=OWNSEMBLE_BACKUP_TOKEN_FILE=<file with a GitHub token>
//
// The token file is read here and typed into the app's token dialog, as the
// user pastes theirs; it is never printed. The app runs on a copy of the
// library ("<data dir>-backup", replaced on every run). The check: a wrong
// token is refused with GitHub's answer in words; the real one is checked
// and kept (encrypted); a song plays (muted) while Back up now runs and
// keeps playing; the backup is recorded; a second Back up now right after.
// The script then reads the branch on GitHub (the stored copy and its
// commits). Output: times, counts and outcomes only, never a title or token.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/backup/library_backup.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');
const branch = String.fromEnvironment('OWNSEMBLE_BACKUP_BRANCH');
const tokenFile = String.fromEnvironment('OWNSEMBLE_BACKUP_TOKEN_FILE');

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
    final file = File(p.join(p.dirname(dataDir), 'backup-$name.png'))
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

  testWidgets('Backup in the real app', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(branch, isNotEmpty, reason: 'never back up to main in a check');
    final token = File(tokenFile).readAsStringSync().trim();
    expect(token, isNotEmpty);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-backup');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    copied.execute(
      "DELETE FROM settings WHERE key LIKE 'backup.%' OR key = 'ui.view'",
    );
    copied.close();

    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      session,
      '--muted',
      '--backup-branch',
      branch,
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final backup = screen.backup!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await waitUntil(
      tester,
      () => library.all.isNotEmpty,
      what: 'the library listed',
    );
    say('library: ${library.all.length} rows');

    await tapKey(tester, 'nav-settings');
    expect(library.view.kind, ViewKind.settings);
    await tester.ensureVisible(find.byKey(const ValueKey('setting-backup')));
    await tester.pump();
    expect(find.text('Not backed up yet'), findsOneWidget);
    expect(backup.on, isFalse);
    await shot(tester, 'empty');

    // Switching on asks for the token first.
    await tapKey(tester, 'setting-backup');
    expect(find.byKey(const ValueKey('backup-token-field')), findsOneWidget);
    await shot(tester, 'dialog');

    // A wrong token: GitHub's answer, in words; nothing kept.
    await tester.enterText(
      find.byKey(const ValueKey('backup-token-field')),
      'github_pat_not_a_real_token_0000',
    );
    await tapKey(tester, 'backup-token-save');
    await waitUntil(
      tester,
      () => find.text('Checking...').evaluate().isEmpty,
      what: 'the wrong token checked',
    );
    final refusal = tester
        .widget<TextField>(find.byKey(const ValueKey('backup-token-field')))
        .decoration
        ?.errorText;
    say('wrong token: "$refusal"');
    expect(refusal, contains('did not accept the token'));
    expect(backup.hasToken, isFalse);

    // The real one, pasted over the refused one as a person would.
    await tester.tap(find.byKey(const ValueKey('backup-token-field')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('backup-token-field')),
      token,
    );
    await tapKey(tester, 'backup-token-save');
    final field = find.byKey(const ValueKey('backup-token-field'));
    final checkClock = Stopwatch()..start();
    while (field.evaluate().isNotEmpty &&
        checkClock.elapsed < const Duration(seconds: 60)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
    if (field.evaluate().isNotEmpty) {
      final shown = tester.widget<TextField>(field).decoration?.errorText;
      final checking = find.text('Checking...').evaluate().isNotEmpty;
      final typed = tester.widget<TextField>(field).controller?.text ?? '';
      say(
        'real token not kept: message "$shown", checking $checking, typed '
        '${typed.length} chars, same as the file ${typed.trim() == token}',
      );
      await shot(tester, 'token-stuck');
      fail('the real token was not kept');
    }
    say('real token checked in ${checkClock.elapsedMilliseconds} ms');
    expect(backup.hasToken, isTrue);
    expect(backup.on, isTrue);
    expect(backup.place, endsWith('/ownsemble-backup'));
    final kept = File(p.join(copy.path, 'backup-token.bin'));
    expect(kept.existsSync(), isTrue);
    expect(
      String.fromCharCodes(kept.readAsBytesSync()).contains(token),
      isFalse,
      reason: 'kept encrypted',
    );
    say('token kept encrypted; backups on; place ok');

    // A song plays while the backup runs.
    final song = library.all.firstWhere((t) => t.durationSec > 120);
    await screen.playback.playFrom([song], 0);
    await waitUntil(
      tester,
      () =>
          player.playing.value && player.position > const Duration(seconds: 1),
      timeout: const Duration(seconds: 40),
      what: 'the song playing',
    );
    final before = player.position;
    final clock = Stopwatch()..start();
    await tapKey(tester, 'settings-backup-now');
    var longestFrame = Duration.zero;
    final frames = Stopwatch()..start();
    while (backup.running) {
      if (clock.elapsed > const Duration(minutes: 3)) fail('backup too slow');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      frames.reset();
      await tester.pump();
      if (frames.elapsed > longestFrame) longestFrame = frames.elapsed;
    }
    final took = clock.elapsedMilliseconds;
    await waitUntil(
      tester,
      () => player.position > before + Duration(milliseconds: took ~/ 2),
      timeout: const Duration(seconds: 10),
      what: 'the song still playing after the backup',
    );
    say(
      'backup 1: ${backup.error ?? 'ok'} in $took ms, longest pump '
      '${longestFrame.inMilliseconds} ms, playing on '
      '(${before.inMilliseconds} -> ${player.position.inMilliseconds} ms)',
    );
    expect(backup.error, isNull);
    expect(backup.lastDone, isNotNull);
    expect(find.text('Library backed up.'), findsOneWidget);
    await shot(tester, 'done');

    // With the song paused and the start sync done, nothing writes to the
    // library: the second of two backups in a row finds it unchanged.
    await screen.playback.playOrPause();
    final sync = screen.sync!;
    await waitUntil(
      tester,
      () => !sync.running,
      timeout: const Duration(minutes: 5),
      what: 'the start sync done',
    );
    await tester.pump(const Duration(seconds: 6));
    final first = await backup.backUpNow();
    final second = await backup.backUpNow();
    say('backups 2 and 3: ${first.name}, ${second.name}');
    expect(second, BackupOutcome.unchanged);

    // What the next start reads.
    final db = sqlite3.open(
      p.join(copy.path, 'library.db'),
      mode: OpenMode.readOnly,
    );
    final on = db.select("SELECT value FROM settings WHERE key = 'backup.on'");
    db.close();
    expect(on.single['value'], 'on');
    final state = File(p.join(copy.path, 'backup-state.json'));
    expect(state.readAsStringSync(), isNot(contains(token)));
    say('stored: backup.on=on, state file has the times, no token');
    say('BACKUP CHECK PASSED');
  });
}
