/// "Karaoke video" on the Lyrics place (plan 11 D2, D2a): the dialog that
/// asks for the shapes, the voice, the timing and the fill, and the
/// click's whole flow (hearing the words first when the song has no timed
/// lyrics; the words fitted to the recording first, in the export, when
/// the timing asks for it). Which lines go into the video:
/// karaoke_source.dart.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../karaoke/instrumental_job.dart' show VoiceRemover;
import '../karaoke/karaoke_batch.dart';
import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_exports.dart';
import '../karaoke/karaoke_script.dart';
import '../library/track.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_fitter.dart';
import '../lyrics/lyrics_hearer.dart';
import '../platform/work_rates.dart';
import 'hear_words_ui.dart';
import 'karaoke_source.dart';
import 'theme.dart';

export 'karaoke_source.dart';

/// What the user chose in the dialog.
class KaraokeChoice {
  const KaraokeChoice({
    required this.shapes,
    required this.voices,
    required this.wholeLine,
    this.hearFirst = false,
    this.timing = KaraokeTiming.automatic,
    this.remover = VoiceRemover.fast,
  });

  final List<KaraokeShape> shapes;
  final List<KaraokeVoice> voices;
  final bool wholeLine;

  /// The voice remover asked for (plan 11 D1e); the export takes Fast when
  /// Best cannot run then.
  final VoiceRemover remover;

  /// How the lines are timed (D2a); not kept for the next dialog, which
  /// starts at Automatic: a choice made for one song says nothing about
  /// the next.
  final KaraokeTiming timing;

  /// Hear the words of the song first, then export with them.
  final bool hearFirst;
}

/// The dialog's choices last time in this run of the app.
KaraokeChoice? _lastChoice;

/// The voice remover picked last in either karaoke dialog in this run of
/// the app (plan 11 D1e); Best before any pick.
VoiceRemover lastKaraokeRemover = VoiceRemover.best;

/// "about 25 s", "about 1 min 20 s", "about 4 min": a voice remover's time,
/// finer than [karaokeTimeText].
String karaokeShortTime(int seconds) => aboutTime(seconds);

/// The line under the Voice remover row: what each one takes for [what]
/// ("this song", "these 18 songs"), or why Best cannot run now.
String karaokeRemoverNote(
  KaraokeExports exports, {
  required int bestSeconds,
  required int fastSeconds,
  required String what,
}) {
  final why = exports.whyNoBest;
  if (why != null) {
    return 'Best needs the GPU: $why. Fast takes the voice out of $what '
        'in ${karaokeShortTime(fastSeconds)}.';
  }
  return 'Best takes the voice out more cleanly: '
      '${karaokeShortTime(bestSeconds)} for $what. Fast: '
      '${karaokeShortTime(fastSeconds)}, with a little more voice left.';
}

/// The voice removers an export without the voice still needs to
/// download: Best's model when [remover] is Best, and Inst HQ 4 in any case
/// (Fast, and Best's fallback when the GPU fails).
List<(String, int)> karaokeRemoverDownloads(
  KaraokeExports exports,
  VoiceRemover remover,
) => [
  if (remover == VoiceRemover.best && !exports.bestReady)
    ('the Best voice remover', exports.bestMegabytes),
  if (!exports.separatorReady)
    (
      exports.offersBest ? 'the Fast voice remover' : 'the voice remover',
      exports.separatorMegabytes,
    ),
];

/// The licence lines of the voice removers in [downloads] (plan 11 D4).
List<String> karaokeRemoverLicences(List<(String, int)> downloads) {
  bool has(String name) => downloads.any((item) => item.$1 == name);
  return [
    if (has('the Best voice remover'))
      "The Best voice remover is Unwa's Mel-Band RoFormer InstVoc Duality "
          "V2, converted to ONNX and published in Ownsemble's "
          'voice-remover-1 release; its author states no licence.',
    if (has('the voice remover') || has('the Fast voice remover'))
      '${has('the Fast voice remover') ? 'The Fast voice remover' : 'The voice remover'} '
          'is the Inst HQ 4 model from Ultimate Vocal Remover, downloaded '
          "from UVR's own repository.",
  ];
}

enum _Both { first, second, both }

List<T> _picked<T>(_Both pick, T first, T second) => switch (pick) {
  _Both.first => [first],
  _Both.second => [second],
  _Both.both => [first, second],
};

