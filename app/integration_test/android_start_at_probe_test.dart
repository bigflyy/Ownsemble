// Probe for a bug found by the real sync check (plan 15 E1g, run 103c): on
// the emulator, Continue (a streamed song started at a position) gave no
// sound in 20 s, while on Windows it starts in under 1 s. Plays a few
// streamed library songs at 45 s, and one from the start then a seek, with
// mpv's log on, in the data folder the sync check left (files/e1g-phone).
// Prints row ids, timings and errors only.
//
// Run with --no-uninstall.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

void say(String line) {
  // ignore: avoid_print
  print('probe: $line');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a streamed song started at 45 s makes sound', (tester) async {
    final files = p.dirname(await defaultDataDir());
    final dataDir = p.join(files, 'e1g-phone');
    expect(Directory(dataDir).existsSync(), isTrue);
    final log = File(p.join(dataDir, 'mpv.log'));
    if (log.existsSync()) log.deleteSync();
    await app.main(['--data-dir', dataDir, '--muted', '--mpv-log']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final player = screen.player;
    final playback = screen.playback;
    final library = screen.library;
    Future<void> idle(Duration time) async {
      final clock = Stopwatch()..start();
      while (clock.elapsed < time) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      }
    }

    while (!player.isReady) {
      await idle(const Duration(milliseconds: 200));
    }
    await idle(const Duration(seconds: 5));
    final songs =
        library.all
            .where(
              (t) =>
                  t.source == TrackSource.vk &&
                  !t.isGone &&
                  t.durationSec > 90 &&
                  !File(p.join(dataDir, 'cache', '${t.id}.mp3')).existsSync(),
            )
            .toList()
          ..shuffle();
    say('${songs.length} streamed candidates');
    Future<void> report(String what, Track track, Future<dynamic> play) async {
      final clock = Stopwatch()..start();
      final timing = await play;
      final before = player.position;
      await idle(const Duration(milliseconds: 1500));
      say(
        '$what row ${track.id}: ok ${timing?.ok}, sound ${timing?.toSoundMs} '
        'ms, error ${timing?.error}, cached ${timing?.cached}, position '
        '${player.position.inMilliseconds} ms, moves '
        '${(player.position - before).inMilliseconds} ms, total '
        '${clock.elapsedMilliseconds} ms',
      );
    }

    for (final track in songs.take(3)) {
      await report(
        'start at 45 s',
        track,
        playback.continueAt([track], 0, const Duration(seconds: 45)),
      );
    }
    final last = songs[3];
    await report('from 0', last, playback.playFrom([last], 0));
    final seekClock = Stopwatch()..start();
    await player.seek(const Duration(seconds: 45));
    await idle(const Duration(seconds: 3));
    say(
      'seek to 45 s: position ${player.position.inMilliseconds} ms after '
      '${seekClock.elapsedMilliseconds} ms',
    );
    await player.setPaused(true);
    await idle(const Duration(seconds: 1));
  });
}
