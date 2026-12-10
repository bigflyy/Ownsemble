// Widget tests for the phone's new layout (plan 17, Design 2 the user picked
// on 2026-12-10): the stored "Phone layout" choice and the screen it picks.
// Classic, today's bottom tabs, keeps its own tests in phone_layout_test.dart.
//
// The screen is LibraryScreen given Android's PlatformFeatures, as main.dart
// gives it on Android, at a phone's size.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/cover_tile.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/sidebar.dart';
import 'package:ownsemble/ui/theme.dart';

import 'phone_support.dart';

void main() {
  group('the Phone layout setting', () {
    /// Settings read from [stored], with every write kept in [written].
    ShellSettings settingsWith(
      Map<String, String> stored,
      Map<String, String?> written,
    ) => ShellSettings(
      read: (key) => stored[key],
      write: (key, value) => written[key] = value,
      cores: 8,
    );

    test('is Classic when nothing or something unknown is stored', () {
      expect(settingsWith({}, {}).phoneStyle, PhoneStyle.classic);
      expect(
        settingsWith({'ui.phone_layout': 'tiles'}, {}).phoneStyle,
        PhoneStyle.classic,
      );
    });

    test('reads and writes ui.phone_layout and tells its listeners', () {
      final written = <String, String?>{};
      final settings = settingsWith({'ui.phone_layout': 'material'}, written);
      expect(settings.phoneStyle, PhoneStyle.material);
      var told = 0;
      settings.addListener(() => told++);
      settings.setPhoneStyle(PhoneStyle.material);
      expect(told, 0, reason: 'the same choice again changes nothing');
      expect(written, isEmpty);
      settings.setPhoneStyle(PhoneStyle.classic);
      expect(told, 1);
      expect(written, {'ui.phone_layout': 'classic'});
      expect(
        settingsWith({...written.cast<String, String>()}, {}).phoneStyle,
        PhoneStyle.classic,
        reason: 'the next run reads what was written',
      );
    });
  });

  group('the colors (B3)', () {
    test('Material 3 violet tones, dark as in the mock-ups and light', () {
      final dark = buildPhoneTheme(dark: true);
      expect(dark.colorScheme.surface, const Color(0xFF141218));
      expect(dark.colorScheme.primary, const Color(0xFFD0BCFF));
      expect(dark.colorScheme.secondaryContainer, const Color(0xFF4A4458));
      expect(dark.colorScheme.surfaceContainer, const Color(0xFF211F26));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF141218));
      final light = buildPhoneTheme(dark: false);
      expect(light.colorScheme.brightness, Brightness.light);
      expect(light.colorScheme.surface, const Color(0xFFFEF7FF));
      expect(light.colorScheme.primary, const Color(0xFF6750A4));
    });

    test("the app's color names follow the scheme; sources stay", () {
      for (final dark in [true, false]) {
        final theme = buildPhoneTheme(dark: dark);
        final own = theme.extension<OwnColors>()!;
        final scheme = theme.colorScheme;
        final app = dark ? OwnColors.dark : OwnColors.light;
        expect(own.isDark, dark);
        expect(own.bg, scheme.surface);
        expect(own.text, scheme.onSurface);
        expect(own.dim, scheme.onSurfaceVariant);
        expect(own.accent, scheme.primary);
        expect(own.line, scheme.outlineVariant);
        expect(own.source1, app.source1);
        expect(own.source6, app.source6);
      }
    });

    test("the PC's and Classic's colors are unchanged", () {
      final dark = buildTheme(OwnColors.dark);
      expect(dark.extension<OwnColors>(), same(OwnColors.dark));
      expect(dark.scaffoldBackgroundColor, const Color(0xFF0F1115));
      expect(dark.colorScheme.primary, const Color(0xFFA594FF));
      final light = buildTheme(OwnColors.light);
      expect(light.scaffoldBackgroundColor, const Color(0xFFF4F5F8));
      expect(light.colorScheme.primary, const Color(0xFF5B45D6));
    });
  });

  group('the screen', () {
    late Directory dir;
    late LibraryStore store;
    late CollectionsController collections;
    late LibraryController library;
    late ShellSettings settings;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('phone_material_');
      store = LibraryStore.open(':memory:');
      final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
      store.upsertAll(vk, [
        for (var i = 0; i < 6; i++)
          NewTrack(
            sourceKey: '1_$i',
            artist: 'Артист $i',
            title: 'Песня $i',
            durationSec: 200,
            addedAt: 100 - i,
          ),
      ]);
      collections = CollectionsController(store);
      library = LibraryController(store.loadAll(), collections: collections);
      settings = ShellSettings.inMemory()..setPhoneStyle(PhoneStyle.material);
    });
    tearDown(() {
      store.close();
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // A file still open on Windows; the temp folder is cleared later.
      }
    });

    Future<PlaybackController> pumpScreen(
      WidgetTester tester, {
      AppPlatform platform = AppPlatform.android,
    }) async {
      if (platform == AppPlatform.android) {
        tester.view.devicePixelRatio = 2.625;
        tester.view.physicalSize = const Size(412 * 2.625, 915 * 2.625);
      } else {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1400, 900);
      }
      addTearDown(tester.view.reset);
      final playback = PlaybackController(
        player: PhonePlayer(
          storage: AudioStorage(dataDir: dir.path, store: store),
        ),
        plays: collections,
      );
      await tester.pumpWidget(
        CoverScope(
          store: SilentCovers(),
          child: MaterialApp(
            theme:
                platform == AppPlatform.android &&
                    settings.phoneStyle == PhoneStyle.material
                ? buildPhoneTheme(dark: true)
                : buildTheme(OwnColors.dark),
            home: LibraryScreen(
              library: library,
              playback: playback,
              collections: collections,
              settings: settings,
              features: PlatformFeatures.of(platform),
            ),
          ),
        ),
      );
      await tester.pump();
      return playback;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    testWidgets('switching the layout keeps the place and the song', (
      tester,
    ) async {
      final playback = await pumpScreen(tester);
      await playback.playFrom(library.visible, 2);
      library.goTo(const LibraryView(ViewKind.favorites));
      await settle(tester);
      expect(find.byKey(const ValueKey('phone-title')), findsOneWidget);
      final song = playback.player.current;

      settings.setPhoneStyle(PhoneStyle.classic);
      await settle(tester);
      expect(library.view.kind, ViewKind.favorites);
      expect(playback.player.current, song);
      expect(find.byKey(const ValueKey('phone-title')), findsOneWidget);

      settings.setPhoneStyle(PhoneStyle.material);
      await settle(tester);
      expect(library.view.kind, ViewKind.favorites);
      expect(playback.player.current, song);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the PC ignores the phone layout', (tester) async {
      await pumpScreen(tester, platform: AppPlatform.windows);
      expect(find.byType(Sidebar), findsOneWidget);
      expect(find.byKey(const ValueKey('phone-title')), findsNothing);
      expect(find.byKey(const ValueKey('mini-player')), findsNothing);
    });
  });
}
