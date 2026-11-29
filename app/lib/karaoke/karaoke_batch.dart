/// Karaoke videos of many songs asked for at once (plan 11 F2): the songs
/// of a playlist or an album go into the export queue one by one, and the
/// batch counts what came of them for the status bar row.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'karaoke_files.dart' show safeFileNamePart;

/// A song of a batch that got no video, and why.
typedef KaraokeSkip = ({String title, String why});

/// The videos of one playlist or album, exported together.
class KaraokeBatch {
  KaraokeBatch({
    required this.name,
    String? folder,
    Iterable<KaraokeSkip> skipped = const [],
  }) : folder = folder ?? name,
       skipped = [...skipped];

  /// The playlist's or album's name, as shown; for songs picked elsewhere,
  /// "5 picked songs" (plan 11 F3).
  final String name;

  /// The subfolder's name, by default [name]; empty: no subfolder (songs
  /// picked outside a playlist or album).
  final String folder;

  /// How many songs were put into the queue.
  var songs = 0;

  /// The songs left out before the queue (no lyrics, not in the library),
  /// and songs whose words were heard first with none found (plan 11 F2b).
  final List<KaraokeSkip> skipped;

  /// The videos made so far.
  final made = <File>[];

  /// Songs whose export failed, with the reason.
  final failed = <KaraokeSkip>[];

  /// Songs that ended (made, failed or stopped).
  var ended = 0;

  /// Stop was pressed: the songs still waiting were dropped.
  var stopped = false;

  /// No song of the batch is left to run.
  bool get finished => stopped || ended >= songs;

  /// The folder for the batch's videos inside [root]: a subfolder named
  /// after the playlist or album ([folder]), so many videos do not mix
  /// with others.
  /// At most 60 characters, so the folder and a long video name stay
  /// under Windows' old 260-character path limit (review finding).
  Directory folderIn(Directory root) {
    final part = safeFileNamePart(folder, max: 60);
    return part.isEmpty ? root : Directory(p.join(root.path, part));
  }

  /// One line for the status bar row once it is [finished].
  String summary() {
    String count(int n, String one, String many) => n == 1 ? one : '$n $many';
    final parts = [
      count(made.length, '1 video made', 'videos made'),
      if (failed.isNotEmpty)
        count(failed.length, '1 song failed', 'songs failed'),
      if (skipped.isNotEmpty)
        count(skipped.length, '1 song skipped', 'songs skipped'),
    ];
    return 'Karaoke videos of $name${stopped ? ' stopped' : ''}: '
        '${parts.join(', ')}.';
  }

  /// The songs that got no video, for the row's tooltip: one per line.
  String details() => [
    for (final song in failed) '${song.title}: ${song.why}',
    for (final song in skipped) '${song.title}: ${song.why}',
  ].join('\n');
}
