// Tab switch timing on Android (session 115): the user felt the new phone
// layout lag when switching tabs, "like from artists to playlists or vice
// versa ... others sometimes too". This opens the real app on a copy of the
// gate's data folder (10,000 generated songs and the test account's library,
// the same copy android_speed_test.dart uses), taps the top tabs in a fixed
// order, and prints each switch's frame timings: how many frames, the
// slowest build (UI thread) and raster (GPU thread) time, and the frames over
// 16.7 ms. Then it prints the app's perf.log lines written meanwhile (times
// and counts only).
//
// Runs as a profile build with flutter drive, like android_speed_test.dart:
//   flutter drive --profile --driver test_driver/integration_test.dart
//       --target integration_test/android_tab_switch_test.dart -d emulator-5660
// --dart-define=OWNSEMBLE_BENCH_LAYOUT=classic|material stores that phone
// layout in the copy first; unset keeps what the copy has.
// --dart-define=OWNSEMBLE_TABS_OWN_DATA=true uses the app's own data folder
// (the emulator's test account: real artist photos and VK playlists) in
// place of the gate copy. --dart-define=OWNSEMBLE_TABS_TRACE=true taps
// [traceOrder] instead, with each widget's build and layout in a timeline
// that the test driver saves to build/integration_response_data.json.
//
// Prints numbers and tab keys only: no titles, links or cookies.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show debugProfileLayoutsEnabled;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show debugProfileBuildsEnabled;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:path/path.dart' as p;

/// The phone layout to measure in; empty keeps the stored one.
const benchLayout = String.fromEnvironment('OWNSEMBLE_BENCH_LAYOUT');

/// The tabs in the order they are tapped (the keys after `chip-`): the
/// user's Artists / Playlists pair several times, then every tab.
const order = [
  'songs',
  'artists',
  'playlists',
  'artists',
  'playlists',
  'artists',
  'playlists',
  'forYou',
  'songs',
  'favorites',
  'artists',
  'stacks',
  'downloads',
  'history',
  'playlists',
  'songs',
  'artists',
  'songs',
  'playlists',
  'songs',
];

/// The switches traced: Artists to Playlists, the slow one on the owner's
/// Redmi, and Favorites to Playlists, a quick one, to compare.
const traceOrder = [
  'songs',
  'artists',
  'playlists',
  'artists',
  'playlists',
  'artists',
  'playlists',
  'favorites',
  'playlists',
  'favorites',
  'playlists',
];

const ownData = bool.fromEnvironment('OWNSEMBLE_TABS_OWN_DATA');
const trace = bool.fromEnvironment('OWNSEMBLE_TABS_TRACE');

void say(String line) {
  // ignore: avoid_print
  print('tabs: $line');
}

double _ms(Duration d) => d.inMicroseconds / 1000;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Every frame the app asks for is drawn, as in the real app.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('switching tabs on the gate data folder', (tester) async {
    say(
      'build ${kProfileMode ? 'profile' : (kReleaseMode ? 'release' : 'debug')}',
    );
    final home = p.dirname(await defaultDataDir());
    final dataDir = ownData ? await defaultDataDir() : p.join(home, 'gate-92');
    expect(
      File(p.join(dataDir, 'library.db')).existsSync(),
      isTrue,
      reason: 'no gate folder: run checks-92.sh gate first',
    );
    if (benchLayout.isNotEmpty) {
      final store = LibraryStore.open(p.join(dataDir, 'library.db'));
      store.writeSetting('ui.phone_layout', benchLayout);
      store.close();
    }
    final perfLog = File(p.join(dataDir, 'perf.log'));
    final perfBefore = perfLog.existsSync() ? perfLog.lengthSync() : 0;

    app.main([
      '--muted',
      if (!ownData) ...['--data-dir', dataDir],
    ]);
    final clock = Stopwatch()..start();
    final songsTab = find.byKey(const ValueKey('chip-songs'));
    final classicLibrary = find.byKey(const ValueKey('tab-library'));
    while (songsTab.evaluate().isEmpty && classicLibrary.evaluate().isEmpty) {
      if (clock.elapsed > const Duration(seconds: 60)) {
        fail('no Songs chip or Library tab after 60 s');
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    final classic = classicLibrary.evaluate().isNotEmpty;
    say(
      'app up ${clock.elapsedMilliseconds} ms, layout ${classic ? 'classic' : 'new'}',
    );
    if (classic) {
      await tester.tap(classicLibrary);
      await tester.pump();
    }
    // Let the start's own work (the artist index, covers, a sync) settle.
    await Future<void>.delayed(const Duration(seconds: 8));

    final frames = <FrameTiming>[];
    SchedulerBinding.instance.addTimingsCallback(frames.addAll);
    var previous = 'start';
    Future<void> tapAll(List<String> tabs) async {
      for (final key in tabs) {
        final chip = find.byKey(ValueKey('chip-$key'));
        if (chip.evaluate().isEmpty) {
          say('$previous -> $key: no chip-$key here, skipped');
          continue;
        }
        // The chip in sight first, so the tap is not a scroll of the row.
        await tester.ensureVisible(chip);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        frames.clear();
        final tapped = Stopwatch()..start();
        await tester.tap(chip, warnIfMissed: false);
        // Frames arrive in batches about every 100 ms; 1.5 s covers the
        // switch and what it starts (covers, photos, the tab row's scroll).
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final shown = List<FrameTiming>.of(frames);
        final builds = [for (final f in shown) _ms(f.buildDuration)];
        final rasters = [for (final f in shown) _ms(f.rasterDuration)];
        final totals = [for (final f in shown) _ms(f.totalSpan)];
        double maxOf(List<double> list) =>
            list.isEmpty ? 0 : list.reduce((a, b) => a > b ? a : b);
        say(
          '$previous -> $key: ${shown.length} frames in '
          '${tapped.elapsedMilliseconds} ms, build max '
          '${maxOf(builds).toStringAsFixed(1)} ms (first '
          '${builds.isEmpty ? '-' : builds.first.toStringAsFixed(1)}), raster max '
          '${maxOf(rasters).toStringAsFixed(1)} ms, total max '
          '${maxOf(totals).toStringAsFixed(1)} ms, over 16.7 ms: '
          '${totals.where((t) => t > 16.7).length}, builds over 8 ms: '
          '${[for (final b in builds)
            if (b > 8) b.toStringAsFixed(0)].join(' ')}',
        );
        previous = key;
      }
    }

    if (trace) {
      debugProfileBuildsEnabled = true;
      debugProfileLayoutsEnabled = true;
      await binding.traceAction(() => tapAll(traceOrder));
      debugProfileBuildsEnabled = false;
      debugProfileLayoutsEnabled = false;
    } else {
      await tapAll(order);
    }
    SchedulerBinding.instance.removeTimingsCallback(frames.addAll);

    if (perfLog.existsSync()) {
      final text = perfLog.readAsStringSync();
      final added = text.length > perfBefore ? text.substring(perfBefore) : '';
      for (final line in added.split('\n')) {
        if (line.trim().isNotEmpty) say('perf.log: $line');
      }
    }
    say('done ${clock.elapsed.inSeconds} s after main()');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
