/// The song without its voice by Unwa's Mel-Band RoFormer InstVoc Duality
/// V2 (plan 11 D1e): the "Best" voice remover, on the GPU only.
///
/// The ONNX file holds the network between the STFT and the inverse STFT
/// (experiments/karaoke/melband_onnx.py, plan 11 A5): it takes one chunk's
/// stereo spectrum and gives the instrumental's spectrum, both laid out
/// [2 channels, 1025 bins, 401 frames, 2 (re, im)]. The STFT and its
/// inverse are done here, as the model does them (torch.stft with n_fft
/// 2048, hop 441, a periodic Hann window, centre reflect padding, not
/// normalised).
///
/// The chunks are cut the way audio-separator 0.48 cuts a RoFormer song
/// (mdxc_separator.py demix, is_roformer), with segment 401 (4 s chunks:
/// the trained 11 s ones spill past an 8 GB card on DirectML, A5) and
/// overlap 2 (the model's own inference.num_overlap):
///  1. peak = the mix's largest absolute sample; a mix louder than 0.9 is
///     scaled down to 0.9 (spec_utils.normalize, as for MDX).
///  2. Chunks of 176400 samples start every 88200; the last one is moved
///     back to end at the song's end (_roformer_chunk_starts).
///  3. Each chunk's output is weighted by a symmetric Hamming window
///     (scipy.signal.windows.hamming), summed, and divided by the sum of
///     the weights.
///
/// Memory stays small: the mix is read a chunk at a time and the finished
/// samples are written as soon as no later chunk can add to them.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../lyrics/fft.dart';
import '../lyrics/mdx_separator.dart';

/// MelBand's numbers (its YAML: stft_n_fft 2048, stft_hop_length 441).
const melBandFftSize = 2048;
const melBandHop = 441;

/// Frames per chunk: the exported graph's fixed size.
const melBandFrames = 401;

/// Samples per chunk: hop * (frames - 1) = 176400, 4 s at 44.1 kHz.
const melBandChunk = melBandHop * (melBandFrames - 1);

/// Overlapping chunks over each sample (inference.num_overlap).
const melBandOverlap = 2;

/// The graph's input and output names (melband_onnx.py export).
const melBandInputName = 'spec';
const melBandOutputName = 'inst';

/// ONNX Runtime session settings the graph needs on DirectML: with graph
/// fusion on, DirectML runs it fused and gives a wrong result (-2.5 dB
/// from PyTorch every time; fusion off: -123.5 dB, plan 11 A5).
const melBandSessionConfig = {'ep.dml.disable_graph_fusion': '1'};

/// Where each chunk starts for a song of [samples] per channel, as
/// audio-separator's _roformer_chunk_starts: every [step], and a last one
/// that ends at the song's end, never repeated.
List<int> roformerChunkStarts(int samples, int chunk, int step) {
  final starts = <int>[];
  for (var offset = 0; offset < samples; offset += step) {
    if (offset + chunk >= samples) {
      final tail = math.max(samples - chunk, 0);
      if (starts.isEmpty || starts.last != tail) starts.add(tail);
      break;
    }
    starts.add(offset);
  }
  return starts;
}

/// scipy.signal.windows.hamming(m): symmetric, 0.08 at both ends.
Float64List symmetricHamming(int m) {
  final w = Float64List(m);
  if (m == 1) {
    w[0] = 1;
    return w;
  }
  for (var i = 0; i < m; i++) {
    w[i] = 0.54 - 0.46 * math.cos(2 * math.pi * i / (m - 1));
  }
  return w;
}

/// torch.stft and torch.istft of one stereo chunk in the graph's layout
/// [2, bins, frames, 2] with bins = fftSize / 2 + 1 (all of them kept).
/// The sizes are parameters so tests can use small ones. One per isolate
/// (it keeps its buffers).
class MelBandSpectrum {
  MelBandSpectrum({
    this.fftSize = melBandFftSize,
    this.hop = melBandHop,
    this.frames = melBandFrames,
  }) : chunk = hop * (frames - 1),
       bins = fftSize ~/ 2 + 1,
       _fft = Fft(fftSize),
       _window = Float64List(fftSize),
       _buffer = Float64List(2 * fftSize),
       _padded = Float64List(2 * (hop * (frames - 1) + fftSize)),
       _envelope = Float64List(fftSize + hop * (frames - 1)),
       _sum = Float64List(2 * (fftSize + hop * (frames - 1))) {
    for (var i = 0; i < fftSize; i++) {
      // torch.hann_window(periodic=True)
      _window[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / fftSize);
    }
    // The inverse's window-square sum over the frames, as torch divides.
    for (var t = 0; t < frames; t++) {
      for (var i = 0; i < fftSize; i++) {
        _envelope[t * hop + i] += _window[i] * _window[i];
      }
    }
  }