/// "about 4 min", "under a minute".
/// "a (1 MB), b (2 MB) and c (3 MB)".
String karaokeDownloadList(List<(String, int)> downloads) {
  final named = [for (final (name, mb) in downloads) '$name ($mb MB)'];
  return named.length < 2
      ? named.join()
      : '${named.sublist(0, named.length - 1).join(', ')} and ${named.last}';
}

String karaokeTimeText(int seconds) =>
    seconds < 60 ? 'under a minute' : 'about ${(seconds / 60).round()} min';

/// Asks how to make the video of [track] from [source]. [canHear]: the app
/// can hear the words first when [source] has no lines.
Future<KaraokeChoice?> showKaraokeDialog(
  BuildContext context, {
  required Track track,
  required KaraokeSource source,
  required KaraokeExports exports,
  required bool canHear,
  String? Function()? hearBlocked,
  Listenable? hearChanges,
  bool songStored = true,
  bool hearOnGpu = false,
  VoidCallback? onChangeLyrics,
}) => showDialog<KaraokeChoice>(
  context: context,
  builder: (context) => KaraokeDialog(
    track: track,
    source: source,
    exports: exports,
    canHear: canHear,
    hearOnGpu: hearOnGpu,
    hearBlocked: hearBlocked,
    hearChanges: hearChanges,
    songStored: songStored,
    onChangeLyrics: onChangeLyrics,
  ),
);

class KaraokeDialog extends StatefulWidget {
  const KaraokeDialog({
    super.key,
    required this.track,
    required this.source,
    required this.exports,
    required this.canHear,
    this.hearBlocked,
    this.hearChanges,
    this.songStored = true,
    this.hearOnGpu = false,
    this.onChangeLyrics,
  });

  /// Whether hearing the words would run on the GPU (for its time).
  final bool hearOnGpu;

  final Track track;
  final KaraokeSource source;
  final KaraokeExports exports;

  /// Whether the app can hear the words first when [source] has no lines.
  final bool canHear;

  /// Why hearing cannot start right now (another song heard, a fit or a
  /// karaoke export running); null when it can. Read on every build.
  final String? Function()? hearBlocked;

  /// Tells the dialog when [hearBlocked] may have changed.
  final Listenable? hearChanges;
  final bool songStored;
  final VoidCallback? onChangeLyrics;

  @override
  State<KaraokeDialog> createState() => _KaraokeDialogState();
}

class _KaraokeDialogState extends State<KaraokeDialog> {
  late _Both _shape;
  late _Both _voice;
  late bool _wholeLine;
  var _timing = KaraokeTiming.automatic;
  var _remover = lastKaraokeRemover;

