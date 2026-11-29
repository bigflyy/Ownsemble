// "Fit to this recording" (plan 10 G1/G2): timed lyric lines moved to
// where they are sung in one song file, in a background isolate.
//
// The steps: libmpv decodes the file to 16 kHz mono (audio_decode.dart),
// the MMS_FA int8 model gives letter probabilities through ONNX Runtime
// (emission_model.dart), forced alignment places the lines and the G0b
// formula says which placements to trust (line_fit.dart). A 3-4 minute
// song takes about 20-30 s of 4 CPU threads and up to 1.4 GB of memory,
// all freed when the isolate ends.
//
// The model's output for a recording can be kept in a small cache file
// (about 1.3 MB for 4 minutes): fitting other lyrics to the same recording
// then takes well under a second and needs neither the decoder nor the
// model.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'audio_decode.dart';
import 'ctc_align.dart';
import 'emission_model.dart';
import 'line_fit.dart';
import 'lyrics.dart';
import 'onnx_runtime.dart';

/// Where the native parts and the model are.
class FitTools {
  const FitTools({
    required this.onnxRuntimePath,
    required this.modelPath,
    required this.mpvPath,
    required this.tempDir,
    this.threads = 4,
  });

  final String onnxRuntimePath;
  final String modelPath;
  final String mpvPath;
  final String tempDir;
  final int threads;
}

/// A line's new start, as the fit found it.
class FitLine {
  const FitLine(this.startMs, {required this.sure, this.endMs, this.words});

  final int startMs;

  /// Where the aligner placed the line's last letter's end (plain words
  /// only: a blank line after it starts there).
  final int? endMs;

  /// Whether the aligner's own placement was trusted; otherwise the start
  /// is the lyrics' moved by the shift of the sure lines around it.
  final bool sure;

  /// Where each space-separated word of the line is sung, as the aligner
  /// placed it (plan 10 J4); null for a line that is not [sure] (its words
  /// were placed wrong) or whose words did not line up.
  final List<WordTime?>? words;
}

/// What fitting gave for one song and one set of lyrics.
class RecordingFit {
  const RecordingFit({
    required this.lines,
    required this.sureShare,
    required this.audioSeconds,
    required this.elapsedMs,
    this.plain = false,
    this.shuffleGain,
    this.timedSureShare,
  });

  /// By index into the lyrics' lines; lines without a start or words are
  /// missing.
  final Map<int, FitLine> lines;

  /// The share of placed lines that are sure.
  final double sureShare;
  final double audioSeconds;
  final int elapsedMs;

  /// Whether plain words (no times of their own) were fitted (H2).
  final bool plain;

  /// Plain words only: how much better the words score in their own order
  /// than shuffled (line_fit.dart shuffleGain); null when that cannot be
  /// told (too few different lines).
  final double? shuffleGain;

  /// Lyrics partly without times only (plan 10 K2): the share of the timed
  /// lines that are sure. The timed lines' formula (G0b) is the one whose
  /// verdict was measured on timed lyrics; the new lines' (H1) needs the
  /// shuffled-order check that a fit of timed lines does not make.
  final double? timedSureShare;

  /// Plain words whose fit cannot be checked: too few different lines.
  bool get undecided => plain && shuffleGain == null;

  /// Whether the lyrics seem to belong to this recording (G0b: when under
  /// half the lines are sure, most placements were wrong). Plain words
  /// must also beat their own shuffled order (H1: the sure share alone
  /// lets words of another song through). Lyrics partly without times
  /// need half of their timed lines sure too.
  bool get fits =>
      sureShare >= 0.5 &&
      (timedSureShare == null || timedSureShare! >= 0.5) &&
      (!plain || (shuffleGain != null && shuffleGain! >= plainGainAt));
}

/// Thrown when the lines cannot be fitted (no timed lines with letters the
/// aligner knows, or not enough audio for them).
class FitError implements Exception {
  const FitError(this.message);
  final String message;

  @override
  String toString() => 'FitError: $message';
}

/// Fits [lines] to the song at [audioPath], in a background isolate.
/// [onProgress] hears the model's chunks done out of all.
/// With [emissionCachePath] the model's output is read from that file when
/// it was made for this audio file, and written there otherwise.
Future<RecordingFit> fitToRecording(
  String audioPath,
  List<LyricLine> lines,
  FitTools tools, {
  void Function(int done, int total)? onProgress,
  String? emissionCachePath,
}) async {
  final progress = ReceivePort();
  final listening = progress.listen((message) {
    if (message case [final int done, final int total]) {
      onProgress?.call(done, total);
    }
  });
  final plain = fitInputOf(lines);
  try {
    return await _fitInIsolate(
      audioPath,
      plain,
      tools,
      progress.sendPort,
      emissionCachePath,
    );
  } finally {
    await listening.cancel();
    progress.close();
  }
}

