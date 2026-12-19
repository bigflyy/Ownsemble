// Plan 23 C4b: "Fit to this recording" on Linux against Windows. The fit's
// platform-bound part is decoding the song (libmpv) and running the
// aligner model (ONNX Runtime); what follows is plain Dart, the same on
// every platform. So this decodes and runs the model here, for each song
// whose model output another build cached (a data folder's fit-cache, made
// on Windows), and compares the two outputs.
//
//   dart run tool/fit_emission_compare.dart --cache DIR --fit-cache DIR
//       --model MODEL.onnx [--onnx LIB] [--mpv LIB] [--limit N]
//
// DIR of --cache holds the songs (vk_*.mp3, matched to a cached output by
// file size, as the cache records it). ONNX Runtime and libmpv default to
// this platform's release build. Prints numbers only: per song the decoded
// length, frames, the largest and mean difference of the model's output,
// and the share of frames whose most likely letter is the same. Loads a
// 355 MB model on 4 threads: run it through agg-queue.
// ignore_for_file: avoid_print
import 'dart:io';
import 'dart:math' as math;

import 'package:ownsemble/lyrics/audio_decode.dart';
import 'package:ownsemble/lyrics/ctc_align.dart';
import 'package:ownsemble/lyrics/emission_model.dart';
import 'package:ownsemble/lyrics/onnx_runtime.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';
import 'package:ownsemble/platform/native_files.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final at = args.indexOf(name);
    return at < 0 || at + 1 >= args.length ? null : args[at + 1];
  }

  final cacheDir = valueOf('--cache');
  final fitCache = valueOf('--fit-cache');
  final model = valueOf('--model');
  if (cacheDir == null || fitCache == null || model == null) {
    stderr.writeln(
      'usage: fit_emission_compare --cache DIR --fit-cache DIR '
      '--model MODEL.onnx [--onnx LIB] [--mpv LIB] [--limit N]',
    );
    exit(64);
  }
  final native = NativeFiles.ofReleaseBuild();
  final onnx = valueOf('--onnx') ?? native.onnxRuntime;
  final mpv = valueOf('--mpv') ?? native.mpv;
  final limit = int.tryParse(valueOf('--limit') ?? '') ?? 1 << 30;

  final songsBySize = <int, String>{};
  for (final entry in Directory(cacheDir).listSync()) {
    if (entry is File && entry.path.endsWith('.mp3')) {
      songsBySize[entry.lengthSync()] = entry.path;
    }
  }
  final temp = Directory.systemTemp.createTempSync('fit-compare');
  final session = OnnxRuntime.load(File(onnx).absolute.path)
      .open(File(model).absolute.path, threads: 4);
  var compared = 0;
  var worstArgmax = 1.0;
  var worstMax = 0.0;
  try {
    final cached =
        Directory(fitCache)
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.emission'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in cached) {
      if (compared >= limit) break;
      final name = p.basenameWithoutExtension(file.path);
      // The header names the audio file's size; read it through the
      // reader by trying each song size.
      String? song;
      ({Emission emission, double seconds})? windows;
      for (final entry in songsBySize.entries) {
        final read = readEmissionCache(file.path, entry.key);
        if (read != null) {
          song = entry.value;
          windows = read;
          break;
        }
      }
      if (song == null || windows == null) {
        print('$name: no song of its size in the cache folder');
        continue;
      }
      final clock = Stopwatch()..start();
      final samples = decodeForModel(mpv, song, temp.path);
      final decodeMs = clock.elapsedMilliseconds;
      final here = modelEmission(session, samples);
      final modelMs = clock.elapsedMilliseconds - decodeMs;
      final seconds = samples.length / modelSampleRate;
      final there = windows.emission;
      final columns = here.columns;
      final frames = math.min(here.frames, there.frames);
      var maxDiff = 0.0;
      var sumDiff = 0.0;
      var sameBest = 0;
      for (var f = 0; f < frames; f++) {
        var bestHere = 0;
        var bestThere = 0;
        for (var c = 0; c < columns; c++) {
          final a = here.values[f * columns + c];
          final b = there.values[f * columns + c];
          final d = (a - b).abs();
          if (d > maxDiff) maxDiff = d;
          sumDiff += d;
          if (a > here.values[f * columns + bestHere]) bestHere = c;
          if (b > there.values[f * columns + bestThere]) {
            bestThere = c;
          }
        }
        if (bestHere == bestThere) sameBest++;
      }
      final share = frames == 0 ? 0.0 : sameBest / frames;
      compared++;
      worstArgmax = math.min(worstArgmax, share);
      worstMax = math.max(worstMax, maxDiff);
      print(
        '$name: seconds ${seconds.toStringAsFixed(3)} vs '
        '${windows.seconds.toStringAsFixed(3)}, frames ${here.frames} vs '
        '${there.frames}, columns $columns vs ${there.columns}, max diff '
        '${maxDiff.toStringAsFixed(4)}, mean '
        '${(sumDiff / math.max(1, frames * columns)).toStringAsExponential(2)}'
        ', same best letter ${(share * 100).toStringAsFixed(2)} %, decode '
        '$decodeMs ms, model $modelMs ms',
      );
    }
  } finally {
    session.close();
    temp.deleteSync(recursive: true);
  }
  print(
    'compared $compared, worst same-best share '
    '${(worstArgmax * 100).toStringAsFixed(2)} %, worst max diff '
    '${worstMax.toStringAsFixed(4)}',
  );
}
