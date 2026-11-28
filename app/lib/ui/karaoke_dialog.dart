/// "Karaoke video" on the Lyrics place (plan 11 D2, D2a): which lines of
/// the song shown go into the video, the dialog that asks for the shapes,
/// the voice and the fill, and the click's whole flow (hearing the words
/// first when the song has no timed lyrics).
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_exports.dart';
import '../karaoke/karaoke_script.dart';
import '../library/track.dart';
import '../lyrics/heard_lyrics.dart';
import '../lyrics/lyrics.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_hearer.dart';
import '../lyrics/lyrics_sources.dart' show lyricsSourceLabel;
import 'hear_words_ui.dart';
import 'lyrics_page.dart' show lyricsLeadMs;
import 'theme.dart';

/// The lines of the song shown that a karaoke video would show.
class KaraokeSource {
  const KaraokeSource({
    required this.key,
    this.lyrics,
    this.shiftMs = 0,
    this.label = '',
    this.timing = '',
    this.lines,
    this.reason,
    this.hearable = false,
  });

  /// The upload the lines are for.
  final String key;

  /// The lyrics as they show (fitted when a fit is kept); null when the
  /// song has no timed lines to show.
  final Lyrics? lyrics;

  /// The user's offset for these lyrics minus the page's lead.
  final int shiftMs;

  /// Where the lyrics come from ("LRCLIB") and how they are timed
  /// ("fitted to this recording").
  final String label;
  final String timing;

  final KaraokeLines? lines;

  /// Why there are no lines, for the dialog.
  final String? reason;

  /// Whether hearing the words first would give lines (no lines yet, and
  /// the song was not heard as having no singing).
  final bool hearable;

  bool get ready => lines != null && !lines!.isEmpty;
}

/// What the video of the song [lyrics] shows would be made of: the lyrics
/// on show when they are timed; else the words the app heard, when they
/// are; else none, with the reason. Null when no song is shown.
KaraokeSource? karaokeSourceOf(LyricsController lyrics) {
  final key = lyrics.shownKey;
  if (key == null || lyrics.track == null) return null;
  final state = lyrics.state;
  final heard = lyrics.heard;
  KaraokeSource? from(Lyrics shown, {String? note}) {
    final timed = lyrics.timedOf(shown);
    if (!timed.timed) return null;
    final shiftMs = lyrics.offsetOf(shown.source) - lyricsLeadMs;
    final lines = KaraokeLines.of(timed.lines, shiftMs: shiftMs);
    if (lines.isEmpty) return null;
    final timing = shown.source == heardSource
        ? 'times heard by the app'
        : lyrics.isFitted(shown)
        ? 'fitted to this recording'
        : 'their own timing';
    return KaraokeSource(
      key: key,
      lyrics: timed,
      shiftMs: shiftMs,
      label: lyricsSourceLabel(shown.source),
      timing: note == null ? timing : '$timing ($note)',
      lines: lines,
    );
  }

  if (state is LyricsShown) {
    final made = from(state.lyrics);
    if (made != null) return made;
    // Words without times on show: the heard words, when the app heard
    // the song, have times of their own.
    final heardWords = heard?.lyrics;
    if (heardWords != null && state.lyrics.source != heardSource) {
      final usingHeard = from(
        heardWords,
        note: 'the lyrics shown have no timing',
      );
      if (usingHeard != null) return usingHeard;
    }
    final noSinging = heard?.outcome == HeardOutcome.noSinging;
    return KaraokeSource(
      key: key,
      label: lyricsSourceLabel(state.lyrics.source),
      timing: 'words only, no timing',
      reason: noSinging
          ? 'These lyrics have no timing, and the app found no singing to '
                'time them by.'
          : 'These lyrics have no timing.',
      hearable: !noSinging,
    );
  }
  if (heard?.outcome == HeardOutcome.noSinging) {
    return KaraokeSource(
      key: key,
      reason: 'No singing was found in this song, so there are no lines.',
    );
  }
  return switch (state) {
    // Still asked: timed lyrics may come in a moment (review finding).
    LyricsLoading() => KaraokeSource(
      key: key,
      reason: 'The lyrics are still being looked for. Try again in a moment.',
    ),
    LyricsFailed(:final reason) => KaraokeSource(
      key: key,
      reason: 'The lyrics could not be fetched: $reason',
      hearable: true,
    ),
    _ => KaraokeSource(
      key: key,
      reason: 'No timed lyrics were found for this song.',
      hearable: true,
    ),
  };
}