/// Starts the background isolate. A function of its own on purpose: a
/// closure shares its enclosing scope's captured variables, and in
/// [fitToRecording] those include [onProgress], which holds the app's
/// objects; an isolate cannot be sent those (real check fit-45a: an
/// ArgumentError, "object is unsendable"). Here the closure holds only
/// the fit's own data.
Future<RecordingFit> _fitInIsolate(
  String audioPath,
  List<({int? startMs, int? endMs, String text})> lines,
  FitTools tools,
  SendPort port,
  String? emissionCachePath,
) => Isolate.run(
  () => fitNow(
    audioPath,
    lines,
    tools,
    onChunk: (done, total) => port.send([done, total]),
    emissionCachePath: emissionCachePath,
  ),
  debugName: 'lyrics fit',
);

/// What a fit aligns of [lines]: for timed lyrics the sung lines
/// (line_fit.dart sungLines); for plain words (no line has a time, H2)
/// the words of each sung line by its place in [lines], without section
/// headers and repeat marks. Null when there is too little to fit: fewer
/// than 3 lines, under 80% of the letters readable by the aligner (the
/// research skipped those lyrics), or plain words with fewer than 3
/// different lines (their check cannot tell: line_fit.dart shuffleGain).
///
/// Lyrics partly without times (an edit, plan 10 K2): the sung lines
/// without a time go in [untimed], by their place in [lines], read as
/// plain words are, and the fit places them among the timed ones. With
/// fewer than 3 timed sung lines, or fewer timed ones than new ones, the
/// times say too little: the whole edit is fitted as plain words (unless
/// plain words cannot be checked and 3 or more lines are timed).
({
  bool plain,
  List<SungLine> sung,
  Map<int, String> plainTexts,
  Map<int, String> untimed,
})?
fitTextsOf(List<({int? startMs, int? endMs, String text})> lines) {
  // Every line that may be sung, by its place in [lines].
  bool maySing(int i) =>
      lines[i].text.trim().isNotEmpty && !isUnsungLine(lines[i].text);
  final anyTimed = lines.any((line) => line.startMs != null);
  final newLines = <int, String>{
    if (anyTimed)
      for (var i = 0; i < lines.length; i++)
        if (lines[i].startMs == null && maySing(i)) i: sungText(lines[i].text),
  };
  final timed = anyTimed ? sungLines(lines) : const <SungLine>[];
  ({
    bool plain,
    List<SungLine> sung,
    Map<int, String> plainTexts,
    Map<int, String> untimed,
  })?
  build(bool plain) {
    final sung = plain ? const <SungLine>[] : timed;
    // Plain words: every line that may be sung, readable or not, counts for
    // the readable share; only the readable ones are aligned (Codex review:
    // lines the aligner cannot read at all were left out of the share). The
    // same goes for the new lines of a mixed edit.
    final candidates = plain
        ? <int, String>{
            for (var i = 0; i < lines.length; i++)
              if (maySing(i)) i: sungText(lines[i].text),
          }
        : newLines;
    final readable = <int, String>{
      for (final MapEntry(:key, :value) in candidates.entries)
        if (romanize(value).words.isNotEmpty) key: value,
    };
    var letters = 0;
    var kept = 0;
    for (final text in [...candidates.values, ...sung.map((l) => l.text)]) {
      final r = romanize(text);
      letters += r.letters;
      kept += r.kept;
    }
    final count = plain ? readable.length : sung.length + readable.length;
    if (count < 3 || letters == 0 || kept / letters < 0.8) return null;
    if (plain && readable.values.toSet().length < 3) return null;
    return (
      plain: plain,
      sung: sung,
      plainTexts: plain ? readable : const <int, String>{},
      untimed: plain ? const <int, String>{} : readable,
    );
  }

  if (!anyTimed) return build(true);
  final asPlain =
      newLines.isNotEmpty &&
      (timed.length < 3 || timed.length < newLines.length);
  if (!asPlain) return build(false);
  // Plain words that cannot be checked (too few different lines: a chorus
  // over and over) are fitted among their 3 or more timed lines instead
  // (Codex review of K2).
  return build(true) ?? (timed.length >= 3 ? build(false) : null);
}