  @override
  void initState() {
    super.initState();
    final last = _lastChoice;
    _Both of<T>(List<T>? picked, T first) => picked == null
        ? _Both.first
        : picked.length > 1
        ? _Both.both
        : picked.single == first
        ? _Both.first
        : _Both.second;
    _shape = of(last?.shapes, KaraokeShape.landscape);
    _voice = widget.exports.canRemoveVoice
        ? of(last?.voices, KaraokeVoice.withVoice)
        : _Both.first;
    _wholeLine = last?.wholeLine ?? false;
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
          // Scrolls sideways in a narrow window instead of overflowing.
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

  void _done({bool hearFirst = false}) {
    final choice = KaraokeChoice(
      shapes: _shapes,
      voices: _voices,
      wholeLine: _wholeLine,
      hearFirst: hearFirst,
      timing: _timing,
      remover: _remover,
    );
    _lastChoice = choice;
    lastKaraokeRemover = _remover;
    Navigator.of(context).pop(choice);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // The notes follow an export or a hearing that ends meanwhile.
    listenable: Listenable.merge([widget.exports, ?widget.hearChanges]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final colors = OwnColors.of(context);
    final exports = widget.exports;
    final source = widget.source;
    final track = widget.track;
    final seconds = track.durationSec.round();
    // The Timing row shows when the song has lines or can get them by a
    // fit; otherwise the words can only be heard first.
    final offerTiming = source.ready || source.fitLyrics != null;
    final plan = planKaraoke(source, _timing, seconds: seconds);
    final ready = offerTiming && plan.possible;
    final blocked = ready || !widget.canHear
        ? null
        : widget.hearBlocked?.call();
    // Also when the Timing row shows but nothing can be made from it (plain
    // words an earlier fit found not to match).
    final hearFirst = !ready && widget.canHear && blocked == null;
    final withoutVoice = _voices.contains(KaraokeVoice.withoutVoice);
    final remover = exports.removerNow(_remover);
    final videos = _shapes.length * _voices.length;
    final estimate =
        exports.estimateSeconds(
          seconds: seconds,
          videos: videos,
          withoutVoice: withoutVoice,
          remover: remover,
        ) +
        (ready && plan.fitFirst
            ? karaokeFitSeconds(seconds, quick: source.quickFit)
            : 0);
    final downloads = [
      // The system's ffmpeg on Linux is no download (0 MB).
      if (!exports.toolReady && exports.toolMegabytes > 0)
        ('the video maker', exports.toolMegabytes),
      if (withoutVoice) ...karaokeRemoverDownloads(exports, remover),
      if (withoutVoice && exports.gpuAddOnMissing)
        ('the GPU add-on', exports.gpuAddOnMegabytes),
      if (ready && plan.fitFirst && source.fitModelMegabytes > 0)
        ('the fit model', source.fitModelMegabytes),
    ];
    final downloadMb = downloads.fold(0, (sum, item) => sum + item.$2);
    final lines = ready && !plan.fitFirst
        ? KaraokeLines.of(plan.lines!, shiftMs: plan.shiftMs)
        : null;
    final guessed = lines?.guessedLines ?? 0;
    final total = lines?.lines.length ?? 0;
    final notes = <String>[
      if (lines != null && !_wholeLine && guessed > 0)
        guessed == total
            ? 'These lyrics time lines, not words: each line lights whole '
                  'when it is sung, as on the Lyrics place.'
            : '$guessed of $total lines have no word times: they light '
                  'whole, as on the Lyrics place.',
      if (blocked != null) 'The words cannot be heard right now: $blocked',
      if (hearFirst)
        'The words are heard first '
            '(${aboutTime(workSeconds(hearKind(gpu: widget.hearOnGpu), seconds))}), '
            'then the video is made.',
      '${videos == 1 ? 'One video' : '$videos videos'}: '
          '${karaokeTimeText(estimate)}'
          '${withoutVoice && exports.separateSeconds(seconds, remover: remover) * 2 > estimate ? ', most of it taking the voice out' : ''}.'
          '${widget.songStored ? '' : ' The song is saved first.'}',
      if (downloads.isNotEmpty)
        downloads.length == 1
            ? 'The first time, it downloads ${downloads.single.$1} once '
                  '(${downloads.single.$2} MB).'
            : 'The first time, it downloads $downloadMb MB once: '
                  '${karaokeDownloadList(downloads)}.',
      // The parts and their licences (plan 11 D4); the full texts come
      // with each download (NOTICES.txt in its folder).
      if (downloads.any((item) => item.$1 == 'the video maker'))
        'The video maker is ffmpeg with x264, libass, FreeType, FriBidi, '
            'HarfBuzz and zlib (GPL 2 or later; its source is published with '
            "it in Ownsemble's video-tools-1 release).",
      ...karaokeRemoverLicences(downloads),
      if (downloads.any((item) => item.$1 == 'the GPU add-on'))
        Platform.isWindows
            ? 'The GPU add-on is ONNX Runtime (MIT) and DirectML (Microsoft): '
                  'the voice comes out about ten times faster on the GPU; Hear '
                  'the words uses it too. If the GPU fails, the CPU takes over.'
            // Linux (plan 23 C4e): 5-7x the CPU on song #57.
            : "The GPU add-on is ONNX Runtime's WebGPU plugin (MIT, with "
                  "Dawn) and whisper.cpp's Vulkan library (MIT): the voice "
                  'comes out about six times faster on the GPU; Hear the '
                  'words uses it too. If the GPU fails, the CPU takes over.',
      if (downloads.any((item) => item.$1 == 'the fit model'))
        'The fit model is MMS_FA (Pratap et al., Meta AI, 2023), for '
            'non-commercial use (CC BY-NC 4.0).',
      'Saved in ${exports.outputFolder().path}.',
    ];
    final queued = exports.job != null || exports.waiting.isNotEmpty;
    final waitsFor = queued ? null : exports.busyElsewhere?.call();
    final canExport = ready || hearFirst;
    return AlertDialog(
      key: const ValueKey('karaoke-dialog'),
      title: const Text('Make a karaoke video'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, minWidth: 360),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                track.artist.isEmpty
                    ? track.title
                    : '${track.artist} - ${track.title}',
                key: const ValueKey('karaoke-song'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.text),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      source.label.isEmpty
                          ? (source.reason ?? '')
                          : 'Lyrics: ${source.label}, ${source.timing}',
                      key: const ValueKey('karaoke-lyrics'),
                      style: TextStyle(color: colors.dim, fontSize: 13),
                    ),
                  ),
                  if (widget.onChangeLyrics != null)
                    TextButton(
                      key: const ValueKey('karaoke-change-lyrics'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onChangeLyrics!();
                      },
                      child: const Text('Change...'),
                    ),
                ],
              ),
              if (!offerTiming &&
                  source.label.isNotEmpty &&
                  source.reason != null)
                Text(
                  source.reason!,
                  key: const ValueKey('karaoke-reason'),
                  style: TextStyle(color: colors.dim, fontSize: 13),
                ),
              _row(
                'Shape',
                _shape,
                const [
                  (_Both.first, 'Landscape', true),
                  (_Both.second, 'Vertical', true),
                  (_Both.both, 'Both', true),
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
                    (_Both.first, 'With voice', true),
                    (_Both.second, 'No voice', exports.canRemoveVoice),
                    (_Both.both, 'Both', exports.canRemoveVoice),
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
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    karaokeRemoverNote(
                      exports,
                      bestSeconds: exports.separateSeconds(
                        seconds,
                        remover: VoiceRemover.best,
                      ),
                      fastSeconds: exports.separateSeconds(seconds),
                      what: 'this song',
                    ),
                    key: const ValueKey('karaoke-remover-says'),
                    style: TextStyle(color: colors.dim2, fontSize: 13),
                  ),
                ),
              ],
              if (offerTiming) ...[
                _row(
                  'Timing',
                  _timing,
                  [
                    (KaraokeTiming.automatic, 'Automatic', true),
                    (
                      KaraokeTiming.fitAgain,
                      'Fit again',
                      planKaraoke(
                        source,
                        KaraokeTiming.fitAgain,
                        seconds: seconds,
                      ).possible,
                    ),
                    (
                      KaraokeTiming.ownTimes,
                      'Own times',
                      planKaraoke(
                        source,
                        KaraokeTiming.ownTimes,
                        seconds: seconds,
                      ).possible,
                    ),
                  ],
                  (pick) => _timing = pick,
                  'karaoke-timing',
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    plan.explain,
                    key: const ValueKey('karaoke-timing-says'),
                    style: TextStyle(color: colors.dim2, fontSize: 13),
                  ),
                ),
              ],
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
              if (queued || waitsFor != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    queued
                        ? 'Another karaoke video is being made; this one '
                              'starts after it.'
                        : 'It starts when this ends: $waitsFor.',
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
          onPressed: canExport ? () => _done(hearFirst: hearFirst) : null,
          child: Text(
            hearFirst
                ? 'Hear the words, then make it'
                : videos == 1
                ? 'Make the video'
                : 'Make $videos videos',
          ),
        ),
      ],
    );
  }
}

