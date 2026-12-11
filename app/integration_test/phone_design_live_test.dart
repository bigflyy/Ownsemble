// Real check of plan 17 C2 on the Android emulator: the new phone layout
// (Design 2) in the real app, with the test account's kept session, muted.
// Every place is opened by taps as a person would, and photographed:
//
//   1. the app opens in the new layout (the default since C1) and syncs;
//   2. every top tab, and History's Stats;
//   3. a song plays from a tap on its row with decoded audio, and its menu
//      sheet opens, with the Stack choice as a second sheet; the filter
//      sheet; the album and an artist's page, and Back from each;
//   4. Search with its scope chips, and Back;
//   5. the full player, its Up next sheet, Lyrics and Back to the player;
//   6. Settings and each of its group pages, and Back;
//   7. Settings > Look > Phone layout: Classic (bottom tabs show), then New
//      again (top tabs show).
//
// Picking songs is not checked: the phone has no way to pick yet (plan 17 B7).
// Screenshots go to files/c2-shots in the app's folder (the host script pulls
// them). Prints counts, keys and times only: no titles, links or cookies.
//
// Run with --no-uninstall: uninstalling the app deletes its Keystore key and
// so the kept session.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/platform/platform_features.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:path/path.dart' as p;

import 'phone_places.dart';

