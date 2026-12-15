// Plan 22 A1: the singer's note line for the karaoke score test page.
//
//   dart run tool/score_notes.dart --vocals FILE.vocals16.f32 --out FILE.json
//       [--mix A.mix.f32 --voice A.vocals.f32 --minus FILE.wav]
//
// Reads the separated vocals as "Hear the words" keeps them (16 kHz mono
// float32) and finds the pitch every 10 ms with YIN (de Cheveigne and
// Kawahara 2002): the lag whose normalized difference first dips under a
// threshold. A frame counts as sung when the voice is periodic enough and
// loud enough (within [_loudBelowDb] of the song's loud singing). Writes:
//   contour  one value per 10 ms: the pitch in tenths of a MIDI note (60 is
//            middle C), 0 when nothing is sung;
//   notes    the contour smoothed into notes: start and end (ms) and the
//            note's middle pitch (MIDI, one decimal), for the bars.
// With --mix and --voice (check_separator.dart's 44.1 kHz stereo outputs)
// also writes the song without its voice (mix minus vocals) as a 16-bit
// WAV. Prints counts only.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const _rate = 16000;
const _hop = 160; // 10 ms
const _window = 512; // 32 ms integrated per lag
const _minHz = 70.0;
const _maxHz = 1000.0;

/// YIN's threshold on the normalized difference: lower is stricter. 0.2
/// passed only a quarter of a loud sung stretch of separated vocals
/// (session 123: song 3 at 64-76 s; half passed at 0.35-0.4 and the
/// pitches found there agreed).
const _yinThreshold = 0.35;

/// Unsung gaps up to this many frames between two sung frames within
/// [_bridgeSemitones] of each other are filled in (consonants break the
/// pitch, not the note).
const _bridgeFrames = 12;
const _bridgeSemitones = 2.0;

/// A frame is sung when it is at most this many dB below the song's loud
/// singing (the 90th percentile of the frames' loudness).
const _loudBelowDb = 25.0;

/// A note ends when the pitch leaves its middle by more than this many
/// semitones for [_leaveFrames] frames in a row.
const _leaveSemitones = 0.8;
const _leaveFrames = 3;

/// Notes shorter than this are dropped from the bars (the contour keeps
/// them).
const _minNoteMs = 80;

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final index = args.indexOf(name);
    return index >= 0 && index + 1 < args.length ? args[index + 1] : null;
  }

  if (args.contains('--selftest')) {
    _selfTest();
    return;
  }
  final vocalsPath = valueOf('--vocals');
  final outPath = valueOf('--out');
  if (vocalsPath == null || outPath == null) {
    print('usage: --vocals FILE --out FILE [--mix A --voice B --minus WAV]');
    exit(2);
  }
  final samples = _readFloats(vocalsPath);
  final contour = pitchContour(samples);
  final notes = notesOf(contour);
  File(outPath).writeAsStringSync(
    jsonEncode({
      'hop_ms': 10,
      'contour': contour,
      'notes': [
        for (final n in notes) [n.startMs, n.endMs, n.midi],
      ],
    }),
  );
  final sung = contour.where((v) => v > 0).length;
  print(
    'frames ${contour.length}, sung ${(100 * sung / contour.length).round()}%, '
    'notes ${notes.length}',
  );

  final mix = valueOf('--mix');
  final voice = valueOf('--voice');
  final minus = valueOf('--minus');
  if (mix != null && voice != null && minus != null) {
    _writeMinus(mix, voice, minus);
  }
}

Float32List _readFloats(String path) {
  final bytes = File(path).readAsBytesSync();
  return bytes.buffer.asFloat32List(
    bytes.offsetInBytes,
    bytes.lengthInBytes ~/ 4,
  );
}

