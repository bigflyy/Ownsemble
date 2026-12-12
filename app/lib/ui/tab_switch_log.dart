import 'dart:async';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/scheduler.dart';

/// Where a phone tab switch's time goes (plan 17 D6: Artists to Playlists
/// froze about 200 ms on the Redmi, never on the emulator). Set by main to
/// write perf.log; null in tests. Times only.
void Function(String line)? tabSwitchLog;

/// Logs one tab switch from [from] to [to], called at the tap: the time to
/// the end of the next frame's build, layout and paint on the UI thread, and
/// the slowest build and raster of the frames in the next 1.5 s (the GPU
/// thread's share, which the UI thread's clock does not see).
void logTabSwitch(String from, String to) {
  final log = tabSwitchLog;
  if (log == null || from == to) return;
  final binding = SchedulerBinding.instance;
  final clock = Stopwatch()..start();
  final frames = <FrameTiming>[];
  void take(List<FrameTiming> timings) => frames.addAll(timings);
  binding.addTimingsCallback(take);
  binding.addPostFrameCallback((_) {
    final uiMs = clock.elapsedMilliseconds;
    // Release builds report frame timings about once a second.
    Timer(const Duration(milliseconds: 1500), () {
      binding.removeTimingsCallback(take);
      var build = 0, raster = 0;
      for (final frame in frames) {
        final b = _ms(frame, FramePhase.buildStart, FramePhase.buildFinish);
        final r = _ms(frame, FramePhase.rasterStart, FramePhase.rasterFinish);
        if (b > build) build = b;
        if (r > raster) raster = r;
      }
      log(
        'tab $from -> $to: frame done on the UI thread $uiMs ms after the '
        'tap; ${frames.length} frames in 1.5 s, slowest build $build ms, '
        'raster $raster ms',
      );
    });
  });
  binding.scheduleFrame();
}

int _ms(FrameTiming frame, FramePhase start, FramePhase end) =>
    (frame.timestampInMicroseconds(end) -
        frame.timestampInMicroseconds(start)) ~/
    1000;
