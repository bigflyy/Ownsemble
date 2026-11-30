// Plan 11 E1: checks of the karaoke videos the Stage E live check made
// (integration_test/karaoke_checks_live_test.dart, its karaoke-checks.json).
//
// Run from app/ (a model run: through agg-queue):
//   dart run tool/karaoke_checks.dart --results FILE --videos DIR
//       --models DIR --out DIR [--gpu-onnx DLL] [--dml N] [--threads 8]
// --models holds the hear-words bundle (Kim Vocal 2); ffmpeg and ffprobe
// (a full build) come from PATH; libmpv and onnxruntime from the Release
// build.
//
// For each video:
// - length: the container's and each stream's duration against the song's
//   own decoded length (mpv, as the export decodes it), within 0.1 s;
// - the audio decodes with the app's mpv, and its decoded length matches;
// - voice left: Kim Vocal 2 on the video's audio; the voice's energy
//   against the whole sound in the sung parts, in dB. A video without the
//   voice must be at least 20 dB under the same shape's video with it;
// - fill timing: at each moment the live check listed (a word after a
//   pause, or a line's start), the first frame that changes after a quiet
//   stretch must be round(t * 30) +-1;
// - a sheet of three frames, 0.4 s into three line starts, to look at.
// Prints labels (export, shape, voice) and numbers only, never names.

// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ownsemble/lyrics/audio_decode.dart';
import 'package:ownsemble/lyrics/mdx_separator.dart';
import 'package:ownsemble/lyrics/model_bundle.dart';
import 'package:ownsemble/lyrics/stt_models.dart';
import 'package:ownsemble/lyrics/stt_worker.dart';
import 'package:ownsemble/lyrics/vocals_job.dart';
import 'package:path/path.dart' as p;

const fps = 30;

/// A pixel counts as changed when its grey level moves more than this.
const changedLevel = 24;

/// A frame counts as changed when this many pixels changed.
const changedPixels = 40;

