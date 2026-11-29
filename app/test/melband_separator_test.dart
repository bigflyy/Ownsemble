// Plan 11 D1e: the MelBand voice remover's STFT, chunks and overlap-add, on
// small sizes. Parity with audio-separator on real songs is
// tool/check_instrumental.dart --remover best with
// experiments/karaoke/check_instrumental.py.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/melband_separator.dart';

/// torch.stft(center=True, reflect pad, periodic Hann) of [x] by its
/// definition: [frames][bins] as (re, im).
List<List<(double, double)>> directStft(
  List<double> x, {
  required int n,
  required int hop,
}) {
  final half = n ~/ 2;
  double at(int j) {
    // Reflect without repeating the edge sample.
    var i = j - half;
    if (i < 0) i = -i;
    if (i >= x.length) i = 2 * (x.length - 1) - i;
    return x[i];
  }

  final frames = 1 + x.length ~/ hop;
  return [
    for (var t = 0; t < frames; t++)
      [
        for (var k = 0; k <= n ~/ 2; k++)
          () {
            var re = 0.0, im = 0.0;
            for (var i = 0; i < n; i++) {
              final w = 0.5 - 0.5 * math.cos(2 * math.pi * i / n);
              final v = at(t * hop + i) * w;
              final a = -2 * math.pi * k * i / n;
              re += v * math.cos(a);
              im += v * math.sin(a);
            }
            return (re, im);
          }(),
      ],
  ];
}

/// Writes [left] and [right] interleaved as 32-bit floats to a new file.
String writeStereo(Directory dir, String name, List<double> l, List<double> r) {
  final data = Float32List(2 * l.length);
  for (var i = 0; i < l.length; i++) {
    data[2 * i] = l[i];
    data[2 * i + 1] = r[i];
  }
  final file = File('${dir.path}/$name')
    ..writeAsBytesSync(data.buffer.asUint8List());
  return file.path;
}

Float32List readFloats(String path) =>
    Float32List.sublistView(File(path).readAsBytesSync());

