import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late LibraryStore store;
  late AudioStorage storage;
  late int vk;
  late List<Track> songs;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_storage');
    store = LibraryStore.open(p.join(dir.path, 'library.db'));
    vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      for (var i = 0; i < 5; i++)
        NewTrack(
          sourceKey: '1_$i',
          artist: 'Исполнитель',
          title: 'Песня $i',
          durationSec: 200,
          addedAt: i,
        ),
    ]);
    songs = store.loadAll().reversed.toList(); // songs[i] has key 1_i
    storage = AudioStorage(dataDir: dir.path, store: store);
  });
  tearDown(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  /// Stores a file of [bytes] bytes for songs[i] as cache, stored at [at].
  String cache(int i, int bytes, {bool pinned = false}) {
    final path = storage.relativePathFor(songs[i]);
    storage.fileAt(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.filled(bytes, i));
    storage.recordStored(songs[i], path, bytes, pinned: pinned);
    return path;
  }

  test('stored files live in the cache folder under internal names', () {
    expect(storage.relativePathFor(songs[3]), p.join('cache', 'vk_1_3.mp3'));
  });

  test('the cache limit removes the songs played longest ago', () {
    store.writeSetting(AudioStorage.limitSetting, '250');
    final paths = [for (var i = 0; i < 3; i++) cache(i, 100)];
    // Under the limit with two songs; the third pushed it over and the
    // oldest stored one (never played) went.
    expect(storage.stateOf(songs[0]).path, isNull);
    expect(storage.fileAt(paths[0]).existsSync(), isFalse);
    expect(store.cachedBytes(), 200);

    // Song 1 was played recently, so song 2 goes next.
    store.addPlay(songs[1].id);
    cache(3, 100);
    expect(storage.stateOf(songs[1]).path, isNotNull);
    expect(storage.stateOf(songs[2]).path, isNull);
    expect(storage.stateOf(songs[3]).path, isNotNull);
  });

  test('downloaded songs and the song playing are never removed', () {
    store.writeSetting(AudioStorage.limitSetting, '150');
    cache(0, 100, pinned: true);
    cache(1, 100);
    expect(store.cachedBytes(), 100, reason: 'downloads do not count');
    storage.applyLimit();
    cache(2, 100);
    expect(storage.stateOf(songs[0]).pinned, isTrue);
    expect(storage.stateOf(songs[1]).path, isNull);

    store.writeSetting(AudioStorage.limitSetting, '0');
    expect(storage.applyLimit(keep: {songs[2].id}), isEmpty);
    expect(storage.stateOf(songs[2]).path, isNotNull);
  });

  test('a file another song still uses is not deleted', () {
    store.writeSetting(AudioStorage.limitSetting, '0');
    final path = cache(0, 100, pinned: true);
    // A second, cached song borrowing the downloaded song's file (the speed
    // gate's filler songs do this).
    store.saveAudioFile(songs[1].id, path, 100);
    expect(storage.applyLimit(), isEmpty);
    expect(storage.fileAt(path).existsSync(), isTrue);
  });

  test('downloading a cached song only marks it downloaded', () async {
    cache(0, 100);
    await storage.download(songs[0], () async => fail('no fetch needed'));
    expect(storage.stateOf(songs[0]).pinned, isTrue);
    expect(store.loadAll().firstWhere((t) => t.id == songs[0].id).pinned, true);
  });

  test('a download of a song being saved while it streams waits for that '
      'save instead of fetching it again', () async {
    final path = storage.relativePathFor(songs[2]);
    final save = Completer<int?>();
    storage.noteSaving(songs[2], save.future);
    // What the player does when the save finishes.
    save.future.then((bytes) {
      storage.fileAt(path)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      storage.recordStored(songs[2], path, bytes!);
    });
    final download = storage.download(
      songs[2],
      () async => fail('must not fetch the song again'),
    );
    expect(storage.isDownloading(songs[2]), isTrue);
    save.complete(3);
    await download;
    expect(storage.stateOf(songs[2]), (path: path, pinned: true));
  });

  test('a song being downloaded is not saved again while it streams: both '
      'would write the same .part file', () async {
    expect(storage.streamSavePath(songs[3]), storage.relativePathFor(songs[3]));
    final release = Completer<Uri?>();
    final download = storage.download(songs[3], () => release.future);
    expect(storage.streamSavePath(songs[3]), isNull);
    release.complete(null);
    await expectLater(download, throwsA(isA<StateError>()));
    expect(storage.streamSavePath(songs[3]), storage.relativePathFor(songs[3]));
  });

  test('a song still saving in the background is not saved a second time '
      'when it plays again: both would write the same .part file', () async {
    final save = Completer<int?>();
    storage.noteSaving(songs[3], save.future);
    expect(storage.streamSavePath(songs[3]), isNull);
    save.complete(null);
    await pumpEventQueue();
    expect(storage.streamSavePath(songs[3]), storage.relativePathFor(songs[3]));
  });

  test('a canceled streaming save makes the download fetch the song', () async {
    final save = Completer<int?>();
    storage.noteSaving(songs[2], save.future);
    var fetched = false;
    final download = storage.download(songs[2], () async {
      fetched = true;
      return null; // the fetch itself is covered below
    });
    save.complete(null);
    await expectLater(download, throwsA(isA<StateError>()));
    expect(fetched, isTrue);
  });

  group('progress of a save', () {
    test('a song not stored has nothing saved; a stored one all of it', () {
      cache(0, 100);
      expect(storage.savedShare(songs[0]), 1);
      expect(storage.savedShare(songs[1]), 0);
    });

    test('the saved part grows while the song is saved, then the state '
        'takes over', () async {
      final save = Completer<int?>();
      storage.noteSaving(songs[1], save.future);
      expect(storage.isSaving(songs[1]), isTrue);
      expect(storage.savedShare(songs[1]), 0);
      storage.noteProgress(songs[1], 25, 100);
      expect(storage.savedShare(songs[1]), 0.25);

      save.complete(null);
      await save.future;
      await Future<void>.delayed(Duration.zero);
      expect(storage.isSaving(songs[1]), isFalse);
      expect(storage.savedShare(songs[1]), 0, reason: 'nothing was kept');
    });

    test('the list hears only when a save starts and ends', () async {
      var listRebuilds = 0;
      var progressEvents = 0;
      storage.addListener(() => listRebuilds++);
      storage.progress.addListener(() => progressEvents++);
      final save = Completer<int?>();
      storage.noteSaving(songs[1], save.future);
      expect(listRebuilds, 1);
      for (var bytes = 0; bytes <= 1000; bytes += 7) {
        storage.noteProgress(songs[1], bytes, 1000);
      }
      expect(listRebuilds, 1);
      // Whole percents only, however small the chunks are.
      expect(progressEvents, lessThanOrEqualTo(101));
      expect(progressEvents, greaterThan(50));
      save.complete(null);
      await Future<void>.delayed(Duration.zero);
      expect(listRebuilds, 2);
    });

    test('an unknown size shows no progress', () {
      storage.noteSaving(songs[1], Completer<int?>().future);
      storage.noteProgress(songs[1], 500, -1);
      expect(storage.savedShare(songs[1]), 0);
    });
  });

  group('downloads over HTTP', () {
    late HttpServer server;
    final audio = List<int>.generate(70000, (i) => i % 253);
    final otherAudio = List<int>.generate(69000, (i) => i % 251);
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path == '/missing') {
          request.response.statusCode = HttpStatus.notFound;
        } else if (request.uri.path == '/other') {
          // Another version of the song: other bytes.
          request.response.contentLength = otherAudio.length;
          request.response.add(otherAudio);
        } else if (request.uri.path == '/broken') {
          // What VK's audio server answers for a file it cannot deliver.
          request.response.statusCode = HttpStatus.gatewayTimeout;
        } else {
          request.response.contentLength = audio.length;
          request.response.add(audio);
        }
        await request.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    test('a download fetches the song and keeps it', () async {
      final notified = <bool>[];
      storage.addListener(() => notified.add(storage.isDownloading(songs[4])));
      await storage.download(
        songs[4],
        () async => Uri.parse('http://127.0.0.1:${server.port}/a.mp3'),
      );
      final state = storage.stateOf(songs[4]);
      expect(state.pinned, isTrue);
      expect(storage.fileAt(state.path!).readAsBytesSync(), audio);
      expect(notified.first, isTrue, reason: 'shown as downloading');
      expect(storage.isDownloading(songs[4]), isFalse);

      final reopened = store.loadAll().firstWhere((t) => t.id == songs[4].id);
      expect(reopened.isDownloaded, isTrue);
    });

    test('a save for lyrics fitting (no pin) keeps the song as plain cache, '
        'and leaves a stored song as it is (plan 10 G2)', () async {
      await storage.download(
        songs[4],
        () async => Uri.parse('http://127.0.0.1:${server.port}/a.mp3'),
        pin: false,
      );
      final state = storage.stateOf(songs[4]);
      expect(state.pinned, isFalse);
      expect(storage.fileAt(state.path!).readAsBytesSync(), audio);
      expect(
        store.loadAll().firstWhere((t) => t.id == songs[4].id).isDownloaded,
        isFalse,
      );
      cache(0, 100);
      await storage.download(
        songs[0],
        () async => fail('no fetch needed'),
        pin: false,
      );
      expect(storage.stateOf(songs[0]).pinned, isFalse);
    });

    test('a fit save and a Download of the same song wait for each other: '
        'the fit gets the file and the Download its pin (Codex review: the '
        'second one returned at once)', () async {
      final url = Uri.parse('http://127.0.0.1:${server.port}/a.mp3');
      final save = storage.download(songs[4], () async => url, pin: false);
      final pinning = storage.download(
        songs[4],
        () async => fail('fetched twice'),
      );
      await save;
      await pinning;
      expect(storage.stateOf(songs[4]).pinned, isTrue);
      // The other way round: a fit asking during a Download gets its file.
      final download = storage.download(songs[3], () async => url);
      final fitSave = storage.download(
        songs[3],
        () async => fail('fetched twice'),
        pin: false,
      );
      await download;
      await fitSave;
      expect(storage.hasFile(songs[3]), isTrue);
      expect(storage.stateOf(songs[3]).pinned, isTrue);
    });

    // B46 (session 137): another version chosen for a downloaded song.
    group('replacing a download', () {
      Future<String> downloaded() async {
        await storage.download(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/a.mp3'),
        );
        return storage.stateOf(songs[4]).path!;
      }

      test('a SoundCloud version is fetched by its own fetcher as .m4a, and '
          'replaces a VK download (plan 24 B4)', () async {
        final old = await downloaded();
        final heard = <(int, int)>[];
        await storage.replaceDownload(
          songs[4],
          () async => fail('no link for SoundCloud'),
          extension: AudioStorage.m4aExtension,
          fetch: (target, onProgress) async {
            onProgress(1, 4);
            target.parent.createSync(recursive: true);
            target.writeAsBytesSync([1, 2, 3]);
            heard.add((4, 4));
            return 3;
          },
        );
        final state = storage.stateOf(songs[4]);
        expect(state.path, endsWith('.m4a'));
        expect(state.pinned, isTrue);
        expect(storage.fileAt(state.path!).readAsBytesSync(), [1, 2, 3]);
        expect(storage.fileAt(old).existsSync(), isFalse);
        expect(heard, isNotEmpty);
        // A second SoundCloud replacement takes the other name.
        await storage.replaceDownload(
          songs[4],
          () async => fail('no link for SoundCloud'),
          extension: AudioStorage.m4aExtension,
          fetch: (target, onProgress) async {
            target.writeAsBytesSync([4]);
            return 1;
          },
        );
        expect(storage.stateOf(songs[4]).path, endsWith('.v2.m4a'));
        expect(storage.fileAt(state.path!).existsSync(), isFalse);
      });

      test('the new version takes the old file\'s place once whole, under '
          'another name (the old one may be open in the player)', () async {
        final old = await downloaded();
        await storage.replaceDownload(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/other'),
        );
        final state = storage.stateOf(songs[4]);
        expect(state.pinned, isTrue);
        expect(state.path, isNot(old));
        expect(storage.fileAt(state.path!).readAsBytesSync(), otherAudio);
        expect(storage.fileAt(old).existsSync(), isFalse);
        final reopened = store.loadAll().firstWhere((t) => t.id == songs[4].id);
        expect(reopened.localPath, state.path);
        expect(reopened.isDownloaded, isTrue);
        // The next replacement goes back to the first name.
        await storage.replaceDownload(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/a.mp3'),
        );
        expect(storage.stateOf(songs[4]).path, old);
        expect(storage.fileAt(old).readAsBytesSync(), audio);
        expect(storage.fileAt(state.path!).existsSync(), isFalse);
      });

      test(
        'a download stored with a Windows path (cache\\...) is replaced '
        'under the other name, never deleted after it (live check 137i)',
        () async {
          final windowsPath = r'cache\vk_1_4.mp3';
          storage.fileAt(windowsPath)
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(audio);
          storage.recordStored(
            songs[4],
            windowsPath,
            audio.length,
            pinned: true,
          );
          expect(storage.hasFile(songs[4]), isTrue);
          await storage.replaceDownload(
            songs[4],
            () async => Uri.parse('http://127.0.0.1:${server.port}/other'),
          );
          final state = storage.stateOf(songs[4]);
          expect(storage.fileAt(state.path!).readAsBytesSync(), otherAudio);
          expect(storage.hasFile(songs[4]), isTrue);
        },
      );

      // Plan 24 B0: the user chose another version, its download failed;
      // the old download is outdated until a new file takes its place.
      test('a new file clears an outdated download, and the save of a '
          'stream under the usual name takes the place of a .v2 one', () async {
        final old = await downloaded();
        await storage.replaceDownload(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/other'),
        );
        final second = storage.stateOf(songs[4]).path!;
        expect(second, isNot(old));
        storage.markOutdated(songs[4]);
        expect(storage.isOutdated(songs[4]), isTrue);
        // The next play streams the version chosen now and saves it.
        final usual = storage.relativePathFor(songs[4]);
        storage.fileAt(usual).writeAsBytesSync(otherAudio);
        storage.recordStored(songs[4], usual, otherAudio.length);
        final state = storage.stateOf(songs[4]);
        expect(state.path, usual);
        expect(state.pinned, isTrue, reason: 'still downloaded');
        expect(storage.isOutdated(songs[4]), isFalse);
        expect(storage.fileAt(second).existsSync(), isFalse);
      });

      test('a failed replacement leaves the download outdated', () async {
        await downloaded();
        storage.markOutdated(songs[4]);
        await expectLater(
          storage.replaceDownload(
            songs[4],
            () async => Uri.parse('http://127.0.0.1:${server.port}/missing'),
          ),
          throwsA(isA<HttpException>()),
        );
        expect(storage.isOutdated(songs[4]), isTrue);
        await storage.replaceDownload(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/other'),
        );
        expect(storage.isOutdated(songs[4]), isFalse);
      });

      test('a failed replacement keeps the old download playable', () async {
        final old = await downloaded();
        await expectLater(
          storage.replaceDownload(
            songs[4],
            () async => Uri.parse('http://127.0.0.1:${server.port}/missing'),
          ),
          throwsA(isA<HttpException>()),
        );
        final state = storage.stateOf(songs[4]);
        expect(state.path, old);
        expect(state.pinned, isTrue);
        expect(storage.fileAt(old).readAsBytesSync(), audio);
        expect(storage.isDownloading(songs[4]), isFalse);
        expect(
          Directory(p.join(dir.path, 'cache')).listSync().map((f) => f.path),
          [storage.fileAt(old).path],
          reason: 'no .part file left',
        );
      });
    });

    test('a download reports how far it got and ends fully stored', () async {
      final shares = <double>[];
      storage.progress.addListener(
        () => shares.add(storage.savedShare(songs[4])),
      );
      await storage.download(
        songs[4],
        () async => Uri.parse('http://127.0.0.1:${server.port}/a.mp3'),
      );
      expect(shares, isNotEmpty);
      expect(shares, orderedEquals([...shares]..sort()));
      expect(shares.last, 1);
      expect(storage.savedShare(songs[4]), 1);
    });

    test('a failed download leaves nothing behind', () async {
      await expectLater(
        storage.download(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/missing'),
        ),
        throwsA(isA<HttpException>()),
      );
      expect(storage.stateOf(songs[4]).path, isNull);
      expect(storage.isDownloading(songs[4]), isFalse);
      final cacheDir = Directory(p.join(dir.path, 'cache'));
      expect(cacheDir.existsSync() ? cacheDir.listSync() : [], isEmpty);
    });

    // No other copy's file is ever kept instead (user, 2026-11-04: a live
    // recording came in for a studio one).
    test('a file the server cannot deliver is reported', () async {
      await expectLater(
        storage.download(
          songs[4],
          () async => Uri.parse('http://127.0.0.1:${server.port}/broken'),
        ),
        throwsA(
          isA<AudioServerException>().having(
            (error) => error.status,
            'status',
            HttpStatus.gatewayTimeout,
          ),
        ),
      );
      expect(storage.stateOf(songs[4]).path, isNull);
    });

    test('a song VK has no stream for cannot be downloaded', () async {
      await expectLater(
        storage.download(songs[4], () async => null),
        throwsA(isA<StateError>()),
      );
    });
  });

  test('a removed stored file is gone, downloaded or not', () {
    final cached = cache(0, 100);
    final downloaded = cache(1, 100, pinned: true);
    storage.removeStored(songs[0]);
    storage.removeStored(songs[1]);
    for (final (i, path) in [(0, cached), (1, downloaded)]) {
      expect(storage.stateOf(songs[i]), (path: null, pinned: false));
      expect(storage.fileAt(path).existsSync(), isFalse);
      expect(store.audioPathUsers(path), 0);
    }
    storage.removeStored(songs[2]); // not stored: nothing happens
  });

  test('removing a download makes the song plain cache again', () {
    store.writeSetting(AudioStorage.limitSetting, '50');
    cache(0, 100, pinned: true);
    storage.removeDownload(songs[0], keep: {songs[0].id});
    expect(storage.stateOf(songs[0]), (
      path: storage.relativePathFor(songs[0]),
      pinned: false,
    ));
    storage.removeDownload(songs[1]); // not stored: nothing happens
    // Over the limit now, and no longer kept: it goes.
    storage.applyLimit();
    expect(storage.stateOf(songs[0]).path, isNull);
  });

  group('Settings, Storage (plan 13 C1)', () {
    test('the use is told apart: cached songs and downloaded songs', () {
      cache(0, 100, pinned: true);
      cache(1, 50);
      cache(2, 30);
      expect(storage.cachedBytes, 80);
      expect(storage.downloadedBytes, 100);
    });

    test('a smaller limit trims the cache at once, the oldest first, never '
        'a downloaded song nor the song playing', () {
      cache(0, 100, pinned: true);
      for (var i = 1; i <= 4; i++) {
        cache(i, 100);
      }
      // Played lately: it stays longest.
      store.addPlay(
        songs[1].id,
        atMs: DateTime.now().millisecondsSinceEpoch + 60000,
      );
      var heard = 0;
      storage.addListener(() => heard++);

      // Song 2, stored first, would go first; it plays, so 3 and 4 go.
      final removed = storage.setLimit(250, keep: {songs[2].id});
      expect(removed, [songs[3].id, songs[4].id]);
      expect(storage.limitBytes, 250);
      expect(store.readSetting(AudioStorage.limitSetting), '250');
      expect(storage.stateOf(songs[0]).pinned, isTrue);
      expect(storage.stateOf(songs[1]).path, isNotNull);
      expect(storage.stateOf(songs[2]).path, isNotNull);
      expect(storage.cachedBytes, 200);
      expect(heard, greaterThan(0));
    });

    test('No limit keeps every cached song and survives a restart', () {
      storage.setLimit(null);
      expect(storage.limitBytes, isNull);
      for (var i = 0; i < 5; i++) {
        cache(i, 100);
      }
      expect(storage.cachedBytes, 500);
      final again = AudioStorage(dataDir: dir.path, store: store);
      expect(again.limitBytes, isNull);
      expect(again.applyLimit(), isEmpty);

      storage.setLimit(AudioStorage.defaultLimitBytes);
      expect(
        AudioStorage(dataDir: dir.path, store: store).limitBytes,
        AudioStorage.defaultLimitBytes,
      );
    });

    test('Clear cache removes cached audio only, keeps the song playing and '
        'says what it freed', () {
      final pinned = cache(0, 100, pinned: true);
      final paths = [for (var i = 1; i <= 3; i++) cache(i, 40)];

      final cleared = storage.clearCache(keep: {songs[3].id});
      expect(cleared, (songs: 2, bytes: 80));
      expect(storage.fileAt(paths[0]).existsSync(), isFalse);
      expect(storage.fileAt(paths[1]).existsSync(), isFalse);
      expect(storage.fileAt(paths[2]).existsSync(), isTrue);
      expect(storage.stateOf(songs[3]).path, paths[2]);
      expect(storage.fileAt(pinned).existsSync(), isTrue);
      expect(storage.stateOf(songs[0]).pinned, isTrue);
      expect(storage.cachedBytes, 40);
      expect(storage.downloadedBytes, 100);
    });

    test('Clear cache keeps a file the playing song shares with another', () {
      final path = cache(1, 40);
      // A merged copy pointing at the same file.
      store.saveAudioFile(songs[2].id, path, 40);
      final cleared = storage.clearCache(keep: {songs[1].id});
      expect(cleared.songs, 1);
      expect(cleared.bytes, 0, reason: 'the file itself stays');
      expect(storage.fileAt(path).existsSync(), isTrue);
    });

    test('a file that cannot be deleted keeps its song cached, so no file '
        'is left that nothing counts (review)', () {
      final kept = cache(1, 40);
      final gone = cache(2, 40);
      // A folder where song 1's file is: deleting it as a file fails, as a
      // file another program holds open does on Windows.
      storage.fileAt(kept).deleteSync();
      Directory(storage.fileAt(kept).path).createSync();
      final cleared = storage.clearCache();
      expect(cleared, (songs: 1, bytes: 40));
      expect(storage.stateOf(songs[1]).path, kept);
      expect(storage.stateOf(songs[2]).path, isNull);
      expect(storage.fileAt(gone).existsSync(), isFalse);
      expect(storage.cachedBytes, 40);
    });

    test('what Clear cache would remove leaves out the songs in use and '
        'shared files', () {
      cache(0, 100, pinned: true);
      final shared = cache(1, 40);
      store.saveAudioFile(songs[2].id, shared, 40);
      cache(3, 30);
      cache(4, 20);
      expect(storage.clearable(keep: {songs[4].id}), (songs: 3, bytes: 70));
      expect(storage.clearable(keep: {songs[1].id}), (songs: 3, bytes: 50));
    });

    test('Clear cache with nothing cached does nothing', () {
      cache(0, 100, pinned: true);
      expect(storage.clearCache(), (songs: 0, bytes: 0));
    });
  });
}
