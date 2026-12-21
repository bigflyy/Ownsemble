// Real check of plan 24 B3-B4 inside the app: a SoundCloud version picked
// for a library song plays, is saved and plays again from disk. The real
// app on a copy of the test library (checks-linux.sh live), real SoundCloud
// through this PC's line, muted, on its own Xvfb.
//
//   checks-linux.sh live TAG integration_test/soundcloud_version_live_test.dart
//
// For up to 3 library songs SoundCloud has a full copy of (searched through
// the Versions list, as the app does): the copy is picked, played (sound
// decoded: mpv reports a sample rate and the position moves), saved whole
// as .m4a while it plays, then played again from the file. One of them is
// downloaded instead of saved, and its pick is then reset: the download
// becomes VK's own file again. Prints row ids, counts and times only: no
// titles, keys or links.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ownsemble/library/song_version.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/library/upload_ref.dart';
import 'package:ownsemble/main.dart' as app;
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/ui/library_screen.dart';

const dataDir = String.fromEnvironment('OWNSEMBLE_DATA');
const session = String.fromEnvironment('OWNSEMBLE_SESSION');

// ignore: avoid_print
void say(String line) => print('scv: $line');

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

  testWidgets('a SoundCloud version plays, is saved and replays', (
    tester,
  ) async {
    expect(dataDir, isNotEmpty, reason: 'pass --dart-define=OWNSEMBLE_DATA');
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await app.main(['--data-dir', dataDir, '--vk-session', session, '--muted']);
    await tester.pump();
    final screen = tester.widget<LibraryScreen>(find.byType(LibraryScreen));
    final library = screen.library;
    final player = screen.player;
    final playback = screen.playback;
    final versions = player.versions!;
    final storage = player.storage!;
    await waitUntil(
      tester,
      () => player.isReady && library.all.isNotEmpty,
      what: 'player ready and the library listed',
    );
    expect(player.soundCloud, isNotNull, reason: 'wired in main');

    // ---- Songs SoundCloud has (the Versions list's search) ----
    final candidates = library.all
        .where((t) => t.inLibrary && !t.isGone && !storage.hasFile(t))
        .take(25)
        .toList();
    final picked = <(Track, SongVersion)>[];
    var searched = 0, failed = 0;
    for (final track in candidates) {
      if (picked.length == 3) break;
      final route = player.ownRoutesFor(track).firstOrNull;
      final clock = Stopwatch()..start();
      final list = versions.listOf(track, route);
      await waitUntil(
        tester,
        () => !list.soundCloudSearching,
        timeout: const Duration(seconds: 30),
        what: 'SoundCloud search',
      );
      searched++;
      if (list.soundCloudError != null) {
        failed++;
        say('row ${track.id}: search failed (${list.soundCloudError})');
        continue;
      }
      final match = list.soundCloudUploads
          .where((v) => v.matches(track.durationSec))
          .firstOrNull;
      say(
        'row ${track.id}: ${list.soundCloudUploads.length} uploads, '
        '${match == null ? 'none within 1 s' : 'one within 1 s'} '
        '(${clock.elapsedMilliseconds} ms)',
      );
      if (match != null) picked.add((track, match));
    }
    say('searched $searched songs, $failed failed, ${picked.length} picked');
    expect(picked, isNotEmpty, reason: 'SoundCloud has some test songs');

    // ---- Pick, play (saved while it plays), replay from the file ----
    for (final (index, (track, version)) in picked.indexed) {
      final download = index == picked.length - 1 && picked.length > 1;
      versions.pick(track, version);
      final choice = versions.choiceFor(track)!;
      expect(UploadRef.parse(choice.fileKey!).soundCloudId, isNotNull);
      if (download) {
        final clock = Stopwatch()..start();
        final error = await playback.download(track);
        expect(error, isNull, reason: 'row ${track.id} downloaded');
        final state = storage.stateOf(track);
        expect(state.pinned, isTrue);
        expect(state.path, endsWith(AudioStorage.m4aExtension));
        say(
          'row ${track.id}: downloaded in ${clock.elapsedMilliseconds} ms, '
          '${storage.fileAt(state.path!).lengthSync()} bytes',
        );
      } else {
        final timing = await player.play(track);
        await tester.pump();
        expect(timing.ok, isTrue, reason: 'row ${track.id}: ${timing.error}');
        expect(timing.cached, isFalse);
        expect(timing.sampleRate ?? 0, greaterThan(0), reason: 'decoded');
        say(
          'row ${track.id}: streamed, resolve ${timing.resolveMs} ms, '
          'sound ${timing.toSoundMs} ms, ${timing.sampleRate} Hz, '
          'length ${timing.fileSeconds?.toStringAsFixed(1)} s '
          '(picked ${version.file?.seconds.toStringAsFixed(1)} s)',
        );
        // Saved whole while it plays (a short song may be whole before
        // its sound starts).
        await waitUntil(
          tester,
          () => storage.stateOf(track).path != null,
          timeout: const Duration(seconds: 60),
          what: 'row ${track.id} saved',
        );
        final state = storage.stateOf(track);
        expect(state.path, endsWith(AudioStorage.m4aExtension));
        final file = storage.fileAt(state.path!);
        final head = file.openSync();
        expect(isMp4Head(head.readSync(8)), isTrue, reason: 'an MP4 file');
        head.closeSync();
        say('row ${track.id}: saved, ${file.lengthSync()} bytes');
      }
      final again = await player.play(track);
      await tester.pump();
      expect(again.ok, isTrue, reason: 'row ${track.id}: ${again.error}');
      expect(again.cached, isTrue, reason: 'from the file');
      expect(again.sampleRate ?? 0, greaterThan(0));
      await Future<void>.delayed(const Duration(seconds: 2));
      final at = player.position;
      say(
        'row ${track.id}: from disk, sound ${again.toSoundMs} ms, '
        '${again.sampleRate} Hz, position ${at.inMilliseconds} ms after 2 s',
      );
      expect(at.inMilliseconds, greaterThan(500), reason: 'it plays on');
      await player.stop();
    }

    // ---- Back to automatic: the download becomes VK's own file ----
    if (picked.length > 1) {
      final (track, _) = picked.last;
      versions.reset(track);
      final error = await playback.versionChanged(track);
      expect(error, isNull, reason: 'row ${track.id} replaced');
      final state = storage.stateOf(track);
      expect(state.pinned, isTrue);
      expect(state.path, endsWith('.mp3'));
      expect(measureFile(storage.fileAt(state.path!)), isNotNull);
      say('row ${track.id}: reset, the download is an MP3 from VK again');
      await player.stop();
    }

    // Nothing of SoundCloud's parts stays once the songs are closed.
    await player.soundCloud!.close();
    final parts = player.soundCloud!.partsRoot;
    final left = parts.existsSync() ? parts.listSync().length : 0;
    say('parts folders left after close: $left');
    expect(left, 0);
  });
}