void main() {
  group('chunks', () {
    test('as audio-separator schedules a RoFormer song', () {
      expect(roformerChunkStarts(10, 4, 2), [0, 2, 4, 6]);
      // The last chunk moves back to end at the song's end.
      expect(roformerChunkStarts(11, 4, 2), [0, 2, 4, 6, 7]);
      expect(roformerChunkStarts(3, 4, 2), [0]);
      expect(roformerChunkStarts(4, 4, 2), [0]);
      expect(roformerChunkStarts(0, 4, 2), isEmpty);
      // The real sizes: a 10 s song.
      expect(roformerChunkStarts(441000, melBandChunk, melBandChunk ~/ 2), [
        0,
        88200,
        176400,
        264600,
      ]);
    });

    test('scipy hamming is symmetric with 0.08 at the ends', () {
      final w = symmetricHamming(5);
      expect(w[0], closeTo(0.08, 1e-12));
      expect(w[4], closeTo(0.08, 1e-12));
      expect(w[2], closeTo(1, 1e-12));
      expect(w[1], closeTo(w[3], 1e-12));
    });

    test('the real chunk is 4 s', () {
      expect(melBandChunk, 176400);
      expect(MelBandSpectrum().length, 2 * 1025 * 401 * 2);
    });
  });

  group('MelBandSpectrum', () {
    final random = math.Random(11);
    final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
    final chunk = spectrum.chunk; // 32
    final left = Float32List.fromList([
      for (var i = 0; i < chunk; i++) random.nextDouble() * 2 - 1,
    ]);
    final right = Float32List.fromList([
      for (var i = 0; i < chunk; i++) random.nextDouble() * 2 - 1,
    ]);

    test('forward is torch.stft of each channel, laid out [s, f, t, c]', () {
      final out = spectrum.forward(left, right);
      for (final (s, channel) in [(0, left), (1, right)]) {
        final want = directStft(channel, n: 16, hop: 4);
        for (var t = 0; t < 9; t++) {
          for (var k = 0; k <= 8; k++) {
            final at = ((s * 9 + k) * 9 + t) * 2;
            expect(out[at], closeTo(want[t][k].$1, 1e-4), reason: '$s $k $t');
            expect(
              out[at + 1],
              closeTo(want[t][k].$2, 1e-4),
              reason: '$s $k $t',
            );
          }
        }
      }
    });

    test('inverse of forward gives the chunk back', () {
      final out = spectrum.forward(left, right);
      final l = Float32List(chunk), r = Float32List(chunk);
      spectrum.inverse(out, l, r);
      for (var i = 0; i < chunk; i++) {
        expect(l[i], closeTo(left[i], 1e-5));
        expect(r[i], closeTo(right[i], 1e-5));
      }
    });

    test('inverse drops the imaginary parts at DC and Nyquist, as irfft', () {
      final out = spectrum.forward(left, right);
      final changed = Float32List.fromList(out);
      for (var s = 0; s < 2; s++) {
        for (var t = 0; t < 9; t++) {
          for (final k in [0, 8]) {
            changed[((s * 9 + k) * 9 + t) * 2 + 1] += 5;
          }
        }
      }
      final a = Float32List(chunk), b = Float32List(chunk);
      final c = Float32List(chunk), d = Float32List(chunk);
      spectrum.inverse(out, a, b);
      spectrum.inverse(changed, c, d);
      for (var i = 0; i < chunk; i++) {
        expect(c[i], closeTo(a[i], 1e-5));
        expect(d[i], closeTo(b[i], 1e-5));
      }
    });
  });

  group('separateMelBand', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('melband'));
    tearDown(() => dir.deleteSync(recursive: true));

    List<double> wave(int n, double f, double a) => [
      for (var i = 0; i < n; i++) a * math.sin(2 * math.pi * f * i / 50),
    ];

    test('an identity model gives the mix back across chunk seams', () {
      final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
      const n = 101; // 32-sample chunks every 16, the last moved back
      final l = wave(n, 3, 0.5), r = wave(n, 7, 0.3);
      final mix = writeStereo(dir, 'mix.f32', l, r);
      final out = '${dir.path}/inst.f32';
      final done = <int>[];
      final result = separateMelBand(
        mix,
        out,
        (input) => input,
        spectrum: spectrum,
        onChunk: (d, total) => done.add(d),
      );
      expect(result.frames, n);
      expect(result.chunks, 6); // 0 16 32 48 64, 69
      expect(done, [1, 2, 3, 4, 5, 6]);
      expect(result.inputScale, 1);
      final got = readFloats(out);
      expect(got.length, 2 * n);
      for (var i = 0; i < n; i++) {
        expect(got[2 * i], closeTo(l[i], 1e-5), reason: 'L $i');
        expect(got[2 * i + 1], closeTo(r[i], 1e-5), reason: 'R $i');
      }
    });

    test('chunks are weighted by Hamming and divided by the weights', () {
      // A model that scales chunk c by (c + 1) makes each sample the
      // weighted mean of those factors: the same sum audio-separator makes.
      final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
      const n = 70;
      final chunk = spectrum.chunk;
      final l = List<double>.filled(n, 0.25), r = List<double>.filled(n, -0.5);
      final mix = writeStereo(dir, 'mix.f32', l, r);
      final out = '${dir.path}/inst.f32';
      var c = 0;
      separateMelBand(mix, out, (input) {
        c++;
        return Float32List.fromList([for (final v in input) v * c]);
      }, spectrum: spectrum);
      final starts = roformerChunkStarts(n, chunk, chunk ~/ 2);
      final w = symmetricHamming(chunk);
      final got = readFloats(out);
      for (var i = 0; i < n; i++) {
        var sum = 0.0, weight = 0.0;
        for (var j = 0; j < starts.length; j++) {
          final k = i - starts[j];
          if (k < 0 || k >= chunk) continue;
          sum += (j + 1) * w[k];
          weight += w[k];
        }
        expect(got[2 * i], closeTo(0.25 * sum / weight, 1e-4), reason: '$i');
        expect(got[2 * i + 1], closeTo(-0.5 * sum / weight, 1e-4));
      }
    });

    test('a song shorter than one chunk is padded with zeros and cut', () {
      final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
      const n = 20;
      final l = wave(n, 3, 0.5), r = wave(n, 5, 0.5);
      final mix = writeStereo(dir, 'mix.f32', l, r);
      final out = '${dir.path}/inst.f32';
      final result = separateMelBand(mix, out, (x) => x, spectrum: spectrum);
      expect(result.chunks, 1);
      final got = readFloats(out);
      expect(got.length, 2 * n);
      for (var i = 0; i < n; i++) {
        expect(got[2 * i], closeTo(l[i], 1e-5));
      }
    });

    test('a loud mix goes in at 0.9 and the scale says so', () {
      final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
      const n = 64;
      final l = wave(n, 3, 1.8), r = wave(n, 3, 0.9);
      final mix = writeStereo(dir, 'mix.f32', l, r);
      final out = '${dir.path}/inst.f32';
      final result = separateMelBand(mix, out, (x) => x, spectrum: spectrum);
      final peak = l.map((v) => v.abs()).reduce(math.max);
      expect(result.inputScale, closeTo(0.9 / peak, 1e-6));
      final got = readFloats(out);
      for (var i = 0; i < n; i++) {
        expect(got[2 * i], closeTo(l[i] * result.inputScale, 1e-5));
      }
    });

    test('silence gives nothing, and a throw from onChunk stops', () {
      final spectrum = MelBandSpectrum(fftSize: 16, hop: 4, frames: 9);
      final silent = writeStereo(
        dir,
        'silent.f32',
        List.filled(50, 0),
        List.filled(50, 0),
      );
      final result = separateMelBand(
        silent,
        '${dir.path}/a.f32',
        (x) => fail('no model run for silence'),
        spectrum: spectrum,
      );
      expect(result.frames, 0);
      final mix = writeStereo(
        dir,
        'mix.f32',
        wave(200, 3, 0.5),
        wave(200, 3, 0.5),
      );
      var runs = 0;
      expect(
        () => separateMelBand(
          mix,
          '${dir.path}/b.f32',
          (x) {
            runs++;
            return x;
          },
          spectrum: spectrum,
          onChunk: (done, _) {
            if (done == 2) throw StateError('stop');
          },
        ),
        throwsStateError,
      );
      expect(runs, 2);
    });
  });
}
