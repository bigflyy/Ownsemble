/// "Karaoke videos..." for a playlist or an album (plan 11 F2): one dialog
/// for all its songs. It looks up each song's lyrics (one at a time: VK
/// refuses many asks in a row), says how many songs can be made and which
/// are skipped and why, asks the shapes, the voice, the timing and the
/// fill once, and puts every song that can be made into the export queue.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../karaoke/instrumental_job.dart' show VoiceRemover;
import '../karaoke/karaoke_batch.dart';
import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_exports.dart';
import '../karaoke/karaoke_script.dart' show KaraokeShape;
import '../library/track.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_fitter.dart';
import '../lyrics/lyrics_hearer.dart';
import '../platform/work_rates.dart';
import 'karaoke_dialog.dart';
import 'theme.dart';

/// One song of the list and what its video would be made of; [source] is
/// null while its lyrics are looked up, and stays null for a song that
/// cannot have a video before its lyrics are even asked ([early]).
class KaraokeBatchSong {
  KaraokeBatchSong(this.track, {this.early});

  final Track track;

  /// Why the song is skipped before any lyrics are asked: not in the
  /// library, or no lyrics source can have its lyrics.
  final String? early;

  KaraokeSource? source;

  /// Its lyrics were asked (whatever came of it).
  var asked = false;

  bool get lookedUp => early != null || asked;
}

/// What [timing] gives for every song: the plan of each song that can be
/// made, the songs whose words are heard first ([hear], plan 11 F2b: the
/// songs [timing] cannot make that hearing would give lines), and the
/// songs skipped with the reason.
({
  List<(KaraokeBatchSong, KaraokePlan)> ready,
  List<KaraokeBatchSong> heard,
  List<KaraokeSkip> skipped,
})
planKaraokeBatch(
  List<KaraokeBatchSong> songs,
  KaraokeTiming timing, {
  bool hear = false,
}) {
  final ready = <(KaraokeBatchSong, KaraokePlan)>[];
  final heard = <KaraokeBatchSong>[];
  final skipped = <KaraokeSkip>[];
  for (final song in songs) {
    final title = song.track.title;
    final early = song.early;
    final source = song.source;
    if (early != null || source == null) {
      skipped.add((title: title, why: early ?? 'its lyrics were not found'));
      continue;
    }
    final offerTiming = source.ready || source.fitLyrics != null;
    final plan = planKaraoke(
      source,
      timing,
      seconds: song.track.durationSec.round(),
    );
    if (offerTiming && plan.possible) {
      ready.add((song, plan));
      continue;
    }
    if (hear && source.hearable) {
      heard.add(song);
      continue;
    }
    final why = !offerTiming
        ? (source.reason ?? 'it has no timed lyrics')
        : plan.explain;
    skipped.add((
      title: title,
      why: source.hearable
          ? '${_withoutStop(why)}. Hear the words on its Lyrics place first.'
          : why,
    ));
  }
  return (ready: ready, heard: heard, skipped: skipped);
}

/// About how many seconds hearing the words of a song of [seconds] takes
/// ([gpu]: on the GPU), as learned on this PC (work_rates.dart; before any
/// run, plan 10 I2i: 13-31 s a song on the GPU, 75-347 s on the CPU).
int karaokeHearSeconds(int seconds, {required bool gpu}) =>
    workSeconds(hearKind(gpu: gpu), seconds);

/// [hearStageText] for the karaoke row: "hearing its words, 40%",
/// "hearing its words: separating the voice from the music, 40%".
String karaokeHearingText(HearStage stage) {
  final text = hearStageText(stage);
  const same = 'hearing the words';
  return text.startsWith(same)
      ? 'hearing its words${text.substring(same.length)}'
      : 'hearing its words: $text';
}

