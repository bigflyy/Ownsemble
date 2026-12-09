// Plan 15 E1h: after a sync round brings changes in, the app no longer reads
// the whole library and builds its search index again on the UI thread
// (about 120-170 ms at 10,000 songs). Received changes never change the
// listed songs: a song this device lacks becomes a removed row, shown by
// name in History and Stacks. So the listed songs stay, and the views that
// show synced data (History, Favorites, a Stack) are read again.
import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_change.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/track.dart';
import 'package:ownsemble/ui/collections_controller.dart';
import 'package:ownsemble/ui/library_controller.dart';

import 'sync_support.dart';

void main() {
  late Install pc;
  late Install phone;

  setUp(() {
    // The phone's account has a song the PC never had.
    pc = Install(pcId, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
      song('3_4', 'Ария', 'Беспечный ангел'),
    ], account: 1);
    phone = Install(phoneId, [
      song('-1_2', 'Кино', 'Звезда по имени Солнце'),
      song('5_6', 'Сплин', 'Выхода нет'),
    ], account: 2);
  });
  tearDown(() {
    pc.close();
    phone.close();
  });

  /// The phone plays, favorites and stacks songs, one of them the PC lacks.
  void phoneUsesSongs() {
    final star = phone.idOf('vk:-1_2');
    final only = phone.idOf('vk:5_6');
    phone.store.addFavorite(star, atMs: 5);
    final play = phone.store.beginPlay(
      only,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 10,
    );
    phone.store.updatePlay(play, listenedMs: 120000, ended: PlayEnd.finished);
    final stack = phone.store.createStack('Дорога', atMs: 11);
    phone.store.addToStack(stack, only, atMs: 12);
    phone.store.addToStack(stack, star, atMs: 13);
  }

  test('received changes leave the listed songs as they were', () {
    String rows(List<Track> tracks) => [
      for (final t in tracks)
        '${t.id} ${t.artist} ${t.title} ${t.localPath} ${t.copies.length} '
            '${t.goneAtMs} ${t.ownRemoved}',
    ].join('\n');
    final before = rows(pc.store.loadAll());
    phoneUsesSongs();
    pc.takeFrom(phone);
    expect(rows(pc.store.loadAll()), before);
    // The phone's own song arrived as a removed row, not a listed one.
    expect(pc.store.loadRemoved().map((t) => t.title), ['Выхода нет']);
  });

  test('the store names the kinds it applied, for a round to report', () {
    phoneUsesSongs();
    pc.store.clearAppliedKinds();
    pc.takeFrom(phone);
    final kinds = pc.store.appliedKinds;
    expect(
      kinds,
      containsAll({
        ChangeKind.play,
        ChangeKind.favorite,
        ChangeKind.stack,
        ChangeKind.stackEntry,
      }),
    );
    expect(kinds, isNot(contains(ChangeKind.lyricsPick)));
    expect(kinds, isNot(contains(ChangeKind.savedView)));
    // The plays name their rows: the PC's row of the song only the phone
    // had (a removed row), and nothing else.
    expect(pc.store.appliedPlayRows, {pc.idOf('vk:5_6')});
    pc.store.clearAppliedKinds();
    expect(pc.store.appliedKinds, isEmpty);
    expect(pc.store.appliedPlayRows, isEmpty);
  });

  test('a play that ends later names its row again', () {
    final star = phone.idOf('vk:-1_2');
    final play = phone.store.beginPlay(
      star,
      start: PlayStart.chosen,
      shuffle: false,
      atMs: 20,
    );
    pc.takeFrom(phone);
    pc.store.clearAppliedKinds();
    phone.now += 1000;
    phone.store.updatePlay(play, listenedMs: 90000, ended: PlayEnd.finished);
    pc.takeFrom(phone);
    expect(pc.store.appliedPlayRows, {pc.idOf('vk:-1_2')});
  });

  test('History, Favorites and a Stack show what arrived', () {
    final collections = CollectionsController(pc.store);
    final library = LibraryController(
      pc.store.loadAll(),
      collections: collections,
      removedSongs: pc.store.loadRemoved,
    );
    List<String> shown(LibraryView view) {
      library.showView(view);
      return [for (final t in library.visible) t.title];
    }

    // Read once before the round, so a cache of removed songs exists.
    expect(shown(const LibraryView(ViewKind.history)), isEmpty);
    final all = library.all;
    phoneUsesSongs();
    pc.takeFrom(phone);
    collections.reloadAll();
    library.syncedDataChanged();
    expect(identical(library.all, all), isTrue, reason: 'no reload');
    expect(shown(const LibraryView(ViewKind.history)), ['Выхода нет']);
    expect(shown(const LibraryView(ViewKind.favorites)), [
      'Звезда по имени Солнце',
    ]);
    final stack = collections.stacks.single.id;
    expect(shown(LibraryView(ViewKind.stack, stackId: stack)), [
      'Звезда по имени Солнце',
      'Выхода нет',
    ]);
    library.dispose();
    collections.dispose();
  });

  test('a History view that is open shows the new play at once', () {
    final collections = CollectionsController(pc.store);
    final library = LibraryController(
      pc.store.loadAll(),
      collections: collections,
      removedSongs: pc.store.loadRemoved,
    );
    library.showView(const LibraryView(ViewKind.history));
    expect(library.visible, isEmpty);
    var told = 0;
    library.addListener(() => told++);
    phoneUsesSongs();
    pc.takeFrom(phone);
    collections.reloadAll();
    library.syncedDataChanged();
    expect([for (final t in library.visible) t.title], ['Выхода нет']);
    expect(told, greaterThan(0));
    library.dispose();
    collections.dispose();
  });
}
