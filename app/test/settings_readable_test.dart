import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/storage/audio_storage.dart';
import 'package:ownsemble/storage/readable_files.dart';
import 'package:ownsemble/ui/settings_page.dart';
import 'package:ownsemble/ui/shell_settings.dart';
import 'package:ownsemble/ui/theme.dart';
import 'package:path/path.dart' as p;

/// Plan 13 D3: the readable song files rows of Settings' Storage section
/// (mock-up "Sections", STORAGE: "Readable song files").

void main() {
  late Directory dir;
  late LibraryStore store;
  late AudioStorage storage;
  late ReadableFiles readable;
  late List<String> opened;
  late List<String?> asked;
  late String? picked;
  late Map<String, String?> saved;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('ownsemble_settings_readable');
    store = LibraryStore.open(p.join(dir.path, 'library.db'));
    final vk = store.ensureSource(TrackSource.vk, account: '1', name: 'VK');
    store.upsertAll(vk, [
      const NewTrack(
        sourceKey: '1_1',
        artist: 'Земфира',
        title: 'Искала',
        durationSec: 200,
        addedAt: 0,
      ),
    ]);
    storage = AudioStorage(dataDir: dir.path, store: store);
    readable = ReadableFiles(
      store: store,
      storage: storage,
      defaultFolder: () => p.join(dir.path, 'Music', 'Ownsemble'),
      freeBytes: (_) => null,
      quickDelay: const Duration(milliseconds: 1),
    );
    opened = [];
    asked = [];
    picked = null;
    saved = {};
  });

  tearDown(() {
    readable.dispose();
    store.close();
    dir.deleteSync(recursive: true);
  });

  void download() {
    final song = store.loadAll().single;
    final path = storage.relativePathFor(song);
    final bytes = [0xFF, 0xFB, 0x90, 0x64, ...List.filled(5000, 7)];
    storage.fileAt(path)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    storage.recordStored(song, path, bytes.length, pinned: true);
  }

  final search = ValueNotifier(TextEditingValue.empty);

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    search.value = TextEditingValue.empty;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(OwnColors.dark),
        home: Scaffold(
          body: SettingsPage(
            settings: ShellSettings(
              read: (key) => saved[key],
              write: (key, value) => saved[key] = value,
              cores: 16,
            ),
            storage: storage,
            readable: readable,
            openFolder: opened.add,
            pickFolder: (initial) async {
              asked.add(initial);
              return picked;
            },
            search: search,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  /// Runs [change] on the real clock (file writes do not finish on the
  /// test's fake one), then waits for the passes it started.
  Future<void> real(WidgetTester tester, void Function() change) =>
      tester.runAsync(() async {
        change();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await readable.whenIdle();
      });

  bool switchedOn(WidgetTester tester) =>
      tester.widget<Switch>(key('setting-readable')).value;

  testWidgets('off at first: the switch and its words, no folder row', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.text('Readable song files'), findsOneWidget);
    expect(find.textContaining('"Artist - Title.mp3"'), findsOneWidget);
    expect(switchedOn(tester), isFalse);
    expect(key('settings-readable-folder'), findsNothing);
  });

  testWidgets('on: the downloads are written and the folder row says so', (
    tester,
  ) async {
    await pumpPage(tester);
    await tester.tap(key('setting-readable'));
    await tester.pump();
    expect(readable.on, isTrue);
    await real(tester, () {
      download();
      readable.sync(full: true);
    });
    await tester.pump();
    expect(switchedOn(tester), isTrue);
    expect(key('settings-readable-folder'), findsOneWidget);
    expect(find.text(readable.folder), findsOneWidget);
    expect(find.textContaining('1 song,'), findsOneWidget);
    expect(
      File(p.join(readable.folder, 'Земфира - Искала.mp3')).existsSync(),
      isTrue,
    );
  });

  testWidgets('Open folder opens the folder, made first when missing', (
    tester,
  ) async {
    await real(tester, () => readable.setOn(true));
    await pumpPage(tester);
    await tester.tap(key('settings-readable-open'));
    await tester.pump();
    expect(opened, [readable.folder]);
    expect(Directory(readable.folder).existsSync(), isTrue);
  });

  testWidgets('Change... asks for a folder; a picked one is used, '
      'Cancel keeps the old', (tester) async {
    await real(tester, () => readable.setOn(true));
    await pumpPage(tester);
    final before = readable.folder;
    await tester.tap(key('settings-readable-change'));
    await tester.pump();
    expect(asked, [before]);
    expect(readable.folder, before, reason: 'canceled');

    picked = p.join(dir.path, 'Phone sync');
    await tester.tap(key('settings-readable-change'));
    await tester.pump();
    await tester.pump();
    expect(readable.folder, picked);
    expect(find.text(picked!), findsOneWidget);
  });

  testWidgets('an error of the last pass shows under the folder', (
    tester,
  ) async {
    final blocker = File(p.join(dir.path, 'a file'))..writeAsStringSync('x');
    await real(tester, () {
      readable.setFolder(p.join(blocker.path, 'inside'));
      download();
      readable.setOn(true);
    });
    await pumpPage(tester);
    expect(find.textContaining('could not be written'), findsOneWidget);
  });

  testWidgets('settings search finds it by its words', (tester) async {
    await pumpPage(tester);
    for (final words in ['readable', 'mp3', 'phones']) {
      search.value = TextEditingValue(text: words);
      await tester.pump();
      expect(key('setting-readable'), findsOneWidget, reason: words);
    }
    await real(tester, () => readable.setOn(true));
    search.value = const TextEditingValue(text: 'change');
    await tester.pump();
    expect(key('settings-readable-change'), findsOneWidget);
  });
}
