import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ownsemble/devices/sync_ids.dart';
import 'package:ownsemble/library/library_store.dart';
import 'package:ownsemble/library/song_filter.dart';
import 'package:ownsemble/ui/song_filters.dart';

const deviceA = '0189abcd-ef01-7000-8000-00000000000a';

/// Saturday 7 November 2026.
final now = DateTime(2026, 11, 7, 14);

void main() {
  late LibraryStore store;
  late Map<String, String> settings;
  late List<(String, String, Map<String, Object?>?)> written;

  SongFilters filters({bool withWriteView = true}) => SongFilters(
    store,
    readSetting: (key) => settings[key],
    writeSetting: (key, value) =>
        value == null ? settings.remove(key) : settings[key] = value,
    writeView: withWriteView
        ? (json, id, view) {
            settings[SongFilters.viewsSetting] = json;
            written.add((json, id, view));
          }
        : null,
    clock: () => now,
  );

  setUp(() {
    settings = {};
    written = [];
    store = LibraryStore.open(':memory:');
  });
  tearDown(() => store.close());

  test('a new view gets a UUIDv7 id and its creation time', () {
    final f = filters();
    final id = f.saveView('Русский рок');
    expect(id, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-7')));
    expect(f.views.single.createdMs, now.millisecondsSinceEpoch);
    final (json, writtenId, view) = written.single;
    expect(writtenId, id);
    expect(view!['id'], id);
    expect(view['name'], 'Русский рок');
    expect(view['createdMs'], now.millisecondsSinceEpoch);
    expect(view.keys.last, 'createdMs');
    expect(jsonDecode(json), [view]);
  });

  test('rename and delete name the view; delete writes null', () {
    final f = filters();
    final id = f.saveView('Осень');
    f.renameView(id, 'Осень 2026');
    expect(written.last.$2, id);
    expect(written.last.$3!['name'], 'Осень 2026');
    f.deleteView(id);
    expect(written.last.$2, id);
    expect(written.last.$3, isNull);
    expect(jsonDecode(settings[SongFilters.viewsSetting]!), isEmpty);
  });

  test('a view saved with an int id reads with the id from its content', () {
    final f = filters()
      ..setRule(const FilterRule(FilterField.artist, values: {'Сплин'}));
    f.saveView('Сплин');
    f.saveView('Всё');
    // As a build before string ids kept them: ids 1 and 2, no times, and
    // the second view shown.
    final old = <Map<String, Object?>>[
      for (final (i, view)
          in (jsonDecode(settings[SongFilters.viewsSetting]!) as List).indexed)
        {
          'id': i + 1,
          for (final MapEntry(:key, :value)
              in (view as Map<String, Object?>).entries)
            if (key != 'id' && key != 'createdMs') key: value,
        },
    ];
    settings[SongFilters.viewsSetting] = jsonEncode(old);
    final state = jsonDecode(settings[SongFilters.stateSetting]!) as Map;
    settings[SongFilters.stateSetting] = jsonEncode({...state, 'view': 2});

    final again = filters();
    // The whole kept JSON, the old id included (review 96).
    final firstId = contentId(['view', old[0]]);
    expect(again.views.map((v) => v.id), [firstId, savedViewSyncId(old[1])]);
    expect(savedViewSyncId(old[0]), firstId);
    expect(again.views.map((v) => v.createdMs), [0, 1]);
    expect(again.views.map((v) => v.name), ['Сплин', 'Всё']);
    expect(again.view?.id, savedViewSyncId(old[1]));
  });

  test('two identical old views keep apart', () {
    // Review 96 #3: the same filter saved twice before text ids.
    const view = {'name': 'Сплин', 'sort': 'plays', 'desc': true};
    settings[SongFilters.viewsSetting] = jsonEncode([
      {'id': 1, ...view},
      {'id': 2, ...view},
    ]);
    final f = filters();
    final [first, second] = f.views;
    expect(first.id, isNot(second.id));
    f.renameView(first.id, 'Сплин 1');
    expect(f.views.map((v) => v.name), ['Сплин 1', 'Сплин']);
  });

  test('an unreadable kept view does not shift the others', () {
    // Review 96 #5: the Turn-on step must number views as this list does.
    settings[SongFilters.viewsSetting] = jsonEncode([
      {'id': 'x'},
      {'id': 1, 'name': 'Ночь'},
    ]);
    store.writeSetting(
      SongFilters.viewsSetting,
      settings[SongFilters.viewsSetting],
    );
    final shown = filters().views.single;
    store.changes.start(const DeviceIdentity(deviceA));
    store.recordExistingRows(viewsKey: SongFilters.viewsSetting);
    final change = store.changes.changesOf(deviceA).single;
    expect(change.key, shown.id);
    expect((change.value as Map)['createdMs'], shown.createdMs);
  });

  test('views list by creation time', () {
    settings[SongFilters.viewsSetting] = jsonEncode([
      {'id': 'b', 'name': 'Поздний', 'createdMs': 20},
      {'id': 'a', 'name': 'Ранний', 'createdMs': 10},
    ]);
    expect(filters().views.map((v) => v.name), ['Ранний', 'Поздний']);
  });

  test('without writeView the views go to the setting as before', () {
    final f = filters(withWriteView: false);
    f.saveView('Сплин');
    expect(written, isEmpty);
    expect(jsonDecode(settings[SongFilters.viewsSetting]!), hasLength(1));
  });

  test('the store keeps the views and records the change while on', () {
    store.saveViews(SongFilters.viewsSetting, '[]', 'v0', null);
    expect(store.changes.changesOf(deviceA), isEmpty);
    store.changes.start(const DeviceIdentity(deviceA));
    const view = {'id': 'v1', 'name': 'Ёлка «зима»', 'createdMs': 5};
    store.saveViews(SongFilters.viewsSetting, jsonEncode([view]), 'v1', view);
    expect(store.readSetting(SongFilters.viewsSetting), jsonEncode([view]));
    final change = store.changes.changesOf(deviceA).single;
    expect(change.kind, 'savedView');
    expect(change.key, 'v1');
    expect(change.value, view);
    expect(change.wire, contains('Ёлка «зима»'));
  });
}