/// The pitch every 10 ms in tenths of a MIDI note, 0 when not sung.
List<int> pitchContour(Float32List x) {
  final minLag = (_rate / _maxHz).floor();
  final maxLag = (_rate / _minHz).ceil();
  final frames = math.max(0, (x.length - _window - maxLag) ~/ _hop);
  final loudness = Float64List(frames);
  for (var f = 0; f < frames; f++) {
    var sum = 0.0;
    final start = f * _hop;
    for (var j = 0; j < _window; j++) {
      sum += x[start + j] * x[start + j];
    }
    loudness[f] = 10 * math.log(sum / _window + 1e-12) / math.ln10;
  }
  final sorted = Float64List.fromList(loudness)..sort();
  final loudAt = frames == 0 ? 0.0 : sorted[(frames * 0.9).floor()];

  final diff = Float64List(maxLag + 1);
  final midi = List<double?>.filled(frames, null, growable: true);
  for (var f = 0; f < frames; f++) {
    if (loudness[f] < loudAt - _loudBelowDb) continue;
    final start = f * _hop;
    for (var lag = 1; lag <= maxLag; lag++) {
      var sum = 0.0;
      for (var j = 0; j < _window; j++) {
        final d = x[start + j] - x[start + j + lag];
        sum += d * d;
      }
      diff[lag] = sum;
    }
    // Cumulative mean normalized difference.
    var running = 0.0;
    double cmnd(int lag) => diff[lag];
    final norm = Float64List(maxLag + 1)..[0] = 1;
    for (var lag = 1; lag <= maxLag; lag++) {
      running += cmnd(lag);
      norm[lag] = running == 0 ? 1 : cmnd(lag) * lag / running;
    }
    int? best;
    for (var lag = minLag; lag <= maxLag; lag++) {
      if (norm[lag] < _yinThreshold) {
        while (lag + 1 <= maxLag && norm[lag + 1] < norm[lag]) {
          lag++;
        }
        best = lag;
        break;
      }
    }
    if (best == null) continue;
    // Parabolic interpolation around the dip.
    var lag = best.toDouble();
    if (best > minLag && best < maxLag) {
      final a = norm[best - 1], b = norm[best], c = norm[best + 1];
      final denominator = a - 2 * b + c;
      if (denominator != 0) lag += 0.5 * (a - c) / denominator;
    }
    final hz = _rate / lag;
    midi[f] = 69 + 12 * math.log(hz / 440) / math.ln2;
  }

  // A frame an octave away from the singing around it (half a second each
  // way) is the detector taking an overtone or a subharmonic: move it back.
  final fixed = List<double?>.of(midi);
  for (var f = 0; f < frames; f++) {
    final v = midi[f];
    if (v == null) continue;
    final around = <double>[
      for (var k = f - 50; k <= f + 50; k++)
        if (k >= 0 && k < frames && midi[k] != null) midi[k]!,
    ]..sort();
    final middle = around[around.length ~/ 2];
    if (v - middle > 9) fixed[f] = v - 12;
    if (middle - v > 9) fixed[f] = v + 12;
  }
  midi
    ..clear()
    ..addAll(fixed);

  // A 5-frame median over sung frames removes single-frame jumps.
  final out = List<int>.filled(frames, 0);
  for (var f = 0; f < frames; f++) {
    if (midi[f] == null) continue;
    final near = <double>[
      for (var k = f - 2; k <= f + 2; k++)
        if (k >= 0 && k < frames && midi[k] != null) midi[k]!,
    ]..sort();
    out[f] = (near[near.length ~/ 2] * 10).round();
  }
  var last = -1;
  for (var f = 0; f < frames; f++) {
    if (out[f] == 0) continue;
    final gap = f - last - 1;
    if (last >= 0 &&
        gap > 0 &&
        gap <= _bridgeFrames &&
        (out[f] - out[last]).abs() <= _bridgeSemitones * 10) {
      for (var k = last + 1; k < f; k++) {
        out[k] = out[last] + ((out[f] - out[last]) * (k - last) ~/ (f - last));
      }
    }
    last = f;
  }
  return out;
}

/// One bar: from [startMs] to [endMs] at [midi].
class Note {
  const Note(this.startMs, this.endMs, this.midi);
  final int startMs;
  final int endMs;
  final double midi;
}