/// The export's first step for a song without timed lyrics (plan 11 F2b):
/// [hearer] hears the upload [key] of [track], the karaoke row shows how
/// far, and the video is made of the words heard ([lyrics] as they are
/// then, timed Automatic). A Stop of the export stops the hearing; a Stop
/// of the hearing alone (on the song's Lyrics place) drops this song only.
KaraokeHearFirst karaokeHearFirst({
  required LyricsHearer hearer,
  required LyricsController lyrics,
  required Track track,
  required String key,
}) => (onStage, stop) async {
  void follow() {
    final stage = hearer.stageOf(key);
    if (stage != null) {
      onStage(KaraokeHearing(karaokeHearingText(stage), hearStageShare(stage)));
    }
  }

  var hearing = true;
  hearer.addListener(follow);
  // Only this song's run: the stop is dropped when this step ends.
  unawaited(
    stop.future.then((_) {
      if (hearing && hearer.job?.key == key) hearer.stop();
    }),
  );
  try {
    final outcome = await hearer.hearForExport(track, key: key);
    switch (outcome) {
      case HearStopped():
        return const KaraokeFitted(
          note: 'Hearing its words was stopped, so no video was made.',
        );
      // The hearer's own words ask to hear it again; here the video is
      // what is made again (review finding).
      case HearFailed() when lyrics.routeKeyOf(track) != key:
        return const KaraokeFitted(
          note: "The song's version changed; make its video again.",
        );
      case HearFailed(:final message):
        return KaraokeFitted(
          note: 'Its words could not be heard, so no video was made: $message',
        );
      case HearDone():
        final now = lyrics.songLyricsOf(track);
        if (now == null || now.key != key) {
          return const KaraokeFitted(
            note: "The song's version changed; make its video again.",
          );
        }
        final source = karaokeSourceFor(now);
        final plan = planKaraoke(
          source,
          KaraokeTiming.automatic,
          seconds: track.durationSec.round(),
        );
        if (!plan.possible || plan.fitFirst || plan.lines!.isEmpty) {
          return KaraokeFitted(
            note: source.reason != null && !source.hearable
                ? source.reason
                : 'No timed words were heard, so no video was made.',
            noWords: true,
          );
        }
        return KaraokeFitted(lines: plan.lines, shiftMs: plan.shiftMs);
    }
  } finally {
    hearing = false;
    hearer.removeListener(follow);
  }
};

String _withoutStop(String text) =>
    text.endsWith('.') ? text.substring(0, text.length - 1) : text;

/// Looks up the lyrics of [songs] one at a time ([LyricsController
/// .askSongLyrics]), [onEach] after each; a song asked from the network is
/// followed by [gap], and VK's "wait a minute" by a pause of [slowDown]
/// before that song is asked once more. Stops when [cancelled] says so.
Future<void> lookUpKaraokeSongs(
  LyricsController lyrics,
  List<KaraokeBatchSong> songs, {
  LyricsFitter? fitter,
  required void Function() onEach,
  required bool Function() cancelled,
  void Function(bool waiting)? onSlowDown,
  Duration gap = const Duration(milliseconds: 400),
  Duration slowDown = const Duration(seconds: 60),
}) async {
  for (final (index, song) in songs.indexed) {
    if (cancelled()) return;
    if (song.lookedUp) continue;
    // Also a song with plain lyrics stored is asked when a source is due
    // (review finding: the pace counted only songs with nothing stored).
    final asks = lyrics.mustAskFor(song.track);
    var found = await lyrics.askSongLyrics(song.track);
    if ((found?.askFailure?.slowDown ?? false) && !cancelled()) {
      onSlowDown?.call(true);
      await Future<void>.delayed(slowDown);
      onSlowDown?.call(false);
      if (cancelled()) return;
      found = await lyrics.askSongLyrics(song.track);
    }
    if (cancelled()) return;
    song.source = found == null
        ? null
        : karaokeSourceFor(found, fitter: fitter);
    song.asked = true;
    onEach();
    // A pause before the next ask, none after the last song.
    if (asks && index < songs.length - 1) await Future<void>.delayed(gap);
  }
}