/// Whether [lines] can be fitted at all ([fitTextsOf]), so no model is
/// downloaded for lyrics the fit cannot read (Codex review of H2).
bool canFitLines(List<LyricLine> lines) =>
    fitTextsOf(fitInputOf(lines)) != null;

/// [lines] as the fit reads them. A row of an edit shown without a usable
/// time of its own ([LyricLine.passed]: typed and not timed, or earlier
/// than the line above; [LyricLine.label]: an untimed header) carries the
/// start of the line above only to be passed over; the fit reads it as a
/// line without a time (plan 10 K2).
List<({int? startMs, int? endMs, String text})> fitInputOf(
  List<LyricLine> lines,
) => [
  for (final line in lines)
    (
      startMs: line.passed || line.label ? null : line.startMs,
      endMs: line.passed || line.label ? null : line.endMs,
      text: line.text,
    ),
];

/// [fitToRecording]'s work, on the calling isolate (blocks it).
RecordingFit fitNow(
  String audioPath,
  List<({int? startMs, int? endMs, String text})> lines,
  FitTools tools, {
  void Function(int done, int total)? onChunk,
  String? emissionCachePath,
}) {
  final clock = Stopwatch()..start();
  final texts = fitTextsOf(lines);
  if (texts == null) {
    throw const FitError('these lyrics have too few lines or letters to fit');
  }
  final (:plain, :sung, :plainTexts, :untimed) = texts;
  final audioBytes = File(audioPath).lengthSync();
  var cached = emissionCachePath == null
      ? null
      : readEmissionCache(emissionCachePath, audioBytes);
  if (cached == null) {
    final samples = decodeForModel(tools.mpvPath, audioPath, tools.tempDir);
    final session = OnnxRuntime.load(tools.onnxRuntimePath)
        .open(tools.modelPath, threads: tools.threads);
    try {
      cached = (
        emission: modelEmission(session, samples, onChunk: onChunk),
        seconds: samples.length / modelSampleRate,
      );
    } finally {
      session.close();
    }
    if (emissionCachePath != null) {
      writeEmissionCache(emissionCachePath, audioBytes, cached);
    }
  } else {
    onChunk?.call(1, 1);
  }
  final (:emission, :seconds) = cached;
  if (plain) {
    return _fitPlain(
      plainTexts,
      emission,
      seconds,
      clock,
      lineTexts: {for (final i in plainTexts.keys) i: lines[i].text},
    );
  }
  if (untimed.isNotEmpty) {
    return _fitMixed(
      sung,
      untimed,
      emission,
      seconds,
      clock,
      lineTexts: {for (final i in untimed.keys) i: lines[i].text},
    );
  }
  final List<FittedLine> fitted;
  try {
    fitted = fitLines(emission, sung, seconds / emission.frames);
  } on AlignmentTooLong {
    throw const FitError('the lyrics are longer than the recording allows');
  }
  if (fitted.isEmpty) throw const FitError('no line could be placed');
  final starts = fittedStarts(fitted);
  var sure = 0;
  final result = <int, FitLine>{};
  for (var k = 0; k < fitted.length; k++) {
    final isSure = fitted[k].sure >= sureAt;
    if (isSure) sure++;
    final line = sung[fitted[k].index];
    result[line.lineIndex] = FitLine(
      (starts[k] * 1000).round(),
      sure: isSure,
      words: isSure
          ? wordTimesOnText(line.text, line.text, fitted[k].wordSpans)
          : null,
    );
  }
  return RecordingFit(
    lines: result,
    sureShare: sure / fitted.length,
    audioSeconds: seconds,
    elapsedMs: clock.elapsedMilliseconds,
  );
}

