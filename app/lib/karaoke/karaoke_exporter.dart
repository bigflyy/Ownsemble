/// Export a song as karaoke videos (plan 11 D1): the steps of one export
/// and how far they are, for the status bar.
///
/// The steps: the video maker is downloaded when missing (after the user
/// agreed, in the dialog); the song is saved when it only streams (the
/// step "Hear the words" uses); the version is checked again, since the
/// saved file must be the recording the lyrics were timed to; the song is
/// decoded to 44.1 kHz stereo floats and brought to one level; for each
/// chosen shape the background and the lines are written and ffmpeg makes
/// the video; each finished video is moved to Videos\Ownsemble whole.
///
/// One export at a time. Stop: a download or ffmpeg stops at once; saving
/// and decoding finish by themselves (seconds) and nothing after them runs.
/// Videos finished before the stop stay. The job folder goes in any case.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../library/track.dart';
import '../lyrics/audio_decode.dart' show DecodeError;
import '../lyrics/fit_model.dart'
    show DownloadStop, DownloadStopped, ModelDownloadError;
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_fitter.dart' show FitAudioError;
import '../lyrics/stt_worker.dart' show WorkerJobError;
import '../platform/work_rates.dart' show WorkKind;
import 'instrumental_job.dart' show VoiceRemover;
import 'karaoke_audio.dart';
import 'karaoke_batch.dart';
import 'karaoke_files.dart';
import 'karaoke_render.dart';
import 'karaoke_script.dart';

/// With the song's voice, or with the voice taken out.
enum KaraokeVoice { withVoice, withoutVoice }

/// What to export: one song, its lines as the Lyrics page shows them, and
/// the chosen shapes and voices.
class KaraokeRequest {
  const KaraokeRequest({
    required this.track,
    required this.key,
    required this.lines,
    required this.shiftMs,
    required this.shapes,
    required this.voices,
    this.cover,
    this.wholeLine = false,
    this.fitFirst,
    this.hearFirst,
    this.reread,
    this.batch,
    this.remover = VoiceRemover.fast,
  });

  final Track track;

  /// The upload (route key) the lines were timed to.
  final String key;

  /// The lines with their word times where known.
  final List<LyricLine> lines;

  /// Moves every time (KaraokeLines.of): the user's offset for these
  /// lyrics minus the Lyrics page's lead.
  final int shiftMs;

  final List<KaraokeShape> shapes;
  final List<KaraokeVoice> voices;

  /// The cover file's bytes, any format; null for a plain background.
  final Uint8List? cover;

  /// The sung line lights all at once instead of word by word.
  final bool wholeLine;

  /// Fits the words to the recording once it is saved (plan 11 D1b); null
  /// makes the video of [lines] as they are.
  final KaraokeFitFirst? fitFirst;

  /// Hears the words of the song once it is saved (plan 11 F2b: a
  /// playlist's or an album's song without timed lyrics); the video is
  /// made of the words heard, [lines] are empty. Null: none.
  final KaraokeHearFirst? hearFirst;

  /// The request made again from the song's lyrics as they are when the
  /// export starts (a fit or a lyrics choice made while it waited in the
  /// queue counts); null keeps this one (plan 11 F1).
  final KaraokeRequest? Function()? reread;

  /// The playlist or album this song was exported with (plan 11 F2): its
  /// videos go into the batch's folder and the batch counts the outcome.
  final KaraokeBatch? batch;

  /// Which model takes the voice out (plan 11 D1e). Best runs only on the
  /// GPU: without it the export takes Fast.
  final VoiceRemover remover;

  int get videos => shapes.length * voices.length;
}

/// Fits the words to the song saved at the path given, before the video
/// is made: [onStage] hears its steps (the fit model's download, the fit),
/// the stop given stops the download.
typedef KaraokeFitFirst = Future<KaraokeFitted> Function(
  String audioPath,
  void Function(KaraokeStage stage) onStage,
  DownloadStop stop,
);

/// Hears the words of the saved song before the video is made: [onStage]
/// hears its steps ([KaraokeHearing]), the stop given stops the hearing (a
/// run at its next check, up to about 15 s). Gives the lines heard, or a
/// note why there are none.
typedef KaraokeHearFirst = Future<KaraokeFitted> Function(
  void Function(KaraokeStage stage) onStage,
  DownloadStop stop,
);

