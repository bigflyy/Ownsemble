/// Taking the voice out for a karaoke export (plan 11 D1d, D1h): runs
/// [InstrumentalJob] on a job runner (the hear helper in the app), on the
/// GPU when asked and again on the CPU when the GPU fails, and turns the
/// export's Stop into the job's cancel.
library;

import 'dart:async';

import '../lyrics/stt_worker.dart';
import 'instrumental_job.dart';
import 'karaoke_render.dart';

/// Runs [job] on [runner]: [job] (true) on the GPU first when [gpu], and
/// [job] (false) on the CPU when that fails for any reason but a Stop or a
/// helper that cannot start (not the GPU's fault, and the CPU would not run
/// either: plan 10 I2i5). [onGpuFailed] hears that GPU failure once, before
/// the CPU try. [onProgress] hears the separator's share done; the CPU try
/// starts again from 0. After [stop] the job is cancelled; this returns
/// (throwing [KaraokeStopped]) only once the runner says the job ended, so
/// its files are let go. A failed CPU job throws [WorkerJobError].
Future<void> runInstrumental({
  required JobRunner runner,
  required InstrumentalJob Function(bool gpu) job,
  required void Function(double share) onProgress,
  required KaraokeStop stop,
  bool gpu = false,
  void Function(Object error)? onGpuFailed,
}) async {
  if (gpu) {
    try {
      await _runOnce(runner, job(true), onProgress, stop);
      return;
    } on KaraokeStopped {
      rethrow;
    } on WorkerUnavailable {
      rethrow;
    } on Object catch (error) {
      if (stop.stopped) throw const KaraokeStopped();
      onGpuFailed?.call(error);
      onProgress(0);
    }
  }
  await _runOnce(runner, job(false), onProgress, stop);
}

/// One run of [job] on [runner] (see [runInstrumental]).
Future<void> _runOnce(
  JobRunner runner,
  InstrumentalJob job,
  void Function(double share) onProgress,
  KaraokeStop stop,
) async {
  if (stop.stopped) throw const KaraokeStopped();
  final task = runner.run(job);
  final listening = task.progress.listen((unit) {
    if (unit.stage == 'separate' && unit.total > 0) {
      onProgress(unit.done / unit.total);
    }
  });
  var cancelled = false;
  // A Stop after this run ended (during the CPU try) cancels a finished
  // task too: a no-op.
  unawaited(
    stop.future.then((_) {
      cancelled = true;
      task.cancel();
    }),
  );
  try {
    await task.result;
  } on WorkerCancelled {
    throw const KaraokeStopped();
  } finally {
    await listening.cancel();
  }
  if (cancelled || stop.stopped) throw const KaraokeStopped();
}
