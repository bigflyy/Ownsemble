// Real check of plan 12 (the account choice on every page): the real app,
// real VK, both test accounts, muted, off-screen.
//
//   OWNSEMBLE_BACKGROUND_WINDOW=1 flutter test \
//       integration_test/account_choice_live_test.dart -d windows \
//       --dart-define=OWNSEMBLE_DATA=<absolute path>/.local/v2-test/feel-accounts \
//       --dart-define=OWNSEMBLE_SESSION=<first test account's session file> \
//       --dart-define=OWNSEMBLE_SESSION_2=<second test account's session file>
//
// The app runs on a copy of the two-account library ("<data dir>-choice",
// replaced on every run) with nothing stored and no For you cache. For each
// choice of the pills (All, account 1, account 2): Artists, an artist's
// page, Playlists and For you, with screenshots next to the data folder
// (local only: they show the second account's songs). With All: a merged
// For you card opened as a list and songs of both accounts in it streamed;
// VK Mix asked of both accounts and a song of each streamed. With each
// account: a recommended song of that account streamed.
//
// The second account is read-only (user, 2026-11-03): this check only reads
// from VK and streams muted; it adds, removes and dislikes nothing. The
// output holds counts, row ids and times only, never a title or a name.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/ui/library_controller.dart';
import 'package:ownsemble/ui/library_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const firstSession = String.fromEnvironment('OWNSEMBLE_SESSION');
const secondSession = String.fromEnvironment('OWNSEMBLE_SESSION_2');