/// Asks how to make the videos of [songs], the songs of the list [name].
Future<KaraokeChoice?> showKaraokeBatchDialog(
  BuildContext context, {
  required String name,
  String? folder,
  required List<KaraokeBatchSong> songs,
  required KaraokeExports exports,
  required Future<void> Function(
    List<KaraokeBatchSong> songs,
    VoidCallback onEach,
    bool Function() cancelled,
    void Function(bool waiting) onSlowDown,
  )
  lookUp,
  LyricsHearer? hearer,
}) => showDialog<KaraokeChoice>(
  context: context,
  builder: (context) => KaraokeBatchDialog(
    name: name,
    folder: folder,
    songs: songs,
    exports: exports,
    lookUp: lookUp,
    hearer: hearer,
  ),
);

class KaraokeBatchDialog extends StatefulWidget {
  const KaraokeBatchDialog({
    super.key,
    required this.name,
    this.folder,
    required this.songs,
    required this.exports,
    required this.lookUp,
    this.hearer,
  });

  final String name;

  /// The videos' subfolder, as [KaraokeBatch.folder]; null: named [name].
  final String? folder;
  final List<KaraokeBatchSong> songs;
  final KaraokeExports exports;
  final Future<void> Function(
    List<KaraokeBatchSong> songs,
    VoidCallback onEach,
    bool Function() cancelled,
    void Function(bool waiting) onSlowDown,
  )
  lookUp;

  /// Hears the words of songs without timed lyrics first when the user
  /// asks (plan 11 F2b); null: not offered.
  final LyricsHearer? hearer;

  @override
  State<KaraokeBatchDialog> createState() => _KaraokeBatchDialogState();
}

enum _Pick { first, second, both }

List<T> _picked<T>(_Pick pick, T first, T second) => switch (pick) {
  _Pick.first => [first],
  _Pick.second => [second],
  _Pick.both => [first, second],
};