/// What fitting (or hearing) the words first came to.
class KaraokeFitted {
  const KaraokeFitted({
    this.lines,
    this.shiftMs = 0,
    this.note,
    this.noWords = false,
  });

  /// The fitted lines and their shift; null keeps the request's lines
  /// (the fit failed or found the words do not match the recording).
  final List<LyricLine>? lines;
  final int shiftMs;

  /// Why the words were not fitted, for the finished row; null when they
  /// were.
  final String? note;

  /// Hearing found no words to show (no singing, none made out): the song
  /// has nothing to make, so a batch counts it skipped, not failed.
  final bool noWords;
}

/// What is being downloaded.
enum KaraokePart { videoMaker, voiceRemover, bestRemover, gpuAddOn, fitModel }

/// How far an export is.
sealed class KaraokeStage {
  const KaraokeStage();
}

/// The video maker, the voice remover's model, the GPU add-on or the fit
/// model ([part]) is being downloaded: [bytes] of [total].
class KaraokeDownloading extends KaraokeStage {
  const KaraokeDownloading(
    this.bytes,
    this.total, {
    this.part = KaraokePart.videoMaker,
  });
  final int bytes;
  final int total;
  final KaraokePart part;
}

/// The song is being saved, [share] of it.
class KaraokeSaving extends KaraokeStage {
  const KaraokeSaving(this.share);
  final double share;
}

/// The words are being fitted to the recording, [share] of it.
class KaraokeFitting extends KaraokeStage {
  const KaraokeFitting(this.share);
  final double share;
}

/// The words of the song are being heard first: [text] says the step
/// ("hearing its words: separating the voice from the music, 40%"),
/// [share] of it is done (null when not known).
class KaraokeHearing extends KaraokeStage {
  const KaraokeHearing(this.text, this.share);
  final String text;
  final double? share;
}

/// The song is being decoded.
class KaraokeDecoding extends KaraokeStage {
  const KaraokeDecoding();
}

/// The voice is being taken out, [share] of it (null while it starts).
class KaraokeSeparating extends KaraokeStage {
  const KaraokeSeparating(this.share);
  final double? share;
}

/// Video [index] (from 1) of [count] is being made, [share] of it.
class KaraokeRendering extends KaraokeStage {
  const KaraokeRendering(
    this.index,
    this.count,
    this.share, {
    required this.shape,
    required this.voice,
  });
  final int index;
  final int count;
  final double share;
  final KaraokeShape shape;
  final KaraokeVoice voice;
}

/// Stop was pressed; a step that cannot stop at once is finishing.
class KaraokeStopping extends KaraokeStage {
  const KaraokeStopping();
}

/// What an export came to.
sealed class KaraokeOutcome {
  const KaraokeOutcome();
}

/// Every video was made; [files] in the order made. [note]: why the words
/// were not fitted first when that was asked (their own timing was used).
class KaraokeDone extends KaraokeOutcome {
  const KaraokeDone(this.files, {this.note});
  final List<File> files;
  final String? note;
}

/// The user stopped; [files] were finished before the stop and stay.
class KaraokeStoppedOutcome extends KaraokeOutcome {
  const KaraokeStoppedOutcome(this.files);
  final List<File> files;
}

/// The export did not finish; [message] says why, [files] were finished
/// before it failed and stay.
class KaraokeFailed extends KaraokeOutcome {
  const KaraokeFailed(
    this.message, {
    this.files = const [],
    this.retry = true,
    this.skipped = false,
  });
  final String message;
  final List<File> files;
  final bool retry;

  /// Nothing went wrong: the song has nothing to show (hearing found no
  /// words). A batch counts it skipped.
  final bool skipped;
}

/// The export going on: which song, and how far.
class KaraokeJob {
  KaraokeJob(this.request, this.stage);
  final KaraokeRequest request;
  KaraokeStage stage;
}

/// Decodes the song at [audioPath] to 44.1 kHz stereo raw floats at
/// [outPath] (mpv on a background isolate in the app).
typedef KaraokeDecode = Future<void> Function(String audioPath, String outPath);