Future<void> main(List<String> args) async {
  String? valueOf(String name) {
    final at = args.indexOf(name);
    return at >= 0 && at + 1 < args.length ? args[at + 1] : null;
  }

  final resultsPath = valueOf('--results');
  final videosDir = valueOf('--videos');
  final modelsDir = valueOf('--models');
  final outDir = valueOf('--out');
  if (resultsPath == null ||
      videosDir == null ||
      modelsDir == null ||
      outDir == null) {
    print('usage: --results FILE --videos DIR --models DIR --out DIR');
    exit(2);
  }
  final threads = int.tryParse(valueOf('--threads') ?? '') ?? 8;
  final gpuOnnx = valueOf('--gpu-onnx');
  final directMl = int.tryParse(valueOf('--dml') ?? '');
  final root = Directory(modelsDir);
  if (!bundleReady(root, hearWordsBundle)) {
    print('hear-words bundle not ready in $modelsDir');
    exit(1);
  }
  final modelPath = bundleFile(root, hearWordsBundle, 'Kim_Vocal_2.onnx').path;
  final release = p.join('build', 'windows', 'x64', 'runner', 'Release');
  final mpvPath = p.absolute(release, 'libmpv-2.dll');
  final onnxPath = p.absolute(release, 'onnxruntime.dll');
  final out = Directory(outDir)..createSync(recursive: true);
  final temp = Directory(p.join(outDir, 'tmp'))..createSync();

  final results =
      jsonDecode(File(resultsPath).readAsStringSync()) as Map<String, Object?>;
  final songs = results['songs'] as Map<String, Object?>;
  final made = [
    for (final row in results['made'] as List) row as Map<String, Object?>,
  ];

  // Each song's own length, decoded by mpv as the export decodes it.
  final songSeconds = <String, double>{};
  for (final MapEntry(:key, :value) in songs.entries) {
    final audio = (value as Map)['audio'] as String;
    final file = decodeToFile(
      mpvPath,
      audio,
      temp.path,
      sampleRate: 44100,
      channels: 2,
    );
    songSeconds[key] = file.lengthSync() / 8 / 44100;
    file.deleteSync();
    print('song $key: ${songSeconds[key]} s');
  }

  final worker = SttWorker(
    onnxRuntimePath: onnxPath,
    gpuOnnxRuntimePath: gpuOnnx == null ? null : p.absolute(gpuOnnx),
    log: (_) {},
  );
  final rows = <Map<String, Object?>>[];
  var failures = 0;
  void failed(String label, String why) {
    failures++;
    print('FAIL $label: $why');
  }

  try {
    for (final video in made) {
      final name = video['name'] as String;
      final path = p.join(videosDir, name);
      final vertical = name.contains(', vertical');
      final noVoice = name.contains('no voice');
      final songKey = video['song'] as String;
      final song = songs[songKey] as Map<String, Object?>;
      final label =
          '${video['export']} ${vertical ? 'vertical' : 'landscape'} '
          '${noVoice ? 'no-voice' : 'voice'}';
      final row = <String, Object?>{
        'label': label,
        'export': video['export'],
        'song': songKey,
        'vertical': vertical,
        'noVoice': noVoice,
      };
      final expected = songSeconds[songKey]!;
      row['songSeconds'] = expected;

      // 1. Lengths.
      final probe = Process.runSync('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'format=duration,start_time:stream=codec_type,codec_name,duration,'
            'width,height,r_frame_rate,sample_rate,channels,start_time',
        '-of',
        'json',
        path,
      ]);
      final info = jsonDecode('${probe.stdout}') as Map<String, Object?>;
      final format = info['format'] as Map<String, Object?>;
      final streams = [
        for (final s in info['streams'] as List) s as Map<String, Object?>,
      ];
      final lengths = <String, double>{
        'format': double.parse(format['duration'] as String),
        for (final s in streams)
          s['codec_type'] as String: double.parse(s['duration'] as String),
      };
      row['lengths'] = lengths;
      row['streams'] = [
        for (final s in streams)
          {
            for (final k in [
              'codec_name',
              'width',
              'height',
              'r_frame_rate',
              'sample_rate',
              'channels',
              'start_time',
            ])
              if (s[k] != null) k: s[k],
          },
      ];
      for (final MapEntry(:key, :value) in lengths.entries) {
        if ((value - expected).abs() > 0.1) {
          failed(label, '$key length $value s vs song $expected s');
        }
      }

      // 2 and 3. Decoded by mpv inside Kim Vocal 2's job, and the voice.
      final keep = p.join(out.path, label.replaceAll(' ', '_'));
      final task = worker.run(
        VocalsJob(
          audioPath: path,
          outPath: '$keep.vocals16.f32',
          modelPath: modelPath,
          mpvPath: mpvPath,
          tempDir: temp.path,
          threads: threads,
          directMlDevice: directMl,
          keepStereoAt: keep,
        ),
      );
      await task.result;
      final mix = _floats('$keep.mix.f32');
      final vocals = _floats('$keep.vocals.f32');
      final decoded = mix.length / 2 / 44100;
      row['decodedSeconds'] = decoded;
      if ((decoded - expected).abs() > 0.1) {
        failed(label, 'mpv decoded $decoded s vs song $expected s');
      }
      var peak = 0.0;
      for (final v in mix) {
        if (v.abs() > peak) peak = v.abs();
      }
      final scaleIn = peak > mdxPeakLimit ? mdxPeakLimit / peak : 1.0;
      var voice = 0.0, whole = 0.0;
      for (final part in song['sung'] as List) {
        final from = math.max(0, ((part as List)[0] as int) * 44100 ~/ 1000);
        final to = math.min(mix.length ~/ 2, (part[1] as int) * 44100 ~/ 1000);
        for (var i = 2 * from; i < 2 * to; i++) {
          voice += vocals[i] * vocals[i];
          whole += mix[i] * mix[i] * scaleIn * scaleIn;
        }
      }
      final voiceDb = 10 * math.log(voice / whole) / math.ln10;
      row['peak'] = peak;
      row['voiceDb'] = voiceDb;
      for (final f in [
        '$keep.mix.f32',
        '$keep.vocals.f32',
        '$keep.vocals16.f32',
      ]) {
        if (File(f).existsSync()) File(f).deleteSync();
      }

      // 4. Fill timing.
      final moments = [
        for (final m in song['moments'] as List) m as Map<String, Object?>,
      ];
      final width = vertical ? 1080 : 1920, height = vertical ? 1920 : 1080;
      final timing = _fillTiming(path, moments, width, height);
      row['fill'] = timing;
      final clear = timing.where((m) => m['quiet'] == true).toList();
      final off = clear.where((m) => m['ok'] != true).toList();
      for (final m in off) {
        failed(
          label,
          'fill at ${m['ms']} ms (${m['kind']}): first change at frame '
          '${m['first']}, expected ${m['expected']} +-1',
        );
      }
      if (clear.length < 3) {
        failed(label, 'only ${clear.length} clear fill moments');
      }

      // 5. The sheet of three line starts.
      final sung = song['sung'] as List;
      final picks = [
        for (final share in [0.25, 0.5, 0.75])
          (((sung[(share * (sung.length - 1)).round()] as List)[0] as int) +
                  400) *
              fps ~/
              1000,
      ];
      final sheet = p.join(out.path, '${label.replaceAll(' ', '_')}.png');
      final shot = Process.runSync('ffmpeg', [
        '-v',
        'error',
        '-y',
        '-i',
        path,
        '-vf',
        "select='${picks.map((n) => 'eq(n\\,$n)').join('+')}',"
            'scale=${vertical ? 360 : 640}:-1,tile=3x1',
        '-fps_mode',
        'passthrough',
        '-frames:v',
        '1',
        sheet,
      ]);
      if (shot.exitCode != 0) failed(label, 'sheet: ${shot.stderr}');
      row['sheetFrames'] = picks;

      print(
        '$label: lengths ${lengths.map((k, v) => MapEntry(k, v.toStringAsFixed(3)))}'
        ' song ${expected.toStringAsFixed(3)}, mpv ${decoded.toStringAsFixed(3)}'
        ', voice ${voiceDb.toStringAsFixed(1)} dB, fill ${clear.length - off.length}'
        '/${clear.length} clear on time (${timing.length - clear.length} not '
        'clear), first frames off by '
        '${[for (final m in clear) m['offBy']]}',
      );
      rows.add(row);
    }
  } finally {
    await worker.close();
  }

  // The voice taken out: each no-voice video against the same export's
  // and shape's video with the voice.
  final drops = <Map<String, Object?>>[];
  for (final row in rows.where((r) => r['noVoice'] == true)) {
    final withVoice = rows.where(
      (r) =>
          r['noVoice'] == false &&
          r['song'] == row['song'] &&
          r['vertical'] == row['vertical'],
    );
    if (withVoice.isEmpty) {
      print('${row['label']}: no video with the voice to compare');
      continue;
    }
    final drop =
        (row['voiceDb'] as double) - (withVoice.first['voiceDb'] as double);
    drops.add({'label': row['label'], 'dropDb': drop});
    print('${row['label']}: voice ${drop.toStringAsFixed(1)} dB vs with voice');
    if (drop > -20) failed('${row['label']}', 'voice only $drop dB lower');
  }

  temp.deleteSync(recursive: true);
  File(p.join(out.path, 'checks.json')).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'songSeconds': {
        for (final MapEntry(:key, :value) in songSeconds.entries) key: value,
      },
      'videos': rows,
      'voiceDrops': drops,
      'failures': failures,
    }),
  );
  print(failures == 0 ? 'ALL PASSED' : '$failures FAILED');
  exit(failures == 0 ? 0 : 1);
}