class _KaraokeBatchDialogState extends State<KaraokeBatchDialog> {
  var _shape = _Pick.first;
  var _voice = _Pick.first;
  var _remover = lastKaraokeRemover;
  var _wholeLine = false;
  var _timing = KaraokeTiming.automatic;
  var _closed = false;
  var _lookingUp = true;
  var _waitingForVk = false;
  var _showSkipped = false;
  var _hear = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      widget
          .lookUp(
            widget.songs,
            () {
              if (mounted) setState(() {});
            },
            () => _closed,
            (waiting) {
              if (mounted) setState(() => _waitingForVk = waiting);
            },
          )
          .whenComplete(() {
            if (mounted) setState(() => _lookingUp = false);
          }),
    );
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  List<KaraokeShape> get _shapes =>
      _picked(_shape, KaraokeShape.landscape, KaraokeShape.vertical);
  List<KaraokeVoice> get _voices =>
      _picked(_voice, KaraokeVoice.withVoice, KaraokeVoice.withoutVoice);

  Widget _row<T>(
    String label,
    T value,
    List<(T, String, bool)> options,
    void Function(T) onPick,
    String key,
  ) {
    final colors = OwnColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(color: colors.dim, fontSize: 13)),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SegmentedButton<T>(
              key: ValueKey(key),
              showSelectedIcon: false,
              segments: [
                for (final (option, text, enabled) in options)
                  ButtonSegment<T>(
                    value: option,
                    label: Text(text),
                    enabled: enabled,
                  ),
              ],
              selected: {value},
              onSelectionChanged: (picked) =>
                  setState(() => onPick(picked.first)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.exports,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final colors = OwnColors.of(context);
    final exports = widget.exports;
    final songs = widget.songs;
    final done = songs.where((song) => song.lookedUp).length;
    final hearer = widget.hearer;
    // Songs whose words could be heard first (the box is offered for them).
    final hearable = hearer == null
        ? 0
        : planKaraokeBatch(songs, _timing, hear: true).heard.length;
    final hear = hearer != null && _hear && hearable > 0;
    final batch = planKaraokeBatch(songs, _timing, hear: hear);
    final ready = batch.ready;
    final heard = batch.heard;
    final makeable = ready.length + heard.length;
    final videosEach = _shapes.length * _voices.length;
    final videos = makeable * videosEach;
    final withoutVoice = _voices.contains(KaraokeVoice.withoutVoice);
    final remover = exports.removerNow(_remover);
    var estimate = 0;
    var separating = 0;
    // What each voice remover would take for all the songs made.
    var bestSeconds = 0;
    var fastSeconds = 0;
    void countRemovers(int seconds) {
      bestSeconds += exports.separateSeconds(
        seconds,
        remover: VoiceRemover.best,
      );
      fastSeconds += exports.separateSeconds(seconds);
    }

    var fitFirst = 0;
    var fitMb = 0;
    for (final (song, plan) in ready) {
      final seconds = song.track.durationSec.round();
      estimate += exports.estimateSeconds(
        seconds: seconds,
        videos: videosEach,
        withoutVoice: withoutVoice,
        remover: remover,
      );
      if (withoutVoice) {
        separating += exports.separateSeconds(seconds, remover: remover);
      }
      countRemovers(seconds);
      if (plan.fitFirst) {
        fitFirst++;
        estimate += karaokeFitSeconds(seconds, quick: song.source!.quickFit);
        fitMb = song.source!.fitModelMegabytes;
      }
    }
    final hearOnGpu = hearer?.onGpu ?? false;
    var heardSeconds = 0;
    for (final song in heard) {
      final seconds = song.track.durationSec.round();
      heardSeconds += karaokeHearSeconds(seconds, gpu: hearOnGpu);
      estimate +=
          karaokeHearSeconds(seconds, gpu: hearOnGpu) +
          exports.estimateSeconds(
            seconds: seconds,
            videos: videosEach,
            withoutVoice: withoutVoice,
            remover: remover,
          );
      if (withoutVoice) {
        separating += exports.separateSeconds(seconds, remover: remover);
      }
      countRemovers(seconds);
    }
    final gpuAddOn = withoutVoice && exports.gpuAddOnMissing;
    bool possible(KaraokeTiming timing) => songs.any((song) {
      final source = song.source;
      return source != null &&
          planKaraoke(
            source,
            timing,
            seconds: song.track.durationSec.round(),
          ).possible;
    });
    final downloads = [
      // The system's ffmpeg on Linux is no download (0 MB).
      if (!exports.toolReady && exports.toolMegabytes > 0)
        ('the video maker', exports.toolMegabytes),
      if (withoutVoice) ...karaokeRemoverDownloads(exports, remover),
      if (gpuAddOn) ('the GPU add-on', exports.gpuAddOnMegabytes),
      if (fitFirst > 0 && fitMb > 0) ('the fit model', fitMb),
      if (hear && !hearer.bundleReady(HearBundle.hearWords))
        (
          'the models that hear the words',
          hearer.bundleMegabytes(HearBundle.hearWords),
        ),
      // The same add-on hears on the GPU; named once.
      if (hear && hearOnGpu && !gpuAddOn && !hearer.bundleReady(HearBundle.gpu))
        ('the GPU add-on', hearer.bundleMegabytes(HearBundle.gpu)),
    ];
    final downloadMb = downloads.fold(0, (sum, item) => sum + item.$2);
    final folder = KaraokeBatch(
      name: widget.name,
      folder: widget.folder,
    ).folderIn(exports.outputFolder());
    final skipped = batch.skipped;
    final afterHearing = heard.isEmpty
        ? ''
        : ' (${heard.length} after hearing '
              "${heard.length == 1 ? 'its' : 'their'} words)";
    final summary = _lookingUp
        ? (_waitingForVk
              ? 'VK asks to wait a minute before more lyrics; looking up '
                    'again in a minute ($done of ${songs.length}).'
              : 'Looking up lyrics: $done of ${songs.length} songs.')
        : makeable == songs.length
        ? 'All ${songs.length} songs can be made$afterHearing.'
        : '$makeable of ${songs.length} songs can be made$afterHearing; '
              '${skipped.length} skipped.';
    final notes = <String>[
      if (fitFirst > 0)
        '$fitFirst ${fitFirst == 1 ? 'song gets its' : 'songs get their'} '
            'words fitted to the recording first.',
      if (heard.isNotEmpty)
        "${heard.length == 1 ? 'One song gets its' : '${heard.length} songs get their'} "
            'words heard first, '
            '${aboutTime(heardSeconds ~/ heard.length)} a song; a '
            'song with no words heard is skipped then.',
      if (hear && hearer.laterMegabytes > 0)
        'A song not in Russian also downloads Whisper once '
            '(${hearer.laterMegabytes} MB).',
      if (makeable > 0)
        '${videos == 1 ? 'One video' : '$videos videos'}: '
            '${karaokeTimeText(estimate)}'
            '${separating * 2 > estimate ? ', most of it taking the voice out' : ''}. '
            'Songs not saved yet are saved first.',
      if (downloads.isNotEmpty)
        downloads.length == 1
            ? 'The first time, it downloads ${downloads.single.$1} once '
                  '(${downloads.single.$2} MB).'
            : 'The first time, it downloads $downloadMb MB once: '
                  '${karaokeDownloadList(downloads)}.',
      'Saved in ${folder.path}.',
    ];
    final queued = exports.job != null || exports.waiting.isNotEmpty;
    final canExport = !_lookingUp && makeable > 0;
    return AlertDialog(
      key: const ValueKey('karaoke-batch-dialog'),
      title: const Text('Make karaoke videos'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, minWidth: 360),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.name,
                key: const ValueKey('karaoke-batch-name'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.text),
              ),
              const SizedBox(height: 10),
              Text(
                summary,
                key: const ValueKey('karaoke-batch-summary'),
                style: TextStyle(color: colors.dim, fontSize: 13),
              ),
              if (_lookingUp)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: LinearProgressIndicator(
                    key: const ValueKey('karaoke-batch-progress'),
                    value: songs.isEmpty ? null : done / songs.length,
                    minHeight: 2,
                  ),
                ),
              if (!_lookingUp && hearable > 0)
                CheckboxListTile(
                  key: const ValueKey('karaoke-batch-hear'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  value: _hear,
                  onChanged: (on) => setState(() => _hear = on ?? false),
                  title: Text(
                    hearable == 1
                        ? 'Hear the words of the song without timed lyrics '
                              'first'
                        : 'Hear the words of the $hearable songs without '
                              'timed lyrics first',
                  ),
                ),
              if (!_lookingUp && skipped.isNotEmpty) ...[
                TextButton(
                  key: const ValueKey('karaoke-batch-skipped'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => setState(() => _showSkipped = !_showSkipped),
                  child: Text(
                    _showSkipped
                        ? 'Hide the skipped songs'
                        : 'Show the skipped songs',
                  ),
                ),
                if (_showSkipped)
                  for (final song in skipped)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${song.title}: ${song.why}',
                        style: TextStyle(color: colors.dim2, fontSize: 13),
                      ),
                    ),
              ],
              _row(
                'Shape',
                _shape,
                const [
                  (_Pick.first, 'Landscape', true),
                  (_Pick.second, 'Vertical', true),
                  (_Pick.both, 'Both', true),
                ],
                (pick) => _shape = pick,
                'karaoke-shape',
              ),
              Tooltip(
                message: exports.canRemoveVoice
                    ? ''
                    : 'This build cannot take the voice out.',
                child: _row(
                  'Voice',
                  _voice,
                  [
                    (_Pick.first, 'With voice', true),
                    (_Pick.second, 'No voice', exports.canRemoveVoice),
                    (_Pick.both, 'Both', exports.canRemoveVoice),
                  ],
                  (pick) => _voice = pick,
                  'karaoke-voice',
                ),
              ),
              if (withoutVoice && exports.offersBest) ...[
                _row(
                  'Voice remover',
                  remover,
                  [
                    (VoiceRemover.best, 'Best', exports.whyNoBest == null),
                    (VoiceRemover.fast, 'Fast', true),
                  ],
                  (pick) => _remover = pick,
                  'karaoke-remover',
                ),
                if (makeable > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      karaokeRemoverNote(
                        exports,
                        bestSeconds: bestSeconds,
                        fastSeconds: fastSeconds,
                        what: makeable == 1
                            ? 'the song'
                            : 'these $makeable songs',
                      ),
                      key: const ValueKey('karaoke-remover-says'),
                      style: TextStyle(color: colors.dim2, fontSize: 13),
                    ),
                  ),
              ],
              _row(
                'Timing',
                _timing,
                [
                  (KaraokeTiming.automatic, 'Automatic', true),
                  (
                    KaraokeTiming.fitAgain,
                    'Fit again',
                    _lookingUp || possible(KaraokeTiming.fitAgain),
                  ),
                  (
                    KaraokeTiming.ownTimes,
                    'Own times',
                    _lookingUp || possible(KaraokeTiming.ownTimes),
                  ),
                ],
                (pick) => _timing = pick,
                'karaoke-timing',
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  switch (_timing) {
                    KaraokeTiming.automatic =>
                      'Each song as fits it best: its own word times, a fit '
                          'kept for its recording, or a fit made first.',
                    KaraokeTiming.fitAgain =>
                      'Every song is fitted to its recording again first; '
                          'songs that cannot be fitted are skipped.',
                    KaraokeTiming.ownTimes =>
                      "Each song's lyrics with their own timing, never a "
                          'fit; songs without timing of their own are '
                          'skipped.',
                  },
                  key: const ValueKey('karaoke-timing-says'),
                  style: TextStyle(color: colors.dim2, fontSize: 13),
                ),
              ),
              _row(
                'Fill',
                _wholeLine,
                const [
                  (false, 'Word by word', true),
                  (true, 'Whole line', true),
                ],
                (pick) => _wholeLine = pick,
                'karaoke-fill',
              ),
              const SizedBox(height: 16),
              for (final note in notes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    note,
                    style: TextStyle(color: colors.dim2, fontSize: 13),
                  ),
                ),
              if (queued)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Another karaoke video is being made; these start '
                    'after it.',
                    key: const ValueKey('karaoke-waits'),
                    style: TextStyle(color: colors.dim2, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('karaoke-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('karaoke-export'),
          onPressed: canExport
              ? () => Navigator.of(context).pop(
                  KaraokeChoice(
                    shapes: _shapes,
                    voices: _voices,
                    wholeLine: _wholeLine,
                    timing: _timing,
                    hearFirst: hear,
                    remover: lastKaraokeRemover = _remover,
                  ),
                )
              : null,
          child: Text(
            _lookingUp
                ? 'Make the videos'
                : videos == 1
                ? 'Make 1 video'
                : 'Make $videos videos',
          ),
        ),
      ],
    );
  }
}