/// Writes the song at [audioPath] without its voice to [outPath] (44.1 kHz
/// stereo raw floats at the song's level: InstrumentalJob in the hear
/// helper in the app), by the voice remover given (Best on the GPU; Fast,
/// and Best's fallback when the GPU fails). [onProgress] hears the share
/// done; after [stop] it throws [KaraokeStopped] as soon as the helper has
/// let go of the files.
typedef KaraokeSeparate = Future<void> Function(
  String audioPath,
  String outPath,
  void Function(double share) onProgress,
  KaraokeStop stop,
  VoiceRemover remover,
);

/// Room an export needs on the drive for a song of [seconds]: the decoded
/// audio (44.1 kHz stereo floats, 353 KB a second) twice (one voice being
/// made while the other waits), the videos (a few MB a minute), the song's
/// file when it is saved first, and a margin.
int karaokeWorkingBytes(int seconds) =>
    seconds * (2 * 352800 + 40000) + 200 * 1000 * 1000;

class KaraokeExporter extends ChangeNotifier {
  KaraokeExporter({
    required this.toolReady,
    required this.downloadTool,
    required this.ffmpegPath,
    required this.audioOf,
    required this.routeKeyOf,
    required this.decode,
    required this.background,
    required this.measure,
    required this.scratchRoot,
    required this.outputFolder,
    this.threads = 2,
    this.separatorReady,
    this.downloadSeparator,
    this.gpuAddOnMissing,
    this.downloadGpuAddOn,
    this.bestOffered,
    this.bestReady,
    this.downloadBest,
    this.separate,
    this.startProcess,
    this.freeBytes,
    this.log,
    this.timed,
    this.toolMissing,
  });

  /// Whether the video maker is downloaded (Linux: installed).
  final bool Function() toolReady;

  /// Set where the video maker comes from the system, not a download
  /// (Linux, plan 23 C4f): what an export says when it is not there; no
  /// download is tried.
  final String? toolMissing;

  /// Downloads the video maker (resumable).
  final Future<void> Function(
    void Function(int bytes, int total) onProgress,
    DownloadStop stop,
  )
  downloadTool;

  /// ffmpeg.exe in the downloaded bundle; the system's ffmpeg on Linux.
  final String Function() ffmpegPath;

  /// The path of [track]'s stored audio, saving it first when it only
  /// streams; throws [FitAudioError].
  final Future<String> Function(
    Track track,
    void Function(double share) onProgress,
  )
  audioOf;

  /// The upload the app would play for [track] now (its chosen version).
  final String? Function(Track track) routeKeyOf;

  final KaraokeDecode decode;

  /// The PNG background for a shape (karaokeBackground in the app).
  final Future<Uint8List> Function(Uint8List? cover, KaraokeShape shape)
  background;

  /// Text widths for breaking lines into rows (KaraokeMeasure in the app).
  final TextWidth measure;

  /// Where each export gets its job folder (removed after it).
  final Directory Function() scratchRoot;

  /// Where finished videos go (karaokeVideosFolder in the app).
  final Directory Function() outputFolder;

  /// ffmpeg's threads for decoding, filters and x264 each.
  final int threads;

  /// Whether the voice remover's model is downloaded; null: exports
  /// without the voice are not offered.
  final bool Function()? separatorReady;

  /// Downloads the voice remover's model (resumable).
  final Future<void> Function(
    void Function(int bytes, int total) onProgress,
    DownloadStop stop,
  )?
  downloadSeparator;

  /// Whether taking the voice out would run on the GPU but the GPU add-on
  /// it needs (plan 11 D1h: hear-gpu, the one Hear the words uses) is not
  /// downloaded; null: never asked.
  final bool Function()? gpuAddOnMissing;

  /// Downloads the GPU add-on (resumable). A failure other than a Stop is
  /// not the export's: the voice is then taken out on the CPU.
  final Future<void> Function(
    void Function(int bytes, int total) onProgress,
    DownloadStop stop,
  )?
  downloadGpuAddOn;

  /// Whether the Best voice remover can run now (it needs the GPU: the
  /// switch on, no GPU failure in this run); null: never.
  final bool Function()? bestOffered;

  /// Whether Best's model is downloaded.
  final bool Function()? bestReady;