/// The contour cut into notes: a new note where the pitch leaves the
/// current one's middle for a few frames, or where singing stops.
List<Note> notesOf(List<int> contour) {
  final notes = <Note>[];
  var start = -1;
  final values = <double>[];
  var away = 0;
  void close(int end) {
    if (start >= 0 && (end - start) * 10 >= _minNoteMs && values.isNotEmpty) {
      final sorted = [...values]..sort();
      final middle = sorted[sorted.length ~/ 2];
      notes.add(Note(start * 10, end * 10, (middle * 10).round() / 10));
    }
    start = -1;
    values.clear();
    away = 0;
  }

  for (var f = 0; f < contour.length; f++) {
    final v = contour[f];
    if (v == 0) {
      close(f);
      continue;
    }
    final pitch = v / 10;
    if (start < 0) {
      start = f;
      values.add(pitch);
      continue;
    }
    final sorted = [...values]..sort();
    final middle = sorted[sorted.length ~/ 2];
    if ((pitch - middle).abs() > _leaveSemitones) {
      away++;
      if (away >= _leaveFrames) {
        close(f - _leaveFrames + 1);
        start = f - _leaveFrames + 1;
        for (var k = start; k <= f; k++) {
          values.add(contour[k] / 10);
        }
      }
      continue;
    }
    away = 0;
    values.add(pitch);
  }
  close(contour.length);
  return notes;
}

/// Writes [mixPath] minus [voicePath] (44.1 kHz stereo float32) as a
/// 16-bit WAV at [wavPath].
void _writeMinus(String mixPath, String voicePath, String wavPath) {
  final mix = _readFloats(mixPath);
  final voice = _readFloats(voicePath);
  final n = math.min(mix.length, voice.length);
  final pcm = Int16List(n);
  for (var i = 0; i < n; i++) {
    final v = (mix[i] - voice[i]).clamp(-1.0, 1.0);
    pcm[i] = (v * 32767).round();
  }
  final header = ByteData(44);
  void ascii(int at, String text) {
    for (var i = 0; i < text.length; i++) {
      header.setUint8(at + i, text.codeUnitAt(i));
    }
  }

  const rate = 44100, channels = 2;
  final dataBytes = n * 2;
  ascii(0, 'RIFF');
  header.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little);
  header.setUint16(22, channels, Endian.little);
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate * channels * 2, Endian.little);
  header.setUint16(32, channels * 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  header.setUint32(40, dataBytes, Endian.little);
  final sink = File(wavPath).openSync(mode: FileMode.write)
    ..writeFromSync(header.buffer.asUint8List())
    ..writeFromSync(pcm.buffer.asUint8List());
  sink.closeSync();
  print('minus: ${(n / channels / rate).toStringAsFixed(1)} s');
}

/// Tones of known pitch, voice-like (harmonics with a strong second one,
/// 5 Hz vibrato of a third of a semitone, quiet noise), one second each:
/// prints what the contour finds for each.
void _selfTest() {
  const targets = [43.0, 48.0, 55.0, 62.0, 69.0, 76.0];
  final rnd = math.Random(7);
  final x = Float32List(_rate * (targets.length + 1));
  var phase = 0.0;
  for (var i = 0; i < targets.length * _rate; i++) {
    final t = i / _rate;
    final midi = targets[i ~/ _rate] + 0.33 * math.sin(2 * math.pi * 5 * t);
    final hz = 440 * math.pow(2, (midi - 69) / 12);
    phase += 2 * math.pi * hz / _rate;
    var v = 0.0;
    const amps = [0.6, 1.0, 0.5, 0.35, 0.2, 0.1];
    for (var h = 0; h < amps.length; h++) {
      v += amps[h] * math.sin((h + 1) * phase);
    }
    x[i] = (0.15 * v + 0.01 * (rnd.nextDouble() * 2 - 1)).toDouble();
  }
  final contour = pitchContour(x);
  for (var k = 0; k < targets.length; k++) {
    final values = [
      for (
        var f = k * 100 + 10;
        f < (k + 1) * 100 - 10 && f < contour.length;
        f++
      )
        if (contour[f] > 0) contour[f] / 10,
    ]..sort();
    final found = values.isEmpty ? null : values[values.length ~/ 2];
    print('target ${targets[k]}: found $found, sung ${values.length} of 80');
  }
}
