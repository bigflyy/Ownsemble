// Plan 11 F3 in the real library screen: Ctrl-click picks, a plain click
// picks while songs are picked (user, 2026-11-29), Shift-click adds a range,
// Ctrl+A picks all shown, Esc and the bar's X end picking, a search keeps
// the picks, another list clears them, and the bar's and the picked row's
// Karaoke videos open the batch dialog for the picked songs. The exporter
// is faked; the names are made up.

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/karaoke/karaoke_exports.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/lyrics/lyrics_controller.dart';
import 'package:ownsemble/playback/play_queue.dart';
import 'package:ownsemble/playback/playback_controller.dart';
import 'package:ownsemble/playback/player_service.dart';
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:ownsemble/ui/shell_settings.dart';

import 'karaoke_ui_test.dart' show FakeExporter;

/// Records which song a click played: the test player has no audio.
class _RecordingPlayback extends PlaybackController {
  _RecordingPlayback()
    : super(player: PlayerService(muted: true, dataDir: '.'));

  final played = <String>[];

  @override
  Future<PlayTiming?> playFrom(
    List<Track> list,
    int index, {
    PlayedFrom? from,
  }) async {
    played.add(list[index].title);
    return null;
  }
}

void main() {
  late LibraryStore store;
  late LibraryController library;
  late _RecordingPlayback playback;

  setUp(() {
    store = LibraryStore.open(':memory:');
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (var i = 0; i < 12; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Артист $i',
          title: 'Песня $i',
          album: 'Альбом $i',
          durationSec: 200,
          addedAt: 100 - i,
        ),
    ]);
    library = LibraryController(store.loadAll());
    playback = _RecordingPlayback();
  });
  tearDown(() => store.close());

  Future<void> pumpScreen(
    WidgetTester tester, {
    bool karaoke = true,
    Size size = const Size(1400, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fake = FakeExporter();
    await tester.pumpWidget(
      MaterialApp(
        home: LibraryScreen(
          library: library,
          playback: playback,
          settings: ShellSettings.inMemory(),
          lyrics: LyricsController(
            load: (source, ref) => null,
            save: (source, ref, lyrics, {md5, meta}) {},
            routeOf: lyricsRouteBySource((_) => null),
          ),
          karaoke: karaoke
              ? KaraokeExports(exporter: fake, outputFolder: fake.outputFolder)
              : null,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder row(int i) => find.text('Песня $i');

  Future<void> withKey(
    WidgetTester tester,
    LogicalKeyboardKey key,
    Future<void> Function() action,
  ) async {
    await tester.sendKeyDownEvent(key);
    await tester.pump();
    await action();
    await tester.sendKeyUpEvent(key);
    await tester.pump();
  }

  String countText(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('picks-count'))).data!;

  List<String> picked() => [for (final t in library.picks.tracks) t.title];

  testWidgets('Ctrl-click picks; then plain clicks pick without playing; '
      'Shift-click adds a range; Esc ends picking and a click plays again', (
    tester,
  ) async {
    await pumpScreen(tester);
    expect(find.byKey(const ValueKey('picks-bar')), findsNothing);
    final headerTop = tester.getTopLeft(row(0)).dy;

    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(row(1)),
    );
    expect(picked(), ['Песня 1']);
    expect(find.byKey(const ValueKey('picks-bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('list-header')), findsOneWidget);
    expect(countText(tester), '1 song picked');
    // The bar takes the column titles' place: the rows do not move.
    expect(tester.getTopLeft(row(0)).dy, headerTop);
    expect(playback.played, isEmpty, reason: 'nothing played');

    await tester.tap(row(4));
    await tester.pump();
    expect(picked(), ['Песня 1', 'Песня 4']);
    await withKey(
      tester,
      LogicalKeyboardKey.shiftLeft,
      () => tester.tap(row(7)),
    );
    expect(picked(), ['Песня 1', 'Песня 4', 'Песня 5', 'Песня 6', 'Песня 7']);
    // A plain click on a picked song unpicks it.
    await tester.tap(row(5));
    await tester.pump();
    expect(picked(), ['Песня 1', 'Песня 4', 'Песня 6', 'Песня 7']);
    expect(countText(tester), '4 songs picked');
    expect(find.byKey(ValueKey('picked-${library.visible[4].id}')), findsOne);
    expect(playback.played, isEmpty, reason: 'nothing played');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(library.picks.active, isFalse);
    expect(find.byKey(const ValueKey('picks-bar')), findsNothing);
    await tester.tap(row(2));
    await tester.pump();
    expect(playback.played, ['Песня 2'], reason: 'the click played');
    expect(library.picks.active, isFalse);
    // Picking again after Esc (live check 75a: the Ctrl-clicks then picked
    // nothing).
    await withKey(tester, LogicalKeyboardKey.controlLeft, () async {
      await tester.tap(row(0));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.tap(row(1));
      await tester.pump(const Duration(milliseconds: 150));
    });
    expect(picked(), ['Песня 0', 'Песня 1']);
    expect(playback.played, ['Песня 2']);
  });

  testWidgets('Ctrl+A picks every song shown; a search keeps the picks and '
      'says how many it hides; Pick all and X; another list clears them', (
    tester,
  ) async {
    await pumpScreen(tester);
    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.sendKeyEvent(LogicalKeyboardKey.keyA),
    );
    expect(library.picks.count, 12);
    expect(find.byKey(const ValueKey('picks-all')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('picks-clear')));
    await tester.pump();
    expect(library.picks.active, isFalse);

    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(row(3)),
    );
    await tester.enterText(find.byType(TextField), 'Песня 1');
    await tester.pumpAndSettle();
    // "Песня 1", "Песня 10", "Песня 11" shown; song 3 hidden but picked.
    expect(countText(tester), '1 song picked, 1 not shown by the search');
    await tester.tap(find.byKey(const ValueKey('picks-all')));
    await tester.pump();
    expect(picked(), ['Песня 3', 'Песня 1', 'Песня 10', 'Песня 11']);
    expect(countText(tester), '4 songs picked, 1 not shown by the search');

    library.showView(const LibraryView(ViewKind.favorites));
    await tester.pumpAndSettle();
    expect(library.picks.active, isFalse);
  });

  testWidgets('the bar and a picked row\'s menu open Karaoke videos for the '
      'picked songs, saved straight into the videos folder', (tester) async {
    await pumpScreen(tester);
    await withKey(tester, LogicalKeyboardKey.controlLeft, () async {
      await tester.tap(row(2));
      await tester.tap(row(6));
    });
    await tester.tap(row(6), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('Karaoke videos of the 2 picked songs...'), findsOne);
    await tester.tap(find.byKey(const ValueKey('menu-picks-clear')));
    await tester.pumpAndSettle();
    expect(library.picks.active, isFalse);

    await withKey(tester, LogicalKeyboardKey.controlLeft, () async {
      await tester.tap(row(2));
      await tester.tap(row(6));
    });
    await tester.tap(find.byKey(const ValueKey('picks-karaoke')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('karaoke-batch-dialog')), findsOne);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('karaoke-batch-name')))
          .data,
      contains('2 picked songs'),
    );
    expect(find.textContaining(r'Saved in C:\Videos\Ownsemble.'), findsOne);
    // Cancel keeps the picks, so one more song can be added (review
    // finding); only making the videos ends picking.
    await tester.tap(find.byKey(const ValueKey('karaoke-cancel')));
    await tester.pumpAndSettle();
    expect(library.picks.count, 2);
  });

  testWidgets('a long press starts picking (touch)', (tester) async {
    await pumpScreen(tester);
    await tester.longPress(row(3));
    await tester.pump();
    expect(picked(), ['Песня 3']);
    await tester.tap(row(4));
    await tester.pump();
    expect(picked(), ['Песня 3', 'Песня 4']);
  });

  testWidgets('a held mouse click is a click, not a pick (review finding)', (
    tester,
  ) async {
    await pumpScreen(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(row(3)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(seconds: 1));
    await gesture.up();
    await tester.pump();
    expect(library.picks.active, isFalse);
    expect(playback.played, ['Песня 3']);
  });

  testWidgets('while picking, a click on the album name picks the row and '
      'stays in the list (review finding)', (tester) async {
    await pumpScreen(tester);
    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(row(1)),
    );
    await tester.tap(find.text('Альбом 4'));
    await tester.pump();
    expect(library.view.kind, ViewKind.songs);
    expect(picked(), ['Песня 1', 'Песня 4']);
  });

  testWidgets('a Ctrl-click on the album name with nothing picked picks the '
      'row and stays in the list (live check 75d)', (tester) async {
    await pumpScreen(tester);
    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(find.text('Альбом 2')),
    );
    expect(library.view.kind, ViewKind.songs);
    expect(picked(), ['Песня 2']);
    // Ctrl let go and nothing picked: the row's links work again.
    bool linksOff(int i) => tester
        .widget<AbsorbPointer>(
          find.ancestor(of: row(i), matching: find.byType(AbsorbPointer)).first,
        )
        .absorbing;
    expect(linksOff(3), isTrue, reason: 'picking');
    library.picks.clear();
    await tester.pump();
    expect(linksOff(3), isFalse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(linksOff(3), isTrue, reason: 'Shift held');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(linksOff(3), isFalse);
  });

  testWidgets('in a short window the bar covers the heading: the rows do '
      'not move (review finding)', (tester) async {
    await pumpScreen(tester, size: const Size(1000, 500));
    final top = tester.getTopLeft(row(0)).dy;
    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(row(1)),
    );
    expect(find.byKey(const ValueKey('picks-bar')), findsOne);
    expect(tester.getTopLeft(row(0)).dy, top);
    expect(tester.takeException(), isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(tester.getTopLeft(row(0)).dy, top);
  });

  testWidgets('without karaoke videos in the app a Ctrl-click plays', (
    tester,
  ) async {
    await pumpScreen(tester, karaoke: false);
    await withKey(
      tester,
      LogicalKeyboardKey.controlLeft,
      () => tester.tap(row(1)),
    );
    expect(library.picks.active, isFalse);
    expect(playback.played, ['Песня 1']);
  });

  testWidgets('the bar fits a narrow window', (tester) async {
    for (final width in [1440.0, 760.0, 480.0]) {
      await pumpScreen(tester, size: Size(width, 800));
      await withKey(
        tester,
        LogicalKeyboardKey.controlLeft,
        () => tester.tap(row(1)),
      );
      expect(find.byKey(const ValueKey('picks-bar')), findsOne);
      expect(tester.takeException(), isNull, reason: '$width px');
      library.picks.clear();
      await tester.pump();
    }
  });
}