/// A click on "Karaoke video" for the song [lyrics] shows: the dialog,
/// the words heard first when asked, and the export added to [exports].
Future<void> exportShownKaraoke(
  BuildContext context, {
  required LyricsController lyrics,
  required KaraokeExports exports,
  LyricsHearer? hearer,
  LyricsFitter? fitter,
  VoidCallback? onChangeLyrics,
}) async {
  final track = lyrics.track;
  final source = karaokeSourceOf(lyrics, fitter: fitter);
  if (track == null || source == null) return;
  final messenger = ScaffoldMessenger.of(context);
  final canHear = hearer != null && track.inLibrary && source.hearable;
  final choice = await showKaraokeDialog(
    context,
    track: track,
    source: source,
    exports: exports,
    canHear: canHear,
    // Hearing refuses to start beside another heavy job (review finding).
    hearBlocked: hearer == null
        ? null
        : () => hearer.job != null
              ? 'another song is being heard.'
              : hearer.busyElsewhere?.call(),
    hearChanges: hearer,
    hearOnGpu: hearer?.onGpu ?? false,
    songStored: exports.isStored?.call(track) ?? true,
    onChangeLyrics: onChangeLyrics,
  );
  if (choice == null || !context.mounted) return;
  var lines = source;
  var timing = choice.timing;
  if (choice.hearFirst) {
    void say(String text) => messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
    const moved =
        'Another song is shown now, so no karaoke video was made. Open its '
        'Lyrics place to make one.';
    if (lyrics.shownKey != source.key) return say(moved);
    final outcome = await hearShownWords(context, hearer!, forKey: source.key);
    // Declined, refused or stopped: hearShownWords said why.
    if (outcome is! HearDone) return;
    if (lyrics.shownKey != source.key) return say(moved);
    final after = karaokeSourceOf(lyrics);
    if (after == null || !after.ready) {
      return say('No timed words were heard, so no video was made.');
    }
    lines = after;
    timing = KaraokeTiming.automatic;
  }
  final cover = await exports.coverOf?.call(track);
  final made = lines;
  final chosenTiming = timing;
  // Made again when the export starts: a fit or a lyrics choice made while
  // it waited counts (plan 11 F1).
  KaraokeRequest? reread() {
    final song = lyrics.songLyricsOf(track);
    if (song == null || song.key != made.key) return null;
    return karaokeRequestFor(
      track: track,
      source: karaokeSourceFor(song, fitter: fitter),
      timing: chosenTiming,
      choice: choice,
      cover: cover,
      fitter: fitter,
    );
  }

  final request = karaokeRequestFor(
    track: track,
    source: made,
    timing: chosenTiming,
    choice: choice,
    cover: cover,
    fitter: fitter,
    reread: reread,
  );
  if (request != null) exports.add(request);
}