  /// Downloads Best's model (resumable, 948 MB).
  final Future<void> Function(
    void Function(int bytes, int total) onProgress,
    DownloadStop stop,
  )?
  downloadBest;

  final KaraokeSeparate? separate;

  /// The voice remover [request] gets now: Best only when asked and the
  /// GPU can run it.
  VoiceRemover removerFor(KaraokeRequest request) =>
      request.remover == VoiceRemover.best &&
          downloadBest != null &&
          bestReady != null &&
          (bestOffered?.call() ?? false)
      ? VoiceRemover.best
      : VoiceRemover.fast;

  /// Whether exports without the voice can be made.
  bool get canRemoveVoice =>
      separate != null && separatorReady != null && downloadSeparator != null;

  /// Starts ffmpeg; null for Process.start (tests give a fake).
  final StartProcess? startProcess;

  /// Free bytes on the drive of [scratchRoot], null when unknown.
  final int? Function()? freeBytes;

  /// One line to perf.log: steps, times and outcomes, never names.
  final void Function(String line)? log;

  /// Hears each finished step that the dialogs' estimates learn from
  /// (work_rates.dart): a video made, a full fit of the words; [ms] for a
  /// song of [songSeconds].
  final void Function(WorkKind kind, int ms, double songSeconds)? timed;

  void _timed(WorkKind kind, int ms, double songSeconds) {
    try {
      timed?.call(kind, ms, songSeconds);
    } on Object {
      // Not learned this time.
    }
  }

  void _log(String line) {
    try {
      log?.call(line);
    } on Object {
      // Lost line.
    }
  }

  KaraokeJob? _job;
  KaraokeStop? _stop;
  DownloadStop? _downloadStop;

  /// The export going on now, null when none.
  KaraokeJob? get job => _job;

  bool get _stopping => _stop?.stopped ?? false;

  void _move(KaraokeJob job, KaraokeStage stage) {
    if (_stopping && stage is! KaraokeStopping) return;
    final shows = karaokeStageText(job.stage) != karaokeStageText(stage);
    job.stage = stage;
    if (shows) notifyListeners();
  }

  /// Stops the export: a download or ffmpeg at once, saving or decoding
  /// when they finish.
  void stop() {
    final job = _job;
    final stop = _stop;
    if (job == null || stop == null || stop.stopped) return;
    stop.stop();
    _downloadStop?.stop();
    job.stage = const KaraokeStopping();
    notifyListeners();
  }

  /// [future], or [KaraokeStopped] as soon as Stop is pressed (saving and
  /// decoding go on by themselves and their result is dropped).
  Future<T> _untilStopped<T>(Future<T> future) {
    final stopped = _stop!.future.then<T>((_) => throw const KaraokeStopped());
    return Future.any([future, stopped]);
  }

