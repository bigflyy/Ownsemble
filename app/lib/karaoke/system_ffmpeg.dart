/// The video maker on Linux (plan 23 C4f; owner, session 133: "Ubuntu's own
/// ffmpeg"): the distribution's ffmpeg on PATH, in place of the trimmed
/// ffmpeg.exe Windows downloads (video_tools.dart). Ubuntu's build has the
/// three parts karaoke_render.dart uses: libx264, the AAC encoder and
/// libass's ass filter. The .deb depends on it.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// What the export says when there is no ffmpeg.
const systemFfmpegMissing =
    'Karaoke videos need ffmpeg. Install it with: sudo apt install ffmpeg';

/// The first executable [name] in [environment]'s PATH, or null.
String? findOnPath(String name, {Map<String, String>? environment}) {
  final path = (environment ?? Platform.environment)['PATH'] ?? '';
  for (final folder in path.split(':')) {
    if (folder.isEmpty) continue;
    final candidate = p.join(folder, name);
    final stat = FileStat.statSync(candidate);
    // Any execute bit (owner, group or others) on a regular file.
    if (stat.type == FileSystemEntityType.file && stat.mode & 0x49 != 0) {
      return candidate;
    }
  }
  return null;
}