/// The export of [track] from [source] as [choice] and [timing] ask; null
/// when [timing] gives nothing for it. With [fitter], words the timing
/// asks to fit are fitted in the export, after the song is saved: the fit
/// waits in the queue like the rest and shows in the karaoke row.
KaraokeRequest? karaokeRequestFor({
  required Track track,
  required KaraokeSource source,
  required KaraokeTiming timing,
  required KaraokeChoice choice,
  Uint8List? cover,
  LyricsFitter? fitter,
  KaraokeRequest? Function()? reread,
  KaraokeBatch? batch,
}) {
  final plan = planKaraoke(source, timing, seconds: track.durationSec.round());
  if (!plan.possible) return null;
  return KaraokeRequest(
    track: track,
    key: source.key,
    lines: plan.lines!,
    shiftMs: plan.shiftMs,
    shapes: choice.shapes,
    voices: choice.voices,
    cover: cover,
    wholeLine: choice.wholeLine,
    remover: choice.remover,
    fitFirst: plan.fitFirst && fitter != null
        ? karaokeFitFirst(fitter, track, source)
        : null,
    reread: reread,
    batch: batch,
  );
}

/// Reads the first stored cover of [urls] ([pathOf] gives the stored file
/// of a link); null when none is stored or it cannot be read.
Future<Uint8List?> readStoredCover(
  List<String> urls,
  String? Function(String url) pathOf,
) async {
  for (final url in urls) {
    final path = pathOf(url);
    if (path == null) continue;
    try {
      return await File(path).readAsBytes();
    } on FileSystemException {
      continue;
    }
  }
  return null;
}

/// "Karaoke video" in the Lyrics heading (plan 11 D2): opens the dialog
/// for the song shown; an icon with its words in the tooltip when
/// [compact] (the heading's rule: words for all buttons or none).
class KaraokeHeadingButton extends StatelessWidget {
  const KaraokeHeadingButton({
    super.key,
    required this.lyrics,
    required this.exports,
    required this.compact,
    this.hearer,
    this.fitter,
    this.onChangeLyrics,
  });

  final LyricsController lyrics;
  final KaraokeExports exports;
  final bool compact;
  final LyricsHearer? hearer;
  final LyricsFitter? fitter;
  final VoidCallback? onChangeLyrics;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lyrics,
    builder: (context, _) {
      final track = lyrics.track;
      if (track == null || lyrics.shownKey == null) {
        return const SizedBox.shrink();
      }
      final tooltip = track.inLibrary
          ? 'Make a karaoke video of this song with its lyrics'
          : 'Add the song to your library to make a karaoke video';
      final onPressed = track.inLibrary
          ? () => unawaited(
              exportShownKaraoke(
                context,
                lyrics: lyrics,
                exports: exports,
                hearer: hearer,
                fitter: fitter,
                onChangeLyrics: onChangeLyrics,
              ),
            )
          : null;
      if (compact) {
        return IconButton(
          key: const ValueKey('lyrics-karaoke'),
          tooltip: 'Karaoke video: $tooltip',
          onPressed: onPressed,
          icon: const Icon(Icons.movie_outlined),
        );
      }
      return Tooltip(
        message: tooltip,
        child: TextButton.icon(
          key: const ValueKey('lyrics-karaoke'),
          onPressed: onPressed,
          icon: const Icon(Icons.movie_outlined, size: 20),
          label: const Text('Karaoke video'),
        ),
      );
    },
  );
}
