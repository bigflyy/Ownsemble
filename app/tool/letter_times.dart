// Plan 21 A1: letter times for the letter-level lyrics test.
//
//   dart run tool/letter_times.dart DATA_DIR --list
//   dart run tool/letter_times.dart DATA_DIR --out OUT_DIR REF [REF ...]
//       [--vocals DIR] [--add DIR]
//
// DATA_DIR is a test data folder whose songs were fitted ("Fit to this
// recording"): its library.db, cache/*.mp3 and fit-cache/*.emission (the
// model's cached output, matched to a file by the file's size). For each
// song with a fit of timed lyrics, the lines are aligned as the fit aligns
// them (line_fit.dart alignLines), but every letter is kept, mapped back to
// the letters on screen, and given a start and three ends:
//   tight  the frames the model itself gave the letter;
//   gap    until the next letter starts (a word's last letter at most
//          [_wordEndCapMs] past its own frames);
//   voiced past its own frames while the singing voice stays loud (the
//          separated vocals, --vocals DIR with REF.vocals16.f32 as "Hear
//          the words" keeps them: 16 kHz mono), never into the next letter.
//          (A first try used the model's own output; it cannot tell a held
//          sound from a pause: after a letter it says "blank" at 95-100%
//          either way, see --probe.)
// --add DIR also takes the songs tool/letters_fetch.dart wrote there.
// --list prints numbers per song (no lyric text); --out writes
// OUT_DIR/songs.js (the page's data) and a copy of each song's audio. The
// output holds lyrics and VK audio: it stays on this PC.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ownsemble/lyrics/ctc_align.dart';
import 'package:ownsemble/lyrics/line_fit.dart';
import 'package:ownsemble/lyrics/lyrics.dart';
import 'package:ownsemble/lyrics/recording_fit.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

/// A word's last letter is held at most this long past its own frames in
/// the "gap" reading (a longer gap is more likely a pause than a held
/// sound).
const _wordEndCapMs = 1500;

/// The "voiced" reading: a frame is sung when its vocals are at most this
/// many dB below the song's loud singing (the 90th percentile of its
/// frames), and up to [_voicedMisses] quiet frames in between are passed
/// over.
const _voicedBelowDb = 18.0;
const _voicedMisses = 2;

/// A letter is held at most this long (first run: a line's last letter ran
/// on for up to 18 s through backing vocals before the next line).
const _voicedCapMs = 4000;

/// The aligner letters that can be held: vowels and sonorants.
const _holdable = {'a', 'e', 'i', 'o', 'u', 'y', 'l', 'm', 'n', 'r', 'w'};

/// Where the separated vocals are (--vocals DIR), or null.
String? _vocalsDir;

/// Per song: each frame's vocals loudness (dB) and the sung threshold.
final _loudness = <String, ({Float64List db, double sungAt})?>{};

/// Cyrillic to the aligner's Latin letters, as line_fit.dart romanizes.
const _cyrillic = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'yo', //
  'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y', 'к': 'k', 'л': 'l', 'м': 'm',
  'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u',
  'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'sch',
  'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
  'і': 'i', 'ї': 'yi', 'є': 'ye', 'ґ': 'g',
};

/// The aligner letters one character on screen stands for ('' for none).
String _pieceOf(String char) {
  final lower = char.toLowerCase();
  final rune = lower.runes.first;
  if (rune >= 0x61 && rune <= 0x7a) return lower;
  if (lower == "'" || lower == '’') return "'";
  return _cyrillic[lower] ?? '';
}

/// One aligned letter of a line, in frames, with its column.
class _Letter {
  _Letter(this.column, this.start, this.end, this.score);
  final int column;
  final int start;
  final int end;
  final double score;

  /// Frames: the start of the next aligned letter (same line), or null.
  int? nextStart;
  bool wordEnd = false;
}

