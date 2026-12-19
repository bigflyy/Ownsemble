/// What this platform offers (plan 14 B1): the one place that says which
/// Windows-only parts of the app may be reached, and where the data folder
/// is. main.dart asks here instead of testing the platform itself, so a
/// part missing on Android is never built, started or shown there.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// The platforms the app tells apart.
enum AppPlatform { windows, android, linux, other }

/// The platform this process runs on.
AppPlatform get currentPlatform => Platform.isWindows
    ? AppPlatform.windows
    : Platform.isAndroid
    ? AppPlatform.android
    : Platform.isLinux
    ? AppPlatform.linux
    : AppPlatform.other;

/// How VK sessions are kept between runs.
enum SessionKeeping {
  /// Encrypted by Windows for this Windows user (DPAPI, vk_session.dart).
  windowsDpapi,

  /// Sealed by a key in Android's Keystore (sealed_session_folder.dart).
  androidKeystore,

  /// Sealed by a key kept in the desktop's Secret Service, the login keyring
  /// on Ubuntu (lib/platform/secret_service_cipher.dart).
  linuxSecretService,

  /// Not kept: a login lasts until the app closes.
  thisRunOnly,
}

/// Which of the app's platform-bound parts this platform has.
class PlatformFeatures {
  const PlatformFeatures({
    required this.platform,
    required this.tray,
    required this.startWithSystem,
    required this.sessions,
    required this.lyricsTools,
    required this.karaoke,
    required this.readableFiles,
    required this.backup,
    required this.openFolders,
    required this.phoneLayout,
    this.mediaSession = false,
    this.systemVideoMaker = false,
  });

  /// What [platform] offers.
  factory PlatformFeatures.of(AppPlatform platform) => switch (platform) {
    AppPlatform.windows => const PlatformFeatures(
      platform: AppPlatform.windows,
      tray: true,
      startWithSystem: true,
      sessions: SessionKeeping.windowsDpapi,
      lyricsTools: true,
      karaoke: true,
      readableFiles: true,
      backup: true,
      openFolders: true,
      phoneLayout: false,
    ),
    // Plan 14, first version: library and playback only.
    AppPlatform.android => const PlatformFeatures(
      platform: AppPlatform.android,
      tray: false,
      startWithSystem: false,
      sessions: SessionKeeping.androidKeystore,
      lyricsTools: false,
      karaoke: false,
      readableFiles: false,
      backup: false,
      openFolders: false,
      phoneLayout: true,
      mediaSession: true,
    ),
    // Plan 23: library, playback, the VK login, the tray, the start at
    // login, and the lyrics tools and karaoke (C4).
    AppPlatform.linux => const PlatformFeatures(
      platform: AppPlatform.linux,
      tray: true,
      startWithSystem: true,
      sessions: SessionKeeping.linuxSecretService,
      lyricsTools: true,
      karaoke: true,
      readableFiles: false,
      backup: false,
      openFolders: true,
      phoneLayout: false,
      systemVideoMaker: true,
    ),
    AppPlatform.other => const PlatformFeatures(
      platform: AppPlatform.other,
      tray: false,
      startWithSystem: false,
      sessions: SessionKeeping.thisRunOnly,
      lyricsTools: false,
      karaoke: false,
      readableFiles: false,
      backup: false,
      openFolders: true,
      phoneLayout: false,
    ),
  };

  /// What the platform this process runs on offers.
  static final PlatformFeatures current = PlatformFeatures.of(currentPlatform);

  final AppPlatform platform;

  /// The tray icon, and the close button hiding the window into it
  /// (lib/platform/app_tray.dart, the runners' tray channel).
  final bool tray;

  /// Start at sign-in: the Run key on Windows (lib/platform/auto_start.dart),
  /// an autostart file on Linux (lib/platform/desktop_auto_start.dart).
  final bool startWithSystem;

  /// How VK sessions from the login window are kept between runs.
  final SessionKeeping sessions;

  /// Hear the words and Fit to this recording: ONNX Runtime, libmpv and
  /// the hear helper (lib/platform/native_files.dart).
  final bool lyricsTools;

  /// Karaoke videos (ffmpeg, the voice remover in the hear helper).
  final bool karaoke;

  /// Karaoke videos use the system's ffmpeg (lib/karaoke/system_ffmpeg.dart)
  /// instead of downloading ffmpeg.exe (plan 23 C4f).
  final bool systemVideoMaker;

  /// Readable song files in a folder the user picks (plan 13 D3).
  final bool readableFiles;

  /// Backup to GitHub, its token kept with DPAPI (plan 13 D2).
  final bool backup;

  /// Opening a folder in the system's file manager.
  final bool openFolders;

  /// The phone layout (plan 14 C1): bottom tabs, the mini player above them
  /// opening into the full player, the system Back button. Otherwise the
  /// desktop's sidebar and player bar or panel.
  final bool phoneLayout;

  /// The media session (plan 14 C3, lib/platform/media_session.dart): the
  /// song on the lock screen and in the notification, with its buttons, a
  /// foreground service that keeps it playing with the screen off, and
  /// pausing for calls and other apps.
  final bool mediaSession;
}

/// The channel to the Android side of the app (MainActivity.kt).
const androidChannel = MethodChannel('ownsemble/android');

/// The app's own files folder on Android, from the Android side.
Future<String?> androidFilesDir() =>
    androidChannel.invokeMethod<String>('filesDir');

/// The app's folder in the phone's shared storage on Android
/// (`Android/data/<app>/files`), which adb can read on a release build, unlike
/// [androidFilesDir]. Null when there is none (shared storage not mounted,
/// or an older Android side without the call).
Future<String?> androidExternalFilesDir() async {
  try {
    return await androidChannel.invokeMethod<String>('externalFilesDir');
  } on Object {
    return null;
  }
}

/// This device's name for the other devices of a sync group (plan 15):
/// "PC (Windows)", or the phone's own name with "(Android)".
Future<String> thisDeviceName() async {
  if (Platform.isAndroid) {
    try {
      final name = await androidChannel.invokeMethod<String>('deviceName');
      if (name != null && name.trim().isNotEmpty) {
        return '${name.trim()} (Android)';
      }
    } on Object {
      // An older Android side without the call: the plain name below.
    }
    return 'Phone (Android)';
  }
  if (Platform.isLinux) return 'PC (Linux)';
  if (Platform.isMacOS) return 'Mac';
  return 'PC (Windows)';
}

/// The data folder when no `--data-dir` is given: library.db, the audio
/// cache, perf.log. On Android it is the app's own files folder, which no
/// other app reads and which goes when the app is removed.
Future<String> defaultDataDir({
  AppPlatform? platform,
  Map<String, String>? environment,
  Future<String?> Function() androidFilesDir = androidFilesDir,
}) async {
  final env = environment ?? Platform.environment;
  switch (platform ?? currentPlatform) {
    case AppPlatform.windows:
      return p.join(env['APPDATA'] ?? '.', 'Ownsemble', 'v2');
    case AppPlatform.android:
      final files = await androidFilesDir();
      // The working folder of an Android app is "/", where nothing may be
      // written: no answer is an error, never a guess.
      if (files == null || files.isEmpty) {
        throw StateError('Android did not say where the app keeps files');
      }
      return p.join(files, 'v2');
    case AppPlatform.linux:
    case AppPlatform.other:
      final xdg = env['XDG_DATA_HOME'];
      final base = xdg != null && xdg.isNotEmpty
          ? xdg
          : p.join(env['HOME'] ?? '.', '.local', 'share');
      return p.join(base, 'Ownsemble', 'v2');
  }
}