/// [fitNow] for plain words: every line placed keeps the aligner's start
/// (H1: moving unsure lines by their neighbours gains nothing), and the
/// verdict needs the shuffled-order check too.
RecordingFit _fitPlain(
  Map<int, String> texts,
  Emission emission,
  double seconds,
  Stopwatch clock, {
  Map<int, String> lineTexts = const {},
}) {
  final indexes = texts.keys.toList();
  final words = texts.values.toList();
  final List<PlainFittedLine> fitted;
  final double? gain;
  try {
    fitted = fitPlainLines(emission, words, seconds / emission.frames);
    gain = shuffleGain(emission, words, fitted, seed: plainSeedOf(words));
  } on AlignmentTooLong {
    throw const FitError('the lyrics are longer than the recording allows');
  }
  if (fitted.isEmpty) throw const FitError('no line could be placed');
  var sure = 0;
  final result = <int, FitLine>{};
  for (final line in fitted) {
    final isSure = line.sure >= sureAt;
    if (isSure) sure++;
    final index = indexes[line.index];
    result[index] = FitLine(
      (line.start * 1000).round(),
      endMs: (line.end * 1000).round(),
      sure: isSure,
      words: isSure
          ? wordTimesOnText(
              lineTexts[index] ?? words[line.index],
              words[line.index],
              line.wordSpans,
            )
          : null,
    );
  }
  return RecordingFit(
    lines: result,
    sureShare: sure / fitted.length,
    audioSeconds: seconds,
    elapsedMs: clock.elapsedMilliseconds,
    plain: true,
    shuffleGain: gain,
  );
}

/// [fitNow] for lyrics partly without times (plan 10 K2): the timed lines
/// [sung] and the new lines [untimed] (by line index, the words to align)
/// are placed in one alignment, in lyrics order, so the new lines' words
/// are not pulled onto the timed lines' audio. The timed lines get the
/// timed fit's signals (G0b) among themselves, as a fully timed fit gives
/// them, and their starts as [fittedStarts] moves them. A new line keeps
/// the aligner's start with the plain-words signals (H1) over all lines
/// placed, when it lies between the final starts of the timed lines
/// around it; otherwise the new lines of that stretch are spread evenly
/// between those starts and are not sure. [lineTexts] are the new lines
/// as shown, for their word times.
RecordingFit _fitMixed(
  List<SungLine> sung,
  Map<int, String> untimed,
  Emission emission,
  double seconds,
  Stopwatch clock, {
  Map<int, String> lineTexts = const {},
}) {
  // Every line to place, in lyrics order: k is its place in [sung], or
  // null for a new line.
  final order = <({int index, int? k, String text})>[
    for (var k = 0; k < sung.length; k++)
      (index: sung[k].lineIndex, k: k, text: sung[k].text),
    for (final MapEntry(:key, :value) in untimed.entries)
      (index: key, k: null, text: value),
  ]..sort((a, b) => a.index.compareTo(b.index));
  final texts = [for (final line in order) line.text];
  final words = [for (final text in texts) romanize(text).words];
  final secondsPerFrame = seconds / emission.frames;
  final List<List<PlacedWord>?> plain;
  final List<List<PlacedWord>?> starred;
  try {
    plain = alignLines(emission, words);
    starred = alignLines(emission, words, star: true);
  } on AlignmentTooLong {
    throw const FitError('the lyrics are longer than the recording allows');
  }
  // [sung] is in lyrics order, so its lines come in [order] in turn.
  final timedAt = [
    for (var p = 0; p < order.length; p++)
      if (order[p].k != null) p,
  ];
  final timed = fittedFromPlaced(
    sung,
    [for (final p in timedAt) plain[p]],
    [for (final p in timedAt) starred[p]],
    secondsPerFrame,
  );
  if (timed.isEmpty) throw const FitError('no line could be placed');
  final starts = fittedStarts(timed);
  final result = <int, FitLine>{};
  var timedSure = 0;
  for (var j = 0; j < timed.length; j++) {
    final isSure = timed[j].sure >= sureAt;
    if (isSure) timedSure++;
    final line = sung[timed[j].index];
    result[line.lineIndex] = FitLine(
      (starts[j] * 1000).round(),
      sure: isSure,
      words: isSure
          ? wordTimesOnText(line.text, line.text, timed[j].wordSpans)
          : null,
    );
  }
  // The new lines' signals come from every line placed: the pace and the
  // rate of singing are the song's, timed lines or not.
  final placedNew = {
    for (final line in plainFittedFromPlaced(
      texts,
      plain,
      starred,
      secondsPerFrame,
    ))
      if (order[line.index].k == null) line.index: line,
  };
  // The new lines between two timed lines placed (or the song's start or
  // end), stretch by stretch.
  var newSure = 0;
  var stretch = <int>[]; // places in [order]
  int? lowMs; // the final start of the timed line before the stretch
  void endStretch(int? highMs) {
    final lines = [
      for (final p in stretch)
        if (placedNew[p] != null) placedNew[p]!,
    ];
    final low = lowMs ?? 0;
    final high = highMs ?? (seconds * 1000).round();
    bool between(PlainFittedLine line) {
      final ms = (line.start * 1000).round();
      return (lowMs == null ? ms >= 0 : ms > low) &&
          (highMs == null ? ms <= high : ms < high);
    }

    final kept = lines.every(between);
    for (var n = 0; n < lines.length; n++) {
      final line = lines[n];
      final index = order[line.index].index;
      if (!kept) {
        // Spread evenly, so the lines stay in order and none is hidden.
        result[index] = FitLine(
          low + ((high - low) * (n + 1) / (lines.length + 1)).round(),
          sure: false,
        );
        continue;
      }
      final isSure = line.sure >= sureAt;
      if (isSure) newSure++;
      result[index] = FitLine(
        (line.start * 1000).round(),
        endMs: (line.end * 1000).round(),
        sure: isSure,
        words: isSure
            ? wordTimesOnText(
                lineTexts[index] ?? texts[line.index],
                texts[line.index],
                line.wordSpans,
              )
            : null,
      );
    }
    stretch = [];
  }

  for (var p = 0; p < order.length; p++) {
    if (order[p].k == null) {
      stretch.add(p);
      continue;
    }
    final placed = result[order[p].index];
    if (placed == null) continue; // a timed line without letters to place
    endStretch(placed.startMs);
    lowMs = placed.startMs;
  }
  endStretch(null);
  final placedCount = timed.length + placedNew.length;
  return RecordingFit(
    lines: result,
    sureShare: (timedSure + newSure) / placedCount,
    audioSeconds: seconds,
    elapsedMs: clock.elapsedMilliseconds,
    timedSureShare: timedSure / timed.length,
  );
}

