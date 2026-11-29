// Plan 11 D1d, D1h: the karaoke instrumental job on a (fake) job runner:
// progress, Stop as a cancel that waits for the job's end, failures passed
// on, the GPU first and the CPU after a GPU failure.

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/instrumental_job.dart';
import 'package:ownsemble/karaoke/karaoke_render.dart';
import 'package:ownsemble/karaoke/karaoke_separate.dart';
import 'package:ownsemble/lyrics/stt_worker.dart';

import 'stt_fakes.dart';

const _job = InstrumentalJob(
  audioPath: 'song.mp3',
  outPath: 'inst.f32',
  modelPath: 'hq4.onnx',
  mpvPath: 'libmpv-2.dll',
  tempDir: 'tmp',
  threads: 4,
);

const _gpuJob = InstrumentalJob(
  audioPath: 'song.mp3',
  outPath: 'inst.f32',
  modelPath: 'hq4.onnx',
  mpvPath: 'libmpv-2.dll',
  tempDir: 'tmp',
  threads: 4,
  directMlDevice: -1,
);

InstrumentalJob _jobOn(bool gpu) => gpu ? _gpuJob : _job;

const _result = InstrumentalResult(
  frames: 10,
  chunks: 1,
  decodeMs: 1,
  separateMs: 2,
  inputScale: 1,
);

void main() {
  test('the separator share is passed on, other units are not', () async {
    final runner = FakeRunner((job) => _result)..hold = (_) => true;
    final shares = <double>[];
    final running = runInstrumental(
      runner: runner,
      job: (_) => _job,
      onProgress: shares.add,
      stop: KaraokeStop(),
    );
    await Future<void>.delayed(Duration.zero);
    final fake = runner.jobs.single;
    expect(fake.job, same(_job));
    fake.progressController
      ..add((stage: 'decode', done: 1, total: 1))
      ..add((stage: 'separate', done: 1, total: 4))
      ..add((stage: 'separate', done: 4, total: 4));
    fake.finish(_result);
    await running;
    expect(shares, [0.25, 1]);
  });

  test('stop cancels the job and waits for its end', () async {
    final runner = FakeRunner((job) => _result)..hold = (_) => true;
    final stop = KaraokeStop();
    var ended = false;
    final running = runInstrumental(
      runner: runner,
      job: (_) => _job,
      onProgress: (_) {},
      stop: stop,
    ).whenComplete(() => ended = true);
    final stopped = expectLater(running, throwsA(isA<KaraokeStopped>()));
    await Future<void>.delayed(Duration.zero);
    expect(ended, isFalse);
    stop.stop();
    await Future<void>.delayed(Duration.zero);
    expect(runner.jobs.single.cancelled, isTrue);
    await stopped;
    expect(ended, isTrue);
  });

  test('a stop before the start runs nothing', () async {
    final runner = FakeRunner((job) => _result);
    final stop = KaraokeStop()..stop();
    await expectLater(
      runInstrumental(
        runner: runner,
        job: (_) => _job,
        onProgress: (_) {},
        stop: stop,
      ),
      throwsA(isA<KaraokeStopped>()),
    );
    expect(runner.jobs, isEmpty);
  });

  test('a failed job is passed on', () async {
    final runner = FakeRunner(
      (job) => throw const WorkerJobError('OnnxError: bad model'),
    );
    await expectLater(
      runInstrumental(
        runner: runner,
        job: (_) => _job,
        onProgress: (_) {},
        stop: KaraokeStop(),
      ),
      throwsA(isA<WorkerJobError>()),
    );
  });

  test('on the GPU when asked; the CPU is not tried after it works', () async {
    final runner = FakeRunner((job) => _result);
    var failed = 0;
    await runInstrumental(
      runner: runner,
      job: _jobOn,
      onProgress: (_) {},
      stop: KaraokeStop(),
      gpu: true,
      onGpuFailed: (_) => failed++,
    );
    expect(runner.jobs.single.job, same(_gpuJob));
    expect(failed, 0);
  });

  test('a GPU failure runs it again on the CPU, from 0', () async {
    final runner = FakeRunner(
      (job) => (job as InstrumentalJob).directMlDevice != null
          ? throw const WorkerJobError('OnnxError: device removed')
          : _result,
    );
    final errors = <Object>[];
    final shares = <double>[];
    await runInstrumental(
      runner: runner,
      job: _jobOn,
      onProgress: shares.add,
      stop: KaraokeStop(),
      gpu: true,
      onGpuFailed: errors.add,
    );
    expect([for (final fake in runner.jobs) fake.job], [_gpuJob, _job]);
    expect(errors.single, isA<WorkerJobError>());
    expect(shares, [0]);
  });

  test('a helper that cannot start is not a GPU failure', () async {
    final runner = FakeRunner(
      (job) => throw const WorkerUnavailable('the helper would not start'),
    );
    var failed = 0;
    await expectLater(
      runInstrumental(
        runner: runner,
        job: _jobOn,
        onProgress: (_) {},
        stop: KaraokeStop(),
        gpu: true,
        onGpuFailed: (_) => failed++,
      ),
      throwsA(isA<WorkerUnavailable>()),
    );
    expect(runner.jobs, hasLength(1));
    expect(failed, 0);
  });

  test('a stop during the GPU run does not try the CPU', () async {
    final runner = FakeRunner((job) => _result)..hold = (_) => true;
    final stop = KaraokeStop();
    var failed = 0;
    final running = runInstrumental(
      runner: runner,
      job: _jobOn,
      onProgress: (_) {},
      stop: stop,
      gpu: true,
      onGpuFailed: (_) => failed++,
    );
    final stopped = expectLater(running, throwsA(isA<KaraokeStopped>()));
    await Future<void>.delayed(Duration.zero);
    stop.stop();
    await Future<void>.delayed(Duration.zero);
    expect(runner.jobs.single.cancelled, isTrue);
    await stopped;
    expect(runner.jobs, hasLength(1));
    expect(failed, 0);
  });

  test('a GPU failure that comes after a stop ends as stopped', () async {
    final runner = FakeRunner((job) => _result)..hold = (_) => true;
    final stop = KaraokeStop();
    var failed = 0;
    final running = runInstrumental(
      runner: runner,
      job: _jobOn,
      onProgress: (_) {},
      stop: stop,
      gpu: true,
      onGpuFailed: (_) => failed++,
    );
    final stopped = expectLater(running, throwsA(isA<KaraokeStopped>()));
    await Future<void>.delayed(Duration.zero);
    stop.stop();
    // The helper ended with an error instead of a cancel.
    runner.jobs.single.fail(const WorkerJobError('the helper ended'));
    await stopped;
    expect(runner.jobs, hasLength(1));
    expect(failed, 0, reason: 'not taken as a GPU failure');
  });

  test('a stop during the CPU try after a GPU failure cancels it', () async {
    var tries = 0;
    final runner = FakeRunner(
      (job) => throw const WorkerJobError('OnnxError: device removed'),
    )..hold = (_) => tries++ > 0;
    final stop = KaraokeStop();
    final running = runInstrumental(
      runner: runner,
      job: _jobOn,
      onProgress: (_) {},
      stop: stop,
      gpu: true,
    );
    final stopped = expectLater(running, throwsA(isA<KaraokeStopped>()));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect([for (final fake in runner.jobs) fake.job], [_gpuJob, _job]);
    stop.stop();
    await Future<void>.delayed(Duration.zero);
    expect(runner.jobs.last.cancelled, isTrue);
    await stopped;
  });
}