  final int fftSize;
  final int hop;
  final int frames;

  /// Samples per channel of one chunk.
  final int chunk;

  /// fftSize / 2 + 1.
  final int bins;

  final Fft _fft;
  final Float64List _window;
  final Float64List _buffer;
  final Float64List _padded;
  final Float64List _envelope;
  final Float64List _sum;

  /// The element count of the graph's input and output.
  int get length => 2 * bins * frames * 2;

  /// The graph's input shape.
  List<int> get shape => [2, bins, frames, 2];

  /// Index of channel [s], bin [f], frame [t], part [c] (0 re, 1 im).
  int _at(int s, int f, int t, int c) => ((s * bins + f) * frames + t) * 2 + c;

  /// The spectrum of [left] and [right] ([chunk] samples each).
  Float32List forward(Float32List left, Float32List right) {
    assert(left.length == chunk && right.length == chunk);
    // center=True, pad_mode='reflect': fftSize / 2 on each side, mirrored
    // without repeating the edge sample.
    final half = fftSize ~/ 2;
    final padLength = chunk + fftSize;
    final padded = _padded; // L at [0, padLength), R after it
    for (var j = 0; j < padLength; j++) {
      final int source;
      if (j < half) {
        source = half - j;
      } else if (j < half + chunk) {
        source = j - half;
      } else {
        source = 2 * (chunk - 1) - (j - half);
      }
      padded[j] = left[source];
      padded[padLength + j] = right[source];
    }
    final out = Float32List(length);
    final z = _buffer;
    for (var t = 0; t < frames; t++) {
      // Both channels in one complex FFT: z = l + i r.
      final from = t * hop;
      for (var i = 0; i < fftSize; i++) {
        final w = _window[i];
        z[2 * i] = padded[from + i] * w;
        z[2 * i + 1] = padded[padLength + from + i] * w;
      }
      _fft.transform(z);
      for (var k = 0; k < bins; k++) {
        final m = (fftSize - k) % fftSize;
        final zr = z[2 * k], zi = z[2 * k + 1];
        final cr = z[2 * m], ci = z[2 * m + 1];
        // L_k = (Z_k + conj Z_-k) / 2, R_k = (Z_k - conj Z_-k) / 2i
        out[_at(0, k, t, 0)] = 0.5 * (zr + cr);
        out[_at(0, k, t, 1)] = 0.5 * (zi - ci);
        out[_at(1, k, t, 0)] = 0.5 * (zi + ci);
        out[_at(1, k, t, 1)] = 0.5 * (cr - zr);
      }
    }
    return out;
  }

  /// torch.istft (center=True, length=chunk) of [spectrum], laid out as
  /// [forward] gives, into [left] and [right] ([chunk] samples each).
  void inverse(Float32List spectrum, Float32List left, Float32List right) {
    assert(spectrum.length == length);
    final sum = _sum;
    sum.fillRange(0, sum.length, 0);
    final y = _buffer;
    final nyquist = fftSize ~/ 2;
    for (var t = 0; t < frames; t++) {
      // Y_k = L_k + i R_k over the whole circle, L and R Hermitian. The
      // imaginary parts of the DC and Nyquist bins are dropped, as irfft
      // drops them.
      for (var k = 0; k < bins; k++) {
        final edge = k == 0 || k == nyquist;
        final lr = spectrum[_at(0, k, t, 0)].toDouble();
        final li = edge ? 0.0 : spectrum[_at(0, k, t, 1)].toDouble();
        final rr = spectrum[_at(1, k, t, 0)].toDouble();
        final ri = edge ? 0.0 : spectrum[_at(1, k, t, 1)].toDouble();
        // Y_k = (lr - ri) + i (li + rr)
        y[2 * k] = lr - ri;
        y[2 * k + 1] = li + rr;
        if (!edge) {
          // Y_-k = conj L_k + i conj R_k = (lr + ri) + i (rr - li)
          final m = fftSize - k;
          y[2 * m] = lr + ri;
          y[2 * m + 1] = rr - li;
        }
      }
      _fft.transform(y, inverse: true);
      final from = t * hop;
      for (var i = 0; i < fftSize; i++) {
        final w = _window[i] / fftSize;
        sum[2 * (from + i)] += y[2 * i] * w;
        sum[2 * (from + i) + 1] += y[2 * i + 1] * w;
      }
    }
    final half = fftSize ~/ 2;
    for (var i = 0; i < chunk; i++) {
      final at = half + i;
      final e = _envelope[at];
      left[i] = sum[2 * at] / e;
      right[i] = sum[2 * at + 1] / e;
    }
  }
}