/// What the user chose in the dialog.
class KaraokeChoice {
  const KaraokeChoice({
    required this.shapes,
    required this.voices,
    required this.wholeLine,
    this.hearFirst = false,
  });

  final List<KaraokeShape> shapes;
  final List<KaraokeVoice> voices;
  final bool wholeLine;

  /// Hear the words of the song first, then export with them.
  final bool hearFirst;
}

/// The dialog's choices last time in this run of the app.
KaraokeChoice? _lastChoice;

enum _Both { first, second, both }

List<T> _picked<T>(_Both pick, T first, T second) => switch (pick) {
  _Both.first => [first],
  _Both.second => [second],
  _Both.both => [first, second],
};

/// "about 4 min", "under a minute".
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
  VoidCallback? onChangeLyrics,
}) => showDialog<KaraokeChoice>(
  context: context,
  builder: (context) => KaraokeDialog(
    track: track,
    source: source,
    exports: exports,
    canHear: canHear,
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
    this.onChangeLyrics,
  });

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
    );
    _lastChoice = choice;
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
    final ready = source.ready;
    final blocked = ready || !widget.canHear
        ? null
        : widget.hearBlocked?.call();
    final hearFirst = !ready && widget.canHear && blocked == null;
    final withoutVoice = _voices.contains(KaraokeVoice.withoutVoice);
    final videos = _shapes.length * _voices.length;
    final seconds = track.durationSec.round();
    final estimate = exports.estimateSeconds(
      seconds: seconds,
      videos: videos,
      withoutVoice: withoutVoice,
    );
    final downloads = [
      if (!exports.toolReady) ('the video maker', exports.toolMegabytes),
      if (withoutVoice && !exports.separatorReady)
        ('the voice remover', exports.separatorMegabytes),
    ];
    final downloadMb = downloads.fold(0, (sum, item) => sum + item.$2);
    final lines = source.lines;
    final guessed = lines?.guessedLines ?? 0;
    final total = lines?.lines.length ?? 0;
    final notes = <String>[
      if (ready && !_wholeLine && guessed > 0)
        guessed == total
            ? 'These lyrics time lines, not words: each line fills evenly '
                  'over its time. Fit to recording on the Lyrics place '
                  'gives word times.'
            : '$guessed of $total lines have no word times: their words '
                  'fill evenly over the line.',
      if (blocked != null) 'The words cannot be heard right now: $blocked',
      if (hearFirst)
        'The words are heard first (2 to 5 minutes), then the video is '
            'made.',
      '${videos == 1 ? 'One video' : '$videos videos'}: '
          '${karaokeTimeText(estimate)}'
          '${withoutVoice ? ', most of it taking the voice out' : ''}.'
          '${widget.songStored ? '' : ' The song is saved first.'}',
      if (downloads.isNotEmpty)
        downloads.length == 1
            ? 'The first time, it downloads ${downloads.single.$1} once '
                  '(${downloads.single.$2} MB).'
            : 'The first time, it downloads $downloadMb MB once: '
                  '${downloads.map((item) => '${item.$1} (${item.$2} MB)').join(' and ')}.',
      // The parts and their licences (plan 11 D4); the full texts come
      // with each download (NOTICES.txt in its folder).
      if (downloads.any((item) => item.$1 == 'the video maker'))
        'The video maker is ffmpeg with x264, libass, FreeType, FriBidi, '
            'HarfBuzz and zlib (GPL 2 or later; its source is published with '
            "it in Ownsemble's video-tools-1 release).",
      if (downloads.any((item) => item.$1 == 'the voice remover'))
        'The voice remover is the Inst HQ 4 model from Ultimate Vocal '
            "Remover, downloaded from UVR's own repository.",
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
              if (!ready && source.label.isNotEmpty && source.reason != null)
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
  VoidCallback? onChangeLyrics,
}) async {
  final track = lyrics.track;
  final source = karaokeSourceOf(lyrics);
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
    songStored: exports.isStored?.call(track) ?? true,
    onChangeLyrics: onChangeLyrics,
  );
  if (choice == null || !context.mounted) return;
  var lines = source;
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
  }
  final cover = await exports.coverOf?.call(track);
  exports.add(
    KaraokeRequest(
      track: track,
      key: lines.key,
      lines: lines.lyrics!.lines,
      shiftMs: lines.shiftMs,
      shapes: choice.shapes,
      voices: choice.voices,
      cover: cover,
      wholeLine: choice.wholeLine,
    ),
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
    this.onChangeLyrics,
  });

  final LyricsController lyrics;
  final KaraokeExports exports;
  final bool compact;
  final LyricsHearer? hearer;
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
