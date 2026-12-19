import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:path/path.dart' as p;

void main() {
  group('PlatformFeatures', () {
    test('Windows offers every Windows-only part', () {
      final windows = PlatformFeatures.of(AppPlatform.windows);
      expect(windows.platform, AppPlatform.windows);
      expect(windows.tray, isTrue);
      expect(windows.startWithSystem, isTrue);
      expect(windows.sessions, SessionKeeping.windowsDpapi);
      expect(windows.lyricsTools, isTrue);
      expect(windows.karaoke, isTrue);
      expect(windows.readableFiles, isTrue);
      expect(windows.backup, isTrue);
      expect(windows.openFolders, isTrue);
    });

    test('Android offers none of them in the first version', () {
      // Plan 14: Hear the words, Fit, karaoke, the tray, Start with
      // Windows, readable files, Open folder and Backup are hidden on the
      // phone. Kept sessions are sealed by Android's Keystore (B2).
      final android = PlatformFeatures.of(AppPlatform.android);
      expect(android.platform, AppPlatform.android);
      expect(android.tray, isFalse);
      expect(android.startWithSystem, isFalse);
      expect(android.sessions, SessionKeeping.androidKeystore);
      expect(android.lyricsTools, isFalse);
      expect(android.karaoke, isFalse);
      expect(android.readableFiles, isFalse);
      expect(android.backup, isFalse);
      expect(android.openFolders, isFalse);
    });

    test('Linux keeps logins in the keyring and has the tray, the start '
        'at login, the lyrics tools and karaoke, no Windows-only code', () {
      // Plan 23 B2, C1 and C4.
      final linux = PlatformFeatures.of(AppPlatform.linux);
      expect(linux.sessions, SessionKeeping.linuxSecretService);
      expect(linux.tray, isTrue);
      expect(linux.startWithSystem, isTrue);
      expect(linux.lyricsTools, isTrue);
      expect(linux.karaoke, isTrue);
      expect(linux.systemVideoMaker, isTrue);
      expect(linux.readableFiles, isFalse);
      expect(linux.backup, isFalse);
      expect(linux.phoneLayout, isFalse);
      expect(linux.mediaSession, isFalse);
    });

    test('another platform reaches no Windows-only code', () {
      final other = PlatformFeatures.of(AppPlatform.other);
      expect(other.tray, isFalse);
      expect(other.startWithSystem, isFalse);
      expect(other.sessions, SessionKeeping.thisRunOnly);
      expect(other.lyricsTools, isFalse);
      expect(other.karaoke, isFalse);
      expect(other.readableFiles, isFalse);
      expect(other.backup, isFalse);
    });

    test('the phone layout (bottom tabs, mini player) on Android only', () {
      // Plan 14 C1: the layout the user chose on 2026-12-05.
      expect(PlatformFeatures.of(AppPlatform.android).phoneLayout, isTrue);
      expect(PlatformFeatures.of(AppPlatform.windows).phoneLayout, isFalse);
      expect(PlatformFeatures.of(AppPlatform.other).phoneLayout, isFalse);
    });

    test('the media session (lock screen, screen off) on Android only', () {
      // Plan 14 C3: Windows has no ownsemble/media channel.
      expect(PlatformFeatures.of(AppPlatform.android).mediaSession, isTrue);
      expect(PlatformFeatures.of(AppPlatform.windows).mediaSession, isFalse);
      expect(PlatformFeatures.of(AppPlatform.other).mediaSession, isFalse);
    });

    test('the tests run on Windows, so current is Windows', () {
      expect(PlatformFeatures.current.platform, AppPlatform.windows);
    }, skip: Platform.isWindows ? false : 'Windows only: names this platform');
  });

  group('defaultDataDir', () {
    test('Windows: the roaming AppData folder', () async {
      final dir = await defaultDataDir(
        platform: AppPlatform.windows,
        environment: {'APPDATA': r'C:\Users\Тест\AppData\Roaming'},
        androidFilesDir: () => fail('not asked on Windows'),
      );
      expect(dir, p.join(r'C:\Users\Тест\AppData\Roaming', 'Ownsemble', 'v2'));
    });

    test('Android: the app\'s own files folder', () async {
      final dir = await defaultDataDir(
        platform: AppPlatform.android,
        environment: const {},
        androidFilesDir: () async =>
            '/data/user/0/dev.ownsemble.ownsemble/files',
      );
      expect(dir, p.join('/data/user/0/dev.ownsemble.ownsemble/files', 'v2'));
    });

    test('Android without an answer is an error, not the root folder', () {
      expect(
        defaultDataDir(
          platform: AppPlatform.android,
          environment: const {},
          androidFilesDir: () async => null,
        ),
        throwsStateError,
      );
    });

    test(
      'another platform: the XDG data folder, else ~/.local/share',
      () async {
        expect(
          await defaultDataDir(
            platform: AppPlatform.other,
            environment: {'XDG_DATA_HOME': '/home/u/data', 'HOME': '/home/u'},
            androidFilesDir: () => fail('not asked'),
          ),
          p.join('/home/u/data', 'Ownsemble', 'v2'),
        );
        expect(
          await defaultDataDir(
            platform: AppPlatform.other,
            environment: {'HOME': '/home/u'},
            androidFilesDir: () => fail('not asked'),
          ),
          p.join('/home/u', '.local', 'share', 'Ownsemble', 'v2'),
        );
      },
    );
  });
}