// ignore: avoid_print
void say(String line) => print(line);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 60),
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

  /// Saves what the window shows as choice-<name>.png next to the data
  /// folder (local only).
  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 500));
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    final image = await layer.toImage(Offset.zero & view.size);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File(p.join(p.dirname(dataDir), 'choice-$name.png'))
      ..writeAsBytesSync(png!.buffer.asUint8List());
    say('screenshot ${file.path}');
  }

  testWidgets('the account choice on every page, both accounts', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    expect(secondSession, isNotEmpty, reason: 'pass OWNSEMBLE_SESSION_2');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final copy = Directory('$dataDir-choice');
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    copy.createSync(recursive: true);
    for (final name in ['library.db', 'library.db-wal', 'library.db-shm']) {
      final file = File(p.join(dataDir, name));
      if (file.existsSync()) file.copySync(p.join(copy.path, name));
    }
    final copied = sqlite3.open(p.join(copy.path, 'library.db'));
    copied.execute('DELETE FROM audio_files');
    copied.close();

    await app.main([
      '--data-dir',
      copy.path,
      '--vk-session',
      firstSession,
      '--vk-session',
      secondSession,
      '--muted',
    ]);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final forYou = screen.forYou!;
    final artists = screen.artists!;
    final playlists = screen.playlists!;
    await waitUntil(tester, () => player.isReady, what: 'player ready');
    await waitUntil(
      tester,
      () => library.filterSources.length == 2 && forYou.accounts().length == 2,
      timeout: const Duration(seconds: 90),
      what: 'both accounts logged in',
    );
    final first = library.filterSources[0].id;
    final second = library.filterSources[1].id;
    say('accounts: sources $first and $second, ${library.all.length} rows');
    String nameOf(int? source) => source == null
        ? 'all'
        : source == first
        ? 'acc1'
        : 'acc2';

    Future<void> show(LibraryView view) async {
      library.showView(view);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    /// Streams one of [candidates] (muted) through [source]; checks the
    /// audio was decoded. Row ids and times only.
    Future<void> streamOne(
      String what,
      Iterable<Track> candidates,
      int source,
    ) async {
      final failed = <String>[];
      for (final track in candidates.take(6)) {
        final timing = await player.play(track);
        if (!timing.ok) {
          failed.add('row ${track.id}: ${timing.error}');
          continue;
        }
        expect(timing.sampleRate, greaterThan(0), reason: 'audio decoded');
        expect(timing.sourceId, source, reason: '$what: through its account');
        say(
          '$what: row ${track.id} sound ${timing.toSoundMs} ms '
          '(link ${timing.resolveMs}), source ${timing.sourceId}, '
          '${track.copies.length} other accounts',
        );
        await player.stop();
        return;
      }
      fail('$what: no song with sound (${failed.join('; ')})');
    }

    for (final choice in [null, first, second]) {
      final tag = nameOf(choice);
      library.showSource(choice);
      await tester.pump();

      // ---- Artists and an artist's page ----
      await show(const LibraryView(ViewKind.artists));
      expect(find.byKey(const ValueKey('source-filter')), findsOneWidget);
      final shown = artists.shown('');
      final songs = shown.fold(0, (n, a) => n + a.songs.length);
      say(
        '$tag artists: ${artists.shownIndex.length} of '
        '${artists.index.length}, $songs credited songs',
      );
      if (choice != null) {
        final own = library.all.where((t) => t.isFrom(choice)).toSet();
        expect(
          shown.every((a) => a.songs.every(own.contains)),
          isTrue,
          reason: '$tag: only that account\'s songs',
        );
      }
      await shot(tester, '$tag-artists');
      final artist = shown.firstWhere((a) => !a.nameOnly);
      library.openArtist(artist.key);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('source-filter')), findsOneWidget);
      expect(library.sourceFilter, choice, reason: 'the choice stays');
      say(
        '$tag artist page: ${artist.songs.length} songs, '
        '${artist.albums.length} albums',
      );
      await shot(tester, '$tag-artist');
      library.goBack();
      await tester.pump();

      // ---- Playlists ----
      await show(const LibraryView(ViewKind.playlists));
      await waitUntil(
        tester,
        () => !playlists.refreshing && playlists.hasLists,
        timeout: const Duration(seconds: 90),
        what: '$tag playlists',
      );
      final parts = playlists.shownOf(choice);
      say(
        '$tag playlists: ${parts.length} accounts, '
        '${parts.fold(0, (n, part) => n + part.lists.length)} lists',
      );
      if (choice != null) {
        expect(parts.every((part) => part.account.id == choice), isTrue);
      }
      await shot(tester, '$tag-playlists');

      // ---- For you ----
      await show(const LibraryView(ViewKind.forYou));
      await waitUntil(
        tester,
        () => forYou.hasLists && !forYou.refreshing,
        timeout: const Duration(seconds: 90),
        what: '$tag For you',
      );
      expect(forYou.error, isNull);
      final lists = forYou.lists;
      final merged = [
        for (final list in lists)
          if (list.key.startsWith('all:')) list,
      ];
      say(
        '$tag For you: ${forYou.shownAccounts.length} accounts, '
        '${lists.length} cards (${merged.length} merged), '
        '${forYou.similar.length} similar shelves, '
        '${forYou.ownShelves.length} own shelves, mix ${forYou.hasMix}',
      );
      await shot(tester, '$tag-foryou');

      // Each card's dots: its accounts under All, none for one account
      // (plan 12 E1).
      final dotted = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('list-accounts-'),
      );
      say(
        '$tag For you dots: ${dotted.evaluate().length} cards, mix '
        '${find.byKey(const ValueKey('vk-mix-accounts')).evaluate().length}',
      );
      if (choice == null) {
        expect(dotted, findsWidgets);
        for (final list in merged) {
          expect(forYou.accountsOfList(list), [first, second]);
        }
      } else {
        expect(dotted, findsNothing);
      }

      if (choice == null) {
        expect(forYou.shownAccounts, hasLength(2));
        // A merged card as a list: songs of both accounts, each through
        // its own account.
        if (merged.isNotEmpty) {
          final ref = forYou.refOf(merged.first);
          library.openList(ref);
          await waitUntil(
            tester,
            () => library.visible.isNotEmpty,
            timeout: const Duration(seconds: 60),
            what: 'the merged list',
          );
          final tracks = forYou.tracksOfRef(ref);
          final ofFirst = tracks.where((t) => t.sourceId == first).toList();
          final ofSecond = tracks.where((t) => t.sourceId == second).toList();
          final both = tracks.where((t) => t.copies.isNotEmpty).length;
          say(
            'all merged list: ${tracks.length} songs, ${ofFirst.length} '
            'through acc1, ${ofSecond.length} through acc2, $both both; '
            '${library.visible.length} rows',
          );
          expect(ofFirst, isNotEmpty);
          expect(ofSecond, isNotEmpty);
          final keys = {for (final t in tracks) t.sourceKey};
          expect(keys, hasLength(tracks.length), reason: 'each song once');
          await shot(tester, 'all-merged-list');
          bool playable(Track t) => forYou.restrictionOf(t.id) == null;
          await streamOne('all merged acc1', ofFirst.where(playable), first);
          await streamOne('all merged acc2', ofSecond.where(playable), second);
          library.goBack();
          await tester.pump();
        } else {
          say('all: no list title both accounts have');
        }
        // VK Mix of both accounts.
        final mix = await forYou.moreMix();
        final mixFirst = mix.where((t) => t.sourceId == first).toList();
        final mixSecond = mix.where((t) => t.sourceId == second).toList();
        say(
          'all VK Mix: ${mix.length} songs, ${mixFirst.length} acc1, '
          '${mixSecond.length} acc2, '
          '${mix.where((t) => t.copies.isNotEmpty).length} both',
        );
        expect(forYou.isMixList(mix), isTrue);
        await streamOne('all mix acc1', mixFirst, first);
        await streamOne('all mix acc2', mixSecond, second);
      } else {
        expect(forYou.shownAccounts.map((a) => a.id), [choice]);
        final card = lists.first;
        final tracks = forYou.tracksOfRef(forYou.refOf(card));
        expect(tracks.every((t) => t.sourceId == choice), isTrue);
        say('$tag first card: ${tracks.length} songs');
        await streamOne(
          '$tag For you',
          tracks.where(
            (t) =>
                forYou.restrictionOf(t.id) == null &&
                forYou.libraryCopyOf((track: t, vkTrackId: null)) == null,
          ),
          choice,
        );
      }
    }
    library.showSource(null);
    await tester.pump();
  });
}
