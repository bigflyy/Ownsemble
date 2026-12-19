/// Where the native files the lyrics tools and karaoke use sit in the
/// app's folder, per platform (plan 23 C4a): the one place that names them.
///
/// Windows keeps every DLL beside ownsemble.exe. Linux keeps libraries in
/// lib/ beside the ownsemble program (the bundle's rpath is $ORIGIN/lib)
/// and the helper program beside it; libmpv is the distribution's
/// (libmpv2), found by the system's library search like media_kit does.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// The native files of an app folder.
class NativeFiles {
  /// The files of the app installed in [appDir] (the folder of the running
  /// program), for Windows when [windows], else Linux.
  const NativeFiles(this.appDir, {required this.windows});

  /// The files of the running app.
  factory NativeFiles.ofRunningApp() => NativeFiles(
    p.dirname(Platform.resolvedExecutable),
    windows: Platform.isWindows,
  );

  /// The files of this platform's release build, for the check tools and
  /// tests, which run from app/.
  factory NativeFiles.ofReleaseBuild() => NativeFiles(
    p.absolute(
      Platform.isWindows
          ? p.join('build', 'windows', 'x64', 'runner', 'Release')
          : p.join('build', 'linux', 'x64', 'release', 'bundle'),
    ),
    windows: Platform.isWindows,
  );

  /// The folder of the app's program.
  final String appDir;

  /// Whether these are Windows names.
  final bool windows;

  String get _libDir => windows ? appDir : p.join(appDir, 'lib');

  /// ONNX Runtime's CPU build (Windows: from NuGet, Linux: Microsoft's
  /// release package, kept under its SONAME).
  String get onnxRuntime =>
      p.join(_libDir, windows ? 'onnxruntime.dll' : 'libonnxruntime.so.1');

  /// libmpv for decoding songs (fit, hearing, karaoke audio): the app's own
  /// DLL on Windows, the distribution's library on Linux.
  String get mpv => windows ? p.join(appDir, 'libmpv-2.dll') : 'libmpv.so.2';

  /// The bridge to whisper.cpp (native/whisper_bridge).
  String get whisperBridge => p.join(
    _libDir,
    windows ? 'ownsemble_whisper.dll' : 'libownsemble_whisper.so',
  );

  /// SQLite as the app's build ships it (the check tools open it first).
  String get sqlite3 =>
      p.join(_libDir, windows ? 'sqlite3.dll' : 'libsqlite3.so');

  /// The helper program that hears the words and takes out the voice
  /// (helper/ownsemble_hear.dart).
  String get hearHelper =>
      p.join(appDir, windows ? 'ownsemble_hear.exe' : 'ownsemble_hear');
}