/// One song ready to align.
class _Song {
  _Song(
    this.ref,
    this.source,
    this.sure,
    this.audio,
    this.emission,
    this.seconds,
    this.lines,
    this.title,
    this.artist,
  );
  final String ref;
  final String source;
  final double sure;
  final File audio;
  final Emission emission;
  final double seconds;
  final List<LyricLine> lines;
  final String title;
  final String artist;
}

Future<void> main(List<String> arguments) async {
  var args = arguments;
  if (args.length < 2) {
    print('usage: letter_times.dart DATA_DIR --list | --out OUT_DIR REF...');
    exit(2);
  }
  args = [...args];
  final v = args.indexOf('--vocals');
  if (v >= 0) {
    _vocalsDir = args[v + 1];
    args.removeRange(v, v + 2);
  }
  final a = args.indexOf('--add');
  String? added;
  if (a >= 0) {
    added = args[a + 1];
    args.removeRange(a, a + 2);
  }
  final data = args[0];
  final songs = [..._songsOf(data), if (added != null) ..._addedSongs(added)];
  if (args[1] == '--probe') {
    _probe(songs.firstWhere((s) => s.ref == args[2]));
    return;
  }
  if (args[1] == '--list') {
    for (final song in songs) {
      _list(song);
    }
    return;
  }
  if (args[1] != '--out' || args.length < 4) exit(2);
  final out = Directory(args[2])..createSync(recursive: true);
  final wanted = args.sublist(3);
  final page = <Object>[];
  for (final ref in wanted) {
    final song = songs.where((s) => s.ref == ref).firstOrNull;
    if (song == null) {
      print('$ref: no fitted song with cached output');
      continue;
    }
    final audioName = 'song-${page.length + 1}.mp3';
    song.audio.copySync(p.join(out.path, audioName));
    page.add(_songJson(song, audioName));
    print('$ref: written as $audioName');
  }
  File(p.join(out.path, 'songs.js')).writeAsStringSync(
    'window.SONGS = ${const JsonEncoder.withIndent(' ').convert(page)};\n',
  );
}

/// The songs tool/letters_fetch.dart wrote into [dir] (REF.json,
/// vk_REF.mp3 and REF.emission), for songs outside the data folder.
List<_Song> _addedSongs(String dir) {
  final songs = <_Song>[];
  for (final info in Directory(dir).listSync().whereType<File>()) {
    if (!info.path.endsWith('.json')) continue;
    final ref = p.basenameWithoutExtension(info.path);
    final audio = File(p.join(dir, 'vk_$ref.mp3'));
    final emission = p.join(dir, '$ref.emission');
    if (!audio.existsSync() || !File(emission).existsSync()) continue;
    final cached = readEmissionCache(emission, audio.lengthSync());
    if (cached == null) continue;
    final json = jsonDecode(info.readAsStringSync()) as Map<String, dynamic>;
    songs.add(
      _Song(
        ref,
        json['source'] as String,
        (json['sure'] as num? ?? 0).toDouble(),
        audio,
        cached.emission,
        cached.seconds,
        Lyrics.linesFromJson(json['lines'] as String),
        json['title'] as String,
        json['artist'] as String,
      ),
    );
  }
  return songs;
}

/// Every song of [data] with a stored file, its cached model output and a
/// fit of timed lyrics from the `lyrics` table (best sure share first).
List<_Song> _songsOf(String data) {
  final db = sqlite3.open(p.join(data, 'library.db'), mode: OpenMode.readOnly);
  final emissions = Directory(p.join(data, 'fit-cache'))
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.emission'))
      .toList();
  final songs = <_Song>[];
  for (final audio in Directory(
    p.join(data, 'cache'),
  ).listSync().whereType<File>()) {
    final name = p.basenameWithoutExtension(audio.path);
    if (!name.startsWith('vk_')) continue;
    final ref = name.substring(3);
    final bytes = audio.lengthSync();
    ({Emission emission, double seconds})? cached;
    for (final file in emissions) {
      cached = readEmissionCache(file.path, bytes);
      if (cached != null) break;
    }
    if (cached == null) continue;
    final fits = db.select(
      'SELECT f.source, f.sure_share, l.body FROM lyrics_fits f '
      'JOIN lyrics l ON l.source = f.source AND l.ref = f.ref '
      'WHERE f.ref = ? AND l.found = 1 AND l.timed = 1 '
      'ORDER BY f.sure_share DESC',
      [ref],
    );
    if (fits.isEmpty) continue;
    final track = db.select(
      'SELECT artist, title FROM tracks WHERE source_key = ?',
      [ref],
    );
    final row = fits.first;
    songs.add(
      _Song(
        ref,
        row['source'] as String,
        (row['sure_share'] as num).toDouble(),
        audio,
        cached.emission,
        cached.seconds,
        Lyrics.linesFromJson(row['body'] as String),
        track.isEmpty ? ref : track.first['title'] as String,
        track.isEmpty ? '' : track.first['artist'] as String,
      ),
    );
  }
  db.close();
  return songs;
}

