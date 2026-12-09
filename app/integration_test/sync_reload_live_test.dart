// Plan 15 E1g, the review's deferred point: after a sync round brings
// changes in, onLibraryChanged reloads the whole library on the UI thread.
// This times it on a copy of the speed gate's 10,000-song library, in the
// real app (Release-like Windows window, songs list shown), and counts the
// frames it delays.
//
//   flutter test integration_test/sync_reload_live_test.dart -d windows
//     --dart-define=OWNSEMBLE_DATA=<copy of the gate library>
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/devices/sync_engine.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');

void say(String line) {
  // ignore: avoid_print
  print('reload: $line');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('onLibraryChanged on 10,000 songs', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    await app.main(['--data-dir', dataDir, '--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final devices = screen.devices!;
    expect(library.all.length, greaterThanOrEqualTo(10000));
    // Settle: the start work (covers, the first VK check) quiets down.
    for (var i = 0; i < 50; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
    // E1h: every kind with the songs list shown (the worst round), then a
    // round of plays alone (the usual one: the other device plays) with the
    // songs list and with History shown.
    // A round of plays names the rows whose plays changed: three songs
    // here. A big round (null) reads every play number.
    final three = {for (final t in library.all.take(3)) t.id};
    final ReceivedChanges allKinds = (
      kinds: ChangeKind.values.toSet(),
      playRows: null,
    );
    final ReceivedChanges plays = (kinds: {ChangeKind.play}, playRows: three);
    final cases = [
      ('all kinds, every play', LibraryView.songs, allKinds),
      ('plays of 3 songs', LibraryView.songs, plays),
      ('plays of 3 songs', const LibraryView(ViewKind.history), plays),
    ];
    for (final (label, view, changes) in cases) {
      library.showView(view);
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
      final times = <int>[];
      final frames = <FrameTiming>[];
      void collect(List<FrameTiming> list) => frames.addAll(list);
      SchedulerBinding.instance.addTimingsCallback(collect);
      for (var round = 0; round < 7; round++) {
        final clock = Stopwatch()..start();
        devices.onLibraryChanged(changes);
        times.add(clock.elapsedMilliseconds);
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
        }
      }
      SchedulerBinding.instance.removeTimingsCallback(collect);
      final sorted = [...times]..sort();
      say(
        '$label, ${view.kind.name}, ${library.all.length} songs, '
        '${library.visible.length} shown: onLibraryChanged '
        '${times.join(', ')} ms (median ${sorted[sorted.length ~/ 2]}, '
        'max ${sorted.last})',
      );
      final slow = frames
          .where((f) => f.totalSpan > const Duration(milliseconds: 17))
          .map((f) => f.totalSpan.inMilliseconds)
          .toList();
      say('frames ${frames.length}, over 17 ms: ${slow.length} $slow');
    }
    for (final line in File(p.join(dataDir, 'perf.log')).readAsLinesSync()) {
      if (line.contains('sync reload')) say('perf: $line');
    }
  });
}