Float32List _floats(String path) {
  final bytes = File(path).readAsBytesSync();
  return Float32List.sublistView(bytes, 0, bytes.length ~/ 4 * 4);
}

/// For each moment: the frames from 9 before round(t * 30) to 3 after,
/// grey, compared each with the one before it. Quiet: no change from 2
/// frames after the last change on screen before it ('quietFromMs', at
/// most 8 frames back) up to 2 frames before, at least 2 frames; then the
/// first changed frame must be within 1 of round(t * 30).

/// The first frame of a moment's quiet stretch, or null when fewer than 2
/// frames are left for it.
int? _quietStart(Map<String, Object?> m, int n0) {
  final from = (((m['quietFromMs'] as int?) ?? 0) * fps / 1000).floor() + 2;
  final start = math.max(from, n0 - 8);
  return start <= n0 - 3 ? start : null;
}

List<Map<String, Object?>> _fillTiming(
  String video,
  List<Map<String, Object?>> moments,
  int width,
  int height,
) {
  final wanted = <int>{};
  for (final m in moments) {
    final n0 = ((m['ms'] as int) * fps / 1000).round();
    for (var n = n0 - 9; n <= n0 + 3; n++) {
      if (n >= 0) wanted.add(n);
    }
  }
  final order = wanted.toList()..sort();
  final select = order.map((n) => 'eq(n\\,$n)').join('+');
  final run = Process.runSync('ffmpeg', [
    '-v',
    'error',
    '-i',
    video,
    '-vf',
    "select='$select',format=gray",
    '-fps_mode',
    'passthrough',
    '-f',
    'rawvideo',
    'pipe:1',
  ], stdoutEncoding: null);
  final bytes = run.stdout as List<int>;
  final size = width * height;
  final frames = <int, Uint8List>{};
  final all = Uint8List.fromList(bytes);
  for (var i = 0; i < order.length && (i + 1) * size <= all.length; i++) {
    frames[order[i]] = Uint8List.sublistView(all, i * size, (i + 1) * size);
  }
  int? changed(int n) {
    final a = frames[n - 1], b = frames[n];
    if (a == null || b == null) return null;
    var count = 0;
    for (var i = 0; i < size; i++) {
      final d = a[i] - b[i];
      if (d > changedLevel || d < -changedLevel) count++;
    }
    return count;
  }

  return [
    for (final m in moments)
      () {
        final n0 = ((m['ms'] as int) * fps / 1000).round();
        final counts = {for (var n = n0 - 8; n <= n0 + 3; n++) n: changed(n)};
        final start = _quietStart(m, n0);
        final quiet =
            start != null &&
            [for (var n = start; n <= n0 - 2; n++) counts[n]]
                .every((c) => c != null && c < changedPixels);
        int? first;
        for (var n = n0 - 1; n <= n0 + 3; n++) {
          final c = counts[n];
          if (c != null && c >= changedPixels) {
            first = n;
            break;
          }
        }
        return {
          'ms': m['ms'],
          'kind': m['kind'],
          'expected': n0,
          'first': first,
          'offBy': first == null ? null : first - n0,
          'quiet': quiet,
          'ok': first != null && (first - n0).abs() <= 1,
          'quietFrom': start,
          'changed': [for (var n = n0 - 8; n <= n0 + 3; n++) counts[n]],
        };
      }(),
  ];
}