/// "Karaoke videos..." for the songs [tracks] of the list [name]: the
/// dialog, then every song that can be made into [exports]' queue as one
/// batch, its videos in a subfolder named after the list ([folder] when
/// given; empty: none). [onStarted] runs once the user chose to make them.
Future<void> exportKaraokeBatch(
  BuildContext context, {
  required String name,
  String? folder,
  VoidCallback? onStarted,
  required List<Track> tracks,
  required LyricsController lyrics,
  required KaraokeExports exports,
  LyricsFitter? fitter,
  LyricsHearer? hearer,
  Future<Uint8List?> Function(Track track)? coverOf,
}) async {
  final songs = [
    for (final track in tracks)
      KaraokeBatchSong(
        track,
        early: !track.inLibrary
            ? 'it is not in your library'
            : lyrics.routeKeyOf(track) == null
            ? 'no lyrics source can have its lyrics'
            : null,
      ),
  ];
  final choice = await showKaraokeBatchDialog(
    context,
    name: name,
    folder: folder,
    songs: songs,
    exports: exports,
    hearer: hearer,
    lookUp: (songs, onEach, cancelled, onSlowDown) => lookUpKaraokeSongs(
      lyrics,
      songs,
      fitter: fitter,
      onEach: onEach,
      cancelled: cancelled,
      onSlowDown: onSlowDown,
    ),
  );
  if (choice == null) return;
  onStarted?.call();
  final hear = choice.hearFirst && hearer != null;
  final planned = planKaraokeBatch(songs, choice.timing, hear: hear);
  // In the list's order, songs heard first among the others.
  final making = {
    for (final (song, _) in planned.ready) song,
    ...planned.heard,
  };
  final queued = [
    for (final song in songs)
      if (making.contains(song)) song,
  ];
  if (queued.isEmpty) return;
  final batch = KaraokeBatch(
    name: name,
    folder: folder,
    skipped: planned.skipped,
  );
  // The covers are read first and the songs then queued at once, so Stop
  // cannot come between them and the count is whole before any song ends
  // (review finding).
  final covers = [
    for (final song in queued)
      await (coverOf ?? exports.coverOf)?.call(song.track),
  ];
  // The song's words heard first, then its video made of them.
  KaraokeRequest hearRequest(
    Track track,
    String key,
    Uint8List? cover, {
    KaraokeRequest? Function()? reread,
  }) => KaraokeRequest(
    track: track,
    key: key,
    lines: const [],
    shiftMs: 0,
    shapes: choice.shapes,
    voices: choice.voices,
    cover: cover,
    wholeLine: choice.wholeLine,
    remover: choice.remover,
    hearFirst: karaokeHearFirst(
      hearer: hearer!,
      lyrics: lyrics,
      track: track,
      key: key,
    ),
    reread: reread,
    batch: batch,
  );
  final requests = <KaraokeRequest>[];
  for (final (index, song) in queued.indexed) {
    final track = song.track;
    final source = song.source!;
    final cover = covers[index];
    // Made again when the export starts: lyrics found or heard while it
    // waited count, so a song heard meanwhile is not heard again.
    KaraokeRequest? reread() {
      final now = lyrics.songLyricsOf(track);
      if (now == null || now.key != source.key) return null;
      final again = karaokeSourceFor(now, fitter: fitter);
      return karaokeRequestFor(
            track: track,
            source: again,
            timing: choice.timing,
            choice: choice,
            cover: cover,
            fitter: fitter,
            batch: batch,
          ) ??
          (hear && again.hearable
              ? hearRequest(track, again.key, cover)
              : null);
    }

    final request = planned.heard.contains(song)
        ? hearRequest(track, source.key, cover, reread: reread)
        : karaokeRequestFor(
            track: track,
            source: source,
            timing: choice.timing,
            choice: choice,
            cover: cover,
            fitter: fitter,
            reread: reread,
            batch: batch,
          );
    if (request != null) requests.add(request);
  }
  batch.songs = requests.length;
  requests.forEach(exports.add);
}

/// The album heading's menu (plan 11 F2): "Karaoke videos..." of its songs.
class AlbumHeadingMenu extends StatelessWidget {
  const AlbumHeadingMenu({
    super.key,
    required this.onKaraoke,
    this.icon = Icons.more_horiz,
  });

  final VoidCallback onKaraoke;

  /// The button's icon: the new phone layout's app bar has the upright
  /// overflow dots (plan 17 B8).
  final IconData icon;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    key: const ValueKey('album-menu'),
    tooltip: 'Album',
    icon: Icon(icon),
    itemBuilder: (context) => const [
      PopupMenuItem(
        key: ValueKey('list-karaoke'),
        value: 'karaoke',
        child: Text('Karaoke videos...'),
      ),
    ],
    onSelected: (_) => onKaraoke(),
  );
}
