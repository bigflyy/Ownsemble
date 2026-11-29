/// "Karaoke videos..." for a playlist or an album (plan 11 F2): one dialog
/// for all its songs. It looks up each song's lyrics (one at a time: VK
/// refuses many asks in a row), says how many songs can be made and which
/// are skipped and why, asks the shapes, the voice, the timing and the
/// fill once, and puts every song that can be made into the export queue.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../karaoke/karaoke_batch.dart';
import '../karaoke/karaoke_exporter.dart';
import '../karaoke/karaoke_exports.dart';
import '../karaoke/karaoke_script.dart' show KaraokeShape;
import '../library/track.dart';
import '../lyrics/lyrics_controller.dart';
import '../lyrics/lyrics_fitter.dart';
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
/// made, and the songs skipped with the reason.
({List<(KaraokeBatchSong, KaraokePlan)> ready, List<KaraokeSkip> skipped})
planKaraokeBatch(List<KaraokeBatchSong> songs, KaraokeTiming timing) {
  final ready = <(KaraokeBatchSong, KaraokePlan)>[];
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
  return (ready: ready, skipped: skipped);
}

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
  required List<KaraokeBatchSong> songs,
  required KaraokeExports exports,
  required Future<void> Function(
    List<KaraokeBatchSong> songs,
    VoidCallback onEach,
    bool Function() cancelled,
    void Function(bool waiting) onSlowDown,
  )
  lookUp,
}) => showDialog<KaraokeChoice>(
  context: context,
  builder: (context) => KaraokeBatchDialog(
    name: name,
    songs: songs,
    exports: exports,
    lookUp: lookUp,
  ),
);

class KaraokeBatchDialog extends StatefulWidget {
  const KaraokeBatchDialog({
    super.key,
    required this.name,
    required this.songs,
    required this.exports,
    required this.lookUp,
  });

  final String name;
  final List<KaraokeBatchSong> songs;
  final KaraokeExports exports;
  final Future<void> Function(
    List<KaraokeBatchSong> songs,
    VoidCallback onEach,
    bool Function() cancelled,
    void Function(bool waiting) onSlowDown,
  )
  lookUp;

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
  var _wholeLine = false;
  var _timing = KaraokeTiming.automatic;
  var _closed = false;
  var _lookingUp = true;
  var _waitingForVk = false;
  var _showSkipped = false;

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
    final batch = planKaraokeBatch(songs, _timing);
    final ready = batch.ready;
    final videosEach = _shapes.length * _voices.length;
    final videos = ready.length * videosEach;
    final withoutVoice = _voices.contains(KaraokeVoice.withoutVoice);
    var estimate = 0;
    var separating = 0;
    var fitFirst = 0;
    var fitMb = 0;
    for (final (song, plan) in ready) {
      final seconds = song.track.durationSec.round();
      estimate += exports.estimateSeconds(
        seconds: seconds,
        videos: videosEach,
        withoutVoice: withoutVoice,
      );
      if (withoutVoice) separating += exports.separateSeconds(seconds);
      if (plan.fitFirst) {
        fitFirst++;
        estimate += karaokeFitSeconds(seconds, quick: song.source!.quickFit);
        fitMb = song.source!.fitModelMegabytes;
      }
    }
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
      if (!exports.toolReady) ('the video maker', exports.toolMegabytes),
      if (withoutVoice && !exports.separatorReady)
        ('the voice remover', exports.separatorMegabytes),
      if (withoutVoice && exports.gpuAddOnMissing)
        ('the GPU add-on', exports.gpuAddOnMegabytes),
      if (fitFirst > 0 && fitMb > 0) ('the fit model', fitMb),
    ];
    final downloadMb = downloads.fold(0, (sum, item) => sum + item.$2);
    final folder = KaraokeBatch(name: widget.name)
        .folderIn(exports.outputFolder());
    final skipped = batch.skipped;
    final summary = _lookingUp
        ? (_waitingForVk
              ? 'VK asks to wait a minute before more lyrics; looking up '
                    'again in a minute ($done of ${songs.length}).'
              : 'Looking up lyrics: $done of ${songs.length} songs.')
        : ready.length == songs.length
        ? 'All ${songs.length} songs can be made.'
        : '${ready.length} of ${songs.length} songs can be made; '
              '${skipped.length} skipped.';
    final notes = <String>[
      if (fitFirst > 0)
        '$fitFirst ${fitFirst == 1 ? 'song gets its' : 'songs get their'} '
            'words fitted to the recording first.',
      if (ready.isNotEmpty)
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
    final canExport = !_lookingUp && ready.isNotEmpty;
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
/// batch, its videos in a subfolder named after the list.
Future<void> exportKaraokeBatch(
  BuildContext context, {
  required String name,
  required List<Track> tracks,
  required LyricsController lyrics,
  required KaraokeExports exports,
  LyricsFitter? fitter,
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
    songs: songs,
    exports: exports,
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
  final planned = planKaraokeBatch(songs, choice.timing);
  if (planned.ready.isEmpty) return;
  final batch = KaraokeBatch(name: name, skipped: planned.skipped);
  // The covers are read first and the songs then queued at once, so Stop
  // cannot come between them and the count is whole before any song ends
  // (review finding).
  final covers = [
    for (final (song, _) in planned.ready)
      await (coverOf ?? exports.coverOf)?.call(song.track),
  ];
  final requests = <KaraokeRequest>[];
  for (final (index, (song, _)) in planned.ready.indexed) {
    final track = song.track;
    final source = song.source!;
    final cover = covers[index];
    KaraokeRequest? reread() {
      final now = lyrics.songLyricsOf(track);
      if (now == null || now.key != source.key) return null;
      return karaokeRequestFor(
        track: track,
        source: karaokeSourceFor(now, fitter: fitter),
        timing: choice.timing,
        choice: choice,
        cover: cover,
        fitter: fitter,
        batch: batch,
      );
    }

    final request = karaokeRequestFor(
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
  const AlbumHeadingMenu({super.key, required this.onKaraoke});

  final VoidCallback onKaraoke;

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    key: const ValueKey('album-menu'),
    tooltip: 'Album',
    icon: const Icon(Icons.more_horiz),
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