/// The song's sung lines, the fit's verdict per line, and each line's
/// aligned letters grouped by aligner word.
({
  List<SungLine> sung,
  List<FittedLine> fitted,
  List<List<List<_Letter>>?> letters,
  double secondsPerFrame,
})?
_align(_Song song) {
  final texts = fitTextsOf(fitInputOf(song.lines));
  if (texts == null || texts.plain || texts.untimed.isNotEmpty) return null;
  final sung = texts.sung;
  final emission = song.emission;
  final secondsPerFrame = song.seconds / emission.frames;
  final words = [for (final line in sung) romanize(line.text).words];
  final fitted = fitLines(emission, sung, secondsPerFrame);
  // The same alignment alignLines makes (no "*"), letters kept.
  final targets = <int>[];
  final owner = <(int, int)>[];
  for (var line = 0; line < words.length; line++) {
    for (var w = 0; w < words[line].length; w++) {
      for (final rune in words[line][w].runes) {
        targets.add(mmsLabels.indexOf(String.fromCharCode(rune)));
        owner.add((line, w));
      }
    }
  }
  final spans = forcedAlign(emission, targets);
  final letters = List<List<List<_Letter>>?>.filled(sung.length, null);
  for (var k = 0; k < spans.length; k++) {
    final (line, w) = owner[k];
    final lineWords = letters[line] ??= [
      for (var i = 0; i < words[line].length; i++) <_Letter>[],
    ];
    lineWords[w].add(
      _Letter(spans[k].token, spans[k].start, spans[k].end, spans[k].score),
    );
  }
  // The next letter is looked for across lines too, so a line's last
  // letter is never held into the next line (first page: a 4 s hold ran
  // on while the next line was already lit).
  final flat = [
    for (final line in letters)
      for (final word in line ?? const <List<_Letter>>[]) ...word,
  ];
  for (var i = 0; i + 1 < flat.length; i++) {
    flat[i].nextStart = flat[i + 1].start;
  }
  for (final line in letters) {
    for (final word in line ?? const <List<_Letter>>[]) {
      if (word.isNotEmpty) word.last.wordEnd = true;
    }
  }
  return (
    sung: sung,
    fitted: fitted,
    letters: letters,
    secondsPerFrame: secondsPerFrame,
  );
}

/// [song]'s vocals loudness per emission frame, or null without vocals.
({Float64List db, double sungAt})? _loudnessOf(_Song song) {
  if (_loudness.containsKey(song.ref)) return _loudness[song.ref];
  final file = _vocalsDir == null
      ? null
      : File(p.join(_vocalsDir!, '${song.ref}.vocals16.f32'));
  if (file == null || !file.existsSync()) return _loudness[song.ref] = null;
  final bytes = file.readAsBytesSync();
  final samples = Float32List.view(
    Uint8List.fromList(bytes).buffer,
    0,
    bytes.length ~/ 4,
  );
  final frames = song.emission.frames;
  final perFrame = samples.length / frames;
  final db = Float64List(frames);
  for (var t = 0; t < frames; t++) {
    final from = (t * perFrame).floor();
    final to = math.min(((t + 1) * perFrame).floor(), samples.length);
    var sum = 0.0;
    for (var i = from; i < to; i++) {
      sum += samples[i] * samples[i];
    }
    final rms = to > from ? math.sqrt(sum / (to - from)) : 0.0;
    db[t] = 20 * math.log(rms + 1e-9) / math.ln10;
  }
  final sorted = Float64List.fromList(db)..sort();
  final loud = sorted[(sorted.length * 0.9).floor()];
  return _loudness[song.ref] = (db: db, sungAt: loud - _voicedBelowDb);
}