/// The cache file name for an upload's key: no path characters, and the
/// key itself (an account and song id) not spelled out on disk.
String fitCacheName(String key) =>
    sha256.convert(utf8.encode(key)).toString().substring(0, 24);

/// The first bytes of an emission cache file, and its layout's version.
const _cacheMagic = 0x4D45574F; // "OWEM"
const _cacheVersion = 1;
const _cacheHeaderBytes = 32;

/// The model's output kept in [path] for an audio file of [audioBytes]
/// bytes; null when the file is missing, unreadable or made for another
/// file.
({Emission emission, double seconds})? readEmissionCache(
  String path,
  int audioBytes,
) {
  try {
    final bytes = File(path).readAsBytesSync();
    if (bytes.length < _cacheHeaderBytes) return null;
    final head = ByteData.sublistView(bytes, 0, _cacheHeaderBytes);
    if (head.getUint32(0, Endian.little) != _cacheMagic ||
        head.getUint32(4, Endian.little) != _cacheVersion ||
        head.getInt64(8, Endian.little) != audioBytes) {
      return null;
    }
    final columns = head.getUint32(16, Endian.little);
    final frames = head.getUint32(20, Endian.little);
    final seconds = head.getFloat64(24, Endian.little);
    if (columns == 0 ||
        bytes.length != _cacheHeaderBytes + columns * frames * 4) {
      return null;
    }
    // Copied, so the floats start on a 4-byte boundary.
    final values = Float32List(columns * frames);
    values.buffer.asUint8List().setAll(
      0,
      Uint8List.sublistView(bytes, _cacheHeaderBytes),
    );
    return (emission: Emission(values, columns), seconds: seconds);
  } on FileSystemException {
    return null;
  }
}

/// Keeps [cached] in [path] for an audio file of [audioBytes] bytes. A
/// failure to write only loses the cache.
void writeEmissionCache(
  String path,
  int audioBytes,
  ({Emission emission, double seconds}) cached,
) {
  final (:emission, :seconds) = cached;
  final head = ByteData(_cacheHeaderBytes)
    ..setUint32(0, _cacheMagic, Endian.little)
    ..setUint32(4, _cacheVersion, Endian.little)
    ..setInt64(8, audioBytes, Endian.little)
    ..setUint32(16, emission.columns, Endian.little)
    ..setUint32(20, emission.frames, Endian.little)
    ..setFloat64(24, seconds, Endian.little);
  final file = File(path);
  final part = File('$path.part');
  try {
    file.parent.createSync(recursive: true);
    final out = part.openSync(mode: FileMode.write);
    try {
      out
        ..writeFromSync(head.buffer.asUint8List())
        ..writeFromSync(Uint8List.sublistView(emission.values))
        ..flushSync();
    } finally {
      out.closeSync();
    }
    part.renameSync(path);
  } on FileSystemException {
    // Only the cache is lost.
  }
}
