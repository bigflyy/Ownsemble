/// Where finished karaoke videos go and what they are called (plan 11
/// D1f): Videos\Ownsemble, "Artist - Title (karaoke).mp4" with the
/// variants named in the brackets, a free name when the file exists, and
/// the file put there only whole.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../platform/file_names.dart';
import 'karaoke_script.dart' show KaraokeShape;

export '../platform/file_names.dart' show freeTarget, safeFileNamePart;

/// The file name of one video: "Artist - Title (karaoke).mp4", with
/// ", no voice" and ", vertical" in the brackets for those variants.
String karaokeFileName({
  required String artist,
  required String title,
  required bool withVoice,
  required KaraokeShape shape,
}) {
  final a = artist.trim(), t = title.trim();
  final song = a.isEmpty
      ? t
      : t.isEmpty
      ? a
      : '$a - $t';
  var stem = safeFileNamePart(song);
  if (stem.isEmpty) stem = 'Song';
  final tags = [
    'karaoke',
    if (!withVoice) 'no voice',
    if (shape == KaraokeShape.vertical) 'vertical',
  ];
  return '$stem (${tags.join(', ')}).mp4';
}

/// Moves [source] to a free name for [name] in [folder] and returns where
/// it went. The file appears there only whole: a rename on the same drive;
/// across drives a copy to a ".part" name, then a rename.
File moveIntoPlace(File source, Directory folder, String name) {
  folder.createSync(recursive: true);
  final target = freeTarget(folder, name);
  try {
    return source.renameSync(target.path);
  } on FileSystemException {
    // Another drive: copy beside, then rename.
  }
  final part = File('${target.path}.part');
  final File placed;
  try {
    source.copySync(part.path);
    placed = part.renameSync(target.path);
  } on FileSystemException {
    if (part.existsSync()) part.deleteSync();
    rethrow;
  }
  try {
    source.deleteSync();
  } on FileSystemException {
    // The video is in place; the job folder's copy goes with the folder.
  }
  return placed;
}

/// The folder finished videos go to: Ownsemble in the user's Videos
/// folder (the known folder, which OneDrive or the user may have moved),
/// or in USERPROFILE\Videos when Windows does not say; on Linux the XDG
/// Videos folder.
Directory karaokeVideosFolder() {
  if (!Platform.isWindows) {
    return Directory(p.join(xdgUserFolder('VIDEOS', 'Videos'), 'Ownsemble'));
  }
  final videos =
      knownFolderPath(0x18989B1D, 0x99B5, 0x455B, const [
        0x84, 0x1C, 0xAB, 0x7C, 0x74, 0xE4, 0xDD, 0xFC, //
      ]) ??
      p.join(Platform.environment['USERPROFILE'] ?? '.', 'Videos');
  return Directory(p.join(videos, 'Ownsemble'));
}