void say(String line) {
  // ignore: avoid_print
  print('c2: $line');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LibraryController library;
  late PlayerService player;
  late String shotsDir;

  /// Pumps frames until [condition] holds; fails after [timeout].
  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 20),
    String what = 'condition',
  }) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > timeout) fail('timed out waiting for $what');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  bool shows(String key) => find.byKey(ValueKey(key)).evaluate().isNotEmpty;

  /// The app's own picture of the screen, as a PNG in [shotsDir].
  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 700));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(
      Offset.zero & view.flutterView.physicalSize,
      pixelRatio: 1 / 2,
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(shotsDir, 'c2-$name.png'))
        .writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot c2-$name.png');
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey(key));
    expect(target, findsOneWidget, reason: 'one $key on screen');
    await tester.ensureVisible(target);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Android's Back, as the system's back gesture sends it.
  Future<void> systemBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Whether the position moves a second after the sound started: mpv
  /// advances it only while decoded audio is played.
  Future<bool> keepsPlaying(WidgetTester tester) async {
    final before = player.position;
    final clock = Stopwatch()..start();
    while (clock.elapsedMilliseconds < 1000) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    }
    return player.position - before >= const Duration(milliseconds: 500);
  }

  testWidgets('the new phone layout in the real app: every place, menus, '
      'Search, the player, Settings, switching layouts', (tester) async {
    expect(PlatformFeatures.current.platform, AppPlatform.android);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final dataDir = await defaultDataDir();
    shotsDir = p.join(p.dirname(dataDir), 'c2-shots');
    final shots = Directory(shotsDir);
    if (shots.existsSync()) shots.deleteSync(recursive: true);
    shots.createSync(recursive: true);

    // 1. The kept session, the start sync, the new layout.
    await app.main(['--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    library = screen.library;
    player = screen.player;
    final sync = screen.sync!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    // Step 7 switches to Classic and back: a run that fails between them
    // must not leave the phone in Classic for the next check.
    final settings = screen.shellSettings!;
    addTearDown(() => settings.setPhoneStyle(PhoneStyle.material));
    say('phone layout at start: ${settings.phoneStyle.name}');
    if (settings.phoneStyle != PhoneStyle.material) {
      // Left by an earlier run that stopped in step 7 (not the default).
      settings.setPhoneStyle(PhoneStyle.material);
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(shows('phone-open-search'), isTrue, reason: 'the new layout');
    expect(shows('tab-library'), isFalse, reason: 'no bottom tabs');
    await waitUntil(
      tester,
      () => sync.lastOutcome != null,
      timeout: const Duration(minutes: 4),
      what: 'the start sync',
    );
    expect(sync.lastOutcome!.error, isNull, reason: 'the start sync works');
    say('synced: library ${library.all.length} songs');
    expect(library.all.length, greaterThanOrEqualTo(100));

    // 2. Every top tab.
    final tabs = [
      'forYou',
      'songs',
      'favorites',
      'artists',
      'playlists',
      'stacks',
      'downloads',
      'history',
    ];
    for (final (i, tab) in tabs.indexed) {
      await openPhonePage(tester, tapKey, tab);
      await tester.pump(const Duration(seconds: 1));
      say('tab $tab: view ${library.view.kind.name}');
      await shot(tester, '2${String.fromCharCode(97 + i)}-tab-$tab');
    }
    await tapKey(tester, 'history-stats');
    expect(library.view.kind, ViewKind.stats);
    await shot(tester, '2i-stats');
    await tapKey(tester, 'history-played');

    // 3. A song from a tap, its menu sheet, the Stack sheet, the filter
    // sheet, the album and an artist.
    await openPhoneSongs(tester, tapKey);
    await waitUntil(
      tester,
      () => library.visible.isNotEmpty,
      what: 'the songs shown',
    );
    final song = library.visible.firstWhere(
      (t) => t.source == TrackSource.vk && !t.isGone,
    );
    final timing = player.timings.first;
    await tester.tap(
      find.descendant(
        of: find.byKey(ValueKey('song-${song.id}')),
        matching: find.text(song.title),
      ),
    );
    await tester.pump();
    final played = await timing.timeout(const Duration(seconds: 30));
    final still = played.ok && await keepsPlaying(tester);
    say(
      'row ${song.id}: ok ${played.ok}, cached ${played.cached}, to sound '
      '${played.toSoundMs} ms, rate ${played.sampleRate}, still playing $still',
    );
    expect(still, isTrue, reason: 'the tapped song plays decoded audio');
    expect(shows('mini-player'), isTrue);
    await shot(tester, '3a-playing');

    await tapKey(tester, 'row-more-${song.id}');
    expect(shows('menu-sheet'), isTrue, reason: 'the song menu is a sheet');
    await shot(tester, '3b-menu');
    await tapKey(tester, 'menu-stack');
    expect(shows('new-stack'), isTrue, reason: 'the Stack choice sheet');
    await shot(tester, '3c-stack-sheet');
    await systemBack(tester);
    expect(find.byType(BottomSheet), findsNothing);

    await tapKey(tester, 'list-filter');
    expect(find.byType(BottomSheet), findsOneWidget);
    await shot(tester, '3d-filter');
    await systemBack(tester);
    expect(find.byType(BottomSheet), findsNothing);

    await tapKey(tester, 'row-more-${song.id}');
    if (shows('menu-open-album')) {
      await tapKey(tester, 'menu-open-album');
      expect(library.view.kind, ViewKind.album);
      await shot(tester, '3e-album');
      await tapKey(tester, 'phone-back');
      expect(library.view.kind, ViewKind.songs, reason: 'Back to Songs');
    } else {
      say('the song has no album: album page not checked');
      await systemBack(tester);
    }

    await openPhonePage(tester, tapKey, 'artists');
    final artistCards = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          RegExp(r'^artist-(vk|name|domain):')
              .hasMatch((w.key! as ValueKey<String>).value),
    );
    await waitUntil(
      tester,
      () => artistCards.evaluate().isNotEmpty,
      what: 'the artists',
    );
    await tester.tap(artistCards.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(library.view.kind, ViewKind.artist);
    await shot(tester, '3f-artist');
    await systemBack(tester);
    expect(library.view.kind, ViewKind.artists, reason: 'Back to Artists');

    // 4. Search with its chips.
    await openPhoneSearch(tester, tapKey);
    final word = song.title
        .split(' ')
        .firstWhere((w) => w.length >= 3, orElse: () => song.title);
    await tester.enterText(find.byKey(const ValueKey('phone-search')), word);
    await waitUntil(
      tester,
      () => library.visible.any((t) => t.id == song.id),
      what: 'the song in the results',
    );
    expect(shows('search-scope-everywhere'), isTrue);
    say(
      'search: ${library.visible.length} library songs; chips '
      '${['everywhere', 'library', 'vk'].where((c) => shows('search-scope-$c'))}',
    );
    await tester.pump(const Duration(seconds: 2));
    await shot(tester, '4a-search');
    await tapKey(tester, 'search-scope-library');
    await shot(tester, '4b-search-library');
    if (shows('search-scope-vk')) {
      await tapKey(tester, 'search-scope-vk');
      await tester.pump(const Duration(seconds: 2));
      await shot(tester, '4c-search-vk');
    }
    await tapKey(tester, 'phone-back');
    expect(shows('phone-tabs'), isTrue, reason: 'Back leaves Search');

    // 5. The player, Up next, Lyrics and Back.
    await tapKey(tester, 'mini-player');
    expect(shows('full-player'), isTrue);
    await shot(tester, '5a-player');
    await tapKey(tester, 'full-up-next');
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(BottomSheet), findsOneWidget, reason: 'Up next sheet');
    await shot(tester, '5b-up-next');
    await systemBack(tester);
    expect(shows('full-player'), isTrue, reason: 'Back closes the sheet only');
    await tapKey(tester, 'full-lyrics');
    expect(library.view.kind, ViewKind.lyrics);
    await tester.pump(const Duration(seconds: 3));
    await shot(tester, '5c-lyrics');
    await systemBack(tester);
    expect(shows('full-player'), isTrue, reason: 'Back to the player');
    await tapKey(tester, 'full-player-close');

    // 6. Settings and each group page.
    await openPhoneSettings(tester, tapKey);
    await tester.pump(const Duration(milliseconds: 600));
    await shot(tester, '6a-settings');
    final groups = [
      'devices',
      'look',
      'lyrics',
      'library',
      'storage',
    ].where((g) => shows('settings-group-$g')).toList();
    say('settings groups: $groups');
    expect(groups, containsAll(['look', 'library', 'storage']));
    for (final (i, group) in groups.indexed) {
      await tapKey(tester, 'settings-group-$group');
      await tester.pump(const Duration(milliseconds: 600));
      expect(shows('settings-group-page-$group'), isTrue);
      await shot(tester, '6${String.fromCharCode(98 + i)}-settings-$group');
      await tapKey(tester, 'settings-group-back');
      expect(shows('settings-group-$group'), isTrue, reason: 'Back to groups');
    }

    // 7. Classic and back to New, from Settings > Look.
    await tapKey(tester, 'settings-group-look');
    await tapKey(tester, 'setting-choices-Phone layout');
    await tapKey(tester, 'setting-phone-layout-classic');
    await tester.pump(const Duration(milliseconds: 600));
    // Out of Settings to the places.
    for (var i = 0; i < 4 && !shows('tab-library'); i++) {
      await systemBack(tester);
    }
    expect(shows('tab-library'), isTrue, reason: 'Classic bottom tabs');
    // (Classic's page chips are keyed phone-tabs too: the new layout's own
    // mark is its app bar's Search button.)
    expect(shows('phone-open-search'), isFalse);
    await shot(tester, '7a-classic');
    await openPhoneSettings(tester, tapKey);
    await tester.pump(const Duration(milliseconds: 600));
    if (!shows('setting-phone-layout-new')) {
      await tapKey(tester, 'setting-choices-Phone layout');
    }
    await tapKey(tester, 'setting-phone-layout-new');
    await tester.pump(const Duration(milliseconds: 600));
    for (var i = 0; i < 4 && !shows('phone-open-search'); i++) {
      await systemBack(tester);
    }
    expect(shows('phone-open-search'), isTrue, reason: 'New again');
    expect(shows('phone-tabs'), isTrue);
    expect(shows('tab-library'), isFalse);
    await shot(tester, '7b-new-again');
    say('layout switch: Classic and back to New');

    await player.stop();
    await tester.pump();
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 15)));
}
