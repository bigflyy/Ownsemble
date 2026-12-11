// Speed check of plan 14 D2 on Android: the Windows speed gate's in-app
// bench (lib/bench/speed_bench.dart) in the real app on a phone or the
// emulator, on a copy of the gate's data folder (10,000 generated songs and
// the test account's library, 3 songs stored), muted. The emulator proves
// "works" only (AGENTS.md); real speed needs a USB phone.
//
// The host puts the folder at <filesDir>/gate-92 with the kept session's
// sealed file copied into its sessions folder (.local/v2-tools/checks-92.sh
// gate), then runs this as a profile build with flutter drive, since speed
// in a debug build says nothing:
//   flutter drive --profile --driver test_driver/integration_test.dart
//       --target integration_test/android_speed_test.dart -d emulator-5660
//
// --dart-define=OWNSEMBLE_BENCH_LAYOUT=classic|material stores that phone
// layout in the gate copy before the start (plan 17 C2: the same bench in
// both layouts, back to back); unset keeps what the copy has.
//
// Prints numbers only (times, counts, the bench's fixed queries): no titles,
// links or cookies.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:path/path.dart' as p;

/// The bench parts that measure the targets of AGENTS.md.
const parts = ['search', 'scroll', 'scrollCovers', 'playCached', 'playStream'];

/// The phone layout to bench in; empty keeps the stored one.
const benchLayout = String.fromEnvironment('OWNSEMBLE_BENCH_LAYOUT');

void say(String line) {
  // ignore: avoid_print
  print('d2: $line');
}

/// Prints [value] as JSON in pieces short enough for the device log.
void sayJson(String name, Object? value) {
  final text = jsonEncode(value);
  const piece = 700;
  for (var at = 0; at < text.length; at += piece) {
    final end = at + piece < text.length ? at + piece : text.length;
    say('$name ${at ~/ piece}: ${text.substring(at, end)}');
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Every frame the app asks for is drawn, as in the real app: the bench
  // waits for frames and reads their timings.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('the speed bench on the gate data folder', (tester) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    say(
      'build ${kProfileMode
          ? 'profile'
          : kReleaseMode
          ? 'release'
          : 'debug'}',
    );
    final home = p.dirname(await defaultDataDir());
    final dataDir = p.join(home, 'gate-92');
    expect(
      File(p.join(dataDir, 'library.db')).existsSync(),
      isTrue,
      reason: 'no gate folder: run checks-92.sh gate first',
    );
    final metrics = p.join(home, 'gate-92-metrics.json');
    final benchFile = p.join(home, 'gate-92-bench.json');
    for (final path in [metrics, benchFile]) {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
    if (benchLayout.isNotEmpty) {
      final store = LibraryStore.open(p.join(dataDir, 'library.db'));
      store.writeSetting('ui.phone_layout', benchLayout);
      store.close();
    }
    Map<String, Object?>? result;
    app.benchResultHook = (r) => result = r;

    app.main([
      '--muted',
      '--data-dir',
      dataDir,
      '--metrics',
      metrics,
      '--bench',
      benchFile,
      '--bench-parts',
      parts.join(','),
    ]);
    // The bench reads the Songs list: Classic's Library tab, or the new
    // layout's Songs tab (plan 17 B4).
    final clock = Stopwatch()..start();
    final classicTab = find.byKey(const ValueKey('tab-library'));
    final songsTab = find.byKey(const ValueKey('chip-songs'));
    while (classicTab.evaluate().isEmpty && songsTab.evaluate().isEmpty) {
      if (clock.elapsed > const Duration(seconds: 60)) {
        fail('no Library or Songs tab after 60 s');
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(classicTab.evaluate().isNotEmpty ? classicTab : songsTab);
    await tester.pump();
    say(
      'Library tab tapped ${clock.elapsedMilliseconds} ms after main(), '
      'layout ${classicTab.evaluate().isNotEmpty ? 'classic' : 'new'}',
    );

    while (result == null) {
      if (clock.elapsed > const Duration(minutes: 12)) {
        fail('no bench result after 12 min');
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    final start = jsonDecode(File(metrics).readAsStringSync()) as Map;
    final firstFrameMs =
        (start['firstFrameEpochMs'] as int) -
        (start['mainStartedEpochMs'] as int);
    say(
      'start: main() to first frame $firstFrameMs ms, library read '
      '${start['libraryLoadMs']} ms, songs in the first frame '
      '${start['songsInFirstFrame']}',
    );
    for (final entry in result!.entries) {
      sayJson(entry.key, entry.value);
    }
    say('bench done ${clock.elapsed.inSeconds} s after main()');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
