/// The karaoke exports the user asked for (plan 11 D3): one runs at a
/// time, the next waits for it, and none starts while another heavy job
/// (Hear the words, a fit to the recording) runs. What the last one came
/// to stays for the status bar row until the user closes it or asks for
/// another export.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../library/track.dart';
import 'instrumental_job.dart' show VoiceRemover;
import 'karaoke_exporter.dart';

/// An export that ended, with what it came to.
typedef KaraokeEnded = ({KaraokeRequest request, KaraokeOutcome outcome});

class KaraokeExports extends ChangeNotifier {
  KaraokeExports({
    required this.exporter,
    required this.outputFolder,
    this.toolMegabytes = 0,
    this.separatorMegabytes = 0,
    this.gpuAddOnMegabytes = 0,
    this.bestMegabytes = 0,
    this.separateSecondsPerSecond = 1.0,
    this.gpuSeparateSecondsPerSecond = 0.1,
    this.bestSeparateSecondsPerSecond = 0.4,
    this.bestUnavailable,
    this.separatesOnGpu,
    this.renderSecondsPerSecond = 0.35,
    this.busyElsewhere,
    this.openFolder,
    this.coverOf,
    this.isStored,
  }) {
    exporter.addListener(notifyListeners);
  }

  final KaraokeExporter exporter;

  /// Where finished videos go (shown in the dialog).
  final Directory Function() outputFolder;

  /// The downloads the first export needs, for the dialog.
  final int toolMegabytes;
  final int separatorMegabytes;
  final int gpuAddOnMegabytes;

  /// The Best voice remover's model (plan 11 D1e).
  final int bestMegabytes;

  /// About how long taking the voice out and making one video take, in
  /// seconds per second of song (the dialog's estimate; session 67 checks:
  /// Inst HQ 4 on the CPU at 8 threads about real time, a video 42-67 s per
  /// 3 min song at 2 threads; session 71: Inst HQ 4 on the GPU 0.08 s a
  /// second of song).
  final double separateSecondsPerSecond;
  final double gpuSeparateSecondsPerSecond;

  /// The Best voice remover on the GPU (MelBand, session 65: about 76 s
  /// for a 3.5 min song).
  final double bestSeparateSecondsPerSecond;
  final double renderSecondsPerSecond;

  /// Why the Best voice remover cannot run now ("Hear the words is set to
  /// the CPU only"), or null when it can; null function: never offered.
  final String? Function()? bestUnavailable;

  /// Whether the voice would be taken out on the GPU now (after the GPU
  /// add-on's download when it is missing); null: never.
  final bool Function()? separatesOnGpu;

  /// Why another heavy job keeps an export from starting now; null when
  /// none runs. Call [recheck] when that job ends.
  String? Function()? busyElsewhere;

  /// Shows [file] selected in its folder (Explorer in the app).
  final void Function(File file)? openFolder;

  /// The song's stored cover file's bytes, null for a plain background.
  final Future<Uint8List?> Function(Track track)? coverOf;

  /// Whether the song's file is stored (else it is saved first).
  final bool Function(Track track)? isStored;

  final _waiting = <KaraokeRequest>[];
  var _running = false;
  KaraokeEnded? _last;

  /// The export going on now, null when none.
  KaraokeJob? get job => exporter.job;

  /// Exports asked for that have not started yet, in order.
  List<KaraokeRequest> get waiting => List.unmodifiable(_waiting);

  /// Why the next export waits, when nothing of the karaoke runs but
  /// another heavy job does.
  String? get waitingFor =>
      job == null && _waiting.isNotEmpty ? busyElsewhere?.call() : null;

  /// Whether an export runs or waits.
  bool get busy => _running || _waiting.isNotEmpty;

  /// What the last export came to, until [dismiss] or the next [add].
  KaraokeEnded? get last => _last;

  bool get canRemoveVoice => exporter.canRemoveVoice;
  bool get toolReady => exporter.toolReady();
  bool get separatorReady => exporter.separatorReady?.call() ?? false;

  /// Whether an export without the voice would download the GPU add-on.
  bool get gpuAddOnMissing => exporter.gpuAddOnMissing?.call() ?? false;

  /// Whether Best's model is downloaded.
  bool get bestReady => exporter.bestReady?.call() ?? false;

