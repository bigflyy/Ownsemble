// Real check of B46 (session 137): choosing another version of a saved song
// replaces its saved file. The real app on a copy of the feel library, real
// VK searches and downloads from the test account (muted, nothing changed
// on VK), off-screen.
//
//   bash .local/v2-tools/checks-linux.sh live TAG \
//       integration_test/version_saved_file_live_test.dart
//
// A saved (plain cache) song: another upload is picked, the saved file
// goes, and the next play streams the picked upload. A downloaded song: the
// picked upload is downloaded first and takes the old file's place, the
// song stays downloaded and plays the new file; back to automatic, the
// song's own file comes back the same way. Uploads within 3 s of the song's
// length are preferred: that is the case the player's length check let
// through. The calls are the ones the versions menu makes (pick or reset,
// then versionChanged). The output holds row ids, lengths and sizes only,
// never a title.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/ui/library_screen.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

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
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump().timeout(
        const Duration(seconds: 30),
        onTimeout: () => fail('no frame for 30 s, waiting for $what'),
      );
    }
  }

  testWidgets('another version replaces the saved file (B46)', (tester) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    await app.main(['--data-dir', dataDir, '--vk-session', session, '--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final playback = screen.playback;
    final storage = player.storage!;
    final versions = player.versions!;
    await waitUntil(
      tester,
      () => player.isReady && library.all.isNotEmpty,
      what: 'player ready and the library listed',
    );

    // Saved songs with another upload on VK, closest in length first.
    final stored = library.all
        .where(
          (t) =>
              !t.isGone &&
              t.inLibrary &&
              t.source == TrackSource.vk &&
              storage.hasFile(t),
        )
        .toList();
    say('saved songs: ${stored.length}');
    final found = <(Track, SongVersion)>[];
    for (final track in stored.take(12)) {
      if (found.length == 2) break;
      await waitUntil(
        tester,
        () => player.ownRoutesFor(track).isNotEmpty,
        what: 'an account for row ${track.id}',
      );
      final own = player.ownRoutesFor(track).first;
      final list = versions.listOf(track, own, refresh: true);
      await waitUntil(
        tester,
        () => !list.searching,
        timeout: const Duration(seconds: 120),
        what: 'the versions search of row ${track.id}',
      );
      final others =
          list.uploads
              .where((v) => v.key != own.sourceKey && !v.isCurrentFile)
              .toList()
            ..sort(
              (a, b) => (a.listedSec - track.durationSec).abs().compareTo(
                (b.listedSec - track.durationSec).abs(),
              ),
            );
      if (others.isEmpty) {
        say('row ${track.id}: no other upload, next');
        continue;
      }
      final other = others.first;
      say(
        'row ${track.id}: ${track.durationSec} s listed, other upload '
        '${other.listedSec} s (${list.uploads.length} uploads)',
      );
      found.add((track, other));
    }
    expect(found, hasLength(2), reason: 'two saved songs with other uploads');
    final sameLength = found
        .where((f) => (f.$2.listedSec - f.$1.durationSec).abs() <= 3)
        .length;
    say('within 3 s of the song: $sameLength of 2');

    // ---- 1. A saved song: its file goes, the picked upload streams ----
    final (saved, savedOther) = found[0];
    // Plain cache: a downloaded one is made plain first.
    playback.removeDownload(saved);
    expect(storage.stateOf(saved).pinned, isFalse);
    final savedFile = storage.fileAt(storage.stateOf(saved).path!);
    versions.pick(saved, savedOther);
    expect(await playback.versionChanged(saved), isNull);
    await tester.pump();
    expect(storage.stateOf(saved).path, isNull, reason: 'saved file forgotten');
    expect(savedFile.existsSync(), isFalse, reason: 'saved file deleted');
    final picked = await player.play(saved);
    say(
      'saved row ${saved.id} after the pick: ok ${picked.ok}, from file '
      '${picked.cached}, version ${picked.version?.name}, '
      '${picked.fileSeconds?.toStringAsFixed(1)} s',
    );
    expect(picked.ok, isTrue, reason: 'error: ${picked.error}');
    expect(picked.cached, isFalse, reason: 'streams, not the old file');
    expect(picked.version, VersionState.picked);
    await player.stop();
    versions.reset(saved);
    expect(await playback.versionChanged(saved), isNull);

    // ---- 2. A downloaded song: the new upload replaces the old file ----
    final (pinned, pinnedOther) = found[1];
    expect(await playback.download(pinned), isNull);
    expect(storage.stateOf(pinned).pinned, isTrue);
    final oldPath = storage.stateOf(pinned).path!;
    final oldFile = storage.fileAt(oldPath);
    final oldFacts = measureFile(oldFile)!;
    versions.pick(pinned, pinnedOther);
    final clock = Stopwatch()..start();
    final error = await playback.versionChanged(pinned);
    await tester.pump();
    say(
      'downloaded row ${pinned.id}: replaced in ${clock.elapsedMilliseconds} '
      'ms, error ${error ?? 'none'}',
    );
    expect(error, isNull);
    final newState = storage.stateOf(pinned);
    expect(newState.pinned, isTrue, reason: 'still downloaded');
    expect(newState.path, isNot(oldPath));
    final newFacts = measureFile(storage.fileAt(newState.path!))!;
    say('old file $oldFacts, new file $newFacts');
    expect(oldFile.existsSync(), isFalse, reason: 'old file deleted');
    expect(newFacts.bytes, isNot(oldFacts.bytes), reason: 'another file');
    expect(
      (newFacts.seconds - pinnedOther.listedSec).abs(),
      lessThan(3),
      reason: 'the picked upload',
    );
    final played = await player.play(pinned);
    say(
      'downloaded row ${pinned.id} plays: ok ${played.ok}, from file '
      '${played.cached}, version ${played.version?.name}',
    );
    expect(played.ok, isTrue, reason: 'error: ${played.error}');
    expect(played.cached, isTrue, reason: 'from the new download');
    expect(played.version, VersionState.picked);
    await player.stop();

    // ---- 3. Back to automatic: the own file comes back, downloaded ----
    versions.reset(pinned);
    expect(await playback.versionChanged(pinned), isNull);
    final back = storage.stateOf(pinned);
    expect(back.pinned, isTrue);
    expect(back.path, isNot(newState.path), reason: 'the other name again');
    expect(
      storage.fileAt(newState.path!).existsSync(),
      isFalse,
      reason: "the picked upload's file deleted",
    );
    final backFacts = measureFile(storage.fileAt(back.path!))!;
    say('after reset: $backFacts');
    expect(
      (backFacts.seconds - oldFacts.seconds).abs(),
      lessThan(1),
      reason: "the song's own file again",
    );
    say('version saved file check ok');
  });
}