  /// Makes the videos of [request]. Returns at once with [KaraokeFailed]
  /// when an export goes on already or there is nothing to make.
  Future<KaraokeOutcome> export(KaraokeRequest request) async {
    if (_job != null) {
      return const KaraokeFailed(
        'Another karaoke video is being made; wait for it or stop it.',
        retry: false,
      );
    }
    if (request.videos == 0) {
      return const KaraokeFailed('Choose a shape and a voice.', retry: false);
    }
    final withoutVoice = request.voices.contains(KaraokeVoice.withoutVoice);
    if (withoutVoice && !canRemoveVoice) {
      return const KaraokeFailed(
        'Karaoke without the voice cannot be made in this build.',
        retry: false,
      );
    }
    var lines = KaraokeLines.of(request.lines, shiftMs: request.shiftMs);
    // Plain words get their times from the fit first, a song without
    // lyrics its words from hearing it first.
    if (lines.isEmpty &&
        request.fitFirst == null &&
        request.hearFirst == null) {
      return const KaraokeFailed(
        'These lyrics have no timed lines to show in a video.',
        retry: false,
      );
    }
    final track = request.track;
    if (!track.inLibrary) {
      return const KaraokeFailed(
        'Add the song to your library first: the export needs it saved.',
        retry: false,
      );
    }
    final job = _job = KaraokeJob(request, const KaraokeSaving(0));
    final stop = _stop = KaraokeStop();
    notifyListeners();
    final clock = Stopwatch()..start();
    final made = <File>[];
    Directory? folder;
    Future<void>? decoded;
    String? fitNote;
    var phase = 'download';
    try {
      if (!toolReady() && toolMissing != null) {
        return KaraokeFailed(toolMissing!);
      }
      if (!toolReady()) {
        _move(job, const KaraokeDownloading(0, 0));
        final downloadStop = _downloadStop = DownloadStop();
        try {
          await downloadTool(
            (bytes, total) => _move(job, KaraokeDownloading(bytes, total)),
            downloadStop,
          );
        } finally {
          _downloadStop = null;
        }
        if (!toolReady()) {
          return const KaraokeFailed('The video maker did not download.');
        }
      }
      if (withoutVoice && !separatorReady!()) {
        if (stop.stopped) throw const KaraokeStopped();
        _move(
          job,
          const KaraokeDownloading(0, 0, part: KaraokePart.voiceRemover),
        );
        final downloadStop = _downloadStop = DownloadStop();
        try {
          await downloadSeparator!(
            (bytes, total) => _move(
              job,
              KaraokeDownloading(bytes, total, part: KaraokePart.voiceRemover),
            ),
            downloadStop,
          );
        } finally {
          _downloadStop = null;
        }
        if (!separatorReady!()) {
          return const KaraokeFailed('The voice remover did not download.');
        }
      }
      final downloadGpu = downloadGpuAddOn;
      if (withoutVoice &&
          downloadGpu != null &&
          (gpuAddOnMissing?.call() ?? false)) {
        if (stop.stopped) throw const KaraokeStopped();
        _move(job, const KaraokeDownloading(0, 0, part: KaraokePart.gpuAddOn));
        final downloadStop = _downloadStop = DownloadStop();
        try {
          await downloadGpu(
            (bytes, total) => _move(
              job,
              KaraokeDownloading(bytes, total, part: KaraokePart.gpuAddOn),
            ),
            downloadStop,
          );
        } on DownloadStopped {
          rethrow;
        } on Object catch (error) {
          if (stop.stopped) throw const KaraokeStopped();
          // The CPU takes the voice out instead (slower, same result).
          // The reason is the downloader's own short text (no addresses).
          _log(
            'karaoke gpu add-on download failed ${error.runtimeType}'
            '${error is ModelDownloadError ? ': ${error.message}' : ''}',
          );
        } finally {
          _downloadStop = null;
        }
      }
      // Best's model (plan 11 D1e), after the GPU add-on: Best runs only
      // on the GPU, so a failed add-on means Fast and no 948 MB download
      // (review finding). Inst HQ 4 above stays the fallback for a GPU
      // failure. The choice is made once here for the export.
      var remover = withoutVoice ? removerFor(request) : VoiceRemover.fast;
      if (remover == VoiceRemover.best && !bestReady!()) {
        if (stop.stopped) throw const KaraokeStopped();
        _move(
          job,
          const KaraokeDownloading(0, 0, part: KaraokePart.bestRemover),
        );
        final downloadStop = _downloadStop = DownloadStop();
        try {
          await downloadBest!(
            (bytes, total) => _move(
              job,
              KaraokeDownloading(bytes, total, part: KaraokePart.bestRemover),
            ),
            downloadStop,
          );
        } on DownloadStopped {
          rethrow;
        } on Object catch (error) {
          if (stop.stopped) throw const KaraokeStopped();
          _log('karaoke best remover download failed ${error.runtimeType}');
        } finally {
          _downloadStop = null;
        }
        if (stop.stopped) throw const KaraokeStopped();
        if (!bestReady!()) {
          // Fast makes the video instead, so a playlist does not fail song
          // after song on one broken download (review finding); the app
          // stops offering Best until it restarts.
          remover = VoiceRemover.fast;
        }
      }
      if (stop.stopped) throw const KaraokeStopped();
      phase = 'save';
      final free = freeBytes?.call();
      final needed = karaokeWorkingBytes(track.durationSec.ceil());
      if (free != null && free < needed) {
        String gb(int bytes) => (bytes / 1e9).toStringAsFixed(1);
        return KaraokeFailed(
          'Not enough free space: this export needs ${gb(needed)} GB free, '
          'the drive has ${gb(free)} GB.',
        );
      }
      _move(job, const KaraokeSaving(0));
      final audioPath = await _untilStopped(
        audioOf(track, (share) => _move(job, KaraokeSaving(share))),
      );
      // Another version chosen meanwhile: the saved file is that version's
      // recording, not the one the lines were timed to.
      if (routeKeyOf(track) != request.key) {
        // Not tried again as it is: the lines are the old version's.
        return const KaraokeFailed(
          "The song's version changed while it was saved; export it again.",
          retry: false,
        );
      }
      if (stop.stopped) throw const KaraokeStopped();

      final hearFirst = request.hearFirst;
      if (hearFirst != null) {
        phase = 'hear';
        final hearClock = Stopwatch()..start();
        _move(job, const KaraokeHearing('hearing its words', null));
        final downloadStop = _downloadStop = DownloadStop();
        KaraokeFitted heard;
        try {
          // Not cut short by a Stop: the run stops at its next check, and
          // the next export must not start beside it (one heavy job).
          heard = await hearFirst((stage) {
            if (identical(_job, job)) _move(job, stage);
          }, downloadStop);
        } finally {
          _downloadStop = null;
        }
        if (stop.stopped) throw const KaraokeStopped();
        if (heard.lines != null) {
          lines = KaraokeLines.of(heard.lines!, shiftMs: heard.shiftMs);
        }
        _log(
          'karaoke words ${lines.isEmpty ? 'not heard' : 'heard'} '
          '${hearClock.elapsedMilliseconds} ms',
        );
        if (lines.isEmpty) {
          return KaraokeFailed(
            heard.note ?? 'No timed words were heard, so no video was made.',
            retry: false,
            skipped: heard.noWords,
          );
        }
      }

      final fitFirst = request.fitFirst;
      if (fitFirst != null) {
        phase = 'fit';
        final fitClock = Stopwatch()..start();
        _move(job, const KaraokeFitting(0));
        final downloadStop = _downloadStop = DownloadStop();
        KaraokeFitted fitted;
        var fitDownloaded = false;
        try {
          // Cut short by a Stop: the fit runs on by itself in its isolate
          // (up to about 40 s) and keeps its result for the Lyrics place;
          // its steps no longer move this ended job (review finding).
          fitted = await _untilStopped(
            fitFirst(audioPath, (stage) {
              if (stage is KaraokeDownloading) fitDownloaded = true;
              if (identical(_job, job)) _move(job, stage);
            }, downloadStop),
          );
        } finally {
          _downloadStop = null;
        }
        if (stop.stopped) throw const KaraokeStopped();
        fitNote = fitted.note;
        if (fitted.lines != null) {
          lines = KaraokeLines.of(fitted.lines!, shiftMs: fitted.shiftMs);
        }
        _log(
          'karaoke words ${fitted.lines == null ? 'not fitted' : 'fitted'} '
          '${fitClock.elapsedMilliseconds} ms',
        );
        // A full fit only: not one with the model's download in it, nor
        // one from the model's kept output (a few seconds).
        if (!fitDownloaded && fitClock.elapsedMilliseconds >= 5000) {
          _timed(
            WorkKind.fitWords,
            fitClock.elapsedMilliseconds,
            track.durationSec.toDouble(),
          );
        }
        if (lines.isEmpty) {
          return KaraokeFailed(
            fitNote == null
                ? 'These lyrics have no timed lines to show in a video.'
                : 'The words could not be timed, so no video was made: '
                      '$fitNote',
            retry: false,
          );
        }
      }

      phase = 'decode';
      folder = Directory(
        p.join(scratchRoot().path, '${DateTime.now().microsecondsSinceEpoch}'),
      )..createSync(recursive: true);
      _move(job, const KaraokeDecoding());
      final mix = p.join(folder.path, 'mix.f32');
      // Kept: after a Stop the decode goes on writing into the job folder,
      // which can only be removed once it has finished (review finding).
      final decoding = decoded = decode(audioPath, mix);
      await _untilStopped(decoding);
      decoded = null;
      final mixFile = File(mix);
      final frames = mixFile.existsSync() ? mixFile.lengthSync() ~/ 8 : 0;
      if (frames == 0) {
        return const KaraokeFailed("Could not read the song's audio.");
      }
      // Off the UI isolate: a long song is hundreds of MB of floats.
      final (peak, gain) = await levelFloatFile(mix);
      final decodeMs = clock.elapsedMilliseconds;
      _log(
        'karaoke decoded ${frames ~/ renderSampleRate} s, peak '
        '${peak.toStringAsFixed(2)}, gain ${gain.toStringAsFixed(2)}, '
        '$decodeMs ms',
      );

      final inst = p.join(folder.path, 'inst.f32');
      if (withoutVoice) {
        phase = 'separate';
        if (stop.stopped) throw const KaraokeStopped();
        final separateClock = Stopwatch()..start();
        _move(job, const KaraokeSeparating(null));
        // Not cut short by a Stop: the helper must let go of the files in
        // the job folder before it is removed; it stops at its next chunk.
        await separate!(
          audioPath,
          inst,
          (share) => _move(job, KaraokeSeparating(share)),
          stop,
          remover,
        );
        if (stop.stopped) throw const KaraokeStopped();
        final instFile = File(inst);
        if (!instFile.existsSync() || instFile.lengthSync() ~/ 8 == 0) {
          return const KaraokeFailed('Taking the voice out gave no sound.');
        }
        final (instPeak, instGain) = await levelFloatFile(inst);
        _log(
          'karaoke voice removed (${remover.name} asked) '
          '${separateClock.elapsedMilliseconds} ms, '
          'peak ${instPeak.toStringAsFixed(2)}, '
          'gain ${instGain.toStringAsFixed(2)}',
        );
      }

      phase = 'render';
      final durationMs = frames * 1000 ~/ renderSampleRate;
      final scripts = <KaraokeShape, String>{};
      final backgrounds = <KaraokeShape, Uint8List>{};
      final count = request.videos;
      var index = 0;
      final audioFile = File(p.join(folder.path, renderAudioName));
      for (final voice in request.voices) {
        // The duration and the lines are the mix's; the instrumental has
        // the same length (the separator writes every frame of the mix).
        if (audioFile.existsSync()) audioFile.deleteSync();
        File(voice == KaraokeVoice.withVoice ? mix : inst)
            .renameSync(audioFile.path);
        for (final shape in request.shapes) {
          if (stop.stopped) throw const KaraokeStopped();
          index++;
          final videoIndex = index;
          _move(
            job,
            KaraokeRendering(videoIndex, count, 0, shape: shape, voice: voice),
          );
          final script = scripts[shape] ??= karaokeScript(
            lines: lines,
            shape: shape,
            title: track.title,
            artist: track.artist,
            durationMs: durationMs,
            measure: measure,
            wholeLine: request.wholeLine,
          );
          File(p.join(folder.path, renderScriptName))
              .writeAsStringSync(script, flush: true);
          final png = backgrounds[shape] ??= await background(
            request.cover,
            shape,
          );
          File(p.join(folder.path, renderBackgroundName))
              .writeAsBytesSync(png, flush: true);
          final renderClock = Stopwatch()..start();
          await renderKaraoke(
            ffmpegPath: ffmpegPath(),
            job: folder,
            samples: frames,
            threads: threads,
            stop: stop,
            start: startProcess ?? _processStart,
            onProgress: (share) => _move(
              job,
              KaraokeRendering(
                videoIndex,
                count,
                share,
                shape: shape,
                voice: voice,
              ),
            ),
          );
          final placed = moveIntoPlace(
            File(p.join(folder.path, renderOutName)),
            request.batch?.folderIn(outputFolder()) ?? outputFolder(),
            karaokeFileName(
              artist: track.artist,
              title: track.title,
              withVoice: voice == KaraokeVoice.withVoice,
              shape: shape,
            ),
          );
          made.add(placed);
          _log(
            'karaoke video ${shape.name} ${voice.name} '
            '${renderClock.elapsedMilliseconds} ms',
          );
          _timed(
            WorkKind.renderVideo,
            renderClock.elapsedMilliseconds,
            durationMs / 1000,
          );
        }
      }
      _log(
        'karaoke done ${made.length} videos ${clock.elapsedMilliseconds} ms',
      );
      return KaraokeDone(List.unmodifiable(made), note: fitNote);
    } on DownloadStopped {
      _log('karaoke download stopped');
      return KaraokeStoppedOutcome(List.unmodifiable(made));
    } on KaraokeStopped {
      _log('karaoke stopped in $phase ${clock.elapsedMilliseconds} ms');
      return KaraokeStoppedOutcome(List.unmodifiable(made));
    } on Object catch (error) {
      if (_stopping) return KaraokeStoppedOutcome(List.unmodifiable(made));
      _log(
        'karaoke failed in $phase ${error.runtimeType} '
        '${clock.elapsedMilliseconds} ms',
      );
      return karaokeFailureOf(error, List.unmodifiable(made));
    } finally {
      _job = null;
      _stop = null;
      _downloadStop = null;
      final scratch = folder;
      if (scratch != null) {
        final stillDecoding = decoded;
        if (stillDecoding == null) {
          _removeFolder(scratch);
        } else {
          // A decode left running by a Stop: its file is open in the
          // folder until it ends, so the folder goes then.
          unawaited(
            stillDecoding
                .then<void>((_) {}, onError: (Object _) {})
                .whenComplete(() => _removeFolder(scratch)),
          );
        }
      }
      notifyListeners();
    }
  }
}