/// Frames past [letter]'s own while the vocals stay sung, stopping at the
/// next letter; null without vocals.
int? _voicedEnd(_Song song, _Letter letter) {
  final loudness = _loudnessOf(song);
  if (loudness == null) return null;
  // Only a sound that can be held: a stop or a hiss followed by loud
  // vocals is the reverb left in the separated vocals or another voice
  // (first run: most held letters of song 141 were a word-final t or d).
  if (!_holdable.contains(mmsLabels[letter.column])) return letter.end;
  final spf = song.seconds / song.emission.frames;
  final stop = math.min(
    letter.nextStart ?? song.emission.frames,
    letter.start + (_voicedCapMs / 1000 / spf).round(),
  );
  var end = letter.end;
  var misses = 0;
  for (var t = letter.end; t < stop; t++) {
    if (loudness.db[t] >= loudness.sungAt) {
      end = t + 1;
      misses = 0;
    } else if (++misses > _voicedMisses) {
      break;
    }
  }
  return end;
}

int _gapEnd(_Letter letter, double secondsPerFrame) {
  final cap = letter.end + (_wordEndCapMs / 1000 / secondsPerFrame).round();
  final next = letter.nextStart;
  if (!letter.wordEnd) return next ?? letter.end;
  return math.min(next ?? cap, cap);
}

void _list(_Song song) {
  final aligned = _align(song);
  if (aligned == null) {
    print('${song.ref}: not a fit of timed lines only');
    return;
  }
  final spf = aligned.secondsPerFrame;
  var latin = 0;
  var cyrillic = 0;
  for (final line in aligned.sung) {
    for (final rune in line.text.runes) {
      if ((rune | 0x20) >= 0x61 && (rune | 0x20) <= 0x7a) latin++;
      if (rune >= 0x400 && rune <= 0x4ff) cyrillic++;
    }
  }
  var sureLines = 0;
  var held = 0;
  var voicedHeld = 0;
  var count = 0;
  final tight = <double>[];
  for (var i = 0; i < aligned.fitted.length; i++) {
    if (aligned.fitted[i].sure < sureAt) continue;
    sureLines++;
    for (final word in aligned.letters[aligned.fitted[i].index] ?? const []) {
      for (final letter in word) {
        count++;
        tight.add((letter.end - letter.start) * spf);
        if ((_gapEnd(letter, spf) - letter.start) * spf >= 0.6) held++;
        final voiced = _voicedEnd(song, letter);
        if (voiced != null && (voiced - letter.start) * spf >= 0.6) {
          voicedHeld++;
        }
      }
    }
  }
  tight.sort();
  final median = tight.isEmpty ? 0 : tight[tight.length ~/ 2];
  print(
    '${song.ref}: ${song.source}, sure ${song.sure.toStringAsFixed(2)}, '
    '${song.seconds.round()} s, lines ${aligned.sung.length} '
    '(sure $sureLines), letters $count, latin $latin cyrillic $cyrillic, '
    'tight median ${(median * 1000).round()} ms, '
    'held >= 0.6 s: gap $held voiced $voicedHeld',
  );
}

