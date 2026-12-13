import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/playback/mp3_length.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/id3_tag.dart';
import 'package:ownsemble/storage/readable_files.dart';
import 'package:path/path.dart' as p;

/// Plan 13 D3: readable song files. With the setting on, each downloaded
/// song is also kept as "Artist - Title.mp3" with tags and cover in a folder
/// the user picks; off, nothing new is written and the folder is left as it
/// is; a removed download takes its readable copy with it.

/// VK's own small tag (ID3v2.4, the encoder's name), as its files start.
final _vkTag = [
  ...ascii.encode('ID3'), 4, 0, 0, 0, 0, 0, 24, //
  ...ascii.encode('TSSE'), 0, 0, 0, 14, 0, 0, //
  3, ...ascii.encode('Lavf58.76.10'), 0,
];

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 9, 9, 9]);

/// Fake MP3 audio for song [i]: frame-sync bytes, then the song's number.
List<int> _audio(int i, [int length = 3000]) => [
  0xFF,
  0xFB,
  0x90,
  0x64,
  ...List.filled(length, i),
];

void main() {
  late Directory dir;
  late Directory music;
  late LibraryStore store;
  late AudioStorage storage;
  late ReadableFiles files;
  late int vk;
  late List<Track> songs;
  late int? free;
  late List<int> coversAsked;
  Completer<void>? coverHold;

  ReadableFiles make() => ReadableFiles(
    store: store,
    storage: storage,
    cover: (track) async {
      coversAsked.add(track.id);
      final hold = coverHold;
      if (hold != null) await hold.future;
      return track.title.contains('no cover') ? null : _jpeg;
    },
    defaultFolder: () => music.path,
    freeBytes: (_) => free,
    quickDelay: const Duration(milliseconds: 1),
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_readable');
    music = Directory(p.join(dir.path, 'Music', 'Ownsemble'));
    Directory(p.join(dir.path, 'data')).createSync();
    store = LibraryStore.open(p.join(dir.path, 'data', 'library.db'));
    vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_0',
        artist: 'Земфира',
        title: 'Искала',
        album: 'Вендетта',
        durationSec: 200,
        addedAt: 0,
      ),
      const NewTrack(
        sourceKey: '1_1',
        artist: 'AC/DC',
        title: 'Back: "In" Black?',
        durationSec: 200,
        addedAt: 1,
      ),
      // Two songs of one name (two uploads of the same song).
      const NewTrack(
        sourceKey: '1_2',
        artist: 'Кино',
        title: 'Группа крови',
        durationSec: 200,
        addedAt: 2,
      ),
      const NewTrack(
        sourceKey: '1_3',
        artist: 'Кино',
        title: 'Группа крови',
        durationSec: 200,
        addedAt: 3,
      ),
      const NewTrack(
        sourceKey: '1_4',
        artist: 'Artist',
        title: 'Song with no cover',
        durationSec: 200,
        addedAt: 4,
      ),
    ]);
    songs = store.loadAll().reversed.toList(); // songs[i] has key 1_i
    storage = AudioStorage(dataDir: p.join(dir.path, 'data'), store: store);
    free = null;
    coversAsked = [];
    coverHold = null;
    files = make();
  });

  tearDown(() async {
    await files.whenIdle();
    files.dispose();
    store.close();
    dir.deleteSync(recursive: true);
  });

  /// Stores song [i]'s audio (VK's tag, then [_audio]) and marks it
  /// downloaded, or only cached.
  void store_(int i, {bool pinned = true, int length = 3000}) {
    final path = storage.relativePathFor(songs[i]);
    final bytes = [..._vkTag, ..._audio(i, length)];
    storage.fileAt(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    storage.recordStored(songs[i], path, bytes.length, pinned: pinned);
  }

  List<String> names([Directory? folder]) {
    final where = folder ?? music;
    if (!where.existsSync()) return [];
    return [for (final entry in where.listSync()) p.basename(entry.path)]
      ..sort();
  }

  File fileOf(String name, [Directory? folder]) =>
      File(p.join((folder ?? music).path, name));

  test('off: a download writes nothing and no folder is made', () async {
    store_(0);
    await files.sync(full: true);
    expect(files.on, isFalse);
    expect(music.existsSync(), isFalse);
  });

  test('on: a download is written as "Artist - Title.mp3" with its tags, '
      'the audio unchanged after them', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    expect(names(), ['Земфира - Искала.mp3']);
    final bytes = fileOf('Земфира - Искала.mp3').readAsBytesSync();
    final tags = readId3v23(bytes)!;
    expect(tags.title, 'Искала');
    expect(tags.artist, 'Земфира');
    expect(tags.album, 'Вендетта');
    expect(tags.cover, _jpeg);
    expect(tags.ownId, 'vk_1_0');
    // VK's own tag is replaced, not kept inside the audio.
    expect(bytes.sublist(audioStartOf(bytes)!), _audio(0));
    expect(files.written, (songs: 1, bytes: bytes.length));
    expect(files.error, isNull);
  });

  test('characters Windows refuses in names become "_"', () async {
    files.setOn(true);
    store_(1);
    await files.sync();
    expect(names(), ['AC_DC - Back_ _In_ Black_.mp3']);
    expect(
      readId3v23(fileOf(names().single).readAsBytesSync())!.title,
      'Back: "In" Black?',
      reason: 'the tag keeps the real name',
    );
  });

  test('two songs of one name are kept apart, and stay so', () async {
    files.setOn(true);
    store_(2);
    store_(3);
    await files.sync();
    expect(names(), ['Кино - Группа крови (2).mp3', 'Кино - Группа крови.mp3']);
    final ids = {
      for (final name in names())
        readId3v23(fileOf(name).readAsBytesSync())!.ownId: name,
    };
    expect(ids.keys, unorderedEquals(['vk_1_2', 'vk_1_3']));
    // Another pass renames nothing.
    await files.sync(full: true);
    expect({
      for (final name in names())
        readId3v23(fileOf(name).readAsBytesSync())!.ownId: name,
    }, ids);
  });

  test("a user's own file of that name is never overwritten", () async {
    music.createSync(recursive: true);
    fileOf('Земфира - Искала.mp3').writeAsStringSync('mine');
    files.setOn(true);
    store_(0);
    await files.sync();
    expect(fileOf('Земфира - Искала.mp3').readAsStringSync(), 'mine');
    expect(names(), ['Земфира - Искала (2).mp3', 'Земфира - Искала.mp3']);
  });

  test('a file of ours found under its name is used again, not doubled '
      '(its record lost)', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    store.removeReadableFile(songs[0].id);
    await files.sync(full: true);
    expect(names(), ['Земфира - Искала.mp3']);
  });

  test('a removed download removes its readable copy', () async {
    files.setOn(true);
    store_(0);
    store_(2);
    await files.sync();
    expect(names(), hasLength(2));
    storage.removeDownload(songs[0]);
    await files.sync();
    expect(names(), ['Кино - Группа крови.mp3']);
    storage.removeStored(songs[2]);
    await files.sync();
    expect(names(), isEmpty);
    expect(files.written.songs, 0);
  });

  test(
    'a removed download whose file is no longer ours leaves the file',
    () async {
      files.setOn(true);
      store_(0);
      await files.sync();
      fileOf('Земфира - Искала.mp3').writeAsStringSync('replaced by the user');
      storage.removeDownload(songs[0]);
      await files.sync();
      expect(names(), ['Земфира - Искала.mp3']);
    },
  );

  test('off: nothing new is written and the folder is left as it is', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    files.setOn(false);
    store_(2);
    storage.removeDownload(songs[0]);
    await files.sync(full: true);
    expect(names(), ['Земфира - Искала.mp3']);
  });

  test(
    'switching on copies the downloads made before, not cached songs',
    () async {
      store_(0);
      store_(2, pinned: false);
      files.setOn(true);
      await files.whenIdle();
      expect(names(), ['Земфира - Искала.mp3']);
    },
  );

  test(
    'a download made while on is written without asking for a pass',
    () async {
      files.setOn(true);
      await files.whenIdle();
      store_(0);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await files.whenIdle();
      expect(names(), ['Земфира - Искала.mp3']);
    },
  );

  test("a song's new name renames its file", () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_0',
        artist: 'Земфира',
        title: 'Искала (live)',
        album: 'Вендетта',
        durationSec: 200,
        addedAt: 0,
      ),
    ]);
    await files.sync();
    expect(names(), ['Земфира - Искала (live).mp3']);
    expect(
      readId3v23(fileOf(names().single).readAsBytesSync())!.title,
      'Искала (live)',
    );
  });

  test('new audio for a song (another version) is written again', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    store_(0, length: 5000);
    await files.sync();
    final bytes = fileOf('Земфира - Искала.mp3').readAsBytesSync();
    expect(bytes.sublist(audioStartOf(bytes)!), _audio(0, 5000));
  });

  test(
    'a new folder: the files move there, the old folder keeps no copy',
    () async {
      files.setOn(true);
      store_(0);
      store_(2);
      await files.sync();
      final other = Directory(p.join(dir.path, 'Elsewhere'));
      files.setFolder(other.path);
      await files.whenIdle();
      expect(files.folder, other.path);
      expect(names(other), ['Земфира - Искала.mp3', 'Кино - Группа крови.mp3']);
      expect(names(), isEmpty);
      expect(files.written.songs, 2);
    },
  );

  test('a file the user deleted is written again by a full pass', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    fileOf('Земфира - Искала.mp3').deleteSync();
    await files.sync();
    expect(names(), isEmpty, reason: 'a quick pass does not look at disk');
    await files.sync(full: true);
    expect(names(), ['Земфира - Искала.mp3']);
  });

  test('songs sharing one stored file (merged copies) get one file', () async {
    files.setOn(true);
    store_(2);
    final shared = storage.stateOf(songs[2]).path!;
    store.saveAudioFile(songs[3].id, shared, 100, pinned: true);
    await files.sync();
    expect(names(), ['Кино - Группа крови.mp3']);
  });

  test('without a cover the file is still written, with no picture', () async {
    files.setOn(true);
    store_(4);
    await files.sync();
    final tags = readId3v23(fileOf(names().single).readAsBytesSync())!;
    expect(tags.title, 'Song with no cover');
    expect(tags.cover, isNull);
  });

  test(
    'stops while less than 1 GB would stay free, and goes on later',
    () async {
      files.setOn(true);
      store_(0);
      free = ReadableFiles.reserveBytes + 1000;
      await files.sync();
      expect(names(), isEmpty);
      expect(files.error, contains('1 GB'));
      free = 10 * ReadableFiles.reserveBytes;
      await files.sync();
      expect(names(), ['Земфира - Искала.mp3']);
      expect(files.error, isNull);
    },
  );

  test('a folder that cannot be written says so and does not throw', () async {
    final blocker = File(p.join(dir.path, 'a file'))..writeAsStringSync('x');
    files.setFolder(p.join(blocker.path, 'inside'));
    files.setOn(true);
    store_(0);
    await files.whenIdle();
    await files.sync();
    expect(files.error, isNotNull);
    expect(files.written.songs, 0);
  });

  test('a pass asked for during a pass runs after it', () async {
    files.setOn(true);
    store_(0);
    final first = files.sync();
    store_(2);
    final second = files.sync();
    await Future.wait([first, second]);
    expect(names(), ['Земфира - Искала.mp3', 'Кино - Группа крови.mp3']);
  });

  test('the setting and the folder are kept in the library', () async {
    files.setOn(true);
    files.setFolder(p.join(dir.path, 'Picked'));
    await files.whenIdle();
    final again = make();
    addTearDown(again.dispose);
    expect(again.on, isTrue);
    expect(again.folder, p.join(dir.path, 'Picked'));
  });

  test('the folder is Music\\Ownsemble until one is picked', () {
    expect(files.folder, music.path);
  });

  test('progress: how many of how many while writing', () async {
    files.setOn(true);
    await files.whenIdle();
    store_(0);
    store_(2);
    final seen = <String>{};
    void look() {
      if (files.running) seen.add('${files.done}/${files.total}');
    }

    files.addListener(look);
    await files.sync();
    files.removeListener(look);
    expect(seen, containsAll(['0/2', '1/2']));
    expect(files.running, isFalse);
  });

  // ---- Review of D3 (fresh Opus) ----

  test(
    "a file of ours the user replaced is not overwritten by new audio",
    () async {
      files.setOn(true);
      store_(0);
      await files.sync();
      fileOf('Земфира - Искала.mp3').writeAsStringSync('my own rip');
      store_(0, length: 5000);
      await files.sync();
      expect(fileOf('Земфира - Искала.mp3').readAsStringSync(), 'my own rip');
      expect(names(), ['Земфира - Искала (2).mp3', 'Земфира - Искала.mp3']);
    },
  );

  test('switched off during a pass, no further copy is written', () async {
    files.setOn(true);
    await files.whenIdle();
    store_(0);
    store_(2);
    coverHold = Completer<void>();
    final pass = files.sync();
    while (coversAsked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    files.setOn(false);
    coverHold!.complete();
    await pass;
    await files.whenIdle();
    expect(names().length, lessThanOrEqualTo(1));
  });

  test(
    'a folder changed during a pass: nothing more goes to the old one',
    () async {
      files.setOn(true);
      await files.whenIdle();
      store_(0);
      store_(2);
      coverHold = Completer<void>();
      final pass = files.sync();
      while (coversAsked.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final other = Directory(p.join(dir.path, 'Elsewhere'));
      files.setFolder(other.path);
      coverHold!.complete();
      await pass;
      await files.whenIdle();
      expect(names(), isEmpty);
      expect(names(other), hasLength(2));
    },
  );

  test('a pass lets the app draw between files (moves too)', () async {
    files.setOn(true);
    for (final i in [0, 1, 2]) {
      store_(i);
    }
    await files.sync();
    var doneWhenFired = -1;
    files.setFolder(p.join(dir.path, 'Elsewhere'));
    Timer.run(() => doneWhenFired = files.done);
    await files.whenIdle();
    expect(doneWhenFired, lessThan(3), reason: 'a timer ran mid-pass');
  });

  test(
    "a song renamed by a sync is renamed when told the songs changed",
    () async {
      files.setOn(true);
      store_(0);
      await files.sync();
      store.upsertAll(vk, [
        const NewTrack(
          sourceKey: '1_0',
          artist: 'Земфира',
          title: 'Хочешь',
          durationSec: 200,
          addedAt: 0,
        ),
      ]);
      files.songsChanged();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await files.whenIdle();
      expect(names(), ['Земфира - Хочешь.mp3']);
    },
  );

  test(
    "a full pass removes a .part of ours, never another program's",
    () async {
      files.setOn(true);
      store_(0);
      await files.sync();
      final ours = fileOf('Земфира - Искала.mp3').readAsBytesSync();
      fileOf('Left.mp3.part').writeAsBytesSync(ours.sublist(0, 500));
      fileOf('Browser.mp3.part').writeAsStringSync('half a download');
      await files.sync(full: true);
      expect(names(), ['Browser.mp3.part', 'Земфира - Искала.mp3']);
    },
  );

  test('a folder that is not there (drive unplugged) keeps its records, '
      'so the copy goes when it is back', () async {
    final usb = Directory(p.join(dir.path, 'Usb', 'Music'));
    files.setFolder(usb.path);
    files.setOn(true);
    store_(0);
    await files.whenIdle();
    await files.sync();
    final away = Directory(p.join(dir.path, 'Usb-away'));
    Directory(p.join(dir.path, 'Usb')).renameSync(away.path);
    storage.removeDownload(songs[0]);
    await files.sync();
    expect(store.readableFiles(), hasLength(1));
    Directory(away.path).renameSync(p.join(dir.path, 'Usb'));
    await files.sync();
    expect(names(usb), isEmpty);
    expect(store.readableFiles(), isEmpty);
  });

  test('the same folder spelled another way rewrites nothing', () async {
    files.setOn(true);
    store_(0);
    await files.sync();
    var ran = false;
    void look() => ran |= files.running;
    files.addListener(look);
    // Windows folder names ignore case; elsewhere only the end differs.
    final music2 = Platform.isWindows ? music.path.toUpperCase() : music.path;
    files.setFolder('$music2${p.separator}');
    await files.whenIdle();
    files.removeListener(look);
    expect(ran, isFalse);
    expect(files.written.songs, 1);
  });
}