/// Removes an export's job folder; one still held (a killed ffmpeg a
/// moment longer) is left for removeOldKaraokeJobs at the next start.
void _removeFolder(Directory folder) {
  try {
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  } on FileSystemException {
    // Left for the next start.
  }
}

/// Removes every job folder under [scratchRoot]: what exports of an
/// earlier start left (a window closed mid-export ends the process at
/// once). Call before any export can start.
void removeOldKaraokeJobs(Directory scratchRoot) {
  try {
    if (scratchRoot.existsSync()) scratchRoot.deleteSync(recursive: true);
  } on FileSystemException {
    // Still held by something; tried again next start.
  }
}

Future<Process> _processStart(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) => Process.start(executable, arguments, workingDirectory: workingDirectory);

/// A short reason to show for an export that failed.
KaraokeFailed karaokeFailureOf(Object error, List<File> files) =>
    switch (error) {
      KaraokeRenderError(:final message) => KaraokeFailed(
        message,
        files: files,
      ),
      DecodeError() => KaraokeFailed(
        "Could not read the song's audio.",
        files: files,
      ),
      WorkerJobError() => KaraokeFailed(
        'Taking the voice out failed. Try again; if it fails again, the '
        'voice remover file may be damaged.',
        files: files,
      ),
      FitAudioError(:final message) => KaraokeFailed(
        'Could not save the song: $message',
        files: files,
      ),
      FileSystemException() => KaraokeFailed(
        'Could not write the video. Check the free space and the Videos '
        'folder, and try again.',
        files: files,
      ),
      _ => KaraokeFailed('The export failed. Try again.', files: files),
    };