/// The model: one chunk's spectrum in, the instrumental's spectrum out.
typedef MelBandModel = Float32List Function(Float32List spectrum);

/// Writes the instrumental of the 44.1 kHz stereo float file [mixPath]
/// (interleaved) to [outPath] (the same form), at the level the mix went
/// into the model ([MdxResult.inputScale] says by how much it was scaled).
/// [model] runs one chunk; [onChunk] hears each chunk done and may throw
/// to stop between chunks. [spectrum] sets the sizes (tests use small
/// ones).
MdxResult separateMelBand(
  String mixPath,
  String outPath,
  MelBandModel model, {
  void Function(int done, int total)? onChunk,
  MelBandSpectrum? spectrum,
}) {
  final stft = spectrum ?? MelBandSpectrum();
  final chunk = stft.chunk;
  final step = chunk ~/ melBandOverlap;
  final mix = StereoFloatFile(mixPath);
  final sink = File(outPath).openSync(mode: FileMode.writeOnly);
  try {
    final n = mix.frames;
    final peak = mix.peak();
    if (n == 0 || peak == 0) {
      return const MdxResult(frames: 0, chunks: 0, scale: 0, inputScale: 1);
    }
    final scaleIn = peak > mdxPeakLimit ? mdxPeakLimit / peak : 1.0;
    final starts = roformerChunkStarts(n, chunk, step);
    final window = symmetricHamming(chunk);
    final left = Float32List(chunk);
    final right = Float32List(chunk);
    final outLeft = Float32List(chunk);
    final outRight = Float32List(chunk);
    // Sums and weights for song positions [base, base + chunk).
    final sumL = Float64List(chunk);
    final sumR = Float64List(chunk);
    final weight = Float64List(chunk);
    var base = 0;
    var modelUs = 0;
    var spectrumUs = 0;

    // Writes song positions [base, upTo), then moves the window up.
    void finish(int upTo) {
      final count = upTo - base;
      final out = Float32List(2 * count);
      for (var i = 0; i < count; i++) {
        // audio-separator clamps the counter at 1e-10; the Hamming window
        // is never below 0.08, so every covered sample has weight.
        final w = math.max(weight[i], 1e-10);
        out[2 * i] = sumL[i] / w;
        out[2 * i + 1] = sumR[i] / w;
      }
      sink.writeFromSync(Uint8List.sublistView(out));
      sumL.setRange(0, chunk - count, sumL, count);
      sumR.setRange(0, chunk - count, sumR, count);
      weight.setRange(0, chunk - count, weight, count);
      sumL.fillRange(chunk - count, chunk, 0);
      sumR.fillRange(chunk - count, chunk, 0);
      weight.fillRange(chunk - count, chunk, 0);
      base = upTo;
    }

    for (var c = 0; c < starts.length; c++) {
      final start = starts[c];
      // Shorter than a chunk only for a song shorter than one: the graph
      // has a fixed size, so the rest is zeros and is not used.
      final actual = math.min(chunk, n - start);
      left.fillRange(0, chunk, 0);
      right.fillRange(0, chunk, 0);
      mix.read(start, actual, left, right, scale: scaleIn);
      final clock = Stopwatch()..start();
      final input = stft.forward(left, right);
      spectrumUs += clock.elapsedMicroseconds;
      clock.reset();
      final output = model(input);
      modelUs += clock.elapsedMicroseconds;
      clock.reset();
      stft.inverse(output, outLeft, outRight);
      spectrumUs += clock.elapsedMicroseconds;
      assert(start >= base && start + actual <= base + chunk);
      // audio-separator weights the first [actual] window values, as here.
      for (var i = 0; i < actual; i++) {
        final w = window[i];
        final at = start - base + i;
        sumL[at] += outLeft[i] * w;
        sumR[at] += outRight[i] * w;
        weight[at] += w;
      }
      onChunk?.call(c + 1, starts.length);
      finish(c + 1 < starts.length ? starts[c + 1] : n);
    }
    return MdxResult(
      frames: n,
      chunks: starts.length,
      scale: 1,
      inputScale: scaleIn,
      modelMs: modelUs ~/ 1000,
      spectrumMs: spectrumUs ~/ 1000,
    );
  } finally {
    mix.close();
    sink.closeSync();
  }
}