/// The page's data for one song: lines with their shown words, and each
/// shown letter with a start and its three ends (ms).
Map<String, Object?> _songJson(_Song song, String audioName) {
  final aligned = _align(song)!;
  final spf = aligned.secondsPerFrame;
  int ms(int frames) => (frames * spf * 1000).round();
  final fitOf = {for (final f in aligned.fitted) f.index: f};
  final lines = <Object>[];
  for (var i = 0; i < aligned.sung.length; i++) {
    final line = aligned.sung[i];
    final fit = fitOf[i];
    final sure = fit != null && fit.sure >= sureAt;
    final lineLetters = aligned.letters[i];
    final aligner = [for (final w in lineLetters ?? const <List<_Letter>>[]) w];
    final alignerWords = romanize(line.text).words;
    var k = 0;
    final shown = <Object>[];
    for (final word in lineWords(line.text)) {
      final own = romanize(word).words;
      var same =
          sure && own.isNotEmpty && k + own.length <= alignerWords.length;
      for (var j = 0; same && j < own.length; j++) {
        same = alignerWords[k + j] == own[j];
      }
      if (!same) {
        shown.add({'t': word});
        continue;
      }
      final flat = [for (var j = 0; j < own.length; j++) ...aligner[k + j]];
      final letters = own.join().split('');
      k += own.length;
      // Walk the characters, taking aligner letters as they match.
      var a = 0;
      final chars = <Map<String, Object?>>[];
      for (final char in word.split('')) {
        final piece = _pieceOf(char);
        final taken = <_Letter>[];
        for (final c in piece.split('')) {
          if (a < letters.length && letters[a] == c) {
            taken.add(flat[a]);
            a++;
          }
        }
        if (taken.isEmpty) {
          chars.add({'c': char});
          continue;
        }
        final last = taken.last;
        chars.add({
          'c': char,
          's': ms(taken.first.start),
          'tight': ms(last.end),
          'gap': ms(_gapEnd(last, spf)),
          'voiced': ms(_voicedEnd(song, last) ?? last.end),
        });
      }
      if (a != letters.length) {
        shown.add({'t': word});
        continue;
      }
      shown.add({
        't': word,
        's': ms(flat.first.start),
        'e': ms(flat.last.end),
        'chars': chars,
      });
    }
    // A line starts no later than its first lit letter.
    var start = ((sure ? fit.start : line.start) * 1000).round();
    for (final word in shown) {
      if (word case {'s': final int s}) {
        start = math.min(start, s);
        break;
      }
    }
    lines.add({
      's': start,
      'e': ((sure ? fit.start - line.start + line.end : line.end) * 1000)
          .round(),
      'sure': sure,
      'words': shown,
    });
  }
  return {
    'title': song.title,
    'artist': song.artist,
    'audio': audioName,
    'source': song.source,
    'lines': lines,
  };
}

/// Frame by frame inside the first in-word gaps of 0.5 s or more: the
/// blank's probability, the letter's own, and the top letter (Latin
/// letters only, no words).
void _probe(_Song song) {
  final aligned = _align(song)!;
  final e = song.emission;
  final spf = aligned.secondsPerFrame;
  double prob(int t, int c) => math.exp(e.values[t * e.columns + c]);
  var shown = 0;
  for (final line in aligned.letters) {
    for (final word in line ?? const <List<_Letter>>[]) {
      for (final letter in word) {
        final next = letter.nextStart;
        if (letter.wordEnd || next == null) continue;
        if ((next - letter.start) * spf < 0.5 || shown >= 6) continue;
        shown++;
        print(
          'letter ${mmsLabels[letter.column]} at '
          '${(letter.start * spf).toStringAsFixed(2)} s, next '
          '${((next - letter.start) * spf).toStringAsFixed(2)} s later',
        );
        final rows = <String>[];
        for (var t = letter.start; t < next; t++) {
          var top = 1;
          for (var c = 2; c < e.columns; c++) {
            if (prob(t, c) > prob(t, top)) top = c;
          }
          rows.add(
            '${mmsLabels[top]}${(prob(t, top) * 100).round()}'
            '/b${(prob(t, 0) * 100).round()}'
            '/o${(prob(t, letter.column) * 1000).round()}',
          );
        }
        print('  ${rows.join(' ')}');
      }
    }
  }
}