  /// Whether the dialogs show the voice remover choice at all.
  bool get offersBest => bestUnavailable != null && exporter.canRemoveVoice;

  /// Why Best cannot run now; null when it can (or is never offered).
  String? get whyNoBest => bestUnavailable?.call();

  /// The voice remover an export asking [asked] gets now.
  VoiceRemover removerNow(VoiceRemover asked) =>
      asked == VoiceRemover.best && offersBest && whyNoBest == null
      ? VoiceRemover.best
      : VoiceRemover.fast;

  /// Asks for [request]: it starts now when nothing else runs, else after
  /// what is before it.
  void add(KaraokeRequest request) {
    _waiting.add(request);
    _last = null;
    notifyListeners();
    unawaited(_next());
  }

  /// Stops the export going on and drops the ones waiting; their batches
  /// count as stopped.
  void stop() {
    final dropped = _waiting.isNotEmpty;
    for (final request in _waiting) {
      request.batch?.stopped = true;
    }
    exporter.job?.request.batch?.stopped = true;
    _waiting.clear();
    if (exporter.job != null) {
      exporter.stop();
    } else if (dropped) {
      notifyListeners();
    }
  }

  /// Forgets the last outcome (the status bar row's close button).
  void dismiss() {
    if (_last == null) return;
    _last = null;
    notifyListeners();
  }

  /// Starts the next export if the job that kept it waiting has ended.
  void recheck() {
    if (_waiting.isNotEmpty && !_running) {
      notifyListeners();
      unawaited(_next());
    }
  }

  Future<void> _next() async {
    if (_running || _waiting.isEmpty) return;
    if (busyElsewhere?.call() != null) return;
    _running = true;
    final asked = _waiting.removeAt(0);
    KaraokeOutcome outcome;
    var request = asked;
    try {
      request = asked.reread?.call() ?? asked;
      outcome = await exporter.export(request);
    } on Object {
      outcome = const KaraokeFailed('The export failed. Try again.');
    }
    _running = false;
    final batch = asked.batch;
    if (batch != null) {
      batch.ended++;
      switch (outcome) {
        case KaraokeDone(:final files):
          batch.made.addAll(files);
        case KaraokeStoppedOutcome(:final files):
          batch.made.addAll(files);
          batch.stopped = true;
        case KaraokeFailed(:final message, :final files, :final skipped):
          batch.made.addAll(files);
          (skipped ? batch.skipped : batch.failed).add((
            title: asked.track.title,
            why: message,
          ));
      }
    }
    _last = (request: request, outcome: outcome);
    notifyListeners();
    unawaited(_next());
  }

  /// About how many seconds exporting [videos] videos of a song of
  /// [seconds] takes, [withoutVoice] taking the voice out once first.
  int estimateSeconds({
    required int seconds,
    required int videos,
    required bool withoutVoice,
    VoiceRemover remover = VoiceRemover.fast,
  }) {
    final separate = withoutVoice
        ? separateSeconds(seconds, remover: remover)
        : 0;
    final render = videos * seconds * renderSecondsPerSecond;
    // Reading the song and the backgrounds: a few seconds.
    return (separate + render + 5).round();
  }

  /// About how many seconds taking the voice out of a song of [seconds]
  /// takes by [remover] (as [removerNow] gives it), on the GPU when it
  /// would run there.
  int separateSeconds(
    int seconds, {
    VoiceRemover remover = VoiceRemover.fast,
  }) =>
      (seconds *
              (removerNow(remover) == VoiceRemover.best
                  ? bestSeparateSecondsPerSecond
                  : (separatesOnGpu?.call() ?? false)
                  ? gpuSeparateSecondsPerSecond
                  : separateSecondsPerSecond))
          .round();

  @override
  void dispose() {
    exporter.removeListener(notifyListeners);
    super.dispose();
  }
}

/// Opens Explorer with [file] selected.
void showFileInFolder(File file) {
  // "/select," and the path as two arguments: Explorer reads the path that
  // follows; Dart quotes it when it has spaces.
  unawaited(
    Process.start('explorer.exe', [
      '/select,',
      file.path,
    ]).then<void>((_) {}, onError: (Object _) {}),
  );
}