/// What a stage shows, so listeners hear only changes that show.
String karaokeStageText(KaraokeStage stage) => switch (stage) {
  KaraokeDownloading(:final bytes, :final total, :final part) =>
    'downloading ${switch (part) {
          KaraokePart.videoMaker => 'the video maker',
          KaraokePart.voiceRemover => 'the voice remover',
          KaraokePart.bestRemover => 'the Best voice remover',
          KaraokePart.gpuAddOn => 'the GPU add-on',
          KaraokePart.fitModel => 'the fit model',
        }}, '
        '${total == 0 ? 0 : bytes * 100 ~/ total}% of '
        '${(total / 1e6).toStringAsFixed(1)} MB',
  KaraokeSaving(:final share) => 'saving the song, ${(share * 100).floor()}%',
  KaraokeFitting(:final share) =>
    'fitting the words, ${(share * 100).floor()}%',
  KaraokeHearing(:final text) => text,
  KaraokeDecoding() => 'reading the song',
  KaraokeSeparating(:final share) =>
    'taking the voice out${share == null ? '' : ', ${(share * 100).floor()}%'}',
  KaraokeRendering(:final index, :final count, :final share) =>
    'making the video${count > 1 ? ' $index of $count' : ''}, '
        '${(share * 100).floor()}%',
  KaraokeStopping() => 'stopping',
};
